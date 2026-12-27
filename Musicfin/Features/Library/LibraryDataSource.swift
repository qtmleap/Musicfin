import Foundation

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
    /// 上限で切れたかを呼び出し側が見分けられるよう、切る前の件数も返す。
    func fetchAllTracksPage(favoriteOnly: Bool, sortBy: String, limit: Int) async throws -> QueryResult<MediaItem>
    func fetchRandomTracksPage(limit: Int, favoriteOnly: Bool) async throws -> QueryResult<MediaItem>

    // MARK: プレイリストの編集

    func createPlaylist(name: String, itemIDs: [String]) async throws -> String
    func addItems(_ itemIDs: [String], toPlaylist playlistID: String) async throws
    func removePlaylistItems(entryIDs: [String], fromPlaylist playlistID: String) async throws
    func movePlaylistItem(playlistID: String, entryID: String, to newIndex: Int) async throws
    func renamePlaylist(playlistID: String, name: String) async throws
    func deletePlaylist(playlistID: String) async throws
}

// 空の結果を既定にすると取り違えが「該当なし」に化けるので、未実装は失敗にする。
nonisolated extension LibraryDataSource {
    func searchAlbums(query: String, limit: Int) async throws -> [MediaItem] { throw LibraryRequestUnsupported() }
    func fetchAllTracksPage(favoriteOnly: Bool, sortBy: String, limit: Int) async throws -> QueryResult<MediaItem> {
        throw LibraryRequestUnsupported()
    }
    func fetchRandomTracksPage(limit: Int, favoriteOnly: Bool) async throws -> QueryResult<MediaItem> {
        throw LibraryRequestUnsupported()
    }

    func createPlaylist(name: String, itemIDs: [String]) async throws -> String { throw LibraryRequestUnsupported() }
    func addItems(_ itemIDs: [String], toPlaylist playlistID: String) async throws { throw LibraryRequestUnsupported() }
    func removePlaylistItems(entryIDs: [String], fromPlaylist playlistID: String) async throws {
        throw LibraryRequestUnsupported()
    }
    func movePlaylistItem(playlistID: String, entryID: String, to newIndex: Int) async throws {
        throw LibraryRequestUnsupported()
    }
    func renamePlaylist(playlistID: String, name: String) async throws { throw LibraryRequestUnsupported() }
    func deletePlaylist(playlistID: String) async throws { throw LibraryRequestUnsupported() }
}

/// まとめて再生する曲が上限で切れたこと。残りの曲が黙って欠けないよう、画面へ伝えるために持つ。
nonisolated struct TrackTruncation: Equatable, Sendable {
    enum Kind: Hashable, Sendable { case sequential, shuffled }

    let kind: Kind
    let playableCount: Int
    let totalCount: Int

    /// 上限に届いていないのに申告より少ないのは、サーバーの件数のずれで、こちらが切ったのではない。
    init?(kind: Kind, page: QueryResult<MediaItem>, limit: Int) {
        guard page.items.count >= limit, page.totalRecordCount > page.items.count else { return nil }
        self.kind = kind
        playableCount = page.items.count
        totalCount = page.totalRecordCount
    }

    var message: String {
        switch kind {
        case .sequential: String(localized: "曲数が多いため、先頭の\(playableCount)曲だけを再生します。")
        case .shuffled: String(localized: "曲数が多いため、ランダムに選んだ\(playableCount)曲を再生します。")
        }
    }
}
