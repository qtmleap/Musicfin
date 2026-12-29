import Foundation
import Synchronization

private nonisolated func expect(_ condition: @autoclosure () -> Bool, _ message: String = "", line: UInt = #line) {
    guard !condition() else { return }
    FileHandle.standardError.write(Data("PlaylistReconciliationTests failed at line \(line): \(message)\n".utf8))
    exit(1)
}

/// 追加の要求への応え方。取り込んだかどうかと、利用者に見える結果を別々に決める。
private nonisolated enum Reply: Sendable {
    case accept
    case refuse(status: Int)
    /// 取り込んだ後に、中継サーバーなどが失敗を返す。
    case commitThenFail(status: Int)
    /// 中継サーバーが先に諦め、取り込みは `commitDelayed()` まで遅れる。
    case failThenCommit(status: Int)
    case loseResponse(committed: Bool)

    var commits: Bool {
        switch self {
        case .accept, .commitThenFail: true
        case .refuse, .failThenCommit: false
        case .loseResponse(let committed): committed
        }
    }

    /// nil なら応答が届かない。
    var status: Int? {
        switch self {
        case .accept: 200
        case .refuse(let status), .commitThenFail(let status), .failThenCommit(let status): status
        case .loseResponse: nil
        }
    }
}

/// 曲目を持ち、追加を末尾に取り込むサーバー。
private nonisolated final class AppendingServer: JellyfinTransport {
    private struct State {
        var tracks: [String]
        var replies: [Reply] = []
        var readStatus = 200
        var total: Int?
        var log: [String] = []
        var added: [[String]] = []
        var delayed: [String] = []
        var isReadGated = false
        var heldRead: CheckedContinuation<Void, Never>?
    }

    private static let items = "/Playlists/p/Items"
    private let state: Mutex<State>

    init(_ tracks: [String]) { state = Mutex(State(tracks: tracks)) }

    var tracks: [String] {
        get { state.withLock { $0.tracks } }
        set { state.withLock { $0.tracks = newValue } }
    }
    /// 送られた束。
    var added: [[String]] { state.withLock { $0.added } }
    /// プレイリストの曲の読み取りと編集を、届いた順に並べたもの。
    var log: [String] { state.withLock { $0.log } }
    var isReadHeld: Bool { state.withLock { $0.heldRead != nil } }

    /// 先頭から順に使い、尽きたら受け付ける。
    func reply(_ replies: Reply...) { state.withLock { $0.replies = replies } }
    func setRead(status: Int = 200, total: Int? = nil) {
        state.withLock { ($0.readStatus, $0.total) = (status, total) }
    }
    func clearLog() { state.withLock { ($0.log, $0.added) = ([], []) } }
    /// 応答を諦められた追加の取り込みを終える。
    func commitDelayed() {
        state.withLock {
            $0.tracks += $0.delayed
            $0.delayed = []
        }
    }
    func gateRead() { state.withLock { $0.isReadGated = true } }
    func releaseRead() {
        state.withLock {
            $0.isReadGated = false
            let held = $0.heldRead
            $0.heldRead = nil
            return held
        }?.resume()
    }

    func data(for request: URLRequest, isReport: Bool) async throws -> (Data, URLResponse) {
        let url = request.url!
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        let isRead = request.httpMethod == "GET" && url.path() == Self.items
        let (status, body): (Int?, String) = state.withLock { state in
            guard url.path() != "/Items" else {
                return (200, #"{"Items":[{"Id":"p","Type":"Playlist"}],"TotalRecordCount":1}"#)
            }
            state.log.append(isRead ? "read" : request.httpMethod!)
            if isRead {
                return (state.readStatus, Self.page(state, from: value("startIndex").flatMap(Int.init) ?? 0))
            }
            guard url.path() == Self.items else { return (200, "") }
            let ids = value("ids")?.split(separator: ",").map(String.init) ?? []
            let reply = state.replies.isEmpty ? .accept : state.replies.removeFirst()
            state.added.append(ids)
            if reply.commits { state.tracks += ids }
            if case .failThenCommit = reply { state.delayed += ids }
            return (reply.status, "")
        }
        await withCheckedContinuation { continuation in
            let isHeld = state.withLock { state in
                guard isRead, state.isReadGated else { return false }
                state.heldRead = continuation
                return true
            }
            if !isHeld { continuation.resume() }
        }
        guard let status else { throw URLError(.timedOut) }
        return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    private static func page(_ state: State, from start: Int) -> String {
        let items = state.tracks.dropFirst(start).map { #"{"Id":"\#($0)","Type":"Audio"}"# }.joined(separator: ",")
        return #"{"Items":[\#(items)],"TotalRecordCount":\#(state.total ?? state.tracks.count),"StartIndex":\#(start)}"#
    }

    func playlistLines(
        for request: URLRequest, acceptingMIMETypes: Set<String>
    ) async throws -> (lines: [String], response: HTTPURLResponse)? { nil }
}

private nonisolated let playlist = MediaItem(id: "p", name: "A", type: .playlist)
private nonisolated func ids(_ range: Range<Int>) -> [String] { range.map { "i\($0)" } }

/// 届いたか分からない追加の再試行が、曲を重複させず、足りないまま成功とも言わないことを検証する。
@main
struct PlaylistReconciliationTests {
    static func main() async throws {
        reconcilesSnapshots()
        try await readsFreshBaselineBeforeSending()
        try await refusesToGuessWithoutBaseline()
        try await neverResendsUncertainBatches()
        try await survivesCommitAfterReconciliation()
        try await recognizesBatchBeforeOtherAppends()
        try await refusesToGuessAfterOtherEdits()
        try await survivesGatewayFailures()
        try await carriesProgressAcrossRetries()
        try await sendsNothingAfterSwitchingAccounts()
        print("PlaylistReconciliation: baselines, gateway failures, duplicates and concurrent edits passed")
    }

    private static func reconcilesSnapshots() {
        func outcome(
            _ baseline: [String]?, added: [String] = [], _ uncertain: [String], failed: [String] = [], now: [String]
        ) -> PlaylistBatchAddReconciler.Outcome {
            PlaylistBatchAddReconciler.reconcile(
                baselineTrackIDs: baseline, addedItemIDs: added, uncertainItemIDs: uncertain, failedItemIDs: failed,
                currentSnapshotIDs: now)
        }
        expect(outcome(["A", "B"], ["A", "C"], failed: ["D"], now: ["A", "B"]) == .unresolved, "遅れて届きうる束を送り直した")
        expect(outcome(["A", "B"], ["A", "C"], failed: ["D"], now: ["A", "B", "A", "C"]) == .resend(["D"]))
        expect(outcome(["A"], ["A"], now: ["A"]) == .unresolved, "前からある曲を今足した曲と取り違えた")
        expect(outcome([], ["A", "A"], now: ["A", "A"]) == .resend([]))
        expect(outcome(["A"], ["C"], failed: ["D"], now: ["A", "C", "B"]) == .resend(["D"]), "後ろの追加に惑わされた")
        // 同じ依頼で先に届いた束は、分からない束と同じ曲でも数えない。
        expect(outcome(["A"], added: ["B"], ["B"], now: ["A", "B"]) == .unresolved)
        expect(outcome(["A"], added: ["B"], ["C"], now: ["A"]) == .unresolved, "届いた束が消えている")

        expect(outcome(["A", "B"], ["C"], now: ["A"]) == .unresolved, "短くなった")
        expect(outcome(["X", "A"], ["C"], now: ["A", "A", "C"]) == .unresolved, "先頭が変わった")
        expect(outcome(["A"], ["C"], now: ["A", "B"]) == .unresolved, "他の追加だけが見える")
        expect(outcome(["A"], ["C"], now: ["A", "B", "C"]) == .unresolved, "他の追加が前に入った")
        expect(outcome([], ["A", "A"], now: ["A"]) == .unresolved, "一部だけが見える")
        for now in [["A"], ["A", "A"], ["B"], []] {
            expect(outcome(nil, ["A"], now: now) == .unresolved, "基準が無いのに決めた: \(now)")
        }
        expect(outcome(["A"], [], failed: ["D"], now: ["A"]) == .resend(["D"]), "明確に断られた曲を送り直さない")
        expect(outcome(nil, [], failed: ["D"], now: ["D"]) == .resend(["D"]), "明確に断られた曲まで照合した")
    }

    /// 画面の控えを基準にすると、その後に他の端末が足した曲を今足した曲と取り違える。
    private static func readsFreshBaselineBeforeSending() async throws {
        let (server, store) = makeStore(["A"])
        try await store.loadTracks(for: playlist)
        server.tracks = ["A", "B"]
        server.clearLog()
        server.reply(.loseResponse(committed: false))
        let retry = try await failedAdd(["B"], store)
        expect(server.log.prefix(2) == ["read", "POST"], "\(server.log)")
        expect(retry.baselineTrackIDs == ["A", "B"], "古い控えを基準にした")
        // 古い控えと比べると、他の端末の B を今足した曲とみなして成功と言ってしまう。
        await expectUnresolved(retry, server, store)
    }

    private static func refusesToGuessWithoutBaseline() async throws {
        for (status, total, committed) in [(500, nil, false), (500, nil, true), (200, 9, false), (200, 9, true)] {
            let (server, store) = makeStore(["A"])
            server.setRead(status: status, total: total)
            server.reply(.loseResponse(committed: committed))
            let retry = try await failedAdd(["A"], store)
            expect(retry.baselineTrackIDs == nil && server.added == [["A"]], "確かめられない並びを基準にした")
            server.setRead()
            await expectUnresolved(retry, server, store)
        }
        // 届いていないと分かる曲だけなら、基準が無くても送れる。
        let (server, store) = makeStore([])
        server.setRead(status: 500)
        server.reply(.accept, .refuse(status: 422))
        let retry = try await failedAdd(ids(0..<60), store)
        expect(retry.baselineTrackIDs == nil && retry.uncertainItemIDs.isEmpty)
        try await store.retryAddItems(retry)
        expect(server.tracks == ids(0..<60), "\(server.tracks.count)")
    }

    /// 前からある曲をあえてもう一度足す依頼でも、届いたと見えるまでは成功とも未送信ともみなさない。
    private static func neverResendsUncertainBatches() async throws {
        for committed in [false, true] {
            let (server, store) = makeStore(["A"])
            server.reply(.loseResponse(committed: committed))
            let retry = try await failedAdd(["A"], store)
            if committed {
                try await store.retryAddItems(retry)
            } else {
                await expectUnresolved(retry, server, store)
            }
            expect(server.tracks == (committed ? ["A", "A"] : ["A"]), "取り込み \(committed): \(server.tracks)")
            expect(server.added.count == 1, "\(server.added)")
            expect(store.tracksByContainer["p"]?.count == server.tracks.count, "手元の一覧が古いまま")
        }
    }

    /// 504 の後もサーバーは処理を続けうる。照合で並びが変わっていなくても、送り直すと両方が取り込まれる。
    private static func survivesCommitAfterReconciliation() async throws {
        let all = ids(0..<120)
        for leading in [0, 1] {
            let (server, store) = makeStore(["A"])
            if leading == 0 {
                server.reply(.failThenCommit(status: 504))
            } else {
                server.reply(.accept, .failThenCommit(status: 504))
            }
            let retry = try await failedAdd(all, store)
            server.clearLog()
            await expectUnresolved(retry, server, store)
            expect(server.log.first == "read" && !server.log.contains("POST"), "\(server.log)")
            server.commitDelayed()
            expect(server.tracks == ["A"] + all.prefix((leading + 1) * 50), "二重に入った: \(server.tracks.count)")
        }
        // 照合の前に取り込みが済めば、まだ送っていない残りだけを続ける。
        let (server, store) = makeStore(["A"])
        server.reply(.failThenCommit(status: 504))
        let retry = try await failedAdd(all, store)
        server.commitDelayed()
        try await store.retryAddItems(retry)
        expect(server.tracks == ["A"] + all && server.added.count == 3, "\(server.tracks.count)")
    }

    private static func recognizesBatchBeforeOtherAppends() async throws {
        let (server, store) = makeStore(["A"])
        server.reply(.loseResponse(committed: true))
        let retry = try await failedAdd(["C"], store)
        server.tracks += ["B"]
        try await store.retryAddItems(retry)
        expect(server.tracks == ["A", "C", "B"] && server.added.count == 1, "\(server.tracks)")
    }

    private static func refusesToGuessAfterOtherEdits() async throws {
        let edits = [(false, ["A", "X", "B"]), (true, ["X", "C"]), (true, ["A"]), (false, ["X", "A"])]
        for (committed, tracks) in edits {
            let (server, store) = makeStore(["A", "X"])
            server.reply(.loseResponse(committed: committed))
            let retry = try await failedAdd(["C"], store)
            server.tracks = tracks
            await expectUnresolved(retry, server, store)
        }
    }

    /// 取り込んだ後の失敗を「届いていない」とみなすと、再試行のたびに束が増える。
    private static func survivesGatewayFailures() async throws {
        // 同じ曲を何度も含む依頼。
        let all = ids(0..<60) + ids(0..<60)
        for status in [408, 500, 502, 503, 504] {
            for leading in [0, 1, 2] {
                for committed in [true, false] {
                    let (server, store) = makeStore(["i0"])
                    let failure = committed ? Reply.commitThenFail(status: status) : .refuse(status: status)
                    switch leading {
                    case 0: server.reply(failure)
                    case 1: server.reply(.accept, failure)
                    default: server.reply(.accept, .accept, failure)
                    }
                    let retry = try await failedAdd(all, store)
                    let name = "\(status), \(leading) 束の後, 取り込み \(committed)"
                    expect(retry.addedItemIDs.count == leading * 50 && !retry.uncertainItemIDs.isEmpty, name)
                    guard committed else {
                        await expectUnresolved(retry, server, store)
                        continue
                    }
                    try await store.retryAddItems(retry)
                    expect(server.tracks == ["i0"] + all, "\(name): \(server.tracks.count)")
                    expect(server.added.count == 3, "\(name): \(server.added.count)")
                }
            }
        }
    }

    private static func carriesProgressAcrossRetries() async throws {
        let all = ids(0..<120)
        let (server, store) = makeStore(["i0", "x"])
        server.reply(.commitThenFail(status: 502))
        var retry = try await failedAdd(all, store)
        expect(store.playlistErrorMessage != nil)

        // 欠けた一覧では照合できないので、二重に足すより送らない。次は揃うことがあるので続きは残す。
        server.setRead(total: 900)
        server.clearLog()
        let unverified = await failure { try await store.retryAddItems(retry) }
        expect(unverified as? PlaylistEditError == .incompleteRetrySnapshot(loaded: 52, total: 900))
        expect(server.added.isEmpty && store.playlistErrorMessage == unverified?.localizedDescription)
        expect(retry.next(after: unverified!)?.uncertainItemIDs == ids(0..<50), "続きを捨てた")

        // 再試行の途中でまた分からなくなっても、次はその時点の並びから照合する。
        server.setRead()
        server.reply(.accept, .commitThenFail(status: 504))
        let second = await failure { try await store.retryAddItems(retry) }
        retry = retry.next(after: second!)!
        expect(retry.baselineTrackIDs == ["i0", "x"] + ids(0..<50) && retry.addedItemIDs == ids(50..<100))
        expect(retry.uncertainItemIDs == ids(100..<120) && retry.failedItemIDs.isEmpty, "\(retry)")
        server.clearLog()
        try await store.retryAddItems(retry)
        expect(server.tracks == ["i0", "x"] + all && server.added.isEmpty, "\(server.tracks.count)")
        expect(store.tracksByContainer["p"]?.count == 122 && store.playlistErrorMessage == nil)
    }

    /// 送る前の読み取りを待つ間に替わったアカウントへ、前の利用者の追加を混ぜない。
    private static func sendsNothingAfterSwitchingAccounts() async throws {
        let (failed, other) = makeStore(["A"])
        failed.reply(.loseResponse(committed: false))
        let retry = try await failedAdd(["C"], other)
        let operations: [(LibraryStore) async throws -> Void] = [
            { try await $0.addItems(["C"], toPlaylist: playlist) }, { try await $0.retryAddItems(retry) },
        ]
        for operation in operations {
            let (server, store) = makeStore(["A"])
            server.gateRead()
            let edit = Task { try await operation(store) }
            for _ in 0..<2000 where !server.isReadHeld { try await Task.sleep(for: .milliseconds(2)) }
            expect(server.isReadHeld, "送る前に並びを読まない")
            let next = AppendingServer([])
            store.configure(client: makeClient(next, user: "other"))
            server.releaseRead()
            let error = await failure { try await edit.value }
            expect(error is CancellationError && server.added.isEmpty && next.log.isEmpty, "前の追加を送った")
        }
    }

    // MARK: - 補助

    private static func expectUnresolved(
        _ retry: PlaylistAddRetryState, _ server: AppendingServer, _ store: LibraryStore, line: UInt = #line
    ) async {
        let (tracks, count) = (server.tracks, server.added.count)
        let error = await failure { try await store.retryAddItems(retry) }
        expect(error as? PlaylistEditError == .unresolvedAddition, "\(String(describing: error))", line: line)
        expect(server.tracks == tracks && server.added.count == count, "決められないまま送った", line: line)
        expect(store.playlistErrorMessage == error?.localizedDescription, "理由を知らせない", line: line)
        expect(error.map { retry.next(after: $0) == nil } == true, "決まらない再試行を続けさせた", line: line)
    }

    private static func failedAdd(
        _ itemIDs: [String], _ store: LibraryStore, line: UInt = #line
    ) async throws -> PlaylistAddRetryState {
        let error = await failure { try await store.addItems(itemIDs, toPlaylist: playlist) }
        guard let batch = error as? PlaylistBatchAddError else {
            expect(false, "途中の結果が無い: \(String(describing: error))", line: line)
            throw CancellationError()
        }
        return PlaylistAddRetryState(playlist: playlist, error: batch)
    }

    private static func makeClient(_ server: AppendingServer, user: String = "user") -> JellyfinClient {
        JellyfinClient(
            serverURL: URL(string: "https://example.com")!, deviceID: "device", accessToken: user, userID: user,
            transport: server)
    }

    private static func makeStore(_ tracks: [String]) -> (AppendingServer, LibraryStore) {
        let (server, store) = (AppendingServer(tracks), LibraryStore())
        store.configure(client: makeClient(server))
        return (server, store)
    }

    private static func failure(of operation: () async throws -> Void) async -> (any Error)? {
        do { try await operation() } catch { return error }
        return nil
    }
}
