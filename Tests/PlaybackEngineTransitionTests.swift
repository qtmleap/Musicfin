import Foundation

/// 曲の切り替わり・読み込み・再生状態の遷移。
extension PlaybackEngineTests {
    static func repeatsSingleTrack() async {
        let rig = await Rig.playing(["A", "B"], repeatMode: .one)
        expect(rig.driver.endAction == .none && rig.driver.ids == ["A"], "repeat one must keep only the current item")
        rig.driver.holdsSeeks = true
        rig.driver.calls = []
        rig.driver.end()
        expect(rig.driver.calls == ["pause", "seek 0"], "the repeated item must pause before rewinding")
        expect(!rig.engine.isBuffering && rig.engine.currentTime == 0, "rewinding must not flash the buffering state")
        rig.driver.completeSeek()
        expect(rig.driver.calls.last == "play" && rig.session.activations == 2, "the repeat must reactivate and play")
        await rig.expectReports(["start A 0", "stop A 100", "start A 0"], "each repetition is a separate session")
        expect(Set(rig.client.sessions).count == 2, "each repetition must use a new session ID")

        // 頭出しを待つ間に一時停止したら、完了しても鳴らさない。
        rig.driver.end()
        rig.engine.pause()
        rig.driver.completeSeek()
        expect(rig.driver.rate == 0 && !rig.engine.isPlaying, "pausing during the rewind must win")
        expect(rig.engine.actualState == .paused, "the paused repetition must settle in the paused state")

        let paused = await Rig.playing(["A"], repeatMode: .one)
        paused.engine.pause()
        paused.driver.end()
        expect(paused.driver.rate == 0 && paused.engine.actualState == .paused, "a paused end must remain paused")
        await paused.expectReports(["start A 0", "pause A 0", "stop A 100"], "a paused end must still report its stop")

        let vanished = await Rig.playing(["A"], repeatMode: .one)
        vanished.driver.tick(99.8)
        vanished.driver.advance()
        await vanished.settle()
        expect(vanished.driver.ids == ["A"] && vanished.engine.actualState == .playing, "a lost item must be reloaded")
        await vanished.expectReports(
            ["start A 0", "resume A 99", "stop A 99", "start A 0"], "reloading must stop the session once")
    }

    static func resumesAfterQueueEnd() async {
        for seekTarget in [nil, 42.0] {
            let rig = await Rig.playing(["A"])
            rig.driver.end()
            rig.driver.advance()
            expect(rig.engine.actualState == .ended && rig.driver.rate == 0, "the end of the queue must pause")
            expect(!rig.engine.isPlaying && !rig.engine.isBuffering, "the end of the queue must clear the indicators")
            if let seekTarget { rig.engine.seek(to: seekTarget) }
            expect(rig.driver.ids.isEmpty, "seeking after the end must not reload on its own")
            rig.engine.play()
            await rig.settle()
            let position = Int(seekTarget ?? 0)
            expect(rig.engine.currentTime == Double(position), "playback must resume from \(position)")
            expect(rig.driver.calls.contains("seek 42") == (seekTarget != nil), "only a chosen position needs a seek")
            await rig.expectReports(["start A 0", "stop A 100", "start A \(position)"], "the end must report once")
        }
    }

    static func advancesRegardlessOfEventOrder() async {
        for endsFirst in [true, false] {
            let rig = await Rig.playing(["A", "B", "C"])
            let first = rig.driver.items[0].handle
            if endsFirst {
                rig.driver.end()
                expect(rig.engine.currentIndex == 0, "the promotion must wait until the player advances")
                rig.driver.advance()
            } else {
                rig.driver.tick(99.8)
                rig.driver.advance()
                expect(rig.driver.tracked.contains(first), "an unconfirmed end must keep the handle")
                rig.driver.onItemDidPlayToEnd?(first)
            }
            expect(!rig.driver.tracked.contains(first), "a confirmed end must release the handle")
            await rig.settle()
            expect(rig.engine.currentIndex == 1 && rig.driver.ids == ["B", "C"], "B must be promoted exactly once")
            expect(rig.resolver.requests == ["A", "B", "C"], "a promoted lookahead must not be resolved again")
            await rig.expectReports(
                ["start A 0"] + (endsFirst ? ["stop A 100"] : ["resume A 99", "stop A 99"]) + ["start B 0"],
                "the promotion must report each side once")
        }
    }

    static func fallsBackWithoutLookahead() async {
        await reusesLookaheadForSkips()
        await reloadsUnusableLookaheadForSkips()
        for failsInsertion in [true, false] {
            let rig = Rig()
            if failsInsertion {
                rig.resolver.onRequest = { if $0 == "B" { rig.driver.failsNextInsert = true } }
            } else {
                rig.resolver.gated = ["B"]
            }
            rig.engine.play(items: tracks(["A", "B"]))
            await rig.settle(lookahead: failsInsertion)
            rig.resolver.onRequest = nil
            await rig.resolver.waitForRequest("B")
            let stale = rig.engine.lookaheadTask
            rig.driver.end()
            expect(
                rig.engine.currentIndex == 1 && rig.engine.actualState == .loading,
                "a missing lookahead must reload")
            rig.resolver.open()
            await stale?.value
            await rig.settle()
            expect(rig.driver.ids == ["B"], "a late lookahead must not be queued twice")
            await rig.expectReports(["start A 0", "stop A 100", "start B 0"], "a fallback must report once")
        }
        let emptied = await Rig.playing(["A", "B"])
        emptied.driver.clearSilently()
        emptied.driver.onCurrentItemChange?(nil)
        await emptied.settle()
        expect(
            emptied.driver.ids == ["B"] && emptied.engine.currentIndex == 1,
            "an emptied player must load the next track")
    }

    /// 先読み済みの曲を捨てて読み込み直すと、手動の曲送りのたびに無音と通信が挟まる。
    private static func reusesLookaheadForSkips() async {
        let skips: [(name: String, act: (Rig) -> Void)] = [
            ("playing", { $0.engine.playNext() }),
            ("chosen", { $0.engine.play(at: 1) }),
            (
                "paused",
                {
                    $0.engine.pause()
                    $0.engine.playNext()
                }
            ),
            (
                "seeking",
                {
                    $0.driver.holdsSeeks = true
                    $0.engine.seek(to: 60)
                    $0.engine.playNext()
                }
            ),
            (
                "ended",
                {
                    $0.driver.end()
                    $0.engine.playNext()
                }
            ),
            // 再生器だけが先に進んでいたら、さらに 1 曲飛ばさず、鳴り始めた曲をそのまま使う。
            (
                "advanced",
                {
                    $0.driver.advance(notifies: false)
                    $0.engine.playNext()
                }
            ),
        ]
        for (name, skip) in skips {
            let rig = await Rig.playing(["A", "B", "C"])
            let (first, next) = (rig.driver.items[0].handle, rig.driver.items[1].handle)
            rig.driver.tick(8)
            rig.driver.calls = []
            skip(rig)
            expect(rig.driver.currentItemHandle == next, "\(name): the preloaded item must be promoted")
            expect(rig.engine.currentIndex == 1 && rig.engine.currentTime == 0, "\(name): B must be current")
            expect(rig.engine.actualState == .playing && rig.driver.rate == 1, "\(name): B must play at once")
            expect(!rig.driver.calls.contains("removeAll"), "\(name): the player must not be emptied")
            await rig.settle()
            expect(rig.driver.ids == ["B", "C"], "\(name): the lookahead must be refilled: \(rig.driver.ids)")
            expect(rig.resolver.requests == ["A", "B", "C"], "\(name): B must not be resolved again")
            expect(!rig.driver.tracked.contains(first), "\(name): the skipped item must be released")
            // 選んで離れた曲の失敗は、もう利用者に関係がない。
            rig.driver.onItemFailedToPlayToEnd?(first, "offline")
            expect(rig.engine.playbackError == nil, "\(name): a late failure must be ignored")
            await rig.engine.flushReporter()
            let stop = ["ended": "stop A 100", "seeking": "stop A 60"][name] ?? "stop A 8"
            let events = rig.client.events.filter { !$0.hasPrefix("pause") && !$0.hasPrefix("resume") }
            expect(events == ["start A 0", stop, "start B 0"], "\(name): each side must report once: \(events)")
            expect(Set(rig.client.sessions).count == 2, "\(name): the next track must open a new session")
        }
    }

    private static func reloadsUnusableLookaheadForSkips() async {
        let rig = await Rig.playing(["A", "B", "C"])
        // 失敗の通知が届く前に選ばれても、壊れた曲を鳴らそうとしない。
        rig.driver.statuses[rig.driver.items[1].handle] = .failed("offline")
        rig.engine.playNext()
        await rig.settle()
        expect(rig.resolver.requests == ["A", "B", "B", "C"], "a broken lookahead must be resolved again")
        expect(rig.driver.ids == ["B", "C"] && rig.engine.actualState == .playing, "the reloaded track must play")
    }

    static func stopsOnActiveItemFailure() async {
        for failureArrivesFirst in [true, false] {
            let rig = await Rig.playing(["A", "B"])
            let failed = rig.driver.items[0].handle
            rig.driver.tick(8)
            rig.driver.calls = []
            rig.driver.statuses[failed] = .failed("offline")
            if failureArrivesFirst {
                rig.driver.onItemFailed?(failed, "offline")
                rig.driver.onCurrentItemChange?(nil)
            } else {
                rig.driver.advance()
                rig.driver.onItemFailed?(failed, "offline")
            }
            rig.driver.onItemFailedToPlayToEnd?(failed, "offline")
            expect(rig.driver.calls == ["pause", "removeAll"], "a failure must silence the lookahead as well")
            expect(
                rig.engine.currentIndex == 0 && rig.engine.actualState == .failed,
                "a failure must not skip the track")
            expect(!rig.engine.isPlaying && !rig.engine.isBuffering, "a failure must clear the indicators")
            expect(rig.engine.playbackError == .init(trackID: "A", message: "offline"), "a failure must be published")
            await rig.expectReports(["start A 0", "stop A 8"], "a failure must report the actual position once")

            rig.engine.retryCurrentTrack()
            await rig.settle()
            expect(
                rig.engine.playbackError == nil && rig.engine.currentTime == 8,
                "a retry must resume where it failed")
            expect(rig.driver.ids == ["A", "B"] && rig.session.activations == 2, "a retry must activate and reload")
        }

        let unresolved = Rig()
        unresolved.resolver.failing = ["A"]
        unresolved.engine.play(items: tracks(["A", "B"]))
        await unresolved.settle()
        expect(
            unresolved.engine.actualState == .failed && !unresolved.engine.isBuffering,
            "a failed URL must stop loading")
        expect(unresolved.engine.playbackError?.trackID == "A", "a failed URL must be published")
        unresolved.engine.clearPlaybackError()
        expect(unresolved.engine.playbackError == nil, "the error must be dismissible")
        unresolved.resolver.failing = []
        unresolved.driver.failsNextInsert = true
        unresolved.engine.retryCurrentTrack()
        await unresolved.settle()
        expect(unresolved.engine.actualState == .failed && unresolved.driver.ids.isEmpty, "a rejected item must fail")
    }

    static func ignoresLookaheadFailure() async {
        let rig = await Rig.playing(["A", "B"])
        rig.driver.onItemFailed?(rig.driver.items[1].handle, "offline")
        expect(rig.driver.ids == ["A"] && rig.engine.isPlaying, "a failed lookahead must not disturb the current track")
        expect(rig.engine.playbackError == nil, "a failed lookahead must stay silent")
        rig.driver.end()
        await rig.settle()
        expect(rig.driver.ids == ["B"] && rig.engine.currentIndex == 1, "the failed track must be resolved again")

        // 曲末で昇格を待っている間に先読みが失敗しても、待ち続けてはならない。
        let waiting = await Rig.playing(["A", "B"])
        waiting.driver.end()
        waiting.driver.onItemFailed?(waiting.driver.items[1].handle, "offline")
        await waiting.settle()
        expect(waiting.driver.ids == ["B"] && waiting.engine.isPlaying, "a pending promotion must fall back")
    }

    static func keepsIntentAcrossPlayerStates() async {
        let rig = await Rig.playing(["A", "B", "C"])
        rig.driver.systemPause()
        expect(rig.engine.isPlaying && rig.engine.actualState == .paused, "a system pause must keep the intent")
        rig.session.onInterruptionBegan?()
        rig.session.onInterruptionEnded?(true)
        expect(rig.driver.rate == 1 && rig.engine.actualState == .playing, "the interruption must resume the intent")

        // 隣の曲は先読み済みで読み込みを挟まないので、離れた曲を選ぶ。
        rig.resolver.gated = ["C"]
        rig.driver.calls = []
        rig.engine.play(at: 2)
        expect(
            Array(rig.driver.calls.prefix(2)) == ["pause", "removeAll"],
            "loading must stop the rate before clearing")
        rig.driver.onTimeControlStateChange?(.playing)
        expect(rig.engine.actualState == .loading, "player states must be ignored while loading")
        rig.engine.pause()
        rig.resolver.open()
        await rig.settle()
        expect(rig.driver.rate == 0 && rig.driver.ids == ["C"], "a leftover rate must not start the loaded track")

        rig.engine.play()
        rig.driver.end()
        rig.driver.onTimeControlStateChange?(.waiting)
        expect(rig.engine.actualState == .ended, "player states must be ignored after the end")
    }

    static func handlesOperationsWhileLoading() async {
        let rig = Rig()
        rig.resolver.gated = ["A"]
        rig.engine.play(items: tracks(["A"]))
        expect(rig.engine.isBuffering && rig.engine.isPlaying, "loading must show the intent and buffering")
        rig.engine.pause()
        expect(!rig.engine.isBuffering && !rig.engine.isPlaying, "pausing while loading must clear the indicators")
        rig.engine.play()
        rig.engine.seek(to: 30)
        rig.engine.pause()
        rig.resolver.open()
        await rig.settle()
        expect(rig.resolver.requests == ["A"], "playing while loading must not load twice")
        expect(rig.session.activations == 0 && rig.driver.rate == 0, "a paused load must not take the audio session")
        expect(rig.driver.calls.last == "seek 30" && rig.engine.currentTime == 30, "the pending seek must be applied")
        rig.engine.play()
        expect(rig.driver.rate == 1 && rig.session.activations == 1, "the loaded track must start on demand")
        await rig.expectReports(["start A 30"], "the session must start at the chosen position")
    }

    static func ignoresStaleTimeUpdates() async {
        let rig = await Rig.playing(["A", "B"])
        let first = rig.driver.items[0].handle
        rig.driver.tick(5)
        rig.driver.holdsSeeks = true
        rig.engine.seek(to: 60)
        rig.driver.tick(6)
        expect(rig.engine.currentTime == 60, "an update before the seek completes must not rewind the position")
        rig.engine.seek(to: 70)
        rig.driver.completeSeek(finished: false)
        rig.driver.tick(6)
        expect(rig.engine.currentTime == 70, "a superseded seek must not release the newer one")
        rig.driver.completeSeek()
        rig.driver.tick(71)
        expect(rig.engine.currentTime == 71, "updates must continue after the seek")

        rig.engine.pause()
        rig.engine.seek(to: 20)
        rig.engine.play()
        expect(rig.driver.rate == 0 && rig.engine.isBuffering, "playing must wait for the seek")
        rig.driver.completeSeek()
        expect(rig.driver.rate == 1 && rig.engine.actualState == .playing, "playback must start after the seek")
        rig.driver.advance()
        rig.driver.onTimeUpdate?(first, 99)
        expect(rig.engine.currentTime == 0, "an update from the previous item must be ignored")
    }
}
