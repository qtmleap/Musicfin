import Foundation
import Synchronization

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
            quickConnectDropsLateResponses, quickConnectRestartIgnoresOldTask, rejectsIncompleteAuthentication,
            rejectsQuickConnectWithoutSecret, cancelsSilently, signsOutEvenWhenTokenRemains,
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
        restored.signOut()
        expectNotSignedIn(restored, fixture)
        // 端末の状態は通信を待たずに戻すので、サーバーのトークンの無効化は後から届く。
        await wait("サーバーからもログアウトする") { fixture.server.count("/Sessions/Logout") > 0 }
        let headers = fixture.server.requests("/Sessions/Logout").map { $0.value(forHTTPHeaderField: "Authorization") }
        expect(headers == [store.client?.authorizationHeader], "ログアウトは元の認証情報で 1 回だけ送る")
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
        expectQuickConnectRequests(fixture, secret: "secret-111111", polls: 2)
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
            let finished = fixture.server.count(Fixture.exchange)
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
            // 1 回の開始につき確認も交換も 1 度なので、前の周回の分も含めて新しい秘密だけになる。
            expectQuickConnectRequests(
                fixture, secret: "secret-222222", initiations: started + 2, polls: finished + 1,
                exchanges: finished + 1)
            store.signOut()
        }
    }

    // MARK: - 欠落した応答と取り消し

    /// 欠けた応答を受け入れると、送れない認証情報のままログイン済みに見えてしまう。
    private static func rejectsIncompleteAuthentication(_ fixture: Fixture) async {
        let message = JellyfinError.unauthorized.localizedDescription
        fixture.server.reply(Fixture.initiate, Fixture.code("111111"))
        for body in [#"{"User":{"Id":"user-1","Name":"Alice"}}"#, #"{"AccessToken":"token-1"}"#] {
            fixture.approveQuickConnect()
            for path in [Fixture.password, Fixture.exchange] { fixture.server.reply(path, .init(body: body)) }
            let store = await fixture.makeConnectedStore()
            await store.signIn(username: "alice", password: "pw")
            expectNotSignedIn(store, fixture)
            expect(store.lastError == message, "欠けた応答を認証の失敗として伝える: \(body)")
            store.startQuickConnect()
            await store.waitForQuickConnectTask()
            expectNotSignedIn(store, fixture)
            expect(store.lastError == message && store.quickConnectCode == nil, "Quick Connect でも伝える: \(body)")
            // 失敗の後でも、同じ画面からそのままやり直せる。
            fixture.server.reply(Fixture.password, Fixture.authenticated)
            await store.signIn(username: "alice", password: "pw")
            expectSignedIn(store, fixture)
            store.signOut()
        }
    }

    private static func rejectsQuickConnectWithoutSecret(_ fixture: Fixture) async {
        fixture.server.reply(Fixture.initiate, .init(body: #"{"Code":"111111"}"#))
        let store = await fixture.makeConnectedStore()
        store.startQuickConnect()
        await store.waitForQuickConnectTask()
        expectNotSignedIn(store, fixture)
        let message = JellyfinError.unauthorized.localizedDescription
        expect(store.lastError == message && store.quickConnectCode == nil, "欠落を伝え、使えないコードは見せない")
        expect([Fixture.poll, Fixture.exchange].map(fixture.server.count) == [0, 0], "秘密なしで先へ進まない")
    }

    /// 取り消しは `URLSession` の種別でも、取り消し後に届いた通信エラーでも伝わる。どちらも失敗として見せない。
    private static func cancelsSilently(_ fixture: Fixture) async {
        for code in [URLError.Code.cancelled, .networkConnectionLost] {
            let fresh = fixture.makeStore()
            await cancel("/System/Info/Public", on: fixture, with: code) {
                expect(await fresh.connect(to: "other.example") == false, "取り消した接続は成功にしない")
            }
            expect(fresh.state == .signedOut && fresh.client == nil && fresh.lastError == nil, "未接続へ戻る")
            expect(fresh.savedServerURL != "https://other.example", "取り消した接続先は保存しない")

            fixture.server.reply("/System/Info/Public", .init(body: "{}"))
            let store = await fixture.makeConnectedStore()
            await cancel(Fixture.password, on: fixture, with: code) {
                await store.signIn(username: "alice", password: "pw")
            }
            expectNotSignedIn(store, fixture)
            expect(store.lastError == nil, "ログインの取り消しを失敗として見せない")
        }
    }

    /// 消せなかったトークンが残っても、ユーザー ID を消すことで復元されないのが現在の取り決め。
    private static func signsOutEvenWhenTokenRemains(_ fixture: Fixture) async {
        let (server, tokens) = (fixture.server, UndeletableTokenStorage())
        func makeStore() -> AuthStore {
            AuthStore(defaults: fixture.defaults, tokenStorage: tokens) {
                JellyfinClient(serverURL: $0, deviceID: $1, accessToken: $2, userID: $3, transport: server)
            }
        }
        server.reply(Fixture.password, Fixture.authenticated)
        let store = makeStore()
        expect(await store.connect(to: "example.com"), "準備の接続に失敗")
        await store.signIn(username: "alice", password: "pw")
        store.signOut()
        expect(tokens.token == "token-1" && store.lastError == nil, "トークンが残っても現在は伝えない")
        expect(store.state == .signedOut && store.client?.isAuthenticated == false, "それでもログアウトする")
        let relaunched = makeStore()
        relaunched.restoreSession()
        expect(relaunched.state == .signedOut && relaunched.client == nil, "残ったトークンでは復元しない")
        server.reply(
            Fixture.password, .init(body: #"{"User":{"Id":"user-2","Name":"Bob"},"AccessToken":"token-2"}"#))
        expect(await relaunched.connect(to: "example.com"), "再接続に失敗")
        await relaunched.signIn(username: "bob", password: "pw")
        let restored = makeStore()
        restored.restoreSession()
        expect(restored.state == .signedIn(user: "Bob") && restored.client == relaunched.client, "別の利用者を復元する")
        expect(restored.client?.userID == "user-2" && restored.client?.accessToken == "token-2", "前の利用者と混ぜない")
    }

    // MARK: - 補助

    /// 代役はどの要求にも決めた応答を返すので、サーバーとの取り決めはここで確かめる。
    private static func expectQuickConnectRequests(
        _ fixture: Fixture, secret: String, initiations: Int = 1, polls: Int, exchanges: Int = 1, line: UInt = #line
    ) {
        let initiated = fixture.server.requests(Fixture.initiate)
        expect(initiated.count == initiations, "開始の回数: \(initiated.count)", line: line)
        for request in initiated {
            expect(request.httpMethod == "POST" && request.httpBody == nil, "開始は本文なしの POST", line: line)
        }
        let polled = fixture.server.requests(Fixture.poll)
        expect(polled.count == polls, "確認の回数: \(polled.count)", line: line)
        for request in polled {
            expect(request.httpMethod == "GET" && request.url?.query() == "secret=\(secret)", "確認の要求", line: line)
        }
        let exchanged = fixture.server.requests(Fixture.exchange)
        expect(exchanged.count == exchanges, "交換の回数: \(exchanged.count)", line: line)
        for request in exchanged {
            let body = request.httpBody.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) }
            expect(request.httpMethod == "POST" && body == ["Secret": secret], "交換に使う秘密", line: line)
            expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json", "本文の形式", line: line)
        }
    }

    /// 要求が届いてから取り消し、その後に応答を返す。
    private static func cancel(
        _ path: String, on fixture: Fixture, with code: URLError.Code, operation: @escaping () async -> Void
    ) async {
        let gate = Gate()
        fixture.server.reply(path, .init(error: URLError(code), gate: gate))
        let sent = fixture.server.count(path)
        let task = Task { await operation() }
        await wait("\(path) を要求する") { fixture.server.count(path) > sent }
        task.cancel()
        gate.open()
        await task.value
    }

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

/// 保存はできるが削除だけ失敗する保存先。
private nonisolated final class UndeletableTokenStorage: TokenStorage {
    private let storage = FakeTokenStorage()

    var token: String? { storage.token }
    func get(_ account: String) -> String? { storage.get(account) }
    func set(_ value: String?, for account: String) -> Bool { storage.set(value, for: account) }
    func remove(_ account: String) -> Bool { false }
}
