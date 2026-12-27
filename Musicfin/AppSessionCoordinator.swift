import Foundation

/// ログイン状態の変化を、ライブラリ・ダウンロード・再生エンジンへ伝える。
///
/// どれかへの伝達が漏れると、前のアカウントの一覧や再生が次の利用者に残る。
/// 画面を起動せずにストアをまたいだ切り替えを検証できるよう、`App` から切り離して持つ。
@MainActor
final class AppSessionCoordinator {
    private let auth: AuthStore
    private let library: LibraryStore
    private let player: PlaybackEngine
    private let downloads: DownloadStore?
    private var settings: PlaybackSettings?
    /// ログアウトした利用者のダウンロードの消去。終わるまで、保存先を次の接続先へ切り替えない。
    private(set) var downloadCleanup: Task<Void, Never>?

    init(auth: AuthStore, library: LibraryStore, player: PlaybackEngine, downloads: DownloadStore? = nil) {
        self.auth = auth
        self.library = library
        self.player = player
        self.downloads = downloads

        auth.onExplicitSignOut = { [weak self] in self?.eraseSignedOutAccount() }
        downloads?.onBeforeDeleteTracks = { [weak player] in player?.prepareForLocalFileDeletion(trackIDs: $0) }
        // Wi-Fi だけでダウンロードする設定のために、再生と同じ監視の結果を分け合う。
        player.onCellularChange = { [weak downloads] in downloads?.setCellularState($0) }
    }

    /// 起動時に一度だけ呼ぶ。復元した接続先は、他のログインと同じく `applyCurrentSession()` で伝わる。
    func start(settings: PlaybackSettings) {
        self.settings = settings
        // 音質は回線種別と組み合わせて曲ごとに決めるので、設定オブジェクトごとエンジンに渡す。
        player.configure(settings: settings)
        auth.restoreSession()
    }

    /// `auth.client` が変わるたびに呼ぶ。未ログインや別のアカウントなら、各ストアが前の中身を捨てて再生を止める。
    ///
    /// 失効でもここを通るので、端末のダウンロードやキューの控えは消さない。同じ利用者が戻れば続きから使える。
    func applyCurrentSession() {
        let client = auth.client
        library.configure(client: client)
        // 復元したキューの再生が保存済みの曲を見つけられるよう、再生エンジンより先に伝える。
        configureDownloads()
        player.configure(client: client, localAudio: downloads.map(DownloadedAudio.init))
    }

    private func configureDownloads() {
        guard let downloads, let settings else { return }
        guard let cleanup = downloadCleanup else {
            downloads.configure(client: auth.client, settings: settings)
            return
        }
        // 消す相手は今の接続先から決まる。先に切り替えると、ログアウトした利用者のファイルが残ってしまう。
        Task {
            await cleanup.value
            // 待つ間に次のログアウトが始まっていれば、そちらの消去を待つ印は残す。
            if downloadCleanup == cleanup { downloadCleanup = nil }
            // 待つ間にさらに切り替わっていることがあるので、最新の接続先を渡す。
            downloads.configure(client: auth.client, settings: settings)
        }
    }

    /// 利用者が自分でログアウトしたときだけ、認証情報が消える前に呼ばれる。端末にその人の曲や履歴を残さない。
    private func eraseSignedOutAccount() {
        let account = auth.client.flatMap { client in
            client.userID.map { PlaybackAccount(serverURL: client.serverURL, userID: $0) }
        }
        // 先に止めないと、接続先の変更で控えが書き直される。
        player.stop()
        player.clearPersistedState(for: account)
        URLCache.shared.removeAllCachedResponses()

        guard let downloads else { return }
        downloadCleanup = Task { [previous = downloadCleanup] in
            await previous?.value
            await downloads.eraseCurrentAccountDownloads()
            await downloads.storage.removeTemporaryFiles()
        }
    }
}

/// 再生エンジンとダウンロードの管理が互いを知らずに単体で組み立てられるよう、両方を知るここで結ぶ。
///
/// `DownloadStore` を別のファイルから直接準拠させると、`Sendable` の後付けとして今後の言語モードで拒まれる。
private nonisolated struct DownloadedAudio: LocalAudioProviding {
    let downloads: DownloadStore

    func localAudioURL(forTrackID trackID: String) async -> URL? {
        // 起動直後は一覧をまだ読んでいない。待たずに答えると、圏外では保存済みの曲まで再生に失敗する。
        await downloads.waitUntilLoaded()
        return await downloads.localAudioURL(forTrackID: trackID)
    }
}
