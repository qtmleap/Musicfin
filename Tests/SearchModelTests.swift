import Foundation

/// 手で進める時計。取り消された待機は本物の `Task.sleep` と同じく `CancellationError` で返す。
private final class VirtualClock {
    private struct Sleeper {
        let deadline: Duration
        let continuation: CheckedContinuation<Void, any Error>
    }

    private var now: Duration = .zero
    private var sleepers: [Int: Sleeper] = [:]
    private var nextID = 0
    let registrations = Arrivals()
    private(set) var requested: [Duration] = []
    var pending: Int { sleepers.count }

    func sleep(_ duration: Duration) async throws {
        let id = nextID
        nextID += 1
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { register($0, id: id, duration: duration) }
        } onCancel: {
            // このテストの取り消しはすべて MainActor から行うので、同期して外せる。
            MainActor.assumeIsolated { self.cancel(id) }
        }
    }

    private func register(_ continuation: CheckedContinuation<Void, any Error>, id: Int, duration: Duration) {
        requested.append(duration)
        if Task.isCancelled {
            continuation.resume(throwing: CancellationError())
        } else {
            sleepers[id] = Sleeper(deadline: now + duration, continuation: continuation)
        }
        registrations.record()
    }

    func advance(by duration: Duration) {
        now += duration
        for (id, sleeper) in sleepers where sleeper.deadline <= now {
            sleepers[id] = nil
            sleeper.continuation.resume()
        }
    }

    private func cancel(_ id: Int) {
        sleepers.removeValue(forKey: id)?.continuation.resume(throwing: CancellationError())
    }
}

/// 件数の到達を時間待ちなしで知らせる。
private final class Arrivals {
    private(set) var count = 0
    private var waiting: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []

    func record() {
        count += 1
        let ready = waiting.filter { $0.target <= count }
        waiting.removeAll { $0.target <= count }
        for waiter in ready { waiter.continuation.resume() }
    }

    func wait(for target: Int) async {
        guard count < target else { return }
        await withCheckedContinuation { waiting.append((target, $0)) }
    }
}

/// 取り消しを無視して手で応答する通信。取り消しに頼らずモデル自身が古い応答を捨てることを確かめる。
private final class FakeSearch {
    let calls = Arrivals()
    private(set) var terms: [String] = []
    private var pending: [Int: CheckedContinuation<[MediaItem], any Error>] = [:]

    func search(_ term: String) async throws -> [MediaItem] {
        let index = terms.count
        terms.append(term)
        return try await withCheckedThrowingContinuation { continuation in
            pending[index] = continuation
            calls.record()
        }
    }

    func succeed(_ index: Int, _ id: String) {
        pending.removeValue(forKey: index)!.resume(returning: [MediaItem(id: id)])
    }

    func fail(_ index: Int) {
        pending.removeValue(forKey: index)!.resume(throwing: SearchFailure())
    }
}

private nonisolated struct SearchFailure: LocalizedError {
    var errorDescription: String? { "search failed" }
}

/// `SearchView` の `onChange(of:)` と `.task(id:)` と同じ順で、モデルを駆動する。
private final class Screen {
    let clock = VirtualClock()
    let server = FakeSearch()
    let model: SearchModel
    private var query = ""
    private(set) var task: Task<Void, Never>?

    init() {
        let clock = clock
        let server = server
        model = SearchModel(
            search: { term, _ in try await server.search(term) },
            sleep: { try await clock.sleep($0) })
    }

    var ids: [String] { model.results.map(\.id) }

    /// `cancelling` を外すと、取り消しが間に合わなかった古い実行を再現する。
    @discardableResult
    func type(_ text: String, cancelling: Bool = true) -> Task<Void, Never> {
        query = text
        model.queryChanged(text)
        return restart(cancelling: cancelling)
    }

    @discardableResult
    func restart(cancelling: Bool = true) -> Task<Void, Never> {
        if cancelling { task?.cancel() }
        let current = query
        let next = Task { await model.run(query: current) { nil } }
        task = next
        return next
    }

    /// 待機の登録を確かめてから 300ms 進め、通信が届くところまで進める。
    func send(sleep: Int, call: Int) async {
        await clock.registrations.wait(for: sleep)
        clock.advance(by: .milliseconds(300))
        await server.calls.wait(for: call)
    }
}

@main
struct SearchModelTests {
    static func main() async {
        // 合図が来ない退行はハングになるので、見張りで失敗にする。
        let watchdog = Task.detached {
            try await Task.sleep(for: .seconds(30))
            fatalError("SearchModel tests timed out")
        }
        defer { watchdog.cancel() }

        await waitsExactly300Milliseconds()
        await sendsOnlyLatestQuery()
        await discardsSupersededResponses(cancelling: true)
        await discardsSupersededResponses(cancelling: false)
        await clearsBlankQueryWithoutRequest()
        await cancelsDuringDebounce()
        await ignoresResponsesAfterCancellation()
        await retriesSameQuery()
        await searchesQueryPresentOnAppear()
        await keepsRunStartedBeforeQueryChange()
        await usesServerSearchByDefault()
        await loadsFurtherPages()
        print("SearchModel: debounce, generations, blank query, cancellation, retry and paging passed")
    }

    private static func waitsExactly300Milliseconds() async {
        let screen = Screen()
        screen.type("a")
        expect(screen.model.isSearching, "Typing must show progress before the debounce elapses")
        await screen.clock.registrations.wait(for: 1)
        expect(screen.clock.requested == [.milliseconds(300)], "Unexpected debounce: \(screen.clock.requested)")
        screen.clock.advance(by: .milliseconds(299))
        expect(screen.clock.pending == 1 && screen.server.terms.isEmpty, "Request was sent before 300ms")
        screen.clock.advance(by: .milliseconds(1))
        await screen.server.calls.wait(for: 1)
        expect(screen.server.terms == ["a"], "Request was not sent at 300ms")
        screen.server.succeed(0, "found")
        await screen.task?.value
        expect(screen.ids == ["found"] && !screen.model.isSearching && screen.model.errorMessage == nil)
    }

    private static func sendsOnlyLatestQuery() async {
        let screen = Screen()
        for (index, text) in ["a", "ab"].enumerated() {
            screen.type(text)
            await screen.clock.registrations.wait(for: index + 1)
            screen.clock.advance(by: .milliseconds(100))
        }
        screen.type("  abc \n")
        await screen.clock.registrations.wait(for: 3)
        screen.clock.advance(by: .milliseconds(299))
        expect(screen.server.terms.isEmpty && screen.clock.pending == 1, "Debounce must restart on every keystroke")
        screen.clock.advance(by: .milliseconds(1))
        await screen.server.calls.wait(for: 1)
        expect(screen.server.terms == ["abc"], "Only the latest trimmed query may be sent: \(screen.server.terms)")
        screen.server.succeed(0, "abc")
        await screen.task?.value
        expect(screen.ids == ["abc"])
    }

    /// A → B → A。最初の A は語句が同じでも古い世代として捨てる。
    private static func discardsSupersededResponses(cancelling: Bool) async {
        for oldSucceeds in [true, false] {
            let screen = Screen()
            let first = screen.type("A", cancelling: cancelling)
            await screen.send(sleep: 1, call: 1)
            let second = screen.type("B", cancelling: cancelling)
            await screen.send(sleep: 2, call: 2)
            let third = screen.type("A", cancelling: cancelling)
            await screen.send(sleep: 3, call: 3)
            expect(screen.server.terms == ["A", "B", "A"])

            if oldSucceeds { screen.server.succeed(0, "old-A") } else { screen.server.fail(0) }
            await first.value
            if oldSucceeds { screen.server.succeed(1, "old-B") } else { screen.server.fail(1) }
            await second.value
            expect(screen.ids.isEmpty, "Superseded success leaked into the list: \(screen.ids)")
            expect(screen.model.errorMessage == nil, "Superseded failure was shown")
            expect(screen.model.isSearching, "Superseded completion ended the current search")

            screen.server.succeed(2, "new-A")
            await third.value
            expect(screen.ids == ["new-A"] && !screen.model.isSearching && screen.model.errorMessage == nil)
        }
        // 最新が先に返った後で、古い応答が届く順も確かめる。
        let screen = Screen()
        let old = screen.type("A", cancelling: cancelling)
        await screen.send(sleep: 1, call: 1)
        let latest = screen.type("B", cancelling: cancelling)
        await screen.send(sleep: 2, call: 2)
        screen.server.succeed(1, "B")
        await latest.value
        screen.server.fail(0)
        await old.value
        expect(screen.ids == ["B"] && screen.model.errorMessage == nil && !screen.model.isSearching)
    }

    private static func clearsBlankQueryWithoutRequest() async {
        let screen = Screen()
        screen.type("a")
        await screen.send(sleep: 1, call: 1)
        screen.server.succeed(0, "a")
        await screen.task?.value
        screen.type(" \n\u{3000}")
        expect(screen.ids.isEmpty && !screen.model.isSearching, "Blank query must clear results immediately")
        await screen.task?.value
        expect(screen.ids.isEmpty && !screen.model.isSearching && screen.model.errorMessage == nil)
        expect(screen.clock.requested.count == 1 && screen.server.terms == ["a"], "Blank query reached the network")

        // 待機中に空へ戻した語句も送らない。
        screen.type("b")
        await screen.clock.registrations.wait(for: 2)
        screen.type("")
        await screen.task?.value
        screen.clock.advance(by: .seconds(1))
        expect(screen.clock.pending == 0 && screen.server.terms == ["a"])
    }

    private static func cancelsDuringDebounce() async {
        let screen = Screen()
        screen.type("a")
        await screen.clock.registrations.wait(for: 1)
        screen.task?.cancel()
        await screen.task?.value
        screen.clock.advance(by: .seconds(1))
        expect(screen.clock.pending == 0 && screen.server.terms.isEmpty, "Cancelled debounce still sent a request")
        expect(screen.ids.isEmpty && screen.model.errorMessage == nil, "Cancellation must not surface an error")

        screen.restart()
        await screen.send(sleep: 2, call: 1)
        screen.server.succeed(0, "a")
        await screen.task?.value
        expect(screen.ids == ["a"] && !screen.model.isSearching, "Reappearing must recover from cancellation")

        // 始まる前に取り消された実行は、何も始めない。
        screen.restart().cancel()
        await screen.task?.value
        expect(screen.clock.requested.count == 2 && screen.ids == ["a"] && !screen.model.isSearching)
    }

    private static func ignoresResponsesAfterCancellation() async {
        for succeeds in [true, false] {
            let screen = Screen()
            screen.type("a")
            await screen.send(sleep: 1, call: 1)
            screen.task?.cancel()
            if succeeds { screen.server.succeed(0, "late") } else { screen.server.fail(0) }
            await screen.task?.value
            expect(screen.ids.isEmpty && screen.model.errorMessage == nil, "Cancelled response changed the screen")
        }
    }

    private static func retriesSameQuery() async {
        let screen = Screen()
        screen.type("a")
        await screen.send(sleep: 1, call: 1)
        screen.server.fail(0)
        await screen.task?.value
        expect(screen.model.errorMessage == "search failed" && !screen.model.isSearching && screen.ids.isEmpty)

        let before = screen.model.retryGeneration
        screen.model.retry()
        expect(screen.model.retryGeneration != before, "Retry must change the task identity")
        screen.restart()
        await screen.clock.registrations.wait(for: 2)
        expect(screen.model.errorMessage == nil && screen.model.isSearching, "Retry must replace the error")
        await screen.send(sleep: 2, call: 2)
        expect(screen.server.terms == ["a", "a"])
        screen.server.succeed(1, "recovered")
        await screen.task?.value
        expect(screen.ids == ["recovered"] && !screen.model.isSearching && screen.model.errorMessage == nil)
    }

    /// 画面の初回表示では `onChange` が呼ばれず、`.task` だけが走る。
    private static func searchesQueryPresentOnAppear() async {
        let screen = Screen()
        let task = Task { await screen.model.run(query: "kept") { nil } }
        await screen.send(sleep: 1, call: 1)
        screen.server.succeed(0, "kept")
        await task.value
        expect(screen.ids == ["kept"] && screen.server.terms == ["kept"])
    }

    /// SwiftUI が `.task` を `onChange` より先に始めても、結果を捨てない。
    private static func keepsRunStartedBeforeQueryChange() async {
        let screen = Screen()
        let task = Task { await screen.model.run(query: "a") { nil } }
        await screen.clock.registrations.wait(for: 1)
        screen.model.queryChanged("a")
        await screen.send(sleep: 1, call: 1)
        screen.server.succeed(0, "a")
        await task.value
        expect(screen.ids == ["a"] && !screen.model.isSearching)
    }

    private static func usesServerSearchByDefault() async {
        let clock = VirtualClock()
        let model = SearchModel(sleep: { try await clock.sleep($0) })
        var reads = 0
        let task = Task {
            await model.run(query: "a") {
                reads += 1
                return nil
            }
        }
        await clock.registrations.wait(for: 1)
        expect(reads == 0, "The client must be resolved after the debounce")
        clock.advance(by: .milliseconds(300))
        await task.value
        expect(reads == 1 && model.errorMessage == JellyfinError.missingCredentials.errorDescription)
        expect(!model.isSearching && model.results.isEmpty)
    }

    /// 続きは次の位置から重複を除いて足す。失敗しても読めた分は残し、入力が変わった後の応答は捨てる。
    private static func loadsFurtherPages() async {
        var starts: [Int] = []
        func page(_ ids: String...) -> SearchPage {
            SearchPage(items: ids.map { MediaItem(id: $0) }, totalRecordCount: 9)
        }
        let model = SearchModel(
            page: { _, start, _ in
                starts.append(start)
                return page("a", "b")
            }, sleep: { _ in })
        await model.run(query: " q ") { nil }
        expect(model.hasMore && model.nextStartIndex == 50 && model.totalRecordCount == 9)
        await model.loadMore { _, _ in throw SearchFailure() }
        expect(model.loadMoreError == "search failed" && model.results.count == 2)
        expect(model.hasMore && !model.isLoadingMore && model.nextStartIndex == 50, "A failed page must be retried")
        await model.loadMore { term, start in
            expect(term == "q" && start == 50 && model.isLoadingMore)
            return page("b", "c")
        }
        expect(model.results.map(\.id) == ["a", "b", "c"] && model.hasMore && model.loadMoreError == nil)
        // 画面へ戻って task が走り直っても、読んだ続きを捨てない。
        await model.run(query: " q ") { nil }
        expect(starts == [0] && model.results.count == 3 && !model.isSearching)
        await model.loadMore { _, _ in page("a") }
        expect(!model.hasMore, "A page without new items must end paging")

        await model.run(query: "r") { nil }
        await model.loadMore { _, _ in
            model.queryChanged("z")
            return page("late")
        }
        expect(model.results.isEmpty && !model.hasMore && !model.isLoadingMore, "A stale page leaked")
    }
}

private nonisolated func expect(_ condition: @autoclosure () -> Bool, _ message: String = "", line: UInt = #line) {
    if !condition() { fatalError("line \(line): \(message)") }
}
