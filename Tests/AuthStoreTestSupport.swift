import Foundation
import Synchronization

/// パスごとに決めた応答を順に返す代役。最後の応答は使い切らずに繰り返す。
nonisolated final class FakeServer: JellyfinTransport {
    struct Reply: Sendable {
        var status = 200
        var body = ""
        var error: URLError?
        /// 応答を保留する門。取り消しを無視して待ち、遅れて届く応答を再現する。
        var gate: Gate?
    }

    private struct State {
        var replies: [String: [Reply]] = [:]
        var requests: [URLRequest] = []
    }

    private let state = Mutex(State())

    func reply(_ path: String, _ replies: Reply...) { state.withLock { $0.replies[path] = replies } }

    /// 経路だけでは方法や秘密の取り違えに気付けないので、要求を丸ごと残す。
    func requests(_ path: String) -> [URLRequest] {
        state.withLock { $0.requests.filter { $0.url?.path == path } }
    }

    func count(_ path: String) -> Int { requests(path).count }

    func data(for request: URLRequest, isReport: Bool) async throws -> (Data, URLResponse) {
        guard let url = request.url else { throw URLError(.badURL) }
        let reply = state.withLock { state -> Reply? in
            state.requests.append(request)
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

nonisolated final class Gate: Sendable {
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

nonisolated final class FakeTokenStorage: TokenStorage {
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
final class Fixture {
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

// 最適化ビルドでも検証が消えないよう、`assert` を使わずに終了コードで失敗を伝える。
nonisolated func expect(_ condition: Bool, _ message: String, line: UInt = #line) {
    guard condition else { fail(message, line: line) }
}

nonisolated func fail(_ message: String, line: UInt) -> Never {
    FileHandle.standardError.write(Data("AuthStoreTests:\(line) failed: \(message)\n".utf8))
    exit(1)
}
