import AVFoundation
import os

/// 端末のオーディオセッションへの操作。他アプリの音を止めずに、有効化の順序と失敗を検証できるようにする。
@MainActor
protocol AudioSessionBackend: AnyObject {
    func setCategory(
        _ category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        policy: AVAudioSession.RouteSharingPolicy
    ) throws
    func setActive(_ active: Bool) throws
}

@MainActor
final class SystemAudioSessionBackend: AudioSessionBackend {
    private let logger = Logger(subsystem: "jp.qleap.musicfin", category: "AudioSession")

    func setCategory(
        _ category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        policy: AVAudioSession.RouteSharingPolicy
    ) throws {
        try AVAudioSession.sharedInstance().setCategory(category, mode: mode, policy: policy)
    }

    func setActive(_ active: Bool) throws {
        guard active else {
            try AVAudioSession.sharedInstance().setActive(false)
            return
        }
        if #available(iOS 27.0, *) {
            // 有効化は時間がかかるため、メインスレッドを塞ぐ同期 API だとシミュレータの UI が固まる。
            let logger = logger
            AVAudioSession.sharedInstance().activate(options: []) { activated, error in
                guard !activated || error != nil else { return }
                let message = error?.localizedDescription ?? "不明なエラー"
                logger.error("オーディオセッションの有効化に失敗: \(message, privacy: .public)")
            }
            return
        }
        try AVAudioSession.sharedInstance().setActive(true)
    }
}

/// バックグラウンド再生・電話などによる中断・イヤホン抜き差しへの対応をまとめる。
@MainActor
final class AudioSessionManager: PlaybackAudioSession {
    /// 電話や他アプリの音声で中断されたときに呼ばれる。
    var onInterruptionBegan: (() -> Void)?
    /// 中断が終わったときに呼ばれる。再開の可否は、中断前に再生していたかを知るエンジンが決める。
    var onInterruptionEnded: ((_ shouldResume: Bool) -> Void)?
    /// イヤホンが外されたなど、直ちに一時停止すべきときに呼ばれる。
    var onRouteUnavailable: (() -> Void)?

    private let logger = Logger(subsystem: "jp.qleap.musicfin", category: "AudioSession")
    private let backend: any AudioSessionBackend
    private let cleanup = CleanupBox()

    /// 最初の読み込み中にイヤホンが外れても気づけるよう、有効化を待たずに監視を始める。
    /// 有効化は他アプリの音を止めるので、実際に再生するときまで行わない。
    init(backend: any AudioSessionBackend = SystemAudioSessionBackend()) {
        self.backend = backend
        registerObservers()
    }

    func activate() {
        do {
            // .playback にすることでサイレントスイッチを無視し、バックグラウンドでも鳴り続ける。
            try backend.setCategory(.playback, mode: .default, policy: .longFormAudio)
            try backend.setActive(true)
        } catch {
            logger.error("オーディオセッションの有効化に失敗: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func registerObservers() {
        // Notification 自体は Sendable ではないため、必要な値だけを取り出してから
        // メインアクターの処理に渡す。監視はこの型の `cleanup` が持つので、強く捕捉すると循環する。
        cleanup.observe(AVAudioSession.interruptionNotification) { [weak self] notification in
            let type = (notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            let optionsRaw = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            MainActor.assumeIsolated {
                self?.handleInterruption(type: type, optionsRaw: optionsRaw)
            }
        }

        cleanup.observe(AVAudioSession.routeChangeNotification) { [weak self] notification in
            let reason = (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
                .flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            MainActor.assumeIsolated {
                self?.handleRouteChange(reason: reason)
            }
        }
    }

    /// 再開できない終了も必ず伝え、エンジンが中断前の再生意図を持ち越さないようにする。
    /// セッションの再有効化は、一時停止中の曲まで他アプリの音を奪わないよう再生開始側に任せる。
    private func handleInterruption(type: AVAudioSession.InterruptionType?, optionsRaw: UInt) {
        switch type {
        case .began:
            onInterruptionBegan?()
        case .ended:
            onInterruptionEnded?(AVAudioSession.InterruptionOptions(rawValue: optionsRaw).contains(.shouldResume))
        default:
            break
        }
    }

    /// イヤホンやスピーカーの切り替え。取り外し時は Apple 純正アプリと同様に一時停止する。
    private func handleRouteChange(reason: AVAudioSession.RouteChangeReason?) {
        if reason == .oldDeviceUnavailable { onRouteUnavailable?() }
    }
}
