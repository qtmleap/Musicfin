import Foundation
import Synchronization

/// 送信内容を記録し、決めた応答を返す代役。
private nonisolated final class FakeTransport: JellyfinTransport {
    typealias Sent = (request: URLRequest, isReport: Bool)
    typealias Reply = @Sendable (URLRequest) throws -> (Data, URLResponse)
    private let sent = Mutex<[Sent]>([])
    private let reply: Reply
    init(_ reply: @escaping Reply) { self.reply = reply }
    convenience init(status: Int, body: String = "") {
        self.init { request in (Data(body.utf8), httpResponse(request, status: status)) }
    }

    /// 一覧を要求された範囲だけ切り出して返す。`total` は申告する件数（`totals` は種別ごと）、`available` は実際に返せる件数。
    convenience init(total: Int = 0, available: Int? = nil, totals: [String: Int] = [:]) {
        self.init { request in
            let query = queryItems(request)
            let type = query["includeItemTypes"] ?? "Audio"
            let total = totals[type] ?? total
            let (start, limit) = (Int(query["startIndex"] ?? "") ?? 0, Int(query["limit"] ?? "") ?? total)
            let range = start..<max(start, min(start + limit, available ?? total))
            let items = range.map { #"{"Id":"item-\#($0)","Type":"\#(type)"}"# }.joined(separator: ",")
            let body = #"{"Items":[\#(items)],"TotalRecordCount":\#(total),"StartIndex":\#(start)}"#
            return (Data(body.utf8), httpResponse(request, status: 200))
        }
    }

    var all: [Sent] { sent.withLock { $0 } }
    var last: Sent { all.last! }
    var count: Int { all.count }

    func data(for request: URLRequest, isReport: Bool) async throws -> (Data, URLResponse) {
        sent.withLock { $0.append((request, isReport)) }
        return try reply(request)
    }

    func playlistLines(
        for request: URLRequest, acceptingMIMETypes: Set<String>
    ) async throws -> (lines: [String], response: HTTPURLResponse)? { nil }
}

private nonisolated struct Payload: Codable, Sendable, Equatable { var someValue: Int }
private nonisolated func httpResponse(_ request: URLRequest, status: Int) -> HTTPURLResponse {
    HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
}

private nonisolated func ids(_ range: Range<Int>) -> [String] { range.map { "item-\($0)" } }
private nonisolated func queryItems(_ request: URLRequest) -> [String: String] {
    let items = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
    return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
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
        try await readsEveryPage()
        try await searchesEachType()
        try await queriesMusic()
        await requiresCredentials()
        print("JellyfinClient: sessions, URLs, bodies, failures, cancellation, reports, paging, queries passed")
    }

    private static func configuresSessions() {
        typealias Transport = URLSessionJellyfinTransport
        let json = ["Accept": "application/json"]
        for (name, config, request, resource, headers) in [
            ("画面", Transport.interactiveSessionConfiguration(), 15.0, 30.0, json),
            ("報告", Transport.reportingSessionConfiguration(), 10, 15, json),
            ("HLS", Transport.hlsSessionConfiguration(), 10, 15, nil),
        ] {
            expect(!config.waitsForConnectivity, "\(name): 接続回復を待たない")
            expect(config.timeoutIntervalForRequest == request, "\(name): 要求の期限")
            expect(config.timeoutIntervalForResource == resource, "\(name): 全体の期限")
            expect(config.httpAdditionalHeaders as? [String: String] == headers, "\(name): 共通ヘッダー")
        }
    }

    // MARK: - URL とヘッダー

    private static func buildsURLs() {
        for base in ["https://example.com/jellyfin", "https://example.com/jellyfin/"] {
            let client = makeClient(FakeTransport(status: 200), base: base)
            let urls = ["/Items", "Items"].map { client.url($0)?.absoluteString }
            expect(urls.allSatisfy { $0 == "https://example.com/jellyfin/Items" }, "\(base): \(urls)")
        }
        let client = makeClient(FakeTransport(status: 200))
        expect(client.url("/Items", query: ["b": "2", "a": "1", "c": nil])?.query() == "a=1&b=2", "名前順に並べ、nil は省く")
        expect(client.url("/Items", query: ["a": nil])?.query() == nil, "空のクエリ")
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
                { _ = try await client.fetchItem(id: id) }, { _ = try await client.fetchTracks(inPlaylist: id) },
                { _ = try await client.fetchInstantMix(from: id) }, { _ = try await client.fetchLyrics(itemID: id) },
                { try await client.setFavorite(true, itemID: id) }, { try await client.setFavorite(false, itemID: id) },
            ]
            for (n, call) in calls.enumerated() { await expectFailure("invalidPathSegment", "\(n) は「\(id)」を拒否", call) }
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
        let version = JellyfinClient.clientVersion
        let prefix = #"MediaBrowser Client="Musicfin", Device="iPhone", DeviceId="device", Version="\#(version)""#
        let authenticated = makeClient(FakeTransport(status: 200))
        let anonymous = makeClient(FakeTransport(status: 200), token: nil, userID: nil)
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
        expect(client.authorizationHeader == transport.last.request.value(forHTTPHeaderField: "Authorization"), "認証")
        _ = try await client.post("/Path", as: Payload.self)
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
        expect(sent.request.value(forHTTPHeaderField: "Content-Type") == "application/json", "Content-Type", line: line)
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

    /// 状態コード・応答の本文・デコーダーや URLSession の説明を画面へ出さない。どれも日本語 1 文の文言には現れない。
    /// 権限不足やログイン前の失敗まで失効として伝えると、使えるセッションを捨ててしまう。
    private static func classifiesFailures() async {
        let nonHTTP = FakeTransport { request in
            (Data(), URLResponse(url: request.url!, mimeType: nil, expectedContentLength: 0, textEncodingName: nil))
        }
        let (long, cut) = (String(repeating: "x", count: 600), String(repeating: "x", count: 500))
        let cases: [(FakeTransport, String, String)] = [
            (.init(status: 401, body: "no"), "unauthorized", "認証に失敗しました。再度ログインしてください。"),
            (.init(status: 403, body: "no"), "forbidden", "読み込めませんでした"),
            (.init(status: 404, body: "no"), #"http(status: 404, body: Optional("no"))"#, "読み込めませんでした"),
            (.init(status: 500), "http(status: 500, body: nil)", "読み込めませんでした"),
            (.init(status: 500, body: long), #"http(status: 500, body: Optional("\#(cut)"))"#, "読み込めませんでした"),
            (.init(status: 200, body: "<html>"), "decoding(underlying: ", "サーバーの応答を解釈できませんでした。"),
            (nonHTTP, "transport(underlying: ", "サーバーに接続できませんでした。"),
            (.init { _ in throw URLError(.timedOut) }, "transport(underlying: ", "サーバーに接続できませんでした。"),
        ]
        for (transport, kind, message) in cases {
            for token in ["token", nil] {
                let rejections = Mutex(0)
                var client = makeClient(transport, token: token)
                client.onUnauthorized = { rejections.withLock { $0 += 1 } }
                let error = await failure { [client] in _ = try await client.get("/Path", as: Payload.self) }
                expect(error.map(String.init(describing:))?.hasPrefix(kind) == true, "\(kind) のはず: \(error as Any)")
                expect(error?.localizedDescription == message, "\(kind) の文言: \(error?.localizedDescription ?? "")")
                let expected = kind == "unauthorized" && token != nil ? 1 : 0
                expect(rejections.withLock { $0 } == expected, "\(kind) の失効通知（トークン \(token ?? "なし")）")
            }
        }
    }

    /// 取り消しを通信エラーに包むと、画面を離れただけで失敗表示が出る。
    private static func preservesCancellation() async {
        for error in [CancellationError(), URLError(.cancelled)] as [any Error] {
            let client = makeClient(FakeTransport { _ in throw error })
            let calls: [() async throws -> Void] = [
                { _ = try await client.get("/Path", as: Payload.self) }, { try await client.post("/Path") },
                { try await client.postReport("/Path", body: Payload(someValue: 1)) },
            ]
            for call in calls { await expectFailure("CancellationError()", "取り消し", call) }
        }
        // 取り消しと同時に別の通信エラーが届いた場合も、取り消しとして扱う。
        let lost = makeClient(FakeTransport { _ in throw URLError(.networkConnectionLost) })
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await lost.post("/Path")
        }
        await expectFailure("CancellationError()", "取り消し") { try await task.value }
    }

    private static func expectFailure(
        _ kind: String, _ message: String, line: UInt = #line, _ body: () async throws -> Void
    ) async {
        let error = await failure(body)
        expect(error.map(String.init(describing:)) == kind, "\(message): \(error as Any)", line: line)
    }

    private static func failure(_ body: () async throws -> Void) async -> (any Error)? {
        do { try await body() } catch { return error }
        return nil
    }

    // MARK: - 個別の API

    private static func treatsMissingLyricsAsNil() async throws {
        let missing = try await makeClient(FakeTransport(status: 404)).fetchLyrics(itemID: "a")
        expect(missing == nil, "歌詞なしは nil")
        let transport = FakeTransport(status: 200, body: #"{"Lyrics":[{"Start":15000000,"Text":"la"}]}"#)
        let lines = try await makeClient(transport).fetchLyrics(itemID: "a")
        expect(lines?.first?.startSeconds == 1.5 && lines?.first?.text == "la", "歌詞を読む")
        expect(transport.last.request.url?.path == "/Audio/a/Lyrics", "歌詞のパス")
        let broken = makeClient(FakeTransport(status: 500))
        await expectFailure("http(status: 500, body: nil)", "障害は別扱い") { _ = try await broken.fetchLyrics(itemID: "a") }
    }

    private static func sendsPlaybackReports() async throws {
        let transport = FakeTransport(status: 204)
        let client = makeClient(transport)
        let progress = PlaybackProgressBody(
            itemId: "a", playSessionId: "s", positionTicks: TimeInterval(1.5).ticks, isPaused: true,
            playMethod: "Transcode", repeatMode: "RepeatAll")
        let expected: NSDictionary = [
            "ItemId": "a", "PlaySessionId": "s", "PositionTicks": 15_000_000, "IsPaused": true, "IsMuted": false,
            "CanSeek": true, "PlayMethod": "Transcode", "RepeatMode": "RepeatAll",
        ]
        try await client.reportPlaybackStart(progress)
        try await client.reportPlaybackProgress(progress)
        try await client.reportPlaybackStopped(.init(itemId: "a", playSessionId: "s", positionTicks: 20_000_000))
        let paths = ["/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped"]
        expect(transport.all.map(\.request.url?.path) == paths, "報告のパス")
        expect(transport.all.allSatisfy(\.isReport), "報告は専用の経路で送る")
        for sent in transport.all.prefix(2) { expectJSON(sent, expected) }
        expectJSON(transport.last, ["ItemId": "a", "PlaySessionId": "s", "PositionTicks": 20_000_000])
    }

    /// 1 回の上限で打ち切ると、残りの曲が何の知らせもなく欠ける。
    private static func readsEveryPage() async throws {
        let calls: [(JellyfinClient) async throws -> [MediaItem]] = [
            { try await $0.fetchTracks(inPlaylist: "a").items }, { try await $0.fetchPlaylists(limit: 200).items },
            { try await $0.fetchTracks(inAlbum: "a").items }, { try await $0.fetchAlbums(byArtist: "a").items },
            { try await $0.fetchAlbums(genreID: "a") }, { try await $0.fetchArtistTracks(artistID: "a") },
            { try await $0.searchAlbums(query: "a", limit: 1_000) }, { try await $0.fetchAllTracks() },
        ]
        // 最後は申告より少ししか返さないサーバー。空のページで終える。
        let sizes = [(450, 450, [0, 200, 400]), (200, 200, [0]), (0, 0, [0]), (900, 250, [0, 200, 250])]
        for (index, call) in calls.enumerated() {
            let path = index == 0 ? "/Playlists/a/Items" : "/Items"
            for (total, available, starts) in sizes {
                let transport = FakeTransport(total: total, available: available)
                let items = try await call(makeClient(transport))
                expect(items.map(\.id) == ids(0..<available), "一覧 \(index) の \(total) 件")
                let sent = transport.all.map { "\($0.request.url!.path) \(queryItems($0.request)["startIndex"]!)" }
                expect(sent == starts.map { "\(path) \($0)" }, "一覧 \(index) の取得位置: \(sent)")
            }
        }
        let endless = FakeTransport(total: 1_000_000)
        let capped = try await makeClient(endless).fetchAllTracks(sortBy: "Album")
        expect(capped.count == 10_000 && endless.count == 50, "1,000 曲を超えても欠けず、際限なくは読まない: \(capped.count)")
        // 件数を選べる取得は、必要な分だけを読む。
        for (limit, pages) in [(450, ["200", "200", "50"]), (5, ["5"])] {
            let transport = FakeTransport(total: 1_000)
            let items = try await makeClient(transport).fetchAllTracks(limit: limit)
            expect(items.count == limit, "\(limit) 件で止める: \(items.count)")
            expect(transport.all.map { queryItems($0.request)["limit"] } == pages, "1 回の件数")
        }
    }

    /// 種別をまとめて問い合わせると、同じ語の曲だけで件数の枠が埋まる。
    private static func searchesEachType() async throws {
        let totals = ["MusicArtist": 1, "MusicAlbum": 2, "Playlist": 0, "Audio": 300]
        let transport = FakeTransport(totals: totals)
        let result = try await makeClient(transport).search(term: "a+b")
        let queries = transport.all.map { queryItems($0.request) }
        expect(queries.compactMap { $0["includeItemTypes"] }.sorted() == totals.keys.sorted(), "種別ごとに 1 回")
        expect(queries.allSatisfy { $0["searchTerm"] == "a+b" && $0["limit"] == "50" }, "語と件数: \(queries)")
        let kinds: [ItemKind] = [.musicArtist, .musicAlbum, .audio, .musicAlbum, .audio, .audio]
        expect(result.items.prefix(6).map(\.type) == kinds, "どの種別も先頭付近に出す: \(result.items.prefix(6))")
        expect(result.items.count == 53 && result.totalRecordCount == 303, "結果を合わせる: \(result.items.count)")
        let next = try await makeClient(transport).search(term: "a+b", startIndex: 50, limitPerType: 40)
        let pages = transport.all.suffix(4).map { queryItems($0.request) }
        expect(pages.allSatisfy { $0["startIndex"] == "50" && $0["limit"] == "40" }, "どの種別も続きから: \(pages)")
        expect(next.items.map(\.id) == ids(50..<90) && next.totalRecordCount == 303, "続きだけを返し、合計は変えない")
        let client = makeClient(FakeTransport(total: 230))
        let tracks = try await client.searchTracksPage(query: "a", startIndex: 200)
        let albums = try await client.searchAlbumsPage(query: "a", startIndex: 200)
        expect(tracks.items.map(\.id) == ids(200..<230) && tracks.totalRecordCount == 230, "曲の続きと合計")
        expect(albums.items.map(\.id) == ids(200..<230) && albums.totalRecordCount == 230, "アルバムの続きと合計")
    }

    private static func queriesMusic() async throws {
        let transport = FakeTransport(total: 3)
        let client = makeClient(transport)
        func expectSent(_ expected: String, _ items: [MediaItem], line: UInt = #line) {
            let url = transport.last.request.url!.absoluteString.replacing(/(fields|startIndex)=[^&]*&/, with: "")
            expect(items.count == 3, "結果をすべて返す", line: line)
            expect(url == "https://example.com/\(expected)&userId=user", "問い合わせ: \(url)", line: line)
        }
        try await expectSent("MusicGenres?recursive=true&sortBy=SortName", client.fetchMusicGenres())
        let album = "includeItemTypes=MusicAlbum&limit=200&recursive=true"
        try await expectSent("Items?genreIds=g&\(album)&sortBy=SortName", client.fetchAlbums(genreID: "g"))
        let audio = "includeItemTypes=Audio&limit=200&recursive=true"
        let loved = "Items?filters=IsFavorite&includeItemTypes=Audio&limit=5&recursive=true"
        let byAlbum = "Album,ParentIndexNumber,IndexNumber"
        try await expectSent("Items?artistIds=a&\(audio)&sortBy=\(byAlbum)", client.fetchArtistTracks(artistID: "a"))
        try await expectSent("Items?\(audio)&sortBy=\(byAlbum)", client.fetchAllTracks(sortBy: byAlbum))
        try await expectSent("Items?\(audio)&sortBy=Random", client.fetchRandomTracks())
        try await expectSent("\(loved)&sortBy=Random", client.fetchRandomTracks(limit: 5, favoriteOnly: true))
        try await expectSent("Items?\(audio)&searchTerm=a%2Bb", client.searchTracks(query: "a+b"))
        try await expectSent("Items?\(album)&searchTerm=a%2Bb&sortBy=SortName", client.searchAlbums(query: "a+b"))
        try await expectSent("Items?\(audio)&sortBy=SortName", client.fetchAllTracks())
        try await expectSent("\(loved)&sortBy=SortName", client.fetchAllTracks(favoriteOnly: true, limit: 5))
        try await expectSent("\(loved)&searchTerm=a", client.searchTracks(query: "a", favoriteOnly: true, limit: 5))
        let empty = FakeTransport(status: 204)
        try await makeClient(empty).logout()
        expectBodyless(empty.last, method: "POST")
        expect(empty.last.request.url?.path == "/Sessions/Logout", "ログアウトのパス")
    }

    private static func requiresCredentials() async {
        let transport = FakeTransport(status: 200)
        let client = makeClient(transport, userID: nil)
        let calls: [() async throws -> Void] = [
            { _ = try await client.fetchAlbums() }, { _ = try await client.fetchItem(id: "a") },
            { _ = try await client.fetchTracks(inPlaylist: "a") }, { _ = try await client.fetchInstantMix(from: "a") },
            { try await client.setFavorite(true, itemID: "a") },
        ]
        for (index, call) in calls.enumerated() { await expectFailure("missingCredentials", "呼び出し \(index)", call) }
        expect(transport.count == 0, "未ログインのまま要求を送らない")
    }

    private static func makeClient(
        _ transport: FakeTransport, base: String = "https://example.com", token: String? = "token",
        userID: String? = "user"
    ) -> JellyfinClient {
        JellyfinClient(
            serverURL: URL(string: base)!, deviceID: "device", accessToken: token, userID: userID, transport: transport)
    }
}

// 最適化ビルドでも検証が消えないよう、`assert` を使わずに終了コードで失敗を伝える。
private nonisolated func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: UInt = #line) {
    guard !condition() else { return }
    FileHandle.standardError.write(Data("JellyfinClientTests:\(line) failed: \(message)\n".utf8))
    exit(1)
}
