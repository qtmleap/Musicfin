import Foundation

/// 接続先の差し替えと回線別の音質。
extension PlaybackEngineTests {
    // MARK: - 接続先の差し替え

    private static let account = PlaybackAccount(serverURL: URL(filePath: "/server"), userID: "user")

    static func keepsPlayingForSameAccount() async {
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

    static func stopsForDifferentAccount() async {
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

    static func selectsQualityByNetworkPath() async {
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
}
