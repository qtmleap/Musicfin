import Foundation
import QuantumLeapUpdates
import SwiftUI

@main
struct MusicfinApp: App {
    @State private var auth = AuthStore()
    @State private var library = LibraryStore()
    @State private var player = PlaybackEngine()
    @State private var settings = PlaybackSettings()

    #if DEBUG
    init() {
        // UI テストが前の実行のログイン状態に左右されないよう、画面が保存値を読む前に消す。
        guard ProcessInfo.processInfo.arguments.contains("-UITestResetSession") else { return }
        Keychain.remove("auth.accessToken")
        for key in ["server.url", "auth.userId", "auth.userName"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
    #endif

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
