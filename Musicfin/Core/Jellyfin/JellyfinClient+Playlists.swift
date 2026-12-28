import Foundation

private nonisolated struct CreatePlaylistBody: Encodable, Sendable {
    var name: String
    var ids: [String]
    var userId: String
    var mediaType = "Audio"
    /// 既定ではサーバーの他の利用者にも見えてしまうので、明示して閉じる。
    var isPublic = false
}

private nonisolated struct CreatedPlaylist: Decodable, Sendable {
    var id: String
}

private nonisolated struct RenamePlaylistBody: Encodable, Sendable {
    var name: String
}

// MARK: - プレイリストの編集

nonisolated extension JellyfinClient {
    /// 1 回で送る ID の数。クエリに並べるので、多すぎると URL の長さの上限に当たる。
    private static let playlistBatchSize = 50

    /// 作成したプレイリストの ID を返す。
    func createPlaylist(name: String, itemIDs: [String]) async throws -> String {
        guard let userID else { throw JellyfinError.missingCredentials }
        let created: CreatedPlaylist = try await post(
            "/Playlists", body: CreatePlaylistBody(name: name, ids: itemIDs, userId: userID))
        return created.id
    }

    /// 渡した順のまま末尾に足す。並行に送ると順番が入れ替わるので、前の束を待つ。
    func addItems(_ itemIDs: [String], toPlaylist playlistID: String) async throws {
        guard let userID else { throw JellyfinError.missingCredentials }
        let path = try "/Playlists/\(Self.pathSegment(playlistID))/Items"
        for batch in Self.batches(of: itemIDs) {
            try Task.checkCancellation()
            try await post(path, query: ["ids": batch.joined(separator: ","), "userId": userID])
        }
    }

    /// - Parameter entryIDs: `MediaItem.playlistItemId`。曲の ID を渡しても何も消えない。
    func removePlaylistItems(entryIDs: [String], fromPlaylist playlistID: String) async throws {
        let path = try "/Playlists/\(Self.pathSegment(playlistID))/Items"
        for batch in Self.batches(of: entryIDs) {
            try Task.checkCancellation()
            try await delete(path, query: ["entryIds": batch.joined(separator: ",")])
        }
    }

    /// - Parameter newIndex: 動かす項目を抜いた後の並びでの位置。
    func movePlaylistItem(playlistID: String, entryID: String, to newIndex: Int) async throws {
        try await post(
            "/Playlists/\(Self.pathSegment(playlistID))/Items/\(Self.pathSegment(entryID))/Move/\(newIndex)")
    }

    func renamePlaylist(playlistID: String, name: String) async throws {
        // 応答に本文がなく、本文を読まない POST はこの経路だけなので、再生の報告ではないがここを通す。
        try await postReport("/Playlists/\(Self.pathSegment(playlistID))", body: RenamePlaylistBody(name: name))
    }

    func deletePlaylist(playlistID: String) async throws {
        // サーバーは削除の権限が無いだけでも 401 を返す。失効とみなすとログイン画面へ戻されてしまうので、
        // ここでは権限不足として扱う。本当の失効なら、続けて送る一覧の取り直しが 401 になって伝わる。
        var client = self
        client.onUnauthorized = nil
        do {
            try await client.delete("/Items/\(Self.pathSegment(playlistID))")
        } catch JellyfinError.unauthorized {
            throw JellyfinError.forbidden
        }
    }

    private static func batches(of ids: [String]) -> [[String]] {
        stride(from: 0, to: ids.count, by: playlistBatchSize).map {
            Array(ids[$0..<min($0 + playlistBatchSize, ids.count)])
        }
    }
}
