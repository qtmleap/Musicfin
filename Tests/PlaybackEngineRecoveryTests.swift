import Foundation

/// 中断されたシーク・遅れて届く失敗・読み込み中の出力先喪失からの回復。
extension PlaybackEngineTests {
    // MARK: - 中断されたシーク

    static func recoversInterruptedRewind() async {
        // 一度だけの中断なら、やり直して曲の頭から鳴らす。
        let transient = await Rig.playing(["A"], repeatMode: .one)
        transient.driver.interruptedSeeks = 1
        transient.driver.calls = []
        transient.driver.end()
        expect(transient.driver.calls == ["pause", "seek 0", "seek 0", "play"], "one interruption must be retried")
        expect(transient.engine.actualState == .playing, "a retried rewind must keep repeating")

        let rig = await Rig.playing(["A"], repeatMode: .one)
        rig.driver.position = 100
        rig.driver.interruptedSeeks = .max
        rig.driver.calls = []
        rig.driver.end()
        expect(!rig.driver.calls.contains("play"), "an interrupted rewind must not play from the end")
        expect(rig.driver.calls.filter { $0 == "seek 0" }.count == 3, "the retries must be bounded")
        expect(rig.engine.actualState == .failed && !rig.engine.isPlaying, "the rewind must become retryable")
        expect(rig.engine.pendingSeekGeneration == nil && rig.driver.ids.isEmpty, "nothing must stay pending")
        rig.driver.interruptedSeeks = 0
        rig.engine.retryCurrentTrack()
        await rig.settle()
        expect(rig.engine.actualState == .playing && rig.engine.currentTime == 0, "a retry must repeat from the top")
        await rig.expectReports(["start A 0", "stop A 100", "start A 0"], "a failed rewind must stay unreported")

        // 中断の理由が曲そのものの消失なら、同じ曲へシークし直しても意味がない。
        let vanished = await Rig.playing(["A"], repeatMode: .one)
        vanished.driver.holdsSeeks = true
        vanished.driver.end()
        vanished.driver.advance(notifies: false)
        vanished.driver.completeSeek(finished: false)
        await vanished.settle()
        expect(vanished.driver.ids == ["A"] && vanished.engine.actualState == .playing, "a lost item must be reloaded")
    }

    static func recoversInterruptedInitialSeek() async {
        let rig = await Rig.playing(["A", "B"])
        rig.driver.tick(8)
        rig.driver.onItemFailed?(rig.driver.items[0].handle, "offline")
        rig.driver.interruptedSeeks = .max
        rig.driver.calls = []
        rig.engine.retryCurrentTrack()
        await rig.settle()
        expect(!rig.driver.calls.contains("play"), "a retry must not start at the wrong position")
        expect(rig.driver.calls.filter { $0 == "seek 8" }.count == 3, "the retries must be bounded")
        expect(rig.engine.actualState == .failed && rig.engine.currentTime == 8, "the saved position must survive")
        expect(rig.engine.playbackError?.trackID == "A", "the failure must be published")

        rig.driver.interruptedSeeks = 1
        rig.engine.retryCurrentTrack()
        await rig.settle()
        expect(rig.engine.actualState == .playing && rig.engine.currentTime == 8, "a later retry must resume")
        await rig.expectReports(["start A 0", "stop A 8", "start A 8"], "only audible playback must be reported")

        // 一時停止中の失敗は騒がず、選んだ位置だけを次の再生へ引き継ぐ。
        let paused = Rig()
        paused.resolver.gated = ["A"]
        paused.engine.play(items: tracks(["A"]))
        paused.engine.seek(to: 30)
        paused.engine.pause()
        paused.driver.interruptedSeeks = .max
        paused.resolver.open()
        await paused.settle()
        expect(paused.engine.actualState == .paused, "a paused load must stay paused")
        expect(paused.engine.playbackError == nil, "a paused load must stay quiet")
        paused.driver.interruptedSeeks = 0
        paused.engine.play()
        await paused.settle()
        await paused.expectReports(["start A 30"], "playing must still begin at the chosen position")
    }

    static func reconcilesInterruptedScrub() async {
        let rig = await Rig.playing(["A", "B"])
        rig.driver.tick(8)
        rig.driver.interruptedSeeks = .max
        rig.driver.calls = []
        rig.engine.seek(to: 60)
        expect(rig.driver.calls == ["seek 60", "seek 60", "seek 60"], "the retries must be bounded")
        expect(rig.engine.currentTime == 8 && rig.engine.isPlaying, "the position must return to the audible one")
        rig.driver.tick(9)
        expect(rig.engine.currentTime == 9, "updates must continue after a failed seek")
        await rig.expectReports(["start A 0", "resume A 60", "resume A 8"], "the server must learn the real position")

        // シーク中に次の曲へ進んでいたら、その曲を今の曲として扱う。
        let advanced = await Rig.playing(["A", "B"])
        advanced.driver.holdsSeeks = true
        advanced.engine.seek(to: 60)
        advanced.driver.advance(notifies: false)
        advanced.driver.completeSeek(finished: false)
        expect(advanced.engine.currentIndex == 1, "the audible track must be adopted")
        expect(advanced.engine.currentTime == 0, "the abandoned position must not carry over")
        expect(advanced.engine.pendingSeekGeneration == nil, "the abandoned seek must not stay pending")
    }

    // MARK: - 遅れて届く失敗

    static func recognizesLateFailures() async {
        // 先読みへ進んだ場合・先読みがない場合・キューの最後・リピート 1 曲のどれでも、失敗を完奏と取り違えない。
        let cases: [(ids: [String], mode: PlaybackEngine.RepeatMode, hasLookahead: Bool)] = [
            (["A", "B"], .off, true), (["A", "B"], .off, false), (["A"], .off, true), (["A"], .one, true),
        ]
        for (ids, mode, hasLookahead) in cases {
            let rig = await Rig.playing(ids, repeatMode: mode)
            let first = rig.driver.items[0].handle
            if !hasLookahead { rig.driver.onItemFailed?(rig.driver.items[1].handle, "offline") }
            rig.driver.tick(8)
            rig.driver.advance()
            await rig.settle()
            expect(rig.driver.itemStatus(for: first) == .readyToPlay, "the finished item must look healthy")
            expect(rig.engine.playbackError == nil, "nothing must fail before the notification")

            rig.driver.failToPlayToEnd(first)
            expect(rig.engine.playbackError?.trackID == "A", "\(ids): the late failure must be recognized")
            expect(rig.engine.currentIndex == 0 && rig.engine.currentTime == 8, "\(ids): the failed track must return")
            expect(rig.engine.actualState == .failed && rig.driver.rate == 0, "\(ids): playback must stop")
            expect(rig.driver.tracked.isEmpty && rig.engine.departedItem == nil, "\(ids): no handle may leak")
            await rig.engine.flushReporter()
            expect(rig.client.events.prefix(2) == ["start A 0", "stop A 8"], "a cut track must not report completion")

            rig.engine.retryCurrentTrack()
            await rig.settle()
            expect(rig.engine.actualState == .playing && rig.engine.currentTime == 8, "\(ids): a retry must resume")
        }

        // 曲末の直前（96/100 秒）で通知なく離れた場合も、完奏（100 秒）へ丸めず実位置で止める。
        let nearEnd = await Rig.playing(["A", "B"])
        let nearEndHandle = nearEnd.driver.items[0].handle
        nearEnd.driver.tick(96)
        nearEnd.driver.advance()
        await nearEnd.settle()
        nearEnd.driver.failToPlayToEnd(nearEndHandle)
        expect(nearEnd.engine.playbackError?.trackID == "A", "a near-end late failure must be recognized")
        expect(
            nearEnd.engine.currentIndex == 0 && nearEnd.engine.currentTime == 96,
            "the near-end position must be kept")
        await nearEnd.engine.flushReporter()
        expect(
            Array(nearEnd.client.events.prefix(3)) == ["start A 0", "resume A 96", "stop A 96"]
                && !nearEnd.client.events.contains("stop A 100"),
            "an unconfirmed near-end departure must not report completion: \(nearEnd.client.events)")
    }

    static func forgetsDepartedItems() async {
        let actions: [(String, (Rig) -> Void)] = [
            ("progress", { $0.driver.tick(2) }),
            ("a skip", { $0.engine.playNext() }),
            ("a seek", { $0.engine.seek(to: 40) }),
            ("the next transition", { $0.driver.advance() }),
            ("stopping", { $0.engine.stop() }),
        ]
        for (name, action) in actions {
            let rig = await Rig.playing(["A", "B", "C", "D"])
            let first = rig.driver.items[0].handle
            rig.driver.tick(8)
            rig.driver.advance()
            await rig.settle()
            expect(rig.driver.tracked.contains(first), "the departed item must be kept for a while")
            action(rig)
            await rig.settle()
            expect(!rig.driver.tracked.contains(first), "\(name) must release the departed item")
            // 解放した曲のハンドルが届いても、今の曲を巻き込まない。
            rig.driver.onItemFailedToPlayToEnd?(first, "offline")
            expect(rig.engine.playbackError == nil, "\(name) must make the old failure irrelevant")
        }
    }

    // MARK: - 読み込み中の出力先

    static func losesOutputWhileLoading() async {
        let losses: [(Rig) -> Void] = [{ $0.session.onRouteUnavailable?() }, { $0.session.onInterruptionBegan?() }]
        for lose in losses {
            let loading = Rig()
            loading.resolver.gated = ["A"]
            loading.engine.play(items: tracks(["A"]))
            lose(loading)
            loading.resolver.open()
            await loading.settle()
            expect(loading.driver.rate == 0 && loading.session.activations == 0, "a lost output must cancel the start")

            let seeking = Rig()
            seeking.driver.holdsSeeks = true
            seeking.resolver.gated = ["A"]
            seeking.engine.play(items: tracks(["A"]))
            seeking.engine.seek(to: 30)
            seeking.resolver.open()
            await seeking.settle()
            lose(seeking)
            seeking.driver.completeSeek()
            expect(seeking.driver.rate == 0 && seeking.session.activations == 0, "the initial seek must not start it")
        }
    }
}
