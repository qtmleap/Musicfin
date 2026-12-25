import Foundation
import Observation
import os

/// サーバー接続とログイン状態を保持する。アプリ全体で 1 つだけ存在する。
@MainActor
@Observable
final class AuthStore {
    enum State: Equatable {
        case signedOut
        case connecting
        case signedIn(user: String)
    }

    nonisolated enum StorageError: LocalizedError {
        case tokenSaveFailed

        var errorDescription: String? {
            switch self {
            case .tokenSaveFailed: String(localized: "ログイン情報を保存できませんでした。もう一度お試しください。")
            }
        }
    }

    private(set) var state: State = .signedOut
    private(set) var client: JellyfinClient?
    private(set) var serverName: String?
    var lastError: String?

    /// Quick Connect でユーザーに提示する 6 桁コード。
    private(set) var quickConnectCode: String?

    private let logger = Logger(subsystem: "jp.qleap.musicfin", category: "AuthStore")
    private var quickConnectTask: Task<Void, Never>?
    private var quickConnectGeneration = 0

    private let defaults: UserDefaults
    private let tokenStorage: any TokenStorage
    private let clientFactory: @Sendable (URL, String, String?, String?) -> JellyfinClient
    private let sleep: @Sendable (Duration) async throws -> Void

    private enum Defaults {
        static let serverURL = "server.url"
        static let userID = "auth.userId"
        static let userName = "auth.userName"
        static let deviceID = "device.id"
    }

    private enum KeychainKey {
        static let accessToken = "auth.accessToken"
    }

    init(
        defaults: UserDefaults = .standard,
        tokenStorage: any TokenStorage = KeychainTokenStorage(),
        clientFactory: @escaping @Sendable (URL, String, String?, String?) -> JellyfinClient = {
            JellyfinClient(serverURL: $0, deviceID: $1, accessToken: $2, userID: $3)
        },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.defaults = defaults
        self.tokenStorage = tokenStorage
        self.clientFactory = clientFactory
        self.sleep = sleep
    }

    /// 前回接続した URL。画面が保存先を直接読むと、差し替えた保存先が反映されないのでここを通す。
    var savedServerURL: String? { defaults.string(forKey: Defaults.serverURL) }

    /// サーバー側でセッションを識別する ID。初回起動時に生成して以後変えない。
    private var deviceID: String {
        if let existing = defaults.string(forKey: Defaults.deviceID) { return existing }
        let generated = UUID().uuidString
        defaults.set(generated, forKey: Defaults.deviceID)
        return generated
    }

    var isSignedIn: Bool {
        if case .signedIn = state { return true }
        return false
    }

    /// 前回のログイン情報があれば復元する。アプリ起動時に呼ぶ。
    func restoreSession() {
        guard let urlString = defaults.string(forKey: Defaults.serverURL),
            let url = URL(string: urlString),
            let userID = defaults.string(forKey: Defaults.userID),
            let token = tokenStorage.get(KeychainKey.accessToken)
        else { return }

        client = clientFactory(url, deviceID, token, userID)
        state = .signedIn(user: defaults.string(forKey: Defaults.userName) ?? "")
    }

    // MARK: - サーバー接続

    /// URL を正規化して疎通確認する。スキーム省略時は https を補う。
    @discardableResult
    func connect(to rawURL: String) async -> Bool {
        state = .connecting
        lastError = nil

        guard let url = Self.normalize(rawURL) else {
            lastError = JellyfinError.invalidServerURL.localizedDescription
            state = .signedOut
            return false
        }

        let probe = clientFactory(url, deviceID, nil, nil)
        do {
            let info = try await probe.fetchPublicSystemInfo()
            serverName = info.serverName
            client = probe
            state = .signedOut
            defaults.set(url.absoluteString, forKey: Defaults.serverURL)
            logger.info("接続成功: \(info.serverName ?? "?", privacy: .public) v\(info.version ?? "?", privacy: .public)")
            return true
        } catch is CancellationError {
            state = .signedOut
            return false
        } catch {
            lastError = error.localizedDescription
            state = .signedOut
            return false
        }
    }

    /// `jellyfin.example.com` のような入力も受け付けられるようにする。
    ///
    /// ブラウザから写した Web 画面の URL や認証情報付きの URL は、API の基点として使えないのにそのまま
    /// 保存されてしまうので、接続を試す前に弾く。
    static func normalize(_ raw: String) -> URL? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // URLComponents は途中の空白を黙って符号化して受け入れるので、先に拒否する。
        guard !trimmed.isEmpty, trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        if !trimmed.contains("://") { trimmed = "https://" + trimmed }

        guard var components = URLComponents(string: trimmed),
            let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
            let host = components.host, !host.isEmpty,
            components.user == nil, components.password == nil,
            components.query == nil, components.fragment == nil,
            !components.path.lowercased().split(separator: "/").contains("web")
        else { return nil }

        // 符号化済みの部分を変えないよう、復号前のパスから末尾の区切りだけを落とす。
        var path = components.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        components.percentEncodedPath = path
        return components.url
    }

    // MARK: - ログイン

    func signIn(username: String, password: String) async {
        guard let client else {
            lastError = JellyfinError.invalidServerURL.localizedDescription
            return
        }
        state = .connecting
        lastError = nil
        do {
            let result = try await client.authenticate(username: username, password: password)
            try apply(result, serverURL: client.serverURL)
        } catch is CancellationError {
            state = .signedOut
        } catch {
            lastError = error.localizedDescription
            state = .signedOut
        }
    }

    // MARK: - Quick Connect

    /// Quick Connect を開始し、承認されるまで 2 秒間隔でポーリングする。
    func startQuickConnect() {
        guard let client else { return }
        cancelQuickConnect()
        lastError = nil

        let generation = quickConnectGeneration
        let sleep = sleep
        // 待機中に自身を延命させないよう弱参照のまま、応答を受け取るたびに世代を確かめる。
        quickConnectTask = Task { [weak self] in
            do {
                let initiated = try await client.initiateQuickConnect()
                guard let secret = initiated.secret else { throw JellyfinError.unauthorized }
                guard self?.isCurrentQuickConnect(generation) == true else { return }
                self?.quickConnectCode = initiated.code

                while !Task.isCancelled {
                    try await sleep(.seconds(2))
                    guard self?.isCurrentQuickConnect(generation) == true else { return }
                    let status = try await client.pollQuickConnect(secret: secret)
                    guard self?.isCurrentQuickConnect(generation) == true else { return }
                    guard status.authenticated == true else { continue }

                    let result = try await client.authenticateWithQuickConnect(secret: secret)
                    guard self?.isCurrentQuickConnect(generation) == true else { return }
                    self?.quickConnectCode = nil
                    try self?.apply(result, serverURL: client.serverURL)
                    return
                }
            } catch {
                guard let self, isCurrentQuickConnect(generation) else { return }
                quickConnectCode = nil
                // 取り消しは失敗ではないので、エラーとして見せない。
                if error is CancellationError { return }
                lastError = error.localizedDescription
            }
        }
    }

    func cancelQuickConnect() {
        // 取り消しが届く前に受信済みの応答もあるので、世代を進めて結果ごと無効にする。
        quickConnectGeneration += 1
        quickConnectTask?.cancel()
        quickConnectTask = nil
        quickConnectCode = nil
    }

    /// 進行中の Quick Connect が終わるまで待つ。時間待ちに頼らず結果を検証するために使う。
    func waitForQuickConnectTask() async {
        await quickConnectTask?.value
    }

    private func isCurrentQuickConnect(_ generation: Int) -> Bool {
        generation == quickConnectGeneration
    }

    // MARK: - ログアウト

    func signOut() {
        cancelQuickConnect()
        tokenStorage.remove(KeychainKey.accessToken)
        defaults.removeObject(forKey: Defaults.userID)
        defaults.removeObject(forKey: Defaults.userName)
        client = client.map { clientFactory($0.serverURL, $0.deviceID, nil, nil) }
        state = .signedOut
    }

    // MARK: - 内部

    private func apply(_ result: AuthenticationResult, serverURL: URL) throws {
        guard let token = result.accessToken, let user = result.user else {
            throw JellyfinError.unauthorized
        }
        // 保存に失敗したまま続けると半端なログイン情報が残るので、他のどの状態よりも先に確定させる。
        guard tokenStorage.set(token, for: KeychainKey.accessToken) else { throw StorageError.tokenSaveFailed }
        client = clientFactory(serverURL, deviceID, token, user.id)
        defaults.set(user.id, forKey: Defaults.userID)
        defaults.set(user.name, forKey: Defaults.userName)
        defaults.set(serverURL.absoluteString, forKey: Defaults.serverURL)
        state = .signedIn(user: user.name ?? "")
    }
}
