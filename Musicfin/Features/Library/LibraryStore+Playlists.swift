import Foundation
import os

/// SwiftUI と Jellyfin で違う、移動先の数え方の変換。
nonisolated enum PlaylistIndexMath {
    /// SwiftUI の `onMove` は動かす前の並びで差し込む位置を渡し、Jellyfin は動かす項目を抜いた後の位置を受け取る。
    /// - Returns: 動かす必要がない、または範囲外なら nil。
    static func jellyfinMoveIndex(from source: Int, toSwiftUIDestination destination: Int, count: Int) -> Int? {
        guard (0..<max(count, 0)).contains(source), (0...count).contains(destination) else { return nil }
        // 自分の直前と直後への移動は、どちらも今と同じ並びになる。
        guard destination != source, destination != source + 1 else { return nil }
        return destination > source ? destination - 1 : destination
    }
}

/// 行を ID で指す削除と移動が、選んだ 1 行だけに届くかの判定。
nonisolated enum PlaylistEntryGuard {
    /// Jellyfin 10.11.5 は、同じ `playlistItemId` を持つ項目を 1 回の削除ですべて消す。
    static func duplicatePlaylistItemIDs(in tracks: [MediaItem]) -> Set<String> {
        var seen: Set<String> = []
        return Set(tracks.compactMap(\.playlistItemId).filter { !seen.insert($0).inserted })
    }

    /// - Returns: 行を一意に指せないときは nil。空文字や空白だけの ID も無効扱いとする。
    static func editableEntryID(of track: MediaItem, duplicates: Set<String>) -> String? {
        guard let id = track.playlistItemId,
            !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            !duplicates.contains(id)
        else { return nil }
        return id
    }
}

private nonisolated let logger = Logger(subsystem: "jp.qleap.musicfin", category: "PlaylistEditing")

// MARK: - プレイリストの編集

extension LibraryStore {
    /// 編集に失敗した理由。閉じるときは nil を入れる。
    var playlistErrorMessage: String? {
        get { playlistEditing.errorMessage }
        set { playlistEditing.errorMessage = newValue }
    }

    /// 編集の権限が無いと分かったプレイリストか。サーバーは事前に教えないので、一度断られて初めて分かる。
    func isPlaylistNonEditable(_ playlistID: String) -> Bool {
        playlistEditing.nonEditableIDs.contains(playlistID)
    }

    /// 作成したプレイリストの ID を返す。
    @discardableResult
    func createPlaylist(name: String, itemIDs: [String] = []) async throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw CancellationError() }
        return try await mutate(nil) { try await $0.createPlaylist(name: name, itemIDs: itemIDs) }
    }

    func addItems(_ itemIDs: [String], toPlaylist playlist: MediaItem) async throws {
        guard !itemIDs.isEmpty else { return }
        try await mutate(playlist) { try await $0.addItems(itemIDs, toPlaylist: playlist.id) }
    }

    /// - Parameter entryIDs: 消す項目の `playlistItemId`。同じ曲が何度も入っていても、選んだものだけを消す。
    func removePlaylistItems(entryIDs: [String], from playlist: MediaItem) async throws {
        guard !entryIDs.isEmpty else { return }
        try await mutate(playlist) {
            try await $0.removePlaylistItems(entryIDs: entryIDs, fromPlaylist: playlist.id)
        }
    }

    func movePlaylistItem(
        in playlist: MediaItem, entryID: String, from source: Int, toSwiftUIDestination destination: Int, count: Int
    ) async throws {
        guard
            let index = PlaylistIndexMath.jellyfinMoveIndex(
                from: source, toSwiftUIDestination: destination, count: count)
        else { return }
        try await mutate(playlist) {
            try await $0.movePlaylistItem(playlistID: playlist.id, entryID: entryID, to: index)
        }
    }

    func renamePlaylist(_ playlist: MediaItem, to newName: String) async throws {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != playlist.name else { return }
        try await mutate(playlist) { try await $0.renamePlaylist(playlistID: playlist.id, name: name) }
    }

    func deletePlaylist(_ playlist: MediaItem) async throws {
        try await mutate(playlist, isDeletion: true) { try await $0.deletePlaylist(playlistID: playlist.id) }
    }

    // MARK: - 内部

    /// 編集を押した順に 1 件ずつ送り、終わったらサーバーの状態で一覧を取り直す。
    ///
    /// 移動は位置で指定するので、並べて送ると前の編集が届く前の並びに対して動き、別の曲が動いてしまう。
    /// 画面を閉じて呼び出し元が取り消されても、押した編集は最後まで送る。
    private func mutate<Value: Sendable>(
        _ playlist: MediaItem?, isDeletion: Bool = false,
        _ operation: @escaping (any LibraryDataSource) async throws -> Value
    ) async throws -> Value {
        // 接続先が無いのに成功と見せないよう、取消として返す。
        guard let dataSource else { throw CancellationError() }
        let currentGeneration = generation
        let previous = playlistEditing.tail
        playlistEditing.errorMessage = nil
        if let playlist { playlistEditing.pendingCounts[playlist.id, default: 0] += 1 }

        let request = Task {
            await previous?.value
            // 待つ間にアカウントが替わったら、前の利用者の編集を新しいサーバーへ送らない。
            guard generation == currentGeneration else { throw CancellationError() }
            let result: Result<Value, any Error>
            do { result = .success(try await operation(dataSource)) } catch { result = .failure(error) }
            guard generation == currentGeneration else { throw CancellationError() }
            await settle(result, playlist: playlist, isDeletion: isDeletion, expectedGeneration: currentGeneration)
            // 取り直しを待つ間に替わった場合も、前のアカウントの結果で画面を進めさせない。
            guard generation == currentGeneration else { throw CancellationError() }
            return try result.get()
        }
        playlistEditing.tail = Task { _ = await request.result }
        return try await request.value
    }

    private func settle(
        _ result: Result<some Sendable, any Error>, playlist: MediaItem?, isDeletion: Bool, expectedGeneration: Int
    ) async {
        var isDeleted = false
        switch result {
        case .success:
            isDeleted = isDeletion
        case .failure(let error):
            note(error, playlist: playlist)
        }
        if let playlist {
            let remaining = playlistEditing.pendingCounts[playlist.id, default: 1] - 1
            playlistEditing.pendingCounts[playlist.id] = remaining > 0 ? remaining : nil
            if isDeleted { forgetPlaylist(playlist.id) }
        }
        // 失敗しても取り直す。まとめて足す途中で途切れると、一部だけが入っていることがある。
        await loadPlaylists(force: true)
        // 一覧の取り直しは収録曲の控えも捨てるので、必ずその後に読む。
        guard generation == expectedGeneration, let playlist, !isDeleted,
            playlistEditing.pendingCounts[playlist.id] == nil
        else { return }
        do {
            try await loadTracks(for: playlist, force: true)
        } catch {
            // 編集そのものは終わっているので、取り直しの失敗を編集の失敗として見せない。
            logger.error("Failed to reload playlist tracks: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func note(_ error: any Error, playlist: MediaItem?) {
        guard !(error is CancellationError) else { return }
        logger.error("Playlist edit failed: \(String(describing: error), privacy: .private)")
        switch error {
        case JellyfinError.forbidden:
            if let playlist { playlistEditing.nonEditableIDs.insert(playlist.id) }
            playlistErrorMessage = String(localized: "プレイリストを編集する権限がありません。")
        case JellyfinError.transport, JellyfinError.unauthorized, JellyfinError.insecureConnectionBlocked:
            // 接続の問題は、既にある案内のほうが次に何をすればよいか分かる。
            playlistErrorMessage = error.localizedDescription
        default:
            playlistErrorMessage = String(localized: "プレイリストを更新できませんでした。もう一度お試しください。")
        }
    }
}
