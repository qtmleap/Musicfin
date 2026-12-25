import Foundation
import Synchronization

/// パスごとに決めた応答を順に返す代役。最後の応答は使い切らずに繰り返す。
private nonisolated final class FakeServer: JellyfinTransport {
    struct Reply: Sendable {
        var status = 200
        var body = ""
        var error: URLError?
        /// 応答を保留する門。取り消しを無視して待ち、遅れて届く応答を再現する。
        var gate: Gate?
    }

    private struct State {
        var replies: [String: [Reply]] = [:]
        var paths: [String] = []
    }

    private let state = Mutex(State())

    func reply(_ path: String, _ replies: Reply...) { state.withLock { $0.replies[path] = replies } }

    func count(_ path: String) -> Int { state.withLock { $0.paths.count { $0 == path } } }

    func data(for request: URLRequest, isReport: Bool) async throws -> (Data, URLResponse) {
        guard let url = request.url else { throw URLError(.badURL) }
        let reply = state.withLock { state -> Reply? in
            state.paths.append(url.path)
            guard let queued = state.replies[url.path], let first = queued.first else { return nil }
            if queued.count > 1 { state.replies[url.path]?.removeFirst() }
            return first
        }
        guard let reply else { throw URLError(.cannotConnectToHost) }
        await reply.gate?.wait()
        if let error = reply.error { throw error }
        let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: nil, headerFields: nil)
        return (Data(reply.body.utf8), response ?? URLResponse())
    }

    func playlistLines(for request: URLRequest, acceptingMIMETypes: Set<String>) async throws
        -> (lines: [String], response: HTTPURLResponse)?
    { nil }
}

private nonisolated final class Gate: Sendable {
    private let state = Mutex<(isOpen: Bool, waiters: [CheckedContinuation<Void, Never>])>((false, []))

    func wait() async {
        await withCheckedContinuation { continuation in
            let isOpen = state.withLock { state in
                if !state.isOpen { state.waiters.append(continuation) }
                return state.isOpen
            }
            if isOpen { continuation.resume() }
        }
    }

    func open() {
        let waiters = state.withLock { state in
            defer { state = (true, []) }
            return state.waiters
        }
        for waiter in waiters { waiter.resume() }
    }
}

private nonisolated final class FakeTokenStorage: TokenStorage {
    private let state = Mutex<(values: [String: String], failsToSave: Bool)>(([:], false))

    var token: String? { self.get("auth.accessToken") }

    func failToSave() { state.withLock { $0.failsToSave = true } }
    func get(_ account: String) -> String? { state.withLock { $0.values[account] } }
    func set(_ value: String?, for account: String) -> Bool {
        state.withLock { state in
            guard !state.failsToSave else { return false }
            state.values[account] = value
            return true
        }
    }

    func remove(_ account: String) -> Bool {
        state.withLock { $0.values[account] = nil }
        return true
    }
}

/// 1 件の検証に使う環境一式。利用者の設定や Keychain には触れず、保存先も一時ディレクトリに置く。
private final class Fixture {
    typealias Sleep = @Sendable (Duration) async throws -> Void

    static let initiate = "/QuickConnect/Initiate"
    static let poll = "/QuickConnect/Connect"
    static let exchange = "/Users/AuthenticateWithQuickConnect"
    static let password = "/Users/AuthenticateByName"
    static let authenticated = FakeServer.Reply(
        body: #"{"User":{"Id":"user-1","Name":"Alice"},"AccessToken":"token-1"}"#)

    let server = FakeServer()
    let tokens = FakeTokenStorage()
    let suite = FileManager.default.temporaryDirectory.path + "/musicfin-auth-store-tests-\(UUID().uuidString)"
    let defaults: UserDefaults

    init() {
        guard let defaults = UserDefaults(suiteName: suite) else { fail("保存先を作れない", line: #line) }
        self.defaults = defaults
        server.reply("/System/Info/Public", .init(body: #"{"ServerName":"Home","Version":"10.10.0"}"#))
    }

    func makeStore(sleep: @escaping Sleep = { _ in }) -> AuthStore {
        let server = server
        return AuthStore(
            defaults: defaults, tokenStorage: tokens,
            clientFactory: {
                JellyfinClient(serverURL: $0, deviceID: $1, accessToken: $2, userID: $3, transport: server)
            }, sleep: sleep)
    }

    func makeConnectedStore(sleep: @escaping Sleep = { _ in }) async -> AuthStore {
        let store = makeStore(sleep: sleep)
        expect(await store.connect(to: "example.com"), "準備の接続に失敗")
        return store
    }

    func makeSignedInStore() async -> AuthStore {
        server.reply(Self.password, Self.authenticated)
        let store = await makeConnectedStore()
        await store.signIn(username: "alice", password: "pw")
        return store
    }

    /// 1 回目の確認で承認される Quick Connect を用意する。
    func approveQuickConnect() {
        server.reply(Self.poll, .init(body: #"{"Authenticated":true}"#))
        server.reply(Self.exchange, Self.authenticated)
    }

    static func code(_ code: String) -> FakeServer.Reply {
        .init(body: #"{"Secret":"secret-\#(code)","Code":"\#(code)","Authenticated":false}"#)
    }
}

@main
struct AuthStoreTests {
    static func main() async {
        // 待ちが解けない不具合はハングになるので、見張りで失敗にする。
        let watchdog = Task.detached {
            try await Task.sleep(for: .seconds(30))
            fail("時間切れ", line: #line)
        }
        defer { watchdog.cancel() }

        normalizesServerURL()
        let tests: [(Fixture) async -> Void] = [
            connects, reportsSignInFailure, keepsNothingWhenTokenSaveFails, signsInRestoresAndSignsOut,
            requiresEverythingToRestore, quickConnectSucceeds, quickConnectSeparatesFailureFromCancellation,
            quickConnectDropsLateResponses, quickConnectRestartIgnoresOldTask,
        ]
        for test in tests {
            let fixture = Fixture()
            await test(fixture)
            fixture.defaults.removePersistentDomain(forName: fixture.suite)
        }
        print("AuthStore: URL validation, sign-in, persistence, restore and Quick Connect passed")
    }

    // MARK: - サーバー接続

    private static func normalizesServerURL() {
        let valid = [
            "example.com": "https://example.com", "  example.com\n": "https://example.com",
            "https://example.com///": "https://example.com", "example.com:8920/": "https://example.com:8920",
            "https://example.com/jellyfin/": "https://example.com/jellyfin",
            "http://127.0.0.1:8096": "http://127.0.0.1:8096",
            "web.example.com/webapp": "https://web.example.com/webapp",
        ]
        for (raw, expected) in valid {
            expect(AuthStore.normalize(raw)?.absoluteString == expected, "受理すべき URL: \(raw)")
        }
        let invalid = [
            "", " \n", "https://", "exam ple.com", "https://example.com/a b", "ftp://example.com", "file:///etc/hosts",
            "javascript://example.com", "https://user:pass@example.com", "user@example.com",
            "https://example.com/web", "https://example.com/web/index.html#!/home",
            "https://example.com/jellyfin/web/index.html", "https://example.com/Web/", "https://example.com?a=b",
            "https://example.com/#frag",
        ]
        for raw in invalid { expect(AuthStore.normalize(raw) == nil, "拒否すべき URL: \(raw)") }
    }

    private static func connects(_ fixture: Fixture) async {
        let store = fixture.makeStore()
        expect(await store.connect(to: "example.com/"), "接続できる")
        expect(store.serverName == "Home" && store.state == .signedOut && store.lastError == nil, "接続後の状態")
        expect(store.client?.serverURL.absoluteString == "https://example.com", "接続先")
        expect(store.client?.isAuthenticated == false, "接続しただけではログインしない")
        expect(fixture.defaults.string(forKey: "server.url") == "https://example.com", "接続先を保存する")

        fixture.server.reply("/System/Info/Public", .init(status: 500))
        let failed = fixture.makeStore()
        expect(await failed.connect(to: "other.example") == false, "サーバー障害では接続できない")
        expect(failed.state == .signedOut && failed.lastError != nil && failed.client == nil, "失敗後の状態")
        expect(fixture.defaults.string(forKey: "server.url") == "https://example.com", "失敗した接続先は保存しない")

        let requests = fixture.server.count("/System/Info/Public")
        expect(await failed.connect(to: "ftp://example.com") == false, "不正な URL には接続しない")
        expect(failed.lastError == JellyfinError.invalidServerURL.localizedDescription, "URL の誤りを伝える")
        expect(fixture.server.count("/System/Info/Public") == requests, "不正な URL へ要求を送らない")
    }

    // MARK: - ログイン

    private static func expectSignedIn(_ store: AuthStore, _ fixture: Fixture, line: UInt = #line) {
        expect(store.state == .signedIn(user: "Alice") && store.isSignedIn, "ログイン状態", line: line)
        expect(store.lastError == nil, "エラーを残さない", line: line)
        expect(store.client?.accessToken == "token-1" && store.client?.userID == "user-1", "認証情報", line: line)
        expect(fixture.tokens.token == "token-1", "トークンを保存する", line: line)
        expect(fixture.defaults.string(forKey: "auth.userId") == "user-1", "ユーザー ID を保存する", line: line)
        expect(fixture.defaults.string(forKey: "auth.userName") == "Alice", "ユーザー名を保存する", line: line)
        expect(fixture.defaults.string(forKey: "server.url") == "https://example.com", "接続先を保存する", line: line)
    }

    private static func expectNotSignedIn(_ store: AuthStore, _ fixture: Fixture, line: UInt = #line) {
        expect(!store.isSignedIn && store.state == .signedOut, "ログインしていない", line: line)
        expect(store.client?.isAuthenticated == false, "認証情報を持たない", line: line)
        expect(fixture.tokens.token == nil, "トークンを残さない", line: line)
        let user = ["auth.userId", "auth.userName"].compactMap(fixture.defaults.string(forKey:))
        expect(user.isEmpty, "ユーザー情報を残さない", line: line)
    }

    private static func reportsSignInFailure(_ fixture: Fixture) async {
        fixture.server.reply(Fixture.password, .init(status: 401))
        let store = await fixture.makeConnectedStore()
        await store.signIn(username: "alice", password: "wrong")
        expectNotSignedIn(store, fixture)
        expect(store.lastError == JellyfinError.unauthorized.localizedDescription, "認証の失敗を伝える")
    }

    /// 一部だけ保存すると、次回起動時に理由の分からないログアウトになる。
    private static func keepsNothingWhenTokenSaveFails(_ fixture: Fixture) async {
        fixture.server.reply(Fixture.password, Fixture.authenticated)
        fixture.server.reply(Fixture.initiate, Fixture.code("111111"))
        fixture.approveQuickConnect()
        fixture.tokens.failToSave()
        let store = await fixture.makeConnectedStore()
        let message = AuthStore.StorageError.tokenSaveFailed.localizedDescription

        await store.signIn(username: "alice", password: "pw")
        expectNotSignedIn(store, fixture)
        expect(store.lastError == message, "保存の失敗を伝える")

        store.startQuickConnect()
        expect(store.lastError == nil, "開始時に前回のエラーを消す")
        await store.waitForQuickConnectTask()
        expectNotSignedIn(store, fixture)
        expect(store.lastError == message && store.quickConnectCode == nil, "Quick Connect でも保存の失敗を伝える")
    }

    // MARK: - 復元とログアウト

    private static func signsInRestoresAndSignsOut(_ fixture: Fixture) async {
        let store = await fixture.makeSignedInStore()
        expectSignedIn(store, fixture)

        let restored = fixture.makeStore()
        restored.restoreSession()
        expectSignedIn(restored, fixture)
        expect(restored.client == store.client, "同じ端末 ID と認証情報で復元する")
        expect(restored.client?.deviceID == fixture.defaults.string(forKey: "device.id"), "端末 ID を保存する")
        restored.signOut()
        expectNotSignedIn(restored, fixture)
        let signedOut = store.client.map { JellyfinClient(serverURL: $0.serverURL, deviceID: $0.deviceID) }
        expect(restored.client == signedOut, "ログアウト後も接続先と端末 ID は保つ")
        let relaunched = fixture.makeStore()
        relaunched.restoreSession()
        expect(relaunched.state == .signedOut && relaunched.client == nil, "ログアウト後は復元しない")
    }

    private static func requiresEverythingToRestore(_ fixture: Fixture) async {
        let stored = ["server.url": "https://example.com", "auth.userId": "user-1"]
        for missing in ["server.url", "auth.userId", "token"] {
            for (key, value) in stored { fixture.defaults.set(key == missing ? nil : value, forKey: key) }
            _ = fixture.tokens.set(missing == "token" ? nil : "token-1", for: "auth.accessToken")
            let store = fixture.makeStore()
            store.restoreSession()
            expect(store.state == .signedOut && store.client == nil, "\(missing) がなければ復元しない")
        }
    }

    // MARK: - Quick Connect

    private static func quickConnectSucceeds(_ fixture: Fixture) async {
        fixture.server.reply(Fixture.initiate, Fixture.code("111111"))
        fixture.server.reply(
            Fixture.poll, .init(body: #"{"Authenticated":false}"#), .init(body: #"{"Authenticated":true}"#))
        fixture.server.reply(Fixture.exchange, Fixture.authenticated)
        let gate = Gate()
        let sleeps = Mutex<[Duration]>([])
        let store = await fixture.makeConnectedStore { duration in
            sleeps.withLock { $0.append(duration) }
            await gate.wait()
        }
        store.startQuickConnect()
        await wait("コードを提示する") { store.quickConnectCode == "111111" }
        expect(!store.isSignedIn, "承認されるまでログインしない")
        gate.open()
        await store.waitForQuickConnectTask()
        expectSignedIn(store, fixture)
        expect(store.quickConnectCode == nil, "コードを片付ける")
        expect(sleeps.withLock { $0 } == [.seconds(2), .seconds(2)], "2 秒間隔で確認する")
        expect(fixture.server.count(Fixture.poll) == 2, "承認されたら確認をやめる")
    }

    private static func quickConnectSeparatesFailureFromCancellation(_ fixture: Fixture) async {
        fixture.server.reply(Fixture.initiate, Fixture.code("111111"))
        // 後者は世代の確認に隠れず、取り消しの種類そのものが保たれることを確かめる。
        for (reply, isFailure) in [(FakeServer.Reply(status: 500), true), (.init(error: .init(.cancelled)), false)] {
            fixture.server.reply(Fixture.poll, reply)
            let store = await fixture.makeConnectedStore()
            store.startQuickConnect()
            await store.waitForQuickConnectTask()
            expect((store.lastError != nil) == isFailure, "失敗だけを伝え、取り消しは見せない")
            expect(store.quickConnectCode == nil, "無効になったコードを片付ける")
            expectNotSignedIn(store, fixture)
        }
    }

    /// 取り消しが間に合わず届いた応答は、失敗でも承認でも結果に反映しない。
    private static func quickConnectDropsLateResponses(_ fixture: Fixture) async {
        let lost = FakeServer.Reply(error: URLError(.networkConnectionLost))
        let cases: [(String, FakeServer.Reply, (AuthStore) -> Void)] = [
            (Fixture.poll, lost, { $0.cancelQuickConnect() }),
            (Fixture.exchange, Fixture.authenticated, { $0.signOut() }),
        ]
        for (path, reply, interrupt) in cases {
            let gate = Gate()
            var late = reply
            late.gate = gate
            fixture.server.reply(Fixture.initiate, Fixture.code("111111"))
            fixture.approveQuickConnect()
            fixture.server.reply(path, late)
            let store = await fixture.makeConnectedStore()
            let sent = fixture.server.count(path)
            store.startQuickConnect()
            let interrupted = await captureQuickConnectTask(of: store)
            await wait("\(path) を要求する") { fixture.server.count(path) > sent }
            interrupt(store)
            gate.open()
            await interrupted.value
            expectNotSignedIn(store, fixture)
            expect(store.lastError == nil && store.quickConnectCode == nil, "\(path) の遅れた応答を無視する")
        }
    }

    private static func quickConnectRestartIgnoresOldTask(_ fixture: Fixture) async {
        for var old in [FakeServer.Reply(status: 500), Fixture.code("111111")] {
            let oldGate = Gate()
            let pollGate = Gate()
            old.gate = oldGate
            fixture.server.reply(Fixture.initiate, old, Fixture.code("222222"))
            fixture.approveQuickConnect()
            let store = await fixture.makeConnectedStore { _ in await pollGate.wait() }
            let started = fixture.server.count(Fixture.initiate)
            store.startQuickConnect()
            let superseded = await captureQuickConnectTask(of: store)
            await wait("1 回目を始める") { fixture.server.count(Fixture.initiate) == started + 1 }
            store.startQuickConnect()
            await wait("2 回目のコードを提示する") { store.quickConnectCode == "222222" }
            oldGate.open()
            await superseded.value
            expect(store.quickConnectCode == "222222" && store.lastError == nil, "古い応答で上書きしない")
            pollGate.open()
            await store.waitForQuickConnectTask()
            expectSignedIn(store, fixture)
            store.signOut()
        }
    }

    // MARK: - 補助

    private static func wait(_ message: String, line: UInt = #line, until condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            guard ContinuousClock.now < deadline else { fail(message, line: line) }
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    /// 取り消しや再開始で `AuthStore` が手放す前に進行中の処理を掴み、その終わりを後から待てるようにする。
    private static func captureQuickConnectTask(of store: AuthStore) async -> Task<Void, Never> {
        var isWaiting = false
        // 印を付けてから待ちに入るまで中断しないので、印が見えた時点で対象を掴み終えている。
        let completion = Task {
            isWaiting = true
            await store.waitForQuickConnectTask()
        }
        while !isWaiting { await Task.yield() }
        return completion
    }
}

// 最適化ビルドでも検証が消えないよう、`assert` を使わずに終了コードで失敗を伝える。
private nonisolated func expect(_ condition: Bool, _ message: String, line: UInt = #line) {
    guard condition else { fail(message, line: line) }
}

private nonisolated func fail(_ message: String, line: UInt) -> Never {
    FileHandle.standardError.write(Data("AuthStoreTests:\(line) failed: \(message)\n".utf8))
    exit(1)
}
