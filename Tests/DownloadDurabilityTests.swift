import Foundation

/// 終了・切り替え・失効・回線の変化をまたいでも、頼まれた曲を失わず、許していない通信もしないこと。
@main
struct DownloadDurabilityTests {
    static func main() async {
        await restoresQueueAfterRelaunch()
        await flushesQueueBeforeSwitching()
        await waitsForRenewedCredentials()
        await adoptsInterruptedTransfers()
        await reportsOrphanFailures()
        await rejectsTruncatedAudio()
        await recoversUnreadableLedger()
        await keepsNextAccountWhileRemoving()
        await acceptsRequestsWhileRemoving()
        await reportsFailedRemoval()
        await recountsOrphansAfterCommit()
        await retriesUnsavedContainers()
        await blocksExpensiveNetworks()
        await restartsCellularTransfers()
        await settlesStagedTracksBeforeCompletion()
        print("DownloadDurability: relaunch, credentials, integrity, removal and network policy passed")
    }

    // MARK: - 再起動と切り替え

    private static func restoresQueueAfterRelaunch() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        let file = rig.catalogFile()
        rig.transfer.onStart { id in
            let saved = DownloadRig.catalog(at: file)
            expect(saved?.pendingJobs.contains { $0.id == id } == true, "控えより先に受信を始めた")
            expect(saved?.containers["album"]?.trackIDs == ["a", "b", "c", "d"], "アルバムより先に受信を始めた")
        }
        rig.store.download(container: album, tracks: ["a", "b", "c", "d"].map { track($0) })
        rig.store.pauseDownload(trackID: "c")
        await rig.wait("two start") { rig.transfer.heldIDs.count == 2 }
        await rig.wait("all are saved") { rig.diskCatalog()?.pendingJobs.count == 4 }

        let transfer = FakeTransfer()
        let store = rig.relaunched(transfer)
        store.configure(client: DownloadRig.client("user"), settings: rig.settings)
        await store.waitUntilLoaded()
        expect(store.containersByID["album"] != nil && store.taskState(for: "c") == .paused(progress: 0))
        expect(store.taskState(for: "d") == .queued && store.activeDownloadCount == 3)
        await rig.wait("queue resumes in order") { transfer.heldIDs == ["a", "b"] }
        let descriptor = transfer.calls.first { $0.id == "a" }?.descriptor
        expect(descriptor?.accountDirectoryName == rig.account().directoryName && descriptor?.quality == .high320)
        transfer.complete("a")
        await rig.wait("a is saved") { store.isDownloaded(trackID: "a") && transfer.heldIDs == ["b", "d"] }
        await rig.wait("a leaves the queue") { rig.diskCatalog()?.pendingJobs.map(\.id) == ["b", "c", "d"] }
    }

    private static func flushesQueueBeforeSwitching() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn("one")
        for id in ["a", "b"] { rig.store.download(track: track(id)) }
        rig.store.pauseDownload(trackID: "b")
        // 書き終えるのを待たずに切り替え、すぐに戻る。
        rig.store.configure(client: DownloadRig.client("two"), settings: rig.settings)
        await rig.signIn("one")
        expect(rig.store.account == rig.account("one") && rig.store.taskState(for: "b") == .paused(progress: 0))
        await rig.finish("a")
        await rig.signIn("two")
        expect(rig.store.tasksByTrackID.isEmpty && rig.store.ledgerState == .loaded(hasUnreadableCatalog: false))
    }

    // MARK: - 資格情報と、前回の起動から残った受信

    private static func waitsForRenewedCredentials() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        for id in ["a", "b", "c"] { rig.store.download(track: track(id)) }
        await rig.wait("two start") { rig.transfer.heldIDs == ["a", "b"] }
        rig.store.pauseDownload(trackID: "b")
        await rig.wait("c starts") { rig.transfer.heldIDs == ["a", "c"] }
        rig.transfer.fail("a", DownloadError.http(status: 401))
        await rig.wait("a waits") { rig.store.taskState(for: "a") == .queued }
        rig.transfer.fail(
            "c", DownloadTransferInterruption(underlying: URLError(.cancelled), resumeData: Data("old".utf8)))
        await rig.settle()
        rig.store.resumeDownload(trackID: "b")
        await rig.signIn()
        await rig.settle()
        expect(rig.transfer.calls.count == 3 && rig.store.errorMessage != nil, "失効したトークンで送り続けた")

        await rig.signIn(token: "renewed")
        await rig.wait("restarts") { rig.transfer.heldIDs.count == 2 }
        let restarted = rig.transfer.calls.dropFirst(3)
        expect(
            Set(restarted.map(\.id)) == ["a", "b"] && restarted.allSatisfy { $0.resumeData == nil }, "古いトークンの続きを使った")
        expect(restarted.first?.descriptor?.credentialTag != rig.transfer.calls[0].descriptor?.credentialTag)
        // 古いトークンの失効が後から届いても、新しいトークンの受信は止めない。
        await rig.signIn(token: "newest")
        rig.transfer.fail("a", DownloadError.http(status: 401))
        await rig.wait("a retries at once") { rig.transfer.ids.count { $0 == "a" } == 3 }
    }

    private static func adoptsInterruptedTransfers() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.queueWithoutStarting(["a", "b"])
        let transfer = FakeTransfer()
        let store = rig.relaunched(transfer)
        var report = BackgroundTransferReconciliation()
        report.failures = [
            rig.failure("a", URLError(.cancelled), resumeData: Data("half".utf8)),
            rig.failure("b", URLError(.cancelled), resumeData: Data("old".utf8), token: "expired"),
        ]
        transfer.report(report)
        store.configure(client: DownloadRig.client("user"), settings: rig.settings)
        await store.waitUntilLoaded()
        await rig.wait("both restart") { transfer.heldIDs == ["a", "b"] }
        expect(store.errorMessage == nil, "強制終了を失敗と見せた")
        expect(transfer.calls.first { $0.id == "a" }?.resumeData == Data("half".utf8))
        expect(transfer.calls.first { $0.id == "b" }?.resumeData == nil, "古いトークンの続きを使った")
        expect(transfer.reconciliations.count == 1 && transfer.reconciliations[0].allowsCellular == false)
    }

    private static func reportsOrphanFailures() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.queueWithoutStarting(["a", "b"])
        let transfer = FakeTransfer()
        let store = rig.relaunched(transfer)
        var report = BackgroundTransferReconciliation()
        report.failures = [rig.failure("a", DownloadError.http(status: 500))]
        transfer.report(report)
        store.configure(client: DownloadRig.client("user"), settings: rig.settings)
        await store.waitUntilLoaded()
        let message = DownloadError.http(status: 500).localizedDescription
        expect(store.taskState(for: "a") == .failed(message: message) && store.errorMessage == message)
        await rig.wait("b starts") { transfer.heldIDs == ["b"] }

        // 止まっている間に失効していたら、残りも送らずに新しいトークンを待つ。
        let expired = FakeTransfer()
        let next = rig.relaunched(expired)
        report.failures = [rig.failure("b", DownloadError.http(status: 401))]
        expired.report(report)
        let unauthorized = RequestLog()
        var client = DownloadRig.client("user")
        client.onUnauthorized = { unauthorized.append(URLRequest(url: URL(string: "https://example.com")!)) }
        next.configure(client: client, settings: rig.settings)
        await next.waitUntilLoaded()
        await rig.settle()
        expect(unauthorized.requests.count == 1 && expired.calls.isEmpty && next.taskState(for: "b") == .queued)
        next.configure(client: DownloadRig.client("user", token: "renewed"), settings: rig.settings)
        await rig.wait("b restarts") { expired.heldIDs == ["b"] }
    }

    // MARK: - 中身と一覧の検証

    private static func rejectsTruncatedAudio() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        rig.probe.setDuration(30)
        rig.store.download(track: track("a"))
        await rig.wait("a starts") { rig.transfer.heldIDs == ["a"] }
        rig.transfer.complete("a")
        let message = DownloadError.incompleteAudio.localizedDescription
        await rig.wait("a is rejected") { rig.store.taskState(for: "a") == .failed(message: message) }
        expect(!FileManager.default.fileExists(atPath: rig.transfer.calls[0].destination.path), "切れた曲が残った")
        expect(rig.extras.requests.isEmpty && rig.diskCatalog()?.tracks.isEmpty == true)
        rig.probe.setDuration(99)
        rig.store.retryDownload(trackID: "a")
        await rig.finish("a")
        expect(rig.transfer.calls[1].resumeData == nil)
    }

    private static func recoversUnreadableLedger() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        // 端末の都合で読めない状態を、同じ名前のフォルダで作る。
        let blocker = rig.catalogFile()
        try? FileManager.default.createDirectory(at: blocker, withIntermediateDirectories: true)
        rig.store.configure(client: DownloadRig.client("user"), settings: rig.settings)
        expect(rig.store.ledgerState == .loading)
        for id in ["a", "b"] { rig.store.download(track: track(id)) }
        await rig.store.waitUntilLoaded()
        let message = DownloadError.ledgerLoadFailed.localizedDescription
        expect(rig.store.ledgerState == .failed(message: message) && rig.store.errorMessage == message)
        expect(rig.store.taskState(for: "a") == .failed(message: message), "待機中のまま進まない")
        rig.store.retryDownload(trackID: "a")
        await rig.store.waitUntilLoaded()
        expect(rig.store.taskState(for: "a") == .failed(message: message))
        try? FileManager.default.removeItem(at: blocker)
        await rig.store.reloadStorage()
        expect(rig.store.ledgerState == .loaded(hasUnreadableCatalog: false) && rig.store.errorMessage == nil)
        await rig.finish("a")
        await rig.finish("b")
    }

    // MARK: - すべて削除

    private static func keepsNextAccountWhileRemoving() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn("two")
        rig.store.download(track: track("z"))
        await rig.finish("z")
        await rig.signIn("one")
        rig.store.download(track: track("a"))
        await rig.finish("a")
        rig.transfer.holdPurge()
        let removal = Task { await rig.store.removeAllDownloads() }
        await rig.wait("purge starts") { rig.transfer.purgedAccounts == [rig.account("one").directoryName] }
        rig.store.configure(client: DownloadRig.client("two"), settings: rig.settings)
        rig.transfer.releasePurge()
        await removal.value
        await rig.store.waitUntilLoaded()
        expect(rig.store.account == rig.account("two") && rig.store.isDownloaded(trackID: "z"))
        expect(rig.store.localAudioURL(forTrackID: "z") != nil, "切り替えた先の曲を消した")
        expect(rig.diskCatalog("one")?.tracks["a"] != nil, "離れた後も消し続けた")
    }

    private static func acceptsRequestsWhileRemoving() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        rig.store.download(track: track("a"))
        await rig.finish("a")
        rig.transfer.holdPurge()
        let removal = Task { await rig.store.removeAllDownloads() }
        await rig.wait("purge starts") { !rig.transfer.purgedAccounts.isEmpty }
        rig.store.download(track: track("b"))
        rig.transfer.releasePurge()
        await removal.value
        await rig.finish("b")
        expect(rig.store.tracksByID.keys.sorted() == ["b"] && rig.diskCatalog()?.tracks.count == 1)
    }

    private static func reportsFailedRemoval() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        rig.store.download(track: track("a"))
        await rig.finish("a")
        let root = rig.storage.directory(for: rig.account())
        let locked = [root.appending(path: "audio"), root.deletingLastPathComponent()]
        for folder in locked { rig.setWritable(false, folder) }
        await rig.store.removeAllDownloads()
        for folder in locked { rig.setWritable(true, folder) }
        expect(rig.store.errorMessage == DownloadError.removalFailed.localizedDescription)
        expect(rig.store.isDownloaded(trackID: "a") || rig.store.orphanedBytes > 0, "残っているのに消えたと見せた")
        expect(rig.store.hasReclaimableDownloadStorage)
        await rig.store.removeAllDownloads()
        expect(!rig.store.hasReclaimableDownloadStorage && rig.store.errorMessage == nil)
    }

    private static func recountsOrphansAfterCommit() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        rig.store.download(track: track("a"))
        await rig.finish("a")
        // 残っている書き込みが後から届くと、壊した一覧が元に戻る。
        await rig.wait("the queue is saved") { !rig.store.pendingJobsDirty }
        try? Data("broken".utf8).write(to: rig.catalogFile())
        let transfer = FakeTransfer()
        let store = rig.relaunched(transfer)
        store.configure(client: DownloadRig.client("user"), settings: rig.settings)
        await store.waitUntilLoaded()
        let before = store.orphanedBytes
        expect(store.hasUnreadableCatalog && before > 0 && store.hasReclaimableDownloadStorage)
        store.download(track: track("a"))
        await rig.wait("a starts") { transfer.heldIDs == ["a"] }
        transfer.complete("a")
        await rig.wait("orphans shrink") { store.isDownloaded(trackID: "a") && store.orphanedBytes < before }
        await store.removeAllDownloads()
        expect(store.orphanedBytes == 0 && !store.hasUnreadableCatalog && !store.hasReclaimableDownloadStorage)
    }
}

// MARK: - アルバムの控えと回線の制限

extension DownloadDurabilityTests {
    fileprivate static func retriesUnsavedContainers() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        let root = rig.storage.directory(for: rig.account())
        for id in ["a", "b"] { rig.store.download(track: track(id)) }
        await rig.wait("both start") { rig.transfer.heldIDs == ["a", "b"] }
        // 控えを書けないうちは受信を始めないので、始まった後に頼まれたアルバムで確かめる。
        await rig.wait("the queue is saved") { !rig.store.pendingJobsDirty }
        rig.setWritable(false, root)
        rig.store.download(container: album, tracks: [track("a"), track("b")])
        await rig.wait("the save fails") { rig.store.containerSaves.isEmpty }
        rig.setWritable(true, root)
        expect(rig.diskCatalog()?.containers["album"] == nil && rig.store.unpersistedContainerIDs == ["album"])
        // 曲の保存と同時に書くので、曲だけが残ることはない。
        await rig.finish("a")
        expect(
            rig.diskCatalog()?.containers["album"]?.trackIDs == ["a", "b"] && rig.store.unpersistedContainerIDs == [])

        let playlist = MediaItem(id: "playlist", name: "playlist", type: .playlist)
        rig.setWritable(false, root)
        rig.store.download(container: playlist, tracks: [track("a")])
        await rig.wait("the save fails") { rig.store.containerSaves.isEmpty }
        rig.setWritable(true, root)
        await rig.store.handleForegroundResume()
        await rig.wait("the playlist is saved") { rig.diskCatalog()?.containers["playlist"] != nil }

        // 取り消してすぐに頼み直しても、前の取り消しで消えない。
        await rig.store.removeAllDownloads()
        rig.store.download(container: album, tracks: [track("c")])
        rig.store.cancelContainer(containerID: "album")
        rig.store.download(container: album, tracks: [track("c"), track("d")])
        await rig.wait("c restarts") { rig.transfer.heldIDs == ["c", "d"] }
        await rig.settle()
        expect(rig.diskCatalog()?.containers["album"]?.trackIDs == ["c", "d"])
    }

    fileprivate static func blocksExpensiveNetworks() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        rig.store.setCellularState(false)
        rig.store.setExpensiveNetworkState(true)
        rig.store.download(container: rig.illustratedAlbum, tracks: [track("a")])
        await rig.settle()
        expect(rig.transfer.calls.isEmpty && rig.extras.requests.isEmpty, "テザリングで通信した")
        expect(rig.store.pendingContainerArtworkIDs == ["illustrated"])
        rig.store.setExpensiveNetworkState(false)
        await rig.wait("artwork drains") { rig.store.localArtworkData(forItemID: "illustrated") != nil }
        await rig.finish("a")
        expect(rig.extras.images(of: "illustrated").count == 1 && rig.extras.requests.count == 3)
        expect(rig.extras.requests.allSatisfy { !$0.allowsCellularAccess && !$0.allowsExpensiveNetworkAccess })
    }

    fileprivate static func restartsCellularTransfers() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        rig.settings.wifiOnlyDownloads = false
        rig.store.setCellularState(false)
        rig.store.download(track: track("a"))
        rig.store.download(track: track("b"))
        await rig.wait("both start") { rig.transfer.heldIDs == ["a", "b"] }
        rig.store.pauseDownload(trackID: "b")
        await rig.wait("b stops") { rig.store.jobs["b"]?.resumeData != nil }
        expect(rig.transfer.calls.allSatisfy { $0.descriptor?.allowsCellular == true })
        // 今は Wi-Fi でも、離れた途端にモバイル通信を使える受信は残さない。
        rig.settings.wifiOnlyDownloads = true
        await rig.wait("a restarts") { rig.transfer.calls.count == 3 && rig.transfer.heldIDs == ["a"] }
        let restarted = rig.transfer.calls[2]
        expect(restarted.descriptor?.allowsCellular == false && restarted.resumeData == nil)
        expect(!restarted.request.allowsCellularAccess && rig.store.jobs["b"]?.resumeData == nil)
        expect(rig.store.errorMessage == nil, "設定の変更を失敗と見せた")
    }

    fileprivate static func settlesStagedTracksBeforeCompletion() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.queueWithoutStarting(["a", "b", "c"])
        let transfer = FakeTransfer()
        let store = rig.relaunched(transfer)
        var report = BackgroundTransferReconciliation()
        report.stagedTrackIDs = ["b", "c"]
        transfer.report(report)
        store.configure(client: DownloadRig.client("user"), settings: rig.settings)
        let bridge = BackgroundDownloadSessionBridge.shared
        bridge.onBackgroundSessionEvents = { id in Task { await store.handleBackgroundSessionWakeup(identifier: id) } }
        var isCompleted = false
        bridge.register(identifier: bridge.expectedIdentifier) { isCompleted = true }
        bridge.markEventsFinished(identifier: bridge.expectedIdentifier)
        await rig.wait("staged tracks go first") { transfer.heldIDs == ["b", "c"] }
        transfer.complete("b")
        await rig.wait("b is saved") { store.isDownloaded(trackID: "b") }
        await rig.settle()
        expect(!isCompleted, "保存を終える前に止めてよいと知らせた")
        transfer.complete("c")
        await rig.wait("completion") { isCompleted }
        expect(store.isDownloaded(trackID: "c") && transfer.ids.contains("a"))
    }
}
