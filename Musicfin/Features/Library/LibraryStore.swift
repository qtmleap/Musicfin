import Foundation
import Observation
import os

/// ライブラリが必要とする取得と更新。通信層を差し替えて、応答の遅れや失敗を単体で再現できるようにする。
nonisolated protocol LibraryDataSource: LibraryBrowsing {
    var userID: String? { get }
    func fetchFeed(_ feed: LibraryFeed, userID: String, startIndex: Int) async throws -> QueryResult<MediaItem>
    func fetchAlbumArtists(startIndex: Int, limit: Int) async throws -> QueryResult<MediaItem>
    func fetchPlaylists(limit: Int) async throws -> QueryResult<MediaItem>
    func fetchTracks(inAlbum albumID: String) async throws -> QueryResult<MediaItem>
    func fetchTracks(inPlaylist playlistID: String) async throws -> QueryResult<MediaItem>
    func fetchAlbums(byArtist artistID: String) async throws -> QueryResult<MediaItem>
    func setFavorite(_ isFavorite: Bool, itemID: String) async throws
    func searchAlbums(query: String, limit: Int) async throws -> [MediaItem]
    func fetchAllTracks(favoriteOnly: Bool, sortBy: String, limit: Int) async throws -> [MediaItem]
}

// 空の結果を既定にすると取り違えが「該当なし」に化けるので、未実装は失敗にする。
nonisolated extension LibraryDataSource {
    func searchAlbums(query: String, limit: Int) async throws -> [MediaItem] { throw LibraryRequestUnsupported() }
    func fetchAllTracks(favoriteOnly: Bool, sortBy: String, limit: Int) async throws -> [MediaItem] {
        throw LibraryRequestUnsupported()
    }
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
    /// 空の一覧と取得の失敗を画面で区別するための値。
    private(set) var artistsLoadError: String?
    private(set) var playlistsLoadError: String?
    /// 失敗すると表示は黙って元へ戻るので、理由を画面で知らせるための値。閉じるときは nil を入れる。
    var favoriteErrorMessage: String?

    /// アルバム詳細のトラック一覧。アルバム ID をキーにキャッシュする。
    private(set) var tracksByContainer: [String: [MediaItem]] = [:]

    /// この起動中に切り替えたお気に入りの今の値。画面が持つ曲の写しは古くなるので、表示はこちらを優先する。
    private var favoriteOverrides: [String: Bool] = [:]
    @ObservationIgnored private var favoriteMutations: [String: FavoriteMutation] = [:]
    /// 切り替えが確定した順番。取得を始めた時点の値と比べ、確定前に作られた応答を見分ける。
    @ObservationIgnored private var favoriteClock = 0
    @ObservationIgnored private var favoriteSettledAt: [String: Int] = [:]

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
        artistsLoadError = nil
        playlistsLoadError = nil
        favoriteErrorMessage = nil
        tracksByContainer = [:]
        favoriteOverrides = [:]
        favoriteMutations = [:]
        favoriteSettledAt = [:]
    }

    // MARK: - ホーム

    func page(for feed: LibraryFeed) -> MediaPageCollection { pages[feed]! }

    func loadFeed(_ feed: LibraryFeed, force: Bool = false) async {
        guard let dataSource, let userID = dataSource.userID else { return }
        let page = page(for: feed)
        let currentGeneration = generation
        let fetch: (Int) async throws -> QueryResult<MediaItem> = { offset in
            let clock = self.favoriteClock
            var result = try await dataSource.fetchFeed(feed, userID: userID, startIndex: offset)
            guard self.generation == currentGeneration else { return result }
            result.items = self.reconcileFavorites(result.items, requestedAt: clock)
            return result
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
        artistsLoadError = nil
        do {
            var loaded: [MediaItem] = []
            var total = 1
            while loaded.count < total {
                let clock = favoriteClock
                let page = try await dataSource.fetchAlbumArtists(startIndex: loaded.count, limit: 200)
                // 前のアカウントの続きは読みに行かず、結果も混ぜない。
                guard generation == currentGeneration else { return }
                loaded.append(contentsOf: reconcileFavorites(page.items, requestedAt: clock))
                total = page.totalRecordCount
                if page.items.isEmpty { break }
            }
            artists = loaded
        } catch {
            logger.error("アーティストの取得に失敗: \(error.localizedDescription, privacy: .public)")
            // 画面を離れた取消や、前のアカウントの失敗は案内しない。
            guard generation == currentGeneration, !Task.isCancelled else { return }
            artistsLoadError = error.localizedDescription
        }
    }

    func loadPlaylists(force: Bool = false) async {
        guard let dataSource, force || playlists.isEmpty else { return }
        let currentGeneration = generation
        let clock = favoriteClock
        playlistsLoadError = nil
        do {
            let items = try await dataSource.fetchPlaylists(limit: 200).items
            guard generation == currentGeneration else { return }
            playlists = reconcileFavorites(items, requestedAt: clock)
        } catch {
            logger.error("プレイリストの取得に失敗: \(error.localizedDescription, privacy: .public)")
            guard generation == currentGeneration, !Task.isCancelled else { return }
            playlistsLoadError = error.localizedDescription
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
        do {
            return try await fetchTracks(for: container, expectedGeneration: expectedGeneration)
        } catch {
            logger.error("トラックの取得に失敗: \(error.localizedDescription, privacy: .public)")
            // まとめて集めると欠けに気付けないので理由を知らせる。取消と前のアカウントの失敗は出さない。
            if generation == expectedGeneration, !(error is CancellationError) {
                favoriteErrorMessage = error.localizedDescription
            }
            return []
        }
    }

    /// 失敗を画面で案内できる版。`tracks(for:)` は失敗を空として扱う呼び出し元のために残す。
    func fetchTracks(for container: MediaItem) async throws -> [MediaItem] {
        try await fetchTracks(for: container, expectedGeneration: generation)
    }

    private func fetchTracks(for container: MediaItem, expectedGeneration: Int) async throws -> [MediaItem] {
        guard generation == expectedGeneration else { return [] }
        if let cached = tracksByContainer[container.id] { return cached }
        guard let dataSource else { return [] }
        let clock = favoriteClock
        let result =
            container.type == .playlist
            ? try await dataSource.fetchTracks(inPlaylist: container.id)
            : try await dataSource.fetchTracks(inAlbum: container.id)
        // 前のアカウントの曲はキャッシュにも呼び出し元にも渡さない。
        guard generation == expectedGeneration else { return [] }
        // プレイリストは取得順がそのまま並び順なので触らない（仕様 8 章）。
        let received = reconcileFavorites(result.items, requestedAt: clock)
        let items = container.type == .playlist ? received : sortedAlbumTracks(received)
        tracksByContainer[container.id] = items
        return items
    }

    /// アルバムの収録曲を並べ直す。番号の欠けは並びの崩れとして現れるので記録しておく。
    func sortedAlbumTracks(_ items: [MediaItem]) -> [MediaItem] {
        let missing = items.count { $0.indexNumber == nil }
        if missing > 0 {
            logger.debug("アルバムのトラック番号が未設定: \(missing, privacy: .public)/\(items.count, privacy: .public) 曲")
        }
        return items.inAlbumOrder()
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
        (try? await fetchForCurrentAccount { try await $0.fetchAlbums(byArtist: artist.id).items }) ?? []
    }

    /// ストアに溜めない都度の取得。アカウントが替わった後の応答は、空の結果と取り違えないよう取消にする。
    func fetchForCurrentAccount(
        _ request: (any LibraryDataSource) async throws -> [MediaItem]
    ) async throws -> [MediaItem] {
        guard let dataSource else { return [] }
        let currentGeneration = generation
        let clock = favoriteClock
        let items = try await request(dataSource)
        guard generation == currentGeneration else { throw CancellationError() }
        return reconcileFavorites(items, requestedAt: clock)
    }

    // MARK: - お気に入り

    /// 今のお気に入りの状態。画面が保持している写しではなく、切り替え後の値を返す。
    func isFavorite(for item: MediaItem) -> Bool {
        favoriteOverrides[item.id] ?? item.isFavorite
    }

    /// 楽観的に UI を更新してからサーバーに送る。失敗したら最後に確定した値へ戻す。
    /// 同じ項目の連打は押した順に 1 件ずつ送る。並べて送るとサーバーに届く順が入れ替わり、最後の操作が残らない。
    func toggleFavorite(_ item: MediaItem) async {
        guard let dataSource else { return }
        let currentGeneration = generation
        let itemID = item.id
        // 呼び出し元の写しは前の操作を知らないことがあるので、今の状態から反転させる。
        let current = isFavorite(for: item)
        let newValue = !current
        favoriteErrorMessage = nil
        let previous = favoriteMutations[itemID]
        if previous == nil { page(for: .favoriteTracks).membershipChangeBegan() }
        applyFavorite(newValue, to: itemID)
        let request = Task {
            await previous?.request.value
            // 待つ間にアカウントが替わったら、前の一覧の ID を送らず、新しい一覧にも書き戻さない。
            guard generation == currentGeneration else { return }
            var failure: String?
            do {
                try await dataSource.setFavorite(newValue, itemID: itemID)
            } catch {
                failure = error.localizedDescription
                logger.error("お気に入りの更新に失敗: \(error.localizedDescription, privacy: .public)")
            }
            guard generation == currentGeneration else { return }
            if let failure { favoriteErrorMessage = failure }
            settleFavorite(failure == nil ? newValue : nil, item: item)
        }
        favoriteMutations[itemID] = FavoriteMutation(
            original: previous?.original ?? current, confirmed: previous?.confirmed ?? current,
            remaining: (previous?.remaining ?? 0) + 1, request: request)
        await request.value
    }

    /// 1 件の送信結果を取り込む。`confirmed` はサーバーが受け付けた値で、失敗なら nil。
    private func settleFavorite(_ confirmed: Bool?, item: MediaItem) {
        let itemID = item.id
        guard var mutation = favoriteMutations[itemID] else { return }
        if let confirmed { mutation.confirmed = confirmed }
        mutation.remaining -= 1
        guard mutation.remaining == 0 else {
            // 後に押した操作が残っている間は、表示をその操作の値のままにする。
            favoriteMutations[itemID] = mutation
            return
        }
        favoriteMutations[itemID] = nil
        favoriteClock += 1
        favoriteSettledAt[itemID] = favoriteClock
        page(for: .favoriteTracks).membershipChangeSettled(isMember: mutation.confirmed)
        if favoriteOverrides[itemID] != mutation.confirmed { applyFavorite(mutation.confirmed, to: itemID) }
        // 新しく登録した曲は取得済みの一覧に無いので手元で足す。元から登録済みの曲は、続きを読めば届く。
        if mutation.confirmed, !mutation.original, item.type == .audio {
            page(for: .favoriteTracks).insertMember(item.settingFavorite(true))
        }
    }

    /// 届いた一覧と手元の切り替えを突き合わせる。確定前に作られた応答は手元の値で直し、
    /// 確定後に取得した応答は他の端末での変更を含むので、そちらへ手元を合わせる。
    private func reconcileFavorites(_ items: [MediaItem], requestedAt clock: Int) -> [MediaItem] {
        guard !favoriteOverrides.isEmpty else { return items }
        return items.map { item in
            guard let local = favoriteOverrides[item.id] else { return item }
            let isStale = favoriteMutations[item.id] != nil || favoriteSettledAt[item.id, default: 0] > clock
            if !isStale, let remote = item.userData?.isFavorite {
                if remote != local { applyFavorite(remote, to: item.id) }
                return item
            }
            return item.settingFavorite(local)
        }
    }

    private func applyFavorite(_ value: Bool, to itemID: String) {
        // プレイリストには同じ曲が複数回入るので、最初の 1 件で止めない。
        func update(_ items: inout [MediaItem]) {
            for index in items.indices where items[index].id == itemID {
                items[index] = items[index].settingFavorite(value)
            }
        }
        favoriteOverrides[itemID] = value
        for page in pages.values { page.updateFavorite(value, itemID: itemID) }
        // 含まない一覧へは書き込まず、関係のない画面まで描き直させない。
        for (key, items) in tracksByContainer where items.contains(where: { $0.id == itemID }) {
            update(&tracksByContainer[key]!)
        }
        if artists.contains(where: { $0.id == itemID }) { update(&artists) }
        if playlists.contains(where: { $0.id == itemID }) { update(&playlists) }
        if let album = lastPlayedAlbum, album.id == itemID { lastPlayedAlbum = album.settingFavorite(value) }
    }
}

/// 送信中のお気に入り。連打の途中で失敗しても、新しい操作を巻き戻さないために持つ。
private struct FavoriteMutation {
    /// 連打を始める前の値。ここから増えた曲だけを一覧へ足す。
    let original: Bool
    /// サーバーが最後に受け付けた値。すべて送り終えた時点の表示はこれに揃える。
    var confirmed: Bool
    var remaining: Int
    /// 最後に積んだ送信。次の操作はこれが終わるのを待つ。
    var request: Task<Void, Never>
}
