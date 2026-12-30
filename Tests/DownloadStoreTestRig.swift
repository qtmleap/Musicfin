import Foundation
import Synchronization

nonisolated func expect(_ condition: @autoclosure () -> Bool, _ message: String = "", line: UInt = #line) {
    guard !condition() else { return }
    FileHandle.standardError.write(Data("DownloadStoreTests failed at line \(line): \(message)\n".utf8))
    exit(1)
}

/// 受信の代役。完了・失敗の時機をテストが決め、前後関係を時間待ちなしで作る。
nonisolated final class FakeTransfer: DownloadTransferClient {
    struct Call: Sendable {
        let id: String
        let request: URLRequest
        let descriptor: BackgroundTaskDescriptor?
        let resumeData: Data?
        let destination: URL
        let onProgress: @Sendable (Int64, Int64) -> Void
    }

    private struct Held {
        let onPhase: @Sendable (DownloadAttemptPhase) -> Void
        let continuation: CheckedContinuation<DownloadTransferResult, any Error>
    }

    private struct State {
        var calls: [Call] = []
        var held: [String: Held] = [:]
        /// 呼ばれても、受信を始め終えたとは知らせない曲。
        var heldHandoffs: Set<String> = []
        var active = 0
        var peak = 0
        var reports: [BackgroundTransferReconciliation] = []
        var reconciliations: [Reconciliation] = []
        var purgedAccounts: [String] = []
        var purgeGate: CheckedContinuation<Void, Never>?
        var holdsPurge = false
        var onStart: (@Sendable (String) -> Void)?
    }

    struct Reconciliation: Sendable, Equatable {
        let account: String
        let allowsCellular: Bool
        let credentialTag: String
    }

    private let state = Mutex(State())
    var calls: [Call] { state.withLock { $0.calls } }
    var ids: [String] { calls.map(\.id) }
    var peak: Int { state.withLock { $0.peak } }
    var heldIDs: Set<String> { state.withLock { Set($0.held.keys) } }

    var reconciliations: [Reconciliation] { state.withLock { $0.reconciliations } }
    var purgedAccounts: [String] { state.withLock { $0.purgedAccounts } }

    /// 受信が始まる瞬間に呼ぶ。始まった後で確かめると、遅れて済んだ書き込みを見逃す。
    func onStart(_ action: @escaping @Sendable (String) -> Void) { state.withLock { $0.onStart = action } }

    /// 次の突き合わせで 1 度だけ返す、前回の起動の結果。
    func report(_ report: BackgroundTransferReconciliation) { state.withLock { $0.reports.append(report) } }

    func reconcilePendingTransfers(
        for accountDirectoryName: String, allowsCellular: Bool, credentialTag: String
    ) async -> BackgroundTransferReconciliation {
        state.withLock {
            $0.reconciliations.append(
                Reconciliation(
                    account: accountDirectoryName, allowsCellular: allowsCellular, credentialTag: credentialTag))
            return $0.reports.isEmpty ? BackgroundTransferReconciliation() : $0.reports.removeFirst()
        }
    }

    /// 呼ばれてから受信を始め終えるまでの間を作る。
    func holdHandoff(_ id: String) { state.withLock { _ = $0.heldHandoffs.insert(id) } }

    func releaseHandoff(_ id: String) {
        state.withLock { state in
            state.heldHandoffs.remove(id)
            return state.held[id]
        }?.onPhase(.transferring)
    }

    /// 消している途中の行き違いを作るため、次の消去を `releasePurge()` まで止める。
    func holdPurge() { state.withLock { $0.holdsPurge = true } }

    func releasePurge() {
        state.withLock { state in
            defer { (state.holdsPurge, state.purgeGate) = (false, nil) }
            return state.purgeGate
        }?.resume()
    }

    func cancelAndPurgeAccount(accountDirectoryName: String) async {
        await withCheckedContinuation { continuation in
            let isHeld = state.withLock { state in
                state.purgedAccounts.append(accountDirectoryName)
                if state.holdsPurge { state.purgeGate = continuation }
                return state.holdsPurge
            }
            if !isHeld { continuation.resume() }
        }
    }

    func download(
        _ request: URLRequest, resumeData: Data?, to destination: URL,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> DownloadTransferResult {
        try await download(
            request, descriptor: nil, resumeData: resumeData, to: destination, onProgress: onProgress)
    }

    func download(
        _ request: URLRequest, descriptor: BackgroundTaskDescriptor?, resumeData: Data?, to destination: URL,
        onPhase: @escaping @Sendable (DownloadAttemptPhase) -> Void,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> DownloadTransferResult {
        // `/Audio/<ID>/universal` と `/Items/<ID>/Download` のどちらも、ID は後ろから 2 番目にある。
        let id = request.url!.pathComponents.dropLast().last!
        defer { state.withLock { $0.active -= 1 } }
        state.withLock {
            $0.calls.append(
                Call(
                    id: id, request: request, descriptor: descriptor, resumeData: resumeData,
                    destination: destination, onProgress: onProgress))
            $0.active += 1
            $0.peak = max($0.peak, $0.active)
        }
        state.withLock { $0.onStart }?(id)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let isHandoffHeld = state.withLock { state in
                    state.held[id] = Held(onPhase: onPhase, continuation: continuation)
                    return state.heldHandoffs.contains(id)
                }
                if !isHandoffHeld { onPhase(.transferring) }
                if Task.isCancelled { self.fail(id, CancellationError()) }
            }
        } onCancel: {
            self.fail(id, CancellationError())
        }
    }

    func pause(destination: URL) {
        guard let id = calls.last(where: { $0.destination == destination })?.id else { return }
        fail(id, DownloadTransferInterruption(underlying: URLError(.cancelled), resumeData: Data("resume-\(id)".utf8)))
    }

    func fail(_ id: String, _ error: any Error) { finish(id, with: .failure(error)) }

    /// 実物と同じく、待っている側を動かすより先に段階を知らせる。
    private func finish(_ id: String, with result: Result<DownloadTransferResult, any Error>) {
        guard let held = state.withLock({ $0.held.removeValue(forKey: id) }) else { return }
        held.onPhase(.finalizing)
        held.continuation.resume(with: result)
    }

    func complete(_ id: String) {
        let destination = calls.last { $0.id == id }!.destination
        do {
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("audio".utf8).write(to: destination)
        } catch {
            expect(false, "cannot write \(id): \(error)")
        }
        finish(id, with: .success(DownloadTransferResult(byteCount: 5, fileExtension: "m4a")))
    }
}

/// 保存前の検査の代役。中身の無いファイルを、決めた長さの曲として扱う。
nonisolated final class FakeDurationProbe: AudioDurationProbing {
    private struct Gate {
        var isClosed = false
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private let duration = Mutex<TimeInterval?>(nil)
    private let gate = Mutex(Gate())
    var isHolding: Bool { gate.withLock { !$0.waiting.isEmpty } }

    /// 受け取り終えてから保存するまでの間を作るため、次の検査を `release()` まで止める。
    func hold() { gate.withLock { $0.isClosed = true } }

    func release() {
        let waiting = gate.withLock { gate in
            defer { gate = Gate() }
            return gate.waiting
        }
        for continuation in waiting { continuation.resume() }
    }

    /// nil なら、曲の情報どおりの長さと答える。
    func setDuration(_ value: TimeInterval?) { duration.withLock { $0 = value } }

    func verifyAudio(
        at fileURL: URL, fileExtension: String, expectedDuration: TimeInterval?
    ) async throws -> TimeInterval? {
        await withCheckedContinuation { continuation in
            let isClosed = gate.withLock { gate in
                if gate.isClosed { gate.waiting.append(continuation) }
                return gate.isClosed
            }
            if !isClosed { continuation.resume() }
        }
        return duration.withLock { $0 } ?? expectedDuration ?? 100
    }
}

nonisolated final class RequestLog: Sendable {
    private let state = Mutex<[URLRequest]>([])
    var requests: [URLRequest] { state.withLock { $0 } }
    func append(_ request: URLRequest) { state.withLock { $0.append(request) } }
    func images(of itemID: String) -> [URLRequest] {
        requests.filter { $0.url!.path().hasSuffix("/Items/\(itemID)/Images/Primary") }
    }
}

/// 歌詞と画像の代役。通信はしない。
nonisolated struct ExtrasTransport: JellyfinTransport {
    var log = RequestLog()

    func data(for request: URLRequest, isReport: Bool) async throws -> (Data, URLResponse) {
        log.append(request)
        let isLyrics = request.url!.lastPathComponent == "Lyrics"
        let body = isLyrics ? #"{"Lyrics":[{"Start":0,"Text":"la"}]}"# : "image"
        return (
            Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        )
    }

    func playlistLines(
        for request: URLRequest, acceptingMIMETypes: Set<String>
    ) async throws -> (lines: [String], response: HTTPURLResponse)? { nil }
}

@MainActor
final class DownloadRig {
    let root = FileManager.default.temporaryDirectory.appending(path: "download-store-\(UUID().uuidString)")
    let transfer = FakeTransfer()
    let probe = FakeDurationProbe()
    /// 画像と歌詞の要求。
    let extras = RequestLog()
    let settings: PlaybackSettings
    let storage: DownloadDiskStorage
    let store: DownloadStore
    private let suite = "musicfin.download-store.\(UUID().uuidString)"

    init() {
        settings = PlaybackSettings(defaults: UserDefaults(suiteName: suite)!)
        storage = DownloadDiskStorage(
            baseDirectory: root.appending(path: "support"), temporaryDirectory: root.appending(path: "temp"))
        store = DownloadStore(storage: storage, transfer: transfer, durationProbe: probe)
    }

    /// 同じ保存先を使う、起動し直した直後のストア。
    func relaunched(_ transfer: any DownloadTransferClient) -> DownloadStore {
        DownloadStore(storage: storage, transfer: transfer, durationProbe: probe)
    }

    func signIn(_ user: String = "user", token: String = "token") async {
        store.configure(client: Self.client(user, token: token, log: extras), settings: settings)
        await store.waitUntilLoaded()
    }

    static func client(_ user: String, token: String = "token", log: RequestLog = RequestLog()) -> JellyfinClient {
        JellyfinClient(
            serverURL: URL(string: "https://example.com")!, deviceID: "device", accessToken: token, userID: user,
            transport: ExtrasTransport(log: log))
    }

    func tearDown() {
        try? FileManager.default.removeItem(at: root)
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    /// 画面の状態が変わるまで待つ。届かなければ、止まったままにせず失敗させる。
    func wait(_ message: String, line: UInt = #line, until condition: () -> Bool) async {
        for _ in 0..<2000 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(2))
        }
        expect(false, "timed out: \(message)", line: line)
    }

    /// 起きないはずのことを確かめる前に、積まれた処理を流し切る。
    func settle() async {
        for _ in 0..<20 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(20))
    }

    func finish(_ id: String) async {
        await wait("\(id) starts") { transfer.heldIDs.contains(id) }
        transfer.complete(id)
        await wait("\(id) is saved") { store.isDownloaded(trackID: id) }
    }
}

nonisolated func track(_ id: String, album: String = "album") -> MediaItem {
    var item = MediaItem(id: id, name: id, type: .audio)
    item.albumId = album
    item.runTimeTicks = TimeInterval(100).ticks
    return item
}

nonisolated let album = MediaItem(id: "album", name: "album", type: .musicAlbum)

// MARK: - 終了や切り替えをまたぐ検証

extension DownloadRig {
    var illustratedAlbum: MediaItem {
        var item = MediaItem(id: "illustrated", name: "illustrated", type: .musicAlbum)
        item.imageTags = ImageTags(primary: "tag")
        return item
    }

    func account(_ user: String = "user") -> DownloadAccountKey {
        DownloadAccountKey(serverURL: URL(string: "https://example.com")!, userID: user)
    }

    func catalogFile(_ user: String = "user") -> URL {
        storage.directory(for: account(user)).appending(path: "catalog.json")
    }

    func diskCatalog(_ user: String = "user") -> DownloadCatalog? { Self.catalog(at: catalogFile(user)) }

    nonisolated static func catalog(at file: URL) -> DownloadCatalog? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(DownloadCatalog.self, from: $0) }
    }

    func setWritable(_ isWritable: Bool, _ folder: URL) {
        let permissions: [FileAttributeKey: Any] = [.posixPermissions: isWritable ? 0o755 : 0o555]
        do {
            try FileManager.default.setAttributes(permissions, ofItemAtPath: folder.path)
        } catch {
            expect(false, "cannot change \(folder.lastPathComponent): \(error)")
        }
    }

    /// 頼まれた直後に終了した端末を作る。
    func queueWithoutStarting(_ ids: [String]) async {
        store.setCellularState(true)
        await signIn()
        for id in ids { store.download(track: track(id)) }
        await wait("the queue is saved") { diskCatalog()?.pendingJobs.map(\.id) == ids }
    }

    func failure(
        _ id: String, _ error: any Error, resumeData: Data? = nil, token: String = "token"
    ) -> BackgroundFailedTransfer {
        BackgroundFailedTransfer(
            descriptor: BackgroundTaskDescriptor(
                accountDirectoryName: account().directoryName, trackID: id, quality: .high320, allowsCellular: false,
                attemptID: UUID(), credentialTag: Self.client("user", token: token).downloadCredentialTag),
            error: error, resumeData: resumeData)
    }
}
