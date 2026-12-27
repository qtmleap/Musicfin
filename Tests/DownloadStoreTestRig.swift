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
        let resumeData: Data?
        let destination: URL
        let onProgress: @Sendable (Int64, Int64) -> Void
    }

    private struct State {
        var calls: [Call] = []
        var held: [String: CheckedContinuation<DownloadTransferResult, any Error>] = [:]
        var active = 0
        var peak = 0
    }

    private let state = Mutex(State())
    var calls: [Call] { state.withLock { $0.calls } }
    var ids: [String] { calls.map(\.id) }
    var peak: Int { state.withLock { $0.peak } }
    var heldIDs: Set<String> { state.withLock { Set($0.held.keys) } }

    func download(
        _ request: URLRequest, resumeData: Data?, to destination: URL,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> DownloadTransferResult {
        // `/Audio/<ID>/universal` と `/Items/<ID>/Download` のどちらも、ID は後ろから 2 番目にある。
        let id = request.url!.pathComponents.dropLast().last!
        defer { state.withLock { $0.active -= 1 } }
        state.withLock {
            $0.calls.append(
                Call(
                    id: id, request: request, resumeData: resumeData, destination: destination, onProgress: onProgress))
            $0.active += 1
            $0.peak = max($0.peak, $0.active)
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                state.withLock { $0.held[id] = continuation }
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

    func fail(_ id: String, _ error: any Error) {
        state.withLock { $0.held.removeValue(forKey: id) }?.resume(throwing: error)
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
        state.withLock { $0.held.removeValue(forKey: id) }?
            .resume(returning: DownloadTransferResult(byteCount: 5, fileExtension: "m4a"))
    }
}

/// 歌詞と画像の代役。通信はしない。
nonisolated struct ExtrasTransport: JellyfinTransport {
    func data(for request: URLRequest, isReport: Bool) async throws -> (Data, URLResponse) {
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
    let settings: PlaybackSettings
    let storage: DownloadDiskStorage
    let store: DownloadStore
    private let suite = "musicfin.download-store.\(UUID().uuidString)"

    init() {
        settings = PlaybackSettings(defaults: UserDefaults(suiteName: suite)!)
        storage = DownloadDiskStorage(
            baseDirectory: root.appending(path: "support"), temporaryDirectory: root.appending(path: "temp"))
        store = DownloadStore(storage: storage, transfer: transfer)
    }

    func signIn(_ user: String = "user", token: String = "token") async {
        store.configure(client: Self.client(user, token: token), settings: settings)
        await store.waitUntilLoaded()
    }

    static func client(_ user: String, token: String = "token") -> JellyfinClient {
        JellyfinClient(
            serverURL: URL(string: "https://example.com")!, deviceID: "device", accessToken: token, userID: user,
            transport: ExtrasTransport())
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
