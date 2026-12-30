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

/// 送る前に止めた編集。
nonisolated enum PlaylistEditError: LocalizedError, Equatable, Sendable {
    /// 全曲を確かめられていないので、位置や行で指すと見えていない曲まで変えかねない。
    case incompletePlaylist(loaded: Int, total: Int)
    /// 再試行の前の照合で全曲を受け取れなかった。次は受け取れることがあるので、続きは捨てない。
    case incompleteRetrySnapshot(loaded: Int, total: Int)
    /// 届いたか分からない曲の結果を、今の並びからは決められない。送り直すと重複しうるので、続きも残さない。
    case unresolvedAddition

    var errorDescription: String? {
        switch self {
        case .incompletePlaylist: String(localized: "曲数が多いため、このプレイリストの編集は安全のため無効にしています。")
        case .incompleteRetrySnapshot, .unresolvedAddition:
            String(localized: "プレイリストの全曲を確認できなかったため、重複を防ぐため再試行できませんでした。")
        }
    }
}

/// 途中で失敗した追加の続き。何が届いたかを覚えておき、再試行では残りだけを送る。
nonisolated struct PlaylistAddRetryState: Sendable {
    let playlist: MediaItem
    /// 失敗した依頼で、最初の束を送る直前の並び。確かめられなかったら nil。
    let baselineTrackIDs: [String]?
    let addedItemIDs: [String]
    let uncertainItemIDs: [String]
    let failedItemIDs: [String]
}

nonisolated extension PlaylistAddRetryState {
    init(playlist: MediaItem, error: PlaylistBatchAddError) {
        self.init(
            playlist: playlist, baselineTrackIDs: error.baselineTrackIDs, addedItemIDs: error.addedItemIDs,
            uncertainItemIDs: error.uncertainItemIDs, failedItemIDs: error.failedItemIDs)
    }

    /// 再試行も失敗したときの、次の続き。もう再試行できないなら nil。
    func next(after error: any Error) -> Self? {
        switch error {
        case let batch as PlaylistBatchAddError:
            // 再試行は照合した並びを新しい基準にして送るので、前の回の分は数え直さなくてよい。
            Self(playlist: playlist, error: batch)
        case PlaylistEditError.unresolvedAddition: nil
        default: self  // 何も届いていない。消すと、最初から足し直すしかなくなる。
        }
    }
}

private nonisolated let playlistLogger = Logger(subsystem: "jp.qleap.musicfin", category: "PlaylistEditing")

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

    /// 全曲を受け取れたと確かめられていないプレイリストか。
    func isPlaylistIncomplete(_ playlistID: String) -> Bool {
        playlistEditing.incompletePlaylistIDs.contains(playlistID)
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
        let currentGeneration = generation
        try await mutate(playlist, propagatesCancellation: true) { dataSource in
            // 画面の控えは古いことがあり、届いたかの照合を誤らせる。前の編集が済んだこの時点で必ず読み直す。
            let baseline = try await self.playlistBaseline(of: playlist, from: dataSource)
            // 読む間にアカウントが替わったら、前の利用者の ID を送らない。
            guard self.generation == currentGeneration else { throw CancellationError() }
            try await Self.send(itemIDs, to: playlist, baseline: baseline, using: dataSource)
        }
    }

    /// 途中で失敗した追加の残りを送る。届いたか分からない分は送り直さず、届いていたと確かめられたときだけ続きを送る。
    func retryAddItems(_ retry: PlaylistAddRetryState) async throws {
        guard !retry.uncertainItemIDs.isEmpty else {
            return try await addItems(retry.failedItemIDs, toPlaylist: retry.playlist)
        }
        let currentGeneration = generation
        let playlist = retry.playlist
        // 照合と送信の間に別の編集が挟まると並びが変わるので、1 件の編集としてまとめて順番を待つ。
        try await mutate(playlist, propagatesCancellation: true) { dataSource in
            let snapshot = try await dataSource.fetchTracks(inPlaylist: playlist.id)
            guard self.generation == currentGeneration else { throw CancellationError() }
            guard snapshot.isComplete else {
                // 欠けた一覧で照合すると、届いている曲を未追加と誤って二重に足してしまう。
                throw PlaylistEditError.incompleteRetrySnapshot(
                    loaded: snapshot.items.count, total: snapshot.totalRecordCount)
            }
            let current = snapshot.items.map(\.id)
            let outcome = PlaylistBatchAddReconciler.reconcile(
                baselineTrackIDs: retry.baselineTrackIDs, addedItemIDs: retry.addedItemIDs,
                uncertainItemIDs: retry.uncertainItemIDs, failedItemIDs: retry.failedItemIDs,
                currentSnapshotIDs: current)
            guard case .resend(let remaining) = outcome else { throw PlaylistEditError.unresolvedAddition }
            // すべて届いていたなら送るものは無い。手元の一覧は、編集の後の取り直しで揃う。
            guard !remaining.isEmpty else { return }
            try await Self.send(remaining, to: playlist, baseline: current, using: dataSource)
        }
    }

    /// - Parameter entryIDs: 消す項目の `playlistItemId`。同じ曲が何度も入っていても、選んだものだけを消す。
    func removePlaylistItems(entryIDs: [String], from playlist: MediaItem) async throws {
        guard !entryIDs.isEmpty else { return }
        try await mutate(playlist, requiresCompletePlaylist: true) {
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
        try await mutate(playlist, requiresCompletePlaylist: true) {
            try await $0.movePlaylistItem(playlistID: playlist.id, entryID: entryID, to: index)
        }
    }

    func renamePlaylist(_ playlist: MediaItem, to newName: String) async throws {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        // 渡された名前は古い写しかもしれない。同じ名前だからと省くと、元の名前へ戻す改名が送られない。
        guard !name.isEmpty else { return }
        try await mutate(
            playlist, onSuccess: { self.applyLocalPlaylistRename(id: playlist.id, name: name) },
            { try await $0.renamePlaylist(playlistID: playlist.id, name: name) })
    }

    func deletePlaylist(_ playlist: MediaItem) async throws {
        try await mutate(playlist, isDeletion: true, requiresCompletePlaylist: true) {
            try await $0.deletePlaylist(playlistID: playlist.id)
        }
    }

    // MARK: - 内部

    /// 足す直前の並び。読めなくても追加はできるので失敗にせず、照合できないことだけを nil で伝える。
    private func playlistBaseline(
        of playlist: MediaItem, from dataSource: any LibraryDataSource
    ) async throws -> [String]? {
        // 上限を越える一覧は最後まで読んでも全曲を確かめられないので、追加の前に待たせない。
        guard (playlist.childCount ?? 0) <= JellyfinClient.maximumFetchAllItems else { return nil }
        do {
            let snapshot = try await dataSource.fetchTracks(inPlaylist: playlist.id)
            return snapshot.isComplete ? snapshot.items.map(\.id) : nil
        } catch let error as CancellationError {
            throw error
        } catch {
            playlistLogger.error("Playlist baseline is unavailable: \(String(describing: error), privacy: .private)")
            return nil
        }
    }

    private static func send(
        _ itemIDs: [String], to playlist: MediaItem, baseline: [String]?, using dataSource: any LibraryDataSource
    ) async throws {
        do {
            try await dataSource.addItems(itemIDs, toPlaylist: playlist.id)
        } catch var batch as PlaylistBatchAddError {
            batch.baselineTrackIDs = baseline
            throw batch
        }
    }

    /// 編集を押した順に 1 件ずつ送り、終わったらサーバーの状態で一覧を取り直す。
    ///
    /// 移動は位置で指定するので、並べて送ると前の編集が届く前の並びに対して動き、別の曲が動いてしまう。
    /// 画面を閉じて呼び出し元が取り消されても、押した編集は最後まで送る。曲の追加だけは、
    /// 追加先のシートで「キャンセル」を選べるので取消を通信まで届ける。
    ///
    /// - Parameters:
    ///   - requiresCompletePlaylist: 全曲を確かめられたプレイリストにだけ許す編集か。
    ///   - onSuccess: 一覧の取り直しに頼らず、受け付けられた時点で手元へ反映すること。
    ///   - propagatesCancellation: 呼び出し元の取消で、順番待ちや送信中の要求も取り消すか。
    private func mutate<Value: Sendable>(
        _ playlist: MediaItem?, isDeletion: Bool = false, requiresCompletePlaylist: Bool = false,
        onSuccess: (() -> Void)? = nil, propagatesCancellation: Bool = false,
        _ operation: @escaping (any LibraryDataSource) async throws -> Value
    ) async throws -> Value {
        // 接続先が無いのに成功と見せないよう、取消として返す。
        guard let dataSource else { throw CancellationError() }
        let currentGeneration = generation
        let previous = playlistEditing.tail
        playlistEditing.errorMessage = nil
        if requiresCompletePlaylist, let playlist {
            do {
                try requireComplete(playlist)
            } catch {
                note(error, playlist: playlist)
                throw error
            }
        }
        if let playlist { playlistEditing.pendingCounts[playlist.id, default: 0] += 1 }

        let request = Task {
            await previous?.value
            // 待つ間にアカウントが替わったら、前の利用者の編集を新しいサーバーへ送らない。
            guard generation == currentGeneration else { throw CancellationError() }
            let result: Result<Value, any Error>
            do {
                // 押した時点では揃っていても、前の編集の後の取り直しで全曲を確かめられなくなることがある。
                if requiresCompletePlaylist, let playlist { try requireComplete(playlist) }
                try Task.checkCancellation()
                result = .success(try await operation(dataSource))
            } catch {
                result = .failure(error)
            }
            guard generation == currentGeneration else { throw CancellationError() }
            if case .success = result { onSuccess?() }
            // 取り消した要求もサーバーには届いていることがある。取り直しは取消を引き継がないタスクで行う。
            await Task {
                await settle(result, playlist: playlist, isDeletion: isDeletion, expectedGeneration: currentGeneration)
            }.value
            // 取り直しを待つ間に替わった場合も、前のアカウントの結果で画面を進めさせない。
            guard generation == currentGeneration else { throw CancellationError() }
            return try result.get()
        }
        playlistEditing.tail = Task { _ = await request.result }
        guard propagatesCancellation else { return try await request.value }
        return try await withTaskCancellationHandler {
            try await request.value
        } onCancel: {
            request.cancel()
        }
    }

    private func requireComplete(_ playlist: MediaItem) throws {
        let count = playlist.childCount ?? 0
        guard isPlaylistIncomplete(playlist.id) || count > JellyfinClient.maximumFetchAllItems else { return }
        throw PlaylistEditError.incompletePlaylist(
            loaded: tracksByContainer[playlist.id]?.count ?? 0,
            total: playlistEditing.incompleteTotals[playlist.id] ?? count)
    }

    private func settle(
        _ result: Result<some Sendable, any Error>, playlist: MediaItem?, isDeletion: Bool, expectedGeneration: Int
    ) async {
        var isDeleted = false
        var changesTracks = true
        switch result {
        case .success:
            isDeleted = isDeletion
        case .failure(let error):
            // まとめて足す途中の失敗では一部が既に入っていて、取り消した要求も届いたかが分からない。
            changesTracks = error is PlaylistBatchAddError || error is CancellationError
            note(error, playlist: playlist)
        }
        if let playlist {
            let remaining = playlistEditing.pendingCounts[playlist.id, default: 1] - 1
            playlistEditing.pendingCounts[playlist.id] = remaining > 0 ? remaining : nil
            if isDeleted {
                forgetPlaylist(playlist.id)
            } else if changesTracks {
                // 次の取り直しに失敗しても、編集前の並びを今の並びとして渡さない。
                trackRequests.expire(containerID: playlist.id)
                tracksByContainer[playlist.id] = nil
            }
        }
        // 失敗しても取り直す。まとめて足す途中で途切れると、一部だけが入っていることがある。
        await loadPlaylists(force: true)
        // 一覧の取り直しは収録曲の控えも捨てるので、必ずその後に読む。
        guard generation == expectedGeneration, let playlist, !isDeleted,
            playlistEditing.pendingCounts[playlist.id] == nil
        else { return }
        await reloadTracks(of: playlist)
    }

    /// 編集そのものは終わっているので、取り直しの失敗を編集の失敗として見せない。
    private func reloadTracks(of playlist: MediaItem) async {
        do {
            try await loadTracks(for: playlist, force: true)
        } catch {
            playlistLogger.error("Failed to reload playlist tracks: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func note(_ error: any Error, playlist: MediaItem?) {
        guard !(error is CancellationError) else { return }
        playlistLogger.error("Playlist edit failed: \(String(describing: error), privacy: .private)")
        switch error {
        case let batch as PlaylistBatchAddError:
            // 途中で断られたなら、残りを送っても必ず失敗する。
            if case JellyfinError.forbidden = batch.underlying, let playlist {
                playlistEditing.nonEditableIDs.insert(playlist.id)
            }
            playlistErrorMessage = batch.localizedDescription
        case is PlaylistEditError:
            playlistErrorMessage = error.localizedDescription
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
