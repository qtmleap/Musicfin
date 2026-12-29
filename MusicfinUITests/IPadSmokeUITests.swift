import UIKit
import XCTest

/// iPad だけにある sidebar とミニプレイヤーの操作が通ることを、代役サーバー相手に確かめる。
/// iPhone の UI テストはタブの構成を前提にするので、2 列の画面だけの不具合はここでしか見つからない。
final class IPadSmokeUITests: StubUITestCase {
    /// sidebar に並ぶプレイリストが要るので、大きい方の蔵書を使う。
    override class var datasetPreset: StubJellyfinServer.DatasetPreset { .largeScale }

    /// 共通の起動手順は iPhone に限られているので、起動だけを差し替えて残りの手順を使い回す。
    private var padApp: XCUIApplication!
    override var app: XCUIApplication! { padApp }

    // MARK: - テスト

    @MainActor
    func testSidebarNavigatesAlbumsAndGenres() throws {
        try launchPadApp()
        signInToStub()
        for identifier in ["sidebar.home", "sidebar.albums", "sidebar.genres"] {
            require(sidebarRow(identifier), "\(identifier) が無い")
        }
        // 飾りの記号が読み上げに出ると、行が記号名で呼ばれる。
        for symbol in ["square.stack", "square.grid.3x3"] {
            XCTAssertFalse(app.cells[symbol].exists, "記号名 \(symbol) が行の名前に出ている")
        }
        // 記号名が無いことだけでは、名前ごと落ちた行を見逃す。
        for (identifier, label) in [("sidebar.albums", "Albums"), ("sidebar.playlists", "All Playlists")] {
            let row = sidebarRow(identifier)
            require(row, "\(identifier) が無い")
            XCTAssertEqual(row.label, label, "\(identifier) の名前が違う")
        }

        select("sidebar.albums")
        require(app.navigationBars["Albums"], "アルバム一覧が開かなかった")
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "album.card.")).firstMatch
        require(card, "アルバムが並ばなかった")

        // 詳細を開いたまま別の行を選んでも、前の画面が上に残らないことまで確かめる。
        card.tap()
        require(element("album.detail"), "アルバム詳細が開かなかった")
        select("sidebar.genres")
        require(app.navigationBars["Genres"], "ジャンル一覧が開かなかった")
        XCTAssertFalse(element("album.detail").exists, "前の詳細が残った")
        let genre = try XCTUnwrap(server.library.musicGenres.first)
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", genre.name)).firstMatch
        require(row, "ジャンルが並ばなかった")
        row.tap()
        require(app.navigationBars[genre.name], "ジャンルのアルバム一覧が開かなかった")
        require(card, "ジャンルのアルバムが並ばなかった")
    }

    /// 同じ種類の画面へ直接切り替えると、前のプレイリストの題名や曲が残りやすい。
    @MainActor
    func testSwitchingPlaylistsUpdatesDetail() throws {
        try launchPadApp()
        signInToStub()
        for playlist in server.library.playlists.prefix(2) {
            try openPlaylist(playlist)
        }
        // 一度開いた後に戻る切り替えも、同じように更新される。
        try openPlaylist(XCTUnwrap(server.library.playlists.first))
    }

    @MainActor
    func testMiniPlayerOpensLyricsAndQueueDirectly() throws {
        server.lyricsMode = .synced
        try launchPadApp()
        signInToStub()
        let playlist = try XCTUnwrap(server.library.playlists.first)
        try openPlaylist(playlist)
        element("album.play").tap()
        let playPause = element("miniplayer.play-pause")
        require(playPause, "ミニプレイヤーが出なかった")
        waitUntil("再生が始まらなかった") { playPause.label == "Pause" }
        // 狭い detail で操作を詰め込むと、曲名の幅が真っ先に無くなる。
        XCTAssertGreaterThanOrEqual(element("miniplayer.open").frame.width, 120, "曲名を読める幅が無い")

        openPlayer(from: "miniplayer.lyrics")
        waitUntil("歌詞の面で開かなかった") { self.isSelected("lyrics") && !self.isSelected("queue") }
        require(element("lyrics.line.0"), "歌詞が出なかった")
        closePadPlayer()

        openPlayer(from: "miniplayer.queue")
        waitUntil("キューの面で開かなかった") { self.isSelected("queue") && !self.isSelected("lyrics") }
        let next = try XCTUnwrap(server.library.tracksByContainer[playlist.id]?.dropFirst().first)
        require(element("queue.upcoming.\(next.id)"), "次の曲がキューに無い")

        // 引く操作を知らなくても閉じられるよう、見えるボタンからも閉じられることを確かめる。
        let close = element("nowplaying.close")
        require(close, "閉じるボタンが無い")
        XCTAssertEqual(close.label, "Close")
        waitUntil("閉じるボタンを押せない") { close.isHittable }
        close.tap()
        XCTAssertTrue(
            element("nowplaying.title").waitForNonExistence(timeout: Self.timeout), "ボタンで閉じられなかった")
    }

    @MainActor
    func testDownloadedRowAndPlaylistSheetDismiss() throws {
        try launchPadApp()
        signInToStub()
        select("sidebar.downloaded")
        require(element("downloaded.empty"), "ダウンロード済みが開かなかった")

        select("sidebar.playlists")
        let create = element("playlists.create")
        require(create, "作成の操作が無い")
        create.tap()
        let field = element("playlist.create.name")
        require(field, "作成のシートが出なかった")
        element("playlist.create.cancel").tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: Self.timeout), "シートを閉じられなかった")
    }

    // MARK: - 操作

    @MainActor
    private func launchPadApp() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "iPad の画面構成を前提にする")
        padApp = XCUIApplication()
        // 端末に残る実際のログイン状態を読みも消しもしないよう、アプリ側の保存先を丸ごと差し替える。
        padApp.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-UITestIsolatedSession"]
        padApp.launch()
    }

    /// 行の識別子は中の画像にも付くので、必ず 1 つだけある文字の側で選ぶ。
    @MainActor
    private func sidebarRow(_ identifier: String) -> XCUIElement {
        app.staticTexts.matching(identifier: identifier).firstMatch
    }

    @MainActor
    private func select(_ identifier: String) {
        let row = sidebarRow(identifier)
        require(row, "\(identifier) が無い")
        // 一覧の末尾はアカウントの行の下を通り抜ける。重なったまま押すとアカウント画面が開いてしまう。
        let account = app.buttons["sidebar.account"]
        for _ in 0..<3 where row.frame.maxY > account.frame.minY { sidebarRow("sidebar.albums").swipeUp() }
        waitUntil("\(identifier) を押せない") { row.isHittable && row.frame.maxY <= account.frame.minY }
        row.tap()
    }

    /// 題名だけが替わって曲が前のまま、という食い違いも見逃さない。
    @MainActor
    private func openPlaylist(_ playlist: StubItem) throws {
        select("sidebar.playlist.\(playlist.id)")
        let title = element("playlist.detail")
        waitUntil("詳細の題名が \(playlist.name) に替わらなかった") { title.exists && title.label == playlist.name }
        let track = try XCTUnwrap(server.library.tracksByContainer[playlist.id]?.first)
        require(element("playlist.track.\(track.id)"), "\(playlist.name) の曲が並ばなかった")
        let play = element("album.play")
        waitUntil("収録曲を再生できない") { play.exists && play.isEnabled }
    }

    @MainActor
    private func openPlayer(from identifier: String) {
        let button = element(identifier)
        require(button, "\(identifier) が無い")
        waitUntil("\(identifier) を押せない") { button.isHittable }
        button.tap()
        require(element("nowplaying.title"), "フルプレイヤーが開かなかった")
    }

    @MainActor
    private func isSelected(_ mode: String) -> Bool {
        let button = element("nowplaying.mode.\(mode)")
        return button.exists && button.isSelected
    }

    /// iPad で閉じる操作を受け付けるのは上端の 44 pt だけなので、割合ではなく safe area の直下を掴む。
    @MainActor
    private func closePadPlayer() {
        let title = element("nowplaying.title")
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
        for _ in 0..<3 where title.exists {
            top.withOffset(CGVector(dx: 0, dy: 40))
                .press(forDuration: 0.05, thenDragTo: top.withOffset(CGVector(dx: 0, dy: 500)))
            if title.waitForNonExistence(timeout: 5) { break }
        }
        XCTAssertFalse(title.exists, "フルプレイヤーを閉じられなかった")
    }
}
