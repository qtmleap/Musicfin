import Foundation
import MediaPlayer
import Synchronization
import UIKit

/// 本物のエンジン・報告・Now Playing・Jellyfin クライアントをつなぎ、操作が届く先と内容を検証する。
@main
struct PlaybackIntegrationTests {
    static func main() async {
        // 待ちが解けない不具合はハングになるので、見張りで失敗にする。
        let watchdog = Task.detached {
            try await Task.sleep(for: .seconds(30))
            fail("timed out", line: #line)
        }
        defer { watchdog.cancel() }

        await drivesPlaybackFromRemoteCommands()
        await keepsReportOrderWhileStalled()
        await keepsPlayingWhenTokenIsRenewed()
        // 偽の保存先を通らない書き込みがあれば、代役の `MPNowPlayingInfoCenter` に曲名が残る。
        expect(MPNowPlayingInfoCenter.title == nil, "the shared information must stay untouched")
        print("PlaybackIntegration: remote commands, positions, report order, sessions and token renewal passed")
    }

    // MARK: - リモート操作

    private static func drivesPlaybackFromRemoteCommands() async {
        let rig = Rig()
        await rig.play(["A", "B", "C"])
        rig.expectNowPlaying("A", at: 0, isPlaying: true)
        rig.driver.tick(5)

        await rig.send(rig.slots.pauseCommand)
        expect(!rig.engine.isPlaying && rig.driver.rate == 0, "pause must stop the player")
        rig.expectNowPlaying("A", at: 5, isPlaying: false)
        await rig.send(rig.slots.playCommand)
        expect(rig.engine.isPlaying && rig.driver.rate == 1, "play must resume the player")
        rig.expectNowPlaying("A", at: 5, isPlaying: true)

        await rig.send(rig.slots.changePlaybackPositionCommand, at: 42.5)
        expect(rig.driver.position == 42.5 && rig.engine.currentTime == 42.5, "seek must move the player")
        rig.expectNowPlaying("A", at: 42.5, isPlaying: true)

        await rig.send(rig.slots.nextTrackCommand)
        await rig.settle()
        expect(rig.driver.ids == ["B@old", "C@old"], "next must load B: \(rig.driver.ids)")
        rig.expectNowPlaying("B", at: 0, isPlaying: true)
        rig.driver.tick(2)

        await rig.send(rig.slots.previousTrackCommand)
        await rig.settle()
        expect(rig.driver.ids == ["A@old", "B@old"], "previous must load A: \(rig.driver.ids)")
        rig.expectNowPlaying("A", at: 0, isPlaying: true)
        rig.driver.tick(4)
        await rig.send(rig.slots.previousTrackCommand)
        expect(rig.engine.currentIndex == 0 && rig.driver.position == 0, "after three seconds it must rewind")
        rig.expectNowPlaying("A", at: 0, isPlaying: true)

        await rig.engine.flushReporter()
        rig.expectReports([
            "start A 0.0 old", "pause A 5.0 old", "resume A 5.0 old", "resume A 42.5 old", "stop A 42.5 old",
            "start B 0.0 old", "stop B 2.0 old", "start A 0.0 old", "resume A 0.0 old",
        ])
        rig.expectSessions([5, 2, 2])
    }

    // MARK: - 報告の順序

    /// 最初の報告が滞る間に曲が次々と変わっても、停止が次の開始を追い越さない。
    private static func keepsReportOrderWhileStalled() async {
        let rig = Rig()
        rig.server.closeGate()
        await rig.play(["A", "B", "C"])
        await waitUntil("the first report must be sent") { rig.server.reports.count == 1 }
        rig.driver.end()
        rig.driver.advance()
        await rig.settle()
        rig.expectNowPlaying("B", at: 0, isPlaying: true)
        rig.driver.tick(3)
        await rig.send(rig.slots.nextTrackCommand)
        await rig.settle()
        rig.driver.tick(10)
        rig.engine.stop()
        expect(rig.store.nowPlayingInfo == nil && rig.store.playbackState == .stopped, "stopping must clear the info")
        expect(rig.server.reports.count == 1, "later reports must wait for the stalled one")

        rig.server.openGate()
        await rig.engine.flushReporter()
        rig.expectReports([
            "start A 0.0 old", "stop A 100.0 old", "start B 0.0 old", "stop B 3.0 old", "start C 0.0 old",
            "resume C 10.0 old", "stop C 10.0 old",
        ])
        expect(rig.server.maxInFlight == 1, "reports must be sent one at a time")
        rig.expectSessions([2, 2, 3])
    }

    // MARK: - トークンの更新

    /// 本番の `configure(client:)` で更新し、使い回しに失敗して登録や表示が作り直される不具合も捉える。
    private static func keepsPlayingWhenTokenIsRenewed() async {
        let rig = Rig()
        rig.server.closeGate()
        await rig.play(["A", "B", "C"])
        await waitUntil("the first report must be sent") { rig.server.reports.count == 1 }
        rig.driver.tick(7)
        // 更新の時点で送信待ちの報告が、新しいトークンで送られることを確かめるために積んでおく。
        await rig.send(rig.slots.changePlaybackPositionCommand, at: 8)
        expect(rig.driver.ids == ["A@old", "B@old"], "the old token must be in use: \(rig.driver.ids)")
        let (playing, reporter) = (rig.driver.currentItemHandle, rig.engine.reporter)
        rig.driver.calls = []

        rig.engine.configure(client: rig.client(token: "new"))
        expect(rig.engine.nowPlaying === rig.center && rig.engine.reporter === reporter, "both must be reused")
        await rig.settle()
        expect(rig.driver.calls.isEmpty && rig.driver.rate == 1, "the player must not be interrupted")
        expect(rig.driver.currentItemHandle == playing, "the audible item must survive")
        expect(rig.driver.ids == ["A@old", "B@new"], "only the lookahead must be renewed: \(rig.driver.ids)")
        expect(rig.server.streams == ["A old", "B old", "B new"], "streams: \(rig.server.streams)")
        expect(rig.engine.isPlaying && rig.engine.queue.map(\.id) == ["A", "B", "C"], "the queue must survive")
        rig.expectNowPlaying("A", at: 8, isPlaying: true)
        await rig.center.waitForArtworkTask()
        expect(rig.server.artworkTokens.last == "new", "the artwork must use the new token")

        expect(rig.slots.registrations == [1, 1, 1, 1, 1, 1], "the commands must not be registered again")
        // 二重に届くと切り替えは元へ戻り、曲送りは 1 曲飛ばす。
        await rig.send(rig.slots.togglePlayPauseCommand)
        expect(!rig.engine.isPlaying, "toggle must arrive once")
        await rig.send(rig.slots.togglePlayPauseCommand)

        rig.server.openGate()
        await rig.engine.flushReporter()
        await rig.send(rig.slots.nextTrackCommand)
        await rig.settle()
        expect(rig.engine.currentIndex == 1 && rig.driver.ids == ["B@new", "C@new"], "next must arrive once")
        rig.expectNowPlaying("B", at: 0, isPlaying: true)
        rig.driver.end()
        rig.driver.advance()
        await rig.settle()
        rig.expectNowPlaying("C", at: 0, isPlaying: true)
        await rig.engine.flushReporter()
        // 送信中だった開始だけが古いトークンのままになる。
        rig.expectReports([
            "start A 0.0 old", "resume A 8.0 new", "pause A 8.0 new", "resume A 8.0 new", "stop A 8.0 new",
            "start B 0.0 new", "stop B 100.0 new", "start C 0.0 new",
        ])
        rig.expectSessions([5, 2, 1])
    }
}

/// 退行したときに CI を止め続けないよう、待ち時間に上限を設ける。
private func waitUntil(_ message: String, line: UInt = #line, _ condition: () -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(10)
    while !condition() {
        expect(ContinuousClock.now < deadline, message, line: line)
        await Task.yield()
    }
}

/// `assert` は `-O` で消えて検証が素通りするため、最適化に関係なく失敗させる。
private func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: UInt = #line) {
    guard !condition() else { return }
    fail(message, line: line)
}

private nonisolated func fail(_ message: String, line: UInt) -> Never {
    FileHandle.standardError.write(Data("PlaybackIntegration failed (line \(line)): \(message)\n".utf8))
    exit(1)
}

// MARK: - 組み立て

/// 偽物に替えるのは再生器・通信・端末全体で共有される表示と操作の受け口だけ。
private final class Rig {
    let server = FakeServer()
    let driver = FakePlaybackQueueDriver()
    let store = FakeNowPlayingInfoStore()
    let slots = FakeRemoteCommandSlots()
    let engine: PlaybackEngine
    let center: NowPlayingCenter

    init() {
        engine = PlaybackEngine(driver: driver, audioSession: FakeAudioSession())
        let commands = engine.makeRemoteCommands()
        center = NowPlayingCenter(
            commands: .init(
                play: commands.play, pause: commands.pause, toggle: commands.toggle, next: commands.next,
                previous: commands.previous, seek: commands.seek),
            infoStore: store, commandRegistrar: SystemRemoteCommandRegistrar(center: slots),
            artworkLoader: { [server] in
                server.recordArtwork($0)
                return nil
            })
        let client = client(token: "old")
        center.updateClient(client)
        // 後の `configure(client:)` が同じアカウントとみなし、この `center` を使い回せるように揃える。
        engine.configureDependencies(
            account: PlaybackAccount(serverURL: client.serverURL, userID: "user"),
            streamResolver: client, reportingClient: client, nowPlaying: center)
    }

    func client(token: String) -> JellyfinClient {
        guard let url = URL(string: "https://example.invalid/jellyfin") else { fail("the server URL", line: #line) }
        return JellyfinClient(
            serverURL: url, deviceID: "device", accessToken: token, userID: "user", transport: server)
    }

    func play(_ ids: [String]) async {
        engine.play(items: ids.map { MediaItem(id: $0, name: "Title \($0)", runTimeTicks: TimeInterval(100).ticks) })
        await settle()
    }

    func settle() async {
        await engine.loadTask?.value
        await engine.lookaheadTask?.value
    }

    /// 登録が重なると応答も重なるので、届いた回数まで確かめる。
    func send(_ slot: FakeRemoteCommandSlot, at position: TimeInterval? = nil, line: UInt = #line) async {
        expect(slot.isEnabled && slot.send(position) == [.success], "a command must be handled once", line: line)
        // 操作は届いた順に `MainActor` へ積まれるので、後ろに並べば実行済みになる。
        await Task { @MainActor in }.value
    }

    func expectNowPlaying(_ id: String, at position: TimeInterval, isPlaying: Bool, line: UInt = #line) {
        let info = store.nowPlayingInfo ?? [:]
        expect(engine.currentItem?.id == id, "the current track must be \(id)", line: line)
        expect(info[MPMediaItemPropertyTitle] as? String == "Title \(id)", "the title of \(id)", line: line)
        expect(info[MPMediaItemPropertyPlaybackDuration] as? Double == 100, "the duration of \(id)", line: line)
        let elapsed = info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double
        expect(elapsed == position, "the elapsed time must be \(position): \(elapsed ?? -1)", line: line)
        let rate = info[MPNowPlayingInfoPropertyPlaybackRate] as? Double
        expect(rate == (isPlaying ? 1 : 0), "the rate must follow playback: \(rate ?? -1)", line: line)
        expect(store.playbackState == (isPlaying ? .playing : .paused), "the state must follow playback", line: line)
    }

    func expectReports(_ expected: [String], line: UInt = #line) {
        let summaries = server.reports.map(\.summary)
        expect(summaries == expected, "the server received \(summaries)", line: line)
    }

    /// 1 回の再生が最初から最後まで同じ ID で届き、別の再生とは混ざらないことを件数の並びで照合する。
    func expectSessions(_ counts: [Int], line: UInt = #line) {
        let ids = server.reports.map(\.sessionID)
        let runs = ids.reduce(into: [[String]]()) { runs, id in
            if runs.last?.last == id { runs[runs.count - 1].append(id) } else { runs.append([id]) }
        }
        expect(runs.map(\.count) == counts && !ids.contains(""), "the sessions were split as \(runs)", line: line)
        expect(Set(ids).count == counts.count, "a finished session must not be reused", line: line)
    }
}

// MARK: - 偽物

/// 受け取った要求を記録するサーバー。門を閉じると報告への応答を保留する。
private nonisolated final class FakeServer: JellyfinTransport {
    private struct State {
        var reports: [(summary: String, sessionID: String)] = []
        var streams: [String] = []
        var artworkTokens: [String] = []
        var isGateClosed = false
        var blocked: [CheckedContinuation<Void, Never>] = []
        var inFlight = 0
        var maxInFlight = 0
    }

    private struct Body: Decodable {
        var itemId: String
        var playSessionId: String
        var positionTicks: Int64
        var isPaused: Bool?
    }

    private let state = Mutex(State())

    var reports: [(summary: String, sessionID: String)] { state.withLock { $0.reports } }
    var streams: [String] { state.withLock { $0.streams } }
    var artworkTokens: [String] { state.withLock { $0.artworkTokens } }
    var maxInFlight: Int { state.withLock { $0.maxInFlight } }

    func closeGate() { state.withLock { $0.isGateClosed = true } }

    func openGate() {
        let blocked = state.withLock { state in
            state.isGateClosed = false
            defer { state.blocked = [] }
            return state.blocked
        }
        for continuation in blocked { continuation.resume() }
    }

    func recordArtwork(_ reference: ArtworkReference) {
        state.withLock { $0.artworkTokens.append(Self.token(reference.authorization)) }
    }

    func data(for request: URLRequest, isReport: Bool) async throws -> (Data, URLResponse) {
        let report = try Self.report(request, isReport: isReport)
        state.withLock { state in
            state.reports.append(report)
            state.inFlight += 1
            state.maxInFlight = max(state.maxInFlight, state.inFlight)
        }
        await withCheckedContinuation { continuation in
            let isOpen = state.withLock { state in
                guard state.isGateClosed else { return true }
                state.blocked.append(continuation)
                return false
            }
            if isOpen { continuation.resume() }
        }
        state.withLock { $0.inFlight -= 1 }
        return (Data(), try Self.response(request, status: 204))
    }

    /// 再生器の偽物は URL の末尾しか残さないので、曲とトークンが末尾に表れるプレイリストを返す。
    func playlistLines(
        for request: URLRequest, acceptingMIMETypes: Set<String>
    ) async throws -> (lines: [String], response: HTTPURLResponse)? {
        let path = request.url?.pathComponents ?? []
        let query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        guard path.count == 5, path[2] == "Audio", path[4] == "universal",
            let token = query.first(where: { $0.name == "ApiKey" })?.value
        else { fail("unexpected stream request: \(request)", line: #line) }
        state.withLock { $0.streams.append("\(path[3]) \(token)") }
        return (["#EXTM3U", "#EXT-X-STREAM-INF:", "\(path[3])@\(token)"], try Self.response(request, status: 200))
    }

    /// 送り先と本文の食い違いも見えるよう、種類は URL から、中身は送られた JSON から読む。
    private static func report(_ request: URLRequest, isReport: Bool) throws -> (String, String) {
        guard isReport, request.httpMethod == "POST", let data = request.httpBody else {
            fail("only playback reports must be sent: \(request)", line: #line)
        }
        let body = try JellyfinCoding.decoder.decode(Body.self, from: data)
        let kind: String
        switch (request.url?.path(), body.isPaused) {
        case ("/jellyfin/Sessions/Playing", false): kind = "start"
        case ("/jellyfin/Sessions/Playing/Progress", false): kind = "resume"
        case ("/jellyfin/Sessions/Playing/Progress", true): kind = "pause"
        case ("/jellyfin/Sessions/Playing/Stopped", nil): kind = "stop"
        default: fail("unexpected report: \(request) \(body)", line: #line)
        }
        let token = token(request.value(forHTTPHeaderField: "Authorization"))
        return ("\(kind) \(body.itemId) \(body.positionTicks.secondsFromTicks) \(token)", body.playSessionId)
    }

    private static func token(_ authorization: String?) -> String {
        authorization?.firstMatch(of: /Token="([^"]*)"/).map { String($0.1) } ?? "none"
    }

    private static func response(_ request: URLRequest, status: Int) throws -> HTTPURLResponse {
        guard let url = request.url,
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
        else { throw URLError(.badURL) }
        return response
    }
}

private final class FakeNowPlayingInfoStore: NowPlayingInfoStoring {
    var nowPlayingInfo: [String: Any]?
    var playbackState = MPNowPlayingPlaybackState.unknown
}

private final class FakeRemoteCommandSlot: RemoteCommandSlot {
    var isEnabled = false
    /// 外して登録し直しただけでも増える、登録の累計。
    private(set) var registrations = 0
    private var handlers: [Int: @Sendable (TimeInterval?) -> MPRemoteCommandHandlerStatus] = [:]

    func addHandler(_ handler: @escaping @Sendable (TimeInterval?) -> MPRemoteCommandHandlerStatus) -> Any {
        registrations += 1
        handlers[registrations] = handler
        return registrations
    }

    func removeTarget(_ target: Any?) { if let id = target as? Int { handlers[id] = nil } }

    func send(_ positionTime: TimeInterval?) -> [MPRemoteCommandHandlerStatus] {
        handlers.values.map { $0(positionTime) }
    }
}

private final class FakeRemoteCommandSlots: RemoteCommandSlots {
    let playCommand = FakeRemoteCommandSlot()
    let pauseCommand = FakeRemoteCommandSlot()
    let togglePlayPauseCommand = FakeRemoteCommandSlot()
    let nextTrackCommand = FakeRemoteCommandSlot()
    let previousTrackCommand = FakeRemoteCommandSlot()
    let changePlaybackPositionCommand = FakeRemoteCommandSlot()
    let skipForwardCommand = FakeRemoteCommandSlot()
    let skipBackwardCommand = FakeRemoteCommandSlot()

    var registrations: [Int] {
        [
            playCommand, pauseCommand, togglePlayPauseCommand, nextTrackCommand, previousTrackCommand,
            changePlaybackPositionCommand,
        ].map(\.registrations)
    }
}
