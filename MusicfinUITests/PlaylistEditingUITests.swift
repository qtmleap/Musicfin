import XCTest

/// プレイリストの作成・追加・並べ替え・削除・改名が、サーバーの状態まで届くことを確かめる。
final class PlaylistEditingUITests: StubUITestCase {
    private let first = StubJellyfinServer.firstTrackID
    private let second = StubJellyfinServer.secondTrackID

    // MARK: - テスト

    @MainActor
    func testCreatePlaylistAndAddTracksFromAlbum() throws {
        try launchApp()
        signInToStub()
        openPlaylists()
        element("playlists.create").tap()
        enter("Road Trip", into: "playlist.create.name")
        element("playlist.create.confirm").tap()
        waitUntil("作成がサーバーに届かなかった") { self.server.storedPlaylists.map(\.name) == ["Road Trip"] }
        let id = try XCTUnwrap(server.storedPlaylists.first?.id)
        require(element("playlist.row.\(id)"), "作成したプレイリストが一覧に無い")

        selectTab("Home")
        openStubAlbum()
        for (index, track) in [first, second].enumerated() {
            chooseMenuItem("Add to a Playlist…", from: "track.menu.\(track)")
            let row = element("playlist.picker.row.\(id)")
            require(row, "追加先の一覧に出ない")
            row.tap()
            XCTAssertTrue(row.waitForNonExistence(timeout: Self.timeout), "追加先のシートが閉じなかった")
            waitUntil("追加がサーバーに届かなかった") { self.trackIDs(of: id).count == index + 1 }
        }
        XCTAssertEqual(trackIDs(of: id), [first, second])
    }

    @MainActor
    func testReorderDeleteRenameAndDeletePlaylist() throws {
        let id = server.seedPlaylist(name: "Road Trip", trackIDs: [first, second])
        try launchApp()
        signInToStub()
        openPlaylist(id)

        element("playlist.edit").tap()
        require(element("playlist.edit.done"), "編集に入れなかった")
        let handles = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Reorder"))
        waitUntil("並べ替えのつまみが出なかった") { handles.count == 2 }
        let above = handles.element(boundBy: 0).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
        handles.element(boundBy: 1).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.6, thenDragTo: above, withVelocity: .slow, thenHoldForDuration: 0.5)
        waitUntil("並べ替えがサーバーに届かなかった") { self.trackIDs(of: id) == [self.second, self.first] }

        deleteFirstRow()
        waitUntil("削除がサーバーに届かなかった") { self.trackIDs(of: id) == [self.first] }

        element("playlist.rename").tap()
        let field = app.alerts.textFields.firstMatch
        require(field, "名前の入力が出なかった")
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        let erase = String(repeating: XCUIKeyboardKey.delete.rawValue, count: enteredText(of: field).count)
        field.typeText(erase + "Night Drive")
        app.alerts.buttons["Save"].tap()
        waitUntil("改名がサーバーに届かなかった") { self.server.storedPlaylists.map(\.name) == ["Night Drive"] }
        element("playlist.edit.done").tap()

        // 引き下げて取り直しても、編集の結果が残る。
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
        let title = element("playlist.detail")
        waitUntil("改名が画面に残らなかった") { title.exists && title.label == "Night Drive" }
        require(element("playlist.track.\(first)"), "残した曲が無い")
        XCTAssertFalse(element("playlist.track.\(second)").exists, "消した曲が戻った")

        element("playlist.edit").tap()
        element("playlist.delete").tap()
        // ツールバーのゴミ箱も同じ名前なので、識別子で除く。
        let confirm = app.buttons.matching(
            NSPredicate(format: "label == %@ AND identifier != %@", "Delete Playlist", "playlist.delete")
        ).firstMatch
        require(confirm, "削除の確認が出なかった")
        confirm.tap()
        waitUntil("削除がサーバーに届かなかった") { self.server.storedPlaylists.isEmpty }
        XCTAssertTrue(element("playlist.row.\(id)").waitForNonExistence(timeout: Self.timeout), "一覧に残った")
    }

    @MainActor
    func testRejectedEditHidesEditButton() throws {
        let id = server.seedPlaylist(name: "Shared", trackIDs: [first, second])
        server.readOnlyPlaylistIDs = [id]
        try launchApp()
        signInToStub()
        openPlaylist(id)

        element("playlist.edit").tap()
        deleteFirstRow()
        require(element("app.toast.error"), "権限が無いことを知らせなかった")
        XCTAssertTrue(element("playlist.edit").waitForNonExistence(timeout: Self.timeout), "編集の操作が残った")
        require(element("playlist.track.\(first)"), "断られた削除が画面に反映された")
        XCTAssertEqual(trackIDs(of: id), [first, second])
    }

    @MainActor
    func testAddToPlaylistShowsLoadErrorAndRecoversOnRetry() throws {
        try launchApp()
        signInToStub()
        openStubAlbum()
        require(element("album.track.\(first)"), "曲が並ばなかった")

        server.isOffline = true
        chooseMenuItem("Add to a Playlist…", from: "track.menu.\(first)")
        let error = element("playlist.picker.error")
        require(error, "読み込みの失敗を知らせなかった")
        let retry = app.buttons["Try Again"].firstMatch
        require(retry, "やり直す操作が無い")

        let id = server.seedPlaylist(name: "Road Trip", trackIDs: [])
        server.isOffline = false
        retry.tap()
        require(element("playlist.picker.row.\(id)"), "やり直しても追加先が出ない")
        XCTAssertFalse(error.exists, "失敗の表示が残った")
    }

    // MARK: - 操作

    private func trackIDs(of playlistID: String) -> [String] {
        server.storedPlaylists.first { $0.id == playlistID }?.entries.map(\.trackID) ?? []
    }

    @MainActor
    private func openPlaylists() {
        selectTab("Library")
        let entry = element("library.playlists")
        require(entry, "プレイリストの入口が無い")
        entry.tap()
    }

    @MainActor
    private func openPlaylist(_ id: String) {
        openPlaylists()
        let row = element("playlist.row.\(id)")
        require(row, "プレイリストが一覧に無い")
        row.tap()
        require(element("playlist.track.\(first)"), "曲が並ばなかった")
    }

    /// 編集モードの削除は、赤い記号と「Delete」の 2 段階。
    @MainActor
    private func deleteFirstRow() {
        // UIKit の編集モードの記号はボタンではなく画像として現れる。
        let control = app.images.matching(identifier: "minus.circle.fill").firstMatch
        require(control, "削除の記号が無い")
        // 画像の要素は押せる扱いにならないことがあるので、座標で押す。
        control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let confirm = app.buttons["Delete"].firstMatch
        require(confirm, "削除の確定が出なかった")
        confirm.tap()
    }
}
