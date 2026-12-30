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
    /// 最後に各ストアへ伝えた接続先。背景での起動と画面の両方から伝えても、同じものを二度は渡さない。
    private var appliedClient: JellyfinClient?

    init(auth: AuthStore, library: LibraryStore, player: PlaybackEngine, downloads: DownloadStore? = nil) {
        self.auth = auth
        self.library = library
        self.player = player
        self.downloads = downloads

        auth.onExplicitSignOut = { [weak self] in self?.eraseSignedOutAccount() }
        downloads?.onBeforeDeleteTracks = { [weak player] in player?.prepareForLocalFileDeletion(trackIDs: $0) }
        // Wi-Fi だけでダウンロードする設定のために、再生と同じ監視の結果を分け合う。
        // テザリングは音質の選び方を変えないので、再生エンジンを通さずダウンロードにだけ伝える。
        player.networkMonitor?.onExpensiveChange = { [weak downloads] in downloads?.setExpensiveNetworkState($0) }
        player.onCellularChange = { [weak downloads] in downloads?.setCellularState($0) }
    }

    /// 画面の表示と背景での起動のどちらが先でもよいよう、何度呼んでも準備は一度だけにする。
    /// 復元した接続先は、他のログインと同じく `applyCurrentSession()` で伝わる。
    func start(settings: PlaybackSettings) {
        if self.settings == nil {
            self.settings = settings
            // 音質は回線種別と組み合わせて曲ごとに決めるので、設定オブジェクトごとエンジンに渡す。
            player.configure(settings: settings)
        }
        // 再起動後に一度も解除されていない端末では、Keychain を読めずに復元できない。
        // まだ接続先が無いときだけやり直し、使用中やログアウト後のセッションには触れない。
        if auth.client == nil { auth.restoreSession() }
    }

    /// 画面に戻ったとき。
    func resumeInForeground(settings: PlaybackSettings) async {
        start(settings: settings)
        applyCurrentSession()
        await downloads?.handleForegroundResume()
    }

    /// 背景での受信が終わり、OS に起こされたとき。画面が無いまま起動していることがあり、画面側の復元には頼れない。
    func handleBackgroundDownloads(identifier: String, settings: PlaybackSettings) async {
        start(settings: settings)
        applyCurrentSession()
        // 完了を返すとすぐ止められるので、ログアウトした利用者の消去が残っていれば先に済ませる。
        await downloadCleanup?.value
        await downloads?.handleBackgroundSessionWakeup(identifier: identifier)
    }

    /// `auth.client` が変わるたびに呼ぶ。未ログインや別のアカウントなら、各ストアが前の中身を捨てて再生を止める。
    ///
    /// 失効でもここを通るので、端末のダウンロードやキューの控えは消さない。同じ利用者が戻れば続きから使える。
    func applyCurrentSession() {
        let client = auth.client
        guard client != appliedClient else { return }
        appliedClient = client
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
        // 消した後は、同じ接続先に戻っても改めて伝え直す。
        appliedClient = nil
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
