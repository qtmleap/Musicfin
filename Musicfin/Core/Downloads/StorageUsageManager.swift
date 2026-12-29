import Foundation
import Observation

/// アプリが使っている容量の内訳。端末全体の空き容量は、扱いに理由の申告が要る API なので調べない。
nonisolated struct StorageBreakdown: Equatable, Sendable {
    /// 曲に添えた画像と歌詞も含む、ダウンロードを消すと空く量。
    var downloadedAudioBytes: Int64 = 0
    /// 一覧のどの曲にも使われていない分。`downloadedAudioBytes` の内訳なので、合計には足さない。
    var orphanedDownloadBytes: Int64 = 0
    var artworkCacheBytes: Int64 = 0
    var urlCacheBytes: Int64 = 0
    var temporaryFilesBytes: Int64 = 0

    var totalBytes: Int64 { downloadedAudioBytes + artworkCacheBytes + urlCacheBytes + temporaryFilesBytes }
}

/// 使用量の表示とキャッシュの消去。利用者が保存した曲には触れず、取り直せるものだけを消す。
@MainActor
@Observable
final class StorageUsageManager {
    private(set) var breakdown = StorageBreakdown()
    private(set) var isRefreshing = false
    private(set) var isClearing = false

    @ObservationIgnored private let downloads: DownloadStore
    @ObservationIgnored private let artworkStore: ArtworkDataStore
    @ObservationIgnored private let clearArtworkLoader: @Sendable () async -> Void
    @ObservationIgnored private let urlCache: URLCache
    /// 数え始めた順番。消去の前に数えた古い値で、消去の後の表示を上書きしない。
    @ObservationIgnored private var generation = 0

    init(
        downloads: DownloadStore, artworkStore: ArtworkDataStore = .shared,
        clearArtworkLoader: @escaping @Sendable () async -> Void = {
            // 画像の復号は UIKit を使う。macOS 向けに組み立てるのは、差し替えて使う単体テストだけ。
            #if os(iOS)
            await ArtworkLoader.shared.clearAll()
            #endif
        },
        urlCache: URLCache = .shared
    ) {
        self.downloads = downloads
        self.artworkStore = artworkStore
        self.clearArtworkLoader = clearArtworkLoader
        self.urlCache = urlCache
        // キャッシュを消せるようにする以上、保存した曲の画像はダウンロードの側から出せないといけない。
        Task { [weak downloads] in
            await artworkStore.setOfflineArtworkResolver { [weak downloads] in
                downloads?.localArtworkData(forItemID: $0)
            }
        }
    }

    func refresh() async {
        generation += 1
        let current = generation
        isRefreshing = true
        let measured = await Self.measure(
            storage: downloads.storage, account: downloads.account, artworkStore: artworkStore, urlCache: urlCache)
        // 後から数え始めた方が新しいので、表示も進行中の印もそちらに任せる。
        guard generation == current else { return }
        breakdown = measured
        isRefreshing = false
    }

    func clearArtworkCache() async {
        await clear {
            await self.clearArtworkLoader()
            await self.artworkStore.clearAll()
        }
    }

    func clearNetworkAndTempCache() async {
        await clear {
            await Self.removeResponses(from: self.urlCache)
            await self.downloads.storage.removeTemporaryFiles()
        }
    }

    func applyArtworkCacheLimit(_ limit: ArtworkCacheLimit) async {
        await artworkStore.setByteLimit(limit.bytes)
        await refresh()
    }

    private func clear(_ operation: () async -> Void) async {
        // 続けて押しても、2 回分の消去を走らせない。
        guard !isClearing else { return }
        isClearing = true
        await operation()
        await refresh()
        isClearing = false
    }

    /// URLCache の使用量と消去はディスクを同期的に読み書きするので、メインスレッドでは行わない。
    @concurrent
    private nonisolated static func measure(
        storage: DownloadDiskStorage, account: DownloadAccountKey?, artworkStore: ArtworkDataStore, urlCache: URLCache
    ) async -> StorageBreakdown {
        var result = StorageBreakdown()
        if let account {
            // フォルダ全体ではなく中身を数える。正常な一覧まで含めると、全部消した後も 0 にならない。
            result.downloadedAudioBytes = await storage.mediaByteCount(for: account)
            result.orphanedDownloadBytes = await storage.orphanedByteCount(for: account)
        }
        result.artworkCacheBytes = await artworkStore.recalculateDiskBytes()
        result.urlCacheBytes = Int64(urlCache.currentDiskUsage)
        result.temporaryFilesBytes = await storage.temporaryByteCount()
        return result
    }

    @concurrent
    private nonisolated static func removeResponses(from urlCache: URLCache) async {
        urlCache.removeAllCachedResponses()
    }
}
