import Foundation
import Synchronization

private nonisolated func expect(_ condition: @autoclosure () -> Bool, _ message: String = "", line: UInt = #line) {
    guard !condition() else { return }
    FileHandle.standardError.write(Data("JellyfinPaginationAndPolicyTests failed at line \(line): \(message)\n".utf8))
    exit(1)
}

/// 要求された範囲を切り出して返すサーバー。申告する合計と、実際に返せる件数をずらせる。
private nonisolated final class PagedServer: JellyfinTransport {
    /// 要求の開始位置から、申告する合計を決める。nil なら項目ごと省く。
    private let total: @Sendable (_ start: Int) -> Int?
    private let available: Int
    /// 要求より少なく返すサーバーの、1 ページの上限。
    private let pageLimit: Int
    /// 要求の開始位置から、実際に返す位置を決める。
    private let servedStart: @Sendable (_ start: Int) -> Int
    private let sent = Mutex<[URLRequest]>([])

    init(
        available: Int, pageLimit: Int = .max, servedStart: @escaping @Sendable (_ start: Int) -> Int = { $0 },
        total: @escaping @Sendable (_ start: Int) -> Int?
    ) {
        self.available = available
        self.pageLimit = pageLimit
        self.servedStart = servedStart
        self.total = total
    }

    var requests: [URLRequest] { sent.withLock { $0 } }

    func data(for request: URLRequest, isReport: Bool) async throws -> (Data, URLResponse) {
        sent.withLock { $0.append(request) }
        let url = request.url!
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        if url.path().hasSuffix("/Lyrics") {
            return (Data(#"{"Lyrics":[{"Start":0,"Text":"la"}]}"#.utf8), response)
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func number(_ name: String) -> Int { query.first { $0.name == name }?.value.flatMap(Int.init) ?? 0 }
        let start = servedStart(number("startIndex"))
        let items = (start..<max(start, min(start + min(number("limit"), pageLimit), available)))
            .map { #"{"Id":"\#($0)","Type":"Audio"}"# }.joined(separator: ",")
        let tail = total(start).map { #","TotalRecordCount":\#($0)"# } ?? ""
        return (Data(#"{"Items":[\#(items)],"StartIndex":\#(start)\#(tail)}"#.utf8), response)
    }

    func playlistLines(
        for request: URLRequest, acceptingMIMETypes: Set<String>
    ) async throws -> (lines: [String], response: HTTPURLResponse)? { nil }
}

/// 保存のための通信が回線の設定を守ることと、全件を受け取れたと言い切れる一覧だけが完全とされることを検証する。
@main
struct JellyfinPaginationAndPolicyTests {
    static func main() async throws {
        try await appliesNetworkPolicy()
        try judgesSinglePage()
        try await judgesWholeList()
        try await rejectsInconsistentOffsets()
        try await keepsTotalsOfFilteredLists()
        print("JellyfinPaginationAndPolicy: network policy, page completeness, paging and totals passed")
    }

    private static func appliesNetworkPolicy() async throws {
        for allowsCellular in [false, true] {
            let server = PagedServer(available: 0) { _ in 0 }
            let client = makeClient(server)
            _ = try await client.fetchLyrics(itemID: "a", allowsCellular: allowsCellular)
            let requests = [
                try client.audioDownloadRequest(itemID: "a", quality: .original, allowsCellular: allowsCellular),
                try client.audioDownloadRequest(itemID: "a", quality: .high320, allowsCellular: allowsCellular),
                client.artworkDownloadRequest(itemID: "a", tag: "v1", allowsCellular: allowsCellular)!,
                server.requests[0],
            ]
            for request in requests {
                let name = "\(request.url!.path()), \(allowsCellular)"
                expect(request.allowsCellularAccess == allowsCellular, "モバイル通信: \(name)")
                expect(request.allowsExpensiveNetworkAccess == allowsCellular, "テザリング: \(name)")
                expect(request.allowsConstrainedNetworkAccess, "低データモードの Wi-Fi を止めた: \(name)")
            }
        }
        // 渡し忘れたときに、保存は止まる側・画面の表示は通る側へ倒れる。
        let server = PagedServer(available: 0) { _ in 0 }
        let client = makeClient(server)
        expect(client.artworkDownloadRequest(itemID: "a", tag: nil)?.allowsCellularAccess == false)
        _ = try await client.fetchLyrics(itemID: "a")
        expect(server.requests[0].allowsCellularAccess && server.requests[0].allowsExpensiveNetworkAccess)
    }

    private static func judgesSinglePage() throws {
        let item = MediaItem(id: "x")
        expect(!QueryResult(items: [item], totalRecordCount: 1, startIndex: .max).isComplete, "桁あふれ")
        expect(!QueryResult(items: [item], totalRecordCount: 1, startIndex: -1).isComplete)
        expect(!QueryResult(items: [item], totalRecordCount: -1, startIndex: 0).isComplete)
        expect(!QueryResult(items: [item], totalRecordCount: 2, startIndex: 0).isComplete)
        expect(QueryResult(items: [item], totalRecordCount: 2, startIndex: 1).isComplete)
        expect(!QueryResult(items: [item], totalRecordCount: 1, startIndex: 0, isComplete: false).isComplete)
        for (json, expected) in [
            (#"{"Items":[{"Id":"x"}]}"#, false),
            (#"{"Items":[{"Id":"x"}],"TotalRecordCount":null}"#, false),
            (#"{"Items":[{"Id":"x"}],"TotalRecordCount":-1}"#, false),
            (#"{"Items":[{"Id":"x"}],"TotalRecordCount":1,"StartIndex":9223372036854775807}"#, false),
            (#"{"Items":[{"Id":"x"}],"TotalRecordCount":1}"#, true),
            (#"{"Items":[],"TotalRecordCount":0}"#, true),
        ] {
            let page = try JellyfinCoding.decoder.decode(QueryResult<MediaItem>.self, from: Data(json.utf8))
            expect(page.isComplete == expected, json)
        }
    }

    private static func judgesWholeList() async throws {
        let cases: [(name: String, available: Int, total: @Sendable (Int) -> Int?, count: Int, isComplete: Bool)] = [
            ("ちょうど全件", 450, { _ in 450 }, 450, true),
            ("空", 0, { _ in 0 }, 0, true),
            ("1 ページに収まる", 3, { _ in 3 }, 3, true),
            ("途中で空のページ", 250, { _ in 900 }, 250, false),
            ("途中で合計が減る", 500, { $0 == 0 ? 500 : 200 }, 400, false),
            ("途中で合計が増える", 450, { $0 == 0 ? 300 : 450 }, 450, false),
            ("合計の申告が無い", 3, { _ in nil }, 3, false),
            ("途中から申告が無い", 450, { $0 == 0 ? 450 : nil }, 400, false),
            ("負の合計", 3, { _ in -1 }, 3, false),
            ("上限を越える", 12_000, { _ in 12_000 }, 10_000, false),
            ("上限ちょうど", 10_000, { _ in 10_000 }, 10_000, true),
        ]
        for test in cases {
            let client = makeClient(PagedServer(available: test.available, total: test.total))
            let result = try await client.fetchTracks(inPlaylist: "p")
            expect(
                result.items.count == test.count && result.isComplete == test.isComplete,
                "\(test.name): \(result.items.count) / \(result.totalRecordCount), \(result.isComplete)")
        }
    }

    /// 件数だけで判断すると、同じページを 2 回受け取っても全件に見える。
    private static func rejectsInconsistentOffsets() async throws {
        let cases: [(name: String, servedStart: @Sendable (Int) -> Int, count: Int, requests: Int, isComplete: Bool)] =
            [
                ("少ないページを正しくつなぐ", { $0 }, 200, 2, true),
                ("先頭のページを繰り返す", { _ in 0 }, 100, 2, false),
                ("続きを飛ばす", { $0 == 0 ? 0 : $0 + 1 }, 100, 2, false),
                ("先頭から始まらない", { $0 + 100 }, 100, 1, false),
            ]
        for test in cases {
            let server = PagedServer(available: 200, pageLimit: 100, servedStart: test.servedStart) { _ in 200 }
            let result = try await makeClient(server).fetchTracks(inPlaylist: "p")
            expect(result.isComplete == test.isComplete, "\(test.name): \(result.items.count)")
            expect(result.items.count == test.count && Set(result.items.map(\.id)).count == test.count, test.name)
            expect(server.requests.count == test.requests, "\(test.name): \(server.requests.count) 回要求した")
        }
    }

    private static func keepsTotalsOfFilteredLists() async throws {
        for (available, isComplete) in [(450, true), (12_000, false)] {
            let client = makeClient(PagedServer(available: available) { _ in available })
            for page in [
                try await client.fetchAlbumsPage(genreID: "g"), try await client.fetchArtistTracksPage(artistID: "a"),
            ] {
                let expected = min(available, JellyfinClient.maximumFetchAllItems)
                expect(page.items.count == expected, "\(page.items.count)")
                expect(page.totalRecordCount == available && page.isComplete == isComplete, "\(available)")
            }
        }
    }

    private static func makeClient(_ server: PagedServer) -> JellyfinClient {
        JellyfinClient(
            serverURL: URL(string: "https://example.com")!, deviceID: "device", accessToken: "token", userID: "user",
            transport: server)
    }
}
