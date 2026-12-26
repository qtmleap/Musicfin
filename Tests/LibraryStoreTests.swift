import Foundation
import Synchronization

private nonisolated func expect(_ condition: @autoclosure () -> Bool, _ message: String = "", line: UInt = #line) {
    guard !condition() else { return }
    FileHandle.standardError.write(Data("LibraryStoreTests failed at line \(line): \(message)\n".utf8))
    exit(1)
}

private nonisolated struct Offline: Error {}

/// 通信の代役。指定した要求だけ応答を保留し、アカウント切り替えとの前後関係を時間待ちなしで作る。
private nonisolated final class FakeDataSource: LibraryDataSource {
    private struct State {
        var pages: [String: QueryResult<MediaItem>] = [:]
        var requests: [String] = []
        var gated: Set<String> = []
        var failing: Set<String> = []
        var held: [String: CheckedContinuation<Bool, Never>] = [:]
        var waiters: [String: CheckedContinuation<Void, Never>] = [:]
    }

    private let state = Mutex(State())
    let userID: String? = "user"

    var requests: [String] { state.withLock { $0.requests } }

    func set(_ key: String, _ items: [MediaItem], total: Int? = nil) {
        state.withLock { $0.pages[key] = makePage(items, total: total) }
    }

    func gate(_ keys: String...) { state.withLock { $0.gated.formUnion(keys) } }
    func fail(_ keys: String...) { state.withLock { $0.failing.formUnion(keys) } }

    func waitUntilHeld(_ key: String) async {
        await withCheckedContinuation { continuation in
            let isHeld = state.withLock { state in
                guard state.held[key] == nil else { return true }
                state.waiters[key] = continuation
                return false
            }
            if isHeld { continuation.resume() }
        }
    }

    func release(_ key: String, failing: Bool = false) {
        let held = state.withLock { state in
            state.gated.remove(key)
            return state.held.removeValue(forKey: key)
        }
        expect(held != nil, "no held request: \(key)")
        held?.resume(returning: failing)
    }

    private func perform(_ key: String) async throws -> QueryResult<MediaItem> {
        let fails = await withCheckedContinuation { continuation in
            let (immediate, waiter) = state.withLock { state -> (Bool?, CheckedContinuation<Void, Never>?) in
                state.requests.append(key)
                guard state.gated.contains(key) else { return (state.failing.contains(key), nil) }
                state.held[key] = continuation
                return (nil, state.waiters.removeValue(forKey: key))
            }
            waiter?.resume()
            if let immediate { continuation.resume(returning: immediate) }
        }
        if fails { throw Offline() }
        return state.withLock { $0.pages[key] } ?? makePage([])
    }

    func fetchFeed(_ feed: LibraryFeed, userID: String, startIndex: Int) async throws -> QueryResult<MediaItem> {
        try await perform("feed:\(feed):\(startIndex)")
    }
    func fetchAlbumArtists(startIndex: Int, limit: Int) async throws -> QueryResult<MediaItem> {
        try await perform("artists:\(startIndex)")
    }
    func fetchPlaylists(limit: Int) async throws -> QueryResult<MediaItem> { try await perform("playlists") }
    func fetchTracks(inAlbum albumID: String) async throws -> QueryResult<MediaItem> {
        try await perform("album:\(albumID)")
    }
    func fetchTracks(inPlaylist playlistID: String) async throws -> QueryResult<MediaItem> {
        try await perform("playlist:\(playlistID)")
    }
    func fetchAlbums(byArtist artistID: String) async throws -> QueryResult<MediaItem> {
        try await perform("by-artist:\(artistID)")
    }
    func setFavorite(_ isFavorite: Bool, itemID: String) async throws {
        _ = try await perform("favorite:\(itemID):\(isFavorite)")
    }
}

private nonisolated func makePage(_ items: [MediaItem], total: Int? = nil) -> QueryResult<MediaItem> {
    var page: QueryResult<MediaItem>
    do {
        page = try JSONDecoder().decode(QueryResult<MediaItem>.self, from: Data("{}".utf8))
    } catch {
        fatalError("empty QueryResult must decode: \(error)")
    }
    page.items = items
    page.totalRecordCount = total ?? items.count
    return page
}

private nonisolated func item(
    _ id: String, type: ItemKind = .audio, index: Int? = nil, disc: Int? = nil, favorite: Bool? = nil
) -> MediaItem {
    var item = MediaItem(id: id, name: id, type: type)
    item.indexNumber = index
    item.parentIndexNumber = disc
    if let favorite { item.userData = UserItemData(isFavorite: favorite) }
    return item
}

private nonisolated func key(_ user: String) -> LibraryAccountKey {
    LibraryAccountKey(
        serverURL: URL(string: "https://example.invalid")!, deviceID: "device", userID: user, accessToken: user)
}

@main
struct LibraryStoreTests {
    static func main() async {
        // 待ちが解けない不具合はハングになるので、見張りで失敗にする。
        let watchdog = Task.detached {
            try await Task.sleep(for: .seconds(20))
            fatalError("LibraryStore tests timed out")
        }
        defer { watchdog.cancel() }

        await dropsStaleArtistsAndPlaylists()
        await dropsStaleTracksAndAlbums()
        await dropsStaleHome()
        await sendsRequestedFavoriteValue()
        await rollsBackFavoriteOnlyForSameAccount()
        sortsAlbumTracks()
        await keepsPlaylistOrder()
        await keepsAlbumOrderAcrossChunks()
        await stopsCollectingAfterAccountSwitch()
        await dropsQueuedAlbumsAfterAccountSwitch()
        await dropsFetchedAlbumsAfterAccountSwitch()
        await pagesAndForceReloads()
        print("LibraryStore: stale responses, favorite rollback, ordering and reload passed")
    }

    private static func makeStore(_ source: FakeDataSource, user: String = "a") -> LibraryStore {
        let store = LibraryStore()
        store.configure(dataSource: source, accountKey: key(user))
        return store
    }

    private static func dropsStaleArtistsAndPlaylists() async {
        let old = FakeDataSource()
        // 全件に満たない 1 ページ目にして、切り替え後に続きを読みに行かないことも見る。
        old.set("artists:0", [item("old-artist")], total: 2)
        old.set("playlists", [item("old-playlist")])
        old.gate("artists:0", "playlists")
        let store = makeStore(old)
        let artists = Task { await store.loadArtists() }
        let playlists = Task { await store.loadPlaylists() }
        await old.waitUntilHeld("artists:0")
        await old.waitUntilHeld("playlists")

        let new = FakeDataSource()
        new.set("artists:0", [item("new-artist")])
        new.set("playlists", [item("new-playlist")])
        store.configure(dataSource: new, accountKey: key("b"))
        await store.loadArtists()
        await store.loadPlaylists()

        old.release("artists:0")
        old.release("playlists")
        await artists.value
        await playlists.value
        expect(store.artists.map(\.id) == ["new-artist"])
        expect(store.playlists.map(\.id) == ["new-playlist"])
        expect(!old.requests.contains("artists:1"), "old pagination continued")
    }

    private static func dropsStaleTracksAndAlbums() async {
        let old = FakeDataSource()
        old.set("album:one", [item("old-track")])
        old.set("playlist:list", [item("old-entry")])
        old.set("by-artist:artist", [item("old-album")])
        old.gate("album:one", "playlist:list", "by-artist:artist")
        let store = makeStore(old)
        let album = Task { await store.tracks(for: item("one", type: .musicAlbum)) }
        let playlist = Task { await store.tracks(for: item("list", type: .playlist)) }
        let albums = Task { await store.albums(byArtist: item("artist", type: .musicArtist)) }
        await old.waitUntilHeld("album:one")
        await old.waitUntilHeld("playlist:list")
        await old.waitUntilHeld("by-artist:artist")

        store.configure(dataSource: FakeDataSource(), accountKey: key("b"))
        old.release("album:one")
        old.release("playlist:list")
        old.release("by-artist:artist")
        let albumTracks = await album.value
        let playlistTracks = await playlist.value
        let artistAlbums = await albums.value
        expect(albumTracks.isEmpty && playlistTracks.isEmpty && artistAlbums.isEmpty)
        expect(store.tracksByContainer.isEmpty, "stale tracks were cached")
    }

    private static func dropsStaleHome() async {
        let feeds = LibraryFeed.allCases.filter { $0 != .tracks }
        let old = FakeDataSource()
        for feed in feeds {
            old.set("feed:\(feed):0", [item("old-\(feed)")])
            old.gate("feed:\(feed):0")
        }
        let store = makeStore(old)
        let home = Task { await store.loadHome() }
        for feed in feeds { await old.waitUntilHeld("feed:\(feed):0") }

        store.configure(dataSource: FakeDataSource(), accountKey: key("b"))
        for feed in feeds { old.release("feed:\(feed):0") }
        await home.value
        expect(store.homeState == .idle, "stale home changed the state")
        expect(store.lastPlayedAlbum == nil)
        expect(feeds.allSatisfy { store.page(for: $0).items.isEmpty })
    }

    /// 画面の表示だけでは送った値の取り違えに気付けないので、送信内容も両方向で確かめる。
    private static func sendsRequestedFavoriteValue() async {
        for (original, fails) in [(false, false), (true, false), (false, true), (true, true)] {
            let source = FakeDataSource()
            let song = item("song", favorite: original)
            source.set("album:one", [song])
            let request = "favorite:song:\(!original)"
            if fails { source.fail(request) }
            let store = makeStore(source)
            await store.tracks(for: item("one", type: .musicAlbum))
            await store.toggleFavorite(song)
            expect(source.requests == ["album:one", request], "wrong favorite request: \(source.requests)")
            let shown = store.tracksByContainer["one"]?.first?.isFavorite
            expect(shown == (fails ? original : !original), "wrong value after \(original), failing: \(fails)")
        }
    }

    private static func rollsBackFavoriteOnlyForSameAccount() async {
        let container = item("one", type: .musicAlbum)
        let old = FakeDataSource()
        old.set("album:one", [item("song", favorite: false)])
        let store = makeStore(old)
        await store.tracks(for: container)
        old.gate("favorite:song:true")
        let toggle = Task { await store.toggleFavorite(item("song", favorite: false)) }
        await old.waitUntilHeld("favorite:song:true")
        expect(store.tracksByContainer["one"]?.first?.isFavorite == true, "optimistic update was lost")

        // 新しいアカウントでは同じ ID の曲が既にお気に入り。古い失敗の巻き戻しで外れてはいけない。
        let new = FakeDataSource()
        new.set("album:one", [item("song", favorite: true)])
        store.configure(dataSource: new, accountKey: key("b"))
        await store.tracks(for: container)
        old.release("favorite:song:true", failing: true)
        await toggle.value
        expect(store.tracksByContainer["one"]?.first?.isFavorite == true, "stale rollback applied")
    }

    private static func sortsAlbumTracks() {
        let store = LibraryStore()
        let sorted = store.sortedAlbumTracks([
            item("disc2", index: 1, disc: 2),
            item("b-second", index: 2),
            item("unnumbered", disc: 1),
            item("a-second", index: 2, disc: 1),
            item("first", index: 1, disc: 1),
        ])
        expect(sorted.map(\.id) == ["first", "a-second", "b-second", "unnumbered", "disc2"], "\(sorted.map(\.id))")
    }

    private static func keepsPlaylistOrder() async {
        let source = FakeDataSource()
        source.set("playlist:list", [item("z", index: 9), item("a", index: 1)])
        let store = makeStore(source)
        let first = await store.tracks(for: item("list", type: .playlist))
        let cached = await store.tracks(for: item("list", type: .playlist))
        expect(first.map(\.id) == ["z", "a"] && cached == first)
        expect(source.requests == ["playlist:list"], "cache was not used")
        source.fail("album:broken")
        let broken = try? await store.fetchTracks(for: item("broken", type: .musicAlbum))
        expect(broken == nil, "a failed load looked like an empty album")
    }

    private static func keepsAlbumOrderAcrossChunks() async {
        let source = FakeDataSource()
        let ids = (0..<8).map { "\($0)" }
        for id in ids {
            source.set("album:\(id)", [item("track-\(id)")])
            source.gate("album:\(id)")
        }
        let store = makeStore(source)
        let all = Task { await store.tracks(forAll: ids.map { item($0, type: .musicAlbum) }) }
        for chunk in [ids.prefix(6), ids.suffix(2)] {
            for id in chunk { await source.waitUntilHeld("album:\(id)") }
            expect(source.requests.count == (chunk.startIndex == 0 ? 6 : 8), "concurrency limit exceeded")
            for id in chunk.reversed() {
                source.release("album:\(id)")
                // 次を解く前に取り込みまで終わらせて、完了順を確実に逆にする。
                while store.tracksByContainer[id] == nil { await Task.yield() }
            }
        }
        let result = await all.value
        expect(result.map(\.id) == ids.map { "track-\($0)" }, "\(result.map(\.id))")
    }

    private static func stopsCollectingAfterAccountSwitch() async {
        let old = FakeDataSource()
        let ids = (0..<8).map { "\($0)" }
        for id in ids { old.set("album:\(id)", [item("track-\(id)")]) }
        old.gate("album:0")
        let store = makeStore(old)
        let all = Task { await store.tracks(forAll: ids.map { item($0, type: .musicAlbum) }) }
        await old.waitUntilHeld("album:0")

        let new = FakeDataSource()
        store.configure(dataSource: new, accountKey: key("b"))
        old.release("album:0")
        let result = await all.value
        expect(result.isEmpty, "old tracks were returned")
        expect(new.requests.isEmpty, "old album IDs were sent to the new account")
    }

    /// 束の確認を通った後、子タスクが動き出す前に切り替わる隙間を突く。
    private static func dropsQueuedAlbumsAfterAccountSwitch() async {
        let ids = (0..<6).map { "\($0)" }
        let old = FakeDataSource()
        let new = FakeDataSource()
        for id in ids {
            old.set("album:\(id)", [item("old-\(id)")])
            new.set("album:\(id)", [item("new-\(id)")])
        }
        let store = makeStore(old)
        var switches = 0
        store.onAlbumFetchesQueued = {
            switches += 1
            store.configure(dataSource: new, accountKey: key("b"))
        }
        let result = await store.tracks(forAll: ids.map { item($0, type: .musicAlbum) })
        store.onAlbumFetchesQueued = nil
        expect(switches == 1, "the switch did not land between queueing and running")
        expect(old.requests.isEmpty, "the switch did not land before the children ran")
        expect(new.requests.isEmpty, "queued children sent old album IDs to the new account")
        expect(store.tracksByContainer.isEmpty, "queued children wrote to the new account's cache")
        expect(result.isEmpty, "tracks were returned across accounts")
    }

    /// 束が一つだけだと次の束の手前の確認は通らず、取得済みの曲を捨てられるのは最後の確認だけになる。
    private static func dropsFetchedAlbumsAfterAccountSwitch() async {
        let old = FakeDataSource()
        let ids = (0..<3).map { "\($0)" }
        for id in ids { old.set("album:\(id)", [item("old-\(id)")]) }
        old.gate("album:2")
        let store = makeStore(old)
        let all = Task { await store.tracks(forAll: ids.map { item($0, type: .musicAlbum) }) }
        await old.waitUntilHeld("album:2")
        while store.tracksByContainer.count < 2 { await Task.yield() }

        let new = FakeDataSource()
        store.configure(dataSource: new, accountKey: key("b"))
        old.release("album:2")
        let result = await all.value
        expect(result.isEmpty, "already fetched tracks leaked: \(result.map(\.id))")
        expect(new.requests.isEmpty && store.tracksByContainer.isEmpty, "the new account was touched")
    }

    private static func pagesAndForceReloads() async {
        let source = FakeDataSource()
        source.set("artists:0", [item("a1"), item("a2")], total: 3)
        source.set("artists:2", [item("a3")], total: 3)
        source.set("playlists", [item("p1")])
        let store = makeStore(source)
        await store.loadArtists()
        await store.loadPlaylists()
        expect(store.artists.map(\.id) == ["a1", "a2", "a3"])
        await store.loadArtists()
        await store.loadPlaylists()
        expect(source.requests == ["artists:0", "artists:2", "playlists"], "loaded lists were refetched")

        // 同じアカウントの再設定では中身を捨てない。
        store.configure(dataSource: source, accountKey: key("a"))
        expect(store.artists.count == 3 && store.playlists.count == 1)

        source.set("artists:0", [item("a4")])
        source.set("playlists", [item("p2")])
        await store.loadArtists(force: true)
        await store.loadPlaylists(force: true)
        expect(store.artists.map(\.id) == ["a4"] && store.playlists.map(\.id) == ["p2"])

        source.fail("artists:0", "playlists")
        await store.loadArtists(force: true)
        await store.loadPlaylists(force: true)
        expect(store.artists.map(\.id) == ["a4"] && store.playlists.map(\.id) == ["p2"], "failure cleared lists")
        expect(store.artistsLoadError != nil && store.playlistsLoadError != nil, "failure was swallowed")
        // 切り替え先が本当に空なら、前の失敗は残らず、空を失敗にもしない。
        store.configure(dataSource: FakeDataSource(), accountKey: key("b"))
        await store.loadArtists()
        await store.loadPlaylists()
        expect(store.artists.isEmpty && store.artistsLoadError == nil && store.playlistsLoadError == nil)
    }
}
