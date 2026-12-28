import Foundation
import JellyfinSDK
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
        let tests: [(Fixture) async -> Void] = [
            signsInRestoresAndSignsOut, keepsNothingWhenTokenSaveFails, requiresEverythingToRestore,
            signsOutEvenWhenTokenRemains, expiresSession, keepsLegacyLogin, signsOutLegacyLogin,
            newLoginReplacesUnmovedLegacyLogin, neverRestoresSignedOutUnmovedLegacyLogin,
            keepsLegacyLoginWrittenAfterSignOut, advisesWhenConnectionIsBlocked, clearsArtworkWhenAccountChanges,
        ]
        for test in tests {
            let fixture = Fixture()
            await test(fixture)
            fixture.defaults.removePersistentDomain(forName: fixture.suite)
        }
        print("AuthStore: sign-in, persistence, restore, sign-out, expiry and legacy migration passed")
    }

    // MARK: - 遮断された接続

    /// SDK は原因をエラーコードに畳んで返すので、案内が別に届くことを確かめる。
    private static func advisesWhenConnectionIsBlocked(_ fixture: Fixture) async {
        let blocked = URLError(.appTransportSecurityRequiresSecureConnection)
        let wrapped = NSError(domain: "wrapper", code: 1, userInfo: [NSUnderlyingErrorKey: blocked])
        let cfNetwork = NSError(domain: "kCFErrorDomainCFNetwork", code: -1022)
        for error in [blocked, wrapped, cfNetwork] as [any Error] {
            expect(JellyfinError.isBlockedByTransportSecurity(error), "遮断と見分ける: \(error)")
        }
        for error in [URLError(.timedOut), NSError(domain: "other", code: -1022)] as [any Error] {
            expect(!JellyfinError.isBlockedByTransportSecurity(error), "別の失敗と混同しない: \(error)")
        }

        let info = "/System/Info/Public"
        let store = fixture.makeStore()
        fixture.server.reply(info, .init(error: URLError(.cannotConnectToHost)))
        _ = try? await store.authProvider.discoverServer(rawInput: "jelly.lan")
        await Task { @MainActor in }.value
        expect(store.connectionAdvice == nil, "届かないだけのサーバーでは案内しない")

        // https が通らず http を試した先で遮断される、LAN のサーバーでの実際の順序。
        fixture.server.reply(info, .init(error: URLError(.cannotConnectToHost)), .init(error: blocked))
        _ = try? await store.authProvider.discoverServer(rawInput: "jelly.lan")
        await Task { @MainActor in }.value
        let advice = store.connectionAdvice ?? ""
        expect(["https://", ".local", "IP"].allSatisfy(advice.contains), "取れる手段を挙げる: \(advice)")

        fixture.server.reply("/Path", .init(error: blocked))
        let client = JellyfinClient(
            serverURL: URL(string: "http://jelly.lan")!, deviceID: "device", transport: fixture.server)
        var message: String?
        do { try await client.post("/Path") } catch { message = error.localizedDescription }
        expect(message == advice, "ログイン後の通信でも同じ案内にする: \(message ?? "")")
    }

    private static func clearsArtworkWhenAccountChanges(_ fixture: Fixture) async {
        let store = await fixture.makeSignedInStore()
        let clears = Mutex(0)
        store.clearArtworkCache = { clears.withLock { $0 += 1 } }
        try? await store.logIn(username: "alice", password: "pw")
        await Task { @MainActor in }.value
        expect(clears.withLock { $0 } == 0, "同じ利用者の再ログインでは消さない")
        fixture.server.reply(
            Fixture.password, .init(body: #"{"User":{"Id":"user-2","Name":"Bob"},"AccessToken":"token-2"}"#))
        try? await store.logIn(username: "bob", password: "pw")
        for _ in 0..<1_000 where clears.withLock({ $0 }) == 0 { await Task.yield() }
        expect(clears.withLock { $0 } == 1, "ログアウトを挟まない切り替えでも消す")
    }

    // MARK: - ログインと復元

    private static func signsInRestoresAndSignsOut(_ fixture: Fixture) async {
        let store = await fixture.makeSignedInStore()
        expectSignedIn(store, fixture)
        expect(store.serverName == "Home", "サーバー名を保持する")

        let restored = fixture.makeStore()
        restored.restoreSession()
        expectSignedIn(restored, fixture)
        expect(restored.client?.accessToken == "token-1" && restored.client?.userID == "user-1", "認証情報を復元する")
        expect(restored.client?.deviceID == fixture.defaults.string(forKey: "device.id"), "端末 ID を保つ")

        restored.signOut()
        expectSignedOut(restored, fixture)
        expect(restored.client?.serverURL.absoluteString == "https://example.com", "接続先は保つ")
        expect(restored.savedServerURL == "https://example.com", "ログイン画面の初期値を保つ")
        let relaunched = fixture.makeStore()
        relaunched.restoreSession()
        expect(!relaunched.isSignedIn, "ログアウト後は復元しない")
    }

    private static func keepsNothingWhenTokenSaveFails(_ fixture: Fixture) async {
        fixture.server.reply(Fixture.password, Fixture.authenticated)
        fixture.tokens.failToSave()
        let store = fixture.makeStore()
        var failure: (any Error)?
        do {
            try await store.logIn(username: "alice", password: "pw")
        } catch {
            failure = error
        }
        expect(failure as? JellyfinStorageError == .credentialsNotSaved, "保存の失敗を伝える")
        expectSignedOut(store, fixture)
        expect(store.savedServerURL == nil && store.client == nil, "何も残さない")
    }

    private static func requiresEverythingToRestore(_ fixture: Fixture) async {
        let stored = ["server.url": "https://example.com", "auth.userId": "user-1"]
        for missing in ["server.url", "auth.userId", "token"] {
            for (key, value) in stored { fixture.defaults.set(key == missing ? nil : value, forKey: key) }
            _ = fixture.tokens.set(missing == "token" ? nil : "token-1", for: "auth.accessToken")
            let store = fixture.makeStore()
            store.restoreSession()
            expect(!store.isSignedIn && store.client == nil, "\(missing) がなければ復元しない")
        }
    }

    private static func signsOutEvenWhenTokenRemains(_ fixture: Fixture) async {
        let tokens = UndeletableTokenStorage()
        let store = await fixture.makeSignedInStore(tokenStorage: tokens)
        store.signOut()
        expect(tokens.token == "token-1", "削除できない保存先を使っている")
        expect(store.state == .signedOut && store.client?.isAuthenticated == false, "それでもログアウトする")
        let relaunched = fixture.makeStore(tokenStorage: tokens)
        relaunched.restoreSession()
        expect(!relaunched.isSignedIn, "次の起動で戻らない")
    }

    private static func expiresSession(_ fixture: Fixture) async {
        let store = await fixture.makeSignedInStore()
        store.handleUnauthorized()
        expectSignedOut(store, fixture)
        expect(store.sessionExpiredMessage != nil, "失効として案内する")
        expect(store.expiredAccount?.username == "Alice", "再認証する利用者を保つ")
        expect(store.client?.serverURL.absoluteString == "https://example.com", "接続先を保つ")

        do {
            try await store.logIn(username: "alice", password: "pw")
        } catch {
            fail("再認証に失敗: \(error)", line: #line)
        }
        expectSignedIn(store, fixture)
        expect(store.sessionExpiredMessage == nil && store.expiredAccount == nil, "案内を片付ける")
    }

    // MARK: - 旧版からの引き継ぎ

    /// SDK を使う前の版が書いた内容をそのまま置く。
    private static func seedLegacyLogin(_ fixture: Fixture) {
        let values = [
            "server.url": "http://192.168.1.10:8096/jellyfin", "auth.userId": "user-1", "auth.userName": "Alice",
            "device.id": "device-legacy",
        ]
        for (key, value) in values { fixture.defaults.set(value, forKey: key) }
        _ = fixture.tokens.set("token-legacy", for: "auth.accessToken")
    }

    private static func keepsLegacyLogin(_ fixture: Fixture) async {
        seedLegacyLogin(fixture)
        // 更新後の初回と、その次の起動。
        for launch in 1...2 {
            let store = fixture.makeStore()
            store.restoreSession()
            expect(store.state == .signedIn(user: "Alice"), "\(launch) 回目: ログアウトされない")
            expect(store.client?.accessToken == "token-legacy", "\(launch) 回目: 同じトークン")
            expect(store.client?.userID == "user-1", "\(launch) 回目: 同じ利用者")
            expect(store.client?.deviceID == "device-legacy", "\(launch) 回目: 同じ端末 ID")
            expect(
                store.client?.serverURL.absoluteString == "http://192.168.1.10:8096/jellyfin",
                "\(launch) 回目: 同じ接続先")
        }
        expect(fixture.tokens.get("auth.accessToken") == nil, "古いトークンは残さない")
        expect(fixture.defaults.string(forKey: "server.url") != nil, "ログイン画面の初期値は残す")
    }

    private static func signsOutLegacyLogin(_ fixture: Fixture) async {
        seedLegacyLogin(fixture)
        let store = fixture.makeStore()
        store.restoreSession()
        store.signOut()
        expect(fixture.tokens.values.isEmpty, "引き継いだトークンも消す")
        let relaunched = fixture.makeStore()
        relaunched.restoreSession()
        expect(!relaunched.isSignedIn, "ログアウト後に旧版の内容が戻らない")
    }

    /// `seedLegacyLogin` の利用者のトークンを、SDK が引き継ぐ先のキー。
    private static var migratedTokenKey: String {
        guard let url = URL(string: "http://192.168.1.10:8096/jellyfin") else { fail("URL を作れない", line: #line) }
        return "token:" + JellyfinAccount.accountKey(serverURL: url, userId: "user-1")
    }

    /// 引き継げないまま別のサーバーへログインしても、古いトークンはそのサーバーのものにならない。
    private static func newLoginReplacesUnmovedLegacyLogin(_ fixture: Fixture) async {
        seedLegacyLogin(fixture)
        // 引き継ぎ先だけを書けないままにして、新しいアカウントの保存は通す。
        fixture.tokens.failToSave(only: [migratedTokenKey])
        fixture.makeStore().restoreSession()

        fixture.server.reply(Fixture.password, Fixture.authenticated)
        let store = fixture.makeStore()
        expect(fixture.tokens.get("auth.accessToken") == "token-legacy", "まだ引き継いでいない")
        do {
            try await store.logIn(to: "https://other.example.com", username: "alice", password: "pw")
        } catch {
            fail("ログインに失敗: \(error)", line: #line)
        }
        expect(fixture.tokens.get(migratedTokenKey) == nil, "引き継げないままになる")
        let relaunched = fixture.makeStore()
        relaunched.restoreSession()
        expect(relaunched.client?.serverURL.absoluteString == "https://other.example.com", "新しい接続先")
        expect(relaunched.client?.accessToken == "token-1", "新しいトークン")
        expect(fixture.tokens.get("auth.accessToken") == nil, "古いトークンは消す")
    }

    /// 引き継げず、ログアウトでも旧版のトークンを消せない。
    private static func signOutUnmovedLegacyLogin(_ fixture: Fixture) {
        seedLegacyLogin(fixture)
        fixture.tokens.failToSave(only: [migratedTokenKey])
        fixture.tokens.failToRemove(only: ["auth.accessToken"])
        let store = fixture.makeStore()
        store.restoreSession()
        expect(store.state == .signedIn(user: "Alice"), "旧版のトークンでログインしている")
        expect(store.client?.accessToken == "token-legacy", "旧版のトークンを使う")
        expect(fixture.tokens.get(migratedTokenKey) == nil, "引き継げていない")
        store.signOut()
        expect(store.state == .signedOut && store.client?.isAuthenticated == false, "ログアウトする")
        expect(fixture.tokens.get("auth.accessToken") == "token-legacy", "トークンは消せていない")
    }

    private static func neverRestoresSignedOutUnmovedLegacyLogin(_ fixture: Fixture) async {
        signOutUnmovedLegacyLogin(fixture)
        // 引き継げない間の起動と、引き継げるようになってからの起動。
        for unwritable in [[migratedTokenKey], []] {
            fixture.tokens.failToSave(only: Set(unwritable))
            let relaunched = fixture.makeStore()
            relaunched.restoreSession()
            expect(!relaunched.isSignedIn && relaunched.client == nil, "ログアウトした利用者は戻らない")
            expect(fixture.tokens.get("auth.accessToken") == "token-legacy", "消せないトークンが残る")
        }

        fixture.tokens.failToRemove(only: [])
        let unblocked = fixture.makeStore()
        unblocked.restoreSession()
        expect(!unblocked.isSignedIn, "消せるようになっても戻らない")
        expect(fixture.tokens.values.isEmpty, "起動時に消し直す")
    }

    /// 消し残しがある間に旧版でログインし直したら、そのトークンは消さずに引き継ぐ。
    private static func keepsLegacyLoginWrittenAfterSignOut(_ fixture: Fixture) async {
        signOutUnmovedLegacyLogin(fixture)
        fixture.tokens.failToSave(only: [])
        fixture.tokens.failToRemove(only: [])
        seedLegacyLogin(fixture)
        for launch in 1...2 {
            let store = fixture.makeStore()
            store.restoreSession()
            expect(store.state == .signedIn(user: "Alice"), "\(launch) 回目: 旧版のログインを引き継ぐ")
            expect(store.client?.accessToken == "token-legacy", "\(launch) 回目: 旧版のトークン")
        }
    }

    // MARK: - 補助

    private static func expectSignedIn(_ store: AuthStore, _ fixture: Fixture, line: UInt = #line) {
        expect(store.state == .signedIn(user: "Alice") && store.isSignedIn, "ログイン状態になる", line: line)
        expect(fixture.tokens.token == "token-1", "トークンを保存する", line: line)
        expect(store.savedServerURL == "https://example.com", "接続先を保存する", line: line)
    }

    private static func expectSignedOut(_ store: AuthStore, _ fixture: Fixture, line: UInt = #line) {
        expect(store.state == .signedOut && !store.isSignedIn, "未ログインになる", line: line)
        expect(fixture.tokens.token == nil, "トークンを残さない", line: line)
        expect(store.client?.isAuthenticated != true, "認証済みクライアントを残さない", line: line)
    }
}
