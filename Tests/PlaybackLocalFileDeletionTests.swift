import Foundation

/// 再生中や先読み済みのダウンロードを消しても、開いたままのファイルや消えたファイルに頼らないことを検証する。
extension PlaybackLocalFirstAndPersistenceTests {
    static func releasesActiveFile() async {
        // 鳴っていた曲は、つながっていれば同じ位置からサーバーの配信へ移る。
        await withPlayback(["A", "B"], downloaded: ["A"]) { rig, library, remote in
            expect(rig.driver.ids == ["A.m4a", "B"] && rig.engine.activeIsLocalFile, "the file must be playing")
            rig.driver.tick(12)
            rig.engine.prepareForLocalFileDeletion(trackIDs: ["Z"])
            expect(rig.driver.ids == ["A.m4a", "B"], "unrelated deletions must not interrupt playback")

            library.remove("A")
            rig.engine.prepareForLocalFileDeletion(trackIDs: ["A"])
            expect(rig.driver.ids.isEmpty, "the file must be released before it is deleted")
            expect(rig.engine.isPlaying && rig.engine.currentTime == 12, "the intent and position must survive")
            await rig.settle()
            expect(rig.driver.ids == ["A", "B"] && remote.requests.contains("A"), "the server must take over")
            expect(rig.driver.position == 12 && rig.driver.rate == 1, "playback must continue where it was")
            expect(!rig.engine.activeIsLocalFile, "the stream must not be treated as a file")
            await rig.expectReports(["start A 0", "resume A 12", "stop A 12", "start A 12"], "the file must end")

            rig.driver.calls = []
            rig.engine.prepareForLocalFileDeletion(trackIDs: ["A"])
            expect(rig.driver.calls.isEmpty, "a streamed track must not be interrupted")
        }
        // 圏外では失敗の表示にせず止めておき、つながった後の再生で続きから鳴らす。
        await withPlayback(["A"], downloaded: ["A"]) { rig, library, remote in
            rig.driver.tick(20)
            rig.engine.handleConnectivityChange(false)
            library.remove("A")
            rig.engine.prepareForLocalFileDeletion(trackIDs: ["A"])
            await rig.settle()
            expect(rig.driver.ids.isEmpty && remote.requests.isEmpty, "nothing must be loaded offline")
            expect(!rig.engine.isPlaying && rig.engine.actualState == .paused, "playback must pause safely")
            expect(rig.engine.playbackError == nil && rig.engine.currentTime == 20, "it must not look like a failure")
            rig.engine.handleConnectivityChange(true)
            rig.engine.play()
            await rig.settle()
            expect(rig.driver.ids == ["A"] && rig.driver.position == 20, "playing again must use the server")
        }
        // 一時停止中の曲は、勝手に鳴らさずに手放す。
        await withPlayback(["A"], downloaded: ["A"]) { rig, library, remote in
            rig.driver.tick(8)
            rig.engine.pause()
            library.remove("A")
            rig.engine.prepareForLocalFileDeletion(trackIDs: ["A"])
            await rig.settle()
            expect(rig.driver.ids.isEmpty && remote.requests.isEmpty && !rig.engine.isPlaying, "it must stay paused")
            expect(rig.engine.pendingStartPosition == 8, "the position must be kept for the next playback")
        }
    }

    static func releasesUpcomingFile() async {
        await withPlayback(["A", "B"], downloaded: ["A", "B"]) { rig, library, _ in
            let audible = rig.driver.currentItemHandle
            library.remove("B")
            rig.engine.prepareForLocalFileDeletion(trackIDs: ["B"])
            expect(rig.driver.ids == ["A.m4a"], "the queued file must be released")
            await rig.settle()
            expect(rig.driver.ids == ["A.m4a", "B"], "the next track must be streamed instead")
            expect(rig.driver.currentItemHandle == audible && rig.driver.rate == 1, "the audible track must survive")

            // 再生器が通知より先に次の曲へ進んでいても、鳴っている曲を取り違えない。
            library.add("B")
            rig.engine.rebuildLookahead()
            await rig.settle()
            rig.driver.end()
            rig.driver.advance(notifies: false)
            library.remove("B")
            rig.engine.prepareForLocalFileDeletion(trackIDs: ["B"])
            await rig.settle()
            expect(rig.engine.currentItem?.id == "B" && rig.driver.ids == ["B"], "the promoted file must be replaced")
            expect(rig.engine.isPlaying && rig.driver.rate == 1, "the promoted track must keep playing")
        }
    }

    /// 解決した後、積むまでの間にファイルが消えることがある。
    static func replacesFileWhileLoading() async {
        await withPlayback(["A", "B"], downloaded: ["B"]) { rig, library, remote in
            rig.engine.play(at: 1)
            rig.engine.seek(to: 15)
            expect(rig.engine.actualState != .failed, "the switch must be in progress")
            library.remove("B")
            rig.engine.prepareForLocalFileDeletion(trackIDs: ["B"])
            await rig.settle()
            expect(rig.driver.ids == ["B"] && remote.requests.last == "B", "the server must be used")
            expect(rig.engine.currentTime == 15 && rig.engine.isPlaying, "the chosen position must survive")
        }
        await withPlayback(["B", "A"], downloaded: ["B"], waits: false) { rig, library, _ in
            library.remove("B")
            rig.engine.prepareForLocalFileDeletion(trackIDs: ["B"])
            await rig.settle()
            expect(rig.driver.ids == ["B", "A"] && rig.engine.isPlaying, "a pending load must be resolved again")
        }
    }

    static func sharesCellularState() {
        let rig = Rig()
        rig.network.setCellular(true)
        var states: [Bool] = []
        rig.engine.onCellularChange = { states.append($0) }
        rig.network.setCellular(false)
        expect(states == [true, false], "the current path and its changes must be shared: \(states)")
    }

    static func withPlayback(
        _ ids: [String], downloaded: Set<String>, waits: Bool = true,
        _ body: (Rig, FakeLocalAudio, RemoteResolver) async -> Void
    ) async {
        await withDirectory { directory in
            let rig = Rig()
            let library = FakeLocalAudio(directory: directory, ids: downloaded)
            let remote = RemoteResolver()
            rig.engine.configureDependencies(
                account: account, streamResolver: LocalFirstStreamResolver(local: library, remote: remote),
                reportingClient: rig.client, nowPlaying: rig.sink)
            rig.engine.play(items: PlaybackEngineTests.tracks(ids))
            if waits { await rig.settle() }
            await body(rig, library, remote)
        }
    }
}

// MARK: - 偽物

/// 台帳と実体を別々に消せる、ダウンロード済みの曲の代役。
@MainActor
final class FakeLocalAudio: LocalAudioProviding {
    private let directory: URL
    private var ids: Set<String> = []

    init(directory: URL, ids: Set<String>) {
        self.directory = directory
        ids.forEach(add)
    }

    func url(_ id: String) -> URL { directory.appending(path: "\(id).m4a") }
    func localAudioURL(forTrackID trackID: String) async -> URL? { ids.contains(trackID) ? url(trackID) : nil }

    func add(_ id: String) {
        ids.insert(id)
        try? Data("audio".utf8).write(to: url(id))
    }

    /// 本物と同じく、台帳から先に外す。
    func remove(_ id: String) { ids.remove(id) }
    func removeFile(_ id: String) { try? FileManager.default.removeItem(at: url(id)) }
}

/// 端末のファイルと見分けられるよう、サーバーの URL を返す。
@MainActor
final class RemoteResolver: PlaybackStreamResolving {
    private(set) var requests: [String] = []
    var isOffline = false

    nonisolated static func url(_ id: String) -> URL { URL(string: "https://example.com/\(id)")! }

    func resolvedAudioStreamURL(itemID: String, quality: StreamQuality) async throws -> URL {
        requests.append(itemID)
        if isOffline { throw URLError(.notConnectedToInternet) }
        return Self.url(itemID)
    }
}

/// 書き込みの回数と順序を確かめられる保存先。
actor MemoryQueueStore: PlaybackQueuePersisting {
    private(set) var saved: [PlaybackQueueSnapshot] = []
    private var current: [String: PlaybackQueueSnapshot] = [:]

    func load(for account: PlaybackAccount) async -> PlaybackQueueSnapshot? { current[account.userID] }

    func save(_ snapshot: PlaybackQueueSnapshot) async {
        saved.append(snapshot)
        current[snapshot.account.userID] = snapshot
    }

    func clear(for account: PlaybackAccount) async { current[account.userID] = nil }
}
