import XCTest

/// 250 アルバム・2,500 曲の蔵書で主要な操作の負荷を測り、結果の正しさも同時に確かめる。
/// 所要には XCUITest の待機と要素照会も含まれるので、実機の体感ではなく同じ環境どうしの比較に使う。
final class PerformanceLoadUITests: StubUITestCase {
    override class var datasetPreset: StubJellyfinServer.DatasetPreset { .largeScale }

    /// アプリが 1 回に要求するアルバムと曲の件数。
    private static let pageSize = 100
    /// 操作 1 回の所要（ms）の上限。XCUITest の遅れだけで 1〜3 秒掛かるため、製品としての目標値ではなく、
    /// 画面が固まるほどの後退だけを拾う値にしている。目標値との比較は記録した数値で行う。
    private static let medianCeiling = 6_000.0
    /// 最後の 1 文字で結果の先頭が入れ替わる組にして、打つ前の古い表示を完了と数えないようにする。
    private static let broadTerm = "Undertow "
    private static let narrowTerm = "Undertow 1"

    /// 既定の `.fast` は 1 回に 15 行ほどしか進まない。約 65 行進み、かつ短すぎて無視されない速さを実測で選んだ
    /// （12,000 では操作として認識されなかった）。
    private static let fling = XCUIGestureVelocity(rawValue: 7_000)

    private let clock = ContinuousClock()
    private var latencies: [String: [Double]] = [:]
    /// `measure` の中で進める周回。同じ作品を開き直して初回の読み込みを測り損ねないために使う。
    private var cycle = 0

    // MARK: - [PERF-P0-1] 連続スクロール

    @MainActor
    func testLargeLibraryContinuousScrollTelemetry() throws {
        try launchApp()
        signInToStub()

        // 1 つのテストで計測できる区間は 1 つなので、アルバムは全ページを読めることの確認に留める。
        // 先頭のページはホームと共有していて取得済みのことがあるので、続きの 2 ページだけを数える。
        let albumRequests = itemRequestCount
        openLibrary("library.albums")
        require(anyElement(prefix: "album.card."), "アルバムが並ばなかった")
        let lastPage = server.library.albumsByName.dropFirst(Self.pageSize * 2).map { "album.card.\($0.id)" }
        // 1 枚ずつ識別子を読むと送るたびに数秒掛かるので、1 回の照会で済ませる。
        let deepCard = app.buttons.matching(NSPredicate(format: "identifier IN %@", lastPage)).firstMatch
        scroll(upTo: 30, until: { deepCard.exists })
        XCTAssertGreaterThanOrEqual(itemRequestCount - albumRequests, 2, "アルバムの続きを読んでいない")
        goBack()

        let songRequests = itemRequestCount
        openLibrary("library.songs")
        require(songRows.firstMatch, "曲が並ばなかった")
        var metrics = [XCTOSSignpostMetric.scrollingAndDecelerationMetric] + resourceMetrics
        if #available(iOS 26, *) { metrics.append(XCTHitchMetric(application: app)) }
        measure(metrics: metrics, options: options()) {
            // 上へ戻さず続きへ送り、どの周回にも次ページの取得と並べ直しを含める。
            for _ in 0..<5 { app.swipeUp(velocity: Self.fling) }
        }

        let pages = itemRequestCount - songRequests
        XCTAssertGreaterThanOrEqual(pages, 4, "スクロール中に続きのページを読んでいない")
        // 要求だけ届いて表示へ反映されない不具合を見逃さないよう、画面の行が 2 ページ目以降であることも見る。
        let rows = songRows
        let label = rows.element(boundBy: rows.count - 1).label
        let position = try XCTUnwrap(server.library.tracksByName.firstIndex { label.hasPrefix($0.name) })
        XCTAssertGreaterThan(position, Self.pageSize, "2 ページ目以降の曲が表示されていない")
        report("scroll", notes: ["songPages=\(pages)", "deepestVisibleSong=\(position + 1)"])
    }

    // MARK: - [PERF-P0-2] タブ切り替えとアルバム

    @MainActor
    func testRapidTabSwitchAndAlbumOpenTelemetry() throws {
        try launchApp()
        signInToStub()
        let albums = server.library.albums.reversed().map(\.id)
        let home = anyElement(prefix: "home.top-pick.")
        let library = app.buttons["library.songs"]

        measure(metrics: [XCTClockMetric()] + resourceMetrics, options: options()) {
            for _ in 0..<2 {
                switchTab(to: "New", showing: anyElement(prefix: "album.card."))
                switchTab(to: "Radio", showing: anyElement(prefix: "radio.track."))
                switchTab(to: "Library", showing: library)
                switchTab(to: "Search", showing: element("search.root"))
                // 検索タブの間は他のタブが畳まれるので、残っている直前のタブを経由して戻る。
                switchTab(to: "Library", showing: library)
                switchTab(to: "Home", showing: home)
            }
            // 何も起きない操作の所要を並べて残し、上の値に含まれる XCUITest 自体の遅れを見積もれるようにする。
            record("tab.control", { app.tabBars.buttons["Home"].tap() }, until: { home.exists })

            selectTab("New")
            for offset in 0..<3 {
                let id = albums[cycle * 3 + offset]
                openAlbum(id, recording: "album.first")
                openAlbum(id, recording: "album.revisit")
            }
            selectTab("Home")
            cycle += 1
        }

        // 捨てられる 1 周目も含めた 4 周分。
        XCTAssertEqual(latencies["tab"]?.count, 48)
        XCTAssertEqual(latencies["album.first"]?.count, 12)
        XCTAssertEqual(latencies["album.revisit"]?.count, 12)
        report("tab-album")
    }

    // MARK: - [PERF-P0-3] 検索と絞り込み

    @MainActor
    func testLargeLibrarySearchAndLocalFilterTelemetry() throws {
        let expected = try XCTUnwrap(server.library.tracksByName.first { $0.name.hasPrefix(Self.narrowTerm) })
        let topSong = try XCTUnwrap(server.library.tracksByName.first)
        let lastSong = try XCTUnwrap(server.library.tracksByName.last)
        try launchApp()
        signInToStub()
        // 絞り込みは取得済みの曲だけを対象にするので、先に 2,500 曲すべてを読み込む。
        openLibrary("library.songs")
        loadSongs(pages: server.library.tracksByName.count / Self.pageSize)
        // 要求の数だけでは表示への反映まで分からないので、並びの最後の曲が出ることで全件を確かめる。
        scroll(upTo: 6, until: { songRow(lastSong.name).exists })

        measure(metrics: [XCTClockMetric()] + resourceMetrics, options: options()) {
            selectTab("Search")
            search(Self.broadTerm)
            let requests = itemRequestCount
            let result = element("search.result.Audio.\(expected.id)")
            record("search.server", { type("1") }, until: { self.itemRequestCount > requests && result.exists })
            record("search.empty", { type("qq") }, until: { self.element("search.empty").exists })
            endSearch()
            waitUntil("検索を消しても入力前の画面へ戻らなかった") { !self.element("search.empty").exists }

            selectTab("Library")
            search(Self.broadTerm)
            let row = songRow(expected.name)
            record("filter.local", { type("1") }, until: { row.exists })
            record("filter.empty", { type("qq") }, until: { self.songRows.count == 0 })
            endSearch()
            require(songRow(topSong.name), "絞り込みを消しても全曲へ戻らなかった")
        }

        report("search-filter", notes: ["loadedSongs=\(server.library.tracksByName.count)"])
    }

    // MARK: - [PERF-P1-1] キューと歌詞

    @MainActor
    func testLargeQueueAndSyncedLyricsModeSwitchTelemetry() throws {
        server.lyricsMode = .synced
        let topSong = try XCTUnwrap(server.library.tracksByName.first)
        try launchApp()
        signInToStub()
        openLibrary("library.songs")
        loadSongs(pages: 3)
        // 開き直すと先頭へ戻る。先頭の曲から再生し、読み込んだ全曲をキューに積む。
        goBack()
        openLibrary("library.songs")
        let first = songRow(topSong.name)
        require(first, "先頭の曲が無い")
        first.tap()
        openFullPlayer()
        requirePlaybackProgress()

        let lyrics = element("nowplaying.mode.lyrics")
        let queue = element("nowplaying.mode.queue")
        let line = anyElement(prefix: "lyrics.line.")
        let upcoming = anyElement(prefix: "queue.upcoming.")
        measure(metrics: [XCTClockMetric()] + resourceMetrics, options: options()) {
            for _ in 0..<2 {
                record("mode.lyrics", { lyrics.tap() }, until: { lyrics.isSelected && line.exists })
                record("mode.queue", { queue.tap() }, until: { queue.isSelected && upcoming.exists })
                // 選択中のボタンをもう一度押すとアートワークへ戻る。
                record("mode.artwork", { queue.tap() }, until: { !queue.isSelected && !upcoming.exists })
            }
        }

        // 計測した切り替えが、全行を組んだ歌詞を相手にしていたことを確かめる。
        lyrics.tap()
        require(element("lyrics.line.\(server.library.lyricLineCount - 1)"), "歌詞の最終行が無い")
        requirePlaybackProgress()
        report(
            "queue-lyrics",
            notes: ["queuedSongs>=\(Self.pageSize * 3)", "lyricLines=\(server.library.lyricLineCount)"])
    }

    // MARK: - 計測

    @MainActor private var resourceMetrics: [any XCTMetric] {
        [XCTCPUMetric(application: app), XCTMemoryMetric(application: app)]
    }

    /// XCTest は捨てる 1 回を足して 4 周する。既定の 5 回では CI の持ち時間を圧迫する。
    private func options() -> XCTMeasureOptions {
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        return options
    }

    /// `waitForExistence` は確認の間隔が粗く、数百 ms の差が埋もれるので、間を空けずに照会する。
    @MainActor
    private func record(
        _ name: String, _ action: () -> Void, until condition: () -> Bool, file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let start = clock.now
        action()
        while !condition() {
            guard start.duration(to: clock.now) < .seconds(Self.timeout) else {
                return XCTFail("\(name) が終わらなかった", file: file, line: line)
            }
        }
        latencies[name, default: []].append(start.duration(to: clock.now) / .milliseconds(1))
    }

    /// 数値を結果とログの両方に残す。`measure` の値には、操作ごとの内訳が無い。
    /// 上限は中央値にだけ掛ける。最大値は相乗りした他の処理で跳ねるので、性能の後退と区別できない。
    @MainActor
    private func report(_ scenario: String, notes: [String] = []) {
        let lines = latencies.sorted { $0.key < $1.key }.map { name, values in
            let sorted = values.sorted()
            let p95 = sorted[Int((Double(sorted.count) * 0.95).rounded(.up)) - 1]
            let summary = [sorted[sorted.count / 2], p95, sorted[sorted.count - 1]].map { String(Int($0)) }
            return "\(name) n=\(sorted.count) p50/p95/max=\(summary.joined(separator: "/")) ms"
        }
        let text = (notes + lines).map { "[PERF] \(scenario) \($0)" }.joined(separator: "\n")
        print(text)
        let attachment = XCTAttachment(string: text)
        attachment.name = "telemetry-\(scenario)"
        attachment.lifetime = .keepAlways
        add(attachment)
        for (name, values) in latencies {
            XCTAssertLessThan(values.sorted()[values.count / 2], Self.medianCeiling, "\(name) が遅すぎる")
        }
    }

    // MARK: - 操作

    @MainActor
    private func switchTab(to title: String, showing marker: XCUIElement) {
        let tab = app.tabBars.buttons[title]
        // `selectTab` は存在の待機だけで約 1 秒掛かり、切り替えの所要を隠す。畳まれたバーを開く分も計測の外で済ませる。
        if !tab.exists {
            app.tabBars.buttons.firstMatch.tap()
            require(tab, "\(title) タブが無い")
        }
        record("tab", { tab.tap() }, until: { marker.exists })
    }

    @MainActor
    private func openAlbum(_ id: String, recording name: String) {
        let card = app.buttons["album.card.\(id)"]
        // 速く流すと目的の作品を通り過ぎ、下へしか送らないので戻れない。
        scroll(upTo: 10, velocity: .slow, until: { card.exists && card.isHittable })
        let play = app.buttons["album.play"]
        // 再生ボタンは収録曲が揃うまで無効なので、見出しだけの途中の画面を完了と数えない。
        record(name, { card.tap() }, until: { play.exists && play.isEnabled })
        goBack()
        waitUntil("アルバムから戻れなかった") { !play.exists }
    }

    @MainActor
    private func openLibrary(_ identifier: String) {
        selectTab("Library")
        let entry = element(identifier)
        require(entry, "\(identifier) が無い")
        entry.tap()
    }

    @MainActor
    private func goBack() {
        app.navigationBars.buttons.firstMatch.tap()
    }

    @MainActor
    private func type(_ text: String) {
        app.searchFields.firstMatch.typeText(text)
    }

    /// 消しただけではキーボードがタブバーを覆ったままで、次のタブを押しても届かない。
    /// 空の欄では return も効かないので、「閉じる」で入力を終える。
    @MainActor
    private func endSearch() {
        clearSearch()
        let close = app.buttons["Close"].firstMatch
        require(close, "検索を閉じられない")
        close.tap()
        waitUntil("キーボードが残った") { !self.app.keyboards.firstMatch.exists }
    }

    /// 末尾が見えるたびに 1 ページ読むので、届いた要求の数を見ながら送る。
    @MainActor
    private func loadSongs(pages: Int) {
        require(songRows.firstMatch, "曲が並ばなかった")
        let start = itemRequestCount
        scroll(upTo: pages * 6, until: { self.itemRequestCount - start >= pages - 1 })
    }

    @MainActor
    private func scroll(
        upTo limit: Int, velocity: XCUIGestureVelocity = fling, until condition: () -> Bool,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        for _ in 0..<limit {
            if condition() { return }
            app.swipeUp(velocity: velocity)
        }
        XCTAssertTrue(condition(), "送り切っても目的の位置に届かなかった", file: file, line: line)
    }

    // MARK: - 照会

    /// 控えは経路しか持たないので、画像などを除いた一覧の要求だけを数える。
    private var itemRequestCount: Int { server.requests.count { $0.path == "/Items" } }

    /// 行末のメニューも同じ識別子になるので、名前の付いた行の本体だけに絞る。
    @MainActor private var songRows: XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "song.row", "-"))
    }

    @MainActor
    private func songRow(_ name: String) -> XCUIElement {
        app.buttons.matching(
            NSPredicate(format: "identifier == %@ AND label BEGINSWITH %@", "song.row", name)
        ).firstMatch
    }

    @MainActor
    private func anyElement(prefix: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch
    }
}
