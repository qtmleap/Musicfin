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
            rig.engine.play(items: tracks(["A", "B", "D"]))
            await rig.settle()
            rig.driver.tick(7)
            // 選んだ曲の解決が古いサーバーで止まったまま、接続先が変わる。
            rig.resolver.gated = ["D"]
            rig.engine.play(at: 2)
            await rig.resolver.waitForRequest("D")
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

        let audible = rig.driver.currentItemHandle
        let stale = rig.driver.items[1].handle
        rig.driver.calls = []
        rig.network.setCellular(true)
        await rig.settle()
        expect(rig.resolver.takeQualities() == ["B saver"], "a path change must renew only the queued track")
        expect(rig.driver.ids == ["A", "B"] && !rig.driver.tracked.contains(stale), "the old lookahead must go")
        expect(
            rig.driver.currentItemHandle == audible && rig.driver.calls.isEmpty,
            "a path change must not touch the audible track")
        rig.network.setCellular(true)
        await rig.settle()
        expect(rig.resolver.takeQualities().isEmpty, "the same path must not resolve again")
        rig.driver.end()
        rig.driver.advance()
        await rig.settle()
        expect(rig.driver.ids == ["B", "C"], "the queued track must still be promoted")
        expect(rig.resolver.takeQualities() == ["C saver"], "the next lookahead must use the cellular quality")
        rig.engine.playNext()
        await rig.settle()
        expect(rig.resolver.takeQualities() == ["D saver"], "a skip must reuse C and only look ahead to D")

        rig.network.setCellular(false)
        await rig.settle()
        expect(rig.resolver.takeQualities() == ["D lossless"], "returning to Wi-Fi must renew the lookahead")
        rig.engine.play(at: 0)
        await rig.settle()
        expect(rig.resolver.takeQualities() == ["A lossless", "B lossless"], "returning to Wi-Fi must restore quality")
        await renewsLookaheadForSettings(rig, settings)
    }

    /// 設定画面での変更は、鳴っている曲を止めずに次の曲から効く。
    private static func renewsLookaheadForSettings(_ rig: Rig, _ settings: PlaybackSettings) async {
        let audible = rig.driver.currentItemHandle
        // 監視は 1 度の変化で終わるので、続けて変えても追えることまで確かめる。
        for quality in [StreamQuality.high, .saver] {
            settings.wifiQuality = quality
            await waitUntil("\(quality) must be observed") { rig.engine.lookaheadQuality == quality }
            await rig.settle()
            expect(rig.resolver.takeQualities() == ["B \(quality.rawValue)"], "only the lookahead must be renewed")
            expect(rig.driver.ids == ["A", "B"], "the renewed track must be queued once: \(rig.driver.ids)")
            expect(rig.driver.currentItemHandle == audible && rig.driver.rate == 1, "the audible track must survive")
        }
        // 使っていない回線の音質は、次の曲に影響しない。
        settings.cellularQuality = .lossless
        for _ in 0..<50 { await Task.yield() }
        await rig.settle()
        expect(rig.resolver.takeQualities().isEmpty, "the other path's quality must not matter")

        // 解決中の先読みは古い音質のものなので、後から届いても積まない。
        rig.resolver.gated = ["B"]
        settings.wifiQuality = .high
        await waitUntil("the change must be observed") { rig.engine.lookaheadQuality == .high }
        let stale = rig.engine.lookaheadTask
        settings.wifiQuality = .lossless
        await waitUntil("the second change must be observed") { rig.engine.lookaheadQuality == .lossless }
        rig.resolver.open()
        await stale?.value
        await rig.settle()
        expect(rig.driver.ids == ["A", "B"], "a stale quality must not be queued twice: \(rig.driver.ids)")

        // 曲末で昇格を待っている曲を外すと、継ぎ目が途切れる。
        let next = rig.driver.items[1].handle
        rig.driver.end()
        rig.network.setCellular(true)
        settings.cellularQuality = .saver
        for _ in 0..<50 { await Task.yield() }
        rig.driver.advance()
        await rig.settle()
        expect(rig.driver.currentItemHandle == next, "a pending promotion must stay gapless")
        expect(rig.resolver.takeQualities().last == "C saver", "the following track must use the new quality")
    }
}
