import Foundation
import Synchronization

private nonisolated func expect(_ condition: @autoclosure () -> Bool, _ message: String = "", line: UInt = #line) {
    guard !condition() else { return }
    FileHandle.standardError.write(Data("TimeIntervalTicksTests failed at line \(line): \(message)\n".utf8))
    exit(1)
}

/// 送られた位置だけを控える代役。
private nonisolated final class RecordingClient: PlaybackReportingClient {
    private let state = Mutex<[Int64]>([])
    var positions: [Int64] { state.withLock { $0 } }

    func reportPlaybackStart(_ body: PlaybackProgressBody) async throws { record(body.positionTicks) }
    func reportPlaybackProgress(_ body: PlaybackProgressBody) async throws { record(body.positionTicks) }
    func reportPlaybackStopped(_ body: PlaybackStoppedBody) async throws { record(body.positionTicks) }

    private func record(_ ticks: Int64) { state.withLock { $0.append(ticks) } }
}

/// 時間と tick の変換が、壊れた値でも落ちずに意味の通る範囲へ収まることを検証する。
@main
struct TimeIntervalTicksTests {
    static func main() async {
        clampsTicks()
        hidesUnusableDurations()
        hidesNegativeLyricStarts()
        await reportsUnusablePositions()
        print("TimeIntervalTicks: clamping, durations, lyric starts and reports passed")
    }

    private static func clampsTicks() {
        for value in [TimeInterval.nan, .signalingNaN, -1.0, -0.0, 0, -.infinity, -.greatestFiniteMagnitude] {
            expect(value.ticks == 0, "\(value): \(value.ticks)")
        }
        // 最後の値は掛け戻すとちょうど 2^63 になり、`<=` で比べると変換で落ちる。
        for value in [TimeInterval.infinity, .greatestFiniteMagnitude, TimeInterval(Int64.max) / 1e7] {
            expect(value.ticks == .max, "\(value): \(value.ticks)")
        }
        expect(TimeInterval(1.5).ticks == 15_000_000)
        expect(TimeInterval(100).ticks.secondsFromTicks == 100)
        let largest = (TimeInterval(Int64.max) / 1e7).nextDown
        expect(largest.ticks > 0 && largest.ticks < .max, "収まる値まで切り詰めた: \(largest.ticks)")
    }

    private static func hidesUnusableDurations() {
        for ticks: Int64? in [nil, 0, -100, .min] {
            let duration = MediaItem(id: "a", runTimeTicks: ticks).duration
            expect(duration == nil, "\(String(describing: ticks)): \(String(describing: duration))")
        }
        expect(MediaItem(id: "a", runTimeTicks: 15_000_000).duration == 1.5)
        expect(MediaItem(id: "a", runTimeTicks: 1).duration == 1e-7, "短い長さまで不明にした")
    }

    private static func hidesNegativeLyricStarts() {
        expect(LyricLine(start: -1, text: "x").startSeconds == nil)
        expect(LyricLine(start: .min, text: "x").startSeconds == nil)
        expect(LyricLine(start: nil, text: "x").startSeconds == nil)
        expect(LyricLine(start: 0, text: "x").startSeconds == 0, "曲の頭からの行を同期なしにした")
    }

    private static func reportsUnusablePositions() async {
        for (position, expected) in [
            (TimeInterval.nan, Int64(0)), (.infinity, .max), (-.infinity, 0), (-5, 0),
            (.greatestFiniteMagnitude, .max),
        ] {
            let client = RecordingClient()
            let reporter = PlaybackReporter(client: client)
            reporter.start(itemID: "a", position: position)
            reporter.progress(itemID: "a", position: position, isPaused: false)
            reporter.stop(itemID: "a", position: position)
            await reporter.flush()
            expect(client.positions == [expected, expected, expected], "\(position): \(client.positions)")
        }
    }
}
