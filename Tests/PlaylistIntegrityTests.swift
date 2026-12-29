import Foundation
import Synchronization

private nonisolated func expect(_ condition: @autoclosure () -> Bool, _ message: String = "", line: UInt = #line) {
    guard !condition() else { return }
    FileHandle.standardError.write(Data("PlaylistIntegrityTests failed at line \(line): \(message)\n".utf8))
    exit(1)
}

/// 曲目を持つサーバー。要求ごとに失敗・応答の喪失・保留を起こせる。
private nonisolated final class PlaylistServer: JellyfinTransport {
    private struct State {
        var tracks: [String] = []
        var total: Int?
        var pageLimit = Int.max
        var ignoresStartIndex = false
        var sent: [String] = []
        var added: [[String]] = []
        var statuses: [String: [Int]] = [:]
        var gated: Set<String> = []
        var held: [String: CheckedContinuation<Void, Never>] = [:]
    }

    /// 要求を取り込んだ後に応答だけを失わせる、または取り込む前に切る。
    static let lostAfterCommit = -1
    static let lostBeforeCommit = -2
    static let add = "POST /Playlists/p/Items"
    static let read = "GET /Playlists/p/Items"
    static let list = "GET /Items"

    private let state = Mutex(State())
    var sent: [String] { state.withLock { $0.sent } }
    var edits: [String] { sent.filter { !$0.hasPrefix("GET") } }
    var added: [[String]] { state.withLock { $0.added } }
    var tracks: [String] {
        get { state.withLock { $0.tracks } }
        set { state.withLock { $0.tracks = newValue } }
    }
    func setTotal(_ total: Int?) { state.withLock { $0.total = total } }
    /// 何番目から求められても、先頭の `limit` 曲を返し続ける。
    func repeatFirstPage(limit: Int) { state.withLock { ($0.pageLimit, $0.ignoresStartIndex) = (limit, true) } }
    /// 先頭から順に使い、最後の 1 つは使い続ける。
    func setStatuses(_ statuses: Int..., for key: String) { state.withLock { $0.statuses[key] = statuses } }
    func clearLog() { state.withLock { ($0.sent, $0.added) = ([], []) } }
    func gate(_ key: String) { state.withLock { _ = $0.gated.insert(key) } }
    func isHeld(_ key: String) -> Bool { state.withLock { $0.held[key] != nil } }
    func release(_ key: String) {
        state.withLock {
            $0.gated.remove(key)
            return $0.held.removeValue(forKey: key)
        }?.resume()
    }

    func data(for request: URLRequest, isReport: Bool) async throws -> (Data, URLResponse) {
        let url = request.url!
        let key = "\(request.httpMethod!) \(url.path())"
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let ids = query.first { $0.name == "ids" }?.value?.split(separator: ",").map(String.init) ?? []
        let start = query.first { $0.name == "startIndex" }?.value.flatMap(Int.init) ?? 0
        // 応答の中身は届いた時点で決める。保留した応答は、その間の変更を知らない古いものになる。
        let (status, body) = state.withLock { state in
            state.sent.append(key)
            var statuses = state.statuses[key] ?? [200]
            let status = statuses[0]
            if statuses.count > 1 { statuses.removeFirst() }
            state.statuses[key] = statuses
            if key == Self.add {
                state.added.append(ids)
                if status == 200 || status == Self.lostAfterCommit { state.tracks += ids }
            }
            return (status, Self.body(key, state, from: start))
        }
        await withCheckedContinuation { continuation in
            let isGated = state.withLock { state in
                guard state.gated.contains(key) else { return false }
                state.held[key] = continuation
                return true
            }
            if !isGated { continuation.resume() }
        }
        guard status > 0 else { throw URLError(.timedOut) }
        return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    private static func body(_ key: String, _ state: State, from start: Int) -> String {
        switch key {
        case list: return #"{"Items":[{"Id":"p","Name":"A","Type":"Playlist"}],"TotalRecordCount":1}"#
        case read:
            let start = state.ignoresStartIndex ? 0 : start
            let items = state.tracks.enumerated().dropFirst(start).prefix(state.pageLimit).map {
                #"{"Id":"\#($1)","Type":"Audio","PlaylistItemId":"e\#($0)"}"#
            }
            return #"{"Items":[\#(items.joined(separator: ","))],"#
                + #""TotalRecordCount":\#(state.total ?? state.tracks.count),"StartIndex":\#(start)}"#
        default: return ""
        }
    }

    func playlistLines(
        for request: URLRequest, acceptingMIMETypes: Set<String>
    ) async throws -> (lines: [String], response: HTTPURLResponse)? { nil }
}

private nonisolated let playlist = MediaItem(id: "p", name: "A", type: .playlist)
private nonisolated func tracks(_ ids: String...) -> [MediaItem] { ids.map { MediaItem(id: $0) } }
private nonisolated func ids(_ range: Range<Int>) -> [String] { range.map { "i\($0)" } }

/// 全曲を確かめられない編集・途中で切れた追加の分類・遅れて届いた応答が、プレイリストを壊さないことを検証する。
@main
struct PlaylistIntegrityTests {
    private typealias Server = PlaylistServer

    static func main() async throws {
        try await blocksIncompletePlaylists()
        try await blocksPlaylistsWithRepeatedPages()
        try await blocksQueuedEditsThatBecomeIncomplete()
        try await treatsExpiredSnapshotsAsIncomplete()
        try await classifiesBatchFailures()
        try await sendsRepeatedRenames()
        try await expiresTracksBeforeReloading()
        restoresConfirmedTracks()
        ordersListRefreshes()
        try await dropsListsOlderThanLocalEdits()
        print("PlaylistIntegrity: completeness, batch failures, renames, rollback and list refreshes passed")
    }

    // MARK: - 全曲を確かめられないプレイリスト

    private static func blocksIncompletePlaylists() async throws {
        let (server, store) = makeStore(["a", "b"])
        server.setTotal(5)
        try await store.loadTracks(for: playlist)
        expect(store.isPlaylistIncomplete("p") && store.playlistEditing.incompleteTotals["p"] == 5)
        await expectBlocked(store, server, playlist, .incompletePlaylist(loaded: 2, total: 5))
        // 足すのと改名は、見えていない曲の位置に触れない。
        try await store.addItems(["c"], toPlaylist: playlist)
        try await store.renamePlaylist(playlist, to: "B")
        expect(server.edits == [Server.add, "POST /Playlists/p"], "\(server.edits)")

        server.setTotal(nil)
        try await store.loadTracks(for: playlist, force: true)
        expect(!store.isPlaylistIncomplete("p") && store.playlistEditing.incompleteTotals.isEmpty, "揃っても戻らない")
        // まだ読んでいなくても、一覧の曲数だけで越えると分かる。
        var large = playlist
        large.childCount = JellyfinClient.maximumFetchAllItems + 1
        await expectBlocked(store, server, large, .incompletePlaylist(loaded: 3, total: 10_001))
    }

    private static func expectBlocked(
        _ store: LibraryStore, _ server: Server, _ target: MediaItem, _ expected: PlaylistEditError, line: UInt = #line
    ) async {
        let count = server.sent.count
        let edits: [() async throws -> Void] = [
            { try await store.removePlaylistItems(entryIDs: ["e0"], from: target) },
            {
                try await store.movePlaylistItem(
                    in: target, entryID: "e0", from: 0, toSwiftUIDestination: 2, count: 2)
            },
            { try await store.deletePlaylist(target) },
        ]
        for edit in edits {
            let error = await failure(of: edit)
            expect(error as? PlaylistEditError == expected, "\(String(describing: error))", line: line)
            expect(store.playlistErrorMessage == expected.localizedDescription, "理由を知らせない", line: line)
        }
        expect(server.sent.count == count && store.playlistEditing.pendingCounts.isEmpty, "要求を送った", line: line)
    }

    /// 同じページを数えて件数だけ揃うと、半分が見えていないプレイリストを編集させてしまう。
    private static func blocksPlaylistsWithRepeatedPages() async throws {
        let (server, store) = makeStore(ids(0..<200))
        server.repeatFirstPage(limit: 100)
        let shown = try await store.loadTracks(for: playlist)
        expect(shown.map(\.id) == ids(0..<100) && store.isPlaylistIncomplete("p"), "\(shown.count)")
        await expectBlocked(store, server, playlist, .incompletePlaylist(loaded: 100, total: 200))
        expect(server.edits.isEmpty, "\(server.edits)")
    }

    private static func blocksQueuedEditsThatBecomeIncomplete() async throws {
        let (server, store) = makeStore(["a", "b"])
        try await store.loadTracks(for: playlist)
        server.gate(Server.add)
        let first = Task { try await store.addItems(["c"], toPlaylist: playlist) }
        await wait("add is sent") { server.isHeld(Server.add) }
        let second = Task { try await store.deletePlaylist(playlist) }
        await wait("deletion is queued") { store.playlistEditing.pendingCounts["p"] == 2 }
        server.setTotal(9)
        try await store.loadTracks(for: playlist, force: true)
        server.release(Server.add)
        try await first.value
        let error = await failure { try await second.value }
        expect(error is PlaylistEditError && server.edits == [Server.add], "待つ間に欠けた一覧を消した: \(server.edits)")
        expect(store.playlistEditing.pendingCounts.isEmpty, "止めた編集を送信中のまま残した")
    }

    private static func treatsExpiredSnapshotsAsIncomplete() async throws {
        let (server, store) = makeStore(["a"])
        server.gate(Server.read)
        let load = Task { try await store.loadTracks(for: playlist) }
        await wait("tracks are requested") { server.isHeld(Server.read) }
        await store.loadPlaylists(force: true)
        server.release(Server.read)
        let shown = try await load.value
        expect(shown.count == 1 && store.tracksByContainer["p"] == nil, "古い応答を控えに入れた")
        expect(store.isPlaylistIncomplete("p"), "古い並びを編集させた")
        try await store.loadTracks(for: playlist)
        expect(!store.isPlaylistIncomplete("p"), "取り直しても編集できない")
    }

    // MARK: - まとめて足す

    private static func classifiesBatchFailures() async throws {
        let all = ids(0..<120)
        for (statuses, added, uncertain) in [
            ([200, 422], 50, 0), ([Server.lostAfterCommit, 200], 0, 50), ([200, Server.lostBeforeCommit], 50, 50),
            // 中継サーバーの時間切れなどは、取り込んだ後にも返る。
            ([408, 200], 0, 50), ([500, 200], 0, 50), ([502, 200], 0, 50), ([200, 503], 50, 50), ([200, 504], 50, 50),
        ] {
            let (server, _) = makeStore([])
            server.setStatuses(statuses[0], statuses[1], for: Server.add)
            let error = await failure { try await makeClient(server).addItems(all, toPlaylist: "p") }
            guard let batch = error as? PlaylistBatchAddError else { return expect(false, "\(statuses): 途中の結果が無い") }
            expect(batch.addedItemIDs == Array(all.prefix(added)), "\(statuses): \(batch.addedCount)")
            expect(batch.uncertainItemIDs == Array(all.dropFirst(added).prefix(uncertain)), "\(statuses)")
            expect(batch.failedItemIDs == Array(all.dropFirst(added + uncertain)), "\(statuses)")
            expect(server.added.count == (added == 0 ? 1 : 2), "失敗の後も送り続けた")
        }
        for status in [400, 404, 422] {
            let (server, _) = makeStore([])
            server.setStatuses(status, for: Server.add)
            let error = await failure { try await makeClient(server).addItems(all, toPlaylist: "p") }
            guard case JellyfinError.http(status, _)? = error else {
                return expect(false, "\(status): \(String(describing: error))")
            }
        }
    }

    // MARK: - 改名と巻き戻し

    private static func sendsRepeatedRenames() async throws {
        let (server, store) = makeStore([])
        await store.loadPlaylists()
        server.setStatuses(500, for: Server.list)
        // 呼び出し元の写しは A のままなので、名前を比べて省くと 2 回目が送られない。
        try await store.renamePlaylist(playlist, to: "B")
        expect(store.playlists.first?.name == "B")
        try await store.renamePlaylist(playlist, to: "A")
        expect(server.edits == ["POST /Playlists/p", "POST /Playlists/p"], "\(server.edits)")
        expect(store.playlists.first?.name == "A", "取り直しに失敗すると古い名前が残る")
    }

    private static func expiresTracksBeforeReloading() async throws {
        let (server, store) = makeStore(["a", "b"])
        try await store.loadTracks(for: playlist)
        server.gate(Server.list)
        let removal = Task { try await store.removePlaylistItems(entryIDs: ["e0"], from: playlist) }
        await wait("the list is reloading") { server.isHeld(Server.list) }
        expect(store.tracksByContainer["p"] == nil, "編集前の並びを取り直しの間も渡した")
        server.setStatuses(500, for: Server.read)
        server.release(Server.list)
        try await removal.value
        expect(store.tracksByContainer["p"] == nil)
        var ledger = TrackRequestLedger()
        let old = ledger.begin()
        ledger.expire(containerID: "p")
        let accepted = (ledger.accept(old, for: "p", isPlaylist: true), ledger.accept(old, for: "q", isPlaylist: true))
        expect(accepted == (false, true), "編集前に出した要求の応答を今の並びにした")
        expect(ledger.accept(ledger.begin(), for: "p", isPlaylist: true))
    }

    private static func restoresConfirmedTracks() {
        let (before, middle, after) = (tracks("a", "b"), tracks("b", "a"), tracks("b"))
        var editor = PlaylistOptimisticEditor()
        let first = editor.beginMutation(accountGeneration: 1, playlistID: "p", currentTracks: before)
        let second = editor.beginMutation(accountGeneration: 1, playlistID: "p", currentTracks: middle)
        expect(editor.finishMutation(ticket: first, succeeded: true, tracksAfterSuccess: middle) == nil)
        let action = editor.finishMutation(ticket: second, succeeded: false, tracksAfterSuccess: after)
        expect(action == .reconcile(ticket: second, forceReload: true, fallbackTracks: middle), "通った編集まで戻した")
        expect(editor.isBusy && editor.pendingMutations == 0, "読み直しの間に編集を受け付けた")
        let restored = editor.completeReconciliation(ticket: second, reloadSucceeded: false, fallbackTracks: middle)
        expect(restored == middle && !editor.isBusy)

        let third = editor.beginMutation(accountGeneration: 1, playlistID: "p", currentTracks: before)
        let success = editor.finishMutation(ticket: third, succeeded: true, tracksAfterSuccess: after)
        expect(success == .reconcile(ticket: third, forceReload: false, fallbackTracks: after))
        expect(editor.completeReconciliation(ticket: third, reloadSucceeded: true, fallbackTracks: after) == nil)

        // 同じ一覧へ戻ってきた場合も、前回の編集の結果は受け取らない。
        for (generation, id) in [(2, "p"), (1, "q"), (1, "p")] {
            var switched = editor
            let stale = switched.beginMutation(accountGeneration: 1, playlistID: "p", currentTracks: before)
            switched.reset(accountGeneration: generation, playlistID: id)
            let current = switched.beginMutation(accountGeneration: generation, playlistID: id, currentTracks: after)
            expect(!switched.isValid(stale) && switched.isValid(current))
            expect(switched.finishMutation(ticket: stale, succeeded: true, tracksAfterSuccess: before) == nil)
            expect(switched.pendingMutations == 1, "古い編集の結果で今の編集を終わらせた")
        }
    }

    // MARK: - 一覧の取り直し

    private static func ordersListRefreshes() {
        var gate = ListRefreshGate()
        let (first, second) = (gate.begin(), gate.begin())
        expect(!gate.shouldReportError(first) && gate.shouldReportError(second), "追い越された失敗を案内した")
        expect(gate.commit(first), "後の要求が失敗しても、前の応答で回復できる")
        expect(gate.commit(second) && !gate.commit(first) && !gate.commit(second))
        var lists = ListRefreshGenerations()
        let (artists, playlists) = (lists.artists.begin(), lists.playlists.begin())
        lists.invalidateAll()
        expect(!lists.artists.commit(artists) && !lists.playlists.commit(playlists))
        expect(!lists.playlists.shouldReportError(playlists) && lists.playlists.commit(lists.playlists.begin()))
    }

    private static func dropsListsOlderThanLocalEdits() async throws {
        let edits: [(LibraryStore) -> Void] = [
            { $0.forgetPlaylist("p") }, { $0.applyLocalPlaylistRename(id: "p", name: "B") },
        ]
        for (edit, expected) in zip(edits, [[], ["B"]]) {
            let (server, store) = makeStore([])
            await store.loadPlaylists()
            server.gate(Server.list)
            let refresh = Task { await store.loadPlaylists(force: true) }
            await wait("the list is requested") { server.isHeld(Server.list) }
            edit(store)
            server.release(Server.list)
            await refresh.value
            expect(store.playlists.map(\.name) == expected, "古い一覧で手元の変更を戻した")
        }
        let (_, store) = makeStore([])
        let token = store.listGenerations.playlists.begin()
        (store.playlistsIsComplete, store.playlistsTotalCount) = (false, 9)
        store.configure(client: makeClient(PlaylistServer(), user: "other"))
        expect(!store.listGenerations.playlists.commit(token), "前のアカウントの応答を受け付けた")
        expect(store.playlistsIsComplete && store.playlistsTotalCount == nil)
    }

    // MARK: - 補助

    private static func makeClient(_ server: PlaylistServer, user: String = "user") -> JellyfinClient {
        JellyfinClient(
            serverURL: URL(string: "https://example.com")!, deviceID: "device", accessToken: user, userID: user,
            transport: server)
    }

    private static func makeStore(_ tracks: [String]) -> (PlaylistServer, LibraryStore) {
        let (server, store) = (PlaylistServer(), LibraryStore())
        server.tracks = tracks
        store.configure(client: makeClient(server))
        return (server, store)
    }

    private static func failure(of operation: () async throws -> Void) async -> (any Error)? {
        do { try await operation() } catch { return error }
        return nil
    }

    private static func wait(_ message: String, line: UInt = #line, until condition: () -> Bool) async {
        for _ in 0..<2000 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(2))
        }
        expect(false, "timed out: \(message)", line: line)
    }
}
