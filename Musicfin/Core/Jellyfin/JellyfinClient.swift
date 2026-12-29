import Foundation
import os

nonisolated enum JellyfinError: LocalizedError, Sendable {
    case invalidServerURL
    case invalidPathSegment
    /// トークンが無効。ログインし直すまで、どの要求も通らない。
    case unauthorized
    /// 権限不足。トークンは有効なので、ログインし直しても解消しない。
    case forbidden
    case http(status: Int, body: String?)
    case decoding(underlying: String)
    case transport(underlying: String)
    /// 暗号化されていない接続を iOS が送信前に止めた。待っても直らず、アドレスを変えるしかない。
    case insecureConnectionBlocked
    case missingCredentials

    /// 画面にそのまま出る文言。状態コードや応答の本文は利用者の助けにならず、サーバーの内部情報も混ざるので、
    /// 詳細は `JellyfinClient` がログへ残し、ここには含めない。
    var errorDescription: String? {
        switch self {
        case .invalidServerURL:
            String(localized: "サーバーの URL が正しくありません。")
        case .invalidPathSegment, .decoding:
            // ID はサーバーの応答から来るので、使えない ID も応答の異常として伝える。
            String(localized: "サーバーの応答を解釈できませんでした。")
        case .unauthorized:
            String(localized: "認証に失敗しました。再度ログインしてください。")
        case .forbidden, .http:
            String(localized: "読み込めませんでした")
        case .transport:
            String(localized: "サーバーに接続できませんでした。")
        case .insecureConnectionBlocked:
            String(
                localized: "暗号化されていない接続は iOS によって遮断されました。https:// のアドレス、.local のホスト名、またはローカル IP アドレスで接続してください。"
            )
        case .missingCredentials:
            String(localized: "サーバーへのログインが必要です。")
        }
    }

    /// `.lan` や `.internal` の名前は、LAN 内でも ATS がローカルとみなさない。
    /// 通信層はこのエラーを別のエラーで包むことがあるので、原因まで辿る。
    static func isBlockedByTransportSecurity(_ error: any Error) -> Bool {
        let error = error as NSError
        if [NSURLErrorDomain, "kCFErrorDomainCFNetwork"].contains(error.domain),
            error.code == NSURLErrorAppTransportSecurityRequiresSecureConnection
        {
            return true
        }
        return error.underlyingErrors.contains(where: isBlockedByTransportSecurity)
    }
}

/// 保存のための通信が使ってよい回線。曲・画像・歌詞で判断がずれると、Wi-Fi だけの設定でも通信量が発生する。
nonisolated struct DownloadNetworkPolicy: Sendable, Equatable {
    let allowsCellular: Bool

    func apply(to request: inout URLRequest) {
        request.allowsCellularAccess = allowsCellular
        // テザリングは Wi-Fi に見えても従量課金なので、モバイル通信と同じ扱いにする。
        request.allowsExpensiveNetworkAccess = allowsCellular
        // 低データモードの Wi-Fi まで止めないよう、constrained は制限しない。
        request.allowsConstrainedNetworkAccess = true
    }
}

/// HTTP の送受信だけを切り出した境界。通信なしで応答の解釈と失敗の扱いを検証できるようにする。
nonisolated protocol JellyfinTransport: Sendable {
    /// - Parameter isReport: 再生状況の報告なら true。画面の取得とは期限の方針が違う。
    func data(for request: URLRequest, isReport: Bool) async throws -> (Data, URLResponse)

    /// 応答が 200 かつ指定の MIME タイプのときだけ本文を行単位で読む。それ以外は本文を読まずに nil を返す。
    func playlistLines(
        for request: URLRequest,
        acceptingMIMETypes: Set<String>
    ) async throws -> (lines: [String], response: HTTPURLResponse)?
}

nonisolated struct URLSessionJellyfinTransport: JellyfinTransport {
    private static let session = URLSession(configuration: interactiveSessionConfiguration())
    private static let reportingSession = URLSession(configuration: reportingSessionConfiguration())
    private static let playlistSession = URLSession(configuration: hlsSessionConfiguration())

    /// 画面の取得用。接続回復を待たせると要求の期限が効かず、圏外で既定の 7 日間も読み込み中のままになる。
    /// 待たずに失敗させ、再試行は画面側に委ねる。
    static func interactiveSessionConfiguration() -> URLSessionConfiguration {
        let config = finite(.default, request: 15, resource: 30)
        config.httpAdditionalHeaders = ["Accept": "application/json"]
        return config
    }

    /// プレイリスト取得専用。応答の種類は要求ごとに指定するので、共通の `Accept: application/json` は付けない。
    /// 先読みに失敗しても元の URL で再生を試せるため、画面の取得より短く諦める。
    static func hlsSessionConfiguration() -> URLSessionConfiguration {
        finite(.ephemeral, request: 10, resource: 15)
    }

    /// 再生報告専用。報告は 1 件ずつ順に送るので、接続回復を長く待つと後続がすべて詰まる。
    /// 回復を待たず、短い期限で諦めて次へ進む。
    static func reportingSessionConfiguration() -> URLSessionConfiguration {
        let config = finite(.default, request: 10, resource: 15)
        config.httpAdditionalHeaders = ["Accept": "application/json"]
        return config
    }

    private static func finite(
        _ config: URLSessionConfiguration, request: TimeInterval, resource: TimeInterval
    ) -> URLSessionConfiguration {
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = request
        config.timeoutIntervalForResource = resource
        return config
    }

    func data(for request: URLRequest, isReport: Bool) async throws -> (Data, URLResponse) {
        try await (isReport ? Self.reportingSession : Self.session).data(for: request)
    }

    func playlistLines(
        for request: URLRequest,
        acceptingMIMETypes: Set<String>
    ) async throws -> (lines: [String], response: HTTPURLResponse)? {
        // 直接再生だと応答本体は音声ファイルそのものなので、ヘッダーを見た時点で読むのをやめる。
        let (bytes, response) = try await Self.playlistSession.bytes(for: request)
        guard let http = Self.playlistResponse(response, acceptingMIMETypes: acceptingMIMETypes) else { return nil }

        var lines: [String] = []
        for try await line in bytes.lines { lines.append(line) }
        return (lines, http)
    }

    /// 本文をプレイリストとして読んでよい応答だけを返す。テストの代役も同じ判定を通るよう、送受信から切り離す。
    static func playlistResponse(_ response: URLResponse, acceptingMIMETypes: Set<String>) -> HTTPURLResponse? {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
            let mimeType = http.mimeType?.lowercased(), acceptingMIMETypes.contains(mimeType)
        else { return nil }
        return http
    }
}

/// Jellyfin サーバーへの HTTP アクセスを担う値型。
/// 不変なので Sendable であり、アクター境界を自由に越えられる。
nonisolated struct JellyfinClient: Sendable, Equatable {
    let serverURL: URL
    let deviceID: String
    var accessToken: String?
    var userID: String?
    let transport: any JellyfinTransport
    /// 送ったトークンがサーバーに拒否されたときに呼ばれる。401 は取得・報告のどこでも起こるので、
    /// 呼び出し側ごとに判定を求めず、送受信の 1 か所から伝える。
    var onUnauthorized: (@Sendable () -> Void)?

    static let clientName = "Musicfin"
    static let clientVersion = "0.1.0"

    static let logger = Logger(subsystem: "jp.qleap.musicfin", category: "JellyfinClient")

    init(
        serverURL: URL,
        deviceID: String,
        accessToken: String? = nil,
        userID: String? = nil,
        transport: any JellyfinTransport = URLSessionJellyfinTransport()
    ) {
        self.serverURL = serverURL
        self.deviceID = deviceID
        self.accessToken = accessToken
        self.userID = userID
        self.transport = transport
    }

    /// 通信手段と通知先は接続先やアカウントの同一性に関わらないので、比較に含めない。
    static func == (lhs: JellyfinClient, rhs: JellyfinClient) -> Bool {
        lhs.serverURL == rhs.serverURL && lhs.deviceID == rhs.deviceID
            && lhs.accessToken == rhs.accessToken && lhs.userID == rhs.userID
    }

    var isAuthenticated: Bool { accessToken != nil && userID != nil }

    // MARK: - ヘッダー

    /// Jellyfin 10.8 以降で推奨される Authorization ヘッダーを組み立てる。
    var authorizationHeader: String {
        var parts = [
            #"Client="\#(Self.clientName)""#,
            #"Device="\#(Self.deviceName)""#,
            #"DeviceId="\#(deviceID)""#,
            #"Version="\#(Self.clientVersion)""#,
        ]
        if let accessToken { parts.append(#"Token="\#(accessToken)""#) }
        return "MediaBrowser " + parts.joined(separator: ", ")
    }

    private static var deviceName: String {
        #if targetEnvironment(simulator)
        "iOS Simulator"
        #else
        "iPhone"
        #endif
    }

    // MARK: - URL 組み立て

    /// パスに埋め込む ID を検証し、そのまま返す。区切りや `..` を通すと、意図しない別の API を呼んでしまう。
    /// 符号化は `url(_:query:)` が 1 度だけ行うので、ここでは行わない。
    static func pathSegment(_ id: String) throws -> String {
        guard !id.isEmpty, id != ".", id != "..", !id.contains("/"), !id.contains("\\") else {
            throw JellyfinError.invalidPathSegment
        }
        return id
    }

    /// 空や `..` の区間を含むパスには nil を返す。`pathSegment(_:)` を通さずに組んだパスへの備えで、
    /// ID に紛れた `/` は本来の区切りと見分けられない。ID は呼び出し側で検証する。
    func url(_ path: String, query: [String: String?] = [:]) -> URL? {
        let segments = (path.hasPrefix("/") ? path.dropFirst() : path[...])
            .split(separator: "/", omittingEmptySubsequences: false)
        guard segments.allSatisfy({ (try? Self.pathSegment(String($0))) != nil }) else { return nil }
        guard var components = URLComponents(url: serverURL, resolvingAgainstBaseURL: false) else { return nil }
        let basePath = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = basePath + (path.hasPrefix("/") ? path : "/" + path)
        let items = query.compactMap { key, value in value.map { URLQueryItem(name: key, value: $0) } }
        components.queryItems = items.isEmpty ? nil : items.sorted { $0.name < $1.name }
        // URLQueryItem は `+` を素通しするが、サーバーはクエリの `+` を空白と解釈する。
        if let encoded = components.percentEncodedQuery, encoded.contains("+") {
            components.percentEncodedQuery = encoded.replacingOccurrences(of: "+", with: "%2B")
        }
        return components.url
    }

    // MARK: - リクエスト送信

    /// - Parameter allowsCellular: 保存のための取得で、モバイル通信を使わない設定なら false。
    @concurrent
    func get<Response: Decodable & Sendable>(
        _ path: String,
        query: [String: String?] = [:],
        allowsCellular: Bool = true,
        as _: Response.Type = Response.self
    ) async throws -> Response {
        try await send(makeRequest(path, method: "GET", query: query, allowsCellular: allowsCellular))
    }

    @concurrent
    func post<Body: Encodable & Sendable, Response: Decodable & Sendable>(
        _ path: String,
        body: Body,
        query: [String: String?] = [:],
        as _: Response.Type = Response.self
    ) async throws -> Response {
        var request = try makeRequest(path, method: "POST", query: query)
        request.httpBody = try JellyfinCoding.encoder.encode(body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return try await send(request)
    }

    /// 本文なしでレスポンスだけ受け取る POST（Quick Connect の開始など）。
    @concurrent
    func post<Response: Decodable & Sendable>(
        _ path: String,
        query: [String: String?] = [:],
        as _: Response.Type = Response.self
    ) async throws -> Response {
        try await send(makeRequest(path, method: "POST", query: query))
    }

    /// 本文もレスポンスも持たない POST（お気に入り登録など）。
    @concurrent
    func post(_ path: String, query: [String: String?] = [:]) async throws {
        _ = try await sendRaw(makeRequest(path, method: "POST", query: query))
    }

    @concurrent
    func delete(_ path: String, query: [String: String?] = [:]) async throws {
        _ = try await sendRaw(makeRequest(path, method: "DELETE", query: query))
    }

    /// 再生状況の報告。画面の取得とは期限の方針が違うので、専用の経路で送る。
    @concurrent
    func postReport(_ path: String, body: some Encodable & Sendable) async throws {
        var request = try makeRequest(path, method: "POST", query: [:])
        request.httpBody = try JellyfinCoding.encoder.encode(body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        _ = try await sendRaw(request, isReport: true)
    }

    // MARK: - 内部実装

    private func makeRequest(
        _ path: String, method: String, query: [String: String?], allowsCellular: Bool = true
    ) throws -> URLRequest {
        guard let url = url(path, query: query) else { throw JellyfinError.invalidServerURL }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(authorizationHeader, forHTTPHeaderField: "Authorization")
        if !allowsCellular { DownloadNetworkPolicy(allowsCellular: false).apply(to: &request) }
        return request
    }

    private func send<Response: Decodable & Sendable>(_ request: URLRequest) async throws -> Response {
        let data = try await sendRaw(request)
        do {
            return try JellyfinCoding.decoder.decode(Response.self, from: data)
        } catch {
            Self.logger.error(
                "デコード失敗 \(request.url?.path ?? "?", privacy: .private): \(String(describing: error), privacy: .private)"
            )
            throw JellyfinError.decoding(underlying: String(describing: error))
        }
    }

    @discardableResult
    private func sendRaw(_ request: URLRequest, isReport: Bool = false) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport.data(for: request, isReport: isReport)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            // URLSession は取り消しを URLError で伝える。通信エラーに包むと、画面を離れただけで失敗表示になる。
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            let code = (error as NSError).code
            Self.logger.error("Transport \(code, privacy: .public): \(String(describing: error), privacy: .private)")
            if JellyfinError.isBlockedByTransportSecurity(error) { throw JellyfinError.insecureConnectionBlocked }
            throw JellyfinError.transport(underlying: error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw JellyfinError.transport(underlying: "Not an HTTP response")
        }
        guard !(200..<300).contains(http.statusCode) else { return data }

        let body = String(data: data.prefix(500), encoding: .utf8)
        let path = request.url?.path ?? "?"
        // 画面には出さない詳細なので、原因を追えるようここで残す。
        Self.logger.error(
            "HTTP \(http.statusCode, privacy: .public) \(path, privacy: .private): \(body ?? "", privacy: .private)")
        switch http.statusCode {
        case 401:
            // ログイン前の 401 は資格情報の誤りで、失効したセッションは無い。
            if accessToken != nil { onUnauthorized?() }
            throw JellyfinError.unauthorized
        case 403:
            throw JellyfinError.forbidden
        default:
            throw JellyfinError.http(status: http.statusCode, body: body?.isEmpty == true ? nil : body)
        }
    }
}
