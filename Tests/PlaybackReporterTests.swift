import Foundation
import Synchronization

private nonisolated enum Call: Equatable, Sendable {
    case start(PlaybackProgressBody)
    case progress(PlaybackProgressBody)
    case stop(PlaybackStoppedBody)

    var sessionID: String {
        switch self {
        case .start(let body), .progress(let body): body.playSessionId
        case .stop(let body): body.playSessionId
        }
    }

    /// 順序と内容を 1 行で照合するための要約。
    var summary: String {
        switch self {
        case .start(let body): "start \(body.itemId) \(body.positionTicks.secondsFromTicks)"
        case .progress(let body):
            "\(body.isPaused ? "paused" : "playing") \(body.itemId) \(body.positionTicks.secondsFromTicks)"
        case .stop(let body): "stop \(body.itemId) \(body.positionTicks.secondsFromTicks)"
        }
    }
}

private nonisolated struct Offline: Error {}

/// 通信を注入する代役。門を閉じると応答を保留し、通信の滞りを時間待ちなしで再現する。
private nonisolated final class FakeClient: PlaybackReportingClient {
    private struct State {
        var calls: [Call] = []
        var isGateClosed = false
        var blocked: [CheckedContinuation<Void, Never>] = []
        var failuresLeft = 0
        var inFlight = 0
        var maxInFlight = 0
        var countWaiter: (count: Int, continuation: CheckedContinuation<Void, Never>)?
    }

    private let state = Mutex(State())

    var calls: [Call] { state.withLock { $0.calls } }
    var summaries: [String] { calls.map(\.summary) }
    var maxInFlight: Int { state.withLock { $0.maxInFlight } }

    func closeGate() {
        state.withLock { $0.isGateClosed = true }
    }

    func openGate() {
        let blocked = state.withLock { state in
            state.isGateClosed = false
            defer { state.blocked = [] }
            return state.blocked
        }
        for continuation in blocked { continuation.resume() }
    }

    func failNext(_ count: Int) {
        state.withLock { $0.failuresLeft = count }
    }

    func waitForCalls(_ count: Int) async {
        await withCheckedContinuation { continuation in
            let isReached = state.withLock { state in
                guard state.calls.count < count else { return true }
                state.countWaiter = (count, continuation)
                return false
            }
            if isReached { continuation.resume() }
        }
    }

    func reportPlaybackStart(_ body: PlaybackProgressBody) async throws {
        try await record(.start(body))
    }

    func reportPlaybackProgress(_ body: PlaybackProgressBody) async throws {
        try await record(.progress(body))
    }

    func reportPlaybackStopped(_ body: PlaybackStoppedBody) async throws {
        try await record(.stop(body))
    }

    private func record(_ call: Call) async throws {
        let waiter = state.withLock { state -> CheckedContinuation<Void, Never>? in
            state.calls.append(call)
            state.inFlight += 1
            state.maxInFlight = max(state.maxInFlight, state.inFlight)
            guard let waiter = state.countWaiter, state.calls.count >= waiter.count else { return nil }
            state.countWaiter = nil
            return waiter.continuation
        }
        waiter?.resume()
        await withCheckedContinuation { continuation in
            let isOpen = state.withLock { state in
                guard state.isGateClosed else { return true }
                state.blocked.append(continuation)
                return false
            }
            if isOpen { continuation.resume() }
        }
        let shouldFail = state.withLock { state in
            state.inFlight -= 1
            guard state.failuresLeft > 0 else { return false }
            state.failuresLeft -= 1
            return true
        }
        if shouldFail { throw Offline() }
    }
}

@main
struct PlaybackReporterTests {
    static func main() async {
        // 待ちが解けない不具合はハングになるので、見張りで失敗にする。
        let watchdog = Task.detached {
            try await Task.sleep(for: .seconds(20))
            fatalError("PlaybackReporter tests timed out")
        }
        defer { watchdog.cancel() }

        await resumeKeepsSession()
        await restartAfterStopCreatesSession()
        await sendsInOrderWhileStalled()
        await coalescesPeriodicProgress()
        await reportsBackwardJumpAtInterval()
        await measuresIntervalFromExplicitSeek()
        await ignoresProgressOfOtherTracks()
        await honorsCustomInterval()
        await continuesAfterFailure()
        await closedReporterDoesNotHang()
        await releaseDrainsQueue()
        print("PlaybackReporter: sessions, FIFO order, coalescing, intervals, failures, close and release passed")
    }

    private static func resumeKeepsSession() async {
        let client = FakeClient()
        let reporter = PlaybackReporter(client: client)
        reporter.start(itemID: nil, position: 0)
        reporter.resumeOrStart(itemID: nil, position: 0)
        reporter.resumeOrStart(itemID: "a", position: 0)
        reporter.progress(itemID: "a", position: 5, isPaused: true)
        reporter.resumeOrStart(itemID: "a", position: 5)
        reporter.start(itemID: "a", position: 6)
        reporter.progressIfNeeded(itemID: "a", position: 15, isPaused: false)
        reporter.progressIfNeeded(itemID: "a", position: 16, isPaused: false)
        reporter.progress(itemID: "other", position: 17, isPaused: false)
        await reporter.flush()
        expect(client.summaries == ["start a 0.0", "paused a 5.0", "playing a 5.0", "playing a 6.0", "playing a 16.0"])
        expect(Set(client.calls.map(\.sessionID)).count == 1)
    }

    private static func restartAfterStopCreatesSession() async {
        let client = FakeClient()
        let reporter = PlaybackReporter(client: client)
        reporter.start(itemID: "a", position: 0)
        reporter.stop(itemID: "other", position: 1)
        reporter.stop(itemID: "a", position: 30)
        reporter.stop(itemID: "a", position: 30)
        reporter.start(itemID: "a", position: 0)
        await reporter.flush()
        expect(client.summaries == ["start a 0.0", "stop a 30.0", "start a 0.0"])
        let sessions = client.calls.map(\.sessionID)
        expect(sessions[0] == sessions[1] && sessions[1] != sessions[2])
    }

    private static func sendsInOrderWhileStalled() async {
        let client = FakeClient()
        client.closeGate()
        let reporter = PlaybackReporter(client: client)
        reporter.start(itemID: "a", position: 0)
        await client.waitForCalls(1)
        reporter.progress(itemID: "a", position: 1, isPaused: true)
        reporter.progress(itemID: "a", position: 1, isPaused: false)
        reporter.stop(itemID: "a", position: 2)
        reporter.start(itemID: "b", position: 0)
        for _ in 0..<100 { await Task.yield() }
        expect(client.calls.count == 1)
        client.openGate()
        await reporter.flush()
        expect(client.summaries == ["start a 0.0", "paused a 1.0", "playing a 1.0", "stop a 2.0", "start b 0.0"])
        expect(client.maxInFlight == 1)
    }

    private static func coalescesPeriodicProgress() async {
        let client = FakeClient()
        client.closeGate()
        let reporter = PlaybackReporter(client: client)
        reporter.start(itemID: "a", position: 0)
        await client.waitForCalls(1)
        for position in [10.0, 20, 30] {
            reporter.progressIfNeeded(itemID: "a", position: position, isPaused: false)
        }
        reporter.progress(itemID: "a", position: 31, isPaused: true)
        reporter.progress(itemID: "a", position: 31, isPaused: false)
        for position in [41.0, 51] {
            reporter.progressIfNeeded(itemID: "a", position: position, isPaused: false)
        }
        reporter.stop(itemID: "a", position: 52)
        reporter.start(itemID: "b", position: 0)
        reporter.progressIfNeeded(itemID: "b", position: 10, isPaused: false)
        client.openGate()
        await reporter.flush()
        expect(
            client.summaries == [
                "start a 0.0", "playing a 30.0", "paused a 31.0", "playing a 31.0", "playing a 51.0",
                "stop a 52.0", "start b 0.0", "playing b 10.0",
            ])
    }

    /// 定期報告を 1 件だけ試し、送られた分を照合する。
    /// 続けて投入するとまとめられて境界の判定が見えなくなるので、1 件ごとに送り切る。
    private static func expectPeriodic(
        _ reporter: PlaybackReporter, _ client: FakeClient, _ itemID: String? = "a", at position: TimeInterval,
        sends expected: [String], line: UInt = #line
    ) async {
        await reporter.flush()
        let sent = client.calls.count
        reporter.progressIfNeeded(itemID: itemID, position: position, isPaused: false)
        await reporter.flush()
        let added = Array(client.summaries.dropFirst(sent))
        expect(added == expected, "at \(position): \(added)", line: line)
    }

    private static func reportsBackwardJumpAtInterval() async {
        let client = FakeClient()
        let reporter = PlaybackReporter(client: client)
        reporter.start(itemID: "a", position: 100)
        await expectPeriodic(reporter, client, at: 90.01, sends: [])
        await expectPeriodic(reporter, client, at: 90, sends: ["playing a 90.0"])
        // 戻った先が次の基準になるので、元の位置との差では判定しない。
        await expectPeriodic(reporter, client, at: 80.01, sends: [])
        await expectPeriodic(reporter, client, at: 99.99, sends: [])
        await expectPeriodic(reporter, client, at: 80, sends: ["playing a 80.0"])
        await expectPeriodic(reporter, client, at: 0, sends: ["playing a 0.0"])
        expect(Set(client.calls.map(\.sessionID)).count == 1, "jumping back must keep the session")
    }

    private static func measuresIntervalFromExplicitSeek() async {
        // 前後どちらへのシークでも、シーク前の位置からは 10 秒以上離れている位置で確かめる。
        for (origin, target) in [(0.0, 60.0), (100.0, 40.0)] {
            for direction in [-1.0, 1.0] {
                let client = FakeClient()
                let reporter = PlaybackReporter(client: client)
                reporter.start(itemID: "a", position: origin)
                reporter.progress(itemID: "a", position: target, isPaused: false)
                let far = target + 10 * direction
                await expectPeriodic(reporter, client, at: target + 9.99 * direction, sends: [])
                await expectPeriodic(reporter, client, at: far, sends: ["playing a \(far)"])
                expect(client.summaries.prefix(2) == ["start a \(origin)", "playing a \(target)"])
            }
        }
    }

    /// 別の曲の位置で基準が動くと、今の曲の次の報告が早まったり抜けたりする。
    private static func ignoresProgressOfOtherTracks() async {
        for itemID in ["other", nil] {
            let client = FakeClient()
            let reporter = PlaybackReporter(client: client)
            await expectPeriodic(reporter, client, itemID, at: 50, sends: [])
            reporter.start(itemID: "a", position: 0)
            await expectPeriodic(reporter, client, itemID, at: 50, sends: [])
            await expectPeriodic(reporter, client, at: 9.99, sends: [])
            await expectPeriodic(reporter, client, itemID, at: 15, sends: [])
            reporter.progress(itemID: itemID, position: 15, isPaused: true)
            await expectPeriodic(reporter, client, at: 10, sends: ["playing a 10.0"])
            reporter.stop(itemID: "a", position: 11)
            await expectPeriodic(reporter, client, at: 50, sends: [])
            expect(client.summaries == ["start a 0.0", "playing a 10.0", "stop a 11.0"])
        }
    }

    private static func honorsCustomInterval() async {
        // 既定の 10 秒より短い場合と長い場合の両方で、既定値に戻っていないことを確かめる。
        for interval in [3.0, 25.0] {
            let client = FakeClient()
            let reporter = PlaybackReporter(client: client, progressInterval: interval)
            reporter.start(itemID: "a", position: 50)
            await expectPeriodic(reporter, client, at: 49.99 + interval, sends: [])
            await expectPeriodic(reporter, client, at: 50 + interval, sends: ["playing a \(50 + interval)"])
            await expectPeriodic(reporter, client, at: 50.01, sends: [])
            await expectPeriodic(reporter, client, at: 50, sends: ["playing a 50.0"])
        }
    }

    private static func continuesAfterFailure() async {
        let client = FakeClient()
        client.failNext(2)
        let reporter = PlaybackReporter(client: client)
        reporter.start(itemID: "a", position: 0)
        reporter.progress(itemID: "a", position: 1, isPaused: true)
        reporter.stop(itemID: "a", position: 2)
        await reporter.flush()
        expect(client.summaries == ["start a 0.0", "paused a 1.0", "stop a 2.0"])
    }

    private static func closedReporterDoesNotHang() async {
        let client = FakeClient()
        client.closeGate()
        let reporter = PlaybackReporter(client: client)
        reporter.start(itemID: "a", position: 0)
        await client.waitForCalls(1)
        reporter.stop(itemID: "a", position: 1)
        reporter.close()
        reporter.close()
        // 閉じた後の報告は捨て、閉じる前の分だけは送り切る。
        reporter.start(itemID: "b", position: 0)
        await reporter.flush()
        client.openGate()
        await client.waitForCalls(2)
        await reporter.flush()
        expect(client.summaries == ["start a 0.0", "stop a 1.0"])
    }

    private static func releaseDrainsQueue() async {
        weak var weakReporter: PlaybackReporter?
        weak var weakClient: FakeClient?
        do {
            let client = FakeClient()
            weakClient = client
            client.closeGate()
            do {
                let reporter = PlaybackReporter(client: client)
                weakReporter = reporter
                reporter.start(itemID: "a", position: 0)
                await client.waitForCalls(1)
                reporter.stop(itemID: "a", position: 3)
            }
            expect(weakReporter == nil)
            client.openGate()
            await client.waitForCalls(2)
            expect(client.summaries == ["start a 0.0", "stop a 3.0"])
        }
        // 代役を握っているのは送信側のタスクだけなので、解放されればタスクが終わったと分かる。
        while weakClient != nil { await Task.yield() }
    }
}

/// `assert` は `-O` で消えて検証が素通りするため、最適化に関係なく失敗させる。
private nonisolated func expect(
    _ condition: @autoclosure () -> Bool, _ message: String = "", file: StaticString = #fileID, line: UInt = #line
) {
    guard !condition() else { return }
    FileHandle.standardError.write(Data("\(file):\(line): expectation failed \(message)\n".utf8))
    exit(1)
}
