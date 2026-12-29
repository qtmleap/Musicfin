import XCTest

/// 実物の `AVQueuePlayer` が代役サーバーの音声を読んで鳴らせることを、画面の操作から確かめる。
/// 音声出力を引き込めないヘッドレス VM では位置が進まないことがあるので、CI で毎回回すクラスには混ぜない。
final class RealPlaybackUITests: StubUITestCase {
    @MainActor
    func testRealPlayerStreamsPausesResumesAndSkips() throws {
        server.lyricsMode = .synced
        try launchApp(realPlayback: true)
        signInToStub()
        playStubAlbum()
        openFullPlayer()

        let title = element("nowplaying.title")
        require(title, "フルプレイヤーが開かなかった")
        requireTrack(StubJellyfinServer.firstTrackName, shownBy: title)
        requirePlaybackProgress()
        requireNoPlaybackError()
        requireStreamedBody(of: StubJellyfinServer.firstTrackID)
        attachScreenshot(named: "09-now-playing")

        captureLyricsAndQueue()

        let pause = playerButton("Pause")
        require(pause, "再生中の操作が出なかった")
        pause.tap()
        require(playerButton("Play"), "一時停止にならなかった")
        let pausedAt = try XCTUnwrap(playbackSeconds(), "一時停止した位置を読めない")
        // ボタンの表示は意図だけで切り替わるので、音が止まったことは位置が動かないことで確かめる。
        requireNever("一時停止しても再生位置が進んだ", within: 4) {
            (self.playbackSeconds() ?? pausedAt) > pausedAt + 1
        }

        playerButton("Play").tap()
        require(playerButton("Pause"), "再開にならなかった")
        requirePlaybackProgress()
        XCTAssertGreaterThanOrEqual(playbackSeconds() ?? 0, pausedAt, "再開で曲の頭へ戻った")
        requireNoPlaybackError()

        tapFullPlayerNext()
        requireTrack(StubJellyfinServer.secondTrackName, shownBy: title)
        requirePlaybackProgress()
        require(playerButton("Pause"), "次の曲が再生中にならなかった")
        requireNoPlaybackError()
        requireStreamedBody(of: StubJellyfinServer.secondTrackID)
    }

    // MARK: - 補助

    /// 正常に鳴っている状態の 3 面を、結果に残して目視できるようにする。
    @MainActor
    private func captureLyricsAndQueue() {
        let lyrics = element("nowplaying.mode.lyrics")
        require(lyrics, "歌詞の切り替えが無い")
        lyrics.tap()
        let line = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "lyrics.line.")).firstMatch
        require(line, "同期歌詞が出なかった")
        requireNoPlaybackError()
        attachScreenshot(named: "10-now-playing-lyrics")

        let queue = element("nowplaying.mode.queue")
        queue.tap()
        waitUntil("キューの面に切り替わらなかった") { queue.isSelected }
        requireNoPlaybackError()
        attachScreenshot(named: "11-now-playing-queue")
        queue.tap()
        waitUntil("アートワークの面に戻らなかった") { !queue.isSelected }
    }

    /// 背後のミニプレイヤーにも同じ名前のボタンがあり識別子も無いので、手前で押せる方を選ぶ。
    @MainActor
    private func tapFullPlayerNext() {
        let buttons = app.buttons.matching(NSPredicate(format: "label == %@", "Next Track"))
        require(buttons.firstMatch, "次の曲の操作が無い")
        let next = buttons.allElementsBoundByIndex.first { $0.isHittable }
        XCTAssertNotNil(next, "次の曲の操作を押せない")
        next?.tap()
    }

    @MainActor
    private func requireTrack(
        _ expectedName: String, shownBy title: XCUIElement, file: StaticString = #filePath, line: UInt = #line
    ) {
        waitUntil("\(expectedName) に切り替わらなかった", file: file, line: line) { title.label == expectedName }
        // value は VoiceOver がそのまま読むので、内部の ID が混ざっていないことも確かめる。
        let value = title.value as? String
        XCTAssertNotEqual(value, StubJellyfinServer.firstTrackID, file: file, line: line)
        XCTAssertNotEqual(value, StubJellyfinServer.secondTrackID, file: file, line: line)
    }

    @MainActor
    private func requireNoPlaybackError(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(element("playback.error.banner").exists, "再生の失敗が表示された", file: file, line: line)
    }

    /// 代役の再生器は先頭 2 byte しか取りに来ない。本体の要求が無ければ、差し替えが効いたまま通っている。
    @MainActor
    private func requireStreamedBody(of trackID: String, file: StaticString = #filePath, line: UInt = #line) {
        let path = "/Audio/\(trackID)/universal"
        waitUntil("実物の再生器が \(trackID) の音声を取りに来ていない", file: file, line: line) {
            self.server.requests.contains { $0.path == path && $0.range != nil && $0.range != "bytes=0-1" }
        }
    }

    /// 起きてはいけないことは、一定の間だけ見張る。条件が成り立った時点で失敗になる。
    @MainActor
    private func requireNever(
        _ message: String, within duration: TimeInterval, file: StaticString = #filePath, line: UInt = #line,
        _ condition: @escaping @MainActor () -> Bool
    ) {
        let predicate = NSPredicate { _, _ in MainActor.assumeIsolated { condition() } }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: nil)
        expectation.isInverted = true
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectation], timeout: duration), .completed, message, file: file, line: line)
    }

    @MainActor
    private func attachScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
