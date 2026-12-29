import XCTest

/// プレイヤーの状態切り替え、一覧の並べ替え、設定の保存、Quick Connect を代役サーバー相手に確かめる。
final class PlayerAndSettingsUITests: StubUITestCase {
    private let first = StubJellyfinServer.firstTrackID
    private let second = StubJellyfinServer.secondTrackID

    // MARK: - [UI-P1-1] シャッフルとリピート

    @MainActor
    func testShuffleAndRepeatThreeStates() throws {
        try launchApp()
        signInToStub()
        playStubAlbum()
        require(element("miniplayer.open"), "再生が始まらなかった")
        // 2 曲だけだと残りが 1 曲になり、並びの保持も復元も確かめられない。
        chooseMenuItem("Add to Queue", from: "track.menu.\(first)")
        chooseMenuItem("Add to Queue", from: "track.menu.\(second)")

        openFullPlayer()
        let queueMode = element("nowplaying.mode.queue")
        require(queueMode, "キューの切り替えが無い")
        queueMode.tap()
        let original = [second, first, second]
        requireUpcoming(original)

        let shuffle = app.buttons["queue.shuffle"]
        let repeatMode = app.buttons["queue.repeat"]
        requireMode(shuffle, value: "Off", isSelected: false)
        requireMode(repeatMode, value: "Off", isSelected: false)

        shuffle.tap()
        requireMode(shuffle, value: "On", isSelected: true)
        // 混ぜた順は実行ごとに変わるので、中身が過不足なく残ることだけを確かめる。
        let rows = upcomingRows
        let expected = original.map { "queue.upcoming.\($0)" }.sorted()
        waitUntil("シャッフルで待機中の曲が増減した") {
            Self.snapshots(of: rows).map(\.identifier).sorted() == expected
        }
        requireCurrentTrack(first)

        shuffle.tap()
        requireMode(shuffle, value: "Off", isSelected: false)
        requireUpcoming(original)
        requireCurrentTrack(first)

        for (value, isSelected) in [("All Songs", true), ("One Song", true), ("Off", false)] {
            repeatMode.tap()
            requireMode(repeatMode, value: value, isSelected: isSelected)
            requireCurrentTrack(first)
        }
        requireUpcoming(original)
        requirePlaybackProgress()
    }

    // MARK: - [UI-P1-2] アルバムの並べ替えと絞り込み

    @MainActor
    func testAlbumSortAndLocalFilter() throws {
        // 1 枚だけの小さな蔵書では並びの違いが出ないので、このテストだけ大きい方を使う。
        let large = try StubJellyfinServer(preset: .largeScale)
        let url = try large.start()
        defer { large.stop() }
        try launchApp()
        connect(to: url)
        require(element("jellyfin.login.username"), "代役サーバーに接続できなかった")
        signIn(password: StubJellyfinServer.password)
        requireHome()

        selectTab("Library")
        let entry = element("library.albums")
        require(entry, "アルバムの入口が無い")
        entry.tap()

        let titleOrder = large.library.albumsByName.map(\.id)
        requireAlbumOrder(.title, in: large.library)

        for order in [AlbumOrder.artist, .year] {
            choose(order.menuLabel, from: "Sort")
            requireAlbumOrder(order, in: large.library)
            let shown = visibleAlbumIDs()
            XCTAssertNotEqual(shown, Array(titleOrder.prefix(shown.count)), "タイトル順から並びが変わっていない")
        }
        choose(AlbumOrder.title.menuLabel, from: "Sort")
        requireAlbumOrder(.title, in: large.library)

        // 絞り込みは読み込み済みの一覧が対象なので、最初のページに入る作品名を使う。
        let target = try XCTUnwrap(large.library.albumsByName.first { $0.name == "Northbound 009" })
        search(target.name)
        waitUntil("絞り込みで 1 枚にならなかった") { self.visibleAlbumIDs() == [target.id] }

        submitSearch()
        clearSearch()
        // キーボードに隠れる分は生成されないことがあるので、先頭の段だけを比べる。
        waitUntil("絞り込みを消しても一覧が戻らなかった") {
            let shown = self.visibleAlbumIDs()
            return shown.count >= 2 && shown == Array(titleOrder.prefix(shown.count))
        }
    }

    // MARK: - [UI-P1-3] 歌詞の取得状態

    @MainActor
    func testLyricsStatesNotFoundErrorRetryAndSynced() throws {
        server.lyricsMode = .notFound
        try launchApp()
        signInToStub()
        playStubAlbum()
        openFullPlayer()

        let mode = element("nowplaying.mode.lyrics")
        require(mode, "歌詞の切り替えが無い")
        mode.tap()
        let missing = app.staticTexts["Lyrics Not Available"]
        require(missing, "歌詞なしの案内が出なかった")
        let retry = app.buttons["Try Again"]
        XCTAssertFalse(retry.exists, "歌詞なしが失敗として扱われた")

        server.lyricsMode = .synced
        server.shouldFailLyrics = true
        reopenLyrics(after: missing)
        require(retry, "歌詞の取得失敗が表示されなかった")
        XCTAssertFalse(missing.exists, "取得の失敗が歌詞なしとして扱われた")

        server.shouldFailLyrics = false
        retry.tap()
        let line = app.buttons["lyrics.line.0"]
        require(line, "再試行後に同期歌詞が出なかった")
        XCTAssertFalse(retry.exists, "再試行してもエラーが残った")
        let activeLines = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND selected == true", "lyrics.line."))
        waitUntil("現在の行が選択されなかった") { activeLines.count == 1 }
        // 文言の引用符は組版用の記号なので、手前までで照合する。
        let notice = app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@", "These lyrics have no timing information")
        ).firstMatch
        XCTAssertFalse(notice.exists, "同期歌詞に時間情報なしの案内が出た")

        server.lyricsMode = .unsynced
        reopenLyrics(after: line)
        require(notice, "時間情報なしの案内が出なかった")
        require(app.staticTexts["lyrics.line.0"], "同期なしの歌詞が出なかった")
        XCTAssertFalse(line.exists, "時刻の無い行が押せる")
    }

    // MARK: - [UI-P1-4] 設定の永続化

    @MainActor
    func testSettingsPersistAcrossRelaunch() throws {
        let quality = "account.quality.wifi"
        let style = "account.player-style"
        try launchApp()
        signInToStub()
        openAccount()
        requireSetting(quality, is: "High Quality")
        requireSetting(style, is: "Slide Up")

        // 保存の仕組みが違う 2 種類（再生の設定と `@AppStorage`）を 1 つずつ変える。
        choose("Lossless", from: quality)
        requireSetting(quality, is: "Lossless")
        scrollUntilHittable(element(style))
        choose("Expand from Mini Player", from: style)
        requireSetting(style, is: "Expand from Mini Player")

        try relaunch(keepingStorage: true)
        requireHome()
        openAccount()
        requireSetting(quality, is: "Lossless")
        requireSetting(style, is: "Expand from Mini Player")

        // 隔離した保存先を空にすれば既定値へ戻る。標準の保存先へ書いていれば、値が残って見つかる。
        try relaunch(keepingStorage: false)
        signInToStub()
        openAccount()
        requireSetting(quality, is: "High Quality")
        requireSetting(style, is: "Slide Up")
    }

    // MARK: - [UI-P2-1] Quick Connect

    @MainActor
    func testQuickConnectCancelRestartAndApprove() throws {
        try launchApp()
        connect(to: serverURL)
        let username = element("jellyfin.login.username")
        require(username, "代役サーバーに接続できなかった")
        // 接続直後はキーボードが入口を覆うので、空のまま送って下げる。
        username.tap()
        dismissKeyboardTutorial()
        username.typeText("\n")
        element("jellyfin.login.password").typeText("\n")
        // 残った場合も下の送りで入口を出せるので、下がり切るのを待つだけにする。
        _ = app.keyboards.firstMatch.waitForNonExistence(timeout: 5)

        let start = element("jellyfin.login.quick-connect")
        let code = element("jellyfin.quickconnect.code")
        scrollUntilHittable(start)
        start.tap()
        requireCode(StubJellyfinServer.quickConnectCode(attempt: 1), shownBy: code)

        let close = element("jellyfin.quickconnect.close")
        require(close, "Quick Connect を閉じるボタンが無い")
        close.tap()
        XCTAssertTrue(code.waitForNonExistence(timeout: Self.timeout), "取り消してもコードが残った")
        require(start, "取り消し後にログイン画面の入口へ戻らなかった")
        waitUntil("取り消し後もユーザー名の欄が使えない") { username.isEnabled }
        XCTAssertFalse(element("jellyfin.login.error").exists, "取り消しがエラーとして表示された")

        scrollUntilHittable(start)
        start.tap()
        requireCode(StubJellyfinServer.quickConnectCode(attempt: 2), shownBy: code)

        server.isQuickConnectApproved = true
        requireHome()
        let paths = server.requests.map(\.path)
        XCTAssertEqual(paths.filter { $0 == "/QuickConnect/Initiate" }.count, 2)
        XCTAssertEqual(paths.filter { $0 == "/Users/AuthenticateWithQuickConnect" }.count, 1)
    }

    // MARK: - 補助

    @MainActor private var upcomingRows: XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "queue.upcoming."))
    }

    /// 要素の木の順ではなく、画面の上からの順で比べる。
    @MainActor
    private func requireUpcoming(_ trackIDs: [String], file: StaticString = #filePath, line: UInt = #line) {
        let rows = upcomingRows
        let expected = trackIDs.map { "queue.upcoming.\($0)" }
        waitUntil("待機順が \(trackIDs) にならなかった", file: file, line: line) {
            Self.snapshots(of: rows).sorted { $0.frame.minY < $1.frame.minY }.map(\.identifier) == expected
        }
    }

    @MainActor
    private func requireMode(
        _ button: XCUIElement, value: String, isSelected: Bool,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        waitUntil("「\(value)」にならなかった", file: file, line: line) {
            button.exists && button.value as? String == value && button.isSelected == isSelected
        }
    }

    /// 曲は表示名で見分ける。value は VoiceOver が読むので、内部の ID が載っていないことも確かめる。
    @MainActor
    private func requireCurrentTrack(_ trackID: String, file: StaticString = #filePath, line: UInt = #line) {
        let name = trackID == first ? StubJellyfinServer.firstTrackName : StubJellyfinServer.secondTrackName
        let title = element("nowplaying.title")
        XCTAssertEqual(title.label, name, file: file, line: line)
        XCTAssertNotEqual(title.value as? String, trackID, "内部の ID が読み上げに出ている", file: file, line: line)
    }

    /// 読んでいる間に一覧が作り直されても失敗にせず、空を返して待ち直せるようにする。
    @MainActor
    private static func snapshots(of query: XCUIElementQuery) -> [any XCUIElementSnapshot] {
        (try? query.allElementsBoundByIndex.map { try $0.snapshot() }) ?? []
    }

    /// 段の中は左から、段どうしは上からの順で読む。
    @MainActor
    private func visibleAlbumIDs() -> [String] {
        let prefix = "album.card."
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
        return Self.snapshots(of: cards).sorted {
            // 文字の種類で高さが僅かに違っても、同じ段として扱う。
            abs($0.frame.minY - $1.frame.minY) > 20 ? $0.frame.minY < $1.frame.minY : $0.frame.minX < $1.frame.minX
        }.map { String($0.identifier.dropFirst(prefix.count)) }
    }

    /// 見えている並びが規則どおりで、先頭が蔵書全体の先頭であることを確かめる。
    /// 最初のページの中だけを並べ替える不具合は、蔵書全体と比べないと見つからない。
    @MainActor
    private func requireAlbumOrder(
        _ order: AlbumOrder, in library: StubLibrary, file: StaticString = #filePath, line: UInt = #line
    ) {
        let best = library.albumsByName.min(by: order.precedes)
        waitUntil("\(order.menuLabel) の順にならなかった", file: file, line: line) {
            let items = self.visibleAlbumIDs().compactMap { library.itemsByID[$0] }
            guard items.count >= 4, let head = items.first, let best else { return false }
            return !order.precedes(best, head) && zip(items, items.dropFirst()).allSatisfy(order.precedes)
        }
    }

    /// 歌詞は開いたときにだけ読むので、閉じて開き直す。前の表示が消える前に押すと読み直されない。
    @MainActor
    private func reopenLyrics(after previous: XCUIElement) {
        let mode = element("nowplaying.mode.lyrics")
        mode.tap()
        XCTAssertTrue(previous.waitForNonExistence(timeout: Self.timeout), "歌詞を閉じられなかった")
        mode.tap()
    }

    /// 値を持つ行は、選んだ値が共通の手順の「項目が消える」確認にも一致し得るので、表示名だけで項目を選ぶ。
    @MainActor
    private func choose(_ option: String, from identifier: String) {
        let menu = element(identifier)
        require(menu, "\(identifier) が無い")
        // 一覧を送ると並びの先頭が読めなくなるので、ここでは送らずに押せるまで待つ。
        waitUntil("\(identifier) を押せない") { menu.isHittable }
        menu.tap()
        let item = app.buttons.matching(NSPredicate(format: "label == %@", option)).firstMatch
        require(item, "\(identifier) に「\(option)」が無い")
        item.tap()
    }

    @MainActor
    private func openAccount() {
        app.buttons["Account"].firstMatch.tap()
        require(element("account.sign-out"), "アカウント画面が開かなかった")
    }

    @MainActor
    private func requireSetting(
        _ identifier: String, is value: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        let row = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@ AND value == %@", identifier, value)
        ).firstMatch
        XCTAssertTrue(
            row.waitForExistence(timeout: Self.timeout), "\(identifier) が「\(value)」でない", file: file, line: line)
    }

    @MainActor
    private func relaunch(keepingStorage: Bool) throws {
        // 保存の書き出し前に落とさないよう、いったん背面へ回してから終了する。
        XCUIDevice.shared.press(.home)
        let running: XCUIApplication = app
        waitUntil("アプリが背面に回らなかった") { running.state != .runningForeground }
        running.terminate()
        try launchApp(keepingStorage: keepingStorage)
    }

    @MainActor
    private func requireCode(
        _ expected: String, shownBy element: XCUIElement, file: StaticString = #filePath, line: UInt = #line
    ) {
        // 読み上げ用の値は 1 桁ずつ空白で区切られる。
        waitUntil("コード \(expected) が表示されなかった", file: file, line: line) {
            element.exists && (element.value as? String)?.filter { $0 != " " } == expected
        }
    }

    /// 画面外の要素は押せないので、押せるまで送る。
    @MainActor
    private func scrollUntilHittable(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        require(element, "操作する要素が無い", file: file, line: line)
        for _ in 0..<4 where !element.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(element.isHittable, "スクロールしても押せなかった", file: file, line: line)
    }
}

/// 画面の並べ替えの規則を、代役の蔵書に対して同じように適用する。
private enum AlbumOrder {
    case title, artist, year

    var menuLabel: String {
        switch self {
        case .title: "Title"
        case .artist: "Artists"
        case .year: "Release Year"
        }
    }

    func precedes(_ left: StubItem, _ right: StubItem) -> Bool {
        switch self {
        case .title:
            break
        case .artist:
            if left.artist != right.artist {
                return left.artist.localizedStandardCompare(right.artist) == .orderedAscending
            }
        case .year:
            if left.year != right.year { return left.year > right.year }
        }
        return left.name.localizedStandardCompare(right.name) == .orderedAscending
    }
}
