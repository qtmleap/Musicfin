import Foundation
import Synchronization

private nonisolated func expect(_ condition: @autoclosure () -> Bool, _ message: String = "", line: UInt = #line) {
    guard !condition() else { return }
    FileHandle.standardError.write(Data("PlaylistCRUDTests failed at line \(line): \(message)\n".utf8))
    exit(1)
}

/// サーバーの代役。送られた順を記録し、指定した要求だけ応答を保留する。
private nonisolated final class FakeServer: JellyfinTransport {
    struct Sent: Sendable {
        let method: String
        let path: String
        let query: [String: String]
        let body: Data?
        var summary: String { "\(method) \(path)" }
    }

    private struct State {
        var sent: [Sent] = []
        var statuses: [String: Int] = [:]
        var gated: Set<String> = []
        var held: [String: CheckedContinuation<Void, Never>] = [:]
        var cancelled: [String] = []
    }

    private let state = Mutex(State())
    var sent: [Sent] { state.withLock { $0.sent } }
    var edits: [Sent] { sent.filter { $0.method != "GET" } }
    var summaries: [String] { sent.map(\.summary) }
    /// 応答を待つ間に取り消された要求。
    var cancelled: [String] { state.withLock { $0.cancelled } }

    func setStatus(_ status: Int, for summary: String) { state.withLock { $0.statuses[summary] = status } }
    func gate(_ summary: String) { state.withLock { _ = $0.gated.insert(summary) } }
    func isHeld(_ summary: String) -> Bool { state.withLock { $0.held[summary] != nil } }
    func release(_ summary: String) {
        state.withLock {
            $0.gated.remove(summary)
            return $0.held.removeValue(forKey: summary)
        }?.resume()
    }
    func clear() { state.withLock { $0.sent = [] } }

    func data(for request: URLRequest, isReport: Bool) async throws -> (Data, URLResponse) {
        let url = request.url!
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let sent = Sent(
            method: request.httpMethod!, path: url.path(),
            query: Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") }), body: request.httpBody)
        // URLSession と同じく、取り消されたら応答を待たずに失敗させる。
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let isGated = state.withLock { state in
                    state.sent.append(sent)
                    // 取消の通知が先に済んでいると、保留した要求を再開する者がいなくなる。
                    guard state.gated.contains(sent.summary), !Task.isCancelled else { return false }
                    state.held[sent.summary] = continuation
                    return true
                }
                if !isGated { continuation.resume() }
            }
        } onCancel: {
            state.withLock { $0.held.removeValue(forKey: sent.summary) }?.resume()
        }
        if Task.isCancelled {
            state.withLock { $0.cancelled.append(sent.summary) }
            throw URLError(.cancelled)
        }
        let status = state.withLock { $0.statuses[sent.summary] } ?? 200
        let body =
            switch sent.summary {
            case "POST /Playlists": #"{"Id":"new"}"#
            case "GET /Items": #"{"Items":[{"Id":"p","Name":"P","Type":"Playlist"}],"TotalRecordCount":1}"#
            case "GET /Playlists/p/Items":
                #"{"Items":[{"Id":"t","Type":"Audio","PlaylistItemId":"e1"},"#
                    + #"{"Id":"t","Type":"Audio","PlaylistItemId":"e2"}],"TotalRecordCount":2}"#
            default: ""
            }
        return (
            Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        )
    }

    func playlistLines(
        for request: URLRequest, acceptingMIMETypes: Set<String>
    ) async throws -> (lines: [String], response: HTTPURLResponse)? { nil }
}

private nonisolated let playlist = MediaItem(id: "p", name: "P", type: .playlist)

private nonisolated func makeClient(_ server: FakeServer, user: String = "user") -> JellyfinClient {
    JellyfinClient(
        serverURL: URL(string: "https://example.com")!, deviceID: "device", accessToken: user, userID: user,
        transport: server)
}

@main
struct PlaylistCRUDTests {
    static func main() async throws {
        try await sendsPlaylistRequests()
        try await treatsRefusedDeletionAsForbidden()
        convertsMoveIndices()
        rejectsDuplicateEntryIDs()
        try await serializesAndReloads()
        try await reloadsOnceAfterConsecutiveMoves()
        try await remembersRefusedPlaylists()
        try await ignoresPreviousAccount()
        try await cancelsInFlightAddition()
        try await cancelsQueuedAddition()
        print("Playlists: requests, move indices, serialization, reloads, permissions, accounts, cancellation passed")
    }

    private static func sendsPlaylistRequests() async throws {
        let server = FakeServer()
        let client = makeClient(server)
        let id = try await client.createPlaylist(name: "夜", itemIDs: ["a", "b"])
        let body = try JSONSerialization.jsonObject(with: server.sent[0].body!) as? NSDictionary
        let expected: NSDictionary = [
            "Name": "夜", "Ids": ["a", "b"], "UserId": "user", "MediaType": "Audio", "IsPublic": false,
        ]
        expect(
            id == "new" && server.summaries == ["POST /Playlists"] && body == expected, "\(String(describing: body))")

        server.clear()
        let ids = (0..<120).map { "i\($0)" }
        try await client.addItems(ids, toPlaylist: "p")
        expect(server.summaries == Array(repeating: "POST /Playlists/p/Items", count: 3))
        let batches = server.sent.map { $0.query["ids"]!.split(separator: ",").map(String.init) }
        expect(batches.map(\.count) == [50, 50, 20] && batches.flatMap(\.self) == ids, "順番か件数が変わった")
        expect(server.sent.allSatisfy { $0.query["userId"] == "user" })

        server.clear()
        try await client.removePlaylistItems(entryIDs: ["e1", "e2"], fromPlaylist: "p")
        try await client.movePlaylistItem(playlistID: "p", entryID: "e1", to: 3)
        try await client.renamePlaylist(playlistID: "p", name: "朝")
        try await client.deletePlaylist(playlistID: "p")
        expect(
            server.summaries == [
                "DELETE /Playlists/p/Items", "POST /Playlists/p/Items/e1/Move/3", "POST /Playlists/p",
                "DELETE /Items/p",
            ], "\(server.summaries)")
        expect(server.sent[0].query == ["entryIds": "e1,e2"])
        let rename = try JSONSerialization.jsonObject(with: server.sent[2].body!) as? [String: String]
        expect(rename == ["Name": "朝"])

        server.clear()
        try await client.addItems([], toPlaylist: "p")
        let hostile: Void? = try? await client.deletePlaylist(playlistID: "../Users")
        expect(hostile == nil && server.sent.isEmpty, "不正な ID や空の追加で要求を送った")
        let tracks = try await client.fetchTracks(inPlaylist: "p").items
        expect(tracks.map(\.playlistItemId) == ["e1", "e2"], "同じ曲の 2 つの位置を区別できない")
    }

    /// 権限不足の 401 を失効とみなすと、他人のプレイリストを消そうとしただけでログアウトしてしまう。
    private static func treatsRefusedDeletionAsForbidden() async throws {
        let server = FakeServer()
        server.setStatus(401, for: "DELETE /Items/p")
        var client = makeClient(server)
        client.onUnauthorized = { expect(false, "削除の拒否で失効した") }
        do {
            try await client.deletePlaylist(playlistID: "p")
            expect(false, "拒否が成功に見える")
        } catch {
            guard case JellyfinError.forbidden = error else { return expect(false, "\(error)") }
        }
    }

    /// 実際に並べ替えた結果と突き合わせる。式を書き写すだけでは、数え方の誤りに気付けない。
    private static func convertsMoveIndices() {
        for count in 0...6 {
            for source in -1...count {
                for destination in -1...(count + 1) {
                    let index = PlaylistIndexMath.jellyfinMoveIndex(
                        from: source, toSwiftUIDestination: destination, count: count)
                    guard (0..<count).contains(source), (0...count).contains(destination) else {
                        expect(index == nil, "範囲外: \(source) → \(destination) / \(count)")
                        continue
                    }
                    let original = Array(0..<count)
                    var expected = original.filter { $0 != source }
                    expected.insert(source, at: original[..<destination].count { $0 != source })
                    guard let index else {
                        expect(expected == original, "必要な移動を省いた: \(source) → \(destination)")
                        continue
                    }
                    var moved = original
                    moved.insert(moved.remove(at: source), at: index)
                    expect(moved == expected && moved != original, "\(source) → \(destination): \(index)")
                }
            }
        }
    }

    /// 重複した行 ID を削除に使うと、サーバーは同じ ID の行をまとめて消してしまう。
    private static func rejectsDuplicateEntryIDs() {
        let tracks = ["e1", "e2", "e1", nil, nil, "e1"].map {
            var track = MediaItem(id: "t", name: "T", type: .audio)
            track.playlistItemId = $0
            return track
        }
        let duplicates = PlaylistEntryGuard.duplicatePlaylistItemIDs(in: tracks)
        expect(duplicates == ["e1"], "\(duplicates)")
        let editable = tracks.map { PlaylistEntryGuard.editableEntryID(of: $0, duplicates: duplicates) }
        expect(editable == [nil, "e2", nil, nil, nil, nil], "\(editable)")
        expect(PlaylistEntryGuard.duplicatePlaylistItemIDs(in: []).isEmpty)
    }

    private static func serializesAndReloads() async throws {
        let (server, store) = makeStore()
        let add = "POST /Playlists/p/Items"
        server.gate(add)
        async let first: Void = store.addItems(["a"], toPlaylist: playlist)
        await wait("add is sent") { server.isHeld(add) }
        async let second: Void = store.renamePlaylist(playlist, to: " 朝 ")
        for _ in 0..<50 { await Task.yield() }
        expect(server.edits.count == 1, "前の編集を待たずに送った")
        server.release(add)
        _ = try await (first, second)
        expect(server.edits.map(\.summary) == [add, "POST /Playlists/p"])
        expect(store.playlists.map(\.id) == ["p"] && store.tracksByContainer["p"]?.count == 2, "取り直していない")

        let id = try await store.createPlaylist(name: "新しい")
        expect(id == "new" && server.summaries.suffix(2) == ["POST /Playlists", "GET /Items"])
        server.clear()
        let empty = try? await store.createPlaylist(name: "  ")
        try await store.renamePlaylist(playlist, to: "")
        try await store.movePlaylistItem(in: playlist, entryID: "e1", from: 0, toSwiftUIDestination: 1, count: 2)
        expect(empty == nil && server.sent.isEmpty, "意味のない編集を送った")

        // 取り直しに失敗しても、消したプレイリストは一覧に残さない。
        server.setStatus(500, for: "GET /Items")
        try await store.deletePlaylist(playlist)
        expect(store.playlists.isEmpty && store.tracksByContainer["p"] == nil)
        expect(!server.summaries.contains("GET /Playlists/p/Items"), "消したプレイリストの曲を読みに行った")
    }

    private static func reloadsOnceAfterConsecutiveMoves() async throws {
        let (server, store) = makeStore()
        let move = "POST /Playlists/p/Items/e1/Move/1"
        server.gate(move)
        async let first: Void = store.movePlaylistItem(
            in: playlist, entryID: "e1", from: 0, toSwiftUIDestination: 2, count: 2)
        await wait("move is sent") { server.isHeld(move) }
        async let second: Void = store.removePlaylistItems(entryIDs: ["e2"], from: playlist)
        await wait("remove is queued") { store.playlistEditing.pendingCounts["p"] == 2 }
        server.release(move)
        _ = try await (first, second)
        let reads = server.summaries.count { $0 == "GET /Playlists/p/Items" }
        expect(reads == 1, "途中の並びを画面へ戻した: \(reads)")
        expect(store.playlistEditing.pendingCounts.isEmpty)
    }

    private static func remembersRefusedPlaylists() async throws {
        let (server, store) = makeStore()
        server.setStatus(403, for: "POST /Playlists/p")
        let refused: Void? = try? await store.renamePlaylist(playlist, to: "朝")
        expect(refused == nil && store.isPlaylistNonEditable("p") && !store.isPlaylistNonEditable("q"))
        expect(store.playlistErrorMessage != nil)
        // 前の失敗が次の編集を止めない。ほかの失敗では編集できないと決めつけない。
        server.setStatus(500, for: "POST /Playlists/q/Items")
        let other = MediaItem(id: "q", name: "Q", type: .playlist)
        let failed: Void? = try? await store.addItems(["a"], toPlaylist: other)
        expect(failed == nil && !store.isPlaylistNonEditable("q") && server.edits.count == 2)
        store.playlistErrorMessage = nil
        store.configure(client: makeClient(FakeServer(), user: "other"))
        expect(!store.isPlaylistNonEditable("p"), "前の利用者の権限が残った")
    }

    private static func ignoresPreviousAccount() async throws {
        let (server, store) = makeStore()
        let add = "POST /Playlists/p/Items"
        server.gate(add)
        let first = Task { try await store.addItems(["a"], toPlaylist: playlist) }
        await wait("add is sent") { server.isHeld(add) }
        let queued = Task { try await store.addItems(["b"], toPlaylist: playlist) }
        await wait("second is queued") { store.playlistEditing.pendingCounts["p"] == 2 }
        let next = FakeServer()
        store.configure(client: makeClient(next, user: "other"))
        server.release(add)
        for task in [first, queued] {
            let result = await task.result
            guard case .failure(let error) = result, error is CancellationError else {
                return expect(false, "前の利用者の編集が成功に見える")
            }
        }
        expect(server.edits.count == 1 && next.sent.isEmpty, "切り替えた後に前の編集を送った")
        expect(store.playlistErrorMessage == nil && store.playlists.isEmpty)
    }

    private static func cancelsInFlightAddition() async throws {
        let (server, store) = makeStore()
        let add = "POST /Playlists/p/Items"
        server.gate(add)
        let task = Task { try await store.addItems(["a"], toPlaylist: playlist) }
        await wait("add is sent") { server.isHeld(add) }
        task.cancel()
        await wait("request is cancelled") { server.cancelled == [add] }
        let result = await task.result
        guard case .failure(let error) = result, error is CancellationError else {
            return expect(false, "取り消した追加が取消にならない: \(result)")
        }
        expect(store.playlistErrorMessage == nil && store.playlistEditing.pendingCounts.isEmpty)
        // 届いているかもしれないので、取り直しは取消に巻き込まれずに済んでいる。
        expect(store.playlistsLoadError == nil && store.playlists.map(\.id) == ["p"], "一覧を取り直していない")
        expect(store.tracksByContainer["p"]?.count == 2, "収録曲を取り直していない")

        server.release(add)
        server.clear()
        try await store.addItems(["b"], toPlaylist: playlist)
        expect(server.edits.map(\.summary) == [add], "取消の後の編集が送られない")
    }

    private static func cancelsQueuedAddition() async throws {
        let (server, store) = makeStore()
        let add = "POST /Playlists/p/Items"
        server.gate(add)
        let first = Task { try await store.addItems(["a"], toPlaylist: playlist) }
        await wait("add is sent") { server.isHeld(add) }
        let queued = Task { try await store.addItems(["b"], toPlaylist: playlist) }
        await wait("second is queued") { store.playlistEditing.pendingCounts["p"] == 2 }
        queued.cancel()
        server.release(add)
        try await first.value
        let result = await queued.result
        guard case .failure(let error) = result, error is CancellationError else {
            return expect(false, "取り消した追加が取消にならない: \(result)")
        }
        expect(server.edits.count == 1, "順番待ちで取り消した追加を送った")
        expect(store.playlistErrorMessage == nil && store.playlistEditing.pendingCounts.isEmpty)
    }

    private static func makeStore() -> (FakeServer, LibraryStore) {
        let server = FakeServer()
        let store = LibraryStore()
        store.configure(client: makeClient(server))
        return (server, store)
    }

    private static func wait(_ message: String, line: UInt = #line, until condition: () -> Bool) async {
        for _ in 0..<2000 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(2))
        }
        expect(false, "timed out: \(message)", line: line)
    }
}
