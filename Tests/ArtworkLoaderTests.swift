import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// 開けるまで取得を止め、同時要求が同じ取得を待つ状態を作る。
private actor Gate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func pass() async {
        if !isOpen { await withCheckedContinuation { waiting.append($0) } }
    }

    func open() {
        isOpen = true
        for continuation in waiting { continuation.resume() }
        waiting = []
    }
}

/// 復号と相乗りの通知は同期的に呼ばれるので、actor ではなくロックで数える。
private nonisolated final class Tally: @unchecked Sendable {
    private let lock = NSLock()
    private var total = 0
    private var waiting: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []

    var count: Int { lock.withLock { total } }

    func record() {
        let ready = lock.withLock {
            total += 1
            let ready = waiting.filter { $0.target <= total }
            waiting.removeAll { $0.target <= total }
            return ready
        }
        for waiter in ready { waiter.continuation.resume() }
    }

    func wait(for target: Int) async {
        await withCheckedContinuation { continuation in
            let reached = lock.withLock {
                if total >= target { return true }
                waiting.append((target, continuation))
                return false
            }
            if reached { continuation.resume() }
        }
    }
}

private actor FakeStore {
    private(set) var requests: [ArtworkRequest] = []
    private let respond: @Sendable (ArtworkRequest, Int) -> Result<Data, ArtworkFailure>

    init(respond: @escaping @Sendable (ArtworkRequest, Int) -> Result<Data, ArtworkFailure>) {
        self.respond = respond
    }

    func fetch(_ request: ArtworkRequest) -> Result<Data, ArtworkFailure> {
        requests.append(request)
        return respond(request, requests.count)
    }
}

/// 実物のキャッシュや通信へ触れないローダーと、その呼び出し回数。
private struct Harness {
    let store: FakeStore
    let loader: ArtworkLoader
    let gate = Gate()
    let decodes = Tally()
    /// 取得の開始と相乗りの両方を数える。相乗りが壊れても全員分に達するので、ハングせず回数の検査で落ちる。
    let arrivals = Tally()
    let storeClears = Tally()

    init(respond: @escaping @Sendable (ArtworkRequest, Int) -> Result<Data, ArtworkFailure>) {
        let store = FakeStore(respond: respond)
        let gate = gate
        let decodes = decodes
        let arrivals = arrivals
        let storeClears = storeClears
        self.store = store
        loader = ArtworkLoader(
            fetch: { request in
                let result = await store.fetch(request)
                arrivals.record()
                await gate.pass()
                return result
            },
            decode: { data in
                decodes.record()
                return ArtworkImageDecoder.decode(data)
            },
            clearStore: { storeClears.record() },
            onJoin: { arrivals.record() })
    }

    var fetchCount: Int {
        get async { await store.requests.count }
    }

    /// 全員が取得か相乗りに到達してから応答する。
    func loadTogether(_ requests: [ArtworkRequest]) async -> [Result<UIImage, ArtworkFailure>] {
        let target = arrivals.count + requests.count
        let tasks = requests.map { request in Task { await loader.image(for: request) } }
        await arrivals.wait(for: target)
        await gate.open()
        var results: [Result<UIImage, ArtworkFailure>] = []
        for task in tasks { results.append(await task.value) }
        return results
    }
}

@main
struct ArtworkLoaderTests {
    private static let url = URL(string: "https://one.example/Items/a/Images/Primary?maxWidth=144&tag=v1")!

    static func main() async {
        // 合図が来ない退行はハングになるので、見張りで失敗にする。
        let watchdog = Task.detached {
            try await Task.sleep(for: .seconds(30))
            fatalError("ArtworkLoader tests timed out")
        }
        defer { watchdog.cancel() }

        await coalescesConcurrentRequests()
        await recoversFromFailures()
        await sharesFailureWithoutCachingIt()
        await isolatesAuthorizationScopes()
        await forgetsEverythingWhenCleared()
        await keepsLateLoadsOutOfTheClearedCache()
        await keepsCacheOnlyLoadsApart()
        print("ArtworkLoader: coalescing, memory cache, recovery and authorization isolation passed")
    }

    private static func coalescesConcurrentRequests() async {
        let bytes = png(width: 1)
        let harness = Harness { _, _ in .success(bytes) }
        let request = ArtworkRequest(url: url, authorization: "Bearer a")
        let images = await harness.loadTogether(Array(repeating: request, count: 20)).map { try? $0.get() }
        expect(images.count == 20 && images.allSatisfy { $0?.cgImage?.width == 1 }, "Every caller needs the image")
        expect(images.allSatisfy { $0 === images[0] }, "Callers must receive one decoded image")
        var fetches = await harness.fetchCount
        expect(fetches == 1, "Concurrent callers fetched \(fetches) times")
        expect(harness.decodes.count == 1, "Concurrent callers decoded \(harness.decodes.count) times")
        expect(harness.arrivals.count == 20, "19 callers must join the first fetch")

        let cached = try? await harness.loader.image(for: request).get()
        fetches = await harness.fetchCount
        expect(cached != nil && cached === images[0], "Memory cache must return the decoded image")
        expect(fetches == 1 && harness.decodes.count == 1, "Cache hit reached fetch or decode")
    }

    private static func recoversFromFailures() async {
        let valid = png(width: 1)
        let harness = Harness { _, attempt in
            switch attempt {
            case 1: .failure(.http(503))
            case 2: .success(Data("not an image".utf8))
            default: .success(valid)
            }
        }
        await harness.gate.open()
        let request = ArtworkRequest(url: url)

        let transient = await harness.loader.image(for: request)
        expect(failure(transient) == .http(503) && harness.decodes.count == 0)
        let corrupt = await harness.loader.image(for: request)
        expect(failure(corrupt) == .invalidImage, "Undecodable bytes must be reported as invalid")
        let recovered = try? await harness.loader.image(for: request).get()
        expect(recovered?.cgImage?.width == 1, "A later request must recover")
        let cached = try? await harness.loader.image(for: request).get()
        let fetches = await harness.fetchCount
        expect(cached === recovered && fetches == 3 && harness.decodes.count == 2, "Failures poisoned the cache")
    }

    private static func sharesFailureWithoutCachingIt() async {
        let valid = png(width: 1)
        let harness = Harness { _, attempt in
            attempt == 1 ? .failure(.transport(URLError.timedOut.rawValue)) : .success(valid)
        }
        let request = ArtworkRequest(url: url)
        let results = await harness.loadTogether(Array(repeating: request, count: 20))
        expect(results.count == 20 && results.allSatisfy { failure($0) == .transport(URLError.timedOut.rawValue) })
        var fetches = await harness.fetchCount
        expect(fetches == 1, "Waiters must share the failure instead of fetching again")

        let retried = await harness.loader.image(for: url)
        fetches = await harness.fetchCount
        expect(retried != nil && fetches == 2, "A finished failure must not stay in flight")
    }

    /// 同じ URL でも認証が違えば、取得もキャッシュも共有しない。幅の違いで渡った画像を見分ける。
    private static func isolatesAuthorizationScopes() async {
        let images = [png(width: 1), png(width: 2), png(width: 3)]
        let harness = Harness { request, _ in
            switch request.authorization {
            case nil: .success(images[0])
            case "Bearer a": .success(images[1])
            default: .success(images[2])
            }
        }
        let requests = [nil, "Bearer a", "Bearer b"].map { ArtworkRequest(url: url, authorization: $0) }
        let first = await harness.loadTogether(requests).map { try? $0.get() }
        expect(first.map { $0?.cgImage?.width } == [1, 2, 3], "An image crossed authorization scopes")
        var fetches = await harness.fetchCount
        expect(fetches == 3 && harness.decodes.count == 3, "Scopes must not share an in-flight fetch")

        for (index, request) in requests.enumerated() {
            let cached = try? await harness.loader.image(for: request).get()
            expect(cached != nil && cached === first[index], "Scope \(index) lost its own cached image")
        }
        // URL だけの呼び出しは匿名の範囲を使う。
        let anonymous = await harness.loader.image(for: url)
        fetches = await harness.fetchCount
        expect(anonymous === first[0] && fetches == 3)
    }

    /// ログアウト後に、復号済みの画像も取得中だった画像も残らない。
    private static func forgetsEverythingWhenCleared() async {
        let images = [png(width: 1), png(width: 2), png(width: 3)]
        let harness = Harness { _, attempt in .success(images[attempt - 1]) }
        let request = ArtworkRequest(url: url, authorization: "Bearer a")
        let pending = Task { await harness.loader.image(for: request) }
        await harness.arrivals.wait(for: 1)
        await harness.loader.clearAll()
        expect(harness.storeClears.count == 1, "The disk cache must be cleared with the memory cache")

        // 消去の前に始まった取得へ相乗りすると、前の利用者の画像を受け取ってしまう。
        let next = Task { await harness.loader.image(for: request) }
        await harness.arrivals.wait(for: 2)
        await harness.gate.open()
        _ = await pending.value
        let current = try? await next.value.get()
        expect(current?.cgImage?.width == 2, "A request after clearing joined the old load")
        let cached = try? await harness.loader.image(for: request).get()
        expect(cached != nil && cached === current, "The old load replaced the new image")

        await harness.loader.clearAll()
        let reloaded = try? await harness.loader.image(for: request).get()
        expect(reloaded?.cgImage?.width == 3, "A cleared image must be fetched again")
    }

    /// 消去の後に終わった取得を保存すると、ログアウトした利用者の画像がメモリに戻る。
    private static func keepsLateLoadsOutOfTheClearedCache() async {
        let images = [png(width: 1), png(width: 2)]
        let harness = Harness { _, attempt in .success(images[attempt - 1]) }
        let request = ArtworkRequest(url: url, authorization: "Bearer a")
        let pending = Task { await harness.loader.image(for: request) }
        await harness.arrivals.wait(for: 1)
        await harness.loader.clearAll()
        await harness.gate.open()
        let late = try? await pending.value.get()
        expect(late?.cgImage?.width == 1, "The waiting view must still receive its image")
        let next = try? await harness.loader.image(for: request).get()
        expect(next?.cgImage?.width == 2, "A load finished after clearing must not be cached")
    }

    /// 端末だけの要求の「無し」が、同時に走る通信する要求へ渡らないことを確かめる。
    private static func keepsCacheOnlyLoadsApart() async {
        let valid = png(width: 1)
        let harness = Harness { request, _ in request.cacheOnly ? .failure(.notCached) : .success(valid) }
        let online = ArtworkRequest(url: url)
        let local = online.restrictedToCache(true)
        let results = await harness.loadTogether([local, online])
        expect(failure(results[0]) == .notCached, "A cache-only load joined a network load")
        expect((try? results[1].get()) != nil, "A network load received the cache-only miss")
        var fetches = await harness.fetchCount
        expect(fetches == 2, "Cache-only and network loads must not share a flight")

        // 復号済みの画像は通信せずに渡せるので、端末だけの要求でも使う。
        let cached = try? await harness.loader.image(for: local).get()
        fetches = await harness.fetchCount
        expect(cached != nil && fetches == 2, "A cache-only load must reuse the decoded image")
    }

    private static func failure(_ result: Result<UIImage, ArtworkFailure>) -> ArtworkFailure? {
        if case .failure(let failure) = result { return failure }
        return nil
    }

    private static func png(width: Int) -> Data {
        let context = CGContext(
            data: nil, width: width, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        expect(CGImageDestinationFinalize(destination), "Could not build the PNG fixture")
        return data as Data
    }
}

private nonisolated func expect(_ condition: @autoclosure () -> Bool, _ message: String = "", line: UInt = #line) {
    if !condition() { fatalError("line \(line): \(message)") }
}
