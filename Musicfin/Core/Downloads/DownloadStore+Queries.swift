import Foundation
import Synchronization

// MARK: - 問い合わせ

extension DownloadStore {
    /// 新しく保存した順。
    var downloadedTracks: [DownloadedTrack] {
        tracksByID.values.sorted { ($1.downloadedAt, $0.id) < ($0.downloadedAt, $1.id) }
    }
    var downloadedAlbums: [DownloadedContainer] { containers { $0.item.type != .playlist } }
    var downloadedPlaylists: [DownloadedContainer] { containers { $0.item.type == .playlist } }
    var hasDownloadedTracks: Bool { !tracksByID.isEmpty }
    /// 読めずに退けた一覧が残っている。その曲は画面に出ないが、端末の容量は使っている。
    var hasUnreadableCatalog: Bool { if case .loaded(let hasUnreadable) = ledgerState { hasUnreadable } else { false } }
    /// 「すべて削除」で空く容量があるか。一覧に曲が無くても、残ったファイルを片付けられるようにする。
    var hasReclaimableDownloadStorage: Bool {
        hasDownloadedTracks || !tasksByTrackID.isEmpty || orphanedBytes > 0 || hasUnreadableCatalog
    }
    var totalDownloadedBytes: Int64 { tracksByID.values.reduce(0) { $0 + $1.fileSizeBytes } }
    /// 待っている曲も含む。止めた曲と失敗した曲は、放っておいても進まないので数えない。
    var activeDownloadCount: Int {
        tasksByTrackID.values.count {
            switch $0 {
            case .queued, .downloading: true
            case .paused, .failed: false
            }
        }
    }

    /// 読み込みに失敗した一覧を、画面からの操作で読み直す。
    func reloadStorage() async {
        loadIfNeeded()
        await waitUntilLoaded()
    }

    func isDownloaded(trackID: String) -> Bool { tracksByID[trackID] != nil }
    func taskState(for trackID: String) -> DownloadTaskState? { tasksByTrackID[trackID] }

    func containerStatus(containerID: String, trackIDs: [String]) -> ContainerDownloadStatus {
        resolvedContainerDownload(containerID: containerID, trackIDs: trackIDs).status
    }

    /// 状態の表示と操作の両方が、必ずここで決めた同じ曲を相手にする。
    /// - Parameter trackIDs: 画面に出ている曲。曲を 1 つずつ保存したプレイリストには控えが無く、控えがあっても
    ///   サーバー側の編集で中身がずれるので、渡されたらこちらを信じる。空なら控えから探す。
    func resolvedContainerDownload(containerID: String, trackIDs: [String] = []) -> ResolvedContainerDownload {
        // プレイリストには同じ曲が何度も入るが、ファイルは 1 つなので 1 曲と数える。
        var seen: Set<String> = []
        let ids = (trackIDs.isEmpty ? self.trackIDs(inContainer: containerID) : trackIDs)
            .filter { seen.insert($0).inserted }
        return ResolvedContainerDownload(
            containerID: containerID, trackIDs: ids,
            status: ContainerDownloadStatus(tracks: ids.map { (tracksByID[$0] != nil, tasksByTrackID[$0]) }))
    }

    /// 収録順に並んだ、保存済みの曲。
    func downloadedTracks(forContainerID containerID: String) -> [MediaItem] {
        trackIDs(inContainer: containerID).compactMap { tracksByID[$0]?.item }
    }

    func bytes(forContainerID containerID: String) -> Int64 {
        Set(trackIDs(inContainer: containerID)).reduce(0) { $0 + (tracksByID[$1]?.fileSizeBytes ?? 0) }
    }

    func localAudioURL(forTrackID trackID: String) -> URL? {
        guard let account, let track = tracksByID[trackID] else { return nil }
        let file = storage.directory(for: account).appending(path: track.relativeAudioPath)
        // ファイルだけが失われていても、つながっていればサーバーから聴ける。
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    nonisolated func localArtworkData(forItemID itemID: String) -> Data? {
        guard let account = artworkAccount.withLock({ $0 }) else { return nil }
        return try? Data(contentsOf: storage.artworkFile(itemID: itemID, account: account), options: .mappedIfSafe)
    }

    /// 空は「歌詞が無いと確かめた」、nil は「端末には控えが無い」。
    func localLyrics(forTrackID trackID: String) async -> [LyricLine]? {
        guard let session, tracksByID[trackID] != nil else { return nil }
        return await storage.lyrics(trackID: trackID, session: session)
    }

    private func containers(_ isIncluded: (DownloadedContainer) -> Bool) -> [DownloadedContainer] {
        containersByID.values.filter { container in
            isIncluded(container) && container.trackIDs.contains { tracksByID[$0] != nil }
        }.sorted { ($1.downloadedAt, $0.id) < ($0.downloadedAt, $1.id) }
    }

    /// 曲を 1 つずつ保存したアルバムには控えが無いので、保存済みの曲から組み立てる。
    func trackIDs(inContainer containerID: String) -> [String] {
        if let container = containersByID[containerID] { return container.trackIDs }
        return tracksByID.values.map(\.item).filter { $0.albumId == containerID }.sorted {
            ($0.parentIndexNumber ?? 0, $0.indexNumber ?? 0, $0.id)
                < ($1.parentIndexNumber ?? 0, $1.indexNumber ?? 0, $1.id)
        }.map(\.id)
    }
}
