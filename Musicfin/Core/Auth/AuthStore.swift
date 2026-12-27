import Foundation
import JellyfinSDK
import Observation
import Synchronization
import os

/// サーバー接続とログイン状態を保持する。アプリ全体で 1 つだけ存在する。
///
/// 認証と保存は JellyfinSDK が受け持ち、ここは画面と再生が使う `JellyfinClient` をそれに合わせる。
@MainActor
@Observable
final class AuthStore {
    enum State: Equatable {
        case signedOut
        case signedIn(user: String)
    }

    private(set) var state: State = .signedOut
    private(set) var client: JellyfinClient?
    private(set) var serverName: String?
    /// 使用中のセッションが失効してログイン画面へ戻ったときの案内。
    private(set) var sessionExpiredMessage: String?
    /// ログイン中の接続を iOS が遮断したときの案内。閉じるときは nil を入れる。
    /// SDK のログイン画面は通信の失敗を自前の文言に置き換え、理由を差し込めないので、画面の外から出す。
    var connectionAdvice: String?
    /// 失効したアカウント。ログイン画面が同じサーバーへの再認証から始めるために使う。
    private(set) var expiredAccount: JellyfinAccount?

    private let logger = Logger(subsystem: "jp.qleap.musicfin", category: "AuthStore")

    /// ログアウトした利用者のアートワークを端末から消す処理。テストで実際のキャッシュに触れないよう差し替えられる。
    /// アプリは iOS 専用で、macOS 向けに組み立てるのは画像の保存先を含まない単体テストだけなので、そこでは何もしない。
    @ObservationIgnored var clearArtworkCache: @Sendable () async -> Void = {
        #if os(iOS)
        await ArtworkLoader.shared.clearAll()
        #endif
    }

    /// 利用者が自分でログアウトしたときだけ、認証情報を捨てる前に呼ぶ。
    /// 失効では呼ばない。同じ利用者がログインし直せば、保存した曲と再生位置をそのまま使えるようにする。
    @ObservationIgnored var onExplicitSignOut: (@MainActor () -> Void)?

    private let defaults: UserDefaults
    private let secrets: any JellyfinSecretStore
    private let credentials: JellyfinCredentialStore
    private let authService: JellyfinAuthService
    private let clientFactory: @Sendable (URL, String, String?, String?) -> JellyfinClient
    private let deviceID: String
    private var account: JellyfinAccount?

    private enum Defaults {
        static let serverURL = "server.url"
        static let deviceID = "device.id"
        /// SDK を使う前の版がログイン中の利用者を記録していたキー。SDK が移行に使う。
        static let legacyLogin = ["auth.userId", "auth.userName"]
        static let legacyToken = "auth.accessToken"
        /// ログアウトした利用者の旧版トークンが、まだ消せていないかもしれないことを示す。
        static let pendingLegacyErase = "auth.pendingLegacyTokenErase"
    }

    init(
        defaults: UserDefaults = .standard,
        tokenStorage: any TokenStorage = KeychainTokenStorage(),
        clientFactory: @escaping @Sendable (URL, String, String?, String?) -> JellyfinClient = {
            JellyfinClient(serverURL: $0, deviceID: $1, accessToken: $2, userID: $3)
        },
        authTransport: any JellyfinSDK.JellyfinTransport = AlamofireJellyfinTransport(
            configuration: AlamofireJellyfinTransport.isolatedConfiguration())
    ) {
        self.defaults = defaults
        self.clientFactory = clientFactory
        // サーバーはトークンを端末 ID に結び付けるので、以前から使っているキーをそのまま読む。
        let metadata = DefaultJellyfinDeviceMetadataProvider(
            clientName: JellyfinClient.clientName, deviceIdKey: Defaults.deviceID,
            clientVersion: JellyfinClient.clientVersion, defaults: defaults)
        deviceID = metadata.deviceId
        secrets = tokenStorage.secretStore
        let credentials = JellyfinCredentialStore(configuration: .musicfin, secrets: secrets, defaults: defaults)
        self.credentials = credentials
        let reportingTransport = BlockedConnectionReportingTransport(base: authTransport)
        authService = JellyfinAuthService(
            client: JellyfinSDK.JellyfinClient(metadata: metadata), store: credentials, transport: reportingTransport)
        reportingTransport.onBlocked.withLock { handler in
            handler = { [weak self] in
                Task { @MainActor in
                    self?.connectionAdvice = JellyfinError.insecureConnectionBlocked.localizedDescription
                }
            }
        }
    }

    /// ログイン画面がサーバーの確認、パスワード認証、Quick Connect に使う。
    var authProvider: any JellyfinAuthProvider { authService }

    /// 前回接続した URL。画面が保存先を直接読むと、差し替えた保存先が反映されないのでここを通す。
    var savedServerURL: String? { defaults.string(forKey: Defaults.serverURL) }

    var isSignedIn: Bool {
        if case .signedIn = state { return true }
        return false
    }

    /// 前回のログイン情報があれば復元する。アプリ起動時に呼ぶ。旧版の保存内容はこのときに引き継がれる。
    func restoreSession() {
        eraseSignedOutLegacyToken()
        do {
            guard let account = credentials.currentAccount(),
                let token = try credentials.accessToken(for: account)
            else { return }
            activate(account, token: token)
        } catch {
            // 端末のロック中などは読めないだけでログアウトではないので、保存内容には触れない。
            logger.error("ログイン情報を読めません: \(error.localizedDescription, privacy: .private)")
        }
    }

    /// ログイン画面が認証した結果を保存して使い始める。保存に失敗したら何も変えずに投げる。
    func signIn(with session: AuthenticatedSession) async throws {
        let previous = account
        try await authService.install(session)
        // ログアウトを挟まない切り替えでも、前の利用者の画像を端末に残さない。
        if let previous, previous.serverURL != session.account.serverURL || previous.userId != session.account.userId {
            Task { [clearArtworkCache] in await clearArtworkCache() }
        }
        connectionAdvice = nil
        // 旧版の記録が残ったまま接続先を書き換えると、古いトークンが新しいサーバーのものとして移行される。
        Defaults.legacyLogin.forEach(defaults.removeObject)
        defaults.set(session.account.serverURL.absoluteString, forKey: Defaults.serverURL)
        activate(session.account, token: session.accessToken)
    }

    // MARK: - ログアウト

    func signOut() {
        onExplicitSignOut?()
        if let client, client.isAuthenticated {
            // 圏外でもログアウトできるよう、サーバー側の無効化は待たず、失敗しても端末の状態は戻さない。
            Task { try? await client.logout() }
        }
        if !endSession() { abandonLegacyLogin() }
        expiredAccount = nil
        sessionExpiredMessage = nil
    }

    /// 使用中のトークンをサーバーが拒否した。残しても以降の要求がすべて失敗するので、ログイン画面へ戻して案内する。
    /// 同時に送った複数の要求が続けて 401 になるので、2 回目以降は何もしない。
    func handleUnauthorized() {
        guard isSignedIn else { return }
        let expired = account
        endSession()
        expiredAccount = expired
        sessionExpiredMessage = JellyfinError.unauthorized.localizedDescription
    }

    /// 端末の認証情報を消し切れなかったときは `false` を返す。
    @discardableResult
    private func endSession() -> Bool {
        var isErased = true
        if client?.isAuthenticated == true { Task { [clearArtworkCache] in await clearArtworkCache() } }
        if let account {
            do {
                try credentials.remove(account)
            } catch {
                // トークンを消せなくても、次の起動でログイン中に戻らないようにする。
                logger.error("ログイン情報を削除できません: \(error.localizedDescription, privacy: .private)")
                credentials.clearCurrent()
                isErased = false
            }
        }
        account = nil
        authService.client.deactivate()
        client = client.map { clientFactory($0.serverURL, $0.deviceID, nil, nil) }
        state = .signedOut
        return isErased
    }

    /// 旧版の記録が残ると、次の起動で SDK が引き継いでログアウトした利用者が戻るので、先に記録を捨てる。
    /// 記録がないと SDK は旧版のトークンを消し直さない場合があるため、ここで消せるまで繰り返す。
    private func abandonLegacyLogin() {
        Defaults.legacyLogin.forEach(defaults.removeObject)
        defaults.set(true, forKey: Defaults.pendingLegacyErase)
        eraseSignedOutLegacyToken()
    }

    private func eraseSignedOutLegacyToken() {
        guard defaults.bool(forKey: Defaults.pendingLegacyErase) else { return }
        // 記録が再びあるのは旧版でログインし直したときで、そのトークンは消さずに引き継ぐ。
        if Defaults.legacyLogin.allSatisfy({ defaults.object(forKey: $0) == nil }) {
            do {
                try secrets.erase(Defaults.legacyToken)
            } catch {
                logger.error("ログイン情報を削除できません: \(error.localizedDescription, privacy: .private)")
                return
            }
        }
        defaults.removeObject(forKey: Defaults.pendingLegacyErase)
    }

    // MARK: - 内部

    private func activate(_ account: JellyfinAccount, token: String) {
        self.account = account
        expiredAccount = nil
        sessionExpiredMessage = nil
        serverName = account.serverName
        client = makeSessionClient(serverURL: account.serverURL, token: token, userID: account.userId)
        state = .signedIn(user: account.username)
    }

    /// 401 は切り替えの後に遅れて届くことがあるので、送ったクライアントが今も使用中のときだけ失効として扱う。
    private func makeSessionClient(serverURL: URL, token: String, userID: String) -> JellyfinClient {
        let sender = clientFactory(serverURL, deviceID, token, userID)
        var client = sender
        client.onUnauthorized = { [weak self] in
            Task { @MainActor in
                guard let self, self.client == sender else { return }
                self.handleUnauthorized()
            }
        }
        return client
    }
}

/// 遮断された接続を知らせてから、失敗をそのまま SDK へ返す。SDK は原因をエラーコードの文字列に畳むので、その前に見分ける。
private nonisolated final class BlockedConnectionReportingTransport: JellyfinSDK.JellyfinTransport {
    /// 知らせる相手はこの型より後に組み上がるので、後から入れる。
    let onBlocked = Mutex<(@Sendable () -> Void)?>(nil)
    private let base: any JellyfinSDK.JellyfinTransport

    init(base: any JellyfinSDK.JellyfinTransport) { self.base = base }

    func data(
        for request: URLRequest, authorizer: JellyfinAuthInterceptor, scope: ServerScope
    ) async throws -> (Data, HTTPURLResponse) {
        do {
            return try await base.data(for: request, authorizer: authorizer, scope: scope)
        } catch {
            if JellyfinError.isBlockedByTransportSecurity(error) { onBlocked.withLock { $0 }?() }
            throw error
        }
    }

    func clearCache() { base.clearCache() }
}
