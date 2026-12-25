import Foundation
import Observation
import os

/// ライブラリが必要とする取得と更新。通信層を差し替えて、応答の遅れや失敗を単体で再現できるようにする。
nonisolated protocol LibraryDataSource: Sendable {
    var userID: String? { get }
    func fetchFeed(_ feed: LibraryFeed, userID: String, startIndex: Int) async throws -> QueryResult<MediaItem>
    func fetchAlbumArtists(startIndex: Int, limit: Int) async throws -> QueryResult<MediaItem>
    func fetchPlaylists(limit: Int) async throws -> QueryResult<MediaItem>
    func fetchTracks(inAlbum albumID: String) async throws -> QueryResult<MediaItem>
    func fetchTracks(inPlaylist playlistID: String) async throws -> QueryResult<MediaItem>
    func fetchAlbums(byArtist artistID: String) async throws -> QueryResult<MediaItem>
    func setFavorite(_ isFavorite: Bool, itemID: String) async throws
}

/// 取得結果がどのアカウントのものかを見分ける値。どれか一つでも変われば中身を持ち越さない。
nonisolated struct LibraryAccountKey: Equatable, Sendable {
    let serverURL: URL
    let deviceID: String
    let userID: String?
    let accessToken: String?
}

/// ライブラリの取得結果を保持し、画面から使いやすい形で公開する。
@MainActor
@Observable
final class LibraryStore {
    enum LoadState: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    private(set) var homeState: LoadState = .idle
    private let pages = Dictionary(uniqueKeysWithValues: LibraryFeed.allCases.map { ($0, MediaPageCollection()) })
    var recentlyAdded: [MediaItem] { page(for: .recentlyAdded).items }
    var frequentlyPlayed: [MediaItem] { page(for: .frequentlyPlayed).items }
    var favoriteTracks: [MediaItem] { page(for: .favoriteTracks).items }
    var recentlyPlayedAlbums: [MediaItem] { page(for: .recentlyPlayedAlbums).items }
    var recentlyPlayedTracks: [MediaItem] { page(for: .recentlyPlayedTracks).items }
    /// ライブラリ上部のカードに出す「最後に再生したアルバム」。履歴が無ければ nil。
    private(set) var lastPlayedAlbum: MediaItem?

    var tracksState: LoadState {
        let page = page(for: .tracks)
        if page.isLoading { return .loading }
        if let error = page.errorMessage { return .failed(error) }
        return page.hasLoaded ? .loaded : .idle
    }
    var tracks: [MediaItem] { page(for: .tracks).items }
    private(set) var artists: [MediaItem] = []
    private(set) var playlists: [MediaItem] = []

    /// アルバム詳細のトラック一覧。アルバム ID をキーにキャッシュする。
    private(set) var tracksByContainer: [String: [MediaItem]] = [:]

    /// アカウントを切り替えた回数。待っている間に変わっていたら、その応答は前のアカウントのもの。
    private var generation = 0
    private var dataSource: (any LibraryDataSource)?
    private var accountKey: LibraryAccountKey?
    private let logger = Logger(subsystem: "jp.qleap.musicfin", category: "LibraryStore")
    /// 束の子タスクを積み終え、まだ一つも動き出していない時点で呼ばれる。
    /// この隙間でのアカウント切り替えを、タスクの実行順に頼らずテストから起こすために使う。
    @ObservationIgnored var onAlbumFetchesQueued: (() -> Void)?

    func configure(dataSource: (any LibraryDataSource)?, accountKey: LibraryAccountKey?) {
        guard self.accountKey != accountKey else { return }
        self.dataSource = dataSource
        self.accountKey = accountKey
        reset()
    }

    private func reset() {
        generation += 1
        homeState = .idle
        for page in pages.values { page.reset() }
        lastPlayedAlbum = nil
        artists = []
        playlists = []
        tracksByContainer = [:]
    }

    // MARK: - ホーム

    func page(for feed: LibraryFeed) -> MediaPageCollection { pages[feed]! }

    func loadFeed(_ feed: LibraryFeed, force: Bool = false) async {
        guard let dataSource, let userID = dataSource.userID else { return }
        let page = page(for: feed)
        let fetch: (Int) async throws -> QueryResult<MediaItem> = { offset in
            try await dataSource.fetchFeed(feed, userID: userID, startIndex: offset)
        }
        if force { await page.refresh(fetch: fetch) } else { await page.loadNext(fetch: fetch) }
    }

    func loadHome(force: Bool = false) async {
        guard dataSource != nil else { return }
        if case .loading = homeState { return }
        if case .loaded = homeState, !force { return }
        let currentGeneration = generation
        homeState = .loading
        async let recent: Void = loadFeed(.recentlyAdded, force: force)
        async let frequent: Void = loadFeed(.frequentlyPlayed, force: force)
        async let favorites: Void = loadFeed(.favoriteTracks, force: force)
        async let albums: Void = loadFeed(.recentlyPlayedAlbums, force: force)
        async let tracks: Void = loadFeed(.recentlyPlayedTracks, force: force)
        _ = await (recent, frequent, favorites, albums, tracks)
        guard generation == currentGeneration else { return }
        lastPlayedAlbum = recentlyPlayedAlbums.first
        let error = LibraryFeed.allCases.filter { $0 != .tracks }.compactMap { page(for: $0).errorMessage }.first
        let initialized = LibraryFeed.allCases.filter { $0 != .tracks }.allSatisfy { page(for: $0).hasLoaded }
        homeState = error.map { .failed($0) } ?? (initialized ? .loaded : .idle)
    }

    // MARK: - アルバム / アーティスト / プレイリスト

    /// `force` は引き下げ更新用。取得済みでも取り直し、失敗したら今の一覧を残す。
    func loadArtists(force: Bool = false) async {
        guard let dataSource, force || artists.isEmpty else { return }
        let currentGeneration = generation
        do {
            var loaded: [MediaItem] = []
            var total = 1
            while loaded.count < total {
                let page = try await dataSource.fetchAlbumArtists(startIndex: loaded.count, limit: 200)
                // 前のアカウントの続きは読みに行かず、結果も混ぜない。
                guard generation == currentGeneration else { return }
                loaded.append(contentsOf: page.items)
                total = page.totalRecordCount
                if page.items.isEmpty { break }
            }
            artists = loaded
        } catch {
            logger.error("アーティストの取得に失敗: \(error.localizedDescription, privacy: .public)")
        }
    }

    func loadPlaylists(force: Bool = false) async {
        guard let dataSource, force || playlists.isEmpty else { return }
        let currentGeneration = generation
        do {
            let items = try await dataSource.fetchPlaylists(limit: 200).items
            guard generation == currentGeneration else { return }
            playlists = items
        } catch {
            logger.error("プレイリストの取得に失敗: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - トラック

    func loadTracks(force: Bool = false) async {
        await loadFeed(.tracks, force: force)
    }

    /// アルバムまたはプレイリストの収録曲。取得済みならキャッシュを返す。
    @discardableResult
    func tracks(for container: MediaItem) async -> [MediaItem] {
        await tracks(for: container, expectedGeneration: generation)
    }

    /// 並列取得の子タスクは、積まれてから動き出すまでの間にアカウントが替わることがある。
    /// 呼び出し元が見ていた世代を受け取り、キャッシュにも接続先にも触れる前に確かめる。
    private func tracks(for container: MediaItem, expectedGeneration: Int) async -> [MediaItem] {
        guard generation == expectedGeneration else { return [] }
        if let cached = tracksByContainer[container.id] { return cached }
        guard let dataSource else { return [] }
        do {
            let result =
                container.type == .playlist
                ? try await dataSource.fetchTracks(inPlaylist: container.id)
                : try await dataSource.fetchTracks(inAlbum: container.id)
            // 前のアカウントの曲はキャッシュにも呼び出し元にも渡さない。
            guard generation == expectedGeneration else { return [] }
            // プレイリストは取得順がそのまま並び順なので触らない（仕様 8 章）。
            let items = container.type == .playlist ? result.items : sortedAlbumTracks(result.items)
            tracksByContainer[container.id] = items
            return items
        } catch {
            logger.error("トラックの取得に失敗: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    /// アルバムの収録曲をディスク→トラック番号→曲名で並べ直す。
    /// 問い合わせには `sortBy` を付けているが、それに従わないサーバーがあるので受け取った側でも整える。
    /// 番号のない曲は同じディスクの末尾へ送る。先頭に来ると番号の付いた曲を押しのけてしまう。
    func sortedAlbumTracks(_ items: [MediaItem]) -> [MediaItem] {
        let missing = items.count { $0.indexNumber == nil }
        if missing > 0 {
            logger.debug("アルバムのトラック番号が未設定: \(missing, privacy: .public)/\(items.count, privacy: .public) 曲")
        }
        return items.sorted { lhs, rhs in
            let leftDisc = lhs.parentIndexNumber ?? 1
            let rightDisc = rhs.parentIndexNumber ?? 1
            if leftDisc != rightDisc { return leftDisc < rightDisc }
            let leftIndex = lhs.indexNumber ?? .max
            let rightIndex = rhs.indexNumber ?? .max
            if leftIndex != rightIndex { return leftIndex < rightIndex }
            return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
        }
    }

    /// 一覧に出ているアルバムの収録曲を、一覧の並び順のままつなげて返す。
    /// 1 アルバム 1 リクエストになるので、サーバーを詰まらせないよう同時実行を絞る。
    func tracks(forAll containers: [MediaItem]) async -> [MediaItem] {
        let currentGeneration = generation
        var result: [MediaItem] = []
        for start in stride(from: 0, to: containers.count, by: 6) {
            // 途中でアカウントが替わったら、前の一覧の ID を新しいサーバーへ問い合わせない。
            guard generation == currentGeneration else { return [] }
            let chunk = Array(containers[start..<min(start + 6, containers.count)])
            let fetched = await withTaskGroup(
                of: IndexedTracks.self, returning: [IndexedTracks].self
            ) { group in
                for index in chunk.indices {
                    let container = chunk[index]
                    group.addTask {
                        await IndexedTracks(
                            index: index, tracks: self.tracks(for: container, expectedGeneration: currentGeneration))
                    }
                }
                // 子タスクは `MainActor` を必要とするので、ここで中断するまで先へ進めない。
                onAlbumFetchesQueued?()
                var items: [IndexedTracks] = []
                for await item in group { items.append(item) }
                return items
            }
            // 完了順に返るので、一覧の並びへ戻してからつなげる。
            result += fetched.sorted { $0.index < $1.index }.flatMap(\.tracks)
        }
        // 最後の束を待つ間に替わった場合も、集めた曲を再生へ渡さない。
        guard generation == currentGeneration else { return [] }
        return result
    }

    func albums(byArtist artist: MediaItem) async -> [MediaItem] {
        guard let dataSource else { return [] }
        let currentGeneration = generation
        let items = try? await dataSource.fetchAlbums(byArtist: artist.id).items
        guard generation == currentGeneration else { return [] }
        return items ?? []
    }

    // MARK: - お気に入り

    /// 楽観的に UI を更新してからサーバーに送る。失敗したら元に戻す。
    func toggleFavorite(_ item: MediaItem) async {
        guard let dataSource else { return }
        let currentGeneration = generation
        let newValue = !item.isFavorite
        applyFavorite(newValue, to: item.id)
        do {
            try await dataSource.setFavorite(newValue, itemID: item.id)
        } catch {
            // 切り替え後の一覧は別のアカウントのものなので、同じ ID があっても書き戻さない。
            guard generation == currentGeneration else { return }
            applyFavorite(!newValue, to: item.id)
            logger.error("お気に入りの更新に失敗: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func applyFavorite(_ value: Bool, to itemID: String) {
        func update(_ items: inout [MediaItem]) {
            guard let index = items.firstIndex(where: { $0.id == itemID }) else { return }
            var data = items[index].userData ?? UserItemData()
            data.isFavorite = value
            items[index].userData = data
        }
        for page in pages.values { page.updateFavorite(value, itemID: itemID) }
        for key in tracksByContainer.keys {
            update(&tracksByContainer[key]!)
        }
    }
}

/// 並列取得の結果を一覧の並びへ戻すための添字付きの箱。
/// タスクグループの外へ渡るので `MainActor` から切り離しておく。
private nonisolated struct IndexedTracks: Sendable {
    let index: Int
    let tracks: [MediaItem]
}
