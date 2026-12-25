import Foundation
import os

nonisolated enum JellyfinError: LocalizedError, Sendable {
    case invalidServerURL
    case unauthorized
    case http(status: Int, body: String?)
    case decoding(underlying: String)
    case transport(underlying: String)
    case missingCredentials

    var errorDescription: String? {
        switch self {
        case .invalidServerURL:
            String(localized: "サーバーの URL が正しくありません。")
        case .unauthorized:
            String(localized: "認証に失敗しました。再度ログインしてください。")
        case .http(let status, let body):
            String(localized: "サーバーがエラーを返しました (HTTP \(status))。")
                + (body.map { "\n\($0)" } ?? "")
        case .decoding(let underlying):
            String(localized: "サーバーの応答を解釈できませんでした。") + "\n\(underlying)"
        case .transport(let underlying):
            String(localized: "サーバーに接続できませんでした。") + "\n\(underlying)"
        case .missingCredentials:
            String(localized: "サーバーへのログインが必要です。")
        }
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
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.waitsForConnectivity = true
        config.httpAdditionalHeaders = ["Accept": "application/json"]
        return URLSession(configuration: config)
    }()

    /// 再生報告専用。報告は 1 件ずつ順に送るので、接続回復を長く待つと後続がすべて詰まる。
    /// 回復を待たず、短い期限で諦めて次へ進む。
    private static let reportingSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        config.waitsForConnectivity = false
        config.httpAdditionalHeaders = ["Accept": "application/json"]
        return URLSession(configuration: config)
    }()

    /// プレイリスト取得専用のセッション。共通セッションは `Accept: application/json` を付けるので使わない。
    private static let playlistSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.waitsForConnectivity = true
        return URLSession(configuration: config)
    }()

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

    static let clientName = "Musicfin"
    static let clientVersion = "0.1.0"

    private static let logger = Logger(subsystem: "jp.qleap.musicfin", category: "JellyfinClient")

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

    /// 通信手段は接続先やアカウントの同一性に関わらないので、比較に含めない。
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

    func url(_ path: String, query: [String: String?] = [:]) -> URL? {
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

    @concurrent
    func get<Response: Decodable & Sendable>(
        _ path: String,
        query: [String: String?] = [:],
        as _: Response.Type = Response.self
    ) async throws -> Response {
        try await send(makeRequest(path, method: "GET", query: query))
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

    private func makeRequest(_ path: String, method: String, query: [String: String?]) throws -> URLRequest {
        guard let url = url(path, query: query) else { throw JellyfinError.invalidServerURL }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(authorizationHeader, forHTTPHeaderField: "Authorization")
        return request
    }

    private func send<Response: Decodable & Sendable>(_ request: URLRequest) async throws -> Response {
        let data = try await sendRaw(request)
        do {
            return try JellyfinCoding.decoder.decode(Response.self, from: data)
        } catch {
            Self.logger.error(
                "デコード失敗 \(request.url?.path ?? "?", privacy: .public): \(String(describing: error), privacy: .public)")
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
            throw JellyfinError.transport(underlying: error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw JellyfinError.transport(underlying: String(localized: "HTTP 応答ではありません。"))
        }
        switch http.statusCode {
        case 200..<300:
            return data
        case 401, 403:
            throw JellyfinError.unauthorized
        default:
            let body = String(data: data.prefix(500), encoding: .utf8)
            throw JellyfinError.http(status: http.statusCode, body: body?.isEmpty == true ? nil : body)
        }
    }
}
