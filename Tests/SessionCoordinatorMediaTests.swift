import Foundation

/// 端末に残す曲とキューの控えが、失効では残り、利用者のログアウトでは消えることを検証する。
extension SessionCoordinatorTests {
    static func keepsMediaUntilExplicitSignOut(_ fixture: Fixture) async {
        let media = URL(filePath: fixture.suite + "-media", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: media) }
        let rig = Rig(fixture, media: media)
        rig.start()
        await rig.signIn(.alice)
        await download(rig)
        await rig.play()
        check(rig.driver.urls.last?.hasPrefix("file://") == true, "保存済みの曲は端末のファイルで再生する")
        rig.driver.tick(21)

        // 失効は利用者の意思ではないので、画面からは消しても端末の曲と続きは残す。
        rig.auth.handleUnauthorized()
        rig.deliverClientChange()
        rig.expectEmpty("失効")
        await wait("失効した利用者の曲を見せない") { rig.downloads?.tracksByID.isEmpty == true }
        await rig.player.persistence.writeTask?.value
        check(audioFiles(in: media).count == 1, "失効ではファイルを残す")

        await rig.signIn(.alice, token: "token-renewed")
        await wait("再ログインで曲が戻る") { rig.downloads?.isDownloaded(trackID: "track-1") == true }
        await wait("再ログインで続きが戻る") { rig.player.currentItem?.id == "track-1" }
        check(rig.player.currentTime == 21 && !rig.player.isPlaying, "止まった位置から一時停止で戻す")
        let requests = rig.driver.urls.count
        rig.player.play()
        await rig.player.loadTask?.value
        check(rig.driver.urls.count == requests + 1 && rig.driver.urls.last?.hasPrefix("file://") == true, "続きも端末から")

        // ログアウトの直後に次の利用者が入っても、消す相手を取り違えない。
        rig.auth.signOut()
        rig.deliverClientChange()
        rig.expectEmpty("ログアウト")
        await rig.signIn(.bob)
        await wait("ログアウトした利用者の消去が終わる") { rig.coordinator.downloadCleanup == nil }
        await rig.player.persistence.writeTask?.value
        await rig.player.persistence.restoreTask?.value
        check(files(in: media).filter { $0.lastPathComponent == "playback-state.json" }.isEmpty, "控えを残さない")
        check(audioFiles(in: media).isEmpty, "曲を残さない")
        check(rig.player.queue.isEmpty && rig.downloads?.isDownloaded(trackID: "track-1") == false, "次の利用者に見せない")

        await download(rig)
        check(audioFiles(in: media).count == 1, "次の利用者は自分の場所に保存できる")
        await rig.signIn(.alice)
        await wait("以前の利用者の曲は戻らない") { rig.downloads?.isDownloaded(trackID: "track-1") == false }
    }

    private static func download(_ rig: Rig, line: UInt = #line) async {
        // 接続先が伝わる前に頼むと、保存先が無いので受け付けられない。
        await wait("保存できる", line: line) {
            if rig.downloads?.taskState(for: "track-1") == nil {
                rig.downloads?.download(track: MediaItem(id: "track-1", name: "曲", type: .audio))
            }
            return rig.downloads?.isDownloaded(trackID: "track-1") == true
        }
    }

    private static func audioFiles(in directory: URL) -> [URL] {
        files(in: directory).filter { $0.pathExtension == "m4a" }
    }

    private static func files(in directory: URL) -> [URL] {
        let all = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)?.allObjects ?? []
        return all.compactMap { $0 as? URL }.filter { !$0.hasDirectoryPath }
    }
}
