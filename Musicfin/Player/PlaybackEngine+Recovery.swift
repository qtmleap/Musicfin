import Foundation
import os

/// 再生の失敗・中断されたシーク・曲の切り替わりより遅れて届く失敗から、再試行できる状態へ戻す。
extension PlaybackEngine {
    /// 中断されたシークをやり直す回数。原因が続いているときに無限に繰り返さないための上限。
    static let seekRetryLimit = 2
    /// 次の曲がここまで進めば、前の曲の失敗はもう届かないとみなす。
    private static let departureGracePeriod: TimeInterval = 2

    // MARK: - 失敗

    /// 報告する位置が画面の位置と違うときだけ `position` を渡す。
    func handlePlaybackFailure(message: String, stoppedAt position: TimeInterval? = nil) {
        let trackID = activeTrackID
        finishCurrentTrackSession(at: position)
        enterFailedState(trackID: trackID, message: message)
    }

    func handleLoadFailure(message: String) {
        enterFailedState(trackID: currentItem?.id, message: message)
    }

    /// 次の曲へは進まず、止まった位置から再試行できる状態で止める。
    private func enterFailedState(trackID: String?, message: String) {
        logger.error("再生に失敗: \(message, privacy: .public)")
        invalidatePendingLoads()
        driver.pause()
        driver.removeAllItems()
        wantsToPlay = false
        resumeAfterInterruption = false
        pendingStartPosition = currentTime
        actualState = .failed
        setPlaybackError(trackID.map { PlaybackError(trackID: $0, message: message) })
        syncPublishedState()
        updateNowPlaying()
    }

    /// 曲を手放して一時停止する。次に再生するときは `position` から読み込み直す。
    func unloadPaused(at position: TimeInterval, keeping departed: DepartedItem? = nil) {
        activeHandle = nil
        activeTrackID = nil
        endedHandle = nil
        invalidatePendingLoads()
        driver.pause()
        clearDriver(keeping: departed)
        actualState = .paused
        setCurrentTime(position)
        pendingStartPosition = position
        syncPublishedState()
        updateNowPlaying()
    }

    // MARK: - 中断されたシーク

    /// 目的の位置へ届いていないので、成功と同じ扱いで鳴らしてはならない。
    func recoverInterruptedSeek(to target: TimeInterval, retriesLeft: Int) {
        guard let active = activeHandle else {
            pendingSeekGeneration = nil
            return
        }
        // 曲が離れた・終わった・壊れたことによる中断なら、やり直す相手がもういない。
        var isUnavailable = driver.currentItemHandle != active || endedHandle == active
        if case .failed? = driver.itemStatus(for: active) { isUnavailable = true }
        if isUnavailable {
            pendingSeekGeneration = nil
            reconcileTrackTransition()
            return
        }
        if retriesLeft > 0 {
            // 再生開始の予定（`startsAfterSeek`）はそのまま引き継がれる。
            seekDriver(to: target, startingAfterwards: false, retriesLeft: retriesLeft - 1)
            return
        }

        logger.error("シークが完了しませんでした")
        pendingSeekGeneration = nil
        let actual = driver.currentItemTime
        if !wantsToPlay {
            // 装填したまま残すと、次の再生が選んだ位置と違うところから始まる。
            finishCurrentTrackSession(at: actual)
            unloadPaused(at: target)
        } else if startsAfterSeek {
            handlePlaybackFailure(message: String(localized: "不明なエラー"), stoppedAt: actual)
        } else {
            // 音は元の位置で鳴り続けているので、表示と報告をそちらへ戻す。
            if let actual { setCurrentTime(actual) }
            updateNowPlaying()
            reporter?.progress(itemID: activeTrackID, position: currentTime, isPaused: !isPlaying)
            handleTimeControlStateChange(driver.timeControlState)
        }
    }

    // MARK: - 遅れて届く失敗

    /// 曲末の通知を受けずに離れた曲は、完奏か失敗かがまだ分からない。通知で確かめられた曲なら `nil`。
    func unconfirmedDeparture(of handle: UUID) -> DepartedItem? {
        guard endedHandle != handle, driver.currentItemHandle != handle, let entry = currentEntry else { return nil }
        return DepartedItem(handle: handle, entryID: entry.entryID, position: currentTime)
    }

    /// 離れた曲の停止として報告する位置。曲末の通知で確認できたときだけ完奏として報告する。
    var departurePosition: TimeInterval {
        endedHandle == activeHandle ? naturalEndPosition : currentTime
    }

    /// 自然に曲が終わったときの報告位置。再生器が次の曲へ進んだ後の尺は、終わった曲のものではない。
    private var naturalEndPosition: TimeInterval {
        if let metadataDuration = currentItem?.duration, metadataDuration > 0 { return metadataDuration }
        guard driver.currentItemHandle == activeHandle, duration > 0 else { return currentTime }
        return duration
    }

    /// 再生器を空にしつつ、失敗が遅れて届きうる曲だけは見分けられるように残す。
    func clearDriver(keeping departed: DepartedItem?) {
        driver.removeAllItems(keeping: departed?.handle)
        departedItem = departed
    }

    func forgetDepartedItem() {
        guard let departed = departedItem else { return }
        departedItem = nil
        driver.retire(handle: departed.handle)
    }

    func forgetDepartedItem(afterPlaying seconds: TimeInterval) {
        if seconds >= Self.departureGracePeriod { forgetDepartedItem() }
    }

    /// 完奏とみなして次へ進んだ後に失敗と分かったので、その曲へ戻して再試行できるようにする。
    func handleDepartedItemFailure(message: String) {
        // 待つ間にキューが編集されていることがあるので、位置は要素の ID で探し直す。
        guard let departed = departedItem,
            let index = queueEntries.firstIndex(where: { $0.entryID == departed.entryID })
        else {
            forgetDepartedItem()
            return
        }
        finishCurrentTrackSession()
        setCurrentIndex(index)
        setCurrentTime(departed.position)
        enterFailedState(trackID: queueEntries[index].item.id, message: message)
    }
}
