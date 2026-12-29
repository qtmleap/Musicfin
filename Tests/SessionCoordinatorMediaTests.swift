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
        let account = rig.auth.client.flatMap { client in
            client.userID.map { DownloadAccountKey(serverURL: client.serverURL, userID: $0).directoryName }
        }
        check(rig.transfer.purges.isEmpty, "失効では受信を捨てない")
        rig.transfer.onPurge { check(audioFiles(in: media).count == 1, "ファイルを消すより先に受信を止める") }
        rig.auth.signOut()
        rig.deliverClientChange()
        rig.expectEmpty("ログアウト")
        await rig.signIn(.bob)
        await wait("ログアウトした利用者の消去が終わる") { rig.coordinator.downloadCleanup == nil }
        check(rig.transfer.purges == [account], "ログアウトした利用者の受信だけを 1 度止める")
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

    /// 画面の表示と背景での起動の両方から呼ばれても、使用中の設定やセッションを作り直さない。
    static func startsOnlyOnce(_ fixture: Fixture) async {
        let rig = Rig(fixture)
        rig.start()
        await rig.signIn(.alice)
        await rig.play()
        let urls = rig.driver.urls.count
        let other = PlaybackSettings(defaults: fixture.defaults)
        other.wifiQuality = .saver
        await rig.coordinator.resumeInForeground(settings: other)
        rig.coordinator.applyCurrentSession()
        check(rig.player.streamQuality == .lossless, "最初に渡した設定を使い続ける")
        check(rig.player.isPlaying && rig.driver.urls.count == urls, "再生を作り直さない")

        // 端末のロックで読めなかった起動の後は、解除して画面に戻れば続きから使える。
        let tokens = LockableTokenStorage(fixture.tokens)
        let locked = Rig(fixture, tokenStorage: tokens)
        locked.start()
        check(!locked.auth.isSignedIn, "読めない間は復元できない")
        tokens.unlock()
        await locked.coordinator.resumeInForeground(settings: PlaybackSettings(defaults: fixture.defaults))
        check(locked.auth.state == .signedIn(user: "alice"), "読めるようになれば復元する")
        await locked.play()
        check(locked.driver.urls.last?.contains("ApiKey=token-alice") == true, "復元した接続先を伝える")

        rig.auth.handleUnauthorized()
        rig.deliverClientChange()
        rig.coordinator.start(settings: other)
        check(!rig.auth.isSignedIn, "失効したセッションを戻さない")
    }

    /// テザリングは Wi-Fi に見える。ダウンロードだけを待たせ、再生の音質は Wi-Fi のものを保つ。
    static func holdsDownloadsOnExpensiveNetwork(_ fixture: Fixture) async {
        let media = URL(filePath: fixture.suite + "-media", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: media) }
        let rig = Rig(fixture, media: media)
        rig.start()
        rig.network.onExpensiveChange?(true)
        rig.network.onCellularChange?(false)
        await rig.signIn(.alice)
        await rig.downloads?.waitUntilLoaded()
        rig.downloads?.download(track: MediaItem(id: "track-1", name: "曲", type: .audio))
        for _ in 0..<50 { await Task.yield() }  // 誤って始まる受信があれば動かす。
        check(rig.downloads?.taskState(for: "track-1") == .queued && rig.transfer.downloads == 0, "Wi-Fi を待つ")
        check(rig.player.streamQuality == .lossless, "再生の音質は下げない")
        await rig.downloads?.pendingJobsPersistTask?.value

        await finishesDownloadsInBackground(fixture, media: media)
        rig.network.onExpensiveChange?(false)
        await wait("Wi-Fi に戻ると始める") { rig.downloads?.isDownloaded(trackID: "track-1") == true }
    }

    /// 画面が無いまま OS に起こされても、ログインを復元して残りを受け取り、済んでから完了を返す。
    private static func finishesDownloadsInBackground(_ fixture: Fixture, media: URL) async {
        let rig = Rig(fixture, media: media)
        let settings = PlaybackSettings(defaults: fixture.defaults)
        let bridge = BackgroundDownloadSessionBridge.shared
        defer { bridge.onBackgroundSessionEvents = nil }
        var completions = 0
        bridge.onBackgroundSessionEvents = { identifier in
            Task { await rig.coordinator.handleBackgroundDownloads(identifier: identifier, settings: settings) }
        }
        bridge.register(identifier: bridge.expectedIdentifier) { completions += 1 }
        await wait("画面を待たずに復元する") { rig.auth.state == .signedIn(user: "alice") }
        await wait("一覧を読み終える") { rig.downloads?.session != nil }
        check(completions == 0 && rig.transfer.downloads == 0, "受信の通知が残っている間は、始めも返しもしない")
        bridge.markEventsFinished(identifier: bridge.expectedIdentifier)
        await wait("両方が済んだら返す") { completions == 1 }
        await wait("残っていた曲を受け取る") { rig.downloads?.isDownloaded(trackID: "track-1") == true }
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

    private nonisolated static func audioFiles(in directory: URL) -> [URL] {
        files(in: directory).filter { $0.pathExtension == "m4a" }
    }

    private nonisolated static func files(in directory: URL) -> [URL] {
        let all = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)?.allObjects ?? []
        return all.compactMap { $0 as? URL }.filter { !$0.hasDirectoryPath }
    }
}
