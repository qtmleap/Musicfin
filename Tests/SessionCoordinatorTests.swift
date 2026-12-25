import Foundation
import MediaPlayer
import Synchronization
import UIKit

/// 本物のストア同士をアプリと同じ `AppSessionCoordinator` でつなぎ、アカウントの切り替えが漏れなく伝わるかを検証する。
@main
struct SessionCoordinatorTests {
    static func main() async {
        // 待ちが解けない不具合はハングになるので、見張りで失敗にする。
        let watchdog = Task.detached {
            try await Task.sleep(for: .seconds(30))
            check(false, "時間切れ")
        }
        defer { watchdog.cancel() }

        let tests: [(Fixture) async -> Void] = [
            startsFromRestoredSession, { await switchesAccounts($0, bobLoadsFirst: true) },
            { await switchesAccounts($0, bobLoadsFirst: false) }, switchesAccountsInOneUpdate,
            keepsPlayingWhenTokenIsRenewed, recoversFromExpiredSession, keepsSessionWhenForbidden,
            clearsArtworkOnSignOut,
        ]
        for test in tests {
            let fixture = Fixture()
            await test(fixture)
            fixture.defaults.removePersistentDomain(forName: fixture.suite)
        }
        print("SessionCoordinator: restore, account switch, token renewal, 401, 403 and artwork cleanup passed")
    }

    // MARK: - 復元

    private static func startsFromRestoredSession(_ fixture: Fixture) async {
        let rig = Rig(fixture)
        rig.start()
        check(!rig.auth.isSignedIn, "保存がなければ未ログインのまま")
        await rig.library.loadHome()
        check(rig.library.homeState == .idle && rig.server.count(Rig.items) == 0, "未ログインでは取得しない")
        await rig.signIn(.alice)
        let relaunched = Rig(fixture)
        relaunched.start()
        check(relaunched.player.streamQuality == .lossless, "音質の設定を再生エンジンへ渡す")
        await relaunched.library.loadHome()
        await relaunched.play()
        check(relaunched.library.favoriteTracks.map(\.name) == ["Alice の曲"], "復元した接続先から取得する")
        check(relaunched.driver.urls.first?.contains("ApiKey=token-alice") == true, "復元した認証情報で再生する")
    }

    // MARK: - アカウントの切り替え

    /// 同じ曲 ID を両者が持つので、ID の違いでは古い結果を見分けられない。
    private static func switchesAccounts(_ fixture: Fixture, bobLoadsFirst: Bool) async {
        let rig = Rig(fixture)
        rig.start()
        await rig.signIn(.alice)
        await rig.loadLibrary()
        await rig.play()
        rig.driver.tick(12)
        check(MPNowPlayingInfoCenter.title == "Alice の曲", "切り替え前の再生情報")

        // 取得中のままログアウトし、成功と 401 の両方を B のログイン後まで遅らせる。
        let gate = Gate()
        rig.reply(as: .alice, gate: gate)
        rig.server.reply(Rig.items, .init(status: 401, gate: gate))
        rig.server.reply(Rig.stopped, .init(status: 401, gate: gate))
        let pending = [Rig.items, Rig.artists]
        let sent = pending.map(rig.server.count)
        let late = [
            Task { await rig.library.loadHome(force: true) }, Task { await rig.library.loadArtists(force: true) },
            Task { _ = await rig.library.tracks(for: MediaItem(id: "late", type: .playlist)) },
        ]
        await wait("A の取得が始まる") {
            zip(pending, sent).allSatisfy { rig.server.count($0) > $1 } && rig.server.count(Rig.latePlaylist) == 1
        }

        rig.auth.signOut()
        rig.deliverClientChange()
        rig.expectEmpty("ログアウト")
        await wait("A の停止を報告する") { rig.server.count(Rig.stopped) == 1 }

        await rig.signIn(.bob)
        rig.expectEmpty("B のログイン直後")
        if bobLoadsFirst {
            await rig.loadLibrary()
            await rig.play()
        }
        gate.open()
        for task in late { await task.value }
        if !bobLoadsFirst {
            rig.expectEmpty("A の遅れた応答")
            await rig.loadLibrary()
            await rig.play()
        }
        await rig.player.flushReporter()

        check(rig.library.homeState == .loaded, "A の 401 を B の失敗にしない")
        check(rig.library.favoriteTracks.map(\.name) == ["Bob の曲"], "B の曲だけを出す")
        check(rig.library.artists.map(\.name) == ["Bob の歌手"], "B の歌手だけを出す")
        check(
            rig.library.tracksByContainer.mapValues { $0.map(\.name) } == [Rig.playlist.id: ["Bob の曲"]],
            "B の収録曲だけを持つ")
        check(rig.auth.state == .signedIn(user: "bob") && rig.auth.lastError == nil, "A の 401 で B を締め出さない")
        check(rig.auth.sessionExpiredMessage == nil, "A の 401 を B に案内しない")
        check(rig.player.queue.map(\.name) == ["Bob の曲"] && rig.player.isPlaying, "B の再生を続ける")
        check(MPNowPlayingInfoCenter.title == "Bob の曲", "B の再生情報を出す")
        check(rig.driver.urls.last?.contains("ApiKey=token-bob") == true, "B の認証情報で再生する")
        check(rig.driver.queued == 1, "A の曲を再生器に残さない")
        await wait("B の認証情報で画像を取得する") {
            ArtworkLoader.shared.authorization.withLock { $0 } == rig.auth.client?.authorizationHeader
        }

        rig.expectStopReport(position: 12)
        let started = rig.server.requests(Rig.started)
        check(started.map(Rig.token) == ["token-alice", "token-bob"], "開始は 1 回ずつ報告する")
        let sessions = Set(started.compactMap { Rig.body($0)["PlaySessionId"] as? String })
        check(sessions.count == 2, "同じ曲でも再生のセッションは分ける")
    }

    /// `onChange` は 1 回の更新にまとめて届くことがあり、間のログアウトが見えないまま切り替わりうる。
    private static func switchesAccountsInOneUpdate(_ fixture: Fixture) async {
        let rig = Rig(fixture)
        rig.start()
        await rig.signIn(.alice)
        await rig.loadLibrary()
        await rig.play()
        rig.driver.tick(7)

        rig.auth.signOut()
        await rig.signIn(.bob)
        rig.expectEmpty("直接の切り替え")
        await rig.play()
        await wait("A の停止を報告する") { rig.server.count(Rig.stopped) > 0 }
        rig.expectStopReport(position: 7)
    }

    /// 同じ利用者の再ログインでは再生を途切れさせず、一覧だけを取り直せる状態へ戻す。
    private static func keepsPlayingWhenTokenIsRenewed(_ fixture: Fixture) async {
        let rig = Rig(fixture)
        rig.start()
        await rig.signIn(.alice)
        await rig.loadLibrary()
        await rig.play()
        await rig.signIn(.alice, token: "token-renewed")
        check(rig.player.isPlaying && rig.player.currentItem?.id == "track-1", "再生を続ける")
        check(rig.library.homeState == .idle && rig.library.favoriteTracks.isEmpty, "一覧は取り直す")
        await wait("再生中の曲の画像を新しい認証情報で取り直す") {
            ArtworkLoader.shared.authorization.withLock { $0 } == rig.auth.client?.authorizationHeader
        }
        check(rig.player.isPlaying && MPNowPlayingInfoCenter.title == "Alice の曲", "再生情報を出し続ける")
        rig.player.stop()
        await rig.player.flushReporter()
        check(rig.server.requests(Rig.stopped).map(Rig.token) == ["token-renewed"], "停止は新しい認証情報で 1 回")
    }

    // MARK: - 401 と 403

    /// 失効したトークンでは何をやり直しても通らないので、残さずに再ログインへ導く。
    private static func recoversFromExpiredSession(_ fixture: Fixture) async {
        let rig = Rig(fixture)
        let clears = Mutex(0)
        rig.auth.clearArtworkCache = { clears.withLock { $0 += 1 } }
        rig.start()
        await rig.signIn(.alice)
        await rig.play()
        for path in Rig.library { rig.server.reply(path, .init(status: 401)) }
        await rig.loadLibrary()
        await wait("失効を検出する") { !rig.auth.isSignedIn }
        rig.deliverClientChange()
        rig.expectEmpty("失効")
        check(rig.auth.sessionExpiredMessage != nil && rig.auth.lastError == nil, "失効として案内する")
        check(rig.auth.client?.serverURL.absoluteString == "https://example.com", "接続先は保つ")
        check(fixture.tokens.token == nil && rig.server.count("/Sessions/Logout") == 0, "トークンは端末から消すだけ")
        await wait("失効でも画像を消す") { clears.withLock { $0 } > 0 }
        await rig.signIn(.alice, token: "token-renewed")
        await rig.loadLibrary()
        await rig.play()
        let recovered = rig.library.homeState == .loaded && rig.auth.sessionExpiredMessage == nil
        check(recovered && rig.player.isPlaying, "一覧と再生が復旧し、案内を消す")
        check(rig.driver.urls.last?.contains("ApiKey=token-renewed") == true, "新しい認証情報で再生する")
        check(clears.withLock { $0 } == 1, "続けて届いた 401 は 1 回の失効にまとめる")
    }

    /// 権限不足は、ログインし直しても解消しない。
    private static func keepsSessionWhenForbidden(_ fixture: Fixture) async {
        let rig = Rig(fixture)
        rig.start()
        await rig.signIn(.alice)
        for path in Rig.library { rig.server.reply(path, .init(status: 403)) }
        await rig.loadLibrary()
        for _ in 0..<50 { await Task.yield() }  // 失敗に反応して積まれた処理があれば動かす。
        check(rig.library.homeState == .failed(JellyfinError.forbidden.localizedDescription), "一覧の失敗を伝える")
        check(rig.auth.isSignedIn && fixture.tokens.token == "token-alice", "ログインを保つ")
    }

    /// ログアウト後に前の利用者の画像が端末へ残らず、消す前に始まった取得も書き戻さない。
    private static func clearsArtworkOnSignOut(_ fixture: Fixture) async {
        let auth = await fixture.makeSignedInStore()
        let directory = URL(fileURLWithPath: fixture.suite + "-artwork")
        defer { try? FileManager.default.removeItem(at: directory) }
        let png = UIGraphicsImageRenderer(size: .init(width: 1, height: 1)).pngData { _ in }
        let (reached, gate) = (Gate(), Gate())
        let store = ArtworkDataStore(directory: directory) { request in
            if request.url?.path == "/late" {
                reached.open()
                await gate.wait()
            }
            return (png, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        func fetch(_ path: String) async -> Bool {
            let request = ArtworkRequest(url: URL(string: "https://example.com\(path)")!, authorization: "alice")
            return (try? await store.data(for: request).get()) == png
        }
        check(await fetch("/a"), "画像を取得する")
        let late = Task { await fetch("/late") }
        await reached.wait()
        check(await store.trackedBytes == png.count, "画像を保存する")
        auth.clearArtworkCache = { await store.clearAll() }
        auth.signOut()
        while await store.trackedBytes > 0 { await Task.yield() }
        gate.open()
        check(await late.value, "表示中の要求には画像を返す")
        let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path)
        check(files == [], "画像を残さない: \(files ?? [])")
    }

    private static func wait(_ message: String, line: UInt = #line, until condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            check(ContinuousClock.now < deadline, message, line: line)
            try? await Task.sleep(for: .milliseconds(1))
        }
    }
}

// MARK: - 環境

private enum Account: String {
    case alice
    case bob
}

/// アプリと同じ組み合わせ。偽物に替えるのは通信・保存先・再生器と、端末全体で共有される表示だけ。
private final class Rig {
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
    let coordinator: AppSessionCoordinator
    private var deliveredClient: JellyfinClient?
    var server: FakeServer { fixture.server }

    /// 同じ `fixture` から作り直すと、保存先とサーバーを引き継いだ再起動になる。
    init(_ fixture: Fixture) {
        self.fixture = fixture
        auth = fixture.makeStore()
        // 既定のままでは、実行中の Mac に保存された実際のキャッシュを消してしまう。
        auth.clearArtworkCache = {}
        player = PlaybackEngine(driver: driver, audioSession: FakeAudioSession())
        coordinator = AppSessionCoordinator(auth: auth, library: library, player: player)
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
        if auth.client == nil { check(await auth.connect(to: "example.com"), "準備の接続に失敗", line: line) }
        await auth.signIn(username: name, password: "pw")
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
private final class FakeDriver: PlaybackQueueDriver {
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

private final class FakeAudioSession: PlaybackAudioSession {
    var onInterruptionBegan: (() -> Void)?
    var onInterruptionEnded: ((_ shouldResume: Bool) -> Void)?
    var onRouteUnavailable: (() -> Void)?
    func activate() {}
}

// 最適化ビルドでも検証が消えないよう、`assert` を使わずに終了コードで失敗を伝える。
private nonisolated func check(_ condition: Bool, _ message: String, line: UInt = #line) {
    guard !condition else { return }
    FileHandle.standardError.write(Data("SessionCoordinatorTests:\(line) failed: \(message)\n".utf8))
    exit(1)
}
