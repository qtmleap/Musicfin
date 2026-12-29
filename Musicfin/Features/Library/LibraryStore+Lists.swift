import Foundation
import os

// MARK: - アーティスト / プレイリストの一覧

extension LibraryStore {
    /// `force` は引き下げ更新用。取得済みでも取り直し、失敗したら今の一覧を残す。
    func loadArtists(force: Bool = false) async {
        guard let dataSource, force || artists.isEmpty else { return }
        let currentGeneration = generation
        let token = listGenerations.artists.begin()
        artistsLoadError = nil
        do {
            var loaded: [MediaItem] = []
            var total = 1
            while loaded.count < total {
                let clock = favoriteClock
                let page = try await dataSource.fetchAlbumArtists(startIndex: loaded.count, limit: 200)
                try Task.checkCancellation()
                // 前のアカウントの続きは読みに行かず、結果も混ぜない。新しい一覧が入った後の続きも要らない。
                guard generation == currentGeneration, token > listGenerations.artists.lastCommitted else { return }
                loaded.append(contentsOf: reconcileFavorites(page.items, requestedAt: clock))
                total = page.totalRecordCount
                if page.items.isEmpty { break }
            }
            guard listGenerations.artists.commit(token) else { return }
            artists = loaded
            artistsLoadError = nil
        } catch {
            logger.error("アーティストの取得に失敗: \(error.localizedDescription, privacy: .public)")
            // 画面を離れた取消や、前のアカウントの失敗、追い越された要求の失敗は案内しない。
            guard generation == currentGeneration, !Task.isCancelled,
                listGenerations.artists.shouldReportError(token)
            else { return }
            artistsLoadError = error.localizedDescription
        }
    }

    /// 取り直せたら収録曲も古いとみなし、次に開いたときに読み直させる。
    func loadPlaylists(force: Bool = false) async {
        guard let dataSource, force || playlists.isEmpty else { return }
        let currentGeneration = generation
        let token = listGenerations.playlists.begin()
        let clock = favoriteClock
        let lastTrackRequest = trackRequests.latest
        playlistsLoadError = nil
        do {
            let result = try await dataSource.fetchPlaylists(limit: 200)
            try Task.checkCancellation()
            guard generation == currentGeneration, listGenerations.playlists.commit(token) else { return }
            playlists = reconcileFavorites(result.items, requestedAt: clock)
            playlistsIsComplete = result.isComplete
            playlistsTotalCount = result.totalRecordCount
            playlistsLoadError = nil
            guard force else { return }
            for id in trackRequests.expirePlaylists(requestedBy: lastTrackRequest) { tracksByContainer[id] = nil }
        } catch {
            logger.error("プレイリストの取得に失敗: \(error.localizedDescription, privacy: .public)")
            guard generation == currentGeneration, !Task.isCancelled,
                listGenerations.playlists.shouldReportError(token)
            else { return }
            playlistsLoadError = error.localizedDescription
        }
    }

    /// 消した直後の一覧の取り直しに失敗しても、消えたプレイリストを開かせない。
    func forgetPlaylist(_ id: String) {
        // 消す前に出した要求の応答が後から届くと、消したものが一覧へ戻ってしまう。
        listGenerations.playlists.raiseFloor()
        playlists.removeAll { $0.id == id }
        tracksByContainer[id] = nil
        trackRequests.expire(containerID: id)
        playlistEditing.incompletePlaylistIDs.remove(id)
        playlistEditing.incompleteTotals[id] = nil
    }

    /// 改名が通った後の一覧の取り直しに失敗しても、古い名前を出し続けない。
    func applyLocalPlaylistRename(id: String, name: String) {
        listGenerations.playlists.raiseFloor()
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[index].name = name
    }
}
