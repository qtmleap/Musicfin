import Foundation

@main
struct DownloadStoreTests {
    static func main() async {
        await limitsConcurrency()
        await pausesAndResumes()
        await cancelsAndRetries()
        await waitsForWiFi()
        await recoversFromLostConnection()
        await estimatesUnknownLength()
        await aggregatesContainers()
        await separatesAccounts()
        await reportsPermission()
        await convertsUnplayableOriginals()
        await releasesPlayerBeforeDeleting()
        await keepsSharedTracks()
        await erasesOnSignOut()
        await restoresAfterRelaunch()
        print("DownloadStore: queueing, pausing, network policy, containers, accounts and removal passed")
    }

    private static func limitsConcurrency() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        let ids = (0..<5).map { "t\($0)" }
        rig.store.download(container: album, tracks: ids.map { track($0) })
        await rig.wait("two start") { rig.transfer.heldIDs.count == 2 }
        await rig.settle()
        expect(rig.transfer.ids.sorted() == ["t0", "t1"] && rig.store.activeDownloadCount == 5)
        for id in ids { await rig.finish(id) }
        expect(rig.transfer.peak == 2, "同時に \(rig.transfer.peak) 曲を受信した")
        expect(rig.store.tasksByTrackID.isEmpty && rig.store.totalDownloadedBytes == 25)
        let lyrics = await rig.store.localLyrics(forTrackID: "t0")
        expect(lyrics?.map(\.text) == ["la"] && rig.store.tracksByID["t0"]?.hasLyrics == true)
        expect(rig.store.localArtworkData(forItemID: "album") == Data("image".utf8))
        expect(rig.store.localAudioURL(forTrackID: "t0")?.pathExtension == "m4a")
        // 保存済みの曲をもう一度頼んでも、取り直さない。
        rig.store.download(track: track("t0"))
        await rig.settle()
        expect(rig.transfer.calls.count == 5 && rig.store.taskState(for: "t0") == nil)
    }

    private static func pausesAndResumes() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        rig.store.download(track: track("a"))
        await rig.wait("a starts") { rig.transfer.heldIDs == ["a"] }
        rig.transfer.calls[0].onProgress(50, 100)
        await rig.wait("progress") {
            rig.store.taskState(for: "a") == .downloading(progress: 0.5, bytesReceived: 50, totalBytes: 100)
        }
        rig.store.pauseDownload(trackID: "a")
        expect(rig.store.taskState(for: "a") == .paused(progress: 0.5) && rig.store.activeDownloadCount == 0)
        // 止まり終える前に押しても、同じ曲を二重に受信しない。
        rig.store.resumeDownload(trackID: "a")
        await rig.wait("a restarts") { rig.transfer.calls.count == 2 && rig.transfer.heldIDs == ["a"] }
        expect(rig.transfer.peak == 1 && rig.transfer.calls[1].resumeData == Data("resume-a".utf8))
        await rig.finish("a")

        // 順番を待っているだけの曲も止められる。
        for id in ["b", "c", "d"] { rig.store.download(track: track(id)) }
        rig.store.pauseDownload(trackID: "d")
        await rig.finish("b")
        await rig.finish("c")
        await rig.settle()
        expect(rig.store.taskState(for: "d") == .paused(progress: 0) && !rig.transfer.ids.contains("d"))
    }

    private static func cancelsAndRetries() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        rig.store.download(container: album, tracks: [track("a")])
        await rig.wait("a starts") { rig.transfer.heldIDs == ["a"] }
        rig.store.cancelContainer(containerID: "album")
        expect(rig.store.taskState(for: "a") == nil && rig.store.containersByID.isEmpty, "空のアルバムが残った")
        await rig.settle()
        expect(!rig.store.isDownloaded(trackID: "a") && rig.store.errorMessage == nil, "取り消しを失敗と見せない")

        rig.store.download(track: track("b"))
        await rig.wait("b starts") { rig.transfer.heldIDs == ["b"] }
        rig.transfer.fail("b", DownloadError.http(status: 500))
        await rig.wait("b fails") { if case .failed = rig.store.taskState(for: "b") { true } else { false } }
        expect(rig.store.errorMessage != nil)
        // 通らない音質を変えてからやり直せる。
        rig.settings.downloadQuality = .low128
        rig.store.retryDownload(trackID: "b")
        await rig.finish("b")
        expect(rig.store.tracksByID["b"]?.quality == .low128)
        expect(rig.transfer.calls.last?.request.url?.query()?.contains("audioBitRate=128000") == true)
    }

    private static func waitsForWiFi() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        rig.store.setCellularState(true)
        rig.store.download(track: track("a"))
        await rig.settle()
        expect(rig.transfer.calls.isEmpty, "Wi-Fi だけの設定なのにモバイル回線で始めた")
        expect(rig.store.errorMessage == DownloadError.wifiRequired.localizedDescription)
        rig.store.setCellularState(false)
        await rig.wait("starts on Wi-Fi") { rig.transfer.heldIDs == ["a"] }
        expect(rig.transfer.calls[0].request.allowsCellularAccess == false)
        // 途中で Wi-Fi を離れたら止め、受け取った分は捨てずに待つ。
        rig.store.setCellularState(true)
        expect(rig.store.taskState(for: "a") == .queued)
        await rig.settle()
        expect(rig.transfer.calls.count == 1 && rig.transfer.heldIDs.isEmpty)
        // 設定を変えれば、操作しなくても始まる。回線の制限が違うので続きからは始められない。
        rig.settings.wifiOnlyDownloads = false
        await rig.wait("starts on cellular") { rig.transfer.heldIDs == ["a"] }
        expect(rig.transfer.calls[1].request.allowsCellularAccess && rig.transfer.calls[1].resumeData == nil)
        await rig.finish("a")
    }

    private static func recoversFromLostConnection() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        rig.store.download(track: track("a"))
        await rig.wait("a starts") { rig.transfer.heldIDs == ["a"] }
        let lost = DownloadTransferInterruption(
            underlying: URLError(.networkConnectionLost), resumeData: Data("half".utf8))
        rig.transfer.fail("a", lost)
        await rig.wait("a fails") {
            rig.store.taskState(for: "a") == .failed(message: DownloadError.network.localizedDescription)
        }
        await rig.settle()
        expect(rig.transfer.calls.count == 1, "圏外のまま送り続けた")
        rig.store.setCellularState(false)
        await rig.wait("a resumes") { rig.transfer.heldIDs == ["a"] }
        expect(rig.transfer.calls[1].resumeData == Data("half".utf8))
        await rig.finish("a")
    }

    private static func estimatesUnknownLength() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        rig.store.download(track: track("a"))
        await rig.wait("a starts") { rig.transfer.heldIDs == ["a"] }
        // 100 秒 × 320 kbps = 4,000,000 バイト。
        rig.transfer.calls[0].onProgress(1_000_000, -1)
        await rig.wait("estimate") {
            rig.store.taskState(for: "a") == .downloading(progress: 0.25, bytesReceived: 1_000_000, totalBytes: nil)
        }
        rig.transfer.calls[0].onProgress(9_000_000, -1)
        await rig.wait("cap") {
            rig.store.taskState(for: "a") == .downloading(progress: 0.95, bytesReceived: 9_000_000, totalBytes: nil)
        }
        rig.transfer.calls[0].onProgress(2_000_000, -1)
        await rig.settle()
        expect(rig.store.taskState(for: "a")?.progress == 0.95, "追い越された古い値で戻った")
    }

    private static func aggregatesContainers() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        let ids = ["a", "b"]
        func status() -> ContainerDownloadStatus { rig.store.containerStatus(containerID: "album", trackIDs: ids) }
        expect(status() == .notDownloaded)
        rig.store.download(container: album, tracks: ids.map { track($0) })
        expect(status() == .inProgress(completed: 0, total: 2, fraction: 0, isPaused: false))
        await rig.finish("a")
        expect(status() == .inProgress(completed: 1, total: 2, fraction: 0.5, isPaused: false))
        rig.store.pauseContainer(containerID: "album")
        expect(status() == .inProgress(completed: 1, total: 2, fraction: 0.5, isPaused: true))
        rig.store.resumeContainer(containerID: "album")
        await rig.wait("b restarts") { rig.transfer.ids.count { $0 == "b" } == 2 && rig.transfer.heldIDs == ["b"] }
        rig.transfer.fail("b", DownloadError.emptyFile)
        await rig.wait("b fails") { status() == .failed(completed: 1, total: 2, failedCount: 1) }
        rig.store.cancelDownload(trackID: "b")
        expect(status() == .partiallyDownloaded(completed: 1, total: 2))
        rig.store.download(container: album, tracks: ids.map { track($0) })
        await rig.finish("b")
        expect(status() == .downloaded && rig.store.downloadedAlbums.map(\.id) == ["album"])
        expect(rig.store.downloadedTracks(forContainerID: "album").map(\.id) == ids)
        // 同じ曲が何度も入るプレイリストでも、曲の数は 1 つと数える。
        expect(rig.store.containerStatus(containerID: "x", trackIDs: ["a", "a"]) == .downloaded)
        expect(rig.store.bytes(forContainerID: "album") == 10 && rig.store.downloadedPlaylists.isEmpty)
    }

    private static func separatesAccounts() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn("one")
        rig.store.download(track: track("a"))
        await rig.finish("a")
        rig.store.download(track: track("b"))
        await rig.wait("b starts") { rig.transfer.heldIDs == ["b"] }
        // 同じ利用者のトークンの更新では止めない。
        await rig.signIn("one", token: "renewed")
        expect(rig.transfer.heldIDs == ["b"] && rig.store.isDownloaded(trackID: "a"))
        await rig.signIn("two")
        await rig.wait("b is cancelled") { rig.transfer.heldIDs.isEmpty }
        expect(rig.store.tracksByID.isEmpty && rig.store.tasksByTrackID.isEmpty, "前の利用者の曲が見える")
        expect(rig.store.localAudioURL(forTrackID: "a") == nil && rig.store.localArtworkData(forItemID: "album") == nil)
        // 失効では端末のファイルを残し、同じ利用者が戻れば続きから使える。
        rig.store.configure(client: nil, settings: rig.settings)
        rig.store.download(track: track("c"))
        expect(rig.store.tasksByTrackID.isEmpty, "ログアウト中に受け付けた")
        await rig.signIn("one")
        expect(rig.store.tracksByID.keys.sorted() == ["a"])
    }

    private static func reportsPermission() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        rig.settings.downloadQuality = .original
        rig.store.download(track: track("a"))
        await rig.wait("a starts") { rig.transfer.heldIDs == ["a"] }
        expect(rig.transfer.calls[0].request.url?.path() == "/Items/a/Download")
        rig.transfer.fail("a", DownloadError.permissionDenied)
        let message = DownloadError.permissionDenied.localizedDescription
        await rig.wait("a is denied") { rig.store.taskState(for: "a") == .failed(message: message) }
        rig.store.setCellularState(false)
        await rig.settle()
        expect(rig.store.errorMessage == message && rig.transfer.calls.count == 1, "許可されない要求を自動で繰り返した")
    }

    /// 元のファイルを端末で鳴らせない曲は、変換したものを保存する。
    private static func convertsUnplayableOriginals() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        rig.settings.downloadQuality = .original
        rig.store.download(track: track("a"))
        await rig.wait("a starts") { rig.transfer.heldIDs == ["a"] }
        rig.transfer.fail("a", DownloadError.unsupportedFormat)
        await rig.wait("a is converted") { rig.transfer.calls.count == 2 && rig.transfer.heldIDs == ["a"] }
        let converted = rig.transfer.calls[1].request.url
        expect(converted?.path() == "/Audio/a/universal" && converted?.query()?.contains("audioBitRate=320000") == true)
        // 変換した方の続きを、元のファイルの続きとして使わない。
        rig.store.pauseDownload(trackID: "a")
        rig.store.resumeDownload(trackID: "a")
        await rig.wait("a restarts") { rig.transfer.calls.count == 3 && rig.transfer.heldIDs == ["a"] }
        expect(rig.transfer.calls[2].resumeData == nil)
        rig.transfer.fail("a", DownloadError.unsupportedFormat)
        await rig.wait("a is converted again") { rig.transfer.calls.count == 4 && rig.transfer.heldIDs == ["a"] }
        await rig.finish("a")
        expect(rig.store.tracksByID["a"]?.quality == .high320 && rig.store.errorMessage == nil, "実際の音質を残す")

        // 変換しても鳴らせなければ、繰り返さずに理由を見せる。
        rig.settings.downloadQuality = .high320
        rig.store.download(track: track("b"))
        await rig.wait("b starts") { rig.transfer.heldIDs == ["b"] }
        rig.transfer.fail("b", DownloadError.unsupportedFormat)
        let message = DownloadError.unsupportedFormat.localizedDescription
        await rig.wait("b fails") { rig.store.taskState(for: "b") == .failed(message: message) }
        await rig.settle()
        expect(rig.transfer.calls.count == 5 && !rig.store.isDownloaded(trackID: "b"))
    }

    private static func releasesPlayerBeforeDeleting() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        rig.store.download(track: track("a"))
        await rig.finish("a")
        let file = rig.store.localAudioURL(forTrackID: "a")!
        var notified: [Set<String>] = []
        rig.store.onBeforeDeleteTracks = { ids in
            notified.append(ids)
            expect(FileManager.default.fileExists(atPath: file.path), "手放す前にファイルを消した")
            expect(rig.store.localAudioURL(forTrackID: "a") == nil, "消す曲をまた再生に渡せる")
        }
        await rig.store.removeDownload(trackID: "a")
        expect(notified == [["a"]] && !FileManager.default.fileExists(atPath: file.path))
        await rig.store.removeDownload(trackID: "a")
        expect(notified.count == 1, "無い曲の削除で再生を止めた")
    }

    private static func keepsSharedTracks() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        let playlist = MediaItem(id: "playlist", name: "playlist", type: .playlist)
        rig.store.download(container: album, tracks: [track("a"), track("b")])
        rig.store.download(container: playlist, tracks: [track("b")])
        await rig.finish("a")
        await rig.finish("b")
        await rig.store.removeContainer("album")
        expect(rig.store.tracksByID.keys.sorted() == ["b"], "プレイリストで使う曲まで消した")
        expect(rig.store.downloadedAlbums.isEmpty && rig.store.downloadedPlaylists.map(\.id) == ["playlist"])
        rig.store.download(track: track("c"))
        await rig.wait("c starts") { rig.transfer.heldIDs == ["c"] }
        await rig.store.removeAllDownloads()
        expect(!rig.store.hasDownloadedTracks && rig.store.containersByID.isEmpty && rig.store.tasksByTrackID.isEmpty)
        let account = DownloadAccountKey(serverURL: URL(string: "https://example.com")!, userID: "user")
        let audio = rig.storage.directory(for: account).appending(path: "audio")
        expect((try? FileManager.default.contentsOfDirectory(atPath: audio.path)) == [])
    }

    private static func erasesOnSignOut() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        rig.store.download(track: track("a"))
        await rig.finish("a")
        let account = rig.store.account!
        // 接続先の変更が先に届いても、消す相手を見失わない。
        rig.store.configure(client: nil, settings: rig.settings)
        await rig.store.eraseCurrentAccountDownloads()
        expect(!FileManager.default.fileExists(atPath: rig.storage.directory(for: account).path))
        await rig.signIn()
        expect(rig.store.tracksByID.isEmpty)
        rig.store.download(track: track("b"))
        await rig.finish("b")
    }

    private static func restoresAfterRelaunch() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        // 一覧を読み終える前に頼まれた分も、落とさずに始めて端末へ書く。
        rig.store.configure(client: DownloadRig.client("user"), settings: rig.settings)
        rig.store.download(container: album, tracks: [track("a")])
        await rig.finish("a")
        await rig.settle()
        let relaunched = DownloadStore(storage: rig.storage, transfer: rig.transfer)
        relaunched.configure(client: DownloadRig.client("user"), settings: rig.settings)
        await relaunched.waitUntilLoaded()
        expect(relaunched.downloadedAlbums.map(\.id) == ["album"] && relaunched.isDownloaded(trackID: "a"))
    }
}
