import Foundation

/// 再生器・通信・オーディオセッションを偽物に置き換え、エンジンの状態遷移と報告の順序を検証する。
@main
struct PlaybackEngineTests {
    static func main() async {
        await repeatsSingleTrack()
        await resumesAfterQueueEnd()
        await advancesRegardlessOfEventOrder()
        await fallsBackWithoutLookahead()
        await stopsOnActiveItemFailure()
        await ignoresLookaheadFailure()
        await keepsIntentAcrossPlayerStates()
        await handlesOperationsWhileLoading()
        await ignoresStaleTimeUpdates()
        await protectsLookaheadWhileEditing()
        await reportsStopBeforeStart()
        await handlesInterruptions()
        await restoresDuplicatedTracks()
        await releasesFinishedItems()
        await stopsWhenSignedOut()
        await recoversInterruptedRewind()
        await recoversInterruptedInitialSeek()
        await reconcilesInterruptedScrub()
        await recognizesLateFailures()
        await forgetsDepartedItems()
        await losesOutputWhileLoading()
        await keepsPlayingForSameAccount()
        await stopsForDifferentAccount()
        await selectsQualityByNetworkPath()
        await forwardsRemoteCommands()
        await updatesNowPlayingSinkAccurately()
        await leavesSteadyProgressToTheSystem()
        await correctsElapsedAfterDiscontinuities()
        await wrapsPreviousTrackWhenRepeatAll()
        print("PlaybackEngine: transitions, failures, loading, seeking, queue edits, interruptions and reports passed")
        print("PlaybackEngine: stream quality, remote commands and now playing updates passed")
    }

    private static func repeatsSingleTrack() async {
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

    private static func resumesAfterQueueEnd() async {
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

    private static func advancesRegardlessOfEventOrder() async {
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

    private static func fallsBackWithoutLookahead() async {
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

    private static func stopsOnActiveItemFailure() async {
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

    private static func ignoresLookaheadFailure() async {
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

    private static func keepsIntentAcrossPlayerStates() async {
        let rig = await Rig.playing(["A", "B"])
        rig.driver.systemPause()
        expect(rig.engine.isPlaying && rig.engine.actualState == .paused, "a system pause must keep the intent")
        rig.session.onInterruptionBegan?()
        rig.session.onInterruptionEnded?(true)
        expect(rig.driver.rate == 1 && rig.engine.actualState == .playing, "the interruption must resume the intent")

        rig.resolver.gated = ["B"]
        rig.driver.calls = []
        rig.engine.playNext()
        expect(
            Array(rig.driver.calls.prefix(2)) == ["pause", "removeAll"],
            "loading must stop the rate before clearing")
        rig.driver.onTimeControlStateChange?(.playing)
        expect(rig.engine.actualState == .loading, "player states must be ignored while loading")
        rig.engine.pause()
        rig.resolver.open()
        await rig.settle()
        expect(rig.driver.rate == 0 && rig.driver.ids == ["B"], "a leftover rate must not start the loaded track")

        rig.engine.play()
        rig.driver.end()
        rig.driver.onTimeControlStateChange?(.waiting)
        expect(rig.engine.actualState == .ended, "player states must be ignored after the end")
    }

    private static func handlesOperationsWhileLoading() async {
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

    private static func ignoresStaleTimeUpdates() async {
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

    private static func protectsLookaheadWhileEditing() async {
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

    private static func reportsStopBeforeStart() async {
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

    private static func handlesInterruptions() async {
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

    private static func restoresDuplicatedTracks() async {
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

    private static func releasesFinishedItems() async {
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

    private static func stopsWhenSignedOut() async {
        let rig = await Rig.playing(["A"])
        rig.driver.tick(7)
        let reporter = rig.engine.reporter
        rig.engine.configureDependencies(streamResolver: nil, reportingClient: nil, nowPlaying: nil)
        await reporter?.flush()
        await rig.client.waitForEvents(2)
        expect(rig.client.events == ["start A 0", "stop A 7"], "signing out must finish the session")
        expect(rig.engine.queue.isEmpty && rig.driver.rate == 0 && rig.sink.isCleared, "signing out must stop playback")
    }

    // MARK: - 中断されたシーク

    private static func recoversInterruptedRewind() async {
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

    private static func recoversInterruptedInitialSeek() async {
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

    private static func reconcilesInterruptedScrub() async {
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

    private static func recognizesLateFailures() async {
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

    private static func forgetsDepartedItems() async {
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

    private static func losesOutputWhileLoading() async {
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

    // MARK: - 接続先の差し替え

    private static let account = PlaybackAccount(serverURL: URL(filePath: "/server"), userID: "user")

    private static func keepsPlayingForSameAccount() async {
        let rig = Rig(account: account)
        rig.engine.play(items: tracks(["A", "B"]))
        await rig.settle()
        await rig.engine.flushReporter()
        rig.driver.tick(7)
        let reporter = rig.engine.reporter
        let resolver = FakeStreamResolver()
        let client = RecordingReportingClient()
        rig.engine.configureDependencies(
            account: account, streamResolver: resolver, reportingClient: client, nowPlaying: rig.sink)
        expect(rig.engine.reporter === reporter && rig.driver.ids == ["A"], "the session must survive")
        expect(rig.engine.isPlaying && !rig.sink.isCleared, "the same account must keep playing")
        rig.engine.pause()
        await rig.expectReports(["start A 0"], "the replaced credentials must no longer be used")
        expect(client.events == ["pause A 7"], "the session must continue with the new credentials")
        await rig.settle()
        expect(resolver.requests == ["B"] && rig.driver.ids == ["A", "B"], "the lookahead must be resolved again")

        // 古い認証情報での解決が後から終わっても、二重に積んではならない。
        for isLoading in [true, false] {
            let pending = Rig(account: account)
            pending.resolver.gated = [isLoading ? "A" : "B"]
            pending.engine.play(items: tracks(["A", "B"]))
            if isLoading {
                pending.engine.seek(to: 30)
            } else {
                await pending.settle(lookahead: false)
            }
            await pending.resolver.waitForRequest(isLoading ? "A" : "B")
            let stale = isLoading ? pending.engine.loadTask : pending.engine.lookaheadTask
            let renewed = FakeStreamResolver()
            pending.engine.configureDependencies(
                account: account, streamResolver: renewed, reportingClient: client, nowPlaying: pending.sink)
            pending.resolver.open()
            await stale?.value
            await pending.settle()
            expect(renewed.requests == (isLoading ? ["A", "B"] : ["B"]), "pending streams must be resolved again")
            expect(pending.driver.ids == ["A", "B"] && pending.engine.isPlaying, "each track must be queued once")
            expect(pending.engine.currentTime == (isLoading ? 30 : 0), "the chosen position must survive")
        }
    }

    private static func stopsForDifferentAccount() async {
        let others = [
            PlaybackAccount(serverURL: account.serverURL, userID: "other"),
            PlaybackAccount(serverURL: URL(filePath: "/other"), userID: account.userID),
        ]
        for other in others {
            let rig = Rig(account: account)
            rig.engine.play(items: tracks(["A", "B"]))
            await rig.settle()
            rig.driver.tick(7)
            // 次の曲の解決が古いサーバーで止まったまま、接続先が変わる。
            rig.resolver.gated = ["B"]
            rig.engine.playNext()
            await rig.resolver.waitForRequest("B")
            let stale = rig.engine.loadTask
            let client = RecordingReportingClient()
            rig.engine.configureDependencies(
                account: other, streamResolver: FakeStreamResolver(), reportingClient: client, nowPlaying: rig.sink)
            expect(rig.engine.queue.isEmpty && rig.driver.rate == 0 && rig.sink.isCleared, "playback must stop")
            rig.resolver.open()
            await stale?.value
            expect(rig.driver.ids.isEmpty && rig.engine.actualState == .idle, "a stale stream must not be queued")
            await rig.client.waitForEvents(2)
            expect(rig.client.events == ["start A 0", "stop A 7"], "the old server must see the session end")

            rig.engine.play(items: tracks(["C"]))
            await rig.settle()
            await rig.engine.flushReporter()
            expect(client.events == ["start C 0"], "the new server must only see its own session")
        }

        let playing = Rig(account: account)
        playing.engine.play(items: tracks(["A"]))
        await playing.settle()
        playing.driver.tick(9)
        playing.engine.configureDependencies(
            account: others[0], streamResolver: playing.resolver, reportingClient: RecordingReportingClient(),
            nowPlaying: playing.sink)
        await playing.client.waitForEvents(2)
        expect(playing.client.events == ["start A 0", "stop A 9"], "an audible session must end on the old server")
    }

    // MARK: - 回線別の音質

    private static func selectsQualityByNetworkPath() async {
        let unconfigured = Rig()
        expect(unconfigured.network.started, "the engine must start watching the network path")
        unconfigured.network.setCellular(true)
        unconfigured.engine.play(items: tracks(["A", "B"]))
        await unconfigured.settle()
        expect(
            unconfigured.resolver.takeQualities() == ["A high", "B high"],
            "missing settings must fall back to high quality on any path")

        // 検証の失敗は `exit` で抜けて後始末が走らないので、利用者の設定には初めから触れない。
        let suite = FileManager.default.temporaryDirectory.path + "/musicfin-playback-engine-tests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            expect(false, "the temporary defaults must be available")
            return
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = PlaybackSettings(defaults: defaults)
        // 未注入時の既定と取り違えないよう、どちらも .high 以外にする。
        settings.wifiQuality = .lossless
        settings.cellularQuality = .saver

        let rig = Rig()
        rig.engine.configure(settings: settings)
        rig.engine.play(items: tracks(["A", "B", "C", "D"]))
        await rig.settle()
        expect(rig.resolver.takeQualities() == ["A lossless", "B lossless"], "Wi-Fi must use its own quality")

        rig.driver.calls = []
        rig.network.setCellular(true)
        await rig.settle()
        expect(
            rig.resolver.takeQualities().isEmpty && rig.driver.calls.isEmpty && rig.driver.ids == ["A", "B"],
            "a path change must not replace the audible or queued tracks")
        rig.driver.end()
        rig.driver.advance()
        await rig.settle()
        expect(rig.driver.ids == ["B", "C"], "the queued track must still be promoted")
        expect(rig.resolver.takeQualities() == ["C saver"], "the next lookahead must use the cellular quality")
        rig.engine.playNext()
        await rig.settle()
        expect(rig.resolver.takeQualities() == ["C saver", "D saver"], "a new load must use the cellular quality")

        rig.network.setCellular(false)
        rig.engine.play(at: 0)
        await rig.settle()
        expect(rig.resolver.takeQualities() == ["A lossless", "B lossless"], "returning to Wi-Fi must restore quality")
    }

    // MARK: - ロック画面との連携

    private static func forwardsRemoteCommands() async {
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

    private static func updatesNowPlayingSinkAccurately() async {
        let rig = await Rig.playing(["A", "B"])
        let sink = rig.sink
        expect(sink.takeUpdates() == [.init("A", isPlaying: true, position: 0)], "starting must publish the track")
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
    private static func leavesSteadyProgressToTheSystem() async {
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
    private static func correctsElapsedAfterDiscontinuities() async {
        let rig = await Rig.playing(["A", "B"])
        let sink = rig.sink
        rig.play(for: 2)
        _ = (sink.takeUpdates(), sink.takeElapsed())

        // 待っている間も補間は進むため、入りと戻りの両方で位置を合わせる。
        rig.driver.onTimeControlStateChange?(.waiting)
        expect(sink.takeElapsed() == [.init(position: 2, isPlaying: true)], "a stall must publish its position")
        rig.driver.onTimeControlStateChange?(.waiting)
        expect(sink.takeElapsed().isEmpty, "a repeated state must not publish again")
        rig.clock.advance(by: .seconds(6))
        rig.driver.onTimeControlStateChange?(.playing)
        expect(sink.takeElapsed() == [.init(position: 2, isPlaying: true)], "a recovery must undo the interpolation")
        rig.play(for: 2)
        expect(sink.takeElapsed().isEmpty, "a recovered track must be interpolated again")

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

    private static func wrapsPreviousTrackWhenRepeatAll() async {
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

    fileprivate static func tracks(_ ids: [String]) -> [MediaItem] {
        ids.map { MediaItem(id: $0, runTimeTicks: TimeInterval(100).ticks) }
    }

    fileprivate static func expect(
        _ condition: @autoclosure () -> Bool, _ message: String, line: UInt = #line
    ) {
        guard condition() else {
            FileHandle.standardError.write(Data("PlaybackEngine failed (line \(line)): \(message)\n".utf8))
            exit(1)
        }
    }
}

/// 退行したときに CI を止め続けないよう、待ち時間に上限を設ける。
private func waitUntil(_ message: String, _ condition: () -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(10)
    while !condition() {
        PlaybackEngineTests.expect(ContinuousClock.now < deadline, message)
        await Task.yield()
    }
}

// MARK: - 組み立て

private final class Rig {
    let driver = FakePlaybackQueueDriver()
    let session = FakeAudioSession()
    let sink = FakeNowPlayingSink()
    let network = FakeNetworkPathMonitor()
    let clock = FakeClock()
    let resolver = FakeStreamResolver()
    let client = RecordingReportingClient()
    let engine: PlaybackEngine

    init(account: PlaybackAccount? = nil) {
        engine = PlaybackEngine(
            driver: driver, audioSession: session, networkMonitor: network, now: { [clock] in clock.now },
            shuffle: { $0.reversed() })
        engine.configureDependencies(
            account: account, streamResolver: resolver, reportingClient: client, nowPlaying: sink)
    }

    static func playing(
        _ ids: [String], startingAt index: Int = 0, repeatMode: PlaybackEngine.RepeatMode = .off
    ) async -> Rig {
        let rig = Rig()
        while rig.engine.repeatMode != repeatMode { rig.engine.cycleRepeatMode() }
        rig.engine.play(items: PlaybackEngineTests.tracks(ids), startingAt: index)
        await rig.settle()
        return rig
    }

    /// 実機と同じ 0.2 秒間隔で、時計と曲の位置を揃えて進める。
    func play(for seconds: Int) {
        let start = engine.currentTime
        for step in 1...(seconds * 5) {
            clock.advance(by: .milliseconds(200))
            driver.tick(start + Double(step) / 5)
        }
    }

    func settle(lookahead: Bool = true) async {
        await engine.loadTask?.value
        if lookahead { await engine.lookaheadTask?.value }
    }

    func expectReports(_ expected: [String], _ message: String, line: UInt = #line) async {
        await engine.flushReporter()
        PlaybackEngineTests.expect(client.events == expected, "\(message): \(client.events)", line: line)
    }
}

// MARK: - 偽物

/// 実機と同じく、キューを空にしても再生レートは残り、残ったまま曲を積むと鳴り始める。
private final class FakePlaybackQueueDriver: PlaybackQueueDriver {
    var onCurrentItemChange: ((UUID?) -> Void)?
    var onItemDidPlayToEnd: ((UUID) -> Void)?
    var onItemFailed: ((UUID, String) -> Void)?
    var onItemFailedToPlayToEnd: ((UUID, String) -> Void)?
    var onTimeUpdate: ((UUID, TimeInterval) -> Void)?
    var onTimeControlStateChange: ((PlaybackTimeControlState) -> Void)?

    var items: [(handle: UUID, id: String)] = []
    var tracked: Set<UUID> = []
    var statuses: [UUID: PlaybackItemStatus] = [:]
    var rate = 0.0
    var endAction = PlaybackEndAction.advance
    var failsNextInsert = false
    var holdsSeeks = false
    /// この回数だけ、位置を動かさずにシークを中断する。
    var interruptedSeeks = 0
    var position: TimeInterval = 0
    var calls: [String] = []
    private var seeks: [@MainActor (Bool) -> Void] = []

    var ids: [String] { items.map(\.id) }
    var currentItemHandle: UUID? { items.first.map(\.handle).flatMap { tracked.contains($0) ? $0 : nil } }
    var currentItemDuration: TimeInterval? { nil }
    var currentItemTime: TimeInterval? { items.isEmpty ? nil : position }
    var timeControlState: PlaybackTimeControlState { rate == 0 ? .paused : items.isEmpty ? .waiting : .playing }

    func itemStatus(for handle: UUID) -> PlaybackItemStatus? {
        statuses[handle] ?? (tracked.contains(handle) ? .readyToPlay : nil)
    }

    func setActionAtItemEnd(_ action: PlaybackEndAction) { endAction = action }

    func insert(url: URL, after previousHandle: UUID?) -> UUID? {
        defer { failsNextInsert = false }
        let previous = items.firstIndex { $0.handle == previousHandle }
        guard !failsNextInsert, previousHandle == nil || previous != nil else { return nil }
        let handle = UUID()
        tracked.insert(handle)
        items.insert((handle, url.lastPathComponent), at: previous.map { $0 + 1 } ?? items.count)
        if items.count == 1 { notifyCurrentItem() }
        return handle
    }

    func remove(handle: UUID) {
        tracked.remove(handle)
        let wasCurrent = items.first?.handle == handle
        items.removeAll { $0.handle == handle }
        if wasCurrent { notifyCurrentItem() }
    }

    func retire(handle: UUID) { tracked.remove(handle) }

    func removeAllItems(keeping handle: UUID?) {
        calls.append("removeAll")
        let kept = handle.flatMap { tracked.contains($0) ? ($0, statuses[$0]) : nil }
        clearSilently()
        if let kept {
            tracked = [kept.0]
            statuses[kept.0] = kept.1
        }
        notifyCurrentItem()
    }

    func play() {
        calls.append("play")
        rate = 1
        onTimeControlStateChange?(timeControlState)
    }

    func pause() {
        calls.append("pause")
        systemPause()
    }

    func seek(to time: TimeInterval, completion: @escaping @MainActor (Bool) -> Void) {
        calls.append("seek \(Int(time))")
        seeks.append(completion)
        guard !holdsSeeks else { return }
        if interruptedSeeks > 0 {
            interruptedSeeks -= 1
            completeSeek(finished: false)
        } else {
            position = time
            completeSeek()
        }
    }

    // 以下はテストから起こす出来事。

    func completeSeek(finished: Bool = true) { seeks.removeFirst()(finished) }
    func systemPause() {
        rate = 0
        onTimeControlStateChange?(.paused)
    }
    func end() { if let handle = currentItemHandle { onItemDidPlayToEnd?(handle) } }
    /// 実物と同じく、追跡をやめた曲の失敗は届けない。
    func failToPlayToEnd(_ handle: UUID) {
        guard tracked.contains(handle) else { return }
        statuses[handle] = .failed("offline")
        onItemFailedToPlayToEnd?(handle, "offline")
    }
    func tick(_ seconds: TimeInterval) {
        position = seconds
        if let handle = currentItemHandle { onTimeUpdate?(handle, seconds) }
    }
    func advance(notifies: Bool = true) {
        if !items.isEmpty { items.removeFirst() }
        position = 0
        if notifies { notifyCurrentItem() }
    }
    func clearSilently() {
        items = []
        tracked = []
        statuses = [:]
    }
    private func notifyCurrentItem() {
        onCurrentItemChange?(currentItemHandle)
        onTimeControlStateChange?(timeControlState)
    }
}

private final class FakeClock {
    private(set) var now = ContinuousClock.now

    func advance(by duration: Duration) { now += duration }
}

private final class FakeAudioSession: PlaybackAudioSession {
    var onInterruptionBegan: (() -> Void)?
    var onInterruptionEnded: ((_ shouldResume: Bool) -> Void)?
    var onRouteUnavailable: (() -> Void)?
    var activations = 0

    func activate() { activations += 1 }
}

private final class FakeNowPlayingSink: PlaybackNowPlayingSink {
    struct Update: Equatable {
        let itemID: String?
        let isPlaying: Bool
        let position: TimeInterval
        let duration: TimeInterval

        init(_ itemID: String?, isPlaying: Bool, position: TimeInterval, duration: TimeInterval = 100) {
            self.itemID = itemID
            self.isPlaying = isPlaying
            self.position = position
            self.duration = duration
        }
    }

    struct Elapsed: Equatable {
        let position: TimeInterval
        let isPlaying: Bool
    }

    var isCleared = false
    private(set) var clearCount = 0
    private var updates: [Update] = []
    private var elapsedUpdates: [Elapsed] = []

    func update(item: MediaItem?, isPlaying: Bool, position: TimeInterval, duration: TimeInterval) {
        isCleared = false
        let update = Update(item?.id, isPlaying: isPlaying, position: position, duration: duration)
        // 同じ内容の再送は表示を変えないので、回数の違いで失敗しないようまとめる。
        if updates.last != update { updates.append(update) }
    }

    func updateElapsed(_ position: TimeInterval, isPlaying: Bool) {
        elapsedUpdates.append(Elapsed(position: position, isPlaying: isPlaying))
    }

    func clear() {
        isCleared = true
        clearCount += 1
    }

    /// 操作ごとの差分だけを比べられるよう、読み出したら空にする。
    func takeUpdates() -> [Update] {
        defer { updates = [] }
        return updates
    }

    func takeElapsed() -> [Elapsed] {
        defer { elapsedUpdates = [] }
        return elapsedUpdates
    }
}

private final class FakeNetworkPathMonitor: NetworkPathMonitoring {
    var onCellularChange: ((Bool) -> Void)?
    private(set) var started = false

    func start() { started = true }
    func setCellular(_ isCellular: Bool) { onCellularChange?(isCellular) }
}

/// 曲ごとに解決を止められるようにし、読み込み中の操作を時間待ちなしで再現する。
@MainActor
private final class FakeStreamResolver: PlaybackStreamResolving {
    var requests: [String] = []
    private var qualityRequests: [(itemID: String, quality: StreamQuality)] = []
    var gated: Set<String> = []
    var failing: Set<String> = []
    var onRequest: ((String) -> Void)?
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func resolvedAudioStreamURL(itemID: String, quality: StreamQuality) async throws -> URL {
        requests.append(itemID)
        qualityRequests.append((itemID, quality))
        onRequest?(itemID)
        if gated.contains(itemID) { await withCheckedContinuation { waiters.append($0) } }
        if failing.contains(itemID) { throw URLError(.notConnectedToInternet) }
        return URL(filePath: "/\(itemID)")
    }

    func open() {
        gated = []
        for waiter in waiters { waiter.resume() }
        waiters = []
    }

    func takeQualities() -> [String] {
        defer { qualityRequests = [] }
        return qualityRequests.map { "\($0.itemID) \($0.quality.rawValue)" }
    }

    func waitForRequest(_ id: String) async {
        await waitUntil("\(id) must be requested") { requests.contains(id) }
    }
}

@MainActor
private final class RecordingReportingClient: PlaybackReportingClient {
    var events: [String] = []
    var sessions: [String] = []

    func reportPlaybackStart(_ body: PlaybackProgressBody) async throws {
        sessions.append(body.playSessionId)
        record("start", body.itemId, body.positionTicks)
    }

    func reportPlaybackProgress(_ body: PlaybackProgressBody) async throws {
        record(body.isPaused ? "pause" : "resume", body.itemId, body.positionTicks)
    }

    func reportPlaybackStopped(_ body: PlaybackStoppedBody) async throws {
        record("stop", body.itemId, body.positionTicks)
    }

    func waitForEvents(_ count: Int) async {
        await waitUntil("\(count) reports must arrive") { events.count >= count }
    }

    private func record(_ kind: String, _ itemID: String, _ ticks: Int64) {
        events.append("\(kind) \(itemID) \(Int(ticks.secondsFromTicks))")
    }
}
