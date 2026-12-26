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
        await withdrawsLateRetries()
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

    /// 失敗した曲の自動の再試行が始まった後でも、利用者の操作と割り込みを優先する。
    private static func withdrawsLateRetries() async {
        let withdrawals: [(name: String, state: PlaybackEngine.ActualState, act: (Rig) -> Void)] = [
            ("pausing", .paused, { $0.engine.pause() }),
            ("stopping", .idle, { $0.engine.stop() }),
            ("losing the output", .paused, { $0.session.onRouteUnavailable?() }),
            ("an interruption", .paused, { $0.session.onInterruptionBegan?() }),
            ("skipping", .playing, { $0.engine.playNext() }),
            (
                "another account", .idle,
                { $0.engine.configureDependencies(streamResolver: nil, reportingClient: nil, nowPlaying: nil) }
            ),
        ]
        for (name, state, withdraw) in withdrawals {
            let rig = await Rig.playing(["A", "B"])
            rig.resolver.gated = ["A"]
            cutConnection(rig)
            expect(rig.engine.actualState == .loading, "the retry must be under way")
            await rig.resolver.waitForRequest("A")
            withdraw(rig)
            rig.resolver.open()
            await rig.settle()
            expect(rig.engine.actualState == state, "\(name) must win over the retry: \(rig.engine.actualState)")
            expect(rig.engine.isPlaying == (state == .playing), "\(name) must decide whether to play")
            if state == .playing { expect(rig.engine.currentItem?.id == "B", "the chosen track must play") }
        }

        // 止めている曲の失敗は、つながっていても鳴らし直さない。
        let paused = await Rig.playing(["A"])
        paused.engine.pause()
        cutConnection(paused)
        await paused.settle()
        expect(paused.engine.actualState == .failed && paused.driver.rate == 0, "a paused track must stay silent")
    }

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

    /// 曲を集めている間に利用者が別の操作をしたら、遅れて届いた曲で上書きしない。
    private static func invalidatesStalePlaybackRequests() async {
        let account = PlaybackAccount(serverURL: URL(filePath: "/server"), userID: "a")
        let other = PlaybackAccount(serverURL: URL(filePath: "/server"), userID: "b")
        func configure(_ rig: Rig, _ account: PlaybackAccount) {
            rig.engine.configureDependencies(
                account: account, streamResolver: rig.resolver, reportingClient: rig.client, nowPlaying: rig.sink)
        }
        let actions: [(name: String, keeps: Bool, act: (Rig) -> Void)] = [
            ("another request", false, { _ = $0.engine.beginAsyncPlaybackRequest() }),
            ("playing other tracks", false, { $0.engine.play(items: tracks(["B"])) }),
            ("shuffling other tracks", false, { $0.engine.play(items: tracks(["B", "C"]), shuffled: true) }),
            ("stopping", false, { $0.engine.stop() }),
            ("another account", false, { configure($0, other) }),
            ("renewing the token", true, { configure($0, account) }),
            ("pausing", false, { $0.engine.pause() }),
            ("losing the output", false, { $0.session.onRouteUnavailable?() }),
            ("an interruption", false, { $0.session.onInterruptionBegan?() }),
            ("choosing from the queue", false, { $0.engine.play(at: 2) }),
            (
                "skipping to the preloaded track", false,
                {
                    expect($0.engine.lookahead != nil, "the next track must be preloaded")
                    $0.engine.playNext()
                }
            ),
            (
                "skipping before the preload", false,
                {
                    $0.engine.discardLookahead()
                    $0.engine.playNext()
                    expect($0.engine.actualState == .loading, "the next track must be loaded again")
                }
            ),
            ("going back", false, { $0.engine.playPrevious() }),
            // 曲末の自動送りは利用者の選択ではないので、待っている曲を捨てさせない。
            (
                "advancing without a gap", true,
                {
                    $0.driver.end()
                    $0.driver.advance()
                    expect($0.engine.currentIndex == 2, "the queue must advance by itself")
                }
            ),
            (
                "advancing without the preload", true,
                {
                    $0.engine.discardLookahead()
                    $0.driver.end()
                    $0.driver.advance()
                    expect($0.engine.currentIndex == 2, "the queue must advance by loading again")
                }
            ),
            ("queueing", true, { $0.engine.appendToQueue(tracks(["B"])) }),
            ("playing nothing", true, { $0.engine.play(items: []) }),
        ]
        for (name, keeps, act) in actions {
            let rig = Rig(account: account)
            // 前後の曲へ実際に移れるよう、キューの途中から始める。
            rig.engine.play(items: tracks(["A", "B", "C"]), startingAt: 1)
            await rig.settle()
            let token = rig.engine.beginAsyncPlaybackRequest()
            expect(rig.engine.isCurrentPlaybackRequest(token), "a new request must be current")
            act(rig)
            await rig.settle()
            expect(rig.engine.isCurrentPlaybackRequest(token) == keeps, "\(name): the request's validity")
        }

        // まだ何も鳴っていないときに取得を始め、その間に電話やイヤホンの取り外しがあった場合。
        for lose in [{ $0.session.onRouteUnavailable?() }, { $0.session.onInterruptionBegan?() }] as [(Rig) -> Void] {
            let idle = Rig(account: account)
            let token = idle.engine.beginAsyncPlaybackRequest()
            lose(idle)
            expect(!idle.engine.isCurrentPlaybackRequest(token), "a lost output must cancel the first request")
        }
    }

    static func stopsWhenSignedOut() async {
        await invalidatesStalePlaybackRequests()
        let rig = await Rig.playing(["A"])
        rig.driver.tick(7)
        let reporter = rig.engine.reporter
        rig.engine.configureDependencies(streamResolver: nil, reportingClient: nil, nowPlaying: nil)
        await reporter?.flush()
        await rig.client.waitForEvents(2)
        expect(rig.client.events == ["start A 0", "stop A 7"], "signing out must finish the session")
        expect(rig.engine.queue.isEmpty && rig.driver.rate == 0 && rig.sink.isCleared, "signing out must stop playback")
    }

    // MARK: - 行から始めた再生の続き

    private static let libraryIDs = (0..<250).map { "T\($0)" }

    /// 先頭の 100 曲で再生を始め、全 250 曲が届くまでの間に `act` を挟む。
    private static func continuing(
        fetching result: Result<[String], any Error> = .success(libraryIDs), cancels: Bool = false,
        during act: (Rig) async -> Void
    ) async -> (rig: Rig, failures: [String]) {
        let rig = await Rig.playing(Array(libraryIDs.prefix(100)), startingAt: 50)
        let generation = rig.engine.queueGeneration
        let (gate, opener) = AsyncStream<Void>.makeStream()
        var (started, failures) = (false, [String]())
        let continuation = Task {
            await rig.engine.appendRemainingTracks(
                expectedQueueGeneration: generation, onFailure: { failures.append($0) },
                fetchingAll: {
                    started = true
                    for await _ in gate {}
                    return tracks(try result.get())
                })
        }
        await waitUntil("the rest must be requested") { started }
        await act(rig)
        await rig.settle()
        let before = (rig.engine.currentItem?.id, rig.engine.isPlaying, rig.engine.actualState, rig.driver.rate)
        if cancels { continuation.cancel() }
        opener.finish()
        await continuation.value
        await rig.settle()
        let after = (rig.engine.currentItem?.id, rig.engine.isPlaying, rig.engine.actualState, rig.driver.rate)
        expect(before == after, "the continuation must not alter playback: \(before) \(after)")
        return (rig, failures)
    }

    /// キューを替えない操作では続きを足し、替える操作では捨てる。
    static func continuesQueueFromRow() async {
        let kept: [(name: String, current: Int, plays: Bool, act: (Rig) -> Void)] = [
            ("no interaction", 50, true, { _ in }),
            ("skipping", 51, true, { $0.engine.playNext() }),
            ("going back", 49, true, { $0.engine.playPrevious() }),
            ("choosing the last loaded track", 99, true, { $0.engine.play(at: 99) }),
            ("pausing", 50, false, { $0.engine.pause() }),
            ("pausing and resuming", 50, true, { _ = ($0.engine.pause(), $0.engine.play()) }),
            ("an interruption", 50, false, { $0.session.onInterruptionBegan?() }),
            (
                "a finished interruption", 50, true,
                { _ = ($0.session.onInterruptionBegan?(), $0.session.onInterruptionEnded?(true)) }
            ),
            ("losing the output", 50, false, { $0.session.onRouteUnavailable?() }),
        ]
        for (name, current, plays, act) in kept {
            let (rig, _) = await continuing { act($0) }
            expect(rig.engine.queue.map(\.id) == libraryIDs, "\(name): the whole library must be queued in order")
            expect(rig.engine.currentIndex == current && rig.engine.isPlaying == plays, "\(name): playback changed")
            expect(rig.driver.ids == ["T\(current)", "T\(current + 1)"], "\(name): \(rig.driver.ids)")
        }

        let dropped: [(name: String, queue: [String], act: (Rig) -> Void)] = [
            ("playing other tracks", ["X", "Y"], { $0.engine.play(items: tracks(["X", "Y"])) }),
            // 同じ曲でも選び直したら別のキューなので、前の続きは足さない。
            ("playing the same track again", ["T50"], { $0.engine.play(items: tracks(["T50"])) }),
            ("stopping", [], { $0.engine.stop() }),
            (
                "signing out", [],
                { $0.engine.configureDependencies(streamResolver: nil, reportingClient: nil, nowPlaying: nil) }
            ),
        ]
        for (name, queue, act) in dropped {
            let (rig, _) = await continuing { act($0) }
            expect(rig.engine.queue.map(\.id) == queue, "\(name) must discard the stale continuation")
            expect(!queue.isEmpty || rig.driver.tracked.isEmpty, "\(name) must leave nothing loaded")
        }
        let (cancelled, _) = await continuing(cancels: true) { _ in }
        expect(cancelled.engine.queue.count == 100, "a cancelled continuation must not be appended")

        let shuffled = await continuing { $0.engine.toggleShuffle() }.rig.engine
        let tail = Array(libraryIDs.suffix(150))
        expect(shuffled.queue.suffix(150).map(\.id) == tail.reversed(), "a shuffled queue must shuffle the rest")
        shuffled.toggleShuffle()
        expect(shuffled.queue.map(\.id) == libraryIDs, "unshuffling must restore the library order")
        let offline = Result<[String], any Error>.failure(URLError(.notConnectedToInternet))
        let shown = await continuing(fetching: offline) { $0.engine.pause() }.failures
        let hidden = await continuing(fetching: offline) { $0.engine.stop() }.failures
        expect(shown.count == 1 && hidden.isEmpty, "only a failure of the current queue must be shown")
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
