import Foundation
import Synchronization

/// 要求した件数より少なく返すサーバー。種別ごとの合計と 1 回に返す上限を決め、問い合わせた位置を記録する。
private nonisolated final class ShortPageTransport: JellyfinTransport {
    let totals: [String: Int]
    let maximumPerPage: Int
    private let requested = Mutex<[String: [Int]]>([:])

    init(totals: [String: Int], maximumPerPage: Int) {
        self.totals = totals
        self.maximumPerPage = maximumPerPage
    }

    var starts: [String: [Int]] { requested.withLock { $0 } }

    func data(for request: URLRequest, isReport: Bool) async throws -> (Data, URLResponse) {
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        let type = query["includeItemTypes"]!
        let start = Int(query["startIndex"]!)!
        let total = totals[type] ?? 0
        requested.withLock { $0[type, default: []].append(start) }
        let end = min(start + min(Int(query["limit"]!)!, maximumPerPage), total)
        // 種別をまたいで ID が重なると、飛ばした項目が重複の除去に紛れて見えなくなる。
        let body = (start..<max(start, end)).map { #"{"Id":"\#(type)-\#($0)","Type":"\#(type)"}"# }
        let json = #"{"Items":[\#(body.joined(separator: ","))],"TotalRecordCount":\#(total)}"#
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (Data(json.utf8), response)
    }

    func playlistLines(
        for request: URLRequest, acceptingMIMETypes: Set<String>
    ) async throws -> (lines: [String], response: HTTPURLResponse)? { nil }
}

/// 検索結果の続きの読み込み。
extension SearchModelTests {
    /// 続きは次の位置から重複を除いて足す。失敗しても読めた分は残し、入力が変わった後の応答は捨てる。
    static func loadsFurtherPages() async {
        var starts: [Int] = []
        // 曲だけが続きを持つ検索。
        func page(_ ids: String..., after cursor: SearchCursor) -> CrossTypeSearchPage {
            let none = QueryResult<MediaItem>(items: [], totalRecordCount: 0, startIndex: 0)
            let tracks = QueryResult(items: ids.map { MediaItem(id: $0) }, totalRecordCount: 9, startIndex: 0)
            return CrossTypeSearchPage(after: cursor, artists: none, albums: none, playlists: none, tracks: tracks)
        }
        let model = SearchModel(
            page: { _, cursor, _ in
                starts.append(cursor.tracks.nextStartIndex)
                return page("a", "b", after: cursor)
            }, sleep: { _ in })
        await model.run(query: " q ") { nil }
        expect(model.hasMore && model.cursor?.tracks.nextStartIndex == 2 && model.cursor?.totalRecordCount == 9)
        await model.loadMore { _, _ in throw SearchFailure() }
        expect(model.loadMoreError == "search failed" && model.results.count == 2)
        expect(model.hasMore && !model.isLoadingMore, "A failed page must be retried")
        await model.loadMore { term, cursor in
            expect(term == "q" && cursor.tracks.nextStartIndex == 2 && model.isLoadingMore)
            return page("b", "c", after: cursor)
        }
        expect(model.results.map(\.id) == ["a", "b", "c"] && model.hasMore && model.loadMoreError == nil)
        // 画面へ戻って task が走り直っても、読んだ続きを捨てない。
        await model.run(query: " q ") { nil }
        expect(starts == [0] && model.results.count == 3 && !model.isSearching)
        // 重複を除いて何も増えなくても、受け取った分だけ進めて先を読む。
        let before = model.cursor?.receivedCount
        await model.loadMore { _, cursor in page("a", after: cursor) }
        expect(model.hasMore && model.results.count == 3, "Duplicates alone must not end paging")
        expect(model.cursor?.receivedCount != before, "The pager needs a new revision to load again")
        await model.loadMore { _, cursor in
            expect(cursor.tracks.nextStartIndex == 5, "Duplicates count as received")
            return page(after: cursor)
        }
        expect(!model.hasMore, "An empty page must end paging even below the reported total")

        await model.run(query: "r") { nil }
        await model.loadMore { _, cursor in
            model.queryChanged("z")
            return page("late", after: cursor)
        }
        expect(model.results.isEmpty && !model.hasMore && !model.isLoadingMore, "A stale page leaked")
    }

    /// 要求より少ないページが途中にあっても、受け取った件数の続きから読んで 1 件も飛ばさない。
    static func readsShortPagesWithoutSkipping() async {
        let transport = ShortPageTransport(
            totals: ["Audio": 80, "MusicAlbum": 45, "MusicArtist": 2], maximumPerPage: 30)
        let client = JellyfinClient(
            serverURL: URL(string: "https://example.com")!, deviceID: "device", accessToken: "token", userID: "user",
            transport: transport)
        let model = SearchModel(sleep: { _ in })
        await model.run(query: "a") { client }
        expect(model.results.count == 62 && model.hasMore, "The first page: \(model.results.count)")
        while model.hasMore {
            await model.loadMore { try await SearchModel.searchServer(term: $0, cursor: $1, client: client) }
            expect(model.loadMoreError == nil, model.loadMoreError ?? "")
        }
        // 読み終えた種別には問い合わせ直さない。
        let expected = ["Audio": [0, 30, 60], "MusicAlbum": [0, 30], "MusicArtist": [0], "Playlist": [0]]
        expect(transport.starts == expected, "Every type must advance by what it received: \(transport.starts)")
        for (type, total) in transport.totals {
            let ids = model.results.map(\.id).filter { $0.hasPrefix("\(type)-") }
            expect(ids == (0..<total).map { "\(type)-\($0)" }, "\(type) lost items: \(ids)")
        }
    }
}
