import Foundation
import os

/// キューの構築・編集と、利用者による曲の切り替え、キューに追従する先読み。
extension PlaybackEngine {
    /// 保存する値なので、名前を変えると以前の控えのリピートが失われる。
    nonisolated enum RepeatMode: String, CaseIterable, Codable, Sendable {
        case off
        case all
        case one

        var systemImage: String {
            switch self {
            case .off, .all: "repeat"
            case .one: "repeat.1"
            }
        }

        var next: RepeatMode {
            switch self {
            case .off: .all
            case .all: .one
            case .one: .off
            }
        }

        /// Jellyfin が定める名前。
        var reportValue: String {
            switch self {
            case .off: "RepeatNone"
            case .all: "RepeatAll"
            case .one: "RepeatOne"
            }
        }
    }

    /// 再生器へ先に積んだ次の曲。キューの編集後も「まだ次の曲か」を `entryID` で確かめられる。
    struct LookaheadEntry {
        let handle: UUID
        let entryID: UUID
        let trackID: String
        let queueIndex: Int
        let playMethod: String
        var isLocalFile: Bool { playMethod == PlaybackReporter.localPlayMethod }
    }

    // MARK: - 再生開始

    /// キューを差し替えて再生する。通常の入口は毎回元順から始め、シャッフル入口だけ明示する。
    ///
    /// `index` は利用者が曲を選んだときだけ渡す。省略すると、シャッフルでは最初の曲も抽選し、通常再生では先頭から始める。
    func play(items: [MediaItem], startingAt index: Int? = nil, shuffled: Bool = false) {
        guard
            let order = PlaybackQueueOrder.make(
                items: items.map { PlaybackQueueEntry(item: $0) },
                startingAt: index,
                shuffled: shuffled,
                shuffle: entryShuffler
            )
        else { return }

        // 先に始まっていた曲の取得が後から終わっても、いま選ばれた曲を差し替えさせない。
        beginAsyncPlaybackRequest()
        advanceQueueGeneration()
        resumeAfterInterruption = false
        finishCurrentTrackSession()
        queueEntries = order.queue
        unshuffledEntries = order.original
        syncQueueProjection(currentIndex: order.currentIndex, isShuffled: order.isShuffled)
        loadCurrentTrack(shouldPlay: true, initialPosition: 0)
    }

    // MARK: - キュー編集

    /// 現在のキューの末尾に追加する。
    func appendToQueue(_ items: [MediaItem]) {
        guard !items.isEmpty else { return }
        settleAdvancedLookahead()
        let entries = items.map { PlaybackQueueEntry(item: $0) }
        guard !queueEntries.isEmpty else {
            prepareEmptyQueue(with: entries)
            return
        }
        appendEntries(entries, inQueueOrder: entries)
    }

    /// 行から始めた再生の続きを取りに行き、そのキューが残っている間だけ末尾へ足す。
    ///
    /// 全件を待つと押しても鳴らないように見えるので、先に見えている分で再生を始め、その直後の `queueGeneration` を渡す。
    /// 待つ間の一時停止や曲送りはキューを替えないので続きを足し、別のキューや停止が選ばれたら結果も失敗も捨てる。
    func appendRemainingTracks(
        expectedQueueGeneration: UInt64,
        onFailure: (_ message: String) -> Void,
        fetchingAll fetch: () async throws -> [MediaItem]
    ) async {
        do {
            let all = try await fetch()
            guard !Task.isCancelled, queueGeneration == expectedQueueGeneration else { return }
            settleAdvancedLookahead()
            // 並びが手元と完全には一致しないので、件数ではなく ID で積み済みを除く。
            // 取得中に一覧がずれるとページをまたいで同じ曲が届くので、届いた中の重複も落とす。
            // 待つ間に外された曲は積み済みに見えないので、合わせて除く。
            var queued = Set(queueEntries.map(\.item.id)).union(removedTrackIDs)
            let entries = all.filter { queued.insert($0.id).inserted }.map { PlaybackQueueEntry(item: $0) }
            guard !entries.isEmpty else { return }
            // 待つ間にシャッフルへ切り替えていたら続きも混ぜる。元の並びの控えには混ぜる前の順で残す。
            appendEntries(entries, inQueueOrder: isShuffled ? entryShuffler(entries) : entries)
        } catch {
            // 取り消した通信は `CancellationError` 以外で返ることもある。
            guard !Task.isCancelled, !(error is CancellationError), queueGeneration == expectedQueueGeneration
            else { return }
            onFailure(error.localizedDescription)
        }
    }

    private func appendEntries(_ entries: [PlaybackQueueEntry], inQueueOrder ordered: [PlaybackQueueEntry]) {
        queueEntries.append(contentsOf: ordered)
        unshuffledEntries.append(contentsOf: entries)
        syncQueueProjection(currentIndex: currentIndex, isShuffled: isShuffled)
        // 全曲リピートの最終曲では先頭曲を先読みしているので、追加した曲へ差し替える必要がある。
        rebuildLookahead()
    }

    /// 現在の曲の直後に差し込む。
    func playNext(_ items: [MediaItem]) {
        guard !items.isEmpty else { return }
        settleAdvancedLookahead()
        let entries = items.map { PlaybackQueueEntry(item: $0) }
        guard !queueEntries.isEmpty else {
            prepareEmptyQueue(with: entries)
            return
        }
        let playingEntryID = currentEntry?.entryID
        queueEntries.insert(contentsOf: entries, at: min(currentIndex + 1, queueEntries.count))

        if isShuffled {
            // 元の並びでも「今の曲の次」に置く。シャッフル後の並びで上書きすると元順へ戻せなくなる。
            let position = unshuffledEntries.firstIndex { $0.entryID == playingEntryID }
            unshuffledEntries.insert(contentsOf: entries, at: position.map { $0 + 1 } ?? unshuffledEntries.count)
        } else {
            unshuffledEntries = queueEntries
        }
        syncQueueProjection(currentIndex: currentIndex, isShuffled: isShuffled)
        rebuildLookahead()
    }

    /// 空のキューへ積まれた曲は「今の曲」になる。勝手には鳴らさず、再生ボタンですぐ始められる状態まで用意する。
    private func prepareEmptyQueue(with entries: [PlaybackQueueEntry]) {
        queueEntries = entries
        unshuffledEntries = entries
        syncQueueProjection(currentIndex: 0, isShuffled: false)
        loadCurrentTrack(shouldPlay: false, initialPosition: 0)
    }

    func cycleRepeatMode() {
        // 切り替え前の規則で進んだ曲は、その規則のまま確定させる。
        settleAdvancedLookahead()
        setRepeatMode(repeatMode.next)
        applyEndAction()
        // リピート 1 曲では先読みを止め、曲末で頭出しに切り替える。
        rebuildLookahead()
    }

    func toggleShuffle() {
        guard !queueEntries.isEmpty else { return }
        settleAdvancedLookahead()
        let playing = currentEntry
        if isShuffled {
            queueEntries = unshuffledEntries
            // 同じ曲が複数並ぶことがあるため、曲の ID ではなく要素の ID で位置を戻す。
            let index = queueEntries.firstIndex { $0.entryID == playing?.entryID } ?? 0
            syncQueueProjection(currentIndex: index, isShuffled: false)
        } else {
            let remaining = queueEntries.filter { $0.entryID != playing?.entryID }
            queueEntries = (playing.map { [$0] } ?? []) + entryShuffler(remaining)
            syncQueueProjection(currentIndex: 0, isShuffled: true)
        }
        rebuildLookahead()
    }

    // MARK: - 曲の切り替え

    func playNext() {
        guard let index = nextQueueIndex(after: currentIndex) else { return }
        switchToIndex(index, shouldPlay: true)
    }

    /// 3 秒以上再生していれば曲の先頭へ、それ未満なら前の曲へ（Apple Music と同じ挙動）。
    func playPrevious() {
        guard !queueEntries.isEmpty else { return }
        if currentTime > 3 {
            seek(to: 0)
        } else if currentIndex > 0 {
            switchToIndex(currentIndex - 1, shouldPlay: true)
        } else if repeatMode == .all {
            switchToIndex(queueEntries.count - 1, shouldPlay: true)
        } else {
            seek(to: 0)
        }
    }

    func play(at index: Int) {
        guard queueEntries.indices.contains(index) else { return }
        switchToIndex(index, shouldPlay: true)
    }

    /// 次に進む位置。リピート 1 曲でも手動の曲送りは次の曲へ進むため、ここでは区別しない。
    func nextQueueIndex(after index: Int) -> Int? {
        let next = index + 1
        if queueEntries.indices.contains(next) { return next }
        return repeatMode == .all && !queueEntries.isEmpty ? 0 : nil
    }

    private func switchToIndex(_ index: Int, shouldPlay: Bool) {
        // 取得中の曲より後に選ばれた曲を優先する。曲末の自動送りはここを通らないので、取得は無効にならない。
        beginAsyncPlaybackRequest()
        resumeAfterInterruption = false
        if shouldPlay, skipToLookahead(at: index) { return }
        finishCurrentTrackSession()
        setCurrentIndex(index)
        loadCurrentTrack(shouldPlay: shouldPlay, initialPosition: 0)
    }

    /// 選ばれた曲が先読み済みなら、URL の解決からやり直さずにそのまま鳴らす。使えなければ `false`。
    private func skipToLookahead(at index: Int) -> Bool {
        guard let active = activeHandle, let next = lookahead, isUsable(next, at: index) else { return false }
        let driverCurrent = driver.currentItemHandle
        guard driverCurrent == active || driverCurrent == next.handle else { return false }

        // 再生器を進めると現在曲の変化が届く。自然な曲送りと取り違えないよう、先にこちらの状態を移しておく。
        adoptLookahead(next)
        wantsToPlay = true
        setPlaybackError(nil)
        if driverCurrent == active {
            // 鳴っている曲を外すと、再生器は止まらずに次の曲へ進む。
            driver.remove(handle: active)
        } else {
            driver.retire(handle: active)
        }
        startPlaybackIfWanted()
        refillLookahead()
        return true
    }

    // MARK: - 先読み

    /// 先読み用に次の 1 曲だけを再生器に積む。これがギャップレス再生の肝。
    func refillLookahead() {
        guard repeatMode != .one, lookahead == nil, let activeHandle, let streamResolver,
            let nextIndex = nextQueueIndex(after: currentIndex)
        else { return }
        let next = queueEntries[nextIndex]
        let quality = streamQuality
        let skipsLocalFile = skipsLocalFile(for: next.item.id)
        lookaheadQuality = quality

        lookaheadTask?.cancel()
        lookaheadTask = Task { [weak self] in
            do {
                let url =
                    skipsLocalFile
                    ? try await streamResolver.remoteAudioStreamURL(itemID: next.item.id, quality: quality)
                    : try await streamResolver.resolvedAudioStreamURL(itemID: next.item.id, quality: quality)
                guard !Task.isCancelled else { return }
                self?.insertLookahead(next, url: url, after: activeHandle)
            } catch {
                // 先読みの失敗は今の曲に影響しない。曲末で改めて読み込む。
                guard !Task.isCancelled else { return }
                self?.logger.error("先読みできませんでした: \(next.item.id, privacy: .public)")
            }
        }
    }

    /// 解決中に曲が進んだ・キューが変わった・別の先読みが積まれた場合は捨てる。
    private func insertLookahead(_ next: PlaybackQueueEntry, url: URL, after handle: UUID) {
        guard activeHandle == handle, lookahead == nil, repeatMode != .one,
            let index = nextQueueIndex(after: currentIndex), queueEntries[index].entryID == next.entryID,
            let inserted = driver.insert(url: url, after: handle)
        else { return }
        lookahead = LookaheadEntry(
            handle: inserted, entryID: next.entryID, trackID: next.item.id, queueIndex: index,
            playMethod: PlaybackReporter.playMethod(for: url))
    }

    func isUsable(_ lookahead: LookaheadEntry, at index: Int) -> Bool {
        guard lookahead.queueIndex == index, queueEntries[index].entryID == lookahead.entryID else { return false }
        if case .failed? = driver.itemStatus(for: lookahead.handle) { return false }
        return true
    }

    /// 音質の設定変更を次の曲から反映する。監視は 1 度の変化で終わるので、そのつど登録し直す。
    func observeStreamQuality(of settings: PlaybackSettings) {
        withObservationTracking {
            _ = (settings.wifiQuality, settings.cellularQuality)
        } onChange: { [weak self, weak settings] in
            // 知らせは値が変わる直前に届くため、変わった後の値を読めるよう 1 拍置く。
            Task { @MainActor [weak self, weak settings] in
                guard let self, let settings, settings === self.settings else { return }
                observeStreamQuality(of: settings)
                refreshLookaheadQuality()
            }
        }
    }

    /// 音質が変わっていたら、先読みした曲だけを新しい音質で積み直す。
    func refreshLookaheadQuality() {
        // 曲末で昇格を待っている間に外すと継ぎ目が途切れるので、その曲はそのまま使う。
        guard lookaheadTask != nil, endedHandle == nil, lookaheadQuality != streamQuality else { return }
        rebuildLookahead()
    }

    /// 先読み分だけを積み直す（キュー編集・リピート変更時）。現在再生中の曲は触らない。
    func rebuildLookahead() {
        settleAdvancedLookahead()
        lookaheadTask?.cancel()
        lookaheadTask = nil
        discardLookahead()
        // 曲末で昇格を待っていた先読みを外したので、待つ相手がいなくなった。
        if endedHandle != nil {
            reconcileTrackTransition()
        } else {
            refillLookahead()
        }
    }

    func discardLookahead() {
        guard let stale = lookahead else { return }
        lookahead = nil
        driver.remove(handle: stale.handle)
    }

    /// 再生器は通知より先に次の曲へ進む。鳴り始めた曲を先読みと誤解して外さないよう、先に昇格させる。
    func settleAdvancedLookahead() {
        guard let lookahead, driver.currentItemHandle == lookahead.handle else { return }
        reconcileTrackTransition()
    }
}
