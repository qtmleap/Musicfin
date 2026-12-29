import XCTest

/// 画面をまたぐ操作の結果を、代役サーバーに届いた要求と突き合わせて確かめる。
final class FunctionalJourneyUITests: StubUITestCase {
    private let first = StubJellyfinServer.firstTrackID
    private let second = StubJellyfinServer.secondTrackID

    // MARK: - [UI-P0-1] キュー

    @MainActor
    func testQueueInsertionOrderAndDuplicateTrackJump() throws {
        try launchApp()
        signInToStub()
        playStubAlbum()
        require(element("miniplayer.open"), "再生が始まらなかった")

        // 同じ曲を前後に挟み、位置の取り違えが並びの違いとして現れるようにする。
        chooseMenuItem("Play Next", from: "track.menu.\(first)")
        chooseMenuItem("Add to Queue", from: "track.menu.\(first)")
        chooseMenuItem("Add to Queue", from: "track.menu.\(second)")

        openFullPlayer()
        showQueue()
        requireUpcoming([first, second, first, second])

        // 2 つ目の同じ曲を選ぶ。最初の出現へ飛ぶ不具合なら、後ろに 3 曲残る。
        upcomingRows.matching(identifier: "queue.upcoming.\(first)").element(boundBy: 1).tap()
        requireUpcoming([second])
        requireCurrentTrack(first, named: StubJellyfinServer.firstTrackName)

        upcomingRows.firstMatch.tap()
        requireUpcoming([])
        require(app.staticTexts["Nothing Up Next"], "空のキューの案内が出なかった")
        requireCurrentTrack(second, named: StubJellyfinServer.secondTrackName)
        requirePlaybackProgress()
    }

    // MARK: - [UI-P0-2] お気に入り

    @MainActor
    func testFavoriteStaysInSyncAcrossScreensAndRollsBack() throws {
        // 一覧が空だと引き下げ更新の起点が無いので、別の曲を 1 件入れておく。
        server.favoriteIDs = [second]
        try launchApp()
        signInToStub()

        // アルバム詳細で登録する。
        openStubAlbum()
        requireMenuItem("Remove from Favorites", in: "track.menu.\(second)")
        chooseMenuItem("Add to Favorites", from: "track.menu.\(first)")
        requireFavoriteRequests(["POST \(first)"])

        // 検索に映り、そこから開いたフルプレイヤーで解除する。
        selectTab("Search")
        search("Stub")
        submitSearch()
        requireSearchMenuItem("Remove from Favorites", in: "search.menu.\(first)")
        element("search.result.Audio.\(first)").tap()
        openFullPlayer()
        let heart = element("nowplaying.favorite")
        requireLabel("Remove from Favorites", of: heart)
        heart.tap()
        requireLabel("Add to Favorites", of: heart)
        requireFavoriteRequests(["POST \(first)", "DELETE \(first)"])
        closeFullPlayer()

        // 解除が検索へ戻り、登録し直すと更新後のお気に入り一覧に載る。
        chooseMenuItem("Add to Favorites", from: "search.menu.\(first)")
        requireFavoriteRequests(["POST \(first)", "DELETE \(first)", "POST \(first)"])
        openFavorites()
        pullToRefresh()
        let row = element("track-list.track.\(first)")
        require(row, "登録した曲がお気に入りに載らなかった")
        require(element("track-list.track.\(second)"), "元からのお気に入りが消えた")

        // 失敗した解除は取り消され、他の画面にも登録済みのまま映る。
        server.shouldFailFavorite = true
        chooseMenuItem("Remove from Favorites", from: "track-list.menu.\(first)")
        requireFavoriteRequests(["POST \(first)", "DELETE \(first)", "POST \(first)", "DELETE \(first)"])
        require(row, "失敗した解除で一覧から消えたままになった")
        XCTAssertEqual(server.favoriteIDs, [first, second])
        selectTab("Home")
        requireMenuItem("Remove from Favorites", in: "track.menu.\(first)")

        // 復旧後の解除は、もう一度だけ送られて全画面に届く。
        server.shouldFailFavorite = false
        chooseMenuItem("Remove from Favorites", from: "track.menu.\(first)")
        requireFavoriteRequests([
            "POST \(first)", "DELETE \(first)", "POST \(first)", "DELETE \(first)", "DELETE \(first)",
        ])
        requireMenuItem("Add to Favorites", in: "track.menu.\(first)")
        selectTab("Library")
        XCTAssertTrue(row.waitForNonExistence(timeout: Self.timeout), "解除した曲が一覧に残った")
        require(element("track-list.track.\(second)"), "関係のない曲まで消えた")
        XCTAssertEqual(server.favoriteIDs, [second])
    }

    // MARK: - [UI-P0-3] 取得の失敗

    @MainActor
    func testHomePartialFailureAndSongsFailureRecoverByRetry() throws {
        server.favoriteIDs = [second]
        server.shouldFailHomeFeed = true
        server.shouldFailSongs = true
        try launchApp()
        signInToStub()

        // 失敗した区分だけが欠け、取得できた作品は見えたままになる。
        require(element("home.top-pick.\(StubJellyfinServer.albumID)"), "取得できた作品まで消えた")
        let homeError = element("home.error")
        scrollUntilHittable(homeError.buttons["Try Again"])
        XCTAssertFalse(element("home.track.\(second)").exists, "失敗したはずの一覧が出ている")

        server.shouldFailHomeFeed = false
        homeError.buttons["Try Again"].tap()
        XCTAssertTrue(homeError.waitForNonExistence(timeout: Self.timeout), "再試行してもホームのエラーが残った")
        require(element("home.track.\(second)"), "再試行後にお気に入りの曲が出なかった")
        XCTAssertTrue(
            element("home.album.\(StubJellyfinServer.albumID)").exists
                || element("home.top-pick.\(StubJellyfinServer.albumID)").exists, "再試行で取得済みの作品が消えた")

        selectTab("Library")
        let songs = element("library.songs")
        require(songs, "曲の入口が無い")
        songs.tap()
        let songsError = element("songs.error")
        require(songsError, "曲一覧の失敗が表示されなかった")
        XCTAssertEqual(songRows.count, 0, "失敗したのに曲が出ている")

        server.shouldFailSongs = false
        songsError.buttons["Try Again"].tap()
        XCTAssertTrue(songsError.waitForNonExistence(timeout: Self.timeout), "再試行しても曲一覧のエラーが残った")
        let rows = songRows
        waitUntil("再試行後に 2 曲が並ばなかった") { rows.count == 2 }

        // 行は曲の ID を公開していないので、先頭から再生し、プレイヤーの曲名とキューの ID で中身と並びを確かめる。
        rows.element(boundBy: 0).tap()
        openFullPlayer()
        require(element("nowplaying.title"), "フルプレイヤーが開かなかった")
        requireCurrentTrack(first, named: StubJellyfinServer.firstTrackName)
        showQueue()
        requireUpcoming([second])
    }

    // MARK: - [UI-P0-4] 戻る先

    /// 詳細が経路に載っていないと、上に積んだアーティストから戻るときに詳細を飛ばしてしまう。
    @MainActor
    func testBackFromArtistReturnsToAlbumDetail() throws {
        try launchApp()
        signInToStub()

        openStubAlbum()
        openArtistAndReturnToAlbum()
        goBack()
        XCTAssertTrue(element("album.detail").waitForNonExistence(timeout: Self.timeout), "ホームへ戻らなかった")
        require(element("home.top-pick.\(StubJellyfinServer.albumID)"), "ホームへ戻らなかった")

        // 一覧を挟んで深く積んだ経路でも、一段ずつ戻る。
        selectTab("Library")
        let albums = element("library.albums")
        require(albums, "アルバムの入口が無い")
        albums.tap()
        let card = element("album.card.\(StubJellyfinServer.albumID)")
        require(card, "アルバムが並ばなかった")
        card.tap()
        require(element("album.detail"), "アルバム詳細が開かなかった")
        openArtistAndReturnToAlbum()
        goBack()
        require(card, "アルバム一覧へ戻らなかった")
    }

    // MARK: - 補助

    @MainActor
    private func openArtistAndReturnToAlbum(file: StaticString = #filePath, line: UInt = #line) {
        let artist = element("album.artist")
        require(artist, "アーティストへの導線が無い", file: file, line: line)
        waitUntil("アーティスト名を押せない", file: file, line: line) { artist.isHittable }
        artist.tap()
        let loaded = element("artist.detail.loaded")
        require(loaded, "アーティスト詳細が開かなかった", file: file, line: line)
        goBack()
        XCTAssertTrue(
            loaded.waitForNonExistence(timeout: Self.timeout), "アーティスト詳細が閉じなかった", file: file, line: line)
        let title = element("album.detail")
        require(title, "アルバム詳細を飛ばして戻った", file: file, line: line)
        XCTAssertEqual(title.label, StubJellyfinServer.albumName, file: file, line: line)
    }

    @MainActor
    private func goBack() {
        let back = app.navigationBars.buttons.firstMatch
        require(back, "戻るボタンが無い")
        waitUntil("戻るボタンを押せない") { back.isHittable }
        back.tap()
    }

    @MainActor private var upcomingRows: XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "queue.upcoming."))
    }

    /// 行末のメニューも同じ識別子になるので、曲名で行の本体だけに絞る。
    @MainActor private var songRows: XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier == %@ AND label BEGINSWITH %@", "song.row", "Stub Track"))
    }

    @MainActor
    private func showQueue() {
        let queue = element("nowplaying.mode.queue")
        require(queue, "キューの切り替えが無い")
        queue.tap()
    }

    /// 曲は表示名で見分ける。value は VoiceOver が読むので、内部の ID ではなく再生状態であることも確かめる。
    @MainActor
    private func requireCurrentTrack(
        _ trackID: String, named name: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        let title = element("nowplaying.title")
        XCTAssertEqual(title.label, name, file: file, line: line)
        let value = title.value as? String ?? ""
        XCTAssertNotEqual(value, trackID, "内部の ID が読み上げに出ている", file: file, line: line)
        XCTAssertTrue(["Playing", "Paused"].contains(value), "再生状態ではない: \(value)", file: file, line: line)
    }

    /// iOS 26 の検索中はナビゲーションバーが無く、`requireMenuItem` の閉じ方が使えない。
    /// 行末から開くメニューが届かない左端を押して閉じる。
    @MainActor
    private func requireSearchMenuItem(
        _ label: String, in identifier: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        let menu = element(identifier)
        require(menu, "\(identifier) が無い", file: file, line: line)
        waitUntil("\(identifier) を押せない", file: file, line: line) { menu.isHittable }
        menu.tap()
        let item = app.buttons[label].firstMatch
        require(item, "\(identifier) に「\(label)」が無い", file: file, line: line)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.5)).tap()
        XCTAssertTrue(
            item.waitForNonExistence(timeout: Self.timeout), "メニューが閉じなかった", file: file, line: line)
    }

    /// 件数と並びをまとめて比べる。要素の木の順ではなく、画面の上からの順で読む。
    @MainActor
    private func requireUpcoming(_ trackIDs: [String], file: StaticString = #filePath, line: UInt = #line) {
        let rows = upcomingRows
        let expected = trackIDs.map { "queue.upcoming.\($0)" }
        waitUntil("待機順が \(trackIDs) にならなかった", file: file, line: line) {
            guard let snapshots = try? rows.allElementsBoundByIndex.map({ try $0.snapshot() }) else { return false }
            return snapshots.sorted { $0.frame.minY < $1.frame.minY }.map(\.identifier) == expected
        }
    }

    /// 届いた要求を先頭から全件比べ、余分な送信も失敗として見つける。
    @MainActor
    private func requireFavoriteRequests(
        _ expected: [String], file: StaticString = #filePath, line: UInt = #line
    ) {
        guard let server else { return XCTFail("代役サーバーが無い", file: file, line: line) }
        waitUntil("お気に入りの更新が届かなかった", file: file, line: line) {
            server.favoriteRequests.count >= expected.count
        }
        XCTAssertEqual(server.favoriteRequests, expected, file: file, line: line)
    }

    @MainActor
    private func requireLabel(
        _ label: String, of element: XCUIElement, file: StaticString = #filePath, line: UInt = #line
    ) {
        waitUntil("「\(label)」にならなかった", file: file, line: line) {
            element.exists && element.isEnabled && element.label == label
        }
    }

    @MainActor
    private func openFavorites() {
        selectTab("Library")
        let entry = element("library.favorites")
        require(entry, "お気に入りの入口が無い")
        entry.tap()
        require(element("track-list.track.\(second)"), "お気に入りが開かなかった")
    }

    @MainActor
    private func pullToRefresh() {
        let start = element("track-list.track.\(second)").coordinate(
            withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 400)))
    }

    /// 遅延生成の一覧では画面外の要素がまだ存在しないので、現れて押せるまで送る。
    @MainActor
    private func scrollUntilHittable(_ element: XCUIElement) {
        for _ in 0..<6 {
            if element.waitForExistence(timeout: 3), element.isHittable { return }
            app.swipeUp()
        }
        XCTFail("スクロールしても要素が現れなかった")
    }
}
