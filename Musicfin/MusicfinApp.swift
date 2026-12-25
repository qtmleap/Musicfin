import Foundation
import QuantumLeapUpdates
import SwiftUI

#if DEBUG
import Synchronization
#endif

@main
struct MusicfinApp: App {
    @State private var auth: AuthStore
    @State private var library = LibraryStore()
    @State private var player = PlaybackEngine()
    @State private var settings: PlaybackSettings

    private let defaults: UserDefaults

    init() {
        let storage = Self.makeStorage()
        defaults = storage.defaults
        _auth = State(initialValue: storage.auth)
        _settings = State(initialValue: PlaybackSettings(defaults: storage.defaults))
    }

    /// 保存先は画面が最初の値を読む前に決まっていないといけないので、生成時にまとめて選ぶ。
    private static func makeStorage() -> (defaults: UserDefaults, auth: AuthStore) {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-UITestIsolatedSession") {
            let suite = "jp.qleap.musicfin.uitest"
            // 失敗時に標準の保存先へ逃がすと実際のログイン状態を書き換えるので、ここで止める。
            guard let defaults = UserDefaults(suiteName: suite) else {
                preconditionFailure("UI テスト用の保存先を作れない")
            }
            // 前の実行の値に結果が左右されないよう、専用の保存先だけを空にする。
            defaults.removePersistentDomain(forName: suite)
            return (defaults, AuthStore(defaults: defaults, tokenStorage: UITestTokenStorage()))
        }
        #endif
        return (.standard, AuthStore())
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if auth.isSignedIn {
                    RootView()
                } else {
                    LoginView()
                }
            }
            .environment(auth)
            .environment(library)
            .environment(player)
            .environment(settings)
            // 画面側の `@AppStorage` も同じ保存先に向け、UI テストが実際の設定に触れないようにする。
            .defaultAppStorage(defaults)
            .quantumLeapUpdates(countryCode: "JP")
            .task {
                // 音質は回線種別と組み合わせて曲ごとに決めるので、設定オブジェクトごとエンジンに渡す。
                player.configure(settings: settings)
                auth.restoreSession()
            }
            .onChange(of: auth.client) { _, client in
                library.configure(client: client)
                player.configure(client: client)
            }
        }
    }
}

#if DEBUG
/// UI テストのトークンを実際の Keychain に触れさせないための、プロセス内だけの保存先。
private nonisolated final class UITestTokenStorage: TokenStorage {
    private let values = Mutex<[String: String]>([:])

    func get(_ account: String) -> String? { values.withLock { $0[account] } }

    @discardableResult
    func set(_ value: String?, for account: String) -> Bool {
        values.withLock { $0[account] = value }
        return true
    }

    @discardableResult
    func remove(_ account: String) -> Bool { set(nil, for: account) }
}
#endif
