import Foundation

/// アルバムやプレイリストのボタンが、出している状態と同じ曲を操作することを確かめる。
@main
struct ContainerDownloadTargetTests {
    private static let playlist = MediaItem(id: "playlist", name: "playlist", type: .playlist)

    static func main() async {
        await resolvesStatusAndTargetsTogether()
        await keepsRecordedAlbumBehavior()
        await removesIndividuallyDownloadedPlaylist()
        await controlsIndividuallyDownloadedPlaylist()
        await retriesOnlyFailedTracks()
        await followsDisplayedTracksOverStaleRecord()
        await keepsTracksOfOtherContainers()
        await removesUndisplayedUnfinishedTracks()
        await removesUndisplayedSavedTracks()
        await cancelsUndisplayedRecordedTracks()
        print("Container download targets: status and actions agree on the same tracks")
    }

    private static func resolvesStatusAndTargetsTogether() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        let unknown = rig.store.resolvedContainerDownload(containerID: "playlist")
        expect(unknown.trackIDs.isEmpty && unknown.status == .notDownloaded)
        await save(["a", "b"], in: rig)
        let shown = rig.store.resolvedContainerDownload(containerID: "playlist", trackIDs: ["b", "a", "b"])
        expect(
            shown == ResolvedContainerDownload(containerID: "playlist", trackIDs: ["b", "a"], status: .downloaded),
            "重なりを除き、並びは保つ")
        // 曲を渡さなければ、控えの無いアルバムも保存済みの曲から組み立てる。
        let album = rig.store.resolvedContainerDownload(containerID: "album")
        expect(album.trackIDs == ["a", "b"] && album.status == .downloaded)
    }

    /// 曲を渡さない今までの呼び方は、控えの曲をそのまま相手にする。
    private static func keepsRecordedAlbumBehavior() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        rig.store.download(container: album, tracks: [track("a"), track("b")])
        await rig.finish("a")
        await rig.wait("b starts") { rig.transfer.heldIDs == ["b"] }
        rig.store.pauseContainer(containerID: "album")
        expect(rig.store.taskState(for: "b") == .paused(progress: 0))
        rig.store.resumeContainer(containerID: "album")
        await rig.wait("b restarts") { rig.transfer.ids.count { $0 == "b" } == 2 && rig.transfer.heldIDs == ["b"] }
        rig.transfer.fail("b", DownloadError.emptyFile)
        await rig.wait("b fails") { isFailed("b", in: rig) }
        rig.store.retryContainer(containerID: "album")
        await rig.wait("b is retried") { rig.transfer.heldIDs == ["b"] }
        rig.store.cancelContainer(containerID: "album")
        expect(rig.store.taskState(for: "b") == nil && rig.store.isDownloaded(trackID: "a"), "保存済みの曲は残す")
        expect(rig.store.containersByID["album"] != nil)
        await DownloadRemoval.container(album).perform(on: rig.store)
        expect(rig.store.tracksByID.isEmpty && rig.store.containersByID.isEmpty)
    }

    private static func removesIndividuallyDownloadedPlaylist() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        await save(["a", "b", "other"], in: rig)
        let shown = rig.store.resolvedContainerDownload(containerID: "playlist", trackIDs: ["a", "b", "a"])
        expect(shown.status == .downloaded && rig.store.containersByID.isEmpty)
        let file = rig.store.localAudioURL(forTrackID: "a")!
        await DownloadRemoval.container(playlist, trackIDs: shown.trackIDs).perform(on: rig.store)
        expect(rig.store.tracksByID.keys.sorted() == ["other"], "ダウンロード済みと出したプレイリストを消せない")
        expect(!FileManager.default.fileExists(atPath: file.path))
        expect(rig.diskCatalog()?.tracks.keys.sorted() == ["other"], "次の起動で消した曲が戻る")
        expect(rig.store.containerStatus(containerID: "playlist", trackIDs: ["a", "b"]) == .notDownloaded)
    }

    private static func controlsIndividuallyDownloadedPlaylist() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        let ids = ["a", "b"]
        func status() -> ContainerDownloadStatus { rig.store.containerStatus(containerID: "playlist", trackIDs: ids) }
        // 同時に受信するのは 2 曲までなので、プレイリストに無い曲は順番待ちのまま比べられる。
        for id in ids + ["other"] { rig.store.download(track: track(id)) }
        await rig.wait("both start") { rig.transfer.heldIDs == ["a", "b"] }
        rig.store.pauseContainer(containerID: "playlist", trackIDs: ids)
        expect(status() == .inProgress(completed: 0, total: 2, fraction: 0, isPaused: true), "一時停止が効かない")
        await rig.wait("other starts") { rig.transfer.heldIDs == ["other"] }
        rig.store.resumeContainer(containerID: "playlist", trackIDs: ids)
        expect(status() == .inProgress(completed: 0, total: 2, fraction: 0, isPaused: false), "再開が効かない")
        await rig.finish("a")
        rig.store.cancelContainer(containerID: "playlist", trackIDs: ids)
        expect(status() == .partiallyDownloaded(completed: 1, total: 2), "取り消しが効かない")
        expect(rig.store.taskState(for: "other") != nil, "プレイリストに無い曲まで取り消した")
        await rig.finish("other")
    }

    private static func retriesOnlyFailedTracks() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        for id in ["a", "b"] { rig.store.download(track: track(id)) }
        await rig.wait("both start") { rig.transfer.heldIDs == ["a", "b"] }
        rig.transfer.fail("a", DownloadError.emptyFile)
        await rig.wait("a fails") { isFailed("a", in: rig) }
        rig.store.pauseDownload(trackID: "b")
        rig.store.retryContainer(containerID: "playlist", trackIDs: ["a", "b"])
        await rig.wait("a is retried") { rig.transfer.heldIDs == ["a"] }
        expect(rig.store.taskState(for: "b") == .paused(progress: 0), "自分で止めた曲まで動かした")
        await rig.finish("a")
    }

    /// 保存した後にサーバーで編集されたプレイリストは、控えと画面の曲がずれる。
    private static func followsDisplayedTracksOverStaleRecord() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        rig.store.download(container: playlist, tracks: [track("a")])
        await rig.finish("a")
        rig.store.download(track: track("added"))
        await rig.wait("added starts") { rig.transfer.heldIDs == ["added"] }
        let ids = ["a", "added"]
        rig.store.pauseContainer(containerID: "playlist", trackIDs: ids)
        expect(rig.store.taskState(for: "added") == .paused(progress: 0), "控えに無い曲を止められない")
        rig.store.resumeContainer(containerID: "playlist", trackIDs: ids)
        await rig.finish("added")
        expect(rig.store.containerStatus(containerID: "playlist", trackIDs: ids) == .downloaded)
        await rig.store.removeContainer("playlist", trackIDs: ids)
        expect(rig.store.tracksByID.isEmpty && rig.store.containersByID.isEmpty, "曲か控えが残った")
        expect(rig.diskCatalog()?.containers.isEmpty == true, "次の起動で控えが戻る")
    }

    /// 曲を渡しても、ほかに保存したアルバムが使う曲は消さない。
    private static func keepsTracksOfOtherContainers() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        rig.store.download(container: album, tracks: [track("a")])
        await rig.finish("a")
        await save(["b"], in: rig)
        await rig.store.removeContainer("playlist", trackIDs: ["a", "b"])
        expect(rig.store.tracksByID.keys.sorted() == ["a"] && rig.store.containersByID["album"] != nil)
    }

    /// オフラインでは保存済みの曲だけが出る。控えごと消すのに残りの曲の受信が残ると、後から再開する。
    private static func removesUndisplayedUnfinishedTracks() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        rig.store.download(container: album, tracks: [track("a"), track("b")])
        await rig.finish("a")
        await rig.wait("b starts") { rig.transfer.heldIDs == ["b"] }
        rig.store.pauseDownload(trackID: "b")
        await rig.wait("the pause is saved") { rig.diskCatalog()?.pendingJobs.map(\.id) == ["b"] }
        await rig.store.removeContainer("album", trackIDs: ["a"])
        expect(rig.store.jobs["b"] == nil && rig.store.taskState(for: "b") == nil, "画面に無い曲の受信が残った")
        expect(rig.store.tracksByID.isEmpty && rig.store.containersByID.isEmpty)
        await rig.wait("the queue is emptied") { rig.diskCatalog()?.pendingJobs.isEmpty == true }
        let relaunched = rig.relaunched(FakeTransfer())
        relaunched.configure(client: DownloadRig.client("user"), settings: rig.settings)
        await relaunched.waitUntilLoaded()
        expect(relaunched.jobs.isEmpty && relaunched.tasksByTrackID.isEmpty, "次の起動で受信が戻る")
        expect(relaunched.tracksByID.isEmpty && relaunched.localAudioURL(forTrackID: "b") == nil)
    }

    /// サーバーで外された曲は画面に出ないが、控えには残る。取り残すと、ばらの曲になる。
    private static func removesUndisplayedSavedTracks() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        rig.store.download(container: playlist, tracks: ["a", "b", "c", "shared"].map { track($0) })
        for id in ["a", "b", "c", "shared"] { await rig.finish(id) }
        rig.store.download(container: album, tracks: [track("shared")])
        let file = rig.store.localAudioURL(forTrackID: "c")!
        await rig.store.removeContainer("playlist", trackIDs: ["a", "b"])
        expect(rig.store.tracksByID.keys.sorted() == ["shared"], "画面に無い曲がばらで残った")
        expect(!FileManager.default.fileExists(atPath: file.path))
        expect(rig.diskCatalog()?.tracks.keys.sorted() == ["shared"], "次の起動で消した曲が戻る")
    }

    private static func cancelsUndisplayedRecordedTracks() async {
        let rig = DownloadRig()
        defer { rig.tearDown() }
        await rig.signIn()
        rig.store.download(container: album, tracks: [track("a"), track("b")])
        await rig.finish("a")
        await rig.wait("b starts") { rig.transfer.heldIDs == ["b"] }
        rig.store.cancelContainer(containerID: "album", trackIDs: ["a"])
        expect(rig.store.jobs["b"] == nil && rig.store.taskState(for: "b") == nil, "画面に無い曲が受信を続けた")
        expect(rig.store.isDownloaded(trackID: "a") && rig.store.containersByID["album"] != nil, "保存済みの曲は残す")
        await rig.wait("b stops") { rig.transfer.heldIDs.isEmpty }
        await rig.wait("the queue is emptied") { rig.diskCatalog()?.pendingJobs.isEmpty == true }
    }

    private static func save(_ ids: [String], in rig: DownloadRig) async {
        for id in ids {
            rig.store.download(track: track(id))
            await rig.finish(id)
        }
    }

    private static func isFailed(_ id: String, in rig: DownloadRig) -> Bool {
        if case .failed = rig.store.taskState(for: id) { true } else { false }
    }
}
