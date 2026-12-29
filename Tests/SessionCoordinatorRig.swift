import Foundation
import MediaPlayer
import Synchronization

// MARK: - 環境

enum Account: String {
    case alice
    case bob
}

/// アプリと同じ組み合わせ。偽物に替えるのは通信・保存先・再生器と、端末全体で共有される表示だけ。
final class Rig {
    static let items = "/Items"
    static let playlist = MediaItem(id: "playlist-1", type: .playlist)
    static let latePlaylist = "/Playlists/late/Items"
    static let artists = "/Artists/AlbumArtists"
    static let library = [items, artists, "/Playlists/playlist-1/Items"]
    static let started = "/Sessions/Playing"
    static let stopped = "/Sessions/Playing/Stopped"

    let fixture: Fixture
    let auth: AuthStore
    let library = LibraryStore()
    let driver = FakeDriver()
    let player: PlaybackEngine
    let downloads: DownloadStore?
    let transfer = FakeDownloadTransfer()
    let network = FakeNetworkPathMonitor()
    let queueStore: FilePlaybackQueueStore?
    let coordinator: AppSessionCoordinator
    private var deliveredClient: JellyfinClient?
    var server: FakeServer { fixture.server }

    /// 同じ `fixture` から作り直すと、保存先とサーバーを引き継いだ再起動になる。
    /// `media` を渡したときだけ、ダウンロードとキューの控えをその場所に残す。
    init(_ fixture: Fixture, media: URL? = nil, tokenStorage: (any TokenStorage)? = nil) {
        self.fixture = fixture
        auth = fixture.makeStore(tokenStorage: tokenStorage)
        // 既定のままでは、実行中の Mac に保存された実際のキャッシュを消してしまう。
        auth.clearArtworkCache = {}
        queueStore = media.map(FilePlaybackQueueStore.init(baseDirectory:))
        downloads = media.map { [transfer] in
            DownloadStore(
                storage: DownloadDiskStorage(
                    baseDirectory: $0, temporaryDirectory: $0.appending(path: "tmp", directoryHint: .isDirectory)),
                transfer: transfer, durationProbe: PassingDurationProbe())
        }
        player = PlaybackEngine(
            driver: driver, audioSession: FakeAudioSession(), networkMonitor: network, queuePersistence: queueStore)
        coordinator = AppSessionCoordinator(auth: auth, library: library, player: player, downloads: downloads)
        for path in [Self.started, Self.started + "/Progress", Self.stopped] { server.reply(path, .init()) }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    func start() {
        let settings = PlaybackSettings(defaults: fixture.defaults)
        settings.wifiQuality = .lossless
        coordinator.start(settings: settings)
        deliverClientChange()
    }

    /// `MusicfinApp` の `onChange(of: auth.client)` と同じく、値が変わったときだけ伝える。
    func deliverClientChange() {
        guard deliveredClient != auth.client else { return }
        deliveredClient = auth.client
        coordinator.applyCurrentSession()
    }

    func signIn(_ account: Account, token: String? = nil, line: UInt = #line) async {
        let name = account.rawValue
        let user = #"{"Id":"user-\#(name)","Name":"\#(name)"}"#
        server.reply(
            Fixture.password, .init(body: #"{"User":\#(user),"AccessToken":"\#(token ?? "token-\(name)")"}"#))
        reply(as: account)
        try? await auth.logIn(username: name, password: "pw")
        check(auth.state == .signedIn(user: name), "準備のログインに失敗", line: line)
        deliverClientChange()
    }

    func reply(as account: Account, gate: Gate? = nil) {
        let owner = account.rawValue.capitalized
        let track = page(#"{"Id":"track-1","Name":"\#(owner) の曲","Type":"Audio","RunTimeTicks":1000000000}"#)
        let artist = page(#"{"Id":"artist-1","Name":"\#(owner) の歌手","Type":"MusicArtist"}"#)
        for (path, body) in zip(Self.library + [Self.latePlaylist], [track, artist, track, track]) {
            server.reply(path, .init(body: body, gate: gate))
        }
    }

    private func page(_ item: String) -> String { #"{"Items":[\#(item)],"TotalRecordCount":1}"# }

    func loadLibrary(force: Bool = false) async {
        await library.loadHome(force: force)
        await library.loadArtists(force: force)
        await library.tracks(for: Self.playlist)
    }

    /// 一覧から選んだ曲を再生する。取得に失敗しているときは、保存済みの曲を選んだことにする。
    func play() async {
        player.play(items: [library.favoriteTracks.first ?? MediaItem(id: "track-1", type: .audio)])
        await player.loadTask?.value
    }

    func expectEmpty(_ context: String, line: UInt = #line) {
        let pages = LibraryFeed.allCases.map(library.page(for:))
        let isCleared = pages.allSatisfy { $0.items.isEmpty && $0.errorMessage == nil && !$0.isLoading }
        check(library.homeState == .idle && isCleared, "\(context)で曲を消す", line: line)
        let isEmpty = library.artists.isEmpty && library.tracksByContainer.isEmpty && library.lastPlayedAlbum == nil
        check(isEmpty, "\(context)で一覧を消す", line: line)
        check(player.queue.isEmpty && player.currentItem == nil, "\(context)でキューを消す", line: line)
        check(!player.isPlaying && player.currentTime == 0, "\(context)で再生を止める", line: line)
        check(player.playbackError == nil, "\(context)で再生の失敗を消す", line: line)
        check(driver.queued == 0 && !driver.isRunning, "\(context)で再生器を空にする", line: line)
        check(MPNowPlayingInfoCenter.default().nowPlayingInfo == nil, "\(context)で再生情報を消す", line: line)
    }

    /// A の停止は、A の認証情報と止まった位置で 1 回だけ届く。
    func expectStopReport(position: TimeInterval, line: UInt = #line) {
        let stops = server.requests(Self.stopped)
        check(stops.map(Self.token) == ["token-alice"], "停止は A として 1 回だけ報告する", line: line)
        let body = stops.first.map(Self.body) ?? [:]
        check(body["ItemId"] as? String == "track-1", "停止した曲", line: line)
        check((body["PositionTicks"] as? NSNumber)?.int64Value == position.ticks, "停止した位置", line: line)
        let start = server.requests(Self.started).first.map(Self.body) ?? [:]
        let session = start["PlaySessionId"] as? String
        check(session != nil && session == body["PlaySessionId"] as? String, "開始と同じセッション", line: line)
    }

    static func token(_ request: URLRequest) -> String? {
        request.value(forHTTPHeaderField: "Authorization")?.firstMatch(of: /Token="([^"]*)"/).map { String($0.1) }
    }

    static func body(_ request: URLRequest) -> [String: Any] {
        request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }
}

// MARK: - 偽物
final class FakeDriver: PlaybackQueueDriver {
    var onCurrentItemChange: ((UUID?) -> Void)?
    var onItemDidPlayToEnd: ((UUID) -> Void)?
    var onItemFailed: ((UUID, String) -> Void)?
    var onItemFailedToPlayToEnd: ((UUID, String) -> Void)?
    var onTimeUpdate: ((UUID, TimeInterval) -> Void)?
    var onTimeControlStateChange: ((PlaybackTimeControlState) -> Void)?
    private var handles: [UUID] = []
    private(set) var urls: [String] = []
    private(set) var isRunning = false
    var queued: Int { handles.count }
    var currentItemHandle: UUID? { handles.first }
    var currentItemDuration: TimeInterval? { nil }
    var currentItemTime: TimeInterval? { nil }
    var timeControlState: PlaybackTimeControlState { isRunning ? .playing : .paused }
    func itemStatus(for handle: UUID) -> PlaybackItemStatus? { handles.contains(handle) ? .readyToPlay : nil }
    func setActionAtItemEnd(_ action: PlaybackEndAction) {}
    func insert(url: URL, after previousHandle: UUID?) -> UUID? {
        handles.append(UUID())
        urls.append(url.absoluteString)
        return handles.last
    }
    func remove(handle: UUID) { handles.removeAll { $0 == handle } }
    func retire(handle: UUID) {}
    func removeAllItems(keeping handle: UUID?) { handles = [] }
    func play() { isRunning = true }
    func pause() { isRunning = false }
    func seek(to time: TimeInterval, completion: @escaping @MainActor (Bool) -> Void) { completion(true) }
    func tick(_ seconds: TimeInterval) { if let handle = handles.first { onTimeUpdate?(handle, seconds) } }
}

final class FakeAudioSession: PlaybackAudioSession {
    var onInterruptionBegan: (() -> Void)?
    var onInterruptionEnded: ((_ shouldResume: Bool) -> Void)?
    var onRouteUnavailable: (() -> Void)?
    func activate(completion: @escaping @MainActor ((any Error)?) -> Void) { completion(nil) }
}

final class FakeNetworkPathMonitor: NetworkPathMonitoring {
    var onCellularChange: ((Bool) -> Void)?
    var onExpensiveChange: ((Bool) -> Void)?
    func start() {}
}

// 最適化ビルドでも検証が消えないよう、`assert` を使わずに終了コードで失敗を伝える。
nonisolated func check(_ condition: Bool, _ message: String, line: UInt = #line) {
    guard !condition else { return }
    FileHandle.standardError.write(Data("SessionCoordinatorTests:\(line) failed: \(message)\n".utf8))
    exit(1)
}

/// 通信せずに、受け取ったことにした小さなファイルを置く。
nonisolated final class FakeDownloadTransfer: DownloadTransferClient {
    private struct State {
        var downloads = 0
        var purges: [String] = []
        var onPurge: (@Sendable () -> Void)?
    }

    private let state = Mutex(State())
    var downloads: Int { state.withLock { $0.downloads } }
    var purges: [String] { state.withLock { $0.purges } }

    /// 受信を止める瞬間に呼ぶ。後から確かめると、ファイルの消去とどちらが先だったか分からない。
    func onPurge(_ action: @escaping @Sendable () -> Void) { state.withLock { $0.onPurge = action } }

    func cancelAndPurgeAccount(accountDirectoryName: String) async {
        state.withLock { state in
            state.purges.append(accountDirectoryName)
            return state.onPurge
        }?()
    }

    func download(
        _ request: URLRequest, resumeData: Data?, to destination: URL,
        onProgress: @escaping @Sendable (_ received: Int64, _ expected: Int64) -> Void
    ) async throws -> DownloadTransferResult {
        state.withLock { $0.downloads += 1 }
        let data = Data("audio".utf8)
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: destination)
        return DownloadTransferResult(byteCount: Int64(data.count), fileExtension: "m4a")
    }

    func pause(destination: URL) {}
}

/// 置いたファイルは本物の音声ではないので、尺は期待どおりと答える。
nonisolated struct PassingDurationProbe: AudioDurationProbing {
    func verifyAudio(
        at fileURL: URL, fileExtension: String, expectedDuration: TimeInterval?
    ) async throws -> TimeInterval? { expectedDuration ?? 100 }
}

/// 再起動後に一度も解除されていない端末の Keychain。保存した値はあるのに読めない。
nonisolated final class LockableTokenStorage: TokenStorage {
    private let base: FakeTokenStorage
    private let isLocked = Mutex(true)

    init(_ base: FakeTokenStorage) { self.base = base }

    func unlock() { isLocked.withLock { $0 = false } }
    func get(_ account: String) -> String? { isLocked.withLock { $0 } ? nil : base.get(account) }
    func set(_ value: String?, for account: String) -> Bool { base.set(value, for: account) }
    func remove(_ account: String) -> Bool { base.remove(account) }
}
