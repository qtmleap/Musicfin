import Foundation

final class FakeNowPlayingSink: PlaybackNowPlayingSink {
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

/// 曲ごとに解決を止められるようにし、読み込み中の操作を時間待ちなしで再現する。
@MainActor
final class FakeStreamResolver: PlaybackStreamResolving {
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
        // 端末に保存済みの曲と見なされないよう、サーバーの URL を返す。
        guard let url = URL(string: "https://example.com/\(itemID)") else { throw URLError(.badURL) }
        return url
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
final class RecordingReportingClient: PlaybackReportingClient {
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
