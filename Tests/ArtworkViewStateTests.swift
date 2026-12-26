import Foundation

/// 通信の到着を通知しながら、開くまで応答を止める代役。
private actor HeldArtworkServer {
    let bytes: Data
    private(set) var paths: [String] = []
    private let arrivals: AsyncStream<String>.Continuation
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(bytes: Data, arrivals: AsyncStream<String>.Continuation) {
        self.bytes = bytes
        self.arrivals = arrivals
    }

    func fetch(_ request: URLRequest) async throws -> (Data, URLResponse) {
        paths.append(request.url!.path)
        arrivals.yield(request.url!.path)
        if !isOpen { await withCheckedContinuation { waiting.append($0) } }
        return (bytes, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }

    func open() {
        isOpen = true
        for continuation in waiting { continuation.resume() }
        waiting = []
    }
}

/// 決めた順に状態コードを返す代役。最後の値は使い回す。
private actor StatusArtworkServer {
    let bytes: Data
    private var statuses: [Int]
    private(set) var calls = 0

    init(bytes: Data, statuses: [Int]) {
        self.bytes = bytes
        self.statuses = statuses
    }

    func fetch(_ request: URLRequest) async throws -> (Data, URLResponse) {
        calls += 1
        let status = statuses.count > 1 ? statuses.removeFirst() : statuses[0]
        return (bytes, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

@main
struct ArtworkViewStateTests {
    static func main() async throws {
        // 昇格しない不具合は到着待ちのまま止まるので、期限で失敗にする。
        let watchdog = DispatchWorkItem { expect(false, "Artwork view state tests timed out") }
        DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: watchdog)
        defer { watchdog.cancel() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data(
            base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jWZkAAAAASUVORK5CYII=")!
        keepsImageAcrossResolutionBuckets()
        clearsImageForDifferentArtwork()
        discardsStaleResponses()
        offersRetryAfterRetryableFailure()
        await promotesQueuedPrefetch(root: root, bytes: bytes)
        await retriesTimeoutAndThrottling(root: root, bytes: bytes)
        try await keepsEntriesWhenImageIsTooLarge(root: root, bytes: bytes)
        print("ArtworkViewState: retention, stale responses, retry, promotion, 408/429 and oversize images passed")
    }

    // MARK: - 表示状態

    private static func request(
        _ item: String, pixels: Int = 144, tag: String = "v1", authorization: String? = "Fixture A"
    ) -> ArtworkRequest {
        let url = "https://one.example/Items/\(item)/Images/Primary?maxWidth=\(pixels)&maxHeight=\(pixels)&tag=\(tag)"
        return ArtworkRequest(url: URL(string: url)!, authorization: authorization)
    }

    /// 1 件の取得が成功して絵が出ている状態を作る。
    private static func loaded(_ request: ArtworkRequest, image: String) -> ArtworkViewState<String> {
        var state = ArtworkViewState<String>()
        state.begin(request)
        state.receive(.success(image), for: request, current: request, isCancelled: false)
        return state
    }

    private static func keepsImageAcrossResolutionBuckets() {
        let small = request("a", pixels: 144)
        let large = request("a", pixels: 1500)
        expect(small != large && small.sourceKey == large.sourceKey)
        var state = loaded(small, image: "small")
        state.begin(large)
        expect(state.image == "small", "A resolution change blanked the visible artwork")
        state.receive(.failure(.http(503)), for: large, current: large, isCancelled: false)
        expect(state.image == "small" && state.didFail, "A failed upgrade discarded the smaller image")
        state.begin(large)
        state.receive(.success("large"), for: large, current: large, isCancelled: false)
        expect(state.image == "large" && !state.didFail)
    }

    private static func clearsImageForDifferentArtwork() {
        let original = request("a")
        let changes: [(String, ArtworkRequest?)] = [
            ("another item", request("b")),
            ("a new image tag", request("a", tag: "v2")),
            ("another token", request("a", authorization: "Fixture B")),
            ("signing out", request("a", authorization: nil)),
            ("no request", nil),
        ]
        for (label, next) in changes {
            var state = loaded(original, image: "old")
            state.begin(next)
            expect(state.image == nil, "The old artwork survived \(label)")
            expect(state.imageSource == next?.sourceKey)
        }
        var empty = ArtworkViewState<String>()
        empty.begin(nil)
        expect(empty == ArtworkViewState<String>())
    }

    private static func discardsStaleResponses() {
        let first = request("a")
        let second = request("b")
        var state = ArtworkViewState<String>()
        state.begin(first)
        state.begin(second)
        let pending = state
        state.receive(.success("first"), for: first, current: second, isCancelled: false)
        expect(state == pending, "A response for a previous item was shown")
        state.receive(.failure(.http(503)), for: first, current: second, isCancelled: false)
        expect(state == pending, "A previous failure scheduled a retry for the new item")
        state.receive(.success("cancelled"), for: second, current: second, isCancelled: true)
        expect(state == pending, "A cancelled load changed the view")
        state.receive(.success("signed out"), for: second, current: nil, isCancelled: false)
        expect(state == pending)
        state.receive(.success("second"), for: second, current: second, isCancelled: false)
        expect(state.image == "second")
    }

    private static func offersRetryAfterRetryableFailure() {
        let target = request("a")
        let failures: [(ArtworkFailure, Bool)] = [
            (.http(408), true), (.http(429), true), (.http(500), true),
            (.transport(URLError.notConnectedToInternet.rawValue), true),
            (.http(401), false), (.http(404), false), (.invalidImage, false),
            (.transport(URLError.cancelled.rawValue), false),
        ]
        for (failure, retryable) in failures {
            var state = ArtworkViewState<String>()
            state.begin(target)
            state.retryIfNeeded()
            expect(state.retryGeneration == 0, "A load still in flight was restarted")
            state.receive(.failure(failure), for: target, current: target, isCancelled: false)
            expect(state.didFail == retryable, "Wrong retry eligibility for \(failure)")
            state.retryIfNeeded()
            expect(state.retryGeneration == (retryable ? 1 : 0), "Wrong foreground retry for \(failure)")
            // 再表示では同じ要求で取り直し、前回の失敗は持ち越さない。
            state.begin(target)
            expect(!state.didFail && state.imageSource == target.sourceKey)
            state.retryIfNeeded()
            expect(state.retryGeneration == (retryable ? 1 : 0), "Reappearing kept the old failure")
            state.receive(.success("recovered"), for: target, current: target, isCancelled: false)
            expect(state.image == "recovered" && !state.didFail)
        }
    }

    // MARK: - ArtworkDataStore

    private static func promotesQueuedPrefetch(root: URL, bytes: Data) async {
        let (arrivals, arrived) = AsyncStream.makeStream(of: String.self)
        let (queued, didQueue) = AsyncStream.makeStream(of: Void.self)
        let server = HeldArtworkServer(bytes: bytes, arrivals: arrived)
        let cache = ArtworkDataStore(
            directory: root.appendingPathComponent("promotion"),
            transport: { try await server.fetch($0) }, onWaiting: { didQueue.yield() })
        let blockers = (0..<2).map { ArtworkRequest(url: URL(string: "https://one.example/blocker/\($0)")!) }
        let pending = (0..<2).map { ArtworkRequest(url: URL(string: "https://one.example/queued/\($0)")!) }
        var arrivalIterator = arrivals.makeAsyncIterator()
        var queueIterator = queued.makeAsyncIterator()

        let first = Task { await cache.prefetch(blockers) }
        for _ in blockers { _ = await arrivalIterator.next() }
        let second = Task { await cache.prefetch(pending) }
        for _ in pending { _ = await queueIterator.next() }

        // 後ろに並んだ方を表示し、順番待ちを追い越すことを確かめる。
        let visible = Task { await cache.data(for: pending[1]) }
        let promoted = await arrivalIterator.next()
        expect(promoted == "/queued/1", "A displayed prefetch key stayed in the prefetch queue")
        let started = await server.paths
        expect(started.count == 3, "Promotion also released other prefetch work")

        await server.open()
        let result = await visible.value
        await first.value
        await second.value
        expect((try? result.get()) == bytes)
        let paths = await server.paths
        expect(paths.count == 4 && Set(paths).count == 4, "Promotion started a duplicate download: \(paths)")
    }

    private static func retriesTimeoutAndThrottling(root: URL, bytes: Data) async {
        let cases: [(statuses: [Int], calls: Int, failure: ArtworkFailure?)] = [
            ([408, 200], 2, nil),
            ([429, 200], 2, nil),
            ([408, 429, 200], 3, nil),
            ([408], 3, .http(408)),
            ([429], 3, .http(429)),
            ([400], 1, .http(400)),
        ]
        // 再試行の間隔は実装が持つので、独立した条件は並行に走らせて待ち時間を重ねる。
        await withTaskGroup(of: Void.self) { group in
            for (index, item) in cases.enumerated() {
                group.addTask {
                    let server = StatusArtworkServer(bytes: bytes, statuses: item.statuses)
                    let cache = ArtworkDataStore(directory: root.appendingPathComponent("status-\(index)")) {
                        try await server.fetch($0)
                    }
                    let request = ArtworkRequest(url: URL(string: "https://one.example/status")!)
                    let result = await cache.data(for: request)
                    let calls = await server.calls
                    expect(calls == item.calls, "\(item.statuses) used \(calls) attempts")
                    switch result {
                    case .success(let data): expect(item.failure == nil && data == bytes)
                    case .failure(let failure): expect(failure == item.failure, "\(item.statuses): \(failure)")
                    }
                    let tracked = await cache.trackedBytes
                    expect(tracked == (item.failure == nil ? bytes.count : 0), "An error response was cached")
                }
            }
        }
    }

    private static func keepsEntriesWhenImageIsTooLarge(root: URL, bytes: Data) async throws {
        // PNG の後ろへ詰め物を足し、画像として読めるまま上限だけを超えさせる。
        let large = bytes + Data(count: bytes.count * 4)
        let directory = root.appendingPathComponent("oversize")
        let server = StatusArtworkServer(bytes: bytes, statuses: [200])
        let oversized = StatusArtworkServer(bytes: large, statuses: [200])
        let cache = ArtworkDataStore(directory: directory, byteLimit: bytes.count * 2) { request in
            if request.url!.path == "/large" { return try await oversized.fetch(request) }
            return try await server.fetch(request)
        }
        let kept = ["a", "b"].map { ArtworkRequest(url: URL(string: "https://one.example/\($0)")!) }
        for request in kept { _ = await cache.data(for: request) }
        let huge = ArtworkRequest(url: URL(string: "https://one.example/large")!)
        for _ in 0..<2 {
            let result = await cache.data(for: huge)
            expect((try? result.get()) == large, "An oversize image must still be displayable")
        }
        let largeCalls = await oversized.calls
        expect(largeCalls == 2, "An oversize image was cached")
        let tracked = await cache.trackedBytes
        let sorts = await cache.evictionSorts
        expect(tracked == bytes.count * 2 && sorts == 0, "An oversize image disturbed the cache accounting")
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        expect(Set(files) == Set(kept.map { $0.storageKey + ".artwork" }), "Existing entries were evicted")
        for request in kept { _ = await cache.data(for: request) }
        let calls = await server.calls
        expect(calls == 2, "A preserved entry was downloaded again")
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
