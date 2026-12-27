import Foundation

/// 退行したときに CI を止め続けないよう、待ち時間に上限を設ける。
func waitUntil(_ message: String, _ condition: () -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(10)
    while !condition() {
        PlaybackEngineTests.expect(ContinuousClock.now < deadline, message)
        await Task.yield()
    }
}

// MARK: - 組み立て

final class Rig {
    let driver = FakePlaybackQueueDriver()
    let session = FakeAudioSession()
    let sink = FakeNowPlayingSink()
    let network = FakeNetworkPathMonitor()
    let clock = FakeClock()
    let resolver = FakeStreamResolver()
    let client = RecordingReportingClient()
    let engine: PlaybackEngine

    init(account: PlaybackAccount? = nil, queuePersistence: (any PlaybackQueuePersisting)? = nil) {
        engine = PlaybackEngine(
            driver: driver, audioSession: session, networkMonitor: network, queuePersistence: queuePersistence,
            now: { [clock] in clock.now }, shuffle: { $0.reversed() })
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
