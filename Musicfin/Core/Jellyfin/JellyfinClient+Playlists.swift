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

// MARK: - まとめて足す途中の失敗

/// 束に分けて足す途中で失敗したこと。どこまで届いたかを持ち、再試行で同じ曲を二重に足さないようにする。
nonisolated struct PlaylistBatchAddError: LocalizedError, Sendable {
    let playlistID: String
    let addedItemIDs: [String]
    /// タイムアウトや 5xx などで、サーバー側への反映結果が確定できなかったバッチの曲 ID。
    let uncertainItemIDs: [String]
    /// 未送信、またはサーバーから明確に HTTP エラーで拒否された曲 ID。
    let failedItemIDs: [String]
    let underlying: any Error
    /// 最初の束を送る直前の並び。通信層は知らないので、確かめた呼び出し側が添える。確かめられなければ nil。
    var baselineTrackIDs: [String]?

    var addedCount: Int { addedItemIDs.count }
    var remainingCount: Int { uncertainItemIDs.count + failedItemIDs.count }
    var isPartial: Bool { !addedItemIDs.isEmpty && remainingCount > 0 }
    var hasUncertainItems: Bool { !uncertainItemIDs.isEmpty }

    var errorDescription: String? {
        if isPartial {
            return String(localized: "\(addedCount)曲を追加しましたが、残りの\(remainingCount)曲の追加に失敗しました。")
        }
        if hasUncertainItems {
            return String(localized: "追加結果を確認できませんでした。残りを再試行すると重複を避けて確認します。")
        }
        return underlying.localizedDescription
    }
}

/// 届いたか分からない束を、サーバーの最新の並びと照合する。
nonisolated enum PlaylistBatchAddReconciler {
    enum Outcome: Equatable, Sendable {
        /// 届いていないと確かめられた曲（断られた曲と未送信の曲だけ）。空なら、すべて届いている。
        case resend([String])
        /// 届いたかを決められない。推測で送ると重複し、成功とみなすと欠けるので、どちらもしない。
        case unresolved
    }

    /// 曲の ID だけでは、前からあった曲・今足した曲・他の端末が足した曲を区別できない。
    /// 追加は必ず末尾に入るので、送る直前の並びがそのまま残っているときに限り、その続きだけで判断する。
    /// - Parameters:
    ///   - baselineTrackIDs: 最初の束を送る直前の並び。確かめられなかったら nil。
    ///   - addedItemIDs: その並びの後に、届いたと確かめられている曲。
    static func reconcile(
        baselineTrackIDs: [String]?,
        addedItemIDs: [String],
        uncertainItemIDs: [String],
        failedItemIDs: [String],
        currentSnapshotIDs: [String]
    ) -> Outcome {
        // 明確に断られた曲と未送信の曲は、並びを見なくても届いていないと分かる。
        guard !uncertainItemIDs.isEmpty else { return .resend(failedItemIDs) }
        guard let baselineTrackIDs else { return .unresolved }
        let expected = baselineTrackIDs + addedItemIDs
        guard currentSnapshotIDs.starts(with: expected) else { return .unresolved }
        let tail = currentSnapshotIDs.dropFirst(expected.count)
        // 並びが変わっていなくても、届いていない証拠にはならない。応答を諦めた要求の取り込みが遅れて済むことがあり、
        // 追加には重複を防ぐ鍵が無いので、送り直すと両方が入る。
        guard !tail.isEmpty else { return .unresolved }
        // 束の後ろに他の端末の追加が続いていても、束そのものは届いている。
        return tail.starts(with: uncertainItemIDs) ? .resend(failedItemIDs) : .unresolved
    }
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
    ///
    /// 1 件も届いていないと分かる失敗は、そのままのエラーで返す。届いた分や届いたか分からない分があるときは
    /// `PlaylistBatchAddError` で返す。
    func addItems(_ itemIDs: [String], toPlaylist playlistID: String) async throws {
        guard let userID else { throw JellyfinError.missingCredentials }
        let path = try "/Playlists/\(Self.pathSegment(playlistID))/Items"
        let batches = Self.batches(of: itemIDs)
        var added: [String] = []
        for (index, batch) in batches.enumerated() {
            try Task.checkCancellation()
            do {
                try await post(path, query: ["ids": batch.joined(separator: ","), "userId": userID])
            } catch let error as CancellationError {
                throw error
            } catch let error where Self.mayHaveCommitted(despite: error) {
                // 応答だけが失われ、サーバーには届いていることがある。先頭の束でも確かめずに送り直させない。
                throw PlaylistBatchAddError(
                    playlistID: playlistID, addedItemIDs: added, uncertainItemIDs: batch,
                    failedItemIDs: batches[(index + 1)...].flatMap(\.self), underlying: error)
            } catch {
                guard !added.isEmpty else { throw error }
                throw PlaylistBatchAddError(
                    playlistID: playlistID, addedItemIDs: added, uncertainItemIDs: [],
                    failedItemIDs: batches[index...].flatMap(\.self), underlying: error)
            }
            added += batch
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

    /// 失敗に見えても、サーバーが取り込んだ後かもしれないか。
    ///
    /// 中継サーバーの時間切れや、書き込んだ後の処理の失敗も 5xx になる。408 以外の 4xx は処理の前に断られている。
    private static func mayHaveCommitted(despite error: any Error) -> Bool {
        switch error {
        case JellyfinError.transport: true
        case JellyfinError.http(let status, _): status == 408 || (500...599).contains(status)
        default: false
        }
    }

    private static func batches(of ids: [String]) -> [[String]] {
        stride(from: 0, to: ids.count, by: playlistBatchSize).map {
            Array(ids[$0..<min($0 + playlistBatchSize, ids.count)])
        }
    }
}
