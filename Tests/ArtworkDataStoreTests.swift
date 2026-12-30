import Foundation

private actor ArtworkServer {
    private(set) var calls = 0
    private(set) var active = 0
    private(set) var peak = 0
    var status = 200
    let bytes: Data

    init(bytes: Data) { self.bytes = bytes }
    func setStatus(_ value: Int) { status = value }

    func fetch(_ request: URLRequest) async throws -> (Data, URLResponse) {
        calls += 1
        active += 1
        peak = max(peak, active)
        defer { active -= 1 }
        try await Task.sleep(for: .milliseconds(30))
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (bytes, response)
    }
}

private actor GatedArtworkServer {
    let bytes: Data
    private(set) var paths: [String] = []
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(bytes: Data) { self.bytes = bytes }

    func fetch(_ request: URLRequest) async throws -> (Data, URLResponse) {
        paths.append(request.url!.path)
        if !isOpen { await withCheckedContinuation { waiting.append($0) } }
        return (bytes, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }

    func open() {
        isOpen = true
        for continuation in waiting { continuation.resume() }
        waiting = []
    }
}

@main
struct ArtworkDataStoreTests {
    static func main() async throws {
        try ArtworkImageDecoderTests.run()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data(
            base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jWZkAAAAASUVORK5CYII=")!
        let request = ArtworkRequest(
            url: URL(string: "https://one.example/Items/a/Images/Primary?maxWidth=144&maxHeight=144&tag=v1")!)
        let sameBucket = ArtworkRequest(
            url: URL(string: "https://one.example/Items/a/Images/Primary?maxWidth=192&maxHeight=192&tag=v1")!)
        expect(request.url == sameBucket.url, "Row sizes must share a network and disk key")
        let enlarged = ArtworkRequest(
            url: URL(string: "https://one.example/Items/a/Images/Primary?maxWidth=1500&maxHeight=1500&tag=v1")!)
        expect(
            request.sourceKey == enlarged.sourceKey && request.url != enlarged.url,
            "Resolution changes must preserve the currently displayed artwork until the replacement arrives")
        let server = ArtworkServer(bytes: bytes)
        let directory = root.appendingPathComponent("shared")
        let cache = ArtworkDataStore(directory: directory, transport: { try await server.fetch($0) })
        let images = await withTaskGroup(of: Result<Data, ArtworkFailure>.self) { group in
            for _ in 0..<10 { group.addTask { await cache.data(for: request) } }
            var found: [Result<Data, ArtworkFailure>] = []
            for await image in group { found.append(image) }
            return found
        }
        expect(images.allSatisfy { (try? $0.get()) == bytes })
        let calls = await server.calls
        expect(calls == 1, "Concurrent consumers downloaded the same artwork repeatedly")

        let recreated = ArtworkDataStore(directory: directory, transport: { try await server.fetch($0) })
        let restored = await recreated.data(for: request)
        expect((try? restored.get()) == bytes)
        let restoredCalls = await server.calls
        expect(restoredCalls == 1, "A new cache instance did not reuse the stored image")

        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        try Data("broken image".utf8).write(to: files[0], options: .atomic)
        let repaired = await recreated.data(for: request)
        expect((try? repaired.get()) == bytes)
        let repairedCalls = await server.calls
        expect(repairedCalls == 2, "A corrupt disk entry was not fetched again")

        let version = ArtworkRequest(
            url: URL(string: "https://one.example/Items/a/Images/Primary?maxWidth=144&maxHeight=144&tag=v2")!)
        let otherServer = ArtworkRequest(
            url: URL(string: "https://two.example/Items/a/Images/Primary?maxWidth=144&maxHeight=144&tag=v1")!)
        _ = await recreated.data(for: version)
        _ = await recreated.data(for: otherServer)
        let separatedCalls = await server.calls
        expect(separatedCalls == 4, "Changed image tags and servers must not share old bytes")

        let retryRequest = ArtworkRequest(url: URL(string: "https://one.example/retry")!)
        await server.setStatus(503)
        let failed = await recreated.data(for: retryRequest)
        expect(failed.failure?.isRetryable == true)
        await server.setStatus(200)
        let retried = await recreated.data(for: retryRequest)
        expect((try? retried.get()) == bytes, "A transient failure poisoned subsequent requests")
        await server.setStatus(404)
        let missing = await recreated.data(for: ArtworkRequest(url: URL(string: "https://one.example/missing")!))
        expect(missing.failure?.isRetryable == false)
        await server.setStatus(200)

        let invalid = ArtworkDataStore(directory: root.appendingPathComponent("invalid")) { request in
            (
                Data("not an image".utf8),
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            )
        }
        let invalidResult = await invalid.data(for: request)
        expect(invalidResult.failure == .invalidImage, "Invalid bytes were accepted as a successful image")

        let small = ArtworkDataStore(directory: root.appendingPathComponent("limited"), byteLimit: bytes.count + 1) {
            try await server.fetch($0)
        }
        _ = await small.data(for: request)
        _ = await small.data(for: version)
        let stored = try FileManager.default.contentsOfDirectory(
            at: root.appendingPathComponent("limited"), includingPropertiesForKeys: [.fileSizeKey])
        let diskBytes = try stored.reduce(0) { $0 + (try $1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
        expect(diskBytes <= bytes.count + 1, "The persistent cache exceeded its configured budget")
        let gate = GatedArtworkServer(bytes: bytes)
        let priorityCache = ArtworkDataStore(directory: root.appendingPathComponent("priority")) {
            try await gate.fetch($0)
        }
        let backgroundRequests = (0..<8).map {
            ArtworkRequest(url: URL(string: "https://one.example/background/\($0)")!)
        }
        let prefetch = Task { await priorityCache.prefetch(backgroundRequests) }
        for _ in 0..<100 {
            if await gate.paths.count == 2 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let initialPaths = await gate.paths
        expect(initialPaths.count == 2, "Prefetch must use at most two requests")
        let visibleRequest = ArtworkRequest(url: URL(string: "https://one.example/visible")!)
        let visible = Task { await priorityCache.data(for: visibleRequest) }
        for _ in 0..<100 {
            if await gate.paths.contains("/visible") { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let beforeRelease = await gate.paths
        expect(
            beforeRelease == ["/background/0", "/background/1", "/visible"]
                || beforeRelease == ["/background/1", "/background/0", "/visible"],
            "A displayed image waited for all prefetch work")
        prefetch.cancel()
        let shared = Task { await priorityCache.data(for: backgroundRequests[0]) }
        await gate.open()
        let sharedResult = await shared.value
        let visibleResult = await visible.value
        await prefetch.value
        expect(
            (try? sharedResult.get()) == bytes && (try? visibleResult.get()) == bytes,
            "Cancelling prefetch destroyed a shared displayed request")
        let finalPaths = await gate.paths
        expect(finalPaths.count == 3, "Cancelled prefetch kept starting offscreen requests")
        try await ArtworkRequestLifecycleTests.run(root: root, bytes: bytes)
        try await verifyAccounting(root: root.appendingPathComponent("accounting"), bytes: bytes)
        await verifyCacheOnly(root: root.appendingPathComponent("cache-only"), bytes: bytes)
        print(
            "ArtworkDataStore: persistence, recovery, bounded prefetch, foreground priority and shared cancellation passed"
        )
    }
}

extension ArtworkDataStoreTests {
    /// 使用量の増分管理が実ファイルと一致し、整列は上限を超えたときだけ走ることを確かめる。
    static func verifyAccounting(root: URL, bytes: Data) async throws {
        let server = ArtworkServer(bytes: bytes)
        let requests = ["a", "b", "c"].map { ArtworkRequest(url: URL(string: "https://one.example/\($0)")!) }
        let size = bytes.count
        func open(_ name: String, limit: Int) -> ArtworkDataStore {
            ArtworkDataStore(directory: root.appendingPathComponent(name), byteLimit: limit) {
                try await server.fetch($0)
            }
        }
        func path(_ name: String, _ request: ArtworkRequest) -> URL {
            root.appendingPathComponent(name).appendingPathComponent(request.storageKey + ".artwork")
        }
        func stored(_ name: String) -> [Bool] {
            requests.map { FileManager.default.fileExists(atPath: path(name, $0).path) }
        }
        func expectState(_ cache: ArtworkDataStore, bytes: Int, sorts: Int, line: UInt = #line) async {
            let trackedBytes = await cache.trackedBytes
            let evictionSorts = await cache.evictionSorts
            expect(trackedBytes == bytes, "tracked \(trackedBytes) != \(bytes)", line: line)
            expect(evictionSorts == sorts, "sorted \(evictionSorts) times, not \(sorts)", line: line)
        }

        let roomy = open("roomy", limit: size * 3)
        for request in requests { _ = await roomy.data(for: request) }
        await expectState(roomy, bytes: size * 3, sorts: 0)

        // 作り直した側は、最初のアクセスで既存ファイルから合計を組み直す。
        let reopened = open("roomy", limit: size * 3)
        _ = await reopened.data(for: requests[0])
        await expectState(reopened, bytes: size * 3, sorts: 0)

        // 壊れた項目は記録した大きさだけ差し引き、取り直した分を一度だけ足す。
        try Data("broken".utf8).write(to: path("roomy", requests[1]), options: .atomic)
        _ = await reopened.data(for: requests[1])
        await expectState(reopened, bytes: size * 3, sorts: 0)
        try Data("broken".utf8).write(to: path("roomy", requests[2]), options: .atomic)
        await server.setStatus(404)
        _ = await reopened.data(for: requests[2])
        await expectState(reopened, bytes: size * 2, sorts: 0)
        await server.setStatus(200)

        let tight = open("tight", limit: size * 2)
        _ = await tight.data(for: requests[0])
        try await Task.sleep(for: .milliseconds(20))
        _ = await tight.data(for: requests[1])
        try await Task.sleep(for: .milliseconds(20))
        _ = await tight.data(for: requests[0])
        await expectState(tight, bytes: size * 2, sorts: 0)
        _ = await tight.data(for: requests[2])
        await expectState(tight, bytes: size * 2, sorts: 1)
        expect(stored("tight") == [true, false, true], "The least recently used entry was not evicted")

        // 上限が縮んだ状態で開き直したら、読み込みの時点で収める。
        let shrunk = open("tight", limit: size)
        _ = await shrunk.data(for: requests[2])
        await expectState(shrunk, bytes: size, sorts: 1)
        expect(stored("tight") == [false, false, true], "Reopening did not trim to the new limit")
    }
}

extension ArtworkDataStoreTests {
    /// 端末だけを探す要求は、保存済みの画像を返し、無ければ一度も通信せずに終える。
    static func verifyCacheOnly(root: URL, bytes: Data) async {
        let server = ArtworkServer(bytes: bytes)
        let url = URL(string: "https://one.example/Items/a/Images/Primary?maxWidth=144&tag=v1")!
        let online = ArtworkRequest(url: url)
        let local = online.restrictedToCache(true)
        expect(online.storageKey == local.storageKey, "Cache-only requests must share the stored image")
        func open() -> ArtworkDataStore {
            ArtworkDataStore(directory: root) { try await server.fetch($0) }
        }
        func expectCalls(_ expected: Int, _ message: String, line: UInt = #line) async {
            let calls = await server.calls
            expect(calls == expected, "\(message) (\(calls) requests)", line: line)
        }

        let cache = open()
        let missed = await cache.data(for: local)
        await expectCalls(0, "A cache-only miss reached the network")
        expect(missed.failure == .notCached, "A cache-only miss must report that nothing is stored")
        await cache.prefetch([local])
        await expectCalls(0, "A cache-only prefetch reached the network")

        let saved = ArtworkRequest(url: url, offlineItemID: "a").restrictedToCache(true)
        await cache.setOfflineArtworkResolver { $0 == "a" ? bytes : nil }
        let offline = await cache.data(for: saved)
        expect((try? offline.get()) == bytes, "Downloaded artwork must be served to cache-only requests")
        await expectCalls(0, "Downloaded artwork still reached the network")
        await cache.setOfflineArtworkResolver(nil)

        _ = await cache.data(for: online)
        await expectCalls(1, "A miss must not block a later online request")
        let memory = await cache.data(for: local)
        let disk = await open().data(for: local)
        expect((try? memory.get()) == bytes && (try? disk.get()) == bytes, "Stored artwork was not reused")
        await expectCalls(1, "Stored artwork was downloaded again")
    }
}

nonisolated extension Result where Failure == ArtworkFailure {
    fileprivate var failure: ArtworkFailure? {
        if case .failure(let failure) = self { return failure }
        return nil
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
