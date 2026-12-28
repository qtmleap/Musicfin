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
        server.isOffline = true
        try launchApp(keepingStorage: true)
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
        row.tap()
        require(element("album.detail"), "アルバム詳細が開かなかった")
        let track = element("album.track.\(second)")
        require(track, "通信できないと保存した曲が並ばない")
        track.tap()
        openFullPlayer()
        requirePlaybackProgress()
        XCTAssertFalse(element("playback.error.banner").exists, "保存した曲で再生の失敗が出た")

        element("nowplaying.mode.lyrics").tap()
        require(app.buttons["lyrics.line.0"], "保存した歌詞が出なかった")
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
