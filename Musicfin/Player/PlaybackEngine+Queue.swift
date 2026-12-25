import Foundation
import os

/// キューの構築・編集と、利用者による曲の切り替え、キューに追従する先読み。
extension PlaybackEngine {
    // MARK: - 再生開始

    /// キューを差し替えて指定位置から再生する。通常の入口は毎回元順から始め、シャッフル入口だけ明示する。
    func play(items: [MediaItem], startingAt index: Int = 0, shuffled: Bool = false) {
        guard
            let order = PlaybackQueueOrder.make(
                items: items.map { PlaybackQueueEntry(item: $0) },
                startingAt: index,
                shuffled: shuffled,
                shuffle: entryShuffler
            )
        else { return }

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
        queueEntries.append(contentsOf: entries)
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
        resumeAfterInterruption = false
        finishCurrentTrackSession()
        setCurrentIndex(index)
        loadCurrentTrack(shouldPlay: shouldPlay, initialPosition: 0)
    }

    // MARK: - 先読み

    /// 先読み用に次の 1 曲だけを再生器に積む。これがギャップレス再生の肝。
    func refillLookahead() {
        guard repeatMode != .one, lookahead == nil, let activeHandle, let streamResolver,
            let nextIndex = nextQueueIndex(after: currentIndex)
        else { return }
        let next = queueEntries[nextIndex]
        let quality = streamQuality

        lookaheadTask?.cancel()
        lookaheadTask = Task { [weak self] in
            do {
                let url = try await streamResolver.resolvedAudioStreamURL(itemID: next.item.id, quality: quality)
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
            handle: inserted, entryID: next.entryID, trackID: next.item.id, queueIndex: index)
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
