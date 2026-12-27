import Foundation
import os

/// 再生の失敗・中断されたシーク・曲の切り替わりより遅れて届く失敗から、再試行できる状態へ戻す。
extension PlaybackEngine {
    /// 完奏か失敗かが分からないまま再生器から離れた曲。失敗が遅れて届いたら、この曲へ戻す。
    struct DepartedItem {
        let handle: UUID
        let entryID: UUID
        let position: TimeInterval
        let isLocalFile: Bool
    }

    /// 回線の途切れで止まった曲を、つながり直したときに自動で鳴らし直すための控え。
    struct NetworkRecovery {
        var isConnected = true
        /// つながり直したら鳴らし直すか。
        var awaitsConnection = false
        /// 再生を望まれたまま失敗した時刻。
        var failedAt: ContinuousClock.Instant?
        /// 音が進まないまま続けて自動で再試行した回数。
        var retries = 0
        /// つながっていると知らされたまま失敗した曲を、その場で鳴らし直した時刻。
        var retriedWhileConnectedAt: ContinuousClock.Instant?

        /// 音が進んだので、次に途切れたら新しい失敗として数え直す。
        ///
        /// 切断を伴わない再試行には歯止めになる出来事がない。同じ位置で切れ続けるサーバーを相手に
        /// 少し鳴っては失敗する繰り返しにならないよう、しばらく持ちこたえるまでは次を許さない。
        mutating func noteProgress(at now: ContinuousClock.Instant) {
            retries = 0
            if let last = retriedWhileConnectedAt, last.duration(to: now) >= PlaybackEngine.connectedRetryInterval {
                retriedWhileConnectedAt = nil
            }
        }

        /// 接続の有無は再生の操作とは関係なく続くので残す。
        mutating func reset() { self = NetworkRecovery(isConnected: isConnected) }
    }

    /// 1 つの失敗に対して自動で再試行する回数。回線が不安定なときに延々と繰り返さないための上限。
    private static let networkRetryLimit = 2
    /// 失敗より後に届いた切断を、その失敗の原因とみなす幅。
    private static let disconnectionNoticeDelay: Duration = .seconds(10)
    /// つながったままの失敗に対して、次の自動の再試行を許すまでの間隔。
    static let connectedRetryInterval: Duration = .seconds(30)

    /// 中断されたシークをやり直す回数。原因が続いているときに無限に繰り返さないための上限。
    static let seekRetryLimit = 2
    /// 次の曲がここまで進めば、前の曲の失敗はもう届かないとみなす。
    private static let departureGracePeriod: TimeInterval = 2

    // MARK: - 失敗

    func handleItemFailed(_ handle: UUID, message: String, isTransientNetworkError: Bool = false) {
        if handle == activeHandle {
            handlePlaybackFailure(message: message, isTransientNetworkError: isTransientNetworkError)
        } else if let next = lookahead, handle == next.handle {
            let canStream = rejectLocalFile(of: next.trackID, isLocalFile: next.isLocalFile)
            discardLookahead()
            // 曲末で昇格を待っていた、または既に進んでいた場合は、ここで読み込み直す。
            reconcileTrackTransition()
            // 曲末までに積み直せば、サーバーの配信でも継ぎ目なく続く。
            if canStream { refillLookahead() }
        } else if handle == departedItem?.handle {
            handleDepartedItemFailure(message: message, isTransientNetworkError: isTransientNetworkError)
        }
    }

    func handleDriverFailure(_ handle: UUID, message: String) {
        handleItemFailed(
            handle, message: message, isTransientNetworkError: driver.isTransientNetworkError(for: handle))
    }

    /// 報告する位置が画面の位置と違うときだけ `position` を渡す。
    func handlePlaybackFailure(
        message: String, isTransientNetworkError: Bool = false, stoppedAt position: TimeInterval? = nil
    ) {
        let trackID = activeTrackID
        let canStream = rejectLocalFile(of: trackID, isLocalFile: activeIsLocalFile)
        finishCurrentTrackSession(at: position)
        if canStream {
            // 次はサーバーから取るので、同じ失敗を繰り返すことはない。止めて再試行を待つより、そのまま続ける。
            loadCurrentTrack(shouldPlay: wantsToPlay, initialPosition: currentTime)
            return
        }
        enterFailedState(trackID: trackID, message: message, isNetworkFailure: isTransientNetworkError)
        if isTransientNetworkError { retryWhileConnected() }
    }

    /// 端末のファイルで失敗した曲を覚え、次からサーバーの配信を使わせる。
    ///
    /// 圏外では代わりが無いので覚えない。つながった後にもう一度失敗すれば、そのとき切り替わる。
    /// - Returns: サーバーから聴き直せるか。
    private func rejectLocalFile(of trackID: String?, isLocalFile: Bool) -> Bool {
        guard isLocalFile, let trackID, networkRecovery.isConnected else { return false }
        logger.error("Unplayable local file: \(trackID, privacy: .public)")
        unplayableLocalTrackIDs.insert(trackID)
        return true
    }

    /// 圏外ではサーバーに頼れないので、一度失敗したファイルでも試す。再生器の一時的な不調だったこともある。
    func skipsLocalFile(for trackID: String) -> Bool {
        networkRecovery.isConnected && unplayableLocalTrackIDs.contains(trackID)
    }

    func handleLoadFailure(message: String, isNetworkFailure: Bool = false) {
        enterFailedState(trackID: currentItem?.id, message: message, isNetworkFailure: isNetworkFailure)
    }

    /// 失敗した曲を、止まった位置から読み込み直す。
    func retryCurrentTrack() {
        guard currentItem != nil else { return }
        resumeAfterInterruption = false
        loadCurrentTrack(shouldPlay: true, initialPosition: pendingStartPosition ?? 0)
    }

    func clearPlaybackError() {
        setPlaybackError(nil)
    }

    /// 次の曲へは進まず、止まった位置から再試行できる状態で止める。
    private func enterFailedState(trackID: String?, message: String, isNetworkFailure: Bool = false) {
        logger.error("再生に失敗: \(message, privacy: .public)")
        // 意図を下ろす前に、鳴らしたかった曲かどうかを確かめておく。
        if wantsToPlay { planNetworkRecovery(isNetworkFailure: isNetworkFailure) }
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

    // MARK: - 回線の復帰

    /// 接続の有無が変わったときに呼ぶ。同じ値が続けて届いても構わない。
    func handleConnectivityChange(_ isConnected: Bool) {
        guard isConnected != networkRecovery.isConnected else { return }
        networkRecovery.isConnected = isConnected
        guard isConnected else {
            if let failedAt = networkRecovery.failedAt, failedAt.duration(to: now()) < Self.disconnectionNoticeDelay {
                networkRecovery.awaitsConnection = true
            }
            return
        }
        // 新しい接続なので、この後に届く失敗にもその場の再試行を 1 回認める。
        networkRecovery.retriedWhileConnectedAt = nil
        retryAfterNetworkFailure()
    }

    /// 失敗は復帰の知らせより遅れて届くことがある。つながった後では次の知らせが来ないので、その場で 1 度だけ試す。
    private func retryWhileConnected() {
        guard networkRecovery.isConnected, networkRecovery.retriedWhileConnectedAt == nil else { return }
        networkRecovery.retriedWhileConnectedAt = now()
        retryAfterNetworkFailure()
    }

    /// 再試行は通常の読み込みとして走るので、停止・曲の選び直し・アカウントの変更でそのまま取り消される。
    private func retryAfterNetworkFailure() {
        let retries = networkRecovery.retries + 1
        guard networkRecovery.awaitsConnection, actualState == .failed, retries <= Self.networkRetryLimit
        else { return }
        let retriedWhileConnectedAt = networkRecovery.retriedWhileConnectedAt
        loadCurrentTrack(shouldPlay: true, initialPosition: pendingStartPosition ?? 0)
        // 読み込みは利用者の操作と同じ入口なので回数も消える。続けて失敗したときのために数え直す。
        networkRecovery.retries = retries
        networkRecovery.retriedWhileConnectedAt = retriedWhileConnectedAt
    }

    /// 通信が原因と分からない失敗もあるので、接続の有無とも照らす。回線と無関係な失敗は待たない。
    private func planNetworkRecovery(isNetworkFailure: Bool) {
        networkRecovery.failedAt = now()
        // 復帰直後の再試行の失敗は、回線がまだ落ち着いていないだけのことが多い。
        networkRecovery.awaitsConnection =
            isNetworkFailure || !networkRecovery.isConnected || networkRecovery.retries > 0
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
            reportProgress(at: currentTime, isPaused: !isPlaying)
            handleTimeControlStateChange(driver.timeControlState)
        }
    }

    // MARK: - 遅れて届く失敗

    /// 曲末の通知を受けずに離れた曲は、完奏か失敗かがまだ分からない。通知で確かめられた曲なら `nil`。
    func unconfirmedDeparture(of handle: UUID) -> DepartedItem? {
        guard endedHandle != handle, driver.currentItemHandle != handle, let entry = currentEntry else { return nil }
        return DepartedItem(
            handle: handle, entryID: entry.entryID, position: currentTime, isLocalFile: activeIsLocalFile)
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
    func handleDepartedItemFailure(message: String, isTransientNetworkError: Bool = false) {
        // 待つ間にキューが編集されていることがあるので、位置は要素の ID で探し直す。
        guard let departed = departedItem,
            let index = queueEntries.firstIndex(where: { $0.entryID == departed.entryID })
        else {
            forgetDepartedItem()
            return
        }
        // 別の曲へ進んだ後なので勝手には鳴らし直さず、再試行の行き先だけを変えておく。
        _ = rejectLocalFile(of: queueEntries[index].item.id, isLocalFile: departed.isLocalFile)
        finishCurrentTrackSession()
        setCurrentIndex(index)
        setCurrentTime(departed.position)
        enterFailedState(
            trackID: queueEntries[index].item.id, message: message, isNetworkFailure: isTransientNetworkError)
        if isTransientNetworkError { retryWhileConnected() }
    }
}
