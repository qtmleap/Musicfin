import Foundation

nonisolated enum LibraryFeed: CaseIterable, Hashable, Sendable {
    case recentlyAdded, frequentlyPlayed, favoriteTracks, recentlyPlayedAlbums, recentlyPlayedTracks, tracks

    var pageSize: Int { self == .tracks ? 100 : 20 }

    func query(userID: String, startIndex: Int) -> [String: String?] {
        let audio = self == .favoriteTracks || self == .recentlyPlayedTracks || self == .tracks
        let history = self == .recentlyPlayedAlbums || self == .recentlyPlayedTracks
        return [
            "userId": userID,
            "includeItemTypes": audio ? "Audio" : "MusicAlbum",
            "recursive": "true",
            "fields": "PrimaryImageAspectRatio,ParentId,Genres,ChildCount",
            "enableUserData": "true",
            "enableTotalRecordCount": "true",
            "startIndex": String(startIndex),
            "limit": String(pageSize),
            "sortBy": sortBy,
            "sortOrder": history || self == .recentlyAdded || self == .frequentlyPlayed ? "Descending" : "Ascending",
            "filters": self == .favoriteTracks ? "IsFavorite" : history || self == .frequentlyPlayed ? "IsPlayed" : nil,
        ]
    }

    /// 曲一覧の任意の位置から任意の件数を読む。索引で飛んだ先も、続きを読む一覧と同じ条件・同じ並びでないと位置がずれる。
    static func tracksQuery(
        userID: String, startIndex: Int, limit: Int = LibraryFeed.tracks.pageSize
    ) -> [String: String?] {
        var query = LibraryFeed.tracks.query(userID: userID, startIndex: startIndex)
        query["limit"] = String(limit)
        return query
    }

    private var sortBy: String {
        switch self {
        case .recentlyPlayedAlbums, .recentlyPlayedTracks: "DatePlayed"
        case .recentlyAdded: "DateCreated"
        case .frequentlyPlayed: "PlayCount"
        case .favoriteTracks: "SortName"
        // 曲の SortName は「ディスク番号 - トラック番号 - 曲名」なので、そのままでは番号順に届き、
        // 読み込んだ範囲の頭文字がばらばらになる。画面と同じ曲名順で受け取る。
        case .tracks: "Name,SortName"
        }
    }
}
