import XCTest

/// 終了しても再生の待ち行列と位置が残り、勝手に鳴り出さないことを確かめる。
final class QueueRestoreUITests: StubUITestCase {
    @MainActor
    func testQueueAndPositionRestorePausedAfterRelaunch() throws {
        try launchApp()
        signInToStub()
        openStubAlbum()
        let track = element("album.track.\(StubJellyfinServer.secondTrackID)")
        require(track, "2 曲目が無い")
        track.tap()
        openFullPlayer()
        requirePlaybackProgress()
        waitUntil("位置が進まなかった") { (self.playbackSeconds() ?? 0) >= 3 }
        let pause = playerButton("Pause")
        require(pause, "一時停止の操作が無い")
        pause.tap()
        require(playerButton("Play"), "一時停止にならなかった")
        let position = try XCTUnwrap(playbackSeconds())

        // 控えは非同期に書くので、背景へ回してから起動し直す。
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: Self.timeout), "背景へ回らなかった")
        try launchApp(keepingStorage: true)
        requireHome()

        let miniPlayer = element("miniplayer.open")
        require(miniPlayer, "起動直後にミニプレイヤーが無い")
        waitUntil("前の曲が復元されなかった") { miniPlayer.label.contains(StubJellyfinServer.secondTrackName) }
        let playPause = element("miniplayer.play-pause")
        require(playPause, "再生の操作が無い")
        XCTAssertEqual(playPause.label, "Play", "起動しただけで再生が始まった")

        playPause.tap()
        waitUntil("再生が再開しなかった") { playPause.label == "Pause" }
        openFullPlayer()
        requirePlaybackProgress()
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(playbackSeconds()), position - 1, "位置が先頭へ戻った")
    }
}
