import XCTest

/// 続きのページを送らなくても、索引から曲一覧の後ろの頭文字へ行けることを確かめる。
final class SongsIndexJumpUITests: StubUITestCase {
    override class var datasetPreset: StubJellyfinServer.DatasetPreset { .largeScale }

    // MARK: - [FE-OPUS-P1-04] まだ読み込んでいない頭文字への移動

    @MainActor
    func testIndexJumpsToUnloadedLetterAndBack() throws {
        let tracks = server.library.tracksByName
        let position = try XCTUnwrap(tracks.firstIndex { $0.name.hasPrefix("Undertow ") })
        XCTAssertGreaterThan(position, 100, "最初のページに入っていると、飛んだことを確かめられない")

        try launchApp()
        signInToStub()
        selectTab("Library")
        let entry = element("library.songs")
        require(entry, "曲の入口が無い")
        entry.tap()

        let first = songRow(startingWith: "A Song ")
        require(first, "先頭のページが並ばなかった")
        let index = app.buttons["songs.index.U"]
        require(index, "読み込んでいない頭文字が索引に無い")
        XCTAssertFalse(songRow(startingWith: "Undertow ").exists)

        let requests = itemRequestCount
        index.tap()
        let target = songRow(startingWith: tracks[position].name)
        waitUntil("区分の先頭の曲へ移動しなかった") { target.exists && target.isHittable }
        XCTAssertFalse(first.exists, "先頭の一覧が残っている")
        // 続きを 1 ページずつ読んで届いたのでは、大きな蔵書で待たされる。
        XCTAssertLessThan(itemRequestCount - requests, position / 100, "間のページをすべて読んでいる")

        app.buttons["songs.index.A"].tap()
        waitUntil("読み込み済みの頭文字へ戻らなかった") { first.exists && first.isHittable }
    }

    /// 該当する曲が無い頭文字でも空の画面にせず、次の区分を見せる。
    @MainActor
    func testIndexWithoutMatchesShowsNearestSection() throws {
        try launchApp()
        signInToStub()
        selectTab("Library")
        let entry = element("library.songs")
        require(entry, "曲の入口が無い")
        entry.tap()
        let index = app.buttons["songs.index.Q"]
        require(index, "読み込んでいない頭文字が索引に無い")
        index.tap()
        let nearest = songRow(startingWith: "Return Ticket ")
        waitUntil("次の区分が出なかった") { nearest.exists && nearest.isHittable }
    }

    private var itemRequestCount: Int { server.requests.count { $0.path == "/Items" } }

    @MainActor
    private func songRow(startingWith name: String) -> XCUIElement {
        app.buttons.matching(
            NSPredicate(format: "identifier == %@ AND label BEGINSWITH %@", "song.row", name)
        ).firstMatch
    }
}
