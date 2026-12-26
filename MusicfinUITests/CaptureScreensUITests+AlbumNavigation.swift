import Foundation
import XCTest

extension CaptureScreensUITests {
    /// Library の album item ID から参照作品を直接開き、検索結果の並びには依存しない。
    @MainActor
    func openCosmicAlbum() -> XCUIElement? {
        guard let parentID = replyItem()?.parentID, parentID == Self.cosmicAlbumID else {
            XCTFail("Reply の親アルバム ID が参照作品と一致しなかった")
            return nil
        }
        let albumCard = app.buttons["album.card.\(Self.cosmicAlbumID)"]
        if !albumCard.exists {
            if isIPadCapture {
                padSidebarRow("sidebar.albums").tap()
            } else if app.buttons["library.account"].exists {
                app.buttons["library.albums"].tap()
            }
            // 検索タブ（role: .search）から来た場合はタブバーが折り畳まれておりここでは
            // Library へ遷移できないため、何もせず後続の exact ID 検索フォールバックに任せる。
        }
        if !albumCard.waitForExistence(timeout: 10) {
            let search = listSearchField
            if search.waitForExistence(timeout: 5) {
                search.tap()
                dismissKeyboardTutorial()
                search.tap()
                search.typeText(Self.cosmicReferenceTitle + "\n")
            }
        }
        if albumCard.waitForExistence(timeout: 20) {
            albumCard.tap()
        } else {
            // Library はページング済み範囲だけを絞り込むため、後方の参照作品は exact ID の Search 結果から開く。
            selectTab("検索")
            guard let album = apiItem(id: parentID),
                openSearchResult(
                    query: album.name,
                    identifier: "search.result.MusicAlbum.\(parentID)",
                    detailIdentifier: "album.detail"
                )
            else {
                XCTFail("Library または Search に Reply の親アルバムが無かった: \(parentID)")
                return nil
            }
        }
        guard app.staticTexts["album.detail"].waitForExistence(timeout: 20) else {
            XCTFail("Reply の親アルバム詳細へ遷移しなかった: \(parentID)")
            return nil
        }
        return waitForLoadedAlbumDetail()
    }

    /// 収録曲が 2 曲以上あるアルバムを探して開き、その詳細の「再生」を返す。
    /// `queue` の待機曲は「再生した曲より後ろに曲があること」でしか作れないので、曲数は**開いて数える**。
    /// 一覧のカードからは曲数が読めず、名前や並び順から推測すると 1 曲のアルバムを引いたときに黙って空になる。
    /// 見つからなければ `nil` を返すが、**その場合も先頭のアルバム詳細を開いた状態で返す**。
    /// 呼び出し側はそこの「再生」で従来どおり 4 画面を撮り切れる（撮影を落とさないためのフォールバック）。
    @MainActor
    private func openAlbumWithUpcomingTracks(maxAlbums: Int = 6) -> XCUIElement? {
        guard goBackToAlbums() else {
            XCTFail("アルバム一覧へ戻れず、再生元のアルバムを選べなかった")
            return nil
        }
        // 再生した 1 曲目の後ろに 1 曲でも残れば待機曲が出る。
        if let play = openAlbum(minimumTracks: 2, maxAlbums: maxAlbums) { return play }
        XCTFail("収録曲が 2 曲以上のアルバムが見つからず、queue に待機曲を出せない")
        // 見つからなくても 4 画面は撮り切る。空の `queue` でも、撮れない 4 枚より欠落が少ない。
        return nil
    }

    /// 曲行が `minimumTracks` 以上あるアルバムを開き、その詳細の「再生」を返す。
    /// アルバム一覧に居ることが前提。見つからなければ**先頭のアルバムを開いたうえで** nil を返すので、
    /// 呼び出し側は撮影を諦めずに済む。デモサーバーの中身は変わり得るので、条件を満たす保証はない。
    @MainActor
    private func openAlbum(minimumTracks: Int, maxAlbums: Int = 8) -> XCUIElement? {
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "album.card."))
        // 先頭も候補に入れる。1 曲だと分かっていても、決め打ちにすると撮影データが変わったとき黙ってずれる。
        for index in 0..<min(cards.count, maxAlbums) {
            let card = cards.element(boundBy: index)
            guard card.exists else { break }
            card.tap()
            if let play = waitForLoadedAlbumDetail(),
                app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "album.track.")).count
                    >= minimumTracks
            {
                return play
            }
            guard goBackToAlbums() else { return nil }
        }

        let first = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "album.card.")).firstMatch
        if first.exists {
            first.tap()
            _ = waitForLoadedAlbumDetail()
        }
        return nil
    }

    /// アルバム詳細が開き、収録曲の読込が終わって「再生」が押せるようになるまで待つ。
    /// 読込中は「再生」が無効で曲行も 0 件なので、ここを待たずに数えると 2 曲以上でも 1 曲以下に見える。
    @MainActor
    private func waitForLoadedAlbumDetail() -> XCUIElement? {
        guard app.staticTexts["album.detail"].waitForExistence(timeout: 20) else { return nil }
        let play = app.buttons.matching(identifier: "album.play").firstMatch
        guard play.waitForExistence(timeout: 10) else { return nil }
        _ = XCTWaiter.wait(
            for: [expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: play)],
            timeout: 20)
        return play.isEnabled ? play : nil
    }

    /// アルバム詳細からアルバム一覧へ戻す。既に一覧なら何もしない。
    @MainActor
    private func goBackToAlbums() -> Bool {
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "album.card.")).firstMatch
        var attempts = 0
        while !cards.exists, attempts < 3 {
            let back = app.navigationBars.buttons.firstMatch
            guard back.exists else { break }
            back.tap()
            attempts += 1
            settle()
        }
        return cards.waitForExistence(timeout: 10)
    }
}
