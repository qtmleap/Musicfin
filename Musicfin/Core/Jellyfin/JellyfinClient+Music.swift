import Foundation
import os

// MARK: - 認証

nonisolated extension JellyfinClient {
    /// サーバー側のトークンを無効にする。端末から消すだけでは、漏れたトークンが使え続けてしまう。
    func logout() async throws {
        try await post("/Sessions/Logout")
    }
}

// MARK: - ライブラリ取得

nonisolated extension JellyfinClient {
    /// 一覧取得で共通して要求するフィールド。増やすとレスポンスが重くなるので最小限に。
    private static let listFields = "PrimaryImageAspectRatio,ParentId,Genres,ChildCount"

    private func itemsQuery(extra: [String: String?]) throws -> [String: String?] {
        guard let userID else { throw JellyfinError.missingCredentials }
        var query: [String: String?] = ["userId": userID, "fields": Self.listFields]
        for (key, value) in extra { query[key] = value }
        return query
    }

    /// 1 回の要求で受け取る件数。
    private static let pageSize = 200
    /// 件数の申告が壊れたサーバーに対して、際限なく要求し続けないための上限。
    static let maximumFetchAllItems = 10_000

    /// 続きを読む操作のない一覧を最後まで取得する。1 回の上限で切ると、残りの曲が黙って欠ける。
    ///
    /// プレイリストは同じ曲を何度も含められるので、重複は除かない。
    /// - Parameter limit: 呼び出し側が必要とする件数。既定では安全のための上限まで読む。
    private func fetchAll(
        _ path: String, query: [String: String?], pageSize: Int = pageSize, limit: Int = maximumFetchAllItems
    ) async throws -> QueryResult<MediaItem> {
        try await fetchAll(pageSize: pageSize, limit: limit) { startIndex, count in
            var query = query
            query["startIndex"] = String(startIndex)
            query["limit"] = String(count)
            return try await get(path, query: query)
        }
    }

    /// 1 ページの取り方を呼び出し側に任せる。ページ単位で公開した検索と、全件を読む検索で条件がずれないようにする。
    private func fetchAll(
        pageSize: Int = pageSize, limit: Int,
        page: (_ startIndex: Int, _ count: Int) async throws -> QueryResult<MediaItem>
    ) async throws -> QueryResult<MediaItem> {
        let limit = min(max(1, limit), Self.maximumFetchAllItems)
        let pageSize = max(1, pageSize)
        /// 合計の申告が無いか負なら、件数が足りて見えても全件とは言えない。
        func hasUnusableTotal(_ page: QueryResult<MediaItem>) -> Bool {
            page.totalRecordCount < 0 || (!page.isComplete && page.items.count >= page.totalRecordCount)
        }
        var result = try await page(0, min(pageSize, limit))
        let initialTotal = result.totalRecordCount
        var hasInvalidTotal = hasUnusableTotal(result)
        // 開始位置を無視して同じページを返すサーバーでは、件数だけ揃って残りの曲が欠ける。
        var isContiguous = result.startIndex == 0
        while isContiguous, result.items.count < min(result.totalRecordCount, limit) {
            try Task.checkCancellation()
            // 要求した件数より少なく返すサーバーでも飛ばさないよう、受け取った件数だけ進める。
            let offset = result.items.count
            let next = try await page(offset, min(pageSize, limit - offset))
            guard next.startIndex == offset else {
                // 別の位置の項目をつなぐと重複と欠けが混ざるので、このページは捨てて打ち切る。
                isContiguous = false
                Self.logger.error("Page starts at \(next.startIndex) instead of \(offset)")
                break
            }
            // 途中で合計が変わったなら、読んでいる間に中身が動いている。欠けや重複が無いとは言えない。
            if next.totalRecordCount != initialTotal || hasUnusableTotal(next) { hasInvalidTotal = true }
            guard !next.items.isEmpty else { break }
            result.items.append(contentsOf: next.items)
            result.totalRecordCount = next.totalRecordCount
        }
        // 要求した件数を守らないサーバーでも、呼び出し側が決めた量を超えて渡さない。
        result.items = Array(result.items.prefix(limit))
        let hitCap = result.items.count >= limit && result.totalRecordCount > result.items.count
        result.isComplete =
            isContiguous && !hitCap && !hasInvalidTotal && result.totalRecordCount >= 0
            && result.items.count >= result.totalRecordCount
        // 呼び出し側が選んだ件数で止めたのは意図どおりなので、欠けとして記録しない。
        if limit == Self.maximumFetchAllItems, result.totalRecordCount > limit {
            Self.logger.error("Truncated at \(Self.maximumFetchAllItems) of \(result.totalRecordCount) items")
        }
        return result
    }

    /// アルバム一覧。
    func fetchAlbums(
        startIndex: Int = 0,
        limit: Int = 100,
        sortBy: String = "SortName",
        sortOrder: String = "Ascending"
    ) async throws -> QueryResult<MediaItem> {
        try await get(
            "/Items",
            query: itemsQuery(extra: [
                "includeItemTypes": "MusicAlbum",
                "recursive": "true",
                "sortBy": sortBy,
                "sortOrder": sortOrder,
                "startIndex": String(startIndex),
                "limit": String(limit),
            ]))
    }

    /// アルバムアーティスト一覧。/Artists は userId を受け取る専用エンドポイント。
    func fetchAlbumArtists(startIndex: Int = 0, limit: Int = 200) async throws -> QueryResult<MediaItem> {
        try await get(
            "/Artists/AlbumArtists",
            query: itemsQuery(extra: [
                "sortBy": "SortName",
                "sortOrder": "Ascending",
                "startIndex": String(startIndex),
                "limit": String(limit),
            ]))
    }

    /// プレイリストの全件。
    /// - Parameter limit: 1 回の要求で受け取る件数。続きも読むので、結果の件数は制限しない。
    func fetchPlaylists(limit: Int = 200) async throws -> QueryResult<MediaItem> {
        try await fetchAll(
            "/Items",
            query: itemsQuery(extra: [
                "includeItemTypes": "Playlist",
                "recursive": "true",
                "sortBy": "SortName",
            ]), pageSize: limit)
    }

    /// アルバム内のトラック。ディスク番号 → トラック番号の順で並べる。
    func fetchTracks(inAlbum albumID: String) async throws -> QueryResult<MediaItem> {
        try await fetchAll(
            "/Items",
            query: itemsQuery(extra: [
                "parentId": albumID,
                "includeItemTypes": "Audio",
                "sortBy": "ParentIndexNumber,IndexNumber,SortName",
            ]))
    }

    /// プレイリスト内のトラック。並び順はプレイリストの定義に従う。
    func fetchTracks(inPlaylist playlistID: String) async throws -> QueryResult<MediaItem> {
        try await fetchAll("/Playlists/\(Self.pathSegment(playlistID))/Items", query: itemsQuery(extra: [:]))
    }

    func fetchAlbums(byArtist artistID: String) async throws -> QueryResult<MediaItem> {
        try await fetchAll(
            "/Items",
            query: itemsQuery(extra: [
                "albumArtistIds": artistID,
                "includeItemTypes": "MusicAlbum",
                "recursive": "true",
                "sortBy": "PremiereDate,ProductionYear,SortName",
                "sortOrder": "Descending",
            ]))
    }

    /// 音楽のジャンル一覧。全アルバムを読んで集計しなくても、サーバーの分類をそのまま受け取れる。
    func fetchMusicGenres() async throws -> [MediaItem] {
        let result: QueryResult<MediaItem> = try await get(
            "/MusicGenres", query: itemsQuery(extra: ["recursive": "true", "sortBy": "SortName"]))
        return result.items
    }

    /// 指定ジャンルのアルバム全件。
    func fetchAlbums(genreID: String) async throws -> [MediaItem] {
        try await fetchAlbumsPage(genreID: genreID).items
    }

    /// 上限で切れたかを呼び出し側が見分けられるよう、切る前の総数も返す。
    func fetchAlbumsPage(genreID: String) async throws -> QueryResult<MediaItem> {
        try await fetchAll(
            "/Items",
            query: itemsQuery(extra: [
                "includeItemTypes": "MusicAlbum",
                "genreIds": genreID,
                "recursive": "true",
                "sortBy": "SortName",
            ]))
    }

    /// アーティストの全曲。アルバムごとに問い合わせると、枚数分の要求が走ってしまう。
    func fetchArtistTracks(artistID: String) async throws -> [MediaItem] {
        try await fetchArtistTracksPage(artistID: artistID).items
    }

    /// 上限で切れたかを呼び出し側が見分けられるよう、切る前の総数も返す。
    func fetchArtistTracksPage(artistID: String) async throws -> QueryResult<MediaItem> {
        try await fetchAll(
            "/Items",
            query: itemsQuery(extra: [
                "includeItemTypes": "Audio",
                "artistIds": artistID,
                "recursive": "true",
                "sortBy": "Album,ParentIndexNumber,IndexNumber",
            ]))
    }

    /// ライブラリ全体から無作為に選んだ曲。取得済みの範囲で混ぜると、先頭のページの曲しか流れない。
    /// 並びは要求のたびに変わり、続きを読むと重複や欠けが出るので 1 回で受け取る。
    func fetchRandomTracks(limit: Int = 200, favoriteOnly: Bool = false) async throws -> [MediaItem] {
        try await fetchRandomTracksPage(limit: limit, favoriteOnly: favoriteOnly).items
    }

    /// 選ばれなかった曲があるかを呼び出し側が見分けられるよう、対象の総数も返す。
    func fetchRandomTracksPage(limit: Int, favoriteOnly: Bool) async throws -> QueryResult<MediaItem> {
        try await get(
            "/Items",
            query: itemsQuery(extra: [
                "includeItemTypes": "Audio",
                "recursive": "true",
                "sortBy": "Random",
                "filters": favoriteOnly ? "IsFavorite" : nil,
                "limit": String(limit),
            ]))
    }

    /// 指定した順に並べた曲。画面に読み込み済みの範囲だけを再生すると、続きの曲がキューから欠ける。
    /// - Parameters:
    ///   - sortBy: 並び。画面と違う順で受け取ると、上限で切れたときに見えている曲が欠ける。
    ///   - limit: キューに積む曲数の上限。既定では大きなライブラリの曲も落とさない。
    func fetchAllTracks(
        favoriteOnly: Bool = false, sortBy: String = "SortName", limit: Int = 10_000
    ) async throws -> [MediaItem] {
        try await fetchAllTracksPage(favoriteOnly: favoriteOnly, sortBy: sortBy, limit: limit).items
    }

    /// 上限で切れたかを呼び出し側が見分けられるよう、切る前の総数も返す。
    func fetchAllTracksPage(
        favoriteOnly: Bool, sortBy: String, limit: Int
    ) async throws -> QueryResult<MediaItem> {
        try await fetchAll(
            "/Items",
            query: itemsQuery(extra: [
                "includeItemTypes": "Audio",
                "recursive": "true",
                "sortBy": sortBy,
                "filters": favoriteOnly ? "IsFavorite" : nil,
            ]), limit: limit)
    }

    func fetchItem(id: String) async throws -> MediaItem {
        guard let userID else { throw JellyfinError.missingCredentials }
        return try await get("/Items/\(Self.pathSegment(id))", query: ["userId": userID, "fields": Self.listFields])
    }

    // MARK: 検索

    /// どの種別も同じ位置から読む検索。件数の合計は全種別の申告を足したもの。
    func search(
        term: String, startIndex: Int = 0, limitPerType: Int = 50
    ) async throws -> QueryResult<MediaItem> {
        let page = try await searchPage(
            term: term, cursor: SearchCursor(startIndex: startIndex), limitPerType: limitPerType)
        return QueryResult(items: page.items, totalRecordCount: page.cursor.totalRecordCount, startIndex: startIndex)
    }

    /// 種別を横断した検索。まとめて問い合わせると件数の枠を曲が使い切り、同じ語のアルバムなどが 1 件も残らない。
    /// - Parameters:
    ///   - cursor: 前のページが返した続きの位置。読み終えた種別には問い合わせない。
    ///   - limitPerType: 種別ごとの件数。
    func searchPage(
        term: String, cursor: SearchCursor = .initial, limitPerType: Int = 50
    ) async throws -> CrossTypeSearchPage {
        func page(_ type: ItemKind, _ position: SearchCursor.Position) async throws -> QueryResult<MediaItem>? {
            guard position.hasMore else { return nil }
            return try await searchPage(
                term: term, type: type.rawValue, startIndex: position.nextStartIndex, limit: limitPerType)
        }
        async let artists = page(.musicArtist, cursor.artists)
        async let albums = page(.musicAlbum, cursor.albums)
        async let playlists = page(.playlist, cursor.playlists)
        async let tracks = page(.audio, cursor.tracks)
        return try await CrossTypeSearchPage(
            after: cursor, artists: artists, albums: albums, playlists: playlists, tracks: tracks)
    }

    /// 1 種別の検索結果を 1 ページだけ取る。
    /// - Parameter sortBy: 省くとサーバーの関連度順になる。
    private func searchPage(
        term: String, type: String, favoriteOnly: Bool = false, sortBy: String? = nil, startIndex: Int, limit: Int
    ) async throws -> QueryResult<MediaItem> {
        try await get(
            "/Items",
            query: itemsQuery(extra: [
                "searchTerm": term,
                "includeItemTypes": type,
                "recursive": "true",
                "sortBy": sortBy,
                "filters": favoriteOnly ? "IsFavorite" : nil,
                "startIndex": String(startIndex),
                "limit": String(limit),
            ]))
    }

    /// アルバムだけを対象にした検索。取得済みの一覧を絞り込むと、まだ読んでいないアルバムが見つからない。
    func searchAlbums(query: String, limit: Int = 200) async throws -> [MediaItem] {
        try await fetchAll(limit: limit) { startIndex, count in
            try await searchAlbumsPage(query: query, startIndex: startIndex, limit: count)
        }.items
    }

    /// 続きを読めるよう、件数の合計も返すアルバムの検索。
    func searchAlbumsPage(
        query: String, startIndex: Int = 0, limit: Int = 200
    ) async throws -> QueryResult<MediaItem> {
        try await searchPage(
            term: query, type: "MusicAlbum", sortBy: "SortName", startIndex: startIndex, limit: limit)
    }

    /// 曲だけを対象にした検索。取得済みの一覧を絞り込むと、まだ読んでいない曲が見つからない。
    func searchTracks(query: String, favoriteOnly: Bool = false, limit: Int = 200) async throws -> [MediaItem] {
        try await searchTracksPage(query: query, favoriteOnly: favoriteOnly, limit: limit).items
    }

    /// 続きを読めるよう、件数の合計も返す曲の検索。
    func searchTracksPage(
        query: String, favoriteOnly: Bool = false, startIndex: Int = 0, limit: Int = 200
    ) async throws -> QueryResult<MediaItem> {
        try await searchPage(
            term: query, type: "Audio", favoriteOnly: favoriteOnly, startIndex: startIndex, limit: limit)
    }

    /// 指定トラックを起点にした自動生成プレイリスト。
    func fetchInstantMix(from itemID: String, limit: Int = 100) async throws -> [MediaItem] {
        guard let userID else { throw JellyfinError.missingCredentials }
        let result: QueryResult<MediaItem> = try await get(
            "/Items/\(Self.pathSegment(itemID))/InstantMix",
            query: [
                "userId": userID,
                "fields": Self.listFields,
                "limit": String(limit),
            ])
        return result.items
    }

    // MARK: 歌詞

    /// 時間同期歌詞。サーバーに歌詞が無い場合は 404 になるので nil を返す。
    /// - Parameter allowsCellular: 曲に添えて保存するときは、曲と同じ回線の設定を渡す。
    func fetchLyrics(itemID: String, allowsCellular: Bool = true) async throws -> [LyricLine]? {
        do {
            let response: LyricResponse = try await get(
                "/Audio/\(Self.pathSegment(itemID))/Lyrics", allowsCellular: allowsCellular)
            return response.lyrics
        } catch let JellyfinError.http(status, _) where status == 404 {
            return nil
        }
    }

    // MARK: お気に入り

    func setFavorite(_ isFavorite: Bool, itemID: String) async throws {
        guard let userID else { throw JellyfinError.missingCredentials }
        let path = try "/UserFavoriteItems/\(Self.pathSegment(itemID))"
        if isFavorite {
            try await post(path, query: ["userId": userID])
        } else {
            try await delete(path, query: ["userId": userID])
        }
    }
}

// MARK: - 再生状況の報告

nonisolated extension JellyfinClient: PlaybackReportingClient {
    func reportPlaybackStart(_ body: PlaybackProgressBody) async throws {
        try await postReport("/Sessions/Playing", body: body)
    }

    func reportPlaybackProgress(_ body: PlaybackProgressBody) async throws {
        try await postReport("/Sessions/Playing/Progress", body: body)
    }

    func reportPlaybackStopped(_ body: PlaybackStoppedBody) async throws {
        try await postReport("/Sessions/Playing/Stopped", body: body)
    }
}
