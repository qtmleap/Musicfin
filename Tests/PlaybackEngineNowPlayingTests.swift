import Foundation

/// ロック画面との連携と、曲を戻る操作。
extension PlaybackEngineTests {
    // MARK: - ロック画面との連携

    static func forwardsRemoteCommands() async {
        let rig = await Rig.playing(["A", "B", "C"])
        let commands = rig.engine.makeRemoteCommands()
        commands.pause()
        expect(!rig.engine.isPlaying && rig.driver.rate == 0, "pause must reach the engine")
        commands.pause()
        expect(!rig.engine.isPlaying, "pause must not act as a toggle")
        commands.play()
        expect(rig.engine.isPlaying && rig.driver.rate == 1, "play must reach the engine")
        commands.play()
        expect(rig.engine.isPlaying, "play must not act as a toggle")
        commands.toggle()
        expect(!rig.engine.isPlaying && rig.driver.rate == 0, "toggle must pause a playing track")
        commands.toggle()
        expect(rig.engine.isPlaying && rig.driver.rate == 1, "toggle must resume a paused track")
        commands.seek(42)
        expect(
            rig.driver.calls.last == "seek 42" && rig.engine.currentTime == 42, "seek must carry the chosen position")
        commands.next()
        await rig.settle()
        expect(rig.engine.currentIndex == 1 && rig.driver.ids == ["B", "C"], "next must advance one track")
        commands.previous()
        await rig.settle()
        expect(rig.engine.currentIndex == 0 && rig.driver.ids == ["A", "B"], "previous must go back one track")

        // コマンドはエンジンが持つ NowPlayingCenter に渡るので、エンジンを強く捕捉すると循環する。
        weak var released: PlaybackEngine?
        let orphaned: PlaybackRemoteCommands
        do {
            let engine = PlaybackEngine(driver: FakePlaybackQueueDriver(), audioSession: FakeAudioSession())
            released = engine
            orphaned = engine.makeRemoteCommands()
        }
        expect(released == nil, "the commands must not retain the engine")
        orphaned.play()
    }

    static func updatesNowPlayingSinkAccurately() async {
        let rig = await Rig.playing(["A", "B"])
        let sink = rig.sink
        expect(
            sink.takeUpdates() == [
                .init("A", isPlaying: false, position: 0), .init("A", isPlaying: true, position: 0),
            ], "the clock must not run until the loaded track starts")
        rig.play(for: 5)
        expect(sink.takeUpdates().isEmpty, "a tick must not rebuild the whole information")

        rig.engine.pause()
        expect(sink.takeUpdates() == [.init("A", isPlaying: false, position: 5)], "pausing must keep the position")
        _ = sink.takeElapsed()
        rig.driver.tick(6)
        expect(sink.takeElapsed().isEmpty, "a paused track must not advance")
        rig.engine.seek(to: 42)
        expect(sink.takeUpdates() == [.init("A", isPlaying: false, position: 42)], "seeking must publish the target")
        rig.engine.seek(to: 500)
        expect(sink.takeUpdates() == [.init("A", isPlaying: false, position: 100)], "a seek must stay in the track")
        rig.engine.seek(to: 42)
        rig.engine.play()
        expect(sink.takeUpdates().last == .init("A", isPlaying: true, position: 42), "resuming must publish the rate")

        rig.driver.end()
        rig.driver.advance()
        await rig.settle()
        expect(sink.takeUpdates() == [.init("B", isPlaying: true, position: 0)], "the next track must be published")
        _ = sink.takeElapsed()
        rig.play(for: 3)
        expect(sink.takeElapsed().isEmpty, "the next track must be interpolated from its own start")
        rig.driver.end()
        rig.driver.advance()
        expect(
            sink.takeUpdates() == [.init("B", isPlaying: false, position: 100)], "the queue end must publish a stop")

        expect(sink.clearCount == 0, "nothing must be cleared while a queue remains")
        rig.engine.stop()
        expect(sink.clearCount == 1 && sink.takeUpdates().isEmpty, "stopping must clear the information once")
    }

    /// 経過時間は OS が補間するので、順調に進む間の書き込みは電力の無駄になる。
    static func leavesSteadyProgressToTheSystem() async {
        let rig = await Rig.playing(["A", "B"])
        let sink = rig.sink
        _ = (sink.takeUpdates(), sink.takeElapsed())
        for step in 1...20 {
            rig.clock.advance(by: .milliseconds(200))
            rig.driver.tick(Double(step) * 0.2)
            expect(rig.engine.currentTime == Double(step) * 0.2, "every tick must still reach the screen")
        }
        expect(sink.takeElapsed().isEmpty && sink.takeUpdates().isEmpty, "steady ticks must not write anything")

        // 一時停止していた時間を補間に含めると、再開した直後の通知でずれたと誤解する。
        rig.engine.pause()
        expect(sink.takeUpdates() == [.init("A", isPlaying: false, position: 4)], "pausing must publish the position")
        rig.clock.advance(by: .seconds(30))
        rig.engine.play()
        expect(sink.takeUpdates() == [.init("A", isPlaying: true, position: 4)], "resuming must publish the position")
        _ = sink.takeElapsed()
        rig.play(for: 4)
        expect(sink.takeElapsed().isEmpty, "a resumed track must be interpolated again")

        rig.session.onInterruptionBegan?()
        expect(sink.takeUpdates() == [.init("A", isPlaying: false, position: 8)], "an interruption must publish a stop")
        rig.session.onInterruptionEnded?(true)
        expect(sink.takeUpdates() == [.init("A", isPlaying: true, position: 8)], "its end must publish the resumption")
    }

    /// 補間の前提が崩れたときは、書き込みを減らしても正しい位置へ戻さなければならない。
    static func correctsElapsedAfterDiscontinuities() async {
        let rig = await Rig.playing(["A", "B"])
        let sink = rig.sink
        rig.play(for: 2)
        _ = (sink.takeUpdates(), sink.takeElapsed())

        // 待つ間も補間が進むと曲より先へ行ってしまうため、入りで止め、戻りで今の位置から進め直す。
        rig.driver.onTimeControlStateChange?(.waiting)
        expect(rig.engine.isPlaying && rig.engine.isBuffering, "a stall must keep the intent")
        expect(sink.takeElapsed() == [.init(position: 2, isPlaying: false)], "a stall must stop the clock")
        rig.driver.onTimeControlStateChange?(.waiting)
        expect(sink.takeElapsed().isEmpty, "a repeated state must not publish again")
        rig.clock.advance(by: .seconds(6))
        rig.driver.tick(2)
        expect(sink.takeElapsed().isEmpty, "a stopped clock must not be mistaken for a drift")
        rig.driver.onTimeControlStateChange?(.playing)
        expect(sink.takeElapsed() == [.init(position: 2, isPlaying: true)], "a recovery must restart the clock")
        rig.play(for: 2)
        expect(sink.takeElapsed().isEmpty, "a recovered track must be interpolated again")

        // 中断の通知より先に、システムが再生器だけを止めることがある。
        rig.driver.onTimeControlStateChange?(.paused)
        expect(sink.takeElapsed() == [.init(position: 4, isPlaying: false)], "a system pause must stop the clock")
        rig.driver.onTimeControlStateChange?(.playing)
        expect(sink.takeElapsed() == [.init(position: 4, isPlaying: true)], "its end must restart the clock")

        rig.driver.holdsSeeks = true
        rig.engine.seek(to: 40)
        expect(sink.takeUpdates() == [.init("A", isPlaying: true, position: 40)], "a seek must publish its target")
        rig.clock.advance(by: .seconds(3))
        expect(sink.takeElapsed().isEmpty, "a pending seek must stay quiet")
        rig.driver.completeSeek()
        expect(sink.takeElapsed() == [.init(position: 40, isPlaying: true)], "a completed seek must publish once")
        rig.play(for: 1)
        expect(sink.takeElapsed().isEmpty, "a completed seek must be interpolated again")

        // 状態の通知を伴わない飛びと停滞は、時刻の通知からしか分からない。
        rig.driver.tick(42.4)
        expect(sink.takeElapsed().isEmpty, "a small jitter must be tolerated")
        for (position, elapsed) in [(60.0, 0), (30.0, 0), (30.2, 5)] {
            rig.clock.advance(by: .seconds(elapsed))
            rig.driver.tick(position)
            expect(
                sink.takeElapsed() == [.init(position: position, isPlaying: true)],
                "a jump to \(position) must be corrected once")
        }
        rig.play(for: 1)
        expect(sink.takeElapsed().isEmpty && sink.takeUpdates().isEmpty, "a corrected track must be left alone")
    }

    static func wrapsPreviousTrackWhenRepeatAll() async {
        let rig = await Rig.playing(["A", "B", "C"], repeatMode: .all)
        rig.driver.tick(2)
        rig.engine.playPrevious()
        await rig.settle()
        expect(rig.engine.currentIndex == 2 && rig.driver.ids == ["C", "A"], "repeat all must wrap to the last track")
        expect(rig.engine.isPlaying && rig.engine.currentTime == 0, "the wrapped track must start from the top")
        await rig.expectReports(["start A 0", "stop A 2", "start C 0"], "wrapping must report each side once")

        rig.engine.play(at: 0)
        await rig.settle()
        rig.driver.tick(3.5)
        rig.engine.playPrevious()
        expect(rig.engine.currentIndex == 0 && rig.engine.currentTime == 0, "after three seconds the track must rewind")

        let single = await Rig.playing(["A", "B"])
        single.driver.tick(2)
        single.engine.playPrevious()
        expect(single.engine.currentIndex == 0 && single.engine.currentTime == 0, "without repeat it must rewind")
    }
}
