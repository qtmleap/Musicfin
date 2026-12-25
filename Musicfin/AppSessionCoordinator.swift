import Foundation

/// ログイン状態の変化を、ライブラリと再生エンジンへ伝える。
///
/// 片方への伝達が漏れると、前のアカウントの一覧や再生が次の利用者に残る。
/// 画面を起動せずにストアをまたいだ切り替えを検証できるよう、`App` から切り離して持つ。
@MainActor
final class AppSessionCoordinator {
    private let auth: AuthStore
    private let library: LibraryStore
    private let player: PlaybackEngine

    init(auth: AuthStore, library: LibraryStore, player: PlaybackEngine) {
        self.auth = auth
        self.library = library
        self.player = player
    }

    /// 起動時に一度だけ呼ぶ。復元した接続先は、他のログインと同じく `applyCurrentSession()` で伝わる。
    func start(settings: PlaybackSettings) {
        // 音質は回線種別と組み合わせて曲ごとに決めるので、設定オブジェクトごとエンジンに渡す。
        player.configure(settings: settings)
        auth.restoreSession()
    }

    /// `auth.client` が変わるたびに呼ぶ。未ログインや別のアカウントなら、各ストアが前の中身を捨てて再生を止める。
    func applyCurrentSession() {
        let client = auth.client
        library.configure(client: client)
        player.configure(client: client)
    }
}
