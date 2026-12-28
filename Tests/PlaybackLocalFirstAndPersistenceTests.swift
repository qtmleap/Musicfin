import Foundation

/// 共用の `Rig` と偽物が参照する検証の入口。
enum PlaybackEngineTests {
    static func tracks(_ ids: [String]) -> [MediaItem] {
        ids.map { MediaItem(id: $0, runTimeTicks: TimeInterval(100).ticks) }
    }

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: UInt = #line) {
        guard !condition() else { return }
        fail(message, line: line)
    }

    nonisolated static func fail(_ message: String, line: UInt) -> Never {
        FileHandle.standardError.write(Data("PlaybackPersistence failed (line \(line)): \(message)\n".utf8))
        exit(1)
    }
}

/// 保存済みファイルの優先再生と、キューの保存・復元を検証する。
@main
struct PlaybackLocalFirstAndPersistenceTests {
    static let account = PlaybackAccount(serverURL: URL(string: "https://example.com/jellyfin")!, userID: "alice")
    static let other = PlaybackAccount(serverURL: account.serverURL, userID: "bob")

    static func main() async {
        // 待ちが解けない不具合はハングになるので、見張りで失敗にする。
        let watchdog = Task.detached {
            try await Task.sleep(for: .seconds(30))
            PlaybackEngineTests.fail("timed out", line: #line)
        }
        defer { watchdog.cancel() }

        await prefersLocalFiles()
        await streamsAfterLocalFailure()
        await keepsLocalFileOffline()
        await replacesFailedLookahead()
        reportsLocalFilesAsDirectPlay()
        await storesSnapshotsPerAccount()
        await survivesDamagedFiles()
        await restoresPausedQueue()
        await ignoresLateRestore()
        await throttlesProgressSaves()
        await savesOperationsOnce()
        await erasesOnlyWhenEmptied()
        await keepsStateAcrossSessionExpiry()
        await releasesActiveFile()
        await releasesUpcomingFile()
        await replacesFileWhileLoading()
        sharesCellularState()
        print("PlaybackLocalFirst: local files, fallback, direct play and safe deletion passed")
        print("PlaybackPersistence: storage, damage, restore, throttling, ordering and account scoping passed")
    }

    // MARK: - 保存済みファイル

    private static func prefersLocalFiles() async {
        await withDirectory { directory in
            let library = FakeLocalAudio(directory: directory, ids: ["A", "gone"])
            library.removeFile("gone")
            let remote = RemoteResolver()
            let resolver = LocalFirstStreamResolver(local: library, remote: remote)
            let local = try? await resolver.resolvedAudioStreamURL(itemID: "A", quality: .high)
            expect(local == library.url("A") && remote.requests.isEmpty, "a downloaded track must not use the network")
            for id in ["gone", "B"] {
                let url = try? await resolver.resolvedAudioStreamURL(itemID: id, quality: .high)
                expect(url == RemoteResolver.url(id), "\(id) must fall back to the server")
            }
            remote.isOffline = true
            let missing = try? await resolver.resolvedAudioStreamURL(itemID: "B", quality: .high)
            let offline = try? await resolver.resolvedAudioStreamURL(itemID: "A", quality: .high)
            expect(missing == nil && offline == library.url("A"), "only downloaded tracks must resolve offline")
            remote.isOffline = false
            let forced = try? await resolver.remoteAudioStreamURL(itemID: "A", quality: .high)
            expect(forced == RemoteResolver.url("A"), "a broken file must be bypassed on request")
        }
    }

    private static func reportsLocalFilesAsDirectPlay() {
        let methods = ["file:///a/A.m4a", "file:///a/A.m3u8", "https://example.com/A", "https://example.com/A.m3u8"]
            .compactMap(URL.init(string:)).map(PlaybackReporter.playMethod)
        expect(methods == ["DirectPlay", "DirectPlay", "DirectStream", "Transcode"], "play methods: \(methods)")
    }

    // MARK: - ファイルへの保存

    private static func storesSnapshotsPerAccount() async {
        await withDirectory { directory in
            let store = FilePlaybackQueueStore(baseDirectory: directory)
            expect(await store.load(for: account) == nil, "nothing must be restored on the first launch")
            let saved = snapshot(["A", "B", "C"], index: 1, time: 42.5)
            await store.save(saved)
            await store.save(snapshot(["Z"], account: other))
            let relaunched = FilePlaybackQueueStore(baseDirectory: directory)
            expect(await relaunched.load(for: account) == saved, "every field must survive a relaunch")
            expect(await relaunched.load(for: other)?.entries.map(\.item.id) == ["Z"], "accounts must not mix")

            let values = try? URL(filePath: directory.path).resourceValues(forKeys: [.isExcludedFromBackupKey])
            expect(values?.isExcludedFromBackup == true, "the state must stay out of backups")
            let names = files(in: directory).map(\.path).joined()
            expect(!names.contains("alice") && !names.contains("example"), "names must not reveal the account")

            await store.clear(for: account)
            await store.clear(for: account)
            let (cleared, kept) = (await store.load(for: account), await store.load(for: other))
            expect(cleared == nil && kept != nil, "only the given account must be cleared")
        }
    }

    private static func survivesDamagedFiles() async {
        await withDirectory { directory in
            let store = FilePlaybackQueueStore(baseDirectory: directory)
            var saved = snapshot(["A", "B", "C", "D"], index: 2, time: 30)
            saved.unshuffledEntries.reverse()
            await store.save(saved)
            guard let file = files(in: directory).first, let original = try? Data(contentsOf: file) else {
                PlaybackEngineTests.fail("the state must be written", line: #line)
            }

            @MainActor func load(_ edit: (inout [String: Any]) -> Void) async -> PlaybackQueueSnapshot? {
                var json = (try? JSONSerialization.jsonObject(with: original) as? [String: Any]) ?? [:]
                edit(&json)
                try? JSONSerialization.data(withJSONObject: json).write(to: file)
                return await store.load(for: account)
            }
            @MainActor func damaging(_ index: Int) async -> PlaybackQueueSnapshot? {
                await load { json in
                    var entries = json["entries"] as? [Any] ?? []
                    entries[index] = ["entryID": "broken"]
                    json["entries"] = entries
                }
            }
            let before = await damaging(0)
            expect(before?.entries.map(\.item.id) == ["B", "C", "D"], "one damaged track must not lose the queue")
            expect(before?.unshuffledEntries.map(\.item.id) == ["D", "C", "B"], "both orders must agree")
            expect(before?.currentIndex == 1 && before?.currentTime == 30, "the current track must be kept")
            let current = await damaging(2)
            expect(current?.currentIndex == 2 && current?.currentTime == 0, "another track must start from its head")
            let last = await load { $0["currentIndex"] = 99 }
            expect(last?.currentIndex == 3 && last?.currentTime == 0, "an invalid index must be clamped")
            let negative = await load { $0["currentIndex"] = -1 }
            expect(negative?.currentIndex == 0 && negative?.currentTime == 0, "a negative index must be clamped")
            expect(await load { $0["schemaVersion"] = 2 } == nil, "a newer format must not be guessed")

            try? Data("{broken".utf8).write(to: file)
            expect(await store.load(for: account) == nil, "a damaged file must be ignored")
            await store.save(saved)
            expect(await store.load(for: account) == saved, "the next save must repair the file")
        }
    }

    // MARK: - 復元

    private static func restoresPausedQueue() async {
        let store = MemoryQueueStore()
        let first = Rig(account: account, queuePersistence: store)
        first.engine.play(items: PlaybackEngineTests.tracks(["A", "B", "C"]), startingAt: 1)
        await first.settle()
        first.engine.toggleShuffle()
        first.engine.cycleRepeatMode()
        first.driver.tick(33)
        first.engine.pause()
        await first.engine.persistence.writeTask?.value

        let rig = Rig(account: account, queuePersistence: store)
        await rig.engine.persistence.restoreTask?.value
        let engine = rig.engine
        expect(engine.queue.map(\.id) == ["B", "C", "A"] && engine.currentIndex == 0, "the queue must return")
        expect(engine.currentTime == 33 && engine.isShuffled && engine.repeatMode == .all, "the modes must return")
        expect(!engine.isPlaying && !engine.isBuffering && engine.actualState == .paused, "it must stay paused")
        expect(rig.resolver.requests.isEmpty && rig.driver.calls.contains("play") == false, "it must stay silent")
        expect(rig.sink.takeUpdates().last == .init("B", isPlaying: false, position: 33), "the track must be shown")
        engine.toggleShuffle()
        expect(engine.queue.map(\.id) == ["A", "B", "C"], "the original order must return")

        engine.play()
        await rig.settle()
        expect(rig.driver.calls.contains("seek 33") && engine.isPlaying, "playing must resume the position")
        await rig.expectReports(["start B 33"], "the session must start where it resumed")

        // 聴き終えたキューは、押しても鳴らない終わりの位置ではなく曲の頭から戻す。
        engine.cycleRepeatMode()
        engine.cycleRepeatMode()
        engine.play(at: 2)
        await rig.settle()
        rig.driver.tick(99)
        rig.driver.end()
        await rig.engine.persistence.writeTask?.value
        expect(engine.actualState == .ended, "the queue must have ended")
        expect(await store.saved.last?.currentTime == 0, "a finished queue must restart from the head")
    }

    private static func ignoresLateRestore() async {
        let store = MemoryQueueStore()
        await store.save(snapshot(["A", "B"], time: 10))
        for switchesAccount in [false, true] {
            let rig = Rig(account: account, queuePersistence: store)
            let restore = rig.engine.persistence.restoreTask
            if switchesAccount {
                rig.engine.configureDependencies(
                    account: other, streamResolver: rig.resolver, reportingClient: rig.client, nowPlaying: rig.sink)
            } else {
                rig.engine.play(items: PlaybackEngineTests.tracks(["X"]))
            }
            await restore?.value
            await rig.engine.persistence.restoreTask?.value
            await rig.settle()
            expect(rig.engine.queue.map(\.id) == (switchesAccount ? [] : ["X"]), "a late restore must be dropped")
        }
    }

    // MARK: - 保存の頻度と順序

    private static func throttlesProgressSaves() async {
        let store = MemoryQueueStore()
        let rig = Rig(account: account, queuePersistence: store)
        rig.engine.play(items: PlaybackEngineTests.tracks(["A", "B"]))
        await rig.settle()
        await rig.engine.persistence.writeTask?.value
        let started = await store.saved.count
        rig.play(for: 4)
        await rig.engine.persistence.writeTask?.value
        expect(await store.saved.count == started, "progress must not be saved within five seconds")
        for _ in 0..<3 {
            rig.play(for: 5)
            await rig.engine.persistence.writeTask?.value
        }
        let times = await store.saved.dropFirst(started).map { Int($0.currentTime) }
        expect(times == [5, 10, 15], "progress must be saved every five seconds: \(times)")
    }

    private static func savesOperationsOnce() async {
        let store = MemoryQueueStore()
        let rig = Rig(account: account, queuePersistence: store)
        @MainActor func saves(_ operation: () -> Void) async -> [PlaybackQueueSnapshot] {
            await rig.engine.persistence.writeTask?.value
            let count = await store.saved.count
            operation()
            await rig.engine.persistence.writeTask?.value
            return await Array(store.saved.dropFirst(count))
        }
        rig.engine.play(items: PlaybackEngineTests.tracks(["A", "B", "C"]))
        await rig.settle()
        rig.driver.tick(3)
        let paused = await saves { rig.engine.pause() }
        expect(paused.map(\.currentTime) == [3], "pausing must save the position once")
        let sought = await saves { rig.engine.seek(to: 50) }
        expect(sought.map(\.currentTime) == [50], "seeking must save the position once")
        let edited = await saves { rig.engine.removeFromQueue(at: 2) }
        expect(edited.map { $0.entries.map(\.item.id) } == [["A", "B"]], "an edit must be saved once")
        let appended = await saves { rig.engine.appendToQueue(PlaybackEngineTests.tracks(["D"])) }
        expect(appended.map(\.entries.count) == [3], "an addition must be saved once")
        let repeated = await saves { rig.engine.cycleRepeatMode() }
        expect(repeated.map(\.repeatMode) == [.all], "the repeat mode must be saved once")
        let shuffled = await saves { rig.engine.toggleShuffle() }
        expect(shuffled.map(\.isShuffled) == [true], "the shuffle must be saved once")
        let skipped = await saves { rig.engine.playNext() }
        expect(skipped.last?.currentIndex == 1 && skipped.last?.currentTime == 0, "a skip must be saved")
        let requested = await saves { rig.engine.persistStateNow() }
        expect(requested.count == 1, "leaving the app must save at once")
    }

    private static func erasesOnlyWhenEmptied() async {
        let store = MemoryQueueStore()
        let rig = Rig(account: account, queuePersistence: store)
        rig.engine.play(items: PlaybackEngineTests.tracks(["A"]))
        await rig.settle()
        // 消去の直前に頼まれた保存が後から書かれると、空にしたキューが次の起動で戻ってしまう。
        rig.engine.persistStateNow()
        rig.engine.removeFromQueue(at: 0)
        await rig.engine.persistence.writeTask?.value
        expect(await store.load(for: account) == nil, "an emptied queue must not return")
    }

    private static func keepsStateAcrossSessionExpiry() async {
        let store = MemoryQueueStore()
        let rig = Rig(account: account, queuePersistence: store)
        rig.engine.play(items: PlaybackEngineTests.tracks(["A", "B"]))
        await rig.settle()
        rig.driver.tick(3)
        rig.engine.configureDependencies(streamResolver: nil, reportingClient: nil, nowPlaying: nil)
        expect(rig.engine.queue.isEmpty, "an expired session must leave nothing on screen")
        rig.engine.configureDependencies(
            account: account, streamResolver: rig.resolver, reportingClient: rig.client, nowPlaying: rig.sink)
        await rig.engine.persistence.restoreTask?.value
        expect(rig.engine.queue.map(\.id) == ["A", "B"], "signing in again must restore the queue")
        expect(rig.engine.currentTime == 3 && !rig.engine.isPlaying, "the last position must be kept")

        rig.engine.stop()
        rig.engine.clearPersistedState(for: account)
        rig.engine.configureDependencies(streamResolver: nil, reportingClient: nil, nowPlaying: nil)
        await rig.engine.persistence.writeTask?.value
        expect(await store.load(for: account) == nil, "signing out must leave nothing behind")
    }
}

// MARK: - 共通の道具

extension PlaybackLocalFirstAndPersistenceTests {
    static func expect(_ condition: Bool, _ message: String, line: UInt = #line) {
        PlaybackEngineTests.expect(condition, message, line: line)
    }

    static func snapshot(
        _ ids: [String], index: Int = 0, time: TimeInterval = 0, account: PlaybackAccount = account
    ) -> PlaybackQueueSnapshot {
        let entries = PlaybackEngineTests.tracks(ids).map { PlaybackQueueEntry(item: $0) }
        return PlaybackQueueSnapshot(
            schemaVersion: PlaybackQueueSnapshot.currentSchemaVersion, account: account, entries: entries,
            unshuffledEntries: entries, currentIndex: index, currentTime: time, isShuffled: false, repeatMode: .one,
            savedAt: Date(timeIntervalSinceReferenceDate: 1000))
    }

    static func withDirectory(_ body: (URL) async -> Void) async {
        let directory = FileManager.default.temporaryDirectory.appending(path: "musicfin-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        await body(directory)
        try? FileManager.default.removeItem(at: directory)
    }

    static func files(in directory: URL) -> [URL] {
        let all = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)?.allObjects ?? []
        return all.compactMap { $0 as? URL }.filter { !$0.hasDirectoryPath }
    }
}
