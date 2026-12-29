import Foundation
import Network

/// エンジンを実機の再生器・オーディオセッション・Jellyfin へつなぐ。
///
/// iOS 専用の型への依存をここに閉じ込め、エンジン本体を macOS の単体テストで動かせるようにする。
extension PlaybackEngine {
    convenience init(queuePersistence: (any PlaybackQueuePersisting)? = FilePlaybackQueueStore.shared) {
        let networkMonitor = SystemNetworkPathMonitor()
        self.init(
            driver: AVQueuePlayerDriver(),
            audioSession: AudioSessionManager(),
            networkMonitor: networkMonitor,
            queuePersistence: queuePersistence
        )
        networkMonitor.onConnectivityChange = { [weak self] in self?.handleConnectivityChange($0) }
    }

    /// ログイン状態が変わったときに呼ぶ。未ログインなら再生を止める。`localAudio` にある曲は通信せずに再生する。
    func configure(client: JellyfinClient?, localAudio: (any LocalAudioProviding)? = nil) {
        guard let client, client.isAuthenticated, let userID = client.userID else {
            configureDependencies(streamResolver: nil, reportingClient: nil, nowPlaying: nil)
            return
        }
        // 作り直すとロック画面の表示とリモートコマンドの登録が途切れるため、既にあるものを使い回す。
        let center = (nowPlaying as? NowPlayingCenter) ?? makeNowPlayingCenter()
        center.updateClient(client)
        let resolver: any PlaybackStreamResolving =
            if let localAudio { LocalFirstStreamResolver(local: localAudio, remote: client) } else { client }
        configureDependencies(
            account: PlaybackAccount(serverURL: client.serverURL, userID: userID),
            streamResolver: resolver, reportingClient: client, nowPlaying: center)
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
    var onConnectivityChange: ((_ isConnected: Bool) -> Void)?
    /// 後からつないだ受け手にも、次の経路の変化を待たずに今の状態を届ける。
    var onExpensiveChange: ((Bool) -> Void)? {
        didSet { onExpensiveChange?(isExpensive) }
    }

    private let monitor = NWPathMonitor()
    private var isExpensive = false

    func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            let isConnected = path.status == .satisfied
            let isCellular = path.usesInterfaceType(.cellular)
            let isExpensive = path.isExpensive
            Task { @MainActor [weak self] in
                // 圏外では回線の種別を持たない。Wi-Fi に変わったと誤解して、先読み済みの曲を捨てさせない。
                if isConnected {
                    self?.isExpensive = isExpensive
                    // テザリングへ移るとき、セルラーでないという知らせだけで一瞬でもダウンロードが再開しないよう先に伝える。
                    self?.onExpensiveChange?(isExpensive)
                    self?.onCellularChange?(isCellular)
                }
                self?.onConnectivityChange?(isConnected)
            }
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

/// Jellyfin と画像の読み込みへの依存をここに置き、`NowPlayingCenter` 本体から切り離す。
extension NowPlayingCenter {
    convenience init(commands: Commands) {
        self.init(
            commands: commands,
            infoStore: SystemNowPlayingInfoStore(),
            commandRegistrar: SystemRemoteCommandRegistrar(),
            artworkLoader: { reference in
                let request = ArtworkRequest(
                    url: reference.url, authorization: reference.authorization, cacheScope: reference.cacheScope)
                return try? await ArtworkLoader.shared.image(for: request).get()
            }
        )
    }

    func updateClient(_ client: JellyfinClient) {
        // 画面側と同じ認証と寸法の段に揃え、大きなアートワークの保存済み画像と進行中の取得を分け合う。
        // 利用者の印は `ArtworkRequest(item:client:size:)` と同じ形にしないと、同じ画像を二重に取得して保存する。
        let scope = client.userID.map { "\(client.serverURL.absoluteString)|\($0)" }
        updateArtworkProvider { item in
            ArtworkRequest(item: item, client: client, size: 600)
                .map { ArtworkReference(url: $0.url, authorization: $0.authorization, cacheScope: scope) }
        }
    }
}
