import Foundation
import Synchronization

/// 送信内容を記録し、決めた応答を返す代役。
private nonisolated final class FakeTransport: JellyfinTransport {
    struct Sent: Sendable {
        var request: URLRequest
        var isReport: Bool
    }

    typealias Reply = @Sendable (URLRequest) throws -> (Data, URLResponse)

    private let sent = Mutex<[Sent]>([])
    private let reply: Reply

    init(_ reply: @escaping Reply) { self.reply = reply }

    convenience init(status: Int, body: String = "") {
        self.init { request in (Data(body.utf8), try httpResponse(request, status: status)) }
    }

    var last: Sent {
        guard let last = sent.withLock({ $0.last }) else { fail("要求が送られていない", line: #line) }
        return last
    }

    var count: Int { sent.withLock { $0.count } }

    func data(for request: URLRequest, isReport: Bool) async throws -> (Data, URLResponse) {
        sent.withLock { $0.append(Sent(request: request, isReport: isReport)) }
        return try reply(request)
    }

    func playlistLines(
        for request: URLRequest,
        acceptingMIMETypes: Set<String>
    ) async throws -> (lines: [String], response: HTTPURLResponse)? { nil }
}

private nonisolated struct Payload: Codable, Sendable, Equatable {
    var someValue: Int
}

private nonisolated func httpResponse(_ request: URLRequest, status: Int) throws -> HTTPURLResponse {
    guard let url = request.url,
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
    else { throw URLError(.badURL) }
    return response
}

@main
struct JellyfinClientTests {
    static func main() async throws {
        configuresSessions()
        buildsURLs()
        try await rejectsUnsafePathSegments()
        buildsAuthorizationHeader()
        comparesByConnection()
        try await setsContentTypeOnlyWithBody()
        try await decodesResponses()
        await classifiesFailures()
        await preservesCancellation()
        try await treatsMissingLyricsAsNil()
        try await sendsPlaybackReports()
        await requiresCredentials()
        print("JellyfinClient: sessions, URLs, path segments, bodies, failures, cancellation, reports passed")
    }

    // MARK: - セッション

    private static func configuresSessions() {
        let json = ["Accept": "application/json"]
        let interactive = URLSessionJellyfinTransport.interactiveSessionConfiguration()
        expectConfiguration(interactive, request: 15, resource: 30, headers: json)
        let reporting = URLSessionJellyfinTransport.reportingSessionConfiguration()
        expectConfiguration(reporting, request: 10, resource: 15, headers: json)
        let hls = URLSessionJellyfinTransport.hlsSessionConfiguration()
        expectConfiguration(hls, request: 10, resource: 15, headers: nil)
    }

    private static func expectConfiguration(
        _ config: URLSessionConfiguration, request: TimeInterval, resource: TimeInterval, headers: [String: String]?,
        line: UInt = #line
    ) {
        expect(!config.waitsForConnectivity, "接続回復を待たない", line: line)
        expect(config.timeoutIntervalForRequest == request, "要求の期限", line: line)
        expect(config.timeoutIntervalForResource == resource, "全体の期限", line: line)
        expect(config.httpAdditionalHeaders as? [String: String] == headers, "共通ヘッダー", line: line)
    }

    // MARK: - URL とヘッダー

    private static func buildsURLs() {
        for base in ["https://example.com/jellyfin", "https://example.com/jellyfin/"] {
            let client = makeClient(FakeTransport(status: 200), base: base)
            for path in ["/Items", "Items"] {
                expect(client.url(path)?.absoluteString == "https://example.com/jellyfin/Items", "\(base) + \(path)")
            }
        }

        let client = makeClient(FakeTransport(status: 200))
        expect(
            client.url("/Items", query: ["b": "2", "a": "1", "c": nil])?.absoluteString
                == "https://example.com/Items?a=1&b=2", "名前順に並べ、nil は省く")
        expect(client.url("/Items", query: ["a": nil])?.absoluteString == "https://example.com/Items", "空のクエリ")
        expect(query(client, "a+b") == "q=a%2Bb", "+ は空白と誤解されないよう符号化する")
        expect(query(client, "a&b=c") == "q=a%26b%3Dc", "区切り文字を値として送る")
        expect(query(client, "宇多田") == "q=%E5%AE%87%E5%A4%9A%E7%94%B0", "日本語は UTF-8 で符号化する")
        expect(query(client, "100% +1") == "q=100%25%20%2B1", "% を二重に符号化しない")
    }

    private static func rejectsUnsafePathSegments() async throws {
        let transport = FakeTransport(status: 200, body: #"{"Id":"a"}"#)
        let client = makeClient(transport)
        for id in ["", ".", "..", "/", "a/b", "../a", #"a\b"#] {
            let calls: [() async throws -> Void] = [
                { _ = try await client.fetchItem(id: id) },
                { _ = try await client.fetchTracks(inPlaylist: id) },
                { _ = try await client.fetchInstantMix(from: id) },
                { _ = try await client.fetchLyrics(itemID: id) },
                { try await client.setFavorite(true, itemID: id) },
                { try await client.setFavorite(false, itemID: id) },
            ]
            for (index, call) in calls.enumerated() {
                do {
                    try await call()
                    fail("呼び出し \(index) は ID「\(id)」を拒否するはず", line: #line)
                } catch JellyfinError.invalidPathSegment {
                } catch { fail("呼び出し \(index) の想定外の失敗: \(error)", line: #line) }
            }
        }
        expect(transport.count == 0, "不正な ID では要求を送らない")
        for path in ["", "/", "/Items/", "/Items//Images", "/Items/./Images", "/Items/../Images"] {
            expect(client.url(path) == nil, "不正なパスは URL にしない: \(path)")
        }

        // 符号化が 0 回だとクエリや断片に化け、2 回だと別の ID になる。
        for (id, encoded) in [("a..b", "a..b"), ("a b", "a%20b"), ("50%", "50%25"), ("a?b#c", "a%3Fb%23c")] {
            _ = try await client.fetchItem(id: id)
            let path = transport.last.request.url?.path(percentEncoded: true)
            expect(path == "/Items/\(encoded)", "1 度だけ符号化する: \(String(describing: path))")
        }
    }

    private static func query(_ client: JellyfinClient, _ value: String) -> String? {
        client.url("/Items", query: ["q": value])?.query(percentEncoded: true)
    }

    private static func buildsAuthorizationHeader() {
        let transport = FakeTransport(status: 200)
        let version = JellyfinClient.clientVersion
        let prefix = #"MediaBrowser Client="Musicfin", Device="iPhone", DeviceId="device", Version="\#(version)""#
        let authenticated = makeClient(transport)
        let anonymous = makeClient(transport, token: nil, userID: nil)
        expect(anonymous.authorizationHeader == prefix, "未ログインならトークンを含めない")
        expect(authenticated.authorizationHeader == prefix + #", Token="token""#, "ログイン後はトークンを含める")
        expect(authenticated.isAuthenticated && !anonymous.isAuthenticated, "ログイン状態の判定")
    }

    private static func comparesByConnection() {
        let client = makeClient(FakeTransport(status: 200))
        expect(client == makeClient(FakeTransport(status: 500)), "通信手段の違いは同一性に影響しない")
        expect(client != makeClient(FakeTransport(status: 200), token: "other"), "トークンが違えば別")
        expect(client != makeClient(FakeTransport(status: 200), userID: "other"), "ユーザーが違えば別")
        expect(client != makeClient(FakeTransport(status: 200), base: "https://other.example"), "接続先が違えば別")
    }

    // MARK: - 送受信

    private static func setsContentTypeOnlyWithBody() async throws {
        let transport = FakeTransport(status: 200, body: #"{"SomeValue":1}"#)
        let client = makeClient(transport)

        _ = try await client.get("/Path", query: ["a": "1"], as: Payload.self)
        expectBodyless(transport.last, method: "GET")
        expect(transport.last.request.url?.absoluteString == "https://example.com/Path?a=1", "GET のクエリ")
        expect(
            transport.last.request.value(forHTTPHeaderField: "Authorization") == client.authorizationHeader,
            "認証ヘッダーを付ける")
        _ = try await client.post("/Path", as: Payload.self)
        expectBodyless(transport.last, method: "POST")
        try await client.post("/Path")
        expectBodyless(transport.last, method: "POST")
        try await client.delete("/Path")
        expectBodyless(transport.last, method: "DELETE")

        _ = try await client.post("/Path", body: Payload(someValue: 2), as: Payload.self)
        expectJSON(transport.last, ["SomeValue": 2])
        expect(!transport.last.isReport, "通常の POST は報告扱いにしない")
        try await client.postReport("/Path", body: Payload(someValue: 3))
        expectJSON(transport.last, ["SomeValue": 3])
        expect(transport.last.isReport, "報告は専用の経路で送る")
    }

    private static func expectBodyless(_ sent: FakeTransport.Sent, method: String, line: UInt = #line) {
        expect(sent.request.httpMethod == method, "メソッドは \(method)", line: line)
        expect(sent.request.httpBody == nil, "本文を付けない", line: line)
        expect(sent.request.value(forHTTPHeaderField: "Content-Type") == nil, "Content-Type を付けない", line: line)
        expect(!sent.isReport, "報告扱いにしない", line: line)
    }

    private static func expectJSON(_ sent: FakeTransport.Sent, _ expected: NSDictionary, line: UInt = #line) {
        expect(sent.request.httpMethod == "POST", "メソッドは POST", line: line)
        expect(
            sent.request.value(forHTTPHeaderField: "Content-Type") == "application/json", "Content-Type", line: line)
        let body = sent.request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? NSDictionary
        expect(body == expected, "本文が一致しない: \(String(describing: body))", line: line)
    }

    private static func decodesResponses() async throws {
        let decoded: Payload = try await makeClient(FakeTransport(status: 200, body: #"{"SomeValue":7}"#)).get("/Path")
        expect(decoded == Payload(someValue: 7), "PascalCase の応答を読む")

        let empty = makeClient(FakeTransport(status: 204))
        try await empty.post("/Path")
        try await empty.delete("/Path")
        try await empty.postReport("/Path", body: Payload(someValue: 1))
    }

    private static func classifiesFailures() async {
        for status in [401, 403] {
            guard case .unauthorized = await failure(FakeTransport(status: status)) else {
                fail("\(status) は認証失敗", line: #line)
            }
        }
        guard case .http(404, "missing") = await failure(FakeTransport(status: 404, body: "missing")) else {
            fail("404 は本文を添える", line: #line)
        }
        guard case .http(500, nil) = await failure(FakeTransport(status: 500)) else {
            fail("空の本文は nil にする", line: #line)
        }
        let long = String(repeating: "x", count: 600)
        guard case .http(500, let body?) = await failure(FakeTransport(status: 500, body: long)) else {
            fail("500 は本文を添える", line: #line)
        }
        expect(body.count == 500, "長い本文は切り詰める")
        guard case .decoding = await failure(FakeTransport(status: 200, body: "<html>")) else {
            fail("JSON でない応答は解釈の失敗", line: #line)
        }
        let nonHTTP = FakeTransport { request in
            guard let url = request.url else { throw URLError(.badURL) }
            return (Data(), URLResponse(url: url, mimeType: nil, expectedContentLength: 0, textEncodingName: nil))
        }
        guard case .transport = await failure(nonHTTP) else { fail("HTTP でない応答は通信の失敗", line: #line) }
        guard case .transport = await failure(FakeTransport { _ in throw URLError(.timedOut) }) else {
            fail("時間切れは通信の失敗", line: #line)
        }
    }

    private static func failure(_ transport: FakeTransport) async -> JellyfinError? {
        do {
            _ = try await makeClient(transport).get("/Path", as: Payload.self)
            return nil
        } catch {
            return error as? JellyfinError
        }
    }

    /// 取り消しを通信エラーに包むと、画面を離れただけで失敗表示が出る。
    private static func preservesCancellation() async {
        for transport in [
            FakeTransport { _ in throw CancellationError() }, FakeTransport { _ in throw URLError(.cancelled) },
        ] {
            await expectCancellation { _ = try await makeClient(transport).get("/Path", as: Payload.self) }
            await expectCancellation { try await makeClient(transport).post("/Path") }
            await expectCancellation {
                try await makeClient(transport).postReport("/Path", body: Payload(someValue: 1))
            }
        }

        // 取り消しと同時に別の通信エラーが届いた場合も、取り消しとして扱う。
        let lost = makeClient(FakeTransport { _ in throw URLError(.networkConnectionLost) })
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await lost.post("/Path")
        }
        await expectCancellation { try await task.value }
    }

    private static func expectCancellation(line: UInt = #line, _ body: () async throws -> Void) async {
        do {
            try await body()
            fail("失敗するはず", line: line)
        } catch {
            expect(error is CancellationError, "取り消しのまま伝える: \(error)", line: line)
        }
    }

    // MARK: - 個別の API

    private static func treatsMissingLyricsAsNil() async throws {
        let missing = try await makeClient(FakeTransport(status: 404)).fetchLyrics(itemID: "a")
        expect(missing == nil, "歌詞なしは nil")

        let body = #"{"Lyrics":[{"Start":15000000,"Text":"la"}]}"#
        let transport = FakeTransport(status: 200, body: body)
        let lines = try await makeClient(transport).fetchLyrics(itemID: "a")
        expect(lines?.first?.startSeconds == 1.5 && lines?.first?.text == "la", "歌詞を読む")
        expect(transport.last.request.url?.path == "/Audio/a/Lyrics", "歌詞のパス")

        do {
            _ = try await makeClient(FakeTransport(status: 500)).fetchLyrics(itemID: "a")
            fail("サーバー障害を歌詞なしと混同しない", line: #line)
        } catch JellyfinError.http(500, _) {
        } catch { fail("想定外の失敗: \(error)", line: #line) }
    }

    private static func sendsPlaybackReports() async throws {
        let transport = FakeTransport(status: 204)
        let client = makeClient(transport)
        let progress = PlaybackProgressBody(
            itemId: "a", playSessionId: "s", positionTicks: TimeInterval(1.5).ticks, isPaused: true)
        let expected: NSDictionary = [
            "ItemId": "a", "PlaySessionId": "s", "PositionTicks": 15_000_000, "IsPaused": true, "IsMuted": false,
            "CanSeek": true, "PlayMethod": "DirectStream", "RepeatMode": "RepeatNone",
        ]

        try await client.reportPlaybackStart(progress)
        expectReport(transport.last, path: "/Sessions/Playing", expected)
        try await client.reportPlaybackProgress(progress)
        expectReport(transport.last, path: "/Sessions/Playing/Progress", expected)
        try await client.reportPlaybackStopped(
            PlaybackStoppedBody(itemId: "a", playSessionId: "s", positionTicks: 20_000_000))
        expectReport(
            transport.last, path: "/Sessions/Playing/Stopped",
            ["ItemId": "a", "PlaySessionId": "s", "PositionTicks": 20_000_000])
    }

    private static func expectReport(
        _ sent: FakeTransport.Sent, path: String, _ body: NSDictionary, line: UInt = #line
    ) {
        expect(sent.request.url?.path == path, "報告のパスは \(path)", line: line)
        expect(sent.isReport, "報告は専用の経路で送る", line: line)
        expectJSON(sent, body, line: line)
    }

    private static func requiresCredentials() async {
        let transport = FakeTransport(status: 200)
        let client = makeClient(transport, userID: nil)
        let calls: [() async throws -> Void] = [
            { _ = try await client.fetchAlbums() },
            { _ = try await client.fetchItem(id: "a") },
            { _ = try await client.fetchTracks(inPlaylist: "a") },
            { _ = try await client.fetchInstantMix(from: "a") },
            { try await client.setFavorite(true, itemID: "a") },
        ]
        for (index, call) in calls.enumerated() {
            do {
                try await call()
                fail("呼び出し \(index) は失敗するはず", line: #line)
            } catch JellyfinError.missingCredentials {
            } catch { fail("呼び出し \(index) の想定外の失敗: \(error)", line: #line) }
        }
        expect(transport.count == 0, "未ログインのまま要求を送らない")
    }

    private static func makeClient(
        _ transport: FakeTransport, base: String = "https://example.com", token: String? = "token",
        userID: String? = "user"
    ) -> JellyfinClient {
        guard let url = URL(string: base) else { fail("URL を作れない: \(base)", line: #line) }
        return JellyfinClient(
            serverURL: url, deviceID: "device", accessToken: token, userID: userID, transport: transport)
    }
}

// 最適化ビルドでも検証が消えないよう、`assert` を使わずに終了コードで失敗を伝える。
private nonisolated func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: UInt = #line) {
    guard condition() else { fail(message, line: line) }
}

private nonisolated func fail(_ message: String, line: UInt) -> Never {
    FileHandle.standardError.write(Data("JellyfinClientTests:\(line) failed: \(message)\n".utf8))
    exit(1)
}
