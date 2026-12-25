import Foundation

/// キューの編集・割り込み・サーバーへの報告。
extension PlaybackEngineTests {
    static func protectsLookaheadWhileEditing() async {
        let rig = await Rig.playing(["A", "B"], startingAt: 1, repeatMode: .all)
        expect(rig.driver.ids == ["B", "A"], "repeat all must look ahead to the first track")
        rig.engine.appendToQueue(tracks(["C"]))
        await rig.settle()
        expect(rig.driver.ids == ["B", "C"], "an appended track must replace the wrapped lookahead")
        rig.driver.advance(notifies: false)
        rig.engine.rebuildLookahead()
        await rig.settle()
        expect(rig.engine.currentIndex == 2 && rig.driver.ids == ["C", "A"], "an audible lookahead must be promoted")

        // 通知前に進んでいた曲は、編集後の並びではなく編集前の並びで確定させる。
        rig.driver.advance(notifies: false)
        rig.engine.playNext(tracks(["D"]))
        await rig.settle()
        expect(rig.engine.queue.map(\.id) == ["A", "D", "B", "C"], "the insertion must follow the audible track")
        expect(rig.driver.ids == ["A", "D"], "the inserted track must become the lookahead")
    }

    static func reportsStopBeforeStart() async {
        await reportsActualPlayback()
        let rig = await Rig.playing(["A", "B", "C"])
        rig.driver.tick(2)
        rig.engine.playNext()
        await rig.settle()
        rig.driver.tick(3)
        rig.engine.playPrevious()
        await rig.settle()
        rig.driver.tick(3.5)
        rig.engine.playPrevious()
        expect(rig.engine.currentIndex == 0 && rig.engine.currentTime == 0, "after three seconds the track must rewind")
        rig.engine.play(at: 2)
        await rig.settle()
        rig.engine.playNext()
        expect(rig.engine.currentIndex == 2, "skipping past the end must do nothing")
        rig.engine.play(items: tracks(["D"]))
        await rig.settle()
        expect(rig.session.activations == 5, "every way to start a track must activate the audio session")
        await rig.expectReports(
            [
                "start A 0", "stop A 2", "start B 0", "stop B 3", "start A 0", "resume A 0", "stop A 0", "start C 0",
                "stop C 0", "start D 0",
            ], "every switch must stop the old track first")
    }

    /// 配信の方式・リピート・セッションが、曲ごとの実態どおりに届く。
    private static func reportsActualPlayback() async {
        let rig = Rig()
        let client = BodyRecordingClient()
        rig.engine.configureDependencies(streamResolver: rig.resolver, reportingClient: client, nowPlaying: rig.sink)
        // 偽の解決は ID をそのまま URL にするので、HLS で届く曲と直接届く曲を ID で作り分ける。
        rig.engine.play(items: tracks(["A", "B.m3u8", "C"]))
        await rig.settle()
        rig.engine.pause()
        rig.engine.play()
        rig.engine.cycleRepeatMode()
        await rig.settle()
        rig.driver.tick(20)
        rig.driver.end()
        rig.driver.advance()
        await rig.settle()
        rig.engine.playNext()
        await rig.settle()
        rig.engine.cycleRepeatMode()
        rig.driver.end()
        rig.engine.play(at: 1)
        await rig.settle()
        rig.engine.stop()
        await rig.engine.flushReporter()

        let expected = [
            "start A DirectStream RepeatNone", "progress A DirectStream RepeatNone",
            "progress A DirectStream RepeatNone", "progress A DirectStream RepeatAll", "stop A",
            "start B.m3u8 Transcode RepeatAll", "stop B.m3u8", "start C DirectStream RepeatAll", "stop C",
            "start C DirectStream RepeatOne", "stop C", "start B.m3u8 Transcode RepeatOne", "stop B.m3u8",
        ]
        expect(client.reports.map(\.summary) == expected, "the metadata: \(client.reports.map(\.summary))")
        // 開始から停止までは同じ ID で、同じ曲の繰り返しでも別の再生なら使い回さない。
        let sessions = client.reports.split { $0.summary.hasPrefix("stop") }.map { Set($0.map(\.session)) }
        let stops = client.reports.filter { $0.summary.hasPrefix("stop") }.map { Set([$0.session]) }
        expect(sessions == stops, "a session must keep its ID until it stops")
        expect(Set(stops).count == 5, "each playback must have its own ID")
    }

    static func handlesInterruptions() async {
        let rig = await Rig.playing(["A"])
        rig.session.onInterruptionBegan?()
        rig.session.onInterruptionBegan?()
        expect(rig.driver.rate == 0 && !rig.engine.isPlaying, "an interruption must pause")
        rig.session.onInterruptionEnded?(true)
        expect(rig.driver.rate == 1 && rig.session.activations == 2, "a repeated interruption must still resume once")
        await rig.expectReports(["start A 0", "pause A 0", "resume A 0"], "resuming must continue the same session")

        rig.session.onInterruptionBegan?()
        rig.session.onInterruptionEnded?(false)
        rig.session.onInterruptionEnded?(true)
        expect(!rig.engine.isPlaying, "an interruption that must not resume must clear the plan")
        rig.engine.play()
        rig.session.onInterruptionBegan?()
        rig.engine.pause()
        rig.session.onInterruptionEnded?(true)
        expect(!rig.engine.isPlaying, "a manual pause during the interruption must win")
        let activations = rig.session.activations
        rig.session.onInterruptionBegan?()
        rig.session.onInterruptionEnded?(true)
        expect(!rig.engine.isPlaying && rig.session.activations == activations, "a paused track must stay paused")
        rig.engine.play()
        rig.session.onRouteUnavailable?()
        rig.session.onInterruptionEnded?(true)
        expect(rig.driver.rate == 0 && !rig.engine.isPlaying, "losing the output route must pause")
    }

    static func restoresDuplicatedTracks() async {
        let rig = await Rig.playing(["A", "B", "A", "C"], startingAt: 2)
        rig.engine.toggleShuffle()
        expect(
            rig.engine.currentIndex == 0 && rig.engine.currentItem?.id == "A",
            "shuffling must keep the current track")
        rig.engine.playNext(tracks(["D"]))
        rig.engine.toggleShuffle()
        await rig.settle()
        expect(rig.engine.queue.map(\.id) == ["A", "B", "A", "D", "C"], "the original order must keep D")
        expect(rig.engine.currentIndex == 2 && rig.driver.ids == ["A", "D"], "the second duplicate must stay current")
    }

    static func releasesFinishedItems() async {
        let rig = await Rig.playing((0...10).map(String.init))
        for index in 1...10 {
            rig.driver.end()
            rig.driver.advance()
            await rig.settle()
            expect(rig.engine.currentIndex == index, "the queue must advance one track at a time")
            expect(rig.driver.tracked.count <= 2, "finished items must be released")
        }
        rig.engine.stop()
        expect(rig.driver.tracked.isEmpty && rig.engine.currentItem == nil, "stopping must release everything")
    }

    static func stopsWhenSignedOut() async {
        let rig = await Rig.playing(["A"])
        rig.driver.tick(7)
        let reporter = rig.engine.reporter
        rig.engine.configureDependencies(streamResolver: nil, reportingClient: nil, nowPlaying: nil)
        await reporter?.flush()
        await rig.client.waitForEvents(2)
        expect(rig.client.events == ["start A 0", "stop A 7"], "signing out must finish the session")
        expect(rig.engine.queue.isEmpty && rig.driver.rate == 0 && rig.sink.isCleared, "signing out must stop playback")
    }
}

/// 報告の本文まで照合するための送り先。
@MainActor
private final class BodyRecordingClient: PlaybackReportingClient {
    private(set) var reports: [(summary: String, session: String)] = []

    func reportPlaybackStart(_ body: PlaybackProgressBody) async throws { record("start", body) }

    func reportPlaybackProgress(_ body: PlaybackProgressBody) async throws { record("progress", body) }

    func reportPlaybackStopped(_ body: PlaybackStoppedBody) async throws {
        reports.append(("stop \(body.itemId)", body.playSessionId))
    }

    private func record(_ kind: String, _ body: PlaybackProgressBody) {
        reports.append(("\(kind) \(body.itemId) \(body.playMethod) \(body.repeatMode)", body.playSessionId))
    }
}
