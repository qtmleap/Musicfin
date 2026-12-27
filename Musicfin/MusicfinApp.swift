import Foundation
import QuantumLeapUpdates
import SwiftUI

@main
struct MusicfinApp: App {
    @State private var auth: AuthStore
    @State private var library: LibraryStore
    @State private var player: PlaybackEngine
    @State private var settings: PlaybackSettings
    @State private var session: AppSessionCoordinator

    private let defaults: UserDefaults

    init() {
        let storage = Self.makeStorage()
        let library = LibraryStore()
        let player = Self.makePlayer()
        defaults = storage.defaults
        _auth = State(initialValue: storage.auth)
        _library = State(initialValue: library)
        _player = State(initialValue: player)
        _settings = State(initialValue: PlaybackSettings(defaults: storage.defaults))
        // 画面へ渡すものと同じ実体をつながないと、切り替えが画面に届かない。
        _session = State(
            initialValue: AppSessionCoordinator(auth: storage.auth, library: library, player: player))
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
            // 再起動をまたぐ設定の永続化を確かめるときだけ、2 回目の起動で残すよう明示させる。
            if !ProcessInfo.processInfo.arguments.contains("-UITestKeepStorage") {
                defaults.removePersistentDomain(forName: suite)
            }
            return (defaults, AuthStore(defaults: defaults, tokenStorage: UITestTokenStorage(suite: suite)))
        }
        #endif
        return (.standard, AuthStore())
    }

    /// ヘッドレス VM 上の Simulator では実音声出力の引き込みが詰まり、再生位置が進まないことがある。
    /// UI テスト時だけ、音声 URL の成否を確かめて時計で進む再生器に差し替える。
    /// 実際の再生を確かめるテストは `-UITestRealPlayback` を足し、配布版と同じ構成で動かす。
    private static func makePlayer() -> PlaybackEngine {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-UITestIsolatedSession"), !arguments.contains("-UITestRealPlayback") {
            return PlaybackEngine(
                driver: UITestPlaybackDriver(),
                audioSession: AudioSessionManager(backend: UITestAudioSessionBackend())
            )
        }
        #endif
        return PlaybackEngine()
    }

    private var isShowingConnectionAdvice: Binding<Bool> {
        Binding(get: { auth.connectionAdvice != nil }, set: { if !$0 { auth.connectionAdvice = nil } })
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if auth.isSignedIn {
                    RootView()
                } else {
                    LoginView()
                        .alert("サーバーに接続できませんでした。", isPresented: isShowingConnectionAdvice) {
                            Button("閉じる", role: .cancel) {}
                        } message: {
                            Text(auth.connectionAdvice ?? "")
                        }
                }
            }
            .environment(auth)
            .environment(library)
            .environment(player)
            .environment(settings)
            // 画面側の `@AppStorage` も同じ保存先に向け、UI テストが実際の設定に触れないようにする。
            .defaultAppStorage(defaults)
            .quantumLeapUpdates(countryCode: StorefrontCountry.current)
            .task { session.start(settings: settings) }
            .onChange(of: auth.client) { session.applyCurrentSession() }
        }
    }
}

#if DEBUG
/// UI テストのトークンを実際の Keychain に触れさせないための保存先。
/// 代役サーバーの使い捨ての値しか入らないので、再起動後も残せるよう設定と同じ専用の保存先に置く。
private nonisolated struct UITestTokenStorage: TokenStorage {
    let suite: String

    private var defaults: UserDefaults? { UserDefaults(suiteName: suite) }

    func get(_ account: String) -> String? { defaults?.string(forKey: account) }

    @discardableResult
    func set(_ value: String?, for account: String) -> Bool {
        guard let defaults else { return false }
        defaults.set(value, forKey: account)
        return true
    }

    @discardableResult
    func remove(_ account: String) -> Bool { set(nil, for: account) }
}
#endif
