import Foundation
import Synchronization

/// OS に起こされている間に止められても、控えを書けない端末でも、受け取り手のいない受信や保存されない曲を残さないこと。
@main
struct DownloadWakeupDurabilityTests {
    static func main() async {
        await finishesAttachedTracksBeforeCompletion()
        await waitsForLateStagedFiles()
        await prefersStagedFileOverDuplicate()
        await separatesOverlappingWakeups()
        await completesAtDeadline()
        await refusesTransferWithoutDurableJob()
        await refusesFallbackWithoutDurableQuality()
        await rejoinsLiveFallbackAfterRelaunch()
        await claimsStagedFallbackAfterRelaunch()
        await reportsPhasesFromSession()
        print("DownloadWakeupDurability: suspended and cold wakeups, durable hand-off, fallback and phases passed")
    }

    private static var bridge: BackgroundDownloadSessionBridge { .shared }

    /// 完了を返した瞬間の様子も残す。後から確かめると、遅れて済んだ保存を見逃す。
    private final class Completion {
        var count = 0
        var isSaved = false
    }

    private static func wake(_ store: DownloadStore, saving id: String) -> Completion {
        let completion = Completion()
        bridge.onBackgroundSessionEvents = { id in Task { await store.handleBackgroundSessionWakeup(identifier: id) } }
        bridge.register(identifier: bridge.expectedIdentifier) {
            completion.count += 1
            completion.isSaved = store.isDownloaded(trackID: id)
        }
        return completion
    }

    // MARK: - 背景での起動

    /// 止まっていたアプリでは受信に受け取り手が付いたままなので、届いた曲は仮置き場を通らない。
    private static func finishesAttachedTracksBeforeCompletion() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        for id in ["a", "b", "c"] { rig.store.download(track: track(id)) }
        await rig.wait("two start") { rig.transfer.heldIDs == ["a", "b"] }
        rig.probe.hold()
        rig.transfer.holdHandoff("c")

        let completion = wake(rig.store, saving: "a")
        rig.transfer.complete("a")
        bridge.markEventsFinished(identifier: bridge.expectedIdentifier)
        await rig.wait("a is being checked") { rig.probe.isHolding }
        await rig.settle()
        expect(completion.count == 0, "届いた曲を保存する前に止めてよいと知らせた")

        rig.probe.release()
        await rig.wait("a is saved") { rig.store.isDownloaded(trackID: "a") && rig.transfer.ids.contains("c") }
        await rig.settle()
        expect(completion.count == 0, "次の曲を OS に任せる前に止めてよいと知らせた")

        rig.transfer.releaseHandoff("c")
        await rig.wait("completion") { completion.count == 1 }
        // 続いている受信は OS が進めるので、終わるまでは待たない。
        expect(completion.isSaved && rig.transfer.heldIDs == ["b", "c"])
        expect(!rig.store.pendingJobsDirty && rig.diskCatalog()?.pendingJobs.map(\.id) == ["b", "c"])
    }

    private static func waitsForLateStagedFiles() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.queueWithoutStarting(["a"])
        let transfer = FakeTransfer()
        let store = rig.relaunched(transfer)
        let completion = wake(store, saving: "a")
        store.configure(client: DownloadRig.client("user"), settings: rig.settings)
        await rig.wait("the ledger is read") { store.session != nil }
        await rig.settle()
        expect(transfer.calls.isEmpty && transfer.reconciliations.isEmpty, "届き終えたか分かる前に受信を始めた")

        var report = BackgroundTransferReconciliation()
        report.stagedTrackIDs = ["a"]
        transfer.report(report)
        await rig.settle()
        expect(completion.count == 0 && transfer.calls.isEmpty)
        bridge.markEventsFinished(identifier: bridge.expectedIdentifier)
        await rig.wait("a is claimed") { transfer.heldIDs == ["a"] }
        await rig.settle()
        expect(completion.count == 0, "仮置きの曲を保存する前に止めてよいと知らせた")
        transfer.complete("a")
        await rig.wait("completion") { completion.count == 1 }
        expect(completion.isSaved && transfer.ids == ["a"])
    }

    /// 起こされたと知る前に始めた受信は、届いていたファイルが見つかれば止めてそちらを使う。
    private static func prefersStagedFileOverDuplicate() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        rig.store.download(track: track("a"))
        await rig.wait("a starts") { rig.transfer.heldIDs == ["a"] }
        let completion = wake(rig.store, saving: "a")
        var report = BackgroundTransferReconciliation()
        report.stagedTrackIDs = ["a"]
        rig.transfer.report(report)
        bridge.markEventsFinished(identifier: bridge.expectedIdentifier)
        await rig.wait("a restarts") { rig.transfer.ids == ["a", "a"] && rig.transfer.heldIDs == ["a"] }
        expect(rig.store.errorMessage == nil && rig.transfer.peak == 1)
        await rig.finish("a")
        await rig.wait("completion") { completion.count == 1 }
    }

    /// 前の回の保存が済んだ知らせで、後から預かった分まで返さない。
    private static func separatesOverlappingWakeups() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        rig.store.download(track: track("a"))
        await rig.wait("a starts") { rig.transfer.heldIDs == ["a"] }
        rig.probe.hold()
        let first = wake(rig.store, saving: "a")
        rig.transfer.complete("a")
        bridge.markEventsFinished(identifier: bridge.expectedIdentifier)
        await rig.wait("a is being checked") { rig.probe.isHolding }
        let second = wake(rig.store, saving: "a")
        expect(first.count == 1 && second.count == 0)
        rig.probe.release()
        await rig.wait("a is saved") { rig.store.isDownloaded(trackID: "a") }
        await rig.settle()
        expect(second.count == 0, "受信の知らせが揃う前に返した")
        bridge.markEventsFinished(identifier: bridge.expectedIdentifier)
        await rig.wait("completion") { second.count == 1 }
        expect(first.count == 1)
    }

    /// 知らせが来なくても期限には返し、待たせていた曲も始める。
    private static func completesAtDeadline() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.queueWithoutStarting(["a"])
        let transfer = FakeTransfer()
        let store = rig.relaunched(transfer)
        let deadline = bridge.deadline
        defer { bridge.deadline = deadline }
        bridge.deadline = .milliseconds(100)
        let completion = wake(store, saving: "a")
        store.configure(client: DownloadRig.client("user"), settings: rig.settings)
        await rig.wait("deadline") { completion.count == 1 }
        await rig.wait("a starts") { transfer.heldIDs == ["a"] }
        await rig.settle()
        expect(completion.count == 1)
    }

    // MARK: - 控えを書けない端末

    private static func refusesTransferWithoutDurableJob() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        let root = rig.storage.directory(for: rig.account())
        rig.setWritable(false, root)
        for id in ["a", "b", "c"] { rig.store.download(track: track(id)) }
        let failed = DownloadTaskState.failed(message: DownloadError.saveFailed.localizedDescription)
        await rig.wait("all fail") { ["a", "b", "c"].allSatisfy { rig.store.taskState(for: $0) == failed } }
        await rig.settle()
        expect(rig.transfer.calls.isEmpty, "控えを書けないのに受信を始めた")
        expect(rig.store.pendingJobsDirty && rig.store.errorMessage == DownloadError.saveFailed.localizedDescription)
        // まだ書けないうちに画面へ戻っても、同じ失敗を繰り返し知らせない。
        rig.store.errorMessage = nil
        await rig.store.handleForegroundResume()
        await rig.settle()
        expect(rig.transfer.calls.isEmpty && rig.store.errorMessage == nil)
        // 書けないままやり直しても、受信は始めない。
        rig.store.retryDownload(trackID: "a")
        await rig.wait("a fails again") { rig.store.taskState(for: "a") == failed }
        expect(rig.transfer.calls.isEmpty && rig.store.errorMessage != nil)

        rig.setWritable(true, root)
        let file = rig.catalogFile()
        rig.transfer.onStart { id in
            let saved = DownloadRig.catalog(at: file)
            expect(saved?.pendingJobs.contains { $0.id == id } == true, "控えより先に受信を始めた")
        }
        rig.store.retryDownload(trackID: "a")
        await rig.finish("a")
        expect(rig.diskCatalog()?.tracks["a"] != nil && rig.transfer.ids == ["a"])
        // 残りは画面に戻ったときに自動で再開する。利用者が取り消した曲は始めない。
        rig.store.cancelDownload(trackID: "c")
        await rig.store.handleForegroundResume()
        await rig.finish("b")
        await rig.wait("the queue is empty") { rig.diskCatalog()?.pendingJobs.isEmpty == true }
        expect(rig.transfer.ids == ["a", "b"])
    }

    // MARK: - 変換したものへの切り替え

    /// 元のファイルを鳴らせず、変換した方を受け取っている途中で終了した端末を作る。
    /// - Returns: 終了した後も OS が続ける、変換した方の受信。
    private static func quitDuringFallback(_ rig: DownloadRig) async -> FakeTransfer.Call {
        await rig.signIn()
        rig.settings.downloadQuality = .original
        rig.store.download(track: track("a"))
        await rig.wait("the original starts") { rig.transfer.heldIDs == ["a"] }
        let file = rig.catalogFile()
        rig.transfer.onStart { _ in
            let saved = DownloadRig.catalog(at: file)?.pendingJobs.map(\.quality)
            expect(saved == [.high320], "切り替えた音質を控えに残す前に受信を始めた")
        }
        rig.transfer.fail("a", DownloadError.unsupportedFormat)
        await rig.wait("the fallback starts") { rig.transfer.calls.count == 2 && rig.transfer.heldIDs == ["a"] }
        expect(rig.transfer.calls[1].descriptor?.quality == .high320)
        return rig.transfer.calls[1]
    }

    /// 引き継ぎと仮置きの照合は実物に任せる。代役で済ませると、音質が違っても受け取れたことになってしまう。
    private static func sessionClient(_ rig: DownloadRig) -> URLSessionDownloadTransferClient {
        let configuration = URLSessionDownloadTransferClient.sessionConfiguration()
        configuration.protocolClasses = [FallbackStubServer.self]
        return URLSessionDownloadTransferClient(
            configuration: configuration, stagingDirectory: rig.root.appending(path: "staging"))
    }

    /// 受け取り手の登録が無い受信は、OS が前回の起動から続けているものと同じに見える。
    private static func continueInBackground(
        _ call: FakeTransfer.Call, in client: URLSessionDownloadTransferClient, _ rig: DownloadRig
    ) async -> URLSessionDownloadTask {
        FallbackStubServer.reset()
        let task = client.session.downloadTask(with: call.request)
        task.taskDescription = call.descriptor?.taskDescription
        task.resume()
        await rig.wait("the fallback continues") { FallbackStubServer.paths == ["/Audio/a/universal"] }
        return task
    }

    private static func rejoinsLiveFallbackAfterRelaunch() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        let call = await quitDuringFallback(rig)
        let client = sessionClient(rig)
        let live = await continueInBackground(call, in: client, rig)
        let store = rig.relaunched(client)
        store.configure(client: DownloadRig.client("user"), settings: rig.settings)
        await store.waitUntilLoaded()
        await rig.wait("a is handed off") {
            store.jobs["a"]?.attempt.flatMap(store.attempts.phase(of:)) == .transferring
        }
        await rig.settle()
        expect(live.state == .running, "続いている変換した方の受信を止めた")
        FallbackStubServer.release()
        await rig.wait("a is saved") { store.isDownloaded(trackID: "a") }
        expect(FallbackStubServer.paths == ["/Audio/a/universal"], "受信し直した: \(FallbackStubServer.paths)")
        expect(store.tracksByID["a"]?.quality == .high320 && store.errorMessage == nil)
    }

    private static func claimsStagedFallbackAfterRelaunch() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        let call = await quitDuringFallback(rig)
        let staging = BackgroundStagingStore(stagingDirectory: rig.root.appending(path: "staging"))
        let previous = sessionClient(rig)
        _ = await continueInBackground(call, in: previous, rig)
        FallbackStubServer.release()
        let account = rig.account().directoryName
        await rig.wait("a is staged") { staging.stagedTrackIDs(for: account) == ["a"] }

        FallbackStubServer.reset()
        let store = rig.relaunched(sessionClient(rig))
        store.configure(client: DownloadRig.client("user"), settings: rig.settings)
        await rig.wait("a is saved") { store.isDownloaded(trackID: "a") }
        await rig.wait("the queue is empty") { rig.diskCatalog()?.pendingJobs.isEmpty == true }
        expect(FallbackStubServer.paths.isEmpty, "届き終えた曲を受信し直した: \(FallbackStubServer.paths)")
        expect(rig.diskCatalog()?.tracks["a"]?.quality == .high320 && store.errorMessage == nil)
        expect(staging.stagedTrackIDs(for: account).isEmpty, "受け取ったファイルが仮置き場に残った")
    }

    /// 切り替えた音質を書けないまま始めると、次の起動で捨てられる受信になる。
    private static func refusesFallbackWithoutDurableQuality() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        rig.settings.downloadQuality = .original
        rig.store.download(track: track("a"))
        await rig.wait("the original starts") { rig.transfer.heldIDs == ["a"] }
        await rig.wait("the queue is saved") { !rig.store.pendingJobsDirty }
        let root = rig.storage.directory(for: rig.account())
        rig.setWritable(false, root)
        rig.transfer.fail("a", DownloadError.unsupportedFormat)
        let failed = DownloadTaskState.failed(message: DownloadError.saveFailed.localizedDescription)
        await rig.wait("a fails") { rig.store.taskState(for: "a") == failed }
        await rig.settle()
        expect(rig.transfer.calls.count == 1, "切り替えた音質を書けないのに受信を始めた")
        rig.setWritable(true, root)
        await rig.store.handleForegroundResume()
        await rig.wait("a restarts") { rig.transfer.calls.count == 2 && rig.transfer.heldIDs == ["a"] }
        rig.transfer.fail("a", DownloadError.unsupportedFormat)
        await rig.wait("a is converted") { rig.transfer.calls.count == 3 && rig.transfer.heldIDs == ["a"] }
        await rig.finish("a")
        expect(rig.store.tracksByID["a"]?.quality == .high320)
    }

    // MARK: - 実物の受信

    private static func reportsPhasesFromSession() async {
        let root = FileManager.default.temporaryDirectory.appending(path: "wakeup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let configuration = URLSessionDownloadTransferClient.sessionConfiguration()
        configuration.protocolClasses = [PhaseStubServer.self]
        let client = URLSessionDownloadTransferClient(
            configuration: configuration, stagingDirectory: root.appending(path: "staging"))
        let tracker = DownloadAttemptTracker()
        // すぐに終わる受信では知らせの順が入れ替わりうるので、繰り返して確かめる。
        for index in 0..<50 {
            let attempt = UUID()
            tracker.begin(attempt)
            _ = try? await client.download(
                URLRequest(url: URL(string: "https://example.invalid/ok")!), descriptor: nil, resumeData: nil,
                to: root.appending(path: "\(index)"), onPhase: { tracker.advance(attempt, to: $0) },
                onProgress: { _, _ in })
            expect(tracker.phase(of: attempt) == .finalizing, "受け取り終えた曲を受信中と見せた")
            tracker.end(attempt)
        }
        let attempt = UUID()
        tracker.begin(attempt)
        expect(!tracker.isHandedOff)
        let held = Task {
            try await client.download(
                URLRequest(url: URL(string: "https://example.invalid/hang")!), descriptor: nil, resumeData: nil,
                to: root.appending(path: "hang"), onPhase: { tracker.advance(attempt, to: $0) },
                onProgress: { _, _ in })
        }
        await tracker.waitUntilHandedOff()
        expect(tracker.phase(of: attempt) == .transferring)
        held.cancel()
        _ = await held.result
        expect(tracker.phase(of: attempt) == .finalizing)
    }
}

/// サーバーの代役。外部へは通信しない。
private nonisolated final class PhaseStubServer: URLProtocol, @unchecked Sendable {
    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url.lastPathComponent != "hang" else { return }
        let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "audio/flac"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("flac-bytes".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// 元のファイルは鳴らせない形式で返し、変換した方は `release()` まで保留するサーバーの代役。
private nonisolated final class FallbackStubServer: URLProtocol, @unchecked Sendable {
    /// 応答はテストが 1 度だけ返す。それまで誰も触らないので、別のスレッドへ渡してよい。
    private struct Held: @unchecked Sendable { let server: FallbackStubServer }
    private static let state = Mutex<(paths: [String], held: [Held])>(([], []))
    static var paths: [String] { state.withLock { $0.paths } }

    static func reset() { state.withLock { $0 = ([], []) } }

    static func release() {
        let held = state.withLock { state in
            defer { state.held = [] }
            return state.held
        }
        for entry in held { entry.server.respond(type: "audio/mp4") }
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let path = request.url!.path()
        let isOriginal = path.hasSuffix("/Download")
        let entry = Held(server: self)
        Self.state.withLock { state in
            state.paths.append(path)
            if !isOriginal { state.held.append(entry) }
        }
        if isOriginal { respond(type: "audio/x-ms-wma") }
    }

    private func respond(type: String) {
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": type])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("audio".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
