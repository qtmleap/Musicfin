import Foundation
import QuantumLeapUpdates
import SwiftUI
import UIKit

@main
struct MusicfinApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var auth: AuthStore
    @State private var library: LibraryStore
    @State private var player: PlaybackEngine
    @State private var settings: PlaybackSettings
    @State private var session: AppSessionCoordinator
    @State private var downloads: DownloadStore
    /// 画面より長く持つ。生成時に、保存した曲の画像を通信なしで出す経路を画像の読み込みへ登録する。
    @State private var storageUsage: StorageUsageManager
    @Environment(\.scenePhase) private var scenePhase

    private let defaults: UserDefaults

    init() {
        let storage = Self.makeStorage()
        let library = LibraryStore()
        let player = Self.makePlayer(queue: storage.queue)
        let downloads = DownloadStore(storage: storage.downloads, transfer: storage.transfer)
        let settings = PlaybackSettings(defaults: storage.defaults)
        // 画面へ渡すものと同じ実体をつながないと、切り替えが画面に届かない。
        let session = AppSessionCoordinator(
            auth: storage.auth, library: library, player: player, downloads: downloads)
        // OS は画面を作らずに起動することがあるので、画面の表示を待たずに受け口を用意する。
        BackgroundDownloadSessionBridge.shared.onBackgroundSessionEvents = { identifier in
            Task { await session.handleBackgroundDownloads(identifier: identifier, settings: settings) }
        }
        defaults = storage.defaults
        _auth = State(initialValue: storage.auth)
        _library = State(initialValue: library)
        _player = State(initialValue: player)
        _settings = State(initialValue: settings)
        _downloads = State(initialValue: downloads)
        _storageUsage = State(initialValue: StorageUsageManager(downloads: downloads))
        _session = State(initialValue: session)
    }

    /// 端末に残すものの置き場所。
    private struct Storage {
        let defaults: UserDefaults
        let auth: AuthStore
        let downloads: DownloadDiskStorage
        let transfer: URLSessionDownloadTransferClient
        let queue: FilePlaybackQueueStore
    }

    /// 保存先は画面が最初の値を読む前に決まっていないといけないので、生成時にまとめて選ぶ。
    private static func makeStorage() -> Storage {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-UITestIsolatedSession") {
            let suite = "jp.qleap.musicfin.uitest"
            // 失敗時に標準の保存先へ逃がすと実際のログイン状態を書き換えるので、ここで止める。
            guard let defaults = UserDefaults(suiteName: suite) else {
                preconditionFailure("UI テスト用の保存先を作れない")
            }
            // ダウンロードと再生の控えも、実際の利用者のものとは別の場所へ置く。
            let base = URL.applicationSupportDirectory.appending(path: "MusicfinUITest", directoryHint: .isDirectory)
            let temporary = URL.cachesDirectory.appending(
                path: "MusicfinUITestDownloadTemp", directoryHint: .isDirectory)
            // 前の実行の値に結果が左右されないよう、専用の保存先だけを空にする。
            // 再起動をまたぐ設定の永続化を確かめるときだけ、2 回目の起動で残すよう明示させる。
            if !ProcessInfo.processInfo.arguments.contains("-UITestKeepStorage") {
                defaults.removePersistentDomain(forName: suite)
                try? FileManager.default.removeItem(at: base)
                try? FileManager.default.removeItem(at: temporary)
            }
            return Storage(
                defaults: defaults,
                auth: AuthStore(defaults: defaults, tokenStorage: UITestTokenStorage(suite: suite)),
                downloads: DownloadDiskStorage(baseDirectory: base, temporaryDirectory: temporary),
                // OS に任せた受信は次のテストの起動まで残るので、アプリと一緒に終わる受信を使う。
                transfer: URLSessionDownloadTransferClient(
                    configuration: URLSessionDownloadTransferClient.sessionConfiguration(),
                    stagingDirectory: base.appending(path: "DownloadStaging", directoryHint: .isDirectory)),
                queue: FilePlaybackQueueStore(baseDirectory: base))
        }
        #endif
        return Storage(
            defaults: .standard, auth: AuthStore(), downloads: .shared,
            transfer: URLSessionDownloadTransferClient(
                configuration: URLSessionDownloadTransferClient.backgroundSessionConfiguration()),
            queue: .shared)
    }

    /// ヘッドレス VM 上の Simulator では実音声出力の引き込みが詰まり、再生位置が進まないことがある。
    /// UI テスト時だけ、音声 URL の成否を確かめて時計で進む再生器に差し替える。
    /// 実際の再生を確かめるテストは `-UITestRealPlayback` を足し、配布版と同じ構成で動かす。
    private static func makePlayer(queue: FilePlaybackQueueStore) -> PlaybackEngine {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-UITestIsolatedSession"), !arguments.contains("-UITestRealPlayback") {
            return PlaybackEngine(
                driver: UITestPlaybackDriver(),
                audioSession: AudioSessionManager(backend: UITestAudioSessionBackend()),
                queuePersistence: queue
            )
        }
        #endif
        return PlaybackEngine(queuePersistence: queue)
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
            .environment(downloads)
            .environment(storageUsage)
            // 画面側の `@AppStorage` も同じ保存先に向け、UI テストが実際の設定に触れないようにする。
            .defaultAppStorage(defaults)
            .quantumLeapUpdates(countryCode: StorefrontCountry.current)
            .task {
                session.start(settings: settings)
                await storageUsage.applyArtworkCacheLimit(settings.artworkCacheLimit)
            }
            .onChange(of: auth.client) { session.applyCurrentSession() }
        }
        // 背景へ回った後はいつ終了されるか分からないので、そのときの再生位置をここで残す。
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await session.resumeInForeground(settings: settings) }
            } else {
                player.persistStateNow()
            }
        }
    }
}

/// 背景での受信の完了だけは SwiftUI に受け口が無いので、UIKit から受け取る。
private final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        BackgroundDownloadSessionBridge.shared.register(
            identifier: identifier, completionHandler: completionHandler)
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
