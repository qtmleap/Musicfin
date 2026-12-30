import Foundation
import Synchronization

private nonisolated func expect(_ condition: @autoclosure () -> Bool, _ message: String = "", line: UInt = #line) {
    guard !condition() else { return }
    FileHandle.standardError.write(Data("DownloadBackgroundAndAudioTests failed at line \(line): \(message)\n".utf8))
    exit(1)
}

/// サーバーの代役。応答を保留でき、前回の起動から続いている受信を作れる。
private nonisolated final class StubServer: URLProtocol, @unchecked Sendable {
    static let started = Mutex<[String]>([])
    /// 応答はテストが 1 度だけ返す。それまで誰も触らないので、別のスレッドへ渡してよい。
    private struct Held: @unchecked Sendable { let server: StubServer }
    private static let held = Mutex<[Held]>([])

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let path = request.url!.lastPathComponent
        let held = Held(server: self)
        if path.hasPrefix("held") { Self.held.withLock { $0.append(held) } } else { respond() }
        Self.started.withLock { $0.append(path) }
    }

    static func release() {
        while let next = held.withLock({ $0.popLast() }) { next.server.respond() }
    }

    private func respond() {
        let url = request.url!
        let status = Int(url.lastPathComponent) ?? 200
        let response = HTTPURLResponse(
            url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "audio/flac"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("flac-bytes".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private nonisolated func descriptor(
    _ track: String, account: String = "acct", quality: DownloadQuality = .high320, cellular: Bool = false,
    credential: String = "tag"
) -> BackgroundTaskDescriptor {
    BackgroundTaskDescriptor(
        accountDirectoryName: account, trackID: track, quality: quality, allowsCellular: cellular, attemptID: UUID(),
        credentialTag: credential)
}

private nonisolated func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

@main
struct DownloadBackgroundAndAudioTests {
    static let root = FileManager.default.temporaryDirectory.appending(path: "background-\(UUID().uuidString)")

    static func main() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        configuresBackgroundSession()
        await bridgesCompletion()
        try stagesCrashSafely()
        try await adoptsOrphans()
        try await separatesLocalCancels()
        try await verifiesRealAudio()
        try await keepsPendingJobs()
        try await ordersContainerWrites()
        try await accountsForOrphans()
        print("DownloadBackgroundAndAudio: session, bridge, staging, orphans, audio, pending jobs, accounting passed")
    }

    private static func configuresBackgroundSession() {
        let configuration = URLSessionDownloadTransferClient.backgroundSessionConfiguration()
        expect(configuration.identifier == "jp.qleap.musicfin.downloads.background")
        expect(!configuration.isDiscretionary && configuration.sessionSendsLaunchEvents)
        expect(configuration.urlCache == nil && configuration.timeoutIntervalForResource == 6 * 60 * 60)
    }

    private static func bridgesCompletion() async {
        let bridge = BackgroundDownloadSessionBridge()
        let known = bridge.expectedIdentifier
        var calls = 0
        bridge.register(identifier: "unknown") { calls += 1 }
        expect(calls == 1, "知らないセッションを待たせた")
        bridge.register(identifier: known) { calls += 1 }
        bridge.markEventsFinished(identifier: known)
        expect(calls == 1, "保存が終わる前に返した")
        bridge.markStoreSettled(identifier: known)
        expect(calls == 2)
        bridge.markEventsFinished(identifier: known)
        bridge.register(identifier: known) { calls += 1 }
        expect(calls == 2, "前回の保存の印で返した")
        bridge.markStoreSettled(identifier: known)
        expect(calls == 3, "預かる前に届いた通知を忘れた")
        bridge.deadline = .milliseconds(20)
        await withCheckedContinuation { continuation in
            bridge.register(identifier: known) {
                calls += 1
                continuation.resume()
            }
        }
        bridge.markEventsFinished(identifier: known)
        bridge.markStoreSettled(identifier: known)
        expect(calls == 4, "期限の後に二度返した")
    }

    private static func stagesCrashSafely() throws {
        let store = BackgroundStagingStore(stagingDirectory: root.appending(path: "staging-files"))
        let result = DownloadTransferResult(byteCount: 5, fileExtension: "flac")
        func stage(_ descriptor: BackgroundTaskDescriptor) throws -> URL {
            let source = root.appending(path: UUID().uuidString)
            try Data("audio".utf8).write(to: source)
            let entry = try store.stage(location: source, descriptor: descriptor, result: result)
            return store.stagingDirectory.appending(path: entry.audioFilename)
        }
        let audio = try stage(descriptor("../a"))
        let sidecar = audio.appendingPathExtension("meta")
        expect(exists(audio) && exists(sidecar) && !audio.lastPathComponent.contains(".."))
        let values = try URL(fileURLWithPath: store.stagingDirectory.path)
            .resourceValues(forKeys: [.isExcludedFromBackupKey])
        expect(values.isExcludedFromBackup == true, "仮置き場がバックアップの対象になっている")
        expect(store.findMatching(for: descriptor("../a", cellular: true, credential: "new")) != nil)
        expect(store.findMatching(for: descriptor("../a", quality: .original)) == nil)
        // 控えを書いた直後に終了した状態。
        try FileManager.default.removeItem(at: audio)
        expect(store.stagedTrackIDs(for: "acct").isEmpty && !exists(sidecar), "音声の無い控えが残った")
        // 移せなければ、先に書いた控えも残さない。
        let missing = root.appending(path: "missing")
        let failed = try? store.stage(location: missing, descriptor: descriptor("b"), result: result)
        let left = try FileManager.default.contentsOfDirectory(atPath: store.stagingDirectory.path)
        expect(failed == nil && left.isEmpty, "失敗した仮置きの残骸: \(left)")

        for account in ["acct", "other"] { _ = try stage(descriptor("c", account: account)) }
        store.purgeAccount("acct")
        expect(store.stagedTrackIDs(for: "acct").isEmpty && store.stagedTrackIDs(for: "other") == ["c"])
    }

    // MARK: - 前回の起動から残った受信

    private static func transferClient(_ name: String) -> URLSessionDownloadTransferClient {
        let configuration = URLSessionDownloadTransferClient.sessionConfiguration()
        configuration.protocolClasses = [StubServer.self]
        return URLSessionDownloadTransferClient(
            configuration: configuration, stagingDirectory: root.appending(path: name))
    }

    private static func request(_ path: String) -> URLRequest {
        URLRequest(url: URL(string: "https://example.invalid/\(path)")!)
    }

    /// 受け取り手の登録が無い受信は、OS が前回の起動から続けているものと同じに見える。
    @discardableResult
    private static func startOrphan(
        _ path: String, _ descriptor: BackgroundTaskDescriptor, in client: URLSessionDownloadTransferClient
    ) -> URLSessionDownloadTask {
        let task = client.session.downloadTask(with: request(path))
        task.taskDescription = descriptor.taskDescription
        task.resume()
        return task
    }

    private static func reconcile(_ client: URLSessionDownloadTransferClient) async -> BackgroundTransferReconciliation
    {
        await client.reconcilePendingTransfers(for: "acct", allowsCellular: false, credentialTag: "tag")
    }

    private static func download(
        _ path: String, _ descriptor: BackgroundTaskDescriptor, to destination: URL,
        with client: URLSessionDownloadTransferClient
    ) async throws -> DownloadTransferResult {
        try await client.download(request(path), descriptor: descriptor, resumeData: nil, to: destination) { _, _ in }
    }

    private static func wait(_ message: String, line: UInt = #line, until condition: () async -> Bool) async {
        for _ in 0..<2000 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(2))
        }
        expect(false, "timed out: \(message)", line: line)
    }

    private static func adoptsOrphans() async throws {
        let client = transferClient("orphans")
        for (path, expected) in [("500", DownloadError.http(status: 500)), ("401", .http(status: 401))] {
            startOrphan(path, descriptor(path), in: client)
            var failures: [BackgroundFailedTransfer] = []
            await wait(path) {
                failures = await reconcile(client).failures
                return !failures.isEmpty
            }
            expect(failures.map { $0.descriptor.trackID } == [path])
            expect(failures[0].error as? DownloadError == expected, "HTTP の失敗の理由を失った")
            let repeated = await reconcile(client).failures
            expect(repeated.isEmpty, "同じ失敗を二度知らせた")
        }
        // 届き終えたファイルは、通信せずに受け取る。
        startOrphan("ok", descriptor("staged"), in: client)
        await wait("staged") { await reconcile(client).stagedTrackIDs == ["staged"] }
        let claimed = root.appending(path: "temp/claimed.part")
        let result = try await download("duplicate", descriptor("staged", credential: "new"), to: claimed, with: client)
        expect(result == DownloadTransferResult(byteCount: 10, fileExtension: "flac"))
        expect((try? Data(contentsOf: claimed)) == Data("flac-bytes".utf8))
        let remaining = await reconcile(client).stagedTrackIDs
        expect(remaining.isEmpty, "受け取ったファイルが仮置き場に残った")
        // 続いている受信には、始め直さずに合流する。
        startOrphan("held-live", descriptor("live"), in: client)
        await wait("live") { StubServer.started.withLock { $0.contains("held-live") } }
        await wait("live is reported") { await reconcile(client).liveTrackIDs == ["live"] }
        let target = root.appending(path: "temp/live.part")
        let joined = Task { try await download("duplicate", descriptor("live"), to: target, with: client) }
        // 合流する前に届いても仮置きから受け取るので、どちらの順でも通信は増えない。
        try await Task.sleep(for: .milliseconds(50))
        StubServer.release()
        _ = try await joined.value
        expect(exists(target) && !StubServer.started.withLock { $0.contains("duplicate") }, "同じ曲を二重に受け取った")
    }

    private static func separatesLocalCancels() async throws {
        let client = transferClient("cancels")
        // 許していない回線と古い資格情報の受信は止め、失敗とは知らせない。
        let cellular = startOrphan("held-1", descriptor("cellular", cellular: true), in: client)
        let stale = startOrphan("held-2", descriptor("stale", credential: "old"), in: client)
        var result = await reconcile(client)
        expect(result.liveTrackIDs.isEmpty)
        await wait("cancelled") { cellular.state == .completed && stale.state == .completed }
        // 音質を変えた曲は、古い受信を止めて始め直す。
        let old = startOrphan("held-3", descriptor("changed", quality: .original), in: client)
        let target = root.appending(path: "temp/changed.part")
        _ = try await download("ok", descriptor("changed"), to: target, with: client)
        await wait("superseded") { old.state == .completed }
        // 利用者を消すと、待っている側も受信も仮置きも残さない。
        startOrphan("ok", descriptor("kept"), in: client)
        await wait("kept") { await reconcile(client).stagedTrackIDs == ["kept"] }
        let abandoned = root.appending(path: "temp/waiting.part")
        let waiting = Task { try await download("held-4", descriptor("waiting"), to: abandoned, with: client) }
        await wait("held-4") { StubServer.started.withLock { $0.contains("held-4") } }
        await client.cancelAndPurgeAccount(accountDirectoryName: "acct")
        let outcome = await waiting.result
        if case .failure(let error) = outcome { expect(error is CancellationError) } else { expect(false) }
        // 取り消しの通知は後から届くので、受信がすべて片付くまで待ってから確かめる。
        await wait("drained") { await client.session.allTasks.isEmpty }
        try await Task.sleep(for: .milliseconds(50))
        result = await reconcile(client)
        expect(result.stagedTrackIDs.isEmpty && result.liveTrackIDs.isEmpty)
        expect(result.failures.isEmpty, "こちらから止めた受信を失敗と知らせた: \(result.failures)")
    }
}

// MARK: - 音声の検証と保存

extension DownloadBackgroundAndAudioTests {
    /// 44.1 kHz・16 bit・モノラルの WAV。見出しに書く長さと、実際に入れる音声の長さを別々に決められる。
    private static func wave(declared: Int, actual: Int) -> Data {
        func bytes<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        let size = UInt32(declared * 44_100 * 2)
        var data = Data("RIFF".utf8) + bytes(36 + size) + Data("WAVEfmt ".utf8) + bytes(UInt32(16))
        data += bytes(UInt16(1)) + bytes(UInt16(1)) + bytes(UInt32(44_100)) + bytes(UInt32(88_200))
        data += bytes(UInt16(2)) + bytes(UInt16(16)) + Data("data".utf8) + bytes(size)
        for sample in 0..<(actual * 44_100) { data += bytes(Int16(truncatingIfNeeded: (sample % 100) * 200)) }
        return data
    }

    private static func verifiesRealAudio() async throws {
        let storage = try storage("audio")
        let links = Mutex<[URL]>([])
        let probe = AVAssetAudioDurationProbe { fileExtension in
            let link = storage.reserveTemporaryFile(fileExtension: fileExtension)
            links.withLock { $0.append(link) }
            return link
        } releaseLink: {
            storage.releaseTemporaryFile($0)
        }
        func verify(_ data: Data, expected: TimeInterval?, with probe: AVAssetAudioDurationProbe) async throws -> Bool {
            let file = root.appending(path: "\(UUID().uuidString).part")
            try data.write(to: file)
            let actual = try await probe.verifyAudio(at: file, fileExtension: "wav", expectedDuration: expected)
            expect(exists(file), "調べたファイルを消した")
            return AudioDurationValidator.isAcceptable(actual: actual, expected: expected)
        }
        let intact = wave(declared: 10, actual: 10)
        for (data, expected, isAcceptable) in [
            (intact, 10, true), (intact, nil, true), (intact, 30, false), (wave(declared: 10, actual: 3), 10, false),
            (Data("not audio".utf8), nil, false), (Data("not audio".utf8), 10, false),
        ] as [(Data, TimeInterval?, Bool)] {
            for probe in [probe, AVAssetAudioDurationProbe()] {
                let result = try await verify(data, expected: expected, with: probe)
                expect(result == isAcceptable, "\(data.count) bytes, expected \(String(describing: expected))")
            }
        }
        let strays = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix("probe-") }
        expect(strays.isEmpty)
        expect(links.withLock { $0.count == 6 && !$0.contains(where: exists) }, "調べるための別名が残った")
        let link = storage.reserveTemporaryFile(fileExtension: "wav")
        try intact.write(to: link)
        await storage.removeTemporaryFiles()
        expect(link.pathExtension == "wav" && exists(link), "調べている途中のファイルを消した")
        storage.releaseTemporaryFile(link)
        expect(AudioDurationValidator.isAcceptable(actual: 96, expected: 100))
        expect(!AudioDurationValidator.isAcceptable(actual: 94, expected: 100))
        expect(!AudioDurationValidator.isAcceptable(actual: .nan, expected: nil))
    }

    private static let account = DownloadAccountKey(serverURL: URL(string: "https://example.com")!, userID: "user")

    private static func storage(_ name: String) throws -> DownloadDiskStorage {
        let temporary = root.appending(path: "\(name)-temp")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        return DownloadDiskStorage(baseDirectory: root.appending(path: name), temporaryDirectory: temporary)
    }

    private static func pending(_ id: String, order: Int) -> PendingDownloadJob {
        PendingDownloadJob(
            item: MediaItem(id: id, name: id, type: .audio), quality: .high320, status: .paused, progress: 0.5,
            isAwaitingNetwork: false, enqueuedOrder: order)
    }

    private static func container(_ name: String, _ trackIDs: [String]) -> DownloadedContainer {
        DownloadedContainer(
            item: MediaItem(id: "album", name: name, type: .musicAlbum), trackIDs: trackIDs,
            downloadedAt: Date(timeIntervalSince1970: 0))
    }

    private static func payload(
        _ id: String, containers: [VersionedContainer] = [], in storage: DownloadDiskStorage
    ) throws -> DownloadPayload {
        let file = storage.reserveTemporaryFile()
        try Data("audio".utf8).write(to: file)
        return DownloadPayload(
            item: MediaItem(id: id, name: id, type: .audio), quality: .high320, audioFile: file,
            transfer: DownloadTransferResult(byteCount: 5, fileExtension: "m4a"), containersToPersist: containers)
    }

    private static func keepsPendingJobs() async throws {
        let storage = try storage("pending")
        let session = try await storage.open(account).session
        try await storage.saveContainer(container("album", ["a", "b"]), session: session)
        try await storage.savePendingJobs([pending("b", order: 2), pending("a", order: 1)], session: session)
        let reopened = try await Self.storage("pending").open(account).catalog
        expect(reopened.pendingJobs == [pending("a", order: 1), pending("b", order: 2)], "頼まれた順に戻らない")
        expect(reopened.containers["album"] != nil, "これから届くアルバムを捨てた")
        let named = VersionedContainer(container: container("renamed", ["a", "b"]), version: 5)
        _ = try await storage.commit(payload("a", containers: [named], in: storage), session: session)
        try await storage.savePendingJobs([pending("a", order: 1), pending("b", order: 2)], session: session)
        let committed = try await Self.storage("pending").open(account).catalog
        expect(committed.pendingJobs.map(\.id) == ["b"] && committed.tracks["a"] != nil, "保存済みの曲が待ちに戻った")
        expect(committed.containers["album"]?.item.name == "renamed", "曲と同時に控えを書いていない")
        try await storage.remove(trackIDs: ["b"], containerIDs: [], session: session)
        let removed = await storage.catalog(for: session)
        expect(removed?.pendingJobs.isEmpty == true, "取り消した曲が待ちに残った")
    }

    private static func ordersContainerWrites() async throws {
        let storage = try storage("versions")
        let session = try await storage.open(account).session
        func name() async -> String? { await storage.catalog(for: session)?.containers["album"]?.item.name }
        try await storage.saveContainer(container("new", ["a"]), version: 3, session: session)
        try await storage.saveContainer(container("old", ["a"]), version: 2, session: session)
        let stale = VersionedContainer(container: container("old", ["a"]), version: 2)
        _ = try await storage.commit(payload("a", containers: [stale], in: storage), session: session)
        var current = await name()
        expect(current == "new", "古い控えで上書きした")
        try await storage.remove(
            trackIDs: [], containerIDs: ["album"], containerVersions: ["album": 4], session: session)
        try await storage.saveContainer(container("new", ["a"]), version: 3, session: session)
        current = await name()
        expect(current == nil, "消したアルバムが復活した")
    }

    private static func accountsForOrphans() async throws {
        let storage = try storage("accounting")
        let first = try await storage.open(account)
        var total = await storage.mediaByteCount(for: account)
        expect(total == 0 && first.orphanedBytes == 0 && !first.hasUnreadableCatalog, "空のアカウントが 0 にならない")
        _ = try await storage.commit(payload("a", in: storage), session: first.session)
        let healthy = await storage.storageAccounting(for: first.session)
        expect(healthy?.orphanedBytes == 0 && healthy?.hasUnreadableCatalog == false)
        let directory = storage.directory(for: account)
        try Data("broken".utf8).write(to: directory.appending(path: "catalog.json"))
        let opened = try await storage.open(account)
        expect(opened.hasUnreadableCatalog && opened.orphanedBytes == 11, "\(opened.orphanedBytes)")
        total = await storage.mediaByteCount(for: account)
        let stale = await storage.storageAccounting(for: first.session)
        expect(total == 11 && stale == nil)
        let audio = directory.appending(path: "audio")
        // 中身も親も書き換えられないフォルダは、移すことも消すこともできない。
        let locked = [audio, directory, directory.deletingLastPathComponent()]
        func allow(_ mode: Int, _ urls: [URL]) throws {
            for url in urls { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path) }
        }
        try allow(0o500, locked)
        var didThrow = false
        do { try await storage.eraseChecked(account) } catch { didThrow = true }
        try allow(0o700, locked.reversed())
        expect(didThrow && exists(audio.appending(path: "a.m4a")), "消せなかったことを隠した")
        try await storage.eraseChecked(account)
        expect(!exists(directory))
    }
}
