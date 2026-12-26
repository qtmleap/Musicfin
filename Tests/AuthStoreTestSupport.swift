import Foundation
import JellyfinSDK
import Synchronization

/// パスごとに決めた応答を順に返す代役。最後の応答は使い切らずに繰り返す。
/// アプリの API と SDK の認証の両方の要求を受ける。
nonisolated final class FakeServer: JellyfinTransport, JellyfinSDK.JellyfinTransport {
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
        try await answer(request)
    }

    func data(for request: URLRequest, authorizer: JellyfinAuthInterceptor, scope: ServerScope)
        async throws -> (Data, HTTPURLResponse)
    {
        let (data, response) = try await answer(authorizer.authorized(request))
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, response)
    }

    private func answer(_ request: URLRequest) async throws -> (Data, URLResponse) {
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
    private struct State {
        var values: [String: String] = [:]
        var failsToSave = false
        /// 保存または削除だけを失敗させるキー。
        var unwritable: Set<String> = []
        var undeletable: Set<String> = []
    }

    private let state = Mutex(State())

    var values: [String: String] { state.withLock { $0.values } }
    /// 保存されているトークン。アカウントごとのキー名は SDK が決める。
    var token: String? { values.first { $0.key.hasPrefix("token:") }?.value }

    func failToSave(_ fails: Bool = true) { state.withLock { $0.failsToSave = fails } }
    func failToSave(only keys: Set<String>) { state.withLock { $0.unwritable = keys } }
    func failToRemove(only keys: Set<String>) { state.withLock { $0.undeletable = keys } }
    func get(_ account: String) -> String? { state.withLock { $0.values[account] } }
    func set(_ value: String?, for account: String) -> Bool {
        state.withLock { state in
            guard !state.failsToSave, !state.unwritable.contains(account) else { return false }
            state.values[account] = value
            return true
        }
    }

    func remove(_ account: String) -> Bool {
        state.withLock { state in
            guard !state.undeletable.contains(account) else { return false }
            state.values[account] = nil
            return true
        }
    }
}

/// 保存はできるが削除だけ失敗する保存先。
nonisolated final class UndeletableTokenStorage: TokenStorage {
    private let storage = FakeTokenStorage()

    var token: String? { storage.token }
    func get(_ account: String) -> String? { storage.get(account) }
    func set(_ value: String?, for account: String) -> Bool { storage.set(value, for: account) }
    func remove(_ account: String) -> Bool { false }
}

/// 1 件の検証に使う環境一式。利用者の設定や Keychain には触れず、保存先も一時ディレクトリに置く。
final class Fixture {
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
        server.reply(
            "/System/Info/Public", .init(body: #"{"Id":"server-1","ServerName":"Home","Version":"10.10.0"}"#))
        server.reply("/QuickConnect/Enabled", .init(body: "true"))
    }

    func makeStore(tokenStorage: (any TokenStorage)? = nil) -> AuthStore {
        let server = server
        return AuthStore(
            defaults: defaults, tokenStorage: tokenStorage ?? tokens,
            clientFactory: {
                JellyfinClient(serverURL: $0, deviceID: $1, accessToken: $2, userID: $3, transport: server)
            }, authTransport: server)
    }

    func makeSignedInStore(tokenStorage: (any TokenStorage)? = nil) async -> AuthStore {
        server.reply(Self.password, Self.authenticated)
        let store = makeStore(tokenStorage: tokenStorage)
        do {
            try await store.logIn(username: "alice", password: "pw")
        } catch {
            fail("準備のログインに失敗: \(error)", line: #line)
        }
        return store
    }
}

extension AuthStore {
    /// ログイン画面と同じ順で、サーバーの確認、認証、保存を行う。
    func logIn(to address: String = "example.com", username: String, password: String) async throws {
        let server = try await authProvider.discoverServer(rawInput: address)
        let session = try await authProvider.authenticate(
            serverURL: server.serverURL, serverInfo: server.info, username: username, password: password)
        try await signIn(with: session)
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
