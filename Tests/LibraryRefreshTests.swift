import Foundation
import Synchronization

private nonisolated func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: UInt = #line) {
    guard !condition() else { return }
    FileHandle.standardError.write(Data("LibraryRefreshTests failed at line \(line): \(message)\n".utf8))
    exit(1)
}

private nonisolated struct Offline: Error {}

private nonisolated func page(_ ids: [String], total: Int? = nil) -> QueryResult<MediaItem> {
    QueryResult(
        items: ids.map { MediaItem(id: $0, name: $0, type: .audio) }, totalRecordCount: total ?? ids.count,
        startIndex: 0)
}

/// サーバー側の曲目を途中で変えられる代役。応答の中身は要求した時点で決まり、届く順だけを遅らせられる。
@MainActor
private final class ChangingSource: LibraryDataSource {
    nonisolated let userID: String? = "user"
    var tracks: [String] = ["old"]
    var isOffline = false
    var holds = false
    var requests = 0
    var library = page([])
    private var held: [CheckedContinuation<Void, Never>] = []

    var heldCount: Int { held.count }
    func release(_ index: Int) { held.remove(at: index).resume() }

    private func answerTracks() async throws -> QueryResult<MediaItem> {
        requests += 1
        let (answer, fails) = (page(tracks), isOffline)
        if holds { await withCheckedContinuation { held.append($0) } }
        if fails { throw Offline() }
        return answer
    }

    func fetchTracks(inAlbum albumID: String) async throws -> QueryResult<MediaItem> { try await answerTracks() }
    func fetchTracks(inPlaylist playlistID: String) async throws -> QueryResult<MediaItem> { try await answerTracks() }
    func fetchPlaylists(limit: Int) async throws -> QueryResult<MediaItem> {
        if isOffline { throw Offline() }
        return page(["list"])
    }
    func fetchFeed(_ feed: LibraryFeed, userID: String, startIndex: Int) async throws -> QueryResult<MediaItem> {
        page([])
    }
    func fetchAlbumArtists(startIndex: Int, limit: Int) async throws -> QueryResult<MediaItem> { page([]) }
    func fetchAlbums(byArtist artistID: String) async throws -> QueryResult<MediaItem> { page([]) }
    func setFavorite(_ isFavorite: Bool, itemID: String) async throws {}
    func fetchAllTracksPage(favoriteOnly: Bool, sortBy: String, limit: Int) async throws -> QueryResult<MediaItem> {
        library
    }
    func fetchRandomTracksPage(limit: Int, favoriteOnly: Bool) async throws -> QueryResult<MediaItem> { library }
}

/// サーバー側の変更が取り直しで届くことと、上限で切れた再生が黙って欠けないことを検証する。
@main
struct LibraryRefreshTests {
    private static let album = MediaItem(id: "album", type: .musicAlbum)
    private static let playlist = MediaItem(id: "list", type: .playlist)

    static func main() async throws {
        // 待ちが解けない不具合はハングになるので、見張りで失敗にする。
        let watchdog = Task.detached {
            try await Task.sleep(for: .seconds(20))
            expect(false, "timed out")
        }
        defer { watchdog.cancel() }

        for container in [album, playlist] { try await reloadsTracksWhenForced(container) }
        try await expiresPlaylistTracksWithTheList()
        try await ignoresOvertakenTracks()
        try await dropsTracksRequestedBeforeTheRefresh()
        try await announcesTruncatedPlayback()
        try await reportsTotalsFromTheServer()
        print("LibraryRefresh: forced tracks, playlist expiry, overtaken responses and truncation passed")
    }

    private static func makeStore(_ user: String = "a") -> (LibraryStore, ChangingSource) {
        let (store, source) = (LibraryStore(), ChangingSource())
        connect(store, source, user: user)
        return (store, source)
    }

    private static func connect(_ store: LibraryStore, _ source: ChangingSource, user: String) {
        store.configure(
            dataSource: source,
            accountKey: LibraryAccountKey(
                serverURL: URL(string: "https://example.invalid")!, deviceID: "device", userID: user, accessToken: user)
        )
    }

    private static func waitUntil(_ message: String, _ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            expect(ContinuousClock.now < deadline, message)
            await Task.yield()
        }
    }

    private static func reloadsTracksWhenForced(_ container: MediaItem) async throws {
        let (store, source) = makeStore()
        var tracks = try await store.loadTracks(for: container)
        source.tracks = ["old", "old-2"]
        tracks = try await store.loadTracks(for: container)
        expect(tracks.map(\.id) == ["old"] && source.requests == 1, "the cache must be used unless forced")
        tracks = try await store.loadTracks(for: container, force: true)
        expect(tracks.map(\.id) == ["old", "old-2"], "a forced load must return the server's tracks")
        let cached = await store.tracks(for: container)
        expect(cached == tracks && source.requests == 2, "the forced result must replace the cache")

        source.isOffline = true
        let failed = try? await store.loadTracks(for: container, force: true)
        expect(failed == nil, "a failed reload must be reported")
        expect(store.tracksByContainer[container.id] == tracks, "a failed reload must keep the known tracks")
    }

    private static func expiresPlaylistTracksWithTheList() async throws {
        let (store, source) = makeStore()
        for container in [album, playlist] { try await store.loadTracks(for: container) }
        source.isOffline = true
        await store.loadPlaylists(force: true)
        expect(store.tracksByContainer.count == 2, "a failed refresh must keep the tracks")
        source.isOffline = false
        source.tracks = ["new"]
        await store.loadPlaylists(force: true)
        expect(Set(store.tracksByContainer.keys) == ["album"], "only playlists must expire with their list")
        let reopened = await store.tracks(for: playlist)
        expect(reopened.map(\.id) == ["new"], "a reopened playlist must be reloaded")
    }

    private static func ignoresOvertakenTracks() async throws {
        let (store, source) = makeStore()
        source.holds = true
        let first = Task { try await store.loadTracks(for: album) }
        await waitUntil("the first load must start") { source.heldCount == 1 }
        source.tracks = ["new"]
        let forced = Task { try await store.loadTracks(for: album, force: true) }
        await waitUntil("the forced load must start") { source.heldCount == 2 }
        source.release(1)
        let fresh = try await forced.value
        source.release(0)
        let late = try await first.value
        expect(fresh.map(\.id) == ["new"] && late == fresh, "an overtaken response must yield to the newer one")
        expect(store.tracksByContainer["album"] == fresh, "an overtaken response must not reach the cache")
    }

    private static func dropsTracksRequestedBeforeTheRefresh() async throws {
        let (store, source) = makeStore()
        source.holds = true
        let load = Task { try await store.loadTracks(for: playlist) }
        await waitUntil("the load must start") { source.heldCount == 1 }
        await store.loadPlaylists(force: true)
        source.release(0)
        let tracks = try await load.value
        expect(tracks.map(\.id) == ["old"], "the waiting screen must still receive its tracks")
        expect(store.tracksByContainer.isEmpty, "a response older than the refresh must not be cached")
    }

    // MARK: - 上限

    private static func announcesTruncatedPlayback() async throws {
        let (store, source) = makeStore()
        source.library = page(["1", "2"], total: 2)
        _ = try await store.fetchAllTracks(limit: 2)
        _ = try await store.fetchRandomTracks(limit: 2)
        expect(store.lastTruncation == nil && store.favoriteErrorMessage == nil, "a complete list needs no notice")

        source.library = page(["1", "2"], total: 9)
        let all = try await store.fetchAllTracks(limit: 2)
        expect(all.count == 2 && store.lastTruncation?.kind == .sequential, "the truncation must be exposed")
        expect(store.lastTruncation?.playableCount == 2 && store.lastTruncation?.totalCount == 9, "wrong counts")
        expect(store.favoriteErrorMessage?.contains("先頭の2曲") == true, "\(store.favoriteErrorMessage ?? "nil")")

        store.favoriteErrorMessage = nil
        _ = try await store.fetchAllTracks(limit: 2)
        expect(store.favoriteErrorMessage == nil && store.lastTruncation != nil, "the notice must not repeat")
        _ = try await store.fetchRandomTracks(limit: 2)
        expect(store.favoriteErrorMessage?.contains("ランダムに選んだ2曲") == true, "shuffling has its own notice")

        connect(store, source, user: "b")
        expect(store.lastTruncation == nil && store.favoriteErrorMessage == nil, "a new account must start clean")
        _ = try await store.fetchRandomTracks(limit: 2)
        expect(store.favoriteErrorMessage != nil, "a new account must be told again")

        // 上限に届いていない不足は、サーバーの件数の申告がずれているだけ。
        source.library = page(["1"], total: 9)
        _ = try await store.fetchAllTracks(limit: 2)
        expect(store.lastTruncation == nil, "a wrong total is not a truncation")
    }

    /// 実クライアントが総数を捨てると、ストアは切れたことに気付けない。
    private static func reportsTotalsFromTheServer() async throws {
        let client = JellyfinClient(
            serverURL: URL(string: "https://example.invalid")!, deviceID: "device", accessToken: "token",
            userID: "user", transport: LargeLibrary())
        let all = try await client.fetchAllTracksPage(favoriteOnly: false, sortBy: "SortName", limit: 250)
        expect(all.items.count == 250 && all.totalRecordCount == 12_345, "\(all.items.count)/\(all.totalRecordCount)")
        let random = try await client.fetchRandomTracksPage(limit: 200, favoriteOnly: false)
        expect(random.items.count == 200 && random.totalRecordCount == 12_345, "the shuffle must keep the total")
    }
}

private nonisolated struct LargeLibrary: JellyfinTransport {
    func data(for request: URLRequest, isReport: Bool) async throws -> (Data, URLResponse) {
        guard let url = request.url,
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
            let limit = query.first(where: { $0.name == "limit" })?.value.flatMap(Int.init),
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else { throw URLError(.badURL) }
        let start = query.first { $0.name == "startIndex" }?.value.flatMap(Int.init) ?? 0
        let items = (start..<(start + limit)).map { #"{"Id":"\#($0)","Type":"Audio"}"# }.joined(separator: ",")
        return (Data(#"{"Items":[\#(items)],"TotalRecordCount":12345,"StartIndex":\#(start)}"#.utf8), response)
    }

    func playlistLines(for request: URLRequest, acceptingMIMETypes: Set<String>) async throws
        -> (lines: [String], response: HTTPURLResponse)?
    { nil }
}
