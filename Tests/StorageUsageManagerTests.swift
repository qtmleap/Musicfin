import Foundation

private nonisolated func expect(_ condition: @autoclosure () -> Bool, _ message: String = "", line: UInt = #line) {
    guard !condition() else { return }
    FileHandle.standardError.write(Data("StorageUsageManagerTests failed at line \(line): \(message)\n".utf8))
    exit(1)
}

private nonisolated let image = Data(
    base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jWZkAAAAASUVORK5CYII=")!

private nonisolated func response(_ url: URL, _ status: Int = 200) -> HTTPURLResponse {
    HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
}

/// 音声の代わりに決めた大きさのファイルを置く。
private nonisolated struct InstantTransfer: DownloadTransferClient {
    func download(
        _ request: URLRequest, resumeData: Data?, to destination: URL,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> DownloadTransferResult {
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: 1000).write(to: destination)
        return DownloadTransferResult(byteCount: 1000, fileExtension: "m4a")
    }
    func pause(destination: URL) {}
}

/// 画像だけを返し、歌詞は無いと答える。
private nonisolated struct ImageTransport: JellyfinTransport {
    func data(for request: URLRequest, isReport: Bool) async throws -> (Data, URLResponse) {
        let isImage = request.url!.lastPathComponent == "Primary"
        return (isImage ? image : Data(), response(request.url!, isImage ? 200 : 404))
    }
    func playlistLines(
        for request: URLRequest, acceptingMIMETypes: Set<String>
    ) async throws -> (lines: [String], response: HTTPURLResponse)? { nil }
}

/// 置いたファイルは本物の音声ではないので、尺は期待どおりと答える。
private nonisolated struct PassingDurationProbe: AudioDurationProbing {
    func verifyAudio(
        at fileURL: URL, fileExtension: String, expectedDuration: TimeInterval?
    ) async throws -> TimeInterval? { expectedDuration ?? 100.0 }
}

@main
struct StorageUsageManagerTests {
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "storage-usage-\(UUID().uuidString)")
        let suite = "musicfin.storage-usage.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        let temporary = root.appending(path: "temp")
        let storage = DownloadDiskStorage(
            baseDirectory: root.appending(path: "support"), temporaryDirectory: temporary)
        let downloads = DownloadStore(
            storage: storage, transfer: InstantTransfer(), durationProbe: PassingDurationProbe())
        let client = JellyfinClient(
            serverURL: URL(string: "https://example.com")!, deviceID: "device", accessToken: "token", userID: "user",
            transport: ImageTransport())
        downloads.configure(client: client, settings: PlaybackSettings(defaults: defaults))
        var item = MediaItem(id: "track", type: .audio)
        item.albumId = "album"
        downloads.download(track: item)
        for _ in 0..<2000 where !downloads.isDownloaded(trackID: "track") {
            try await Task.sleep(for: .milliseconds(2))
        }
        expect(downloads.isDownloaded(trackID: "track"))

        let cacheDirectory = root.appending(path: "artwork")
        let artwork = ArtworkDataStore(directory: cacheDirectory) { (image, response($0.url!)) }
        // 専用の置き場所を使い、ほかのテストやアプリの共有のキャッシュを数えない。
        let urlCache = URLCache(memoryCapacity: 0, diskCapacity: 10_000_000, directory: root.appending(path: "url"))
        let manager = StorageUsageManager(
            downloads: downloads, artworkStore: artwork, clearArtworkLoader: {}, urlCache: urlCache)

        try await measures(manager, artwork, downloads, cacheDirectory: cacheDirectory, temporary: temporary)
        try await trims(manager, artwork, cacheDirectory: cacheDirectory)
        try await clears(manager, artwork, downloads, temporary: temporary)
        try await survivesFailedRemoval(artwork, cacheDirectory: cacheDirectory)
        try await reclaimsQuarantinedCatalog(root: root, client: client, defaults: defaults)
        print(
            "StorageUsageManager: breakdown, limits, clearing, kept downloads, offline artwork and quarantine passed")
    }

    private static func request(_ id: String, offline: String? = nil) -> ArtworkRequest {
        ArtworkRequest(
            url: URL(string: "https://example.com/\(id)")!, authorization: "token", cacheScope: "user",
            offlineItemID: offline)
    }

    private static func measures(
        _ manager: StorageUsageManager, _ artwork: ArtworkDataStore, _ downloads: DownloadStore, cacheDirectory: URL,
        temporary: URL
    ) async throws {
        for id in ["a", "b", "c"] { _ = await artwork.data(for: request(id)) }
        try Data(count: 300).write(to: temporary.appending(path: "leftover.part"))
        await manager.refresh()
        let size = Int64(image.count)
        let breakdown = manager.breakdown
        expect(breakdown.artworkCacheBytes == size * 3 && breakdown.temporaryFilesBytes == 300, "\(breakdown)")
        expect(breakdown.downloadedAudioBytes >= 1000 + size, "曲に添えた画像も数える")
        expect(breakdown.orphanedDownloadBytes == 0, "一覧が使うファイルを管理外と数えた")
        expect(
            breakdown.totalBytes == breakdown.downloadedAudioBytes + size * 3 + 300 + breakdown.urlCacheBytes
                && !manager.isRefreshing)
        // システムが裏で消した分も、数え直せば現れる。
        try FileManager.default.removeItem(
            at: cacheDirectory.appending(path: request("a").storageKey + ".artwork"))
        await manager.refresh()
        expect(manager.breakdown.artworkCacheBytes == size * 2)
    }

    private static func trims(
        _ manager: StorageUsageManager, _ artwork: ArtworkDataStore, cacheDirectory: URL
    ) async throws {
        await artwork.setByteLimit(image.count)
        let tracked = await artwork.trackedBytes
        expect(tracked == image.count, "上限を縮めても、すぐには収まらない")
        await manager.applyArtworkCacheLimit(.mb256)
        expect(manager.breakdown.artworkCacheBytes == Int64(image.count))
        _ = await artwork.data(for: request("d"))
        await manager.refresh()
        expect(manager.breakdown.artworkCacheBytes == Int64(image.count * 2), "広げた上限が効いていない")
    }

    private static func clears(
        _ manager: StorageUsageManager, _ artwork: ArtworkDataStore, _ downloads: DownloadStore, temporary: URL
    ) async throws {
        let receiving = downloads.storage.reserveTemporaryFile()
        try Data(count: 10).write(to: receiving)
        await manager.clearArtworkCache()
        await manager.clearNetworkAndTempCache()
        expect(manager.breakdown.artworkCacheBytes == 0 && !manager.isClearing)
        expect(manager.breakdown.temporaryFilesBytes == 10, "受信中のファイルまで消した")
        downloads.storage.releaseTemporaryFile(receiving)
        let audio = downloads.localAudioURL(forTrackID: "track")
        expect(audio.map { FileManager.default.fileExists(atPath: $0.path) } == true, "保存した曲まで消えた")
        expect(downloads.localArtworkData(forItemID: "album") == image)

        // キャッシュを消した後の圏外でも、保存した曲の画像は出せる。
        let offline = ArtworkDataStore(
            directory: temporary.appending(path: "offline"), transport: { _ in throw URLError(.notConnectedToInternet) }
        )
        await offline.setOfflineArtworkResolver { downloads.localArtworkData(forItemID: $0) }
        let restored = await offline.data(for: request("x", offline: "album"))
        expect((try? restored.get()) == image)
        let tracked = await offline.trackedBytes
        expect(tracked == 0, "端末にある画像をキャッシュへ二重に写した")
        // 生成しただけで引き当てがつながっている。
        let wired = await artwork.data(for: request("y", offline: "album"))
        let cached = await artwork.trackedBytes
        expect((try? wired.get()) == image && cached == 0)
    }

    private static func survivesFailedRemoval(_ artwork: ArtworkDataStore, cacheDirectory: URL) async throws {
        _ = await artwork.data(for: request("e"))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: cacheDirectory.path)
        await artwork.clearAll()
        let kept = await artwork.trackedBytes
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cacheDirectory.path)
        expect(kept == image.count, "消せなかった分を空いたと数えた")
        await artwork.clearAll()
        let bytes = await artwork.recalculateDiskBytes()
        expect(bytes == 0)
    }

    /// 一覧が壊れても曲は端末に残る。量が見えて、利用者の操作で 0 まで戻せることを確かめる。
    private static func reclaimsQuarantinedCatalog(
        root: URL, client: JellyfinClient, defaults: UserDefaults
    ) async throws {
        // 次の起動と同じように、同じ置き場所を新しい器で開き直す。
        let storage = DownloadDiskStorage(
            baseDirectory: root.appending(path: "support"), temporaryDirectory: root.appending(path: "temp"))
        let downloads = DownloadStore(
            storage: storage, transfer: InstantTransfer(), durationProbe: PassingDurationProbe())
        let account = DownloadAccountKey(serverURL: client.serverURL, userID: "user")
        try Data("broken".utf8).write(to: storage.directory(for: account).appending(path: "catalog.json"))
        downloads.configure(client: client, settings: PlaybackSettings(defaults: defaults))
        await downloads.reloadStorage()
        let manager = StorageUsageManager(
            downloads: downloads,
            artworkStore: ArtworkDataStore(directory: root.appending(path: "quarantine-artwork")) {
                (image, response($0.url!))
            },
            clearArtworkLoader: {},
            urlCache: URLCache(
                memoryCapacity: 0, diskCapacity: 0, directory: root.appending(path: "quarantine-url")))

        await manager.refresh()
        expect(!downloads.hasDownloadedTracks && downloads.hasReclaimableDownloadStorage)
        expect(manager.breakdown.downloadedAudioBytes > 0, "\(manager.breakdown)")
        expect(manager.breakdown.orphanedDownloadBytes > 0, "\(manager.breakdown)")

        await downloads.removeAllDownloads()
        await manager.refresh()
        expect(manager.breakdown.downloadedAudioBytes == 0, "\(manager.breakdown)")
        expect(manager.breakdown.orphanedDownloadBytes == 0, "\(manager.breakdown)")
        expect(!downloads.hasReclaimableDownloadStorage)
    }
}
