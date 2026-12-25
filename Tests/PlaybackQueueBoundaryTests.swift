import Foundation

/// 共用の `Rig` と偽物が参照する検証の入口。`PlaybackEngineTests.swift` は `@main` を持ち、
/// 同じ実行ファイルには組み込めないため、必要な分だけをここで用意する。
enum PlaybackEngineTests {
    static func tracks(_ ids: [String]) -> [MediaItem] {
        ids.map { MediaItem(id: $0, runTimeTicks: TimeInterval(100).ticks) }
    }

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: UInt = #line) {
        guard !condition() else { return }
        fail(message, line: line)
    }

    fileprivate nonisolated static func fail(_ message: String, line: UInt) -> Never {
        FileHandle.standardError.write(Data("PlaybackQueueBoundary failed (line \(line)): \(message)\n".utf8))
        exit(1)
    }
}

/// キューの端とリピートの組み合わせで、次に鳴る曲と報告が食い違わないことを検証する。
@main
struct PlaybackQueueBoundaryTests {
    static func main() async {
        // 待ちが解けない不具合はハングになるので、見張りで失敗にする。
        let watchdog = Task.detached {
            try await Task.sleep(for: .seconds(30))
            PlaybackEngineTests.fail("timed out", line: #line)
        }
        defer { watchdog.cancel() }

        await wrapsManuallyFromLastTrack()
        await wrapsNaturallyFromLastTrack()
        await stopsAtLastTrackWithoutRepeat()
        await repeatsSoleTrackNaturally()
        await repeatsSoleTrackManually()
        await skipsManuallyWhileRepeatingOne()
        await staysOnLastTrackWhileRepeatingOne()
        await preparesEmptyQueue()
        await preparesStoppedQueue()
        await playsWhilePreparing()
        await shufflesFirstTrack()
        print("PlaybackQueueBoundary: repeat all wrap, sole track, repeat one skip, empty queue and shuffle passed")
    }

    // MARK: - 全曲リピートの折り返し

    private static func wrapsManuallyFromLastTrack() async {
        let rig = await Rig.playing(["A", "B", "C"], startingAt: 2, repeatMode: .all)
        expect(rig.engine.hasNext && rig.engine.upcoming.isEmpty, "the last track must still offer a next one")
        expect(rig.driver.ids == ["C", "A"], "the first track must be looked ahead: \(rig.driver.ids)")
        rig.driver.tick(8)
        rig.engine.playNext()
        await rig.settle()
        expectPlaying(rig, index: 0, queued: ["A", "B"])
        expect(rig.engine.queue.map(\.id) == ["A", "B", "C"], "wrapping must keep the queue")
        await rig.expectReports(["start C 0", "stop C 8", "start A 0"], "a skip must report the position it left")
        expect(Set(rig.client.sessions).count == 2, "the wrapped track must open a new session")
    }

    private static func wrapsNaturallyFromLastTrack() async {
        let rig = await Rig.playing(["A", "B", "C"], startingAt: 2, repeatMode: .all)
        rig.driver.tick(9)
        let wrapped = rig.driver.items.last?.handle
        rig.driver.end()
        expect(rig.engine.currentIndex == 2, "the wrap must wait until the player advances")
        rig.driver.advance()
        await rig.settle()
        expectPlaying(rig, index: 0, queued: ["A", "B"])
        // 読み込み直すと曲間が途切れるので、先読みした実体がそのまま鳴っていることまで確かめる。
        expect(rig.driver.currentItemHandle == wrapped, "the wrap must be gapless")
        expect(rig.resolver.requests == ["C", "A", "B"], "the first track must not be resolved twice")
        await rig.expectReports(["start C 0", "stop C 100", "start A 0"], "a natural wrap must report a full play")
        expect(Set(rig.client.sessions).count == 2, "the wrapped track must open a new session")
    }

    /// 折り返しが全曲リピートに限られることを、同じ操作で対比する。
    private static func stopsAtLastTrackWithoutRepeat() async {
        let rig = await Rig.playing(["A", "B", "C"], startingAt: 2)
        rig.driver.tick(8)
        rig.driver.calls = []
        rig.engine.playNext()
        await rig.settle()
        expect(rig.driver.calls.isEmpty && rig.engine.currentTime == 8, "skipping past the end must change nothing")
        expect(!rig.engine.hasNext, "the last track must not offer a next one")
        expectPlaying(rig, index: 2, queued: ["C"], position: 8)
        rig.driver.end()
        rig.driver.advance()
        await rig.settle()
        expect(rig.engine.currentIndex == 2 && rig.engine.actualState == .ended, "the queue must end on its last track")
        expect(!rig.engine.isPlaying && rig.driver.rate == 0, "the end of the queue must stop")
        await rig.expectReports(["start C 0", "stop C 100"], "the first track must not start")
    }

    // MARK: - 1 曲だけのキュー

    private static func repeatsSoleTrackNaturally() async {
        let rig = await Rig.playing(["A"], repeatMode: .all)
        // 1 周目だけ動いて止まる不具合を見逃さないよう、2 周する。
        for lap in 1...2 {
            expect(rig.driver.ids == ["A", "A"], "lap \(lap) must look ahead to the same track")
            let next = rig.driver.items[1].handle
            rig.driver.tick(5)
            rig.driver.end()
            rig.driver.advance()
            await rig.settle()
            expectPlaying(rig, index: 0, queued: ["A", "A"])
            expect(rig.driver.currentItemHandle == next, "lap \(lap) must continue without a gap")
            expect(rig.driver.tracked.count == 2, "lap \(lap) must release the finished item")
        }
        await rig.expectReports(
            ["start A 0", "stop A 100", "start A 0", "stop A 100", "start A 0"], "each lap must be reported")
        expect(Set(rig.client.sessions).count == 3, "each lap must be a separate session")
    }

    private static func repeatsSoleTrackManually() async {
        let rig = await Rig.playing(["A"], repeatMode: .all)
        expect(rig.engine.hasNext, "a sole track must offer itself as the next one")
        let first = rig.driver.currentItemHandle
        rig.driver.tick(6)
        rig.engine.playNext()
        await rig.settle()
        expectPlaying(rig, index: 0, queued: ["A", "A"])
        expect(rig.driver.currentItemHandle != first, "skipping must restart with a fresh item")
        await rig.expectReports(["start A 0", "stop A 6", "start A 0"], "skipping to itself must be a new play")
        expect(Set(rig.client.sessions).count == 2, "skipping to itself must open a new session")
    }

    // MARK: - 1 曲リピート中の手動送り

    private static func skipsManuallyWhileRepeatingOne() async {
        let rig = await Rig.playing(["A", "B", "C"], repeatMode: .one)
        expect(rig.driver.ids == ["A"], "repeat one must not look ahead")
        rig.driver.tick(4)
        rig.engine.playNext()
        await rig.settle()
        expectPlaying(rig, index: 1, queued: ["B"])
        expect(rig.engine.repeatMode == .one && rig.driver.endAction == .none, "skipping must keep repeat one")

        rig.driver.tick(7)
        rig.driver.end()
        await rig.settle()
        expectPlaying(rig, index: 1, queued: ["B"])
        expect(rig.resolver.requests == ["A", "B"], "repeating must reuse the loaded track")
        await rig.expectReports(
            ["start A 0", "stop A 4", "start B 0", "stop B 100", "start B 0"], "the skipped-to track must repeat")
        expect(Set(rig.client.sessions).count == 3, "the skip and the repetition must each open a session")
    }

    private static func staysOnLastTrackWhileRepeatingOne() async {
        let rig = await Rig.playing(["A", "B"], startingAt: 1, repeatMode: .one)
        rig.driver.tick(4)
        rig.driver.calls = []
        rig.engine.playNext()
        await rig.settle()
        expect(!rig.engine.hasNext && rig.driver.calls.isEmpty, "repeat one must not wrap to the first track")
        expectPlaying(rig, index: 1, queued: ["B"], position: 4)
        await rig.expectReports(["start B 0"], "a skip that goes nowhere must not touch the session")
    }

    // MARK: - 空のキューへの追加

    private static let additions: [(name: String, add: (PlaybackEngine, [MediaItem]) -> Void)] = [
        ("playNext", { $0.playNext($1) }), ("appendToQueue", { $0.appendToQueue($1) }),
    ]

    private static func preparesEmptyQueue() async {
        for (name, add) in additions {
            for mode in PlaybackEngine.RepeatMode.allCases {
                let context = "\(name) with repeat \(mode)"
                let queued = mode == .one ? ["A"] : ["A", "B"]
                let rig = Rig()
                while rig.engine.repeatMode != mode { rig.engine.cycleRepeatMode() }
                rig.driver.calls = []
                add(rig.engine, [])
                expect(rig.engine.queue.isEmpty, "\(context): adding nothing must keep the queue empty")
                expect(rig.engine.loadTask == nil, "\(context): adding nothing must not load")
                add(rig.engine, PlaybackEngineTests.tracks(["A", "B"]))
                await expectPrepared(rig, ["A", "B"], queued: queued, context)
                expect(rig.session.activations == 0, "\(context): the audio session must not be taken")
                await rig.expectReports([], "\(context): nothing must be reported")

                rig.engine.play()
                expectPlaying(rig, index: 0, queued: queued)
                expect(rig.resolver.requests == queued, "\(context): playing must reuse the prepared track")
                await rig.expectReports(["start A 0"], "\(context): playing on demand must start the first track")
            }
        }
    }

    /// 停止で空になったキューには前の再生の状態が残りうるので、初めから空の場合と分けて確かめる。
    private static func preparesStoppedQueue() async {
        for (name, add) in additions {
            let rig = await Rig.playing(["X", "Y"])
            rig.driver.tick(5)
            rig.engine.stop()
            rig.driver.calls = []
            add(rig.engine, PlaybackEngineTests.tracks(["A"]))
            await expectPrepared(rig, ["A"], queued: ["A"], "\(name) after stopping")
            expect(rig.session.activations == 1, "\(name) after stopping: the audio session must not be taken again")
            await rig.expectReports(["start X 0", "stop X 5"], "\(name) after stopping: no session must open")
        }
    }

    /// 準備が終わる前に再生を押しても、取りこぼさずに一度だけ読み込んで始める。
    private static func playsWhilePreparing() async {
        let rig = Rig()
        rig.resolver.gated = ["A"]
        rig.engine.appendToQueue(PlaybackEngineTests.tracks(["A"]))
        rig.engine.appendToQueue(PlaybackEngineTests.tracks(["B"]))
        await rig.resolver.waitForRequest("A")
        rig.engine.play()
        rig.resolver.open()
        await rig.settle()
        expectPlaying(rig, index: 0, queued: ["A", "B"])
        expect(rig.resolver.requests == ["A", "B"], "each track must be resolved once: \(rig.resolver.requests)")
        await rig.expectReports(["start A 0"], "the prepared track must start once")
    }

    // MARK: - 選んだ曲のないシャッフル

    private static func shufflesFirstTrack() async {
        let ids = ["A", "B", "C"]
        // 偽の並べ替えは逆順なので、先頭の曲も対象なら C、固定されたままなら A から始まる。
        for (index, expected) in [(nil, ["C", "B", "A"]), (0, ["A", "C", "B"])] {
            let rig = Rig()
            rig.engine.play(items: PlaybackEngineTests.tracks(ids), startingAt: index, shuffled: true)
            await rig.settle()
            expect(rig.engine.queue.map(\.id) == expected, "the shuffled order: \(rig.engine.queue.map(\.id))")
            expect(rig.engine.isShuffled, "the shuffled state must be published")
            expectPlaying(rig, index: 0, queued: Array(expected.prefix(2)))
            rig.engine.toggleShuffle()
            expect(rig.engine.queue.map(\.id) == ids, "the original order must be restored")
            expect(rig.engine.currentItem?.id == expected[0], "the audible track must stay current")
        }
        let omitted = Rig()
        omitted.engine.play(items: PlaybackEngineTests.tracks(ids), shuffled: true)
        await omitted.settle()
        expect(omitted.engine.currentItem?.id == "C", "omitting the position must draw the first track")
        omitted.engine.play(items: PlaybackEngineTests.tracks(ids))
        await omitted.settle()
        expectPlaying(omitted, index: 0, queued: ["A", "B"])
    }

    // MARK: - 検証の補助

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: UInt = #line) {
        PlaybackEngineTests.expect(condition(), message, line: line)
    }

    private static func expectPlaying(
        _ rig: Rig, index: Int, queued: [String], position: TimeInterval = 0, line: UInt = #line
    ) {
        let engine = rig.engine
        expect(engine.currentIndex == index, "the index must be \(index): \(engine.currentIndex)", line: line)
        expect(rig.driver.ids == queued, "the player must hold \(queued): \(rig.driver.ids)", line: line)
        expect(engine.currentTime == position, "the position must be \(position): \(engine.currentTime)", line: line)
        expect(
            engine.isPlaying && !engine.isBuffering && engine.actualState == .playing && rig.driver.rate == 1,
            "playback must continue: \(engine.actualState)", line: line)
    }

    private static func expectPrepared(
        _ rig: Rig, _ ids: [String], queued: [String], _ context: String, line: UInt = #line
    ) async {
        let engine = rig.engine
        expect(engine.currentItem?.id == ids.first, "\(context): the first track must show at once", line: line)
        await rig.settle()
        expect(engine.queue.map(\.id) == ids && engine.currentIndex == 0, "\(context): the order", line: line)
        expect(!engine.isPlaying && !engine.isBuffering, "\(context): the indicators must stay off", line: line)
        expect(engine.actualState == .paused && !engine.wantsToPlay, "\(context): no intent to play", line: line)
        expect(rig.driver.ids == queued, "\(context): the player must hold \(queued)", line: line)
        expect(rig.driver.rate == 0 && !rig.driver.calls.contains("play"), "\(context): no sound", line: line)
    }
}
