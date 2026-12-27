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
    /// 結果は 1 度だけ返す。OS によっては後から届く。
    func activate(completion: @escaping @MainActor ((any Error)?) -> Void)
}

@MainActor
final class SystemAudioSessionBackend: AudioSessionBackend {
    func setCategory(
        _ category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        policy: AVAudioSession.RouteSharingPolicy
    ) throws {
        try AVAudioSession.sharedInstance().setCategory(category, mode: mode, policy: policy)
    }

    func activate(completion: @escaping @MainActor ((any Error)?) -> Void) {
        // この API は iOS 27 SDK で追加された。hosted runner の Xcode 26 でもコンパイルできるようにする。
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) {
            // 有効化は時間がかかるため、メインスレッドを塞ぐ同期 API だとシミュレータの UI が固まる。
            AVAudioSession.sharedInstance().activate(options: []) { @Sendable activated, error in
                let failure = error ?? (activated ? nil : AudioSessionActivationError())
                Task { @MainActor in completion(failure) }
            }
            return
        }
        #endif
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            completion(nil)
        } catch {
            completion(error)
        }
    }
}

/// OS の説明は利用者の助けにならないのでログにだけ残し、画面には対処を伝える。
nonisolated struct AudioSessionActivationError: LocalizedError {
    var errorDescription: String? {
        String(localized: "オーディオを開始できませんでした。通話やほかのアプリの再生を終了してから、もう一度お試しください。")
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

    /// 失敗を握りつぶすと、無音のまま再生中に見え続ける。必ず呼び出し元へ返す。
    func activate(completion: @escaping @MainActor ((any Error)?) -> Void) {
        let report: @MainActor ((any Error)?) -> Void = { [logger] error in
            guard let error else { return completion(nil) }
            logger.error("オーディオセッションの有効化に失敗: \(error.localizedDescription, privacy: .public)")
            completion(AudioSessionActivationError())
        }
        do {
            // .playback にすることでサイレントスイッチを無視し、バックグラウンドでも鳴り続ける。
            try backend.setCategory(.playback, mode: .default, policy: .longFormAudio)
        } catch {
            report(error)
            return
        }
        backend.activate(completion: report)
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
