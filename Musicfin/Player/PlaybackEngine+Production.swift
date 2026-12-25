import Foundation
import Network

/// エンジンを実機の再生器・オーディオセッション・Jellyfin へつなぐ。
///
/// iOS 専用の型への依存をここに閉じ込め、エンジン本体を macOS の単体テストで動かせるようにする。
extension PlaybackEngine {
    convenience init() {
        self.init(
            driver: AVQueuePlayerDriver(),
            audioSession: AudioSessionManager(),
            networkMonitor: SystemNetworkPathMonitor()
        )
    }

    /// ログイン状態が変わったときに呼ぶ。未ログインなら再生を止める。
    func configure(client: JellyfinClient?) {
        guard let client, client.isAuthenticated, let userID = client.userID else {
            configureDependencies(streamResolver: nil, reportingClient: nil, nowPlaying: nil)
            return
        }
        // リモートコマンドは登録のたびに積み重なるため、既にあるものを使い回す。
        let center = (nowPlaying as? NowPlayingCenter) ?? makeNowPlayingCenter()
        center.updateClient(client)
        configureDependencies(
            account: PlaybackAccount(serverURL: client.serverURL, userID: userID),
            streamResolver: client, reportingClient: client, nowPlaying: center)
    }

    private func makeNowPlayingCenter() -> NowPlayingCenter {
        let commands = makeRemoteCommands()
        return NowPlayingCenter(
            commands: .init(
                play: commands.play,
                pause: commands.pause,
                toggle: commands.toggle,
                next: commands.next,
                previous: commands.previous,
                seek: commands.seek
            ))
    }
}

/// `NWPathMonitor` で経路の変化を知らせる。
@MainActor
final class SystemNetworkPathMonitor: NetworkPathMonitoring {
    var onCellularChange: ((Bool) -> Void)?

    private let monitor = NWPathMonitor()

    func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            let isCellular = path.usesInterfaceType(.cellular)
            Task { @MainActor [weak self] in self?.onCellularChange?(isCellular) }
        }
        monitor.start(queue: DispatchQueue(label: "jp.qleap.musicfin.pathMonitor"))
    }

    deinit {
        monitor.cancel()
    }
}

// `PlaybackReportingClient` への準拠は、報告の送信処理と同じ JellyfinClient+Music.swift にある。
nonisolated extension JellyfinClient: PlaybackStreamResolving {}

extension NowPlayingCenter: PlaybackNowPlayingSink {}
