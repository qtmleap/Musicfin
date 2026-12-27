import Foundation
import os

/// 曲の装填・シーク・曲送りと、再生器やオーディオセッションから届く出来事への対応。
extension PlaybackEngine {
    // MARK: - 装填

    func loadCurrentTrack(shouldPlay: Bool, initialPosition: TimeInterval, keeping departed: DepartedItem? = nil) {
        finishCurrentTrackSession()
        invalidatePendingLoads()
        // 曲を選び直した時点で、前の失敗に対する自動の再試行は意味を失う。前の曲の失敗が遅れて届きうる間は、
        // その曲へ戻って再試行を際限なく繰り返さないよう、使った回数を残す。
        if departed == nil { networkRecovery.reset() }
        // 空にするだけでは再生レートが残り、次に積んだ曲が意図に関係なく鳴り始める。必ず先に止める。
        driver.pause()
        clearDriver(keeping: departed)
        guard let entry = currentEntry else { return }

        applyEndAction()
        setCurrentTime(initialPosition)
        pendingStartPosition = initialPosition > 0 ? initialPosition : nil
        setPlaybackError(nil)
        wantsToPlay = shouldPlay
        actualState = .loading
        syncPublishedState()
        // URL の解決を待つ間も UI には選んだ曲を出しておく。
        updateNowPlaying()

        guard let streamResolver else {
            handleLoadFailure(message: String(localized: "不明なエラー"))
            return
        }
        let generation = loadGeneration
        let quality = streamQuality
        loadTask = Task { [weak self] in
            do {
                let url = try await streamResolver.resolvedAudioStreamURL(itemID: entry.item.id, quality: quality)
                self?.finishLoading(entry, url: url, generation: generation)
            } catch {
                // 解決中に別の曲へ切り替わっていたら、その失敗は今の曲とは関係がない。
                guard let self, generation == loadGeneration else { return }
                handleLoadFailure(
                    message: error.localizedDescription, isNetworkFailure: TransientNetworkError.matches(error))
            }
        }
    }

    private func finishLoading(_ entry: PlaybackQueueEntry, url: URL, generation: Int) {
        guard generation == loadGeneration, currentEntry?.entryID == entry.entryID else { return }
        guard let handle = driver.insert(url: url, after: nil) else {
            handleLoadFailure(message: String(localized: "不明なエラー"))
            return
        }
        activeHandle = handle
        activeTrackID = entry.item.id
        activePlayMethod = PlaybackReporter.playMethod(for: url)
        // 読み込み中のシークは `pendingStartPosition` に入っているので、呼び出し時の位置より優先される。
        let target = pendingStartPosition ?? 0
        pendingStartPosition = nil
        setCurrentTime(target)
        actualState = wantsToPlay ? .buffering : .paused
        syncPublishedState()
        refillLookahead()

        if target > 0 {
            updateNowPlaying()
            seekDriver(to: target, startingAfterwards: true)
        } else if wantsToPlay {
            startPlaybackIfWanted()
        } else {
            updateNowPlaying()
        }
    }

    /// 解決中の URL やシークの結果が、これから切り替わる曲へ届かないようにする。
    func invalidatePendingLoads() {
        loadGeneration += 1
        loadTask?.cancel()
        loadTask = nil
        lookaheadTask?.cancel()
        lookaheadTask = nil
        lookahead = nil
        forgetDepartedItem()
        pendingActivation = nil
        invalidatePendingSeek()
    }

    private func invalidatePendingSeek() {
        seekGeneration += 1
        pendingSeekGeneration = nil
        startsAfterSeek = false
    }

    /// 再生中の曲の報告を締める。直後に対象を手放すので、同じ曲の停止が 2 度送られることはない。
    func finishCurrentTrackSession(at position: TimeInterval? = nil) {
        reportStopped(at: position ?? currentTime)
        activeHandle = nil
        activeTrackID = nil
        endedHandle = nil
    }

    /// リピート 1 曲では再生器に曲を手放させず、同じ曲を頭出しして使い続ける。
    func applyEndAction() {
        driver.setActionAtItemEnd(repeatMode == .one ? .none : .advance)
    }

    // MARK: - 報告

    /// 再生の開始か再開を伝える。
    func reportPlaying(at position: TimeInterval) {
        reporter?.resumeOrStart(
            itemID: activeTrackID, position: position, playMethod: activePlayMethod,
            repeatMode: repeatMode.reportValue, playSessionID: playSessionID)
    }

    func reportProgress(at position: TimeInterval, isPaused: Bool) {
        reporter?.progress(
            itemID: activeTrackID, position: position, isPaused: isPaused, repeatMode: repeatMode.reportValue)
    }

    private func reportStopped(at position: TimeInterval) {
        reporter?.stop(itemID: activeTrackID, position: position)
        playSessionID = UUID().uuidString
    }

    // MARK: - シーク

    func seekDriver(
        to target: TimeInterval, startingAfterwards: Bool, retriesLeft: Int = PlaybackEngine.seekRetryLimit
    ) {
        // 完了が呼び出しの中で届いても取りこぼさないよう、待ち状態を先に作る。
        seekGeneration += 1
        let generation = seekGeneration
        pendingSeekGeneration = generation
        endedHandle = nil
        if startingAfterwards { startsAfterSeek = true }
        driver.seek(to: target) { [weak self] finished in
            guard let self, pendingSeekGeneration == generation else { return }
            if finished {
                finishSeek()
            } else {
                recoverInterruptedSeek(to: target, retriesLeft: retriesLeft)
            }
        }
    }

    private func finishSeek() {
        pendingSeekGeneration = nil
        // シークと行き違いに届いた曲末は、曲の途中へ戻った時点で意味を失う。
        if driver.currentItemHandle == activeHandle { endedHandle = nil }
        if startsAfterSeek {
            startPlaybackIfWanted()
        } else {
            // シーク中は状態の通知を無視しているので、ここで現在値に追いつく。
            applyTimeControlState(driver.timeControlState)
            // シークを始めた時点で伝えた位置は、完了を待つ間に OS の補間で先へ進んでいる。
            publishElapsed()
        }
    }

    // MARK: - 曲送り

    /// 曲末と現在曲の変化はどちらが先に届くか決まっていない。通知の順序ではなく再生器の現在値から判断する。
    func reconcileTrackTransition() {
        guard let active = activeHandle else { return }
        // 失敗した曲を飛ばして次曲が鳴るのを防ぐため、何よりも先に確かめる。
        if case .failed(let message)? = driver.itemStatus(for: active) {
            handlePlaybackFailure(
                message: message, isTransientNetworkError: driver.isTransientNetworkError(for: active))
            return
        }

        let driverCurrent = driver.currentItemHandle
        if driverCurrent == active, endedHandle != active { return }
        if repeatMode == .one {
            handleSingleTrackRepeatEnd(active)
            return
        }
        guard let nextIndex = nextQueueIndex(after: currentIndex) else {
            handleQueueEnded()
            return
        }
        guard let lookahead, isUsable(lookahead, at: nextIndex) else {
            fallbackAdvanceAfterEnd(to: nextIndex)
            return
        }
        if driverCurrent == lookahead.handle {
            promoteLookahead(lookahead, replacing: active)
        } else if driverCurrent != active {
            fallbackAdvanceAfterEnd(to: nextIndex)
        }
        // 残るのは「曲末だがまだ進んでいない」場合。再生器が次の曲へ進むのを待つ。
    }

    /// 先読みした曲が鳴り始めたので、論理位置だけを合わせる。
    private func promoteLookahead(_ next: LookaheadEntry, replacing active: UUID) {
        let startsNow = startsAfterSeek
        let departed = unconfirmedDeparture(of: active)
        adoptLookahead(next)
        if let departed {
            // 失敗の通知が遅れて届いても見分けられるよう、追跡はまだやめない。
            departedItem = departed
        } else {
            driver.retire(handle: active)
        }

        if startsNow {
            startPlaybackIfWanted()
        } else {
            switch driver.timeControlState {
            case .playing where wantsToPlay: actualState = .playing
            case .waiting where wantsToPlay: actualState = .buffering
            default: actualState = .paused
            }
            syncPublishedState()
            updateNowPlaying()
            if wantsToPlay { reportPlaying(at: 0) }
        }
        refillLookahead()
    }

    /// これまでの曲を締め、先読みした曲を今の曲として扱い始める。再生器には触れない。
    func adoptLookahead(_ next: LookaheadEntry) {
        finishCurrentTrackSession(at: departurePosition)
        forgetDepartedItem()
        pendingActivation = nil
        invalidatePendingSeek()
        lookahead = nil
        activeHandle = next.handle
        activeTrackID = next.trackID
        activePlayMethod = next.playMethod
        setCurrentIndex(next.queueIndex)
        setCurrentTime(0)
        pendingStartPosition = nil
    }

    /// 先読みが間に合わなかったときは、次の曲を改めて読み込む。
    private func fallbackAdvanceAfterEnd(to index: Int) {
        let departed = activeHandle.flatMap(unconfirmedDeparture)
        finishCurrentTrackSession(at: departurePosition)
        setCurrentIndex(index)
        loadCurrentTrack(shouldPlay: wantsToPlay, initialPosition: 0, keeping: departed)
    }

    private func handleSingleTrackRepeatEnd(_ handle: UUID) {
        let isStillLoaded = driver.currentItemHandle == handle
        let departed = unconfirmedDeparture(of: handle)
        reportStopped(at: departurePosition)
        endedHandle = nil

        guard isStillLoaded else {
            if wantsToPlay {
                loadCurrentTrack(shouldPlay: true, initialPosition: 0, keeping: departed)
            } else {
                unloadPaused(at: 0, keeping: departed)
            }
            return
        }

        // 状態は変えずに頭出しする。毎周バッファ表示へ切り替えると、継ぎ目で画面がちらつく。
        driver.pause()
        setCurrentTime(0)
        updateNowPlaying()
        seekDriver(to: 0, startingAfterwards: true)
    }

    private func handleQueueEnded() {
        let departed = activeHandle.flatMap(unconfirmedDeparture)
        let end = departurePosition
        finishCurrentTrackSession(at: end)
        invalidatePendingLoads()
        driver.pause()
        clearDriver(keeping: departed)
        wantsToPlay = false
        resumeAfterInterruption = false
        pendingStartPosition = nil
        actualState = .ended
        setCurrentTime(end)
        syncPublishedState()
        updateNowPlaying()
    }

    // MARK: - 再生器からの通知

    func handleItemDidPlayToEnd(_ handle: UUID) {
        // 切り替わりの後から完奏だったと確かめられたので、失敗を待つ必要がなくなった。
        if handle == departedItem?.handle { forgetDepartedItem() }
        guard handle == activeHandle else { return }
        endedHandle = handle
        reconcileTrackTransition()
    }

    func handleItemFailed(_ handle: UUID, message: String, isTransientNetworkError: Bool = false) {
        if handle == activeHandle {
            handlePlaybackFailure(message: message, isTransientNetworkError: isTransientNetworkError)
        } else if handle == lookahead?.handle {
            discardLookahead()
            // 曲末で昇格を待っていた、または既に進んでいた場合は、ここで読み込み直す。
            reconcileTrackTransition()
        } else if handle == departedItem?.handle {
            handleDepartedItemFailure(message: message, isTransientNetworkError: isTransientNetworkError)
        }
    }

    func handleDriverFailure(_ handle: UUID, message: String) {
        handleItemFailed(
            handle, message: message, isTransientNetworkError: driver.isTransientNetworkError(for: handle))
    }

    func handleTimeUpdate(_ handle: UUID, seconds: TimeInterval) {
        // 切り替え前の曲やシーク前の時刻が遅れて届くと、表示が巻き戻ってしまう。
        guard handle == activeHandle, pendingSeekGeneration == nil,
            actualState == .playing || actualState == .buffering
        else { return }
        forgetDepartedItem(afterPlaying: seconds)
        setCurrentTime(seconds)
        correctElapsedDrift()
        // 実際に音が進んだので、次に途切れたら新しい失敗として数え直す。
        if actualState == .playing { networkRecovery.noteProgress(at: now()) }
        reporter?.progressIfNeeded(
            itemID: activeTrackID, position: seconds, isPaused: !isPlaying, repeatMode: repeatMode.reportValue)
    }

    func handleTimeControlStateChange(_ state: PlaybackTimeControlState) {
        let previous = actualState
        applyTimeControlState(state)
        // 利用者による停止は `suspendPlayback` が伝える。待ちやシステムによる停止はここでしか分からないので、
        // その場で補間を止め、再開したときに今の位置から進め直す。
        if actualState != previous, actualState != .paused || wantsToPlay { publishElapsed() }
    }

    private func applyTimeControlState(_ state: PlaybackTimeControlState) {
        guard isTrackLoaded, pendingSeekGeneration == nil else { return }
        switch state {
        case .playing:
            actualState = .playing
            setPlaybackError(nil)
        case .waiting:
            actualState = .buffering
        case .paused where wantsToPlay && pendingActivation != nil:
            // 有効化を待っているだけなので、止まったとは見せない。
            actualState = .buffering
        case .paused:
            // 中断ではシステムが先に再生器を止める。意図まで落とすと、直後の中断通知で復帰できなくなる。
            actualState = .paused
        }
        syncPublishedState()
    }

    // MARK: - ロック画面の経過時間

    /// 補間とのずれをここまでは許す。時刻の通知の揺らぎで書き込みを繰り返さないための幅。
    private static let elapsedDriftTolerance: TimeInterval = 1.5

    /// ロック画面の時計を進めてよいか。意図を表す `isPlaying` は待ちの間も真なので、音が止まっていても進んでしまう。
    var isAdvancing: Bool { actualState == .playing }

    private func publishElapsed() {
        publishedElapsed = (currentTime, now())
        nowPlaying?.updateElapsed(currentTime, isPlaying: isAdvancing)
    }

    /// 再生中の進みは OS に任せ、状態の通知を伴わない飛びや停滞で食い違ったときだけ伝え直す。
    private func correctElapsedDrift() {
        guard let publishedElapsed else { return }
        let interpolated = isAdvancing ? publishedElapsed.at.duration(to: now()) / .seconds(1) : 0
        let expected = publishedElapsed.position + interpolated
        if abs(currentTime - expected) > Self.elapsedDriftTolerance { publishElapsed() }
    }

    // MARK: - オーディオセッションからの通知

    func handleInterruptionBegan() {
        // 何も鳴っていなくても曲の取得中かもしれないので、下の早期終了より先に無効にする。
        beginAsyncPlaybackRequest()
        // 通話中に回線が戻って鳴り出さないよう、回線を待つ予定は中断の終わりへ引き継ぐ。
        if networkRecovery.awaitsConnection {
            networkRecovery.reset()
            resumeAfterInterruption = true
            return
        }
        networkRecovery.reset()
        // 二重に届いた中断や、もともと止まっていた場合は、復帰の予定に触れない。
        guard wantsToPlay else { return }
        resumeAfterInterruption = true
        suspendPlayback()
    }

    func handleInterruptionEnded(shouldResume: Bool) {
        let shouldRestore = resumeAfterInterruption && shouldResume
        resumeAfterInterruption = false
        if shouldRestore { play() }
    }

    func handleRouteUnavailable() {
        pause()
    }
}
