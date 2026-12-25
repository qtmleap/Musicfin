import Foundation

/// 中断されたシーク・回線の途切れ・遅れて届く失敗からの回復。
extension PlaybackEngineTests {
    // MARK: - 中断されたシーク

    static func recoversInterruptedRewind() async {
        await retriesWhenConnectionReturns()
        await boundsConnectionRetries()
        await leavesUnrelatedFailuresAlone()
        await respectsUserWhileDisconnected()
        classifiesNetworkErrors()
        await retriesLateNetworkFailures()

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

    // MARK: - 回線の復帰

    private static func failCurrentItem(_ rig: Rig) {
        if let handle = rig.driver.currentItemHandle { rig.driver.onItemFailed?(handle, "offline") }
    }

    private static func retriesWhenConnectionReturns() async {
        // 切断の知らせは、曲の失敗より後に届くこともある。
        for losesFirst in [true, false] {
            let rig = await Rig.playing(["A", "B"])
            rig.driver.tick(8)
            if losesFirst { rig.engine.handleConnectivityChange(false) }
            failCurrentItem(rig)
            if !losesFirst { rig.engine.handleConnectivityChange(false) }
            expect(rig.engine.actualState == .failed && !rig.engine.isPlaying, "a cut connection must stop playback")
            expect(rig.engine.playbackError?.trackID == "A", "the failure must still be published")
            rig.engine.handleConnectivityChange(true)
            await rig.settle()
            expect(rig.engine.actualState == .playing && rig.engine.currentTime == 8, "it must resume where it stopped")
            expect(rig.engine.playbackError == nil && rig.driver.ids == ["A", "B"], "the queue must be restored")
            rig.driver.calls = []
            rig.engine.handleConnectivityChange(true)
            expect(rig.driver.calls.isEmpty, "a repeated notice must not reload")
            await rig.expectReports(["start A 0", "stop A 8", "start A 8"], "the recovery must be a new session")
        }

        // URL を解決できなかった失敗は、切断を知らされていなくても通信が原因だと分かる。
        let unresolved = Rig()
        unresolved.resolver.failing = ["A"]
        unresolved.engine.play(items: tracks(["A"]))
        await unresolved.settle()
        unresolved.clock.advance(by: .seconds(60))
        unresolved.engine.handleConnectivityChange(false)
        unresolved.resolver.failing = []
        unresolved.engine.handleConnectivityChange(true)
        await unresolved.settle()
        expect(unresolved.engine.actualState == .playing, "a failed resolution must be retried")
    }

    private static func boundsConnectionRetries() async {
        let rig = Rig()
        rig.resolver.failing = ["A"]
        rig.engine.handleConnectivityChange(false)
        rig.engine.play(items: tracks(["A"]))
        await rig.settle()
        func reconnect() async {
            rig.engine.handleConnectivityChange(false)
            rig.engine.handleConnectivityChange(true)
            await rig.settle()
        }
        for _ in 1...4 { await reconnect() }
        expect(rig.resolver.requests.count == 3, "the retries must be bounded: \(rig.resolver.requests)")
        expect(rig.engine.actualState == .failed, "an exhausted recovery must stay retryable")

        // 利用者が選び直すか、音が実際に進めば、次の失敗は新しく数える。
        rig.engine.retryCurrentTrack()
        await rig.settle()
        rig.resolver.failing = []
        await reconnect()
        expect(rig.engine.actualState == .playing, "a manual retry must renew the budget")
        for position in [5.0, 10, 15] {
            rig.driver.tick(position)
            rig.engine.handleConnectivityChange(false)
            failCurrentItem(rig)
            await reconnect()
            expect(rig.engine.actualState == .playing, "a later failure must have its own budget")
            expect(rig.engine.currentTime == position, "each recovery must keep the position")
        }
    }

    /// 壊れた曲の失敗まで待つと、後で圏外を通っただけで突然鳴り出してしまう。
    private static func leavesUnrelatedFailuresAlone() async {
        let rig = await Rig.playing(["A", "B"])
        failCurrentItem(rig)
        rig.clock.advance(by: .seconds(60))
        rig.driver.calls = []
        rig.engine.handleConnectivityChange(false)
        rig.engine.handleConnectivityChange(true)
        await rig.settle()
        expect(rig.driver.calls.isEmpty && rig.engine.actualState == .failed, "an unrelated failure must stay put")

        let playing = await Rig.playing(["A", "B"])
        playing.driver.calls = []
        playing.engine.handleConnectivityChange(false)
        playing.engine.handleConnectivityChange(true)
        await playing.settle()
        expect(playing.driver.calls.isEmpty && playing.engine.isPlaying, "buffered playback must not be interrupted")
    }

    private static func respectsUserWhileDisconnected() async {
        let withdrawals: [(name: String, act: (Rig) -> Void)] = [
            ("pausing", { $0.engine.pause() }),
            ("stopping", { $0.engine.stop() }),
            ("losing the output", { $0.session.onRouteUnavailable?() }),
            ("an interruption", { $0.session.onInterruptionBegan?() }),
        ]
        for (name, withdraw) in withdrawals {
            let rig = await Rig.playing(["A", "B"])
            rig.driver.tick(8)
            rig.engine.handleConnectivityChange(false)
            failCurrentItem(rig)
            withdraw(rig)
            rig.driver.calls = []
            rig.engine.handleConnectivityChange(true)
            await rig.settle()
            expect(rig.driver.calls.isEmpty && !rig.engine.isPlaying, "\(name) must cancel the recovery")
            guard name == "an interruption" else { continue }
            rig.session.onInterruptionEnded?(true)
            await rig.settle()
            expect(
                rig.engine.actualState == .playing && rig.engine.currentTime == 8,
                "the end of the interruption must take over the recovery")
        }

        // もともと止めていた曲の失敗は、つながり直しても鳴らさない。
        let paused = await Rig.playing(["A", "B"])
        paused.engine.pause()
        paused.engine.handleConnectivityChange(false)
        failCurrentItem(paused)
        paused.engine.handleConnectivityChange(true)
        await paused.settle()
        expect(!paused.engine.isPlaying && paused.driver.rate == 0, "a paused track must stay silent")
    }

    private static func classifiesNetworkErrors() {
        func wrapped(_ error: any Error, by key: String = NSUnderlyingErrorKey) -> NSError {
            let value: Any = key == NSUnderlyingErrorKey ? error : [error]
            return NSError(domain: "AVFoundationErrorDomain", code: -11_800, userInfo: [key: value])
        }
        let transient: [URLError.Code] = [
            .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost, .cannotFindHost,
            .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff,
        ]
        for code in transient {
            let error = URLError(code)
            let forms: [any Error] = [
                error, NSError(domain: NSURLErrorDomain, code: code.rawValue), wrapped(error), wrapped(wrapped(error)),
                wrapped(error, by: NSMultipleUnderlyingErrorsKey),
            ]
            expect(forms.allSatisfy(TransientNetworkError.matches), "\(code) must be transient however it is wrapped")
        }
        let permanent: [any Error] = [
            URLError(.badServerResponse), URLError(.cancelled), wrapped(URLError(.fileDoesNotExist)),
            NSError(domain: "AVFoundationErrorDomain", code: URLError.Code.timedOut.rawValue), CancellationError(),
        ]
        expect(!permanent.contains(where: TransientNetworkError.matches), "other failures must not be retried")
        expect(!TransientNetworkError.matches(nil), "an unknown failure must not be retried")
    }

    static func cutConnection(_ rig: Rig, _ handle: UUID? = nil) {
        guard let handle = handle ?? rig.driver.currentItemHandle else { return }
        rig.engine.handleItemFailed(handle, message: "offline", isTransientNetworkError: true)
    }

    /// 復帰の知らせが失敗を追い越すと、次の知らせは来ない。待つだけでは、つながっているのに止まったままになる。
    private static func retriesLateNetworkFailures() async {
        let rig = await Rig.playing(["A", "B"])
        func reconnect() {
            rig.engine.handleConnectivityChange(false)
            rig.engine.handleConnectivityChange(true)
        }
        func cut(at position: TimeInterval?, recovers: Bool, _ message: String, line: UInt = #line) async {
            if let position { rig.driver.tick(position) }
            cutConnection(rig)
            await rig.settle()
            expect(rig.engine.actualState == (recovers ? .playing : .failed), message, line: line)
            expect((rig.engine.playbackError == nil) == recovers, "the error must match the outcome", line: line)
            if let position { expect(rig.engine.currentTime == position, "the position must survive", line: line) }
        }
        rig.driver.tick(8)
        reconnect()
        await cut(at: 8, recovers: true, "a failure after the reconnection must be retried at once")
        await rig.expectReports(["start A 0", "stop A 8", "start A 8"], "the recovery must be a new session")
        await cut(at: 9, recovers: false, "a server that keeps cutting must not be retried forever")
        reconnect()
        await rig.settle()
        expect(rig.engine.actualState == .playing, "a later reconnection must still recover")
        rig.clock.advance(by: .seconds(30))
        await cut(at: 40, recovers: true, "a new connection must renew the retry")
        rig.clock.advance(by: .seconds(30))
        await cut(at: 70, recovers: true, "lasting playback must renew the retry")

        // 音が進まないままなら、接続の知らせが何度来ても合わせて 2 回で止める。
        reconnect()
        await cut(at: nil, recovers: true, "the second retry must still be allowed")
        reconnect()
        await cut(at: nil, recovers: false, "both kinds of retry must share the limit")

        // 次の曲へ進んだ後に届いた失敗も同じ。先読みがなくても、2 曲の間を往復し続けない。
        for hasLookahead in [true, false] {
            let departed = await Rig.playing(["A", "B"])
            for recovers in [true, false] {
                let first = departed.driver.items[0].handle
                if !hasLookahead { departed.driver.onItemFailed?(departed.driver.items[1].handle, "broken") }
                departed.driver.tick(8)
                departed.driver.advance()
                await departed.settle()
                expect(departed.engine.currentIndex == 1, "the next track must start first")
                cutConnection(departed, first)
                await departed.settle()
                expect(departed.engine.currentIndex == 0 && departed.engine.currentTime == 8, "A must return at 8")
                expect(departed.engine.actualState == (recovers ? .playing : .failed), "only one retry is allowed")
            }
        }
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
}
