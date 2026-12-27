import Foundation

/// 再生の開始と停止。オーディオセッションの有効化が済むまで音を出さず、失敗は再生の失敗として見せる。
extension PlaybackEngine {
    /// 再生を始める唯一の入口。どの経路でもオーディオセッションの有効化と報告が漏れないようにする。
    ///
    /// iOS 27 の有効化は後から完了する。待たずに鳴らすと、設定前の経路で鳴ったり無音のまま進んだりする。
    func startPlaybackIfWanted() {
        startsAfterSeek = false
        guard wantsToPlay, activeHandle != nil else {
            syncPublishedState()
            return
        }
        let token = UUID()
        pendingActivation = token
        audioSession.activate { [weak self] error in self?.finishActivation(token, error: error) }
        // その場で完了する OS では、待ちの表示を挟まない。
        guard pendingActivation == token else { return }
        if actualState != .playing { actualState = .buffering }
        syncPublishedState()
        updateNowPlaying()
    }

    /// 待つ間の一時停止や曲の切り替えを、遅れて届いた完了で覆さない。
    private func finishActivation(_ token: UUID, error: (any Error)?) {
        guard pendingActivation == token else { return }
        pendingActivation = nil
        guard wantsToPlay, activeHandle != nil else { return }
        if let error {
            handlePlaybackFailure(message: error.localizedDescription)
            return
        }
        // 待つ間に位置が選ばれていたら、先に鳴らすと前の位置の音が漏れる。
        guard pendingSeekGeneration == nil else {
            startsAfterSeek = true
            return
        }
        driver.play()
        actualState = driver.timeControlState == .playing ? .playing : .buffering
        syncPublishedState()
        updateNowPlaying()
        reportPlaying(at: currentTime)
    }

    /// 利用者の一時停止と中断で共通の停止処理。
    func suspendPlayback() {
        wantsToPlay = false
        startsAfterSeek = false
        pendingActivation = nil
        driver.pause()
        if actualState == .playing || actualState == .buffering { actualState = .paused }
        syncPublishedState()
        guard ![.idle, .ended, .failed].contains(actualState) else { return }
        updateNowPlaying()
        guard activeHandle != nil else { return }
        reportProgress(at: currentTime, isPaused: true)
    }
}
