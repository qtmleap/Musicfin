import Foundation
import Network
import Synchronization

/// UI テストが実サーバーに依存せず同じ結果を得るための、`127.0.0.1` だけで待ち受ける Jellyfin の代役。
/// 追加の依存を持ち込まないよう、HTTP はテストに必要な範囲だけを自前で解釈する。
nonisolated final class StubJellyfinServer: Sendable {
    /// 蔵書の規模。画面の内容を固定したいテストは小さい方、負荷計測は大きい方を使う。
    enum DatasetPreset: Sendable {
        case compact
        /// 250 アルバム・2,500 曲・80 アーティスト・20 プレイリスト・お気に入り 250 件・24 ジャンル。
        case largeScale

        fileprivate var library: StubLibrary {
            switch self {
            case .compact: .compact
            case .largeScale: .largeScale
            }
        }
    }

    enum LyricsMode: Sendable { case synced, unsynced, notFound, serverError }

    /// 届いた要求の控え。画面の表示だけでは、送信の重複や送り忘れを見分けられない。
    struct RequestRecord: Equatable, Sendable {
        var method: String
        var path: String
        /// 音声を先頭の試し読みで終えたのか、本体まで取りに来たのかを見分ける。
        var range: String?
    }

    static let username = "demo"
    static let password = "secret"
    static let albumID = "album-1"
    static let albumName = "Stub Album"
    static let firstTrackID = "track-1"
    static let firstTrackName = "Stub Track One"
    static let secondTrackID = "track-2"
    static let secondTrackName = "Stub Track Two"

    /// テストと通信の両方から触る値。まとめて 1 つの錠で守る。
    struct State {
        var shouldFailAudio = false
        var shouldFailSearch = false
        var shouldFailSongs = false
        var shouldFailHomeFeed = false
        var shouldFailLyrics = false
        var shouldFailFavorite = false
        var lyricsMode = LyricsMode.notFound
        var favoriteIDs: Set<String> = []
        var isQuickConnectApproved = false
        var quickConnectAttempts = 0
        var requests: [RequestRecord] = []
        /// 圏外を模して、すべての要求を失敗させる。
        var isOffline = false
        var playlists: [StubPlaylist] = []
        /// 編集を 403 で断るプレイリスト。
        var readOnlyPlaylistIDs: Set<String> = []
        /// いま通用するトークン。ログインではこれを渡し、認証の要る要求はこれと照らし合わせる。
        var activeToken = "stub-token"
        var isEmptyLibrary = false
    }

    struct Request {
        var method: String
        var segments: [String]
        var query: [String: String]
        var headers: [String: String]
        var body: Data
    }

    private enum ParseResult {
        /// ヘッダーか本文の続きを待つ。
        case incomplete
        case request(Request)
        case rejected(status: Int)
    }

    struct Response {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()

        static func json(_ object: Any, status: Int = 200) -> Response {
            let body = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
            return Response(status: status, headers: ["Content-Type": "application/json"], body: body)
        }

        static func empty(_ status: Int) -> Response { Response(status: status) }
    }

    private struct Connections {
        var active: [ObjectIdentifier: NWConnection] = [:]
        var isStopped = false
    }

    private enum StartFailure: Error { case notReady }

    let library: StubLibrary
    let state: Mutex<State>
    private let connections = Mutex(Connections())
    private let listener: NWListener
    private let queue = DispatchQueue(label: "jp.qleap.musicfin.stub-server")

    var shouldFailAudio: Bool {
        get { state.withLock { $0.shouldFailAudio } }
        set { state.withLock { $0.shouldFailAudio = newValue } }
    }

    var shouldFailSearch: Bool {
        get { state.withLock { $0.shouldFailSearch } }
        set { state.withLock { $0.shouldFailSearch = newValue } }
    }

    /// 曲一覧だけを失敗させる。検索やアルバムの収録曲は巻き込まない。
    var shouldFailSongs: Bool {
        get { state.withLock { $0.shouldFailSongs } }
        set { state.withLock { $0.shouldFailSongs = newValue } }
    }

    /// ホームの一部だけが欠けた状態を作るため、お気に入りの取得だけを失敗させる。
    var shouldFailHomeFeed: Bool {
        get { state.withLock { $0.shouldFailHomeFeed } }
        set { state.withLock { $0.shouldFailHomeFeed = newValue } }
    }

    /// `lyricsMode` を保ったまま失敗させ、戻せば同じ歌詞で再試行できるようにする。
    var shouldFailLyrics: Bool {
        get { state.withLock { $0.shouldFailLyrics } }
        set { state.withLock { $0.shouldFailLyrics = newValue } }
    }

    /// 失敗した要求は控えに残すが、お気に入りの状態は変えない。
    var shouldFailFavorite: Bool {
        get { state.withLock { $0.shouldFailFavorite } }
        set { state.withLock { $0.shouldFailFavorite = newValue } }
    }

    var lyricsMode: LyricsMode {
        get { state.withLock { $0.lyricsMode } }
        set { state.withLock { $0.lyricsMode = newValue } }
    }

    var favoriteIDs: Set<String> {
        get { state.withLock { $0.favoriteIDs } }
        set { state.withLock { $0.favoriteIDs = newValue } }
    }

    /// 最後に発行した Quick Connect のコードを承認済みとして扱う。
    var isQuickConnectApproved: Bool {
        get { state.withLock { $0.isQuickConnectApproved } }
        set { state.withLock { $0.isQuickConnectApproved = newValue } }
    }

    /// 最後に発行した Quick Connect のコード。まだ始まっていなければ nil。
    var quickConnectCode: String? {
        let attempts = state.withLock { $0.quickConnectAttempts }
        return attempts > 0 ? Self.quickConnectCode(attempt: attempts) : nil
    }

    /// 曲を 1 つも入れていない、立てたばかりのサーバーを模す。
    var isEmptyLibrary: Bool {
        get { state.withLock { $0.isEmptyLibrary } }
        set { state.withLock { $0.isEmptyLibrary = newValue } }
    }

    var activeToken: String { state.withLock { $0.activeToken } }

    /// 配ったトークンを使用中に失効させる。古い値が再び通らないよう、毎回違う値へ替える。
    func expireCurrentToken() {
        state.withLock { $0.activeToken = "stub-token-\(UUID().uuidString)" }
    }

    var requests: [RequestRecord] { state.withLock { $0.requests } }

    /// お気に入りの更新だけを届いた順に返す。経路の新旧は問わず、`POST <曲 ID>` の形へ揃える。
    var favoriteRequests: [String] {
        requests.compactMap { record in
            let path = record.path.split(separator: "/").map(String.init)
            return Self.favoriteItemID(path).map { "\(record.method) \($0)" }
        }
    }

    init(preset: DatasetPreset = .compact) throws {
        let library = preset.library
        self.library = library
        state = Mutex(State(favoriteIDs: library.initialFavorites, playlists: library.initialPlaylists))
        // 初回だけ掛かる生成を、待ち受けを始める前に済ませる。
        _ = StubMedia.silentWAV
        let parameters = NWParameters.tcp
        // LAN へ公開しない。ポートは並行する実行とぶつからないよう OS に選ばせる。
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    /// 待ち受けが始まるまで待ち、アプリに入力する URL を返す。
    func start() throws -> String {
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready, .failed, .cancelled: ready.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            accept(connection)
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 10) == .success, case .ready = listener.state,
            let port = listener.port?.rawValue, port != 0
        else { throw StartFailure.notReady }
        return "http://127.0.0.1:\(port)"
    }

    /// 待ち受けを止めても受理済みの接続は残るので、次のテストへ持ち越さないよう一緒に閉じる。
    func stop() {
        listener.cancel()
        let active = connections.withLock { connections in
            connections.isStopped = true
            defer { connections.active = [:] }
            return Array(connections.active.values)
        }
        for connection in active { connection.cancel() }
    }

    private func accept(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        // 停止と入れ違いに届いた接続は、控えに載らず閉じられなくなるので受け付けない。
        let isAccepted = connections.withLock { connections in
            guard !connections.isStopped else { return false }
            connections.active[id] = connection
            return true
        }
        guard isAccepted else {
            connection.cancel()
            return
        }
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            switch state {
            case .failed: connection?.cancel()
            case .cancelled: self?.connections.withLock { $0.active[id] = nil }
            default: break
            }
        }
        connection.start(queue: queue)
        receive(on: connection, buffer: Data())
    }

    // MARK: - HTTP

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) {
            [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            switch Self.parse(buffer) {
            case .request(let request):
                let record = RequestRecord(
                    method: request.method, path: "/" + request.segments.joined(separator: "/"),
                    range: request.headers["range"])
                state.withLock { $0.requests.append(record) }
                send(respond(to: request), includesBody: request.method != "HEAD", on: connection)
            case .rejected(let status):
                send(.empty(status), includesBody: false, on: connection)
            case .incomplete where isComplete || error != nil:
                connection.cancel()
            case .incomplete:
                receive(on: connection, buffer: buffer)
            }
        }
    }

    /// 解釈できない要求を本文なしとして通すとテストが誤って成功するので、明示して断る。
    private static func parse(_ data: Data) -> ParseResult {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return .incomplete }
        guard let head = String(data: data[data.startIndex..<end.lowerBound], encoding: .utf8) else {
            return .rejected(status: 400)
        }
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().components(separatedBy: " ")
        guard requestLine.count >= 2, let components = URLComponents(string: requestLine[1]) else {
            return .rejected(status: 400)
        }

        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":"), !line[..<colon].contains(where: \.isWhitespace) else {
                return .rejected(status: 400)
            }
            let name = line[..<colon].lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            // 重複した指定は後勝ちにせず連結し、下の検査で不正として弾けるようにする。
            headers[name] = headers[name].map { "\($0), \(value)" } ?? value
        }
        // chunked などは組み立て直せないので受け付けない。
        guard headers["transfer-encoding"] == nil else { return .rejected(status: 501) }
        var length = 0
        if let value = headers["content-length"] {
            // `Int` は符号付きも受け付けるので、先に数字だけであることを確かめる。
            guard value.wholeMatch(of: /[0-9]+/) != nil, let parsed = Int(value) else {
                return .rejected(status: 400)
            }
            length = parsed
        }
        let body = data[end.upperBound...]
        guard body.count >= length else { return .incomplete }

        // Jellyfin はクエリ名の大小を区別しないので、揃えてから引く。
        let query = (components.queryItems ?? []).reduce(into: [:]) { $0[$1.name.lowercased()] = $1.value ?? "" }
        let segments = components.path.split(separator: "/").map(String.init)
        return .request(
            Request(
                method: requestLine[0], segments: segments, query: query, headers: headers,
                body: Data(body.prefix(length))))
    }

    private func send(_ response: Response, includesBody: Bool, on connection: NWConnection) {
        var head = "HTTP/1.1 \(response.status) \(HTTPURLResponse.localizedString(forStatusCode: response.status))\r\n"
        var headers = response.headers
        headers["Content-Length"] = String(response.body.count)
        // 接続の使い回しを追わずに済むよう、1 要求ごとに閉じる。
        headers["Connection"] = "close"
        for (name, value) in headers { head += "\(name): \(value)\r\n" }
        head += "\r\n"

        var data = Data(head.utf8)
        if includesBody { data.append(response.body) }
        connection.send(
            content: data, contentContext: .finalMessage, isComplete: true,
            completion: .contentProcessed { _ in connection.cancel() })
    }
}
