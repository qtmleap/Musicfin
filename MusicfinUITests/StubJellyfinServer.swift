import Foundation
import Network
import Synchronization

/// UI テストが実サーバーに依存せず同じ結果を得るための、`127.0.0.1` だけで待ち受ける Jellyfin の代役。
/// 追加の依存を持ち込まないよう、HTTP はテストに必要な範囲だけを自前で解釈する。
nonisolated final class StubJellyfinServer: Sendable {
    static let username = "demo"
    static let password = "secret"
    static let albumID = "album-1"
    static let albumName = "Stub Album"
    static let firstTrackID = "track-1"
    static let firstTrackName = "Stub Track One"

    /// 画面操作が遅い端末でも、検証の途中で曲が終わって状態が変わらない長さにする。
    private static let trackSeconds = 120
    private static let accessToken = "stub-token"
    private static let artistName = "Stub Artist"

    private struct Failures {
        var audio = false
        var search = false
    }

    private struct Request {
        var method: String
        var segments: [String]
        var query: [String: String]
        var headers: [String: String]
        var body: Data
    }

    private struct Response {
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

    private let failures = Mutex(Failures())
    private let connections = Mutex(Connections())
    private let listener: NWListener
    private let queue = DispatchQueue(label: "jp.qleap.musicfin.stub-server")
    private let audio = StubJellyfinServer.makeSilentWAV()

    var shouldFailAudio: Bool {
        get { failures.withLock { $0.audio } }
        set { failures.withLock { $0.audio = newValue } }
    }

    var shouldFailSearch: Bool {
        get { failures.withLock { $0.search } }
        set { failures.withLock { $0.search = newValue } }
    }

    init() throws {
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
            if let request = Self.parse(buffer) {
                send(respond(to: request), for: request, on: connection)
            } else if isComplete || error != nil {
                connection.cancel()
            } else {
                receive(on: connection, buffer: buffer)
            }
        }
    }

    /// ヘッダーと本文がそろうまでは nil を返し、続きの受信を待たせる。
    private static func parse(_ data: Data) -> Request? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)),
            let head = String(data: data[data.startIndex..<end.lowerBound], encoding: .utf8)
        else { return nil }
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().components(separatedBy: " ")
        guard requestLine.count >= 2, let components = URLComponents(string: requestLine[1]) else { return nil }

        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[line[..<colon].lowercased()] = value
        }
        let body = Data(data[end.upperBound...])
        guard body.count >= Int(headers["content-length"] ?? "") ?? 0 else { return nil }

        let query = (components.queryItems ?? []).reduce(into: [:]) { $0[$1.name] = $1.value ?? "" }
        let segments = components.path.split(separator: "/").map(String.init)
        return Request(method: requestLine[0], segments: segments, query: query, headers: headers, body: body)
    }

    private func send(_ response: Response, for request: Request, on connection: NWConnection) {
        var head = "HTTP/1.1 \(response.status) \(HTTPURLResponse.localizedString(forStatusCode: response.status))\r\n"
        var headers = response.headers
        headers["Content-Length"] = String(response.body.count)
        // 接続の使い回しを追わずに済むよう、1 要求ごとに閉じる。
        headers["Connection"] = "close"
        for (name, value) in headers { head += "\(name): \(value)\r\n" }
        head += "\r\n"

        var data = Data(head.utf8)
        if request.method != "HEAD" { data.append(response.body) }
        connection.send(
            content: data, contentContext: .finalMessage, isComplete: true,
            completion: .contentProcessed { _ in connection.cancel() })
    }

    // MARK: - ルーティング

    private func respond(to request: Request) -> Response {
        let path = request.segments
        let isRead = request.method == "GET" || request.method == "HEAD"
        let isWrite = request.method == "POST" || request.method == "DELETE"

        if isRead, path == ["System", "Info", "Public"] {
            return .json([
                "ServerName": "Stub Jellyfin", "Version": "10.10.0", "Id": "stub-server-1",
                "StartupWizardCompleted": true,
            ])
        }
        if request.method == "POST", path == ["Users", "AuthenticateByName"] {
            return authenticate(request.body)
        }
        if isRead, path == ["Items"] {
            return items(request.query)
        }
        if isRead, path == ["Artists", "AlbumArtists"] {
            let artist: [String: Any] = ["Id": "artist-1", "Name": Self.artistName, "Type": "MusicArtist"]
            return Self.page([artist], startIndex: Int(request.query["startIndex"] ?? "") ?? 0)
        }
        if isRead, path.count == 2, path[0] == "Items" {
            let all = [Self.album] + Self.tracks
            guard let item = all.first(where: { $0["Id"] as? String == path[1] }) else { return .empty(404) }
            return .json(item)
        }
        if isRead, path.count == 4, path[0] == "Items", path[2] == "Images", path[3] == "Primary" {
            return Response(headers: ["Content-Type": "image/png"], body: Self.pixel)
        }
        if isRead, path.count == 3, path[0] == "Audio", path[2] == "universal" {
            return audioResponse(range: request.headers["range"])
        }
        // 歌詞なしは Jellyfin と同じく 404 で表す。
        if isRead, path.count == 3, path[0] == "Audio", path[2] == "Lyrics" {
            return .empty(404)
        }
        if isWrite, path.count >= 2, path[0] == "Sessions", path[1] == "Playing" {
            return .empty(204)
        }
        if isWrite, path.count == 2, path[0] == "UserFavoriteItems" {
            return .empty(204)
        }
        return .empty(404)
    }

    private func authenticate(_ body: Data) -> Response {
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        guard object?["Username"] as? String == Self.username, object?["Pw"] as? String == Self.password else {
            return .empty(401)
        }
        return .json([
            "User": ["Id": "user-1", "Name": Self.username],
            "AccessToken": Self.accessToken,
            "ServerId": "stub-server-1",
        ])
    }

    private func items(_ query: [String: String]) -> Response {
        let startIndex = Int(query["startIndex"] ?? "") ?? 0
        if let term = query["searchTerm"] {
            if shouldFailSearch { return .empty(500) }
            let matches = term.localizedCaseInsensitiveContains("stub")
            return Self.page(matches ? Self.tracks + [Self.album] : [], startIndex: startIndex)
        }
        if let parent = query["parentId"] {
            return Self.page(parent == Self.albumID ? Self.tracks : [], startIndex: startIndex)
        }
        // お気に入りと再生履歴は空にして、ホームの内容を最近追加の 1 枚に固定する。
        if query["filters"] != nil { return Self.page([], startIndex: startIndex) }
        switch query["includeItemTypes"] {
        case "MusicAlbum": return Self.page([Self.album], startIndex: startIndex)
        case "Audio": return Self.page(Self.tracks, startIndex: startIndex)
        default: return Self.page([], startIndex: startIndex)
        }
    }

    private static func page(_ items: [[String: Any]], startIndex: Int) -> Response {
        .json([
            "Items": Array(items.dropFirst(startIndex)),
            "TotalRecordCount": items.count,
            "StartIndex": startIndex,
        ])
    }

    /// AVPlayer は先頭 2 byte を試し読みしてから分割して取りに来るので、範囲指定に応える必要がある。
    private func audioResponse(range: String?) -> Response {
        if shouldFailAudio { return .empty(500) }
        var headers = ["Content-Type": "audio/wav", "Accept-Ranges": "bytes"]
        guard let range, range.hasPrefix("bytes=") else { return Response(headers: headers, body: audio) }

        let bounds = range.dropFirst("bytes=".count).split(separator: "-", omittingEmptySubsequences: false)
        let size = audio.count
        var start = 0
        var end = size - 1
        if bounds.count == 2, let first = Int(bounds[0]) {
            start = first
            end = min(Int(bounds[1]) ?? end, end)
        } else if bounds.count == 2, let suffix = Int(bounds[1]) {
            start = max(size - suffix, 0)
        }
        guard start >= 0, start <= end else {
            return Response(status: 416, headers: ["Content-Range": "bytes */\(size)"])
        }
        headers["Content-Range"] = "bytes \(start)-\(end)/\(size)"
        return Response(status: 206, headers: headers, body: audio.subdata(in: start..<(end + 1)))
    }

    // MARK: - 固定データ

    private static var album: [String: Any] {
        [
            "Id": albumID, "Name": albumName, "Type": "MusicAlbum", "AlbumArtist": artistName,
            "ProductionYear": 2024, "Genres": ["Stub Genre"], "ChildCount": 2,
            "ImageTags": ["Primary": "stub-tag"], "UserData": ["IsFavorite": false],
        ]
    }

    private static var tracks: [[String: Any]] {
        [track(firstTrackID, firstTrackName, number: 1), track("track-2", "Stub Track Two", number: 2)]
    }

    private static func track(_ id: String, _ name: String, number: Int) -> [String: Any] {
        [
            "Id": id, "Name": name, "Type": "Audio", "Album": albumName, "AlbumId": albumID,
            "AlbumArtist": artistName, "Artists": [artistName], "IndexNumber": number,
            "ParentIndexNumber": 1, "RunTimeTicks": Int64(trackSeconds) * 10_000_000,
            "AlbumPrimaryImageTag": "stub-tag", "UserData": ["IsFavorite": false],
        ]
    }

    private static let pixel =
        Data(
            base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jWZkAAAAASUVORK5CYII="
        ) ?? Data()

    /// 音声ファイルを同梱せずに済むよう、無音の 16 bit モノラル PCM をメモリ上で組み立てる。
    private static func makeSilentWAV() -> Data {
        let sampleRate = 8_000
        let bytesPerSample = 2
        let payload = sampleRate * bytesPerSample * trackSeconds
        var data = Data()
        func append(_ text: String) { data.append(contentsOf: text.utf8) }
        func append<Value: FixedWidthInteger>(_ value: Value) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        append("RIFF")
        append(UInt32(36 + payload))
        append("WAVE")
        append("fmt ")
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(sampleRate))
        append(UInt32(sampleRate * bytesPerSample))
        append(UInt16(bytesPerSample))
        append(UInt16(bytesPerSample * 8))
        append("data")
        append(UInt32(payload))
        data.append(Data(count: payload))
        return data
    }
}
