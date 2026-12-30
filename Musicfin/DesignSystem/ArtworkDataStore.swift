import Foundation
import ImageIO

/// HTTP キャッシュの保存判断へ依存せず、検証できた画像だけを容量制限付きで保持する。
actor ArtworkDataStore {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    nonisolated enum Priority: Sendable { case visible, prefetch }

    static let shared = ArtworkDataStore(
        directory: URL.cachesDirectory.appendingPathComponent("MusicfinArtwork", isDirectory: true))

    private let directory: URL
    private var byteLimit: Int
    private let transport: Transport
    /// 枠が空かず待ち行列に残った要求ごとに呼ばれる。待ちに入った後の取り消しを、時間待ちなしで検証するために使う。
    private let onWaiting: (@Sendable () -> Void)?
    private var inFlight: [String: Flight] = [:]
    private var activeFlights: Set<UUID> = []
    private var active = 0
    private var activePrefetch = 0
    private var waiting: [Waiter] = []
    private var entries: [String: Entry]?
    /// 保存のたびに全件を足し直さないよう、`entries` と一緒に増減させる。
    private(set) var trackedBytes = 0
    /// 追い出しのために全件を整列した回数。上限内の保存で走らないことを検証するために公開する。
    private(set) var evictionSorts = 0
    /// 全消去した回数。消す前に始まった取得が、後から前の利用者の画像を書き戻すのを防ぐ。
    private var clearGeneration = 0
    /// ダウンロード済みの画像の引き当て。キャッシュを消した後や圏外でも、保存した曲の画像を出すために使う。
    private var offlineArtworkResolver: (@Sendable (String) -> Data?)?

    private nonisolated struct Entry {
        let bytes: Int
        var touched: Date
    }
    private nonisolated struct Waiter {
        let key: String
        let flightID: UUID
        var priority: Priority
        let continuation: CheckedContinuation<Priority?, Never>
    }

    private nonisolated struct Flight {
        let id: UUID
        let task: Task<Result<Data, ArtworkFailure>, Never>
        var priority: Priority
        var consumers: [UUID: Consumer]
    }

    /// 枠解放より actor への取消通知が遅れても、未着手の要求を開始しないため同期して印を付ける。
    private nonisolated final class Consumer: @unchecked Sendable {
        let id = UUID()
        private let lock = NSLock()
        private var cancelled = false

        var isCancelled: Bool { lock.withLock { cancelled } }
        func cancel() { lock.withLock { cancelled = true } }
    }

    init(
        directory: URL,
        byteLimit: Int = 512 * 1024 * 1024,
        transport: @escaping Transport = ArtworkDataStore.fetch,
        onWaiting: (@Sendable () -> Void)? = nil
    ) {
        self.directory = directory
        self.byteLimit = max(0, byteLimit)
        self.transport = transport
        self.onWaiting = onWaiting
    }

    func data(for request: ArtworkRequest, priority: Priority = .visible) async -> Result<Data, ArtworkFailure> {
        guard !Task.isCancelled else { return .failure(.transport(URLError.cancelled.rawValue)) }
        let key = request.storageKey
        if let bytes = read(key: key) { return .success(bytes) }
        // 端末にある画像をキャッシュへ写すと二重に場所を取るので、そのまま返す。
        if let itemID = request.offlineItemID, let bytes = offlineArtworkResolver?(itemID), Self.isImage(bytes) {
            return .success(bytes)
        }
        // 共有中の取得にも加わらずに返す。通信の完了を待たせると、圏外では時間切れまで結果が出ない。
        guard !request.cacheOnly else { return .failure(.notCached) }
        let consumer = Consumer()
        let flight: Flight
        if var existing = inFlight[key] {
            existing.consumers[consumer.id] = consumer
            if priority == .visible { existing.priority = .visible }
            inFlight[key] = existing
            flight = existing
            // 表示された画像は、先読みの待ち行列に残さず表示用の枠へ昇格させる。
            if priority == .visible, let index = waiting.firstIndex(where: { $0.flightID == existing.id }) {
                waiting[index].priority = .visible
                drain()
            }
        } else {
            let id = UUID()
            let generation = clearGeneration
            // 開始済みの共有通信は、セルの消失で別の表示まで失敗させないよう独立させる。
            let task = Task(priority: priority == .visible ? .userInitiated : .utility) {
                await download(request, key: key, flightID: id, priority: priority, generation: generation)
            }
            flight = Flight(id: id, task: task, priority: priority, consumers: [consumer.id: consumer])
            inFlight[key] = flight
        }
        let result = await withTaskCancellationHandler {
            await flight.task.value
        } onCancel: {
            consumer.cancel()
            Task { await self.cancelConsumer(key: key, flightID: flight.id, consumerID: consumer.id) }
        }
        if inFlight[key]?.id == flight.id { inFlight[key] = nil }
        return result
    }

    private func cancelConsumer(key: String, flightID: UUID, consumerID: UUID) {
        guard var flight = inFlight[key], flight.id == flightID else { return }
        flight.consumers[consumerID] = nil
        inFlight[key] = flight
        guard !activeFlights.contains(flightID), !hasConsumers(key: key, flightID: flightID) else { return }
        inFlight[key] = nil
        flight.task.cancel()
        if let index = waiting.firstIndex(where: { $0.flightID == flightID }) {
            waiting.remove(at: index).continuation.resume(returning: nil)
        }
        drain()
    }

    private func hasConsumers(key: String, flightID: UUID) -> Bool {
        guard let flight = inFlight[key], flight.id == flightID else { return false }
        return flight.consumers.values.contains { !$0.isCancelled }
    }

    /// 待ち手も 2 件までに絞り、一覧変更時は未着手分を捨てる。共有中の通信は取り消さない。
    func prefetch(_ requests: [ArtworkRequest]) async {
        var seen: Set<String> = []
        let unique = requests.filter { seen.insert($0.storageKey).inserted }
        await withTaskGroup(of: Void.self) { group in
            var next = 0
            func enqueue() {
                guard next < unique.count, !Task.isCancelled else { return }
                let request = unique[next]
                next += 1
                group.addTask { _ = await self.data(for: request, priority: .prefetch) }
            }
            enqueue()
            enqueue()
            while await group.next() != nil { enqueue() }
        }
    }

    /// 保存済みの画像をすべて消す。ログアウトした利用者のライブラリを端末に残さないために使う。
    ///
    /// ファイル名は認証と URL のハッシュで、どの利用者のものかは後から見分けられない。同時に使うアカウントは
    /// 1 つだけで、過去のトークンで保存した画像も二度と読まれないため、範囲を絞らずに消す。
    func clearAll() {
        clearGeneration += 1
        // 外で増減したファイルも残さず消すため、覚えている一覧に頼らず読み直す。
        entries = nil
        loadIndex()
        for key in Array((entries ?? [:]).keys) { removeEntry(key) }
    }

    private func download(
        _ request: ArtworkRequest, key: String, flightID: UUID, priority: Priority, generation: Int
    ) async -> Result<Data, ArtworkFailure> {
        guard let acquired = await acquire(key: key, flightID: flightID, priority: priority) else {
            return .failure(.transport(URLError.cancelled.rawValue))
        }
        defer {
            active -= 1
            activeFlights.remove(flightID)
            if acquired == .prefetch { activePrefetch -= 1 }
            drain()
        }
        for attempt in 0..<3 {
            let result = await fetchOnce(request)
            switch result {
            case .success(let data):
                if generation == clearGeneration { write(data, key: key) }
                return result
            case .failure(let failure):
                // 画像と背景の待ち手へ同じ回復結果を返す。恒久エラーは繰り返さない。
                guard failure.isRetryable, attempt < 2 else { return result }
                do { try await Task.sleep(for: .milliseconds(attempt == 0 ? 500 : 1500)) } catch {
                    return .failure(.transport(URLError.cancelled.rawValue))
                }
            }
        }
        return .failure(.transport(URLError.unknown.rawValue))
    }

    private func fetchOnce(_ request: ArtworkRequest) async -> Result<Data, ArtworkFailure> {
        do {
            let (data, response) = try await transport(request.urlRequest)
            guard let response = response as? HTTPURLResponse else {
                return .failure(.transport(URLError.badServerResponse.rawValue))
            }
            guard (200..<300).contains(response.statusCode) else { return .failure(.http(response.statusCode)) }
            guard Self.isImage(data) else { return .failure(.invalidImage) }
            return .success(data)
        } catch {
            return .failure(.transport((error as NSError).code))
        }
    }

    private func acquire(key: String, flightID: UUID, priority: Priority) async -> Priority? {
        guard !Task.isCancelled, hasConsumers(key: key, flightID: flightID) else {
            if inFlight[key]?.id == flightID { inFlight[key] = nil }
            return nil
        }
        return await withCheckedContinuation { continuation in
            waiting.append(
                Waiter(
                    key: key, flightID: flightID, priority: inFlight[key]?.priority ?? priority,
                    continuation: continuation))
            drain()
            if waiting.contains(where: { $0.flightID == flightID }) { onWaiting?() }
        }
    }

    private func drain() {
        // 取消ハンドラの actor 呼び出しを待たず、枠を渡す直前にも利用者を確かめる。
        for index in waiting.indices.reversed() {
            let waiter = waiting[index]
            if !hasConsumers(key: waiter.key, flightID: waiter.flightID) {
                discard(waiting.remove(at: index))
            }
        }
        while active < 4 {
            let next =
                waiting.firstIndex { $0.priority == .visible }
                ?? (activePrefetch < 2 ? waiting.firstIndex { $0.priority == .prefetch } : nil)
            guard let next else { return }
            let waiter = waiting.remove(at: next)
            guard hasConsumers(key: waiter.key, flightID: waiter.flightID) else {
                discard(waiter)
                continue
            }
            active += 1
            activeFlights.insert(waiter.flightID)
            if waiter.priority == .prefetch { activePrefetch += 1 }
            waiter.continuation.resume(returning: waiter.priority)
        }
    }

    private func discard(_ waiter: Waiter) {
        if let flight = inFlight[waiter.key], flight.id == waiter.flightID {
            flight.task.cancel()
            inFlight[waiter.key] = nil
        }
        waiter.continuation.resume(returning: nil)
    }

    private func loadIndex() {
        guard entries == nil else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var found: [String: Entry] = [:]
        let files =
            (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])) ?? []
        for file in files where file.pathExtension == "artwork" {
            guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else {
                continue
            }
            found[file.deletingPathExtension().lastPathComponent] = Entry(
                bytes: values.fileSize ?? 0, touched: values.contentModificationDate ?? .distantPast)
        }
        entries = found
        // 前回の起動や外部の変更とのずれは、読み直したこの時点で解消する。
        trackedBytes = found.values.reduce(0) { $0 + $1.bytes }
        trim()
    }

    /// 合計がずれないよう、項目の追加・置換・削除はここを通す。
    private func setEntry(_ entry: Entry?, for key: String) {
        trackedBytes += (entry?.bytes ?? 0) - (entries?[key]?.bytes ?? 0)
        entries?[key] = entry
    }

    private func file(for key: String) -> URL { directory.appendingPathComponent(key + ".artwork") }

    private func read(key: String) -> Data? {
        loadIndex()
        guard entries?[key] != nil else { return nil }
        let path = file(for: key)
        guard let bytes = try? Data(contentsOf: path, options: .mappedIfSafe), Self.isImage(bytes) else {
            setEntry(nil, for: key)
            try? FileManager.default.removeItem(at: path)
            return nil
        }
        let now = Date()
        entries?[key]?.touched = now
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: path.path)
        return bytes
    }

    private func write(_ data: Data, key: String) {
        loadIndex()
        guard data.count <= byteLimit else { return }
        do {
            try data.write(to: file(for: key), options: .atomic)
            setEntry(Entry(bytes: data.count, touched: Date()), for: key)
            trim()
        } catch {
            // 保存できなくても今回の表示は成功させ、次の要求で取得し直せるようにする。
        }
    }

    private func trim() {
        guard trackedBytes > byteLimit, let entries else { return }
        evictionSorts += 1
        for (key, _) in entries.sorted(by: { $0.value.touched < $1.value.touched }) {
            guard trackedBytes > byteLimit else { break }
            removeEntry(key)
        }
    }

    /// 消せなかったファイルを忘れると、使用量の表示が実際より小さくなり、上限も守れなくなる。
    private func removeEntry(_ key: String) {
        let path = file(for: key)
        try? FileManager.default.removeItem(at: path)
        if !FileManager.default.fileExists(atPath: path.path) { setEntry(nil, for: key) }
    }

    private nonisolated static func isImage(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            CGImageSourceGetCount(source) > 0
        else { return false }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) != nil
    }

    private nonisolated static let session: URLSession = {
        // ディスクは上の保存先だけが持ち、URLCache と同じ画像を二重に保存しない。
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    private nonisolated static func fetch(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }
}

// MARK: - 容量の管理

extension ArtworkDataStore {
    func setByteLimit(_ newLimit: Int) {
        byteLimit = max(0, newLimit)
        loadIndex()
        // 読み込み済みなら `loadIndex()` は何もしないので、縮めた分をここで収める。
        trim()
    }

    /// 実際のファイルから数え直す。システムが容量不足で消した分は、覚えている合計に現れない。
    func recalculateDiskBytes() -> Int64 {
        entries = nil
        loadIndex()
        return Int64(trackedBytes)
    }

    func setOfflineArtworkResolver(_ resolver: (@Sendable (String) -> Data?)?) {
        offlineArtworkResolver = resolver
    }
}
