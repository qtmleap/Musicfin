import XCTest

/// 主要な操作が通ることを、代役サーバー相手に毎回同じ結果で確かめる。
/// 撮影テストと違い実サーバーにも前回のログイン状態にも依存しない。
final class FunctionalSmokeUITests: StubUITestCase {
    // MARK: - テスト

    @MainActor
    func testLoginFailureAndSuccess() throws {
        try launchApp()
        let error = element("jellyfin.login.error")

        enter("ftp://invalid.example", into: "jellyfin.login.server-url")
        require(element("jellyfin.login.invalid-url"), "http 以外の URL の案内が出なかった")
        XCTAssertFalse(element("jellyfin.login.continue").isEnabled, "http 以外の URL を受け付けた")

        connect(to: serverURL)
        require(element("jellyfin.login.username"), "代役サーバーに接続できなかった")

        signIn(password: "wrong-password")
        require(error, "誤ったパスワードのエラーが出なかった")

        signIn(password: StubJellyfinServer.password)
        requireHome()
    }

    @MainActor
    func testPlayAlbumMiniPlayerAndFullPlayer() throws {
        try launchApp()
        signInToStub()
        playStubAlbum()
        openFullPlayer()

        let title = element("nowplaying.title")
        require(title, "フルプレイヤーが開かなかった")
        XCTAssertEqual(title.label, StubJellyfinServer.firstTrackName)
        requirePlaybackProgress()

        let pause = playerButton("Pause")
        require(pause, "再生中の操作が出なかった")
        pause.tap()
        require(playerButton("Play"), "一時停止にならなかった")
    }

    @MainActor
    func testPlaybackErrorBannerRetryAndDismiss() throws {
        server.shouldFailAudio = true
        try launchApp()
        signInToStub()
        playStubAlbum()
        openFullPlayer()

        let banner = element("playback.error.banner")
        require(banner, "再生の失敗が表示されなかった")
        element("playback.error.dismiss").tap()
        XCTAssertTrue(banner.waitForNonExistence(timeout: 10), "エラーを閉じられなかった")

        let play = playerButton("Play")
        require(play, "失敗後に再生ボタンへ戻らなかった")
        play.tap()
        require(banner, "失敗が再び表示されなかった")

        // キューでは曲の見出しが上端へ移るので、帯が曲名と右端の操作を隠さないことを確かめる。
        let queue = element("nowplaying.mode.queue")
        queue.tap()
        waitUntil("キューの面に切り替わらなかった") { queue.isSelected }
        let title = element("nowplaying.title")
        let favorite = element("nowplaying.favorite")
        require(title, "曲名の見出しが無い")
        require(favorite, "お気に入りの操作が無い")
        waitUntil("エラーの帯が曲の見出しに重なった") {
            banner.frame.minY >= max(title.frame.maxY, favorite.frame.maxY) - 1
        }

        server.shouldFailAudio = false
        element("playback.error.retry").tap()
        XCTAssertTrue(banner.waitForNonExistence(timeout: 10), "再試行してもエラーが残った")
        require(playerButton("Pause"), "再試行で再生が始まらなかった")
        requirePlaybackProgress()
    }

    @MainActor
    func testSearchEmptyErrorRetryAndResults() throws {
        try launchApp()
        signInToStub()
        let tab = app.tabBars.buttons["Search"]
        require(tab, "検索タブが無い")
        tab.tap()

        // 検索欄は先頭を大文字にするので、初めから大文字で始めて入力の照合を成立させる。
        search("Zzznomatch")
        require(element("search.empty"), "該当なしが表示されなかった")

        server.shouldFailSearch = true
        clearSearch()
        search("Stub")
        require(element("search.error"), "検索の失敗が表示されなかった")

        server.shouldFailSearch = false
        let retry = app.buttons["Try Again"].firstMatch
        require(retry, "再試行ボタンが無い")
        retry.tap()
        require(element("search.result.Audio.\(StubJellyfinServer.firstTrackID)"), "再試行後に結果が出なかった")
    }

    @MainActor
    func testSignOutReturnsToLogin() throws {
        try launchApp()
        signInToStub()
        app.buttons["Account"].firstMatch.tap()

        let signOut = element("account.sign-out")
        require(signOut, "ログアウトが無い")
        if !signOut.isHittable { app.swipeUp() }
        signOut.tap()

        // 確認ダイアログの同名ボタンは、入口の識別子を除いて選ぶ。
        let confirm = app.buttons.matching(
            NSPredicate(format: "label == %@ AND identifier != %@", "Sign Out", "account.sign-out")
        ).firstMatch
        require(confirm, "確認ダイアログが出なかった")
        confirm.tap()

        require(element("jellyfin.login.continue"), "ログイン画面へ戻らなかった")
    }
}
