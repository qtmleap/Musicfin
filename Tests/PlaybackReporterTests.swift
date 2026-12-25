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
        await continuesAfterFailure()
        await closedReporterDoesNotHang()
        await releaseDrainsQueue()
        print("PlaybackReporter: sessions, FIFO order, coalescing, failures, close and release passed")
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
