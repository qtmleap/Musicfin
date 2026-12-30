import Foundation

// 通信層への依存をこのファイルに閉じ込め、`LibraryStore` 本体を `JellyfinClient` 無しで検証できるようにする。
nonisolated extension JellyfinClient: LibraryDataSource {
    func fetchFeed(_ feed: LibraryFeed, userID: String, startIndex: Int) async throws -> QueryResult<MediaItem> {
        try await get("/Items", query: feed.query(userID: userID, startIndex: startIndex))
    }

    func fetchTracksPage(startIndex: Int, limit: Int) async throws -> QueryResult<MediaItem> {
        guard let userID else { throw JellyfinError.missingCredentials }
        return try await get(
            "/Items", query: LibraryFeed.tracksQuery(userID: userID, startIndex: startIndex, limit: limit))
    }
}

// MARK: - 都度の取得

extension LibraryStore {
    func fetchMusicGenres() async throws -> [MediaItem] {
        try await fetchForCurrentAccount { try await $0.fetchMusicGenres() }
    }

    func fetchAlbums(genreID: String) async throws -> [MediaItem] {
        try await fetchForCurrentAccount { try await $0.fetchAlbums(genreID: genreID) }
    }

    /// `albums(byArtist:)` と違い失敗を返すので、画面が再試行を出せる。
    func fetchAlbums(byArtist artist: MediaItem) async throws -> [MediaItem] {
        try await fetchForCurrentAccount { try await $0.fetchAlbums(byArtist: artist.id).items }
    }

    func fetchArtistTracks(artistID: String) async throws -> [MediaItem] {
        try await fetchForCurrentAccount { try await $0.fetchArtistTracks(artistID: artistID) }
    }

    func fetchRandomTracks(limit: Int = 200, favoriteOnly: Bool = false) async throws -> [MediaItem] {
        let page = try await fetchPageForCurrentAccount {
            try await $0.fetchRandomTracksPage(limit: limit, favoriteOnly: favoriteOnly)
        }
        noteTruncation(TrackTruncation(kind: .shuffled, page: page, limit: limit))
        return page.items
    }

    func searchTracks(query: String, favoriteOnly: Bool = false, limit: Int = 200) async throws -> [MediaItem] {
        try await fetchForCurrentAccount {
            try await $0.searchTracks(query: query, favoriteOnly: favoriteOnly, limit: limit)
        }
    }

    func searchAlbums(query: String, limit: Int = 200) async throws -> [MediaItem] {
        try await fetchForCurrentAccount { try await $0.searchAlbums(query: query, limit: limit) }
    }

    func fetchAllTracks(
        favoriteOnly: Bool = false, sortBy: String = "SortName", limit: Int = 10_000
    ) async throws -> [MediaItem] {
        let page = try await fetchPageForCurrentAccount {
            try await $0.fetchAllTracksPage(favoriteOnly: favoriteOnly, sortBy: sortBy, limit: limit)
        }
        noteTruncation(TrackTruncation(kind: .sequential, page: page, limit: limit))
        return page.items
    }

    /// 案内は失敗の知らせと同じ浮き表示に載せる。どの画面から再生しても、呼び出し側の対応なしで伝わる。
    private func noteTruncation(_ truncation: TrackTruncation?) {
        lastTruncation = truncation
        guard let truncation, notifiedTruncations.insert(truncation.kind).inserted else { return }
        favoriteErrorMessage = truncation.message
    }

    func searchTracksPage(
        query: String, favoriteOnly: Bool = false, startIndex: Int = 0, limit: Int = 200
    ) async throws -> QueryResult<MediaItem> {
        try await fetchPageForCurrentAccount {
            try await $0.searchTracksPage(
                query: query, favoriteOnly: favoriteOnly, startIndex: startIndex, limit: limit)
        }
    }

    func searchAlbumsPage(query: String, startIndex: Int = 0, limit: Int = 200) async throws -> QueryResult<MediaItem> {
        try await fetchPageForCurrentAccount {
            try await $0.searchAlbumsPage(query: query, startIndex: startIndex, limit: limit)
        }
    }

    /// 曲一覧の続きとは別に、索引で選んだ位置だけを読む。
    func fetchTracksPage(startIndex: Int, limit: Int) async throws -> QueryResult<MediaItem> {
        try await fetchPageForCurrentAccount { try await $0.fetchTracksPage(startIndex: startIndex, limit: limit) }
    }

    /// 件数の合計を残したまま、`fetchForCurrentAccount` の世代確認とお気に入りの突き合わせを通す。
    private func fetchPageForCurrentAccount(
        _ request: (any LibraryDataSource) async throws -> QueryResult<MediaItem>
    ) async throws -> QueryResult<MediaItem> {
        var received: QueryResult<MediaItem>?
        let items = try await fetchForCurrentAccount {
            let result = try await request($0)
            received = result
            return result.items
        }
        // 接続先が無いと問い合わせ自体が走らない。空の結果を返すと「該当なし」に化けるので取消にする。
        guard var page = received else { throw CancellationError() }
        page.items = items
        return page
    }
}

extension LibraryStore {
    func configure(client: JellyfinClient?) {
        configure(
            dataSource: client,
            accountKey: client.map {
                LibraryAccountKey(
                    serverURL: $0.serverURL, deviceID: $0.deviceID, userID: $0.userID, accessToken: $0.accessToken)
            })
    }
}
