import XCTest

/// ダウンロードした音楽が通信なしで再生できること、保存容量の管理と設定の保存を代役サーバー相手に確かめる。
final class OfflineDownloadAndStorageUITests: StubUITestCase {
    private let albumID = StubJellyfinServer.albumID
    private let first = StubJellyfinServer.firstTrackID
    private let second = StubJellyfinServer.secondTrackID

    // MARK: - テスト

    @MainActor
    func testDownloadedAlbumPlaysOfflineAfterRelaunch() throws {
        server.lyricsMode = .synced
        try launchApp()
        signInToStub()
        downloadStubAlbum()

        // 起動し直して、画面が持つ控えではなく端末の保存分だけで辿れることを確かめる。
        // 代役の再生器はファイルの大きさしか見ないので、保存した音声を復号できることは実物で鳴らして確かめる。
        server.isOffline = true
        try launchApp(keepingStorage: true, realPlayback: true)
        requireHome()
        openDownloaded()

        let segment = element("downloaded.segment")
        require(segment, "切り替えが無い")
        segment.buttons["Songs"].tap()
        require(element("downloaded.track.\(first)"), "保存した曲が一覧に無い")
        require(element("downloaded.track.\(second)"), "保存した曲が一覧に無い")
        segment.buttons["Albums"].tap()

        let row = element("downloaded.row.\(albumID)")
        require(row, "保存したアルバムが一覧に無い")
        let track = element("album.track.\(second)")
        requireNoRequests {
            row.tap()
            require(element("album.detail"), "アルバム詳細が開かなかった")
            require(track, "通信できないと保存した曲が並ばない")
        }
        track.tap()
        openFullPlayer()
        requirePlaybackProgress()
        XCTAssertFalse(element("playback.error.banner").exists, "保存した曲で再生の失敗が出た")

        element("nowplaying.mode.lyrics").tap()
        require(app.buttons["lyrics.line.0"], "保存した歌詞が出なかった")
    }

    @MainActor
    func testDownloadedAlbumQueuesOnlyDownloadedTracksWhenOnline() throws {
        try launchApp()
        signInToStub()
        downloadStubAlbum()

        // 曲を 1 つだけ保存してもアルバムの行はできないので、全部保存してから 2 曲目を消す。
        openDownloaded()
        let segment = element("downloaded.segment")
        require(segment, "切り替えが無い")
        segment.buttons["Songs"].tap()
        let removed = element("downloaded.track.\(second)")
        require(removed, "保存した曲が一覧に無い")
        removed.swipeLeft()
        let delete = app.buttons["Remove"].firstMatch
        require(delete, "削除の操作が無い")
        delete.tap()
        let confirm = app.buttons["Remove Download"].firstMatch
        require(confirm, "削除の確認が出なかった")
        confirm.tap()
        XCTAssertTrue(removed.waitForNonExistence(timeout: Self.timeout), "消した曲が残った")

        // 通信でき、全曲の控えが手元にあっても、ダウンロード済みから開いた画面にはサーバーの曲を混ぜない。
        segment.buttons["Albums"].tap()
        let row = element("downloaded.row.\(albumID)")
        require(row, "保存したアルバムが一覧に無い")
        requireNoRequests {
            row.tap()
            require(element("album.track.\(first)"), "保存した曲が並ばない")
        }
        XCTAssertFalse(element("album.track.\(second)").exists, "保存していない曲が並んだ")
        element("album.play").tap()
        openFullPlayer()
        element("nowplaying.mode.queue").tap()
        require(app.staticTexts["Nothing Up Next"], "保存していない曲が再生の列に入った")
    }

    @MainActor
    func testMidSession401ReauthPreservesDownloadsAndQueue() throws {
        try launchApp()
        signInToStub()
        downloadStubAlbum()
        element("album.play").tap()
        openFullPlayer()
        requirePlaybackProgress()
        waitUntil("位置が進まなかった") { (self.playbackSeconds() ?? 0) >= 3 }
        // 再生中は定期の報告が先に 401 を受け、どの操作で失効に気付いたのかが定まらない。
        let pause = playerButton("Pause")
        require(pause, "一時停止の操作が無い")
        pause.tap()
        require(playerButton("Play"), "一時停止にならなかった")
        let position = try XCTUnwrap(playbackSeconds(), "一時停止した位置を読めない")
        closeFullPlayer()

        selectTab("Library")
        let songs = element("library.songs")
        require(songs, "曲の入口が無い")
        server.expireCurrentToken()
        // まだ開いていない一覧なので、必ずサーバーへ取りに行く。
        songs.tap()
        require(element("jellyfin.login.session-expired"), "失効してもログイン画面へ戻らなかった")
        require(app.staticTexts["Authentication failed. Please sign in again."], "戻された理由が出なかった")
        let username = app.textFields["jellyfin.login.username"].firstMatch
        require(username, "同じサーバーへの再認証から始まらなかった")
        XCTAssertEqual(enteredText(of: username), StubJellyfinServer.username, "失効した利用者の名前が残らなかった")

        signIn(password: StubJellyfinServer.password)
        requireHome()
        let album = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier IN %@", ["home.top-pick.\(albumID)", "home.album.\(albumID)"])
        ).firstMatch
        require(album, "再ログイン後にホームを読み込めなかった")
        XCTAssertFalse(element("home.error").exists, "再ログイン後もホームの取得に失敗した")
        let miniPlayer = element("miniplayer.open")
        require(miniPlayer, "再生の列が残らなかった")
        waitUntil("失効前の曲に戻らなかった") { miniPlayer.label.contains(StubJellyfinServer.firstTrackName) }
        let playPause = element("miniplayer.play-pause")
        XCTAssertEqual(playPause.label, "Play", "ログインし直しただけで再生が始まった")

        // サーバーを止めれば、鳴るのは端末に残った曲だけになる。
        server.isOffline = true
        openDownloaded()
        require(element("downloaded.row.\(albumID)"), "失効で保存したアルバムが消えた")
        openFullPlayer()
        waitUntil("再生位置が無い") { self.playbackSeconds() != nil }
        // 鳴らした後に読むと、先頭から始まっていても進んだ分で下限を越えてしまう。
        let restored = try XCTUnwrap(playbackSeconds(), "復元した位置を読めない")
        XCTAssertGreaterThanOrEqual(restored, position - 1, "再生する前から位置が先頭へ戻っていた")

        let play = playerButton("Play")
        require(play, "再生の操作が無い")
        play.tap()
        // 先頭から鳴り直しても、待てばいずれ復元した位置を越えるので、途中で戻らなかったことも確かめる。
        var lowest = restored
        waitUntil("復元した位置から進まなかった") {
            guard let seconds = self.playbackSeconds() else { return false }
            lowest = min(lowest, seconds)
            return seconds > restored
        }
        XCTAssertGreaterThanOrEqual(lowest, restored - 1, "再生すると位置が先頭へ戻った")
        XCTAssertFalse(element("playback.error.banner").exists, "保存した曲で再生の失敗が出た")
        element("nowplaying.mode.queue").tap()
        require(element("queue.upcoming.\(second)"), "次の曲が列に残らなかった")
    }

    @MainActor
    func testStorageBreakdownCacheClearAndRemoval() throws {
        try launchApp()
        signInToStub()
        downloadStubAlbum()

        selectTab("Library")
        element("library.account").tap()
        require(element("account.storage.section"), "ストレージの節が無い")
        let downloads = element("account.storage.downloads")
        reveal(downloads)
        waitUntil("ダウンロードの容量が出なかった") { (downloads.value as? String)?.contains("MB") == true }

        for identifier in ["account.storage.artwork.clear", "account.storage.network.clear"] {
            let clear = element(identifier)
            reveal(clear)
            clear.tap()
            let confirm = app.buttons["Clear"].firstMatch
            require(confirm, "消去の確認が出なかった")
            confirm.tap()
            XCTAssertTrue(confirm.waitForNonExistence(timeout: Self.timeout), "確認が閉じなかった")
        }
        XCTAssertEqual((downloads.value as? String)?.contains("MB"), true, "キャッシュの消去で保存した曲が減った")

        // 上限の行より上にあるので、戻してから押す。
        for _ in 0..<4 where !downloads.isHittable { app.swipeDown() }
        downloads.tap()
        require(element("storage.downloads.row.\(albumID)"), "内訳にアルバムが無い")
        let deleteAll = element("storage.downloads.delete-all")
        reveal(deleteAll)
        deleteAll.tap()
        let confirm = app.buttons["Remove"].firstMatch
        require(confirm, "削除の確認が出なかった")
        confirm.tap()
        require(app.staticTexts["No Downloaded Music"], "削除後も内訳が残った")
        element("storage.downloads.close").tap()
        waitUntil("容量が残った") { (downloads.value as? String)?.contains("MB") == false }
    }

    @MainActor
    func testDownloadSettingsPersistAcrossRelaunch() throws {
        try launchApp()
        signInToStub()
        openAccount()
        let quality = element("account.download.quality")
        reveal(quality)
        waitUntil("既定の品質が違う") { quality.value as? String == "High Quality" }
        quality.tap()
        let original = app.buttons["Original"].firstMatch
        require(original, "品質の選択肢が無い")
        original.tap()

        let toggle = app.switches["account.download.wifi-only"].firstMatch
        reveal(toggle)
        XCTAssertEqual(toggle.value as? String, "1", "Wi-Fi のみが既定で入っていない")
        // 行の中央は文字なので、右端のつまみを押す。
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        waitUntil("切り替わらなかった") { toggle.value as? String == "0" }

        try launchApp(keepingStorage: true)
        requireHome()
        openAccount()
        reveal(quality)
        waitUntil("品質が残らなかった") { quality.value as? String == "Original" }
        reveal(toggle)
        XCTAssertEqual(toggle.value as? String, "0", "Wi-Fi のみの設定が残らなかった")
    }

    // MARK: - 操作

    @MainActor
    private func downloadStubAlbum() {
        openStubAlbum()
        let button = element("album.download")
        require(button, "ダウンロードの操作が無い")
        waitUntil("収録曲を読み込めなかった") { button.isEnabled }
        button.tap()
        waitUntil("ダウンロードが終わらなかった") { button.value as? String == "Downloaded" }
    }

    /// 画像も含めて、`open` で開いた画面が一度もサーバーへ問い合わせないことを確かめる。
    @MainActor
    private func requireNoRequests(
        during open: () -> Void, file: StaticString = #filePath, line: UInt = #line
    ) {
        waitForQuietServer()
        let before = server.requests.count
        open()
        // 画像は画面が出た後に読み始めるので、出た直後に数えると見落とす。
        waitForQuietServer()
        let asked = server.requests.dropFirst(before).map(\.path)
        XCTAssertEqual(asked, [], "保存分だけの画面がサーバーへ問い合わせた", file: file, line: line)
    }

    /// 前の画面の要求（失敗した画像は 1.5 秒後まで取り直す）が後から届くと区別できないので、途切れるまで待つ。
    @MainActor
    private func waitForQuietServer() {
        var count = server.requests.count
        var since = Date()
        waitUntil("サーバーへの要求が止まらなかった") {
            let current = self.server.requests.count
            if current != count {
                count = current
                since = Date()
            }
            return Date().timeIntervalSince(since) >= 3
        }
    }

    @MainActor
    private func openDownloaded() {
        selectTab("Library")
        let entry = element("library.downloaded")
        require(entry, "ダウンロード済みの入口が無い")
        entry.tap()
    }

    @MainActor
    private func openAccount() {
        let account = app.buttons["Account"].firstMatch
        require(account, "アカウントの入口が無い")
        account.tap()
    }

    @MainActor
    private func reveal(_ target: XCUIElement) {
        require(target, "要素が無い")
        for _ in 0..<5 where !target.isHittable { app.swipeUp() }
        waitUntil("画面内へ送れなかった") { target.isHittable }
    }
}
