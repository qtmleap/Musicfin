import Foundation
import Synchronization

/// Jellyfin と同じ PascalCase の JSON を返し、送られた要求を記録する代役。
private nonisolated final class LibraryServer: JellyfinTransport {
    private struct State {
        var sent: [URLRequest] = []
        var failing: Set<LibraryFeed> = []
        var failsFavorite = false
        var hasHistory = true
        var trackTotal = 250
        var isHeld = false
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())
    let arrivals: AsyncStream<Void>
    private let arrived: AsyncStream<Void>.Continuation

    init() { (arrivals, arrived) = AsyncStream.makeStream(of: Void.self) }

    var sent: [URLRequest] { state.withLock { $0.sent } }
    func clear() { state.withLock { $0.sent = [] } }
    func fail(_ feeds: Set<LibraryFeed>) { state.withLock { $0.failing = feeds } }
    func failFavorites(_ value: Bool) { state.withLock { $0.failsFavorite = value } }
    func clearHistory() { state.withLock { $0.hasHistory = false } }
    func setTrackTotal(_ total: Int) { state.withLock { $0.trackTotal = total } }
    func hold() { state.withLock { $0.isHeld = true } }

    func release() {
        let waiting = state.withLock { state in
            state.isHeld = false
            defer { state.waiting = [] }
            return state.waiting
        }
        for continuation in waiting { continuation.resume() }
    }

    func data(for request: URLRequest, isReport: Bool) async throws -> (Data, URLResponse) {
        await withCheckedContinuation { continuation in
            let held = state.withLock { state in
                state.sent.append(request)
                if state.isHeld { state.waiting.append(continuation) }
                return state.isHeld
            }
            arrived.yield()
            if !held { continuation.resume() }
        }
        let url = request.url!
        let (status, body) = state.withLock { reply(to: url, state: $0) }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (Data(body.utf8), response)
    }

    func playlistLines(
        for request: URLRequest, acceptingMIMETypes: Set<String>
    ) async throws -> (lines: [String], response: HTTPURLResponse)? { nil }

    private func reply(to url: URL, state: State) -> (Int, String) {
        if url.path.contains("/UserFavoriteItems/") { return (state.failsFavorite ? 500 : 200, "{}") }
        let query = Self.query(url)
        if let feed = Self.feed(query) {
            if state.failing.contains(feed) { return (500, "feed down") }
            let history = feed == .recentlyPlayedAlbums || feed == .recentlyPlayedTracks
            let ids = history && !state.hasHistory ? [] : ["\(feed)-1", "\(feed)-2"]
            let type = query["includeItemTypes"]!
            return (200, Self.page(ids.map { Self.item($0, type: type) }, total: ids.count, start: 0))
        }
        // 残りはアルバム一覧と曲の全件・検索。要求された範囲だけを切り出して返す。
        let start = Int(query["startIndex"] ?? "") ?? 0
        let limit = Int(query["limit"] ?? "") ?? 0
        let total = query["includeItemTypes"] == "Audio" ? state.trackTotal : 250
        let range = min(start, total)..<min(start + limit, total)
        let items = range.map { index in
            let genre = index == 249 ? "Ambient" : index % 2 == 0 ? "Rock" : "Jazz"
            return Self.item(Self.albumID(index), type: "MusicAlbum", genre: genre)
        }
        return (200, Self.page(items, total: total, start: start))
    }

    static func albumID(_ index: Int) -> String { "album-\(index)" }

    static func query(_ url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    /// 並びと絞り込みの組でホームの枠を見分ける。アルバム一覧（名前順・絞り込みなし）は nil。
    static func feed(_ query: [String: String]) -> LibraryFeed? {
        let audio = query["includeItemTypes"] == "Audio"
        switch (query["sortBy"], query["filters"]) {
        case ("DateCreated", nil): return .recentlyAdded
        case ("PlayCount", "IsPlayed"): return .frequentlyPlayed
        case ("SortName", "IsFavorite"): return .favoriteTracks
        case ("DatePlayed", "IsPlayed"): return audio ? .recentlyPlayedTracks : .recentlyPlayedAlbums
        default: return nil
        }
    }

    private static func item(_ id: String, type: String, genre: String = "Pop") -> String {
        #"{"Id":"\#(id)","Name":"\#(id)","Type":"\#(type)","Genres":["\#(genre)"],"#
            + #""UserData":{"IsFavorite":false,"PlayCount":3}}"#
    }

    private static func page(_ items: [String], total: Int, start: Int) -> String {
        #"{"Items":[\#(items.joined(separator: ","))],"TotalRecordCount":\#(total),"StartIndex":\#(start)}"#
    }
}

@main
struct HomeAndPagingIntegrationTests {
    private static let homeFeeds = LibraryFeed.allCases.filter { $0 != .tracks }

    static func main() async throws {
        // 要求が届かない不具合は到着待ちのまま止まるので、期限で失敗にする。
        let watchdog = DispatchWorkItem { expect(false, "Home and paging tests timed out") }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: watchdog)
        defer { watchdog.cancel() }
        for feed in homeFeeds { await survivesOneFailedFeed(feed) }
        await clearsHistoryOnRefresh()
        await ignoresDuplicateHomeRequests()
        try await pagesAlbumsThroughClient()
        await sendsFavoriteChanges()
        try await sendsBrowseRequests()
        await insertsNewFavorites()
        try await searchesAlbumsThroughClient()
        try await fetchesAllTracksThroughClient()
        try await pagesBeyondOneThousandTracks()
        print("HomeAndPaging: feeds, history, duplicate guard, 250 albums, favorites, paged search, all tracks passed")
    }

    private static func makeClient(_ server: LibraryServer) -> JellyfinClient {
        JellyfinClient(
            serverURL: URL(string: "https://music.example/jellyfin")!, deviceID: "device", accessToken: "token",
            userID: "user", transport: server)
    }

    private static func makeStore(_ server: LibraryServer) -> LibraryStore {
        let store = LibraryStore()
        store.configure(client: makeClient(server))
        return store
    }

    private static func ids(_ feed: LibraryFeed) -> [String] { ["\(feed)-1", "\(feed)-2"] }

    private static func requestedFeeds(_ server: LibraryServer) -> [LibraryFeed] {
        server.sent.compactMap { LibraryServer.feed(LibraryServer.query($0.url!)) }
    }

    private static func failureMessage(_ state: LibraryStore.LoadState) -> String? {
        if case .failed(let message) = state { return message }
        return nil
    }

    private static func survivesOneFailedFeed(_ broken: LibraryFeed) async {
        let server = LibraryServer()
        let store = makeStore(server)
        server.fail([broken])
        await store.loadHome()
        let expected = JellyfinError.http(status: 500, body: nil).localizedDescription
        expect(failureMessage(store.homeState) == expected, "\(broken): \(store.homeState)")
        for feed in homeFeeds {
            let page = store.page(for: feed)
            expect(page.items.map(\.id) == (feed == broken ? [] : ids(feed)), "\(broken) affected \(feed)")
            expect((page.errorMessage != nil) == (feed == broken))
        }
        let expectedLast = broken == .recentlyPlayedAlbums ? nil : ids(.recentlyPlayedAlbums).first
        expect(store.lastPlayedAlbum?.id == expectedLast)
        expect(requestedFeeds(server).count == 5)

        server.fail([])
        server.clear()
        await store.loadHome(force: true)
        expect(store.homeState == .loaded, "\(broken) did not recover: \(store.homeState)")
        for feed in homeFeeds { expect(store.page(for: feed).items.map(\.id) == ids(feed)) }
        expect(store.lastPlayedAlbum?.id == ids(.recentlyPlayedAlbums).first)
        expect(Set(requestedFeeds(server)) == Set(homeFeeds) && server.sent.count == 5)
        for request in server.sent {
            let query = LibraryServer.query(request.url!)
            expect(query["startIndex"] == "0" && query["limit"] == "20" && query["userId"] == "user")
            expect(request.httpMethod == "GET" && request.url!.path == "/jellyfin/Items")
        }

        // 更新で 1 枠が失敗しても、直前まで見えていた中身は残す。
        server.fail([broken])
        await store.loadHome(force: true)
        expect(failureMessage(store.homeState) != nil)
        for feed in homeFeeds { expect(store.page(for: feed).items.map(\.id) == ids(feed), "\(feed) was lost") }
    }

    private static func clearsHistoryOnRefresh() async {
        let server = LibraryServer()
        let store = makeStore(server)
        await store.loadHome()
        expect(store.lastPlayedAlbum != nil && !store.recentlyPlayedTracks.isEmpty)
        server.clearHistory()
        await store.loadHome(force: true)
        expect(store.homeState == .loaded)
        expect(store.recentlyPlayedAlbums.isEmpty && store.recentlyPlayedTracks.isEmpty)
        expect(store.lastPlayedAlbum == nil, "A cleared history left the last played album")
        expect(store.recentlyAdded.map(\.id) == ids(.recentlyAdded))

        store.configure(client: nil)
        expect(store.homeState == .idle && store.recentlyAdded.isEmpty && store.lastPlayedAlbum == nil)
        server.clear()
        await store.loadHome(force: true)
        expect(server.sent.isEmpty && store.homeState == .idle)
    }

    private static func ignoresDuplicateHomeRequests() async {
        let server = LibraryServer()
        let store = makeStore(server)
        server.hold()
        let first = Task { await store.loadHome() }
        var arrivals = server.arrivals.makeAsyncIterator()
        for _ in homeFeeds { await arrivals.next() }
        expect(store.homeState == .loading)
        await store.loadHome()
        await store.loadHome(force: true)
        expect(server.sent.count == 5, "A load in progress was requested again")
        server.release()
        await first.value
        expect(store.homeState == .loaded)
        await store.loadHome()
        expect(server.sent.count == 5, "A loaded home was requested again")
    }

    private static func pagesAlbumsThroughClient() async throws {
        let server = LibraryServer()
        let client = makeClient(server)
        let catalog = AlbumCatalog()
        await catalog.loadNext { try await client.fetchAlbums(startIndex: $0) }
        expect(catalog.items.count == 100 && !catalog.isComplete)
        expect(catalog.genres.isEmpty && catalog.albums(in: "Rock").isEmpty, "Genres settled on a partial list")
        await catalog.loadAll { try await client.fetchAlbums(startIndex: $0) }
        expect(catalog.isComplete && catalog.errorMessage == nil && !catalog.needsManualContinuation)
        expect(catalog.items.map(\.id) == (0..<250).map(LibraryServer.albumID))
        expect(catalog.items.allSatisfy { $0.type == .musicAlbum && $0.userData?.playCount == 3 })
        expect(catalog.genres == ["Ambient", "Jazz", "Rock"], "\(catalog.genres)")
        expect(catalog.albums(in: "Ambient").map(\.id) == ["album-249"])
        expect(catalog.albums(in: "Rock").count == 125 && catalog.albums(in: "Jazz").count == 124)

        let queries = server.sent.map { LibraryServer.query($0.url!) }
        expect(queries.map { $0["startIndex"] } == ["0", "100", "200"], "\(queries)")
        expect(queries.allSatisfy { $0["limit"] == "100" && $0["includeItemTypes"] == "MusicAlbum" })
        await catalog.loadAll { try await client.fetchAlbums(startIndex: $0) }
        await catalog.loadNext { try await client.fetchAlbums(startIndex: $0) }
        expect(server.sent.count == 3, "A completed catalog was requested again")
    }

    private static func sendsFavoriteChanges() async {
        let server = LibraryServer()
        let store = makeStore(server)
        await store.loadHome()
        let item = store.recentlyPlayedTracks[0]
        server.clear()
        await store.toggleFavorite(item)
        expect(store.isFavorite(for: item) && store.recentlyPlayedTracks[0].isFavorite)
        await store.toggleFavorite(item)
        expect(!store.isFavorite(for: item) && !store.recentlyPlayedTracks[0].isFavorite)
        expect(server.sent.map(\.httpMethod) == ["POST", "DELETE"])
        for request in server.sent {
            expect(request.url!.path == "/jellyfin/UserFavoriteItems/\(item.id)", request.url!.path)
            expect(LibraryServer.query(request.url!) == ["userId": "user"])
            expect(request.httpBody == nil && request.value(forHTTPHeaderField: "Content-Type") == nil)
            expect(request.value(forHTTPHeaderField: "Authorization")?.contains(#"Token="token""#) == true)
        }

        server.failFavorites(true)
        server.clear()
        await store.toggleFavorite(item)
        expect(server.sent.map(\.httpMethod) == ["POST"])
        expect(!store.isFavorite(for: item) && !store.recentlyPlayedTracks[0].isFavorite, "A 500 was not rolled back")
    }

    /// プロトコルの既定実装は失敗する。実クライアントの取得がストアまで届いていることを要求で確かめる。
    private static func sendsBrowseRequests() async throws {
        let server = LibraryServer()
        let store = makeStore(server)
        _ = try await store.fetchMusicGenres()
        _ = try await store.fetchAlbums(genreID: "genre")
        _ = try await store.fetchArtistTracks(artistID: "artist")
        _ = try await store.fetchRandomTracks(favoriteOnly: true)
        _ = try await store.searchTracks(query: "term")
        let paths = server.sent.map { $0.url!.path }
        let queries = server.sent.map { LibraryServer.query($0.url!) }
        expect(paths.first == "/jellyfin/MusicGenres", "\(paths)")
        expect(queries.contains { $0["genreIds"] == "genre" } && queries.contains { $0["artistIds"] == "artist" })
        expect(queries.contains { $0["sortBy"] == "Random" && $0["filters"] == "IsFavorite" })
        expect(queries.contains { $0["searchTerm"] == "term" && $0["includeItemTypes"] == "Audio" })
    }

    /// 読み込み済みのページに無いアルバムも、サーバー検索で指定件数まで続きを読んで見つける。
    private static func searchesAlbumsThroughClient() async throws {
        let server = LibraryServer()
        let store = makeStore(server)
        let found = try await store.searchAlbums(query: "term", limit: 230)
        expect(found.map(\.id) == (0..<230).map(LibraryServer.albumID), "\(found.count)")
        let queries = server.sent.map { LibraryServer.query($0.url!) }
        expect(queries.map { $0["startIndex"] } == ["0", "200"], "\(queries)")
        expect(queries.map { $0["limit"] } == ["200", "30"], "\(queries)")
        expect(queries.allSatisfy { $0["searchTerm"] == "term" && $0["includeItemTypes"] == "MusicAlbum" })
    }

    /// 全曲再生は画面に読み込んだ範囲に頼らず、曲名順の全ページを取る。失敗は空の結果にしない。
    private static func fetchesAllTracksThroughClient() async throws {
        let server = LibraryServer()
        let store = makeStore(server)
        let all = try await store.fetchAllTracks()
        expect(all.map(\.id) == (0..<250).map(LibraryServer.albumID), "\(all.count)")
        let queries = server.sent.map { LibraryServer.query($0.url!) }
        expect(queries.map { $0["startIndex"] } == ["0", "200"], "\(queries)")
        expect(queries.allSatisfy { $0["includeItemTypes"] == "Audio" && $0["sortBy"] == "SortName" })
        expect(queries.allSatisfy { $0["filters"] == nil })

        server.clear()
        let favorites = try await store.fetchAllTracks(favoriteOnly: true)
        expect(favorites.map(\.id) == ids(.favoriteTracks))
        expect(server.sent.map { LibraryServer.query($0.url!)["filters"] } == ["IsFavorite"])

        server.fail([.favoriteTracks])
        do {
            _ = try await store.fetchAllTracks(favoriteOnly: true)
            expect(false, "a failed fetch was reported as empty")
        } catch {
            expect(error is JellyfinError, "\(error)")
        }
    }

    /// 以前の上限だった 1,000 曲を超えても欠けず、検索は合計を保ったまま続きを読める。
    private static func pagesBeyondOneThousandTracks() async throws {
        let server = LibraryServer()
        server.setTrackTotal(1_250)
        let store = makeStore(server)
        let order = "Album,ParentIndexNumber,IndexNumber"
        let all = try await store.fetchAllTracks(sortBy: order)
        expect(all.map(\.id) == (0..<1_250).map(LibraryServer.albumID), "\(all.count)")
        var queries = server.sent.map { LibraryServer.query($0.url!) }
        expect(queries.map { $0["startIndex"] } == stride(from: 0, to: 1_250, by: 200).map(String.init), "\(queries)")
        expect(queries.allSatisfy { $0["sortBy"] == order })

        server.clear()
        let first = try await store.searchTracksPage(query: "term")
        expect(first.items.count == 200 && first.totalRecordCount == 1_250)
        let last = try await store.searchTracksPage(query: "term", startIndex: 1_200)
        expect(last.items.map(\.id) == (1_200..<1_250).map(LibraryServer.albumID), "\(last.items.count)")
        _ = try await store.searchTracksPage(query: "term", favoriteOnly: true, startIndex: 200, limit: 5)
        let albums = try await store.searchAlbumsPage(query: "term", startIndex: 200)
        expect(albums.items.map(\.id) == (200..<250).map(LibraryServer.albumID), "\(albums.items.count)")
        expect(albums.totalRecordCount == 250 && albums.startIndex == 200)
        queries = server.sent.map { LibraryServer.query($0.url!) }
        expect(queries.map { $0["startIndex"] } == ["0", "1200", "200", "200"], "\(queries)")
        expect(queries.map { $0["limit"] } == ["200", "200", "5", "200"], "\(queries)")
        expect(queries.map { $0["includeItemTypes"] } == ["Audio", "Audio", "Audio", "MusicAlbum"])
        expect(queries.map { $0["filters"] } == [nil, nil, "IsFavorite", nil], "\(queries)")
        expect(queries.allSatisfy { $0["searchTerm"] == "term" })
    }

    /// 読んだ後に登録した曲は、取り直さずに並びの位置へ現れる。曲以外と未取得の一覧には足さない。
    private static func insertsNewFavorites() async {
        let server = LibraryServer()
        let store = makeStore(server)
        await store.toggleFavorite(MediaItem(id: "early", name: "early", type: .audio))
        expect(store.favoriteTracks.isEmpty, "inserted into a feed that was never loaded")
        await store.loadFeed(.favoriteTracks)
        await store.toggleFavorite(MediaItem(id: "a", name: "a", type: .audio))
        await store.toggleFavorite(MediaItem(id: "album", name: "album", type: .musicAlbum))
        await store.toggleFavorite(MediaItem(id: "z", name: "z", type: .audio))
        let expected = ["a"] + ids(.favoriteTracks) + ["z"]
        expect(store.favoriteTracks.map(\.id) == expected, "\(store.favoriteTracks.map(\.id))")
        expect(store.favoriteTracks.first?.isFavorite == true)

        server.failFavorites(true)
        await store.toggleFavorite(MediaItem(id: "b", name: "b", type: .audio))
        expect(store.favoriteTracks.map(\.id) == expected, "a rejected favorite was listed")
        expect(store.favoriteErrorMessage != nil, "the failure was silent")
    }
}

/// `assert` は `-O` で消えて検証が素通りするため、最適化に関係なく失敗させる。
private nonisolated func expect(
    _ condition: @autoclosure () -> Bool, _ message: String = "", file: StaticString = #fileID, line: UInt = #line
) {
    guard !condition() else { return }
    FileHandle.standardError.write(Data("\(file):\(line): expectation failed \(message)\n".utf8))
    exit(1)
}
