import Foundation
import Synchronization

private nonisolated func expect(_ condition: @autoclosure () -> Bool, _ message: String = "", line: UInt = #line) {
    guard !condition() else { return }
    FileHandle.standardError.write(Data("FavoritesSyncTests failed at line \(line): \(message)\n".utf8))
    exit(1)
}

private nonisolated struct Rejected: Error {}

/// お気に入りの登録状態を持つサーバーの代役。一覧は応答する時点の状態から切り出すので、
/// 解除で後ろの曲が前へ詰まる動きまで再現できる。要求は種類ごとに 1 から数え、番号で保留・失敗させる。
private nonisolated final class FavoriteServer: LibraryDataSource {
    /// 保留した一覧の中身を、要求が届いた時点と解放した時点のどちらで決めるか。
    enum Snapshot { case onArrival, onRelease }

    private struct State {
        var library: [MediaItem]
        var containers: [String: [MediaItem]] = [:]
        /// お気に入り一覧へ要求された取得位置。
        var offsets: [Int] = []
        var mutations: [String] = []
        var counts: [String: Int] = [:]
        var gates: [String: Snapshot] = [:]
        var failing: Set<String> = []
        var held: [String: CheckedContinuation<Bool, Never>] = [:]
        var waiters: [String: CheckedContinuation<Void, Never>] = [:]
    }

    let userID: String? = "user"
    private let state: Mutex<State>

    init(_ library: [MediaItem]) { state = Mutex(State(library: library)) }

    var offsets: [Int] { state.withLock { $0.offsets } }
    var mutations: [String] { state.withLock { $0.mutations } }

    func set(_ container: String, _ items: [MediaItem]) { state.withLock { $0.containers[container] = items } }
    func gate(_ call: String, _ snapshot: Snapshot = .onRelease) { state.withLock { $0.gates[call] = snapshot } }
    func fail(_ calls: String...) { state.withLock { $0.failing.formUnion(calls) } }

    /// 応答を返さないまま登録状態だけを変える。処理済みで応答が届いていない状況や、他の端末での変更に使う。
    func apply(_ value: Bool, to itemID: String) {
        state.withLock { state in
            for index in state.library.indices where state.library[index].id == itemID {
                state.library[index].userData?.isFavorite = value
            }
        }
    }

    func waitUntilHeld(_ call: String) async {
        await withCheckedContinuation { continuation in
            let isHeld = state.withLock { state in
                guard state.held[call] == nil else { return true }
                state.waiters[call] = continuation
                return false
            }
            if isHeld { continuation.resume() }
        }
    }

    func release(_ call: String, failing: Bool = false) {
        let held = state.withLock { $0.held.removeValue(forKey: call) }
        expect(held != nil, "no held request: \(call)")
        held?.resume(returning: failing)
    }

    private func number(_ kind: String) -> String {
        state.withLock { state in
            state.counts[kind, default: 0] += 1
            return "\(kind)#\(state.counts[kind]!)"
        }
    }

    private func pass(_ call: String) async throws {
        let fails = await withCheckedContinuation { continuation in
            let (immediate, waiter) = state.withLock { state -> (Bool?, CheckedContinuation<Void, Never>?) in
                guard state.gates[call] != nil else { return (state.failing.contains(call), nil) }
                state.held[call] = continuation
                return (nil, state.waiters.removeValue(forKey: call))
            }
            waiter?.resume()
            if let immediate { continuation.resume(returning: immediate) }
        }
        if fails { throw Rejected() }
    }

    private func page(_ feed: LibraryFeed, from start: Int) -> QueryResult<MediaItem> {
        let all = state.withLock { $0.library }.filter { feed != .favoriteTracks || $0.isFavorite }
        return makePage(Array(all.dropFirst(start).prefix(feed.pageSize)), total: all.count)
    }

    func fetchFeed(_ feed: LibraryFeed, userID: String, startIndex: Int) async throws -> QueryResult<MediaItem> {
        if feed == .favoriteTracks { state.withLock { $0.offsets.append(startIndex) } }
        let call = number("\(feed)")
        let arrival = page(feed, from: startIndex)
        let snapshot = state.withLock { $0.gates[call] }
        try await pass(call)
        return snapshot == .onArrival ? arrival : page(feed, from: startIndex)
    }

    func setFavorite(_ isFavorite: Bool, itemID: String) async throws {
        state.withLock { $0.mutations.append("\(itemID):\(isFavorite)") }
        try await pass(number("set"))
        apply(isFavorite, to: itemID)
    }

    private func container(_ id: String) -> QueryResult<MediaItem> {
        let items = state.withLock { $0.containers[id] ?? [] }
        return makePage(items, total: items.count)
    }

    func fetchTracks(inAlbum albumID: String) async throws -> QueryResult<MediaItem> { container(albumID) }
    func fetchTracks(inPlaylist playlistID: String) async throws -> QueryResult<MediaItem> { container(playlistID) }
    func fetchAlbumArtists(startIndex: Int, limit: Int) async throws -> QueryResult<MediaItem> { container("artists") }
    func fetchPlaylists(limit: Int) async throws -> QueryResult<MediaItem> { container("playlists") }
    func fetchAlbums(byArtist artistID: String) async throws -> QueryResult<MediaItem> { container(artistID) }
}

private nonisolated func makePage(_ items: [MediaItem], total: Int) -> QueryResult<MediaItem> {
    guard var page = try? JSONDecoder().decode(QueryResult<MediaItem>.self, from: Data("{}".utf8)) else {
        fatalError("empty QueryResult must decode")
    }
    page.items = items
    page.totalRecordCount = total
    return page
}

private nonisolated func item(_ id: String, type: ItemKind = .audio, favorite: Bool = true) -> MediaItem {
    var item = MediaItem(id: id, name: id, type: type)
    item.userData = UserItemData(isFavorite: favorite, played: true, playCount: 7, playbackPositionTicks: 42)
    return item
}

private nonisolated func ids(_ range: Range<Int>, without removed: Set<String> = []) -> [String] {
    range.map { "f\($0)" }.filter { !removed.contains($0) }
}

@main
struct FavoritesSyncTests {
    static func main() async {
        // 待ちが解けない不具合はハングになるので、見張りで失敗にする。
        let watchdog = Task.detached {
            try await Task.sleep(for: .seconds(20))
            fatalError("FavoritesSync tests timed out")
        }
        defer { watchdog.cancel() }

        await continuesAfterToggle()
        await reachesLastPageAfterManyUnfavorites()
        await continuesWhileUnfavoriteIsPending()
        await rereadsPageShiftedDuringRequest()
        await syncsEveryCopy()
        await restoresOriginalAfterTwoFailures()
        await keepsNewestAfterLateFailure()
        await restoresLastAcceptedValue()
        await dropsQueuedTapsAfterAccountSwitch()
        await ignoresStaleResponsesAndAdoptsFreshOnes()
        print("FavoritesSync: continuation, cross-collection sync, rapid taps and stale responses passed")
    }

    private static func makeStore(_ server: FavoriteServer, user: String = "a") -> LibraryStore {
        let store = LibraryStore()
        store.configure(dataSource: server, accountKey: key(user))
        return store
    }

    private static func key(_ user: String) -> LibraryAccountKey {
        LibraryAccountKey(
            serverURL: URL(string: "https://example.invalid")!, deviceID: "device", userID: user, accessToken: user)
    }

    private static func makeFavorites(_ count: Int) -> FavoriteServer { .init(ids(0..<count).map { item($0) }) }

    /// 画面と同じ絞り込みをした一覧。重複も見落とさないよう、集合ではなく並びごと比べる。
    private static func shown(_ store: LibraryStore) -> [String] {
        store.favoriteTracks.filter(\.isFavorite).map(\.id)
    }

    private static func loadAll(_ store: LibraryStore) async {
        let page = store.page(for: .favoriteTracks)
        for _ in 0..<10 where !page.isComplete { await store.loadFeed(.favoriteTracks) }
        expect(page.isComplete && page.errorMessage == nil, "the feed did not reach its end")
    }

    /// 押した操作が画面へ反映されるまで進める。時間待ちにせず、押した順だけを確定させる。
    private static func tap(_ item: MediaItem, in store: LibraryStore) async -> Task<Void, Never> {
        let expected = !store.isFavorite(for: item)
        let task = Task { await store.toggleFavorite(item) }
        while store.isFavorite(for: item) != expected { await Task.yield() }
        return task
    }

    /// 解除・解除の失敗・解除して戻す、のどれでも、続きの 1 回で残り全部が揃う。
    private static func continuesAfterToggle() async {
        for (taps, failing, removed) in [(1, "", Set(["f5"])), (1, "set#1", []), (2, "", [])] {
            let server = makeFavorites(30)
            server.fail(failing)
            let store = makeStore(server)
            await store.loadFeed(.favoriteTracks)
            expect(shown(store) == ids(0..<20))
            for _ in 0..<taps { await store.toggleFavorite(item("f5")) }
            await store.loadFeed(.favoriteTracks)
            expect(shown(store) == ids(0..<30, without: removed), "\(taps) taps, \(failing): \(shown(store))")
            expect(Set(store.favoriteTracks.map(\.id)).count == store.favoriteTracks.count, "duplicated rows")
            expect(store.page(for: .favoriteTracks).isComplete && server.offsets.count == 2, "\(server.offsets)")
        }
    }

    /// 位置だけ直して終端の判定を直し忘れると、最後のページを読まずに終わる。
    private static func reachesLastPageAfterManyUnfavorites() async {
        let server = makeFavorites(45)
        let store = makeStore(server)
        await store.loadFeed(.favoriteTracks)
        for id in ids(0..<6) { await store.toggleFavorite(item(id)) }
        await store.loadFeed(.favoriteTracks)
        expect(!store.page(for: .favoriteTracks).isComplete, "marked complete before the last page")
        await loadAll(store)
        expect(shown(store) == ids(6..<45), "\(shown(store))")
        expect(server.offsets == [0, 14, 34], "\(server.offsets)")
    }

    /// 解除の応答を待つ間に続きを読んでも、サーバーが処理済みかどうかと成否によらず欠けない。
    private static func continuesWhileUnfavoriteIsPending() async {
        // f5 は読み込み済み、f25 は待つ間に読み込まれるページ、f45 はまだ先のページにある。
        for id in ["f5", "f25", "f45"] {
            for (isApplied, fails) in [(false, false), (true, false), (false, true)] {
                let server = makeFavorites(50)
                server.gate("set#1")
                let store = makeStore(server)
                await store.loadFeed(.favoriteTracks)
                let toggle = Task { await store.toggleFavorite(item(id)) }
                await server.waitUntilHeld("set#1")
                if isApplied { server.apply(false, to: id) }
                await store.loadFeed(.favoriteTracks)
                expect(!shown(store).contains(id), "a pending removal reappeared: \(id)")
                server.release("set#1", failing: fails)
                await toggle.value
                await loadAll(store)
                let expected = ids(0..<50, without: fails ? [] : [id])
                expect(shown(store) == expected, "\(id), applied: \(isApplied), fails: \(fails): \(shown(store))")
            }
        }
    }

    /// 取得位置を送った後に解除が処理されると、その位置の曲は 1 つ前へ詰まり、応答に含まれない。
    private static func rereadsPageShiftedDuringRequest() async {
        let server = makeFavorites(50)
        server.gate("favoriteTracks#2")
        let store = makeStore(server)
        await store.loadFeed(.favoriteTracks)
        let load = Task { await store.loadFeed(.favoriteTracks) }
        await server.waitUntilHeld("favoriteTracks#2")
        await store.toggleFavorite(item("f5"))
        server.release("favoriteTracks#2")
        await load.value
        expect(server.offsets == [0, 20, 19], "\(server.offsets)")
        await loadAll(store)
        expect(shown(store) == ids(0..<50, without: ["f5"]), "\(shown(store))")
    }

    private static func syncsEveryCopy() async {
        for (original, fails) in [(false, false), (true, false), (false, true), (true, true)] {
            let song = item("song", favorite: original)
            let other = item("other", favorite: original)
            let server = FavoriteServer([other, song])
            server.set("album", [other, song])
            server.set("playlist", [song, other, song, song])
            server.gate("set#1")
            let store = makeStore(server)
            let feeds: [LibraryFeed] = [.tracks, .recentlyPlayedTracks, .favoriteTracks]
            for feed in feeds { await store.loadFeed(feed) }
            await store.tracks(for: item("album", type: .musicAlbum))
            await store.tracks(for: item("playlist", type: .playlist))

            // 元から未登録の曲は、登録が確定するまでお気に入りの一覧に無い。
            func check(_ value: Bool, _ step: String, listed: Bool) {
                let lists = feeds.map { store.page(for: $0).items } + Array(store.tracksByContainer.values)
                let copies = lists.flatMap { $0 }.filter { $0.id == "song" }
                expect(copies.count == feeds.count + (listed ? 4 : 3), "\(step): \(copies.count) copies")
                // 期待値と丸ごと比べ、再生回数などの巻き添えの消失も捕まえる。
                expect(copies.allSatisfy { $0 == item("song", favorite: value) }, "\(step): \(copies)")
                expect(lists.flatMap { $0 }.filter { $0.id == "other" }.allSatisfy { $0 == other }, step)
                // 詳細画面は読み込んだ時点の写しを持ち続けるので、古い写しからでも今の値が引けること。
                expect(store.isFavorite(for: song) == value && store.isFavorite(for: other) == original, step)
            }
            check(original, "before", listed: original)
            let toggle = Task { await store.toggleFavorite(song) }
            await server.waitUntilHeld("set#1")
            check(!original, "optimistic", listed: original)
            server.release("set#1", failing: fails)
            await toggle.value
            check(fails ? original : !original, "settled, failing: \(fails)", listed: original || !fails)
            expect((store.favoriteErrorMessage != nil) == fails, "a failure must be reported: \(fails)")
        }
    }

    /// どの連打も、画面が持つ古い写しをそのまま渡し続ける形で押す。
    private static func restoresOriginalAfterTwoFailures() async {
        for original in [false, true] {
            let song = item("song", favorite: original)
            let server = FavoriteServer([song])
            for call in ["set#1", "set#2"] { server.gate(call) }
            let store = makeStore(server)
            await store.loadFeed(.tracks)
            let first = await tap(song, in: store)
            let second = await tap(song, in: store)
            await server.waitUntilHeld("set#1")
            server.release("set#1", failing: true)
            await first.value
            expect(store.tracks == [song], "the first failure disturbed the second tap")
            await server.waitUntilHeld("set#2")
            server.release("set#2", failing: true)
            await second.value
            expect(server.mutations == ["song:\(!original)", "song:\(original)"], "\(server.mutations)")
            expect(store.tracks == [song] && store.isFavorite(for: song) == original, "original was not restored")
        }
    }

    private static func keepsNewestAfterLateFailure() async {
        for original in [false, true] {
            let song = item("song", favorite: original)
            let server = FavoriteServer([song])
            server.gate("set#1")
            let store = makeStore(server)
            await store.loadFeed(.tracks)
            let first = await tap(song, in: store)
            await server.waitUntilHeld("set#1")
            let second = await tap(song, in: store)
            let third = await tap(song, in: store)
            // 先の応答が無いうちに次を送ると、届く順が入れ替わって最後の操作が残らない。
            expect(server.mutations == ["song:\(!original)"], "taps overlapped: \(server.mutations)")
            server.release("set#1", failing: true)
            await first.value
            expect(store.isFavorite(for: song) == !original, "a late failure rolled back a newer tap")
            await second.value
            await third.value
            expect(server.mutations == [!original, original, !original].map { "song:\($0)" }, "\(server.mutations)")
            expect(store.tracks == [item("song", favorite: !original)], "the newest tap was lost")
            await store.loadFeed(.tracks, force: true)
            expect(store.tracks == [item("song", favorite: !original)], "the server disagrees with the screen")
        }
    }

    /// 1 回目が通り 2 回目だけ失敗したら、戻す先は最初の値ではなくサーバーが受け付けた値。
    private static func restoresLastAcceptedValue() async {
        let song = item("song", favorite: false)
        let server = FavoriteServer([song])
        server.fail("set#2", "set#3")
        server.gate("set#1")
        let store = makeStore(server)
        await store.loadFeed(.tracks)
        let taps = [await tap(song, in: store), await tap(song, in: store), await tap(song, in: store)]
        await server.waitUntilHeld("set#1")
        server.release("set#1")
        for task in taps { await task.value }
        expect(store.isFavorite(for: song) && store.tracks == [item("song", favorite: true)])
        // 失敗が続いた後でも、次の操作は今の表示から反転する。
        await store.toggleFavorite(song)
        expect(server.mutations.last == "song:false" && !store.isFavorite(for: song))
    }

    private static func dropsQueuedTapsAfterAccountSwitch() async {
        let song = item("song", favorite: false)
        let old = FavoriteServer([song])
        old.gate("set#1")
        let store = makeStore(old)
        let taps = [await tap(song, in: store), await tap(song, in: store), await tap(song, in: store)]
        await old.waitUntilHeld("set#1")
        let new = FavoriteServer([song])
        store.configure(dataSource: new, accountKey: key("b"))
        await store.loadFeed(.tracks)
        old.release("set#1")
        for task in taps { await task.value }
        expect(old.mutations == ["song:true"] && new.mutations.isEmpty, "queued taps were sent after the switch")
        expect(store.tracks == [song] && !store.isFavorite(for: song), "the old account leaked into the new one")
    }

    private static func ignoresStaleResponsesAndAdoptsFreshOnes() async {
        let song = item("song", favorite: false)
        let server = FavoriteServer([song])
        server.set("album", [song])
        server.gate("tracks#1", .onArrival)
        let store = makeStore(server)
        await store.tracks(for: item("album", type: .musicAlbum))
        let load = Task { await store.loadFeed(.tracks) }
        await server.waitUntilHeld("tracks#1")
        await store.toggleFavorite(song)
        server.release("tracks#1")
        await load.value
        expect(store.tracks == [item("song", favorite: true)], "a stale response undid the toggle")

        // 確定後に取り直した応答は他の端末での変更なので、他の一覧と詳細画面もそちらへ揃える。
        server.apply(false, to: "song")
        await store.loadFeed(.tracks, force: true)
        expect(store.tracks == [song] && store.tracksByContainer["album"] == [song], "fresh value was not shared")
        expect(!store.isFavorite(for: song), "the detail screen kept the old value")
    }
}
