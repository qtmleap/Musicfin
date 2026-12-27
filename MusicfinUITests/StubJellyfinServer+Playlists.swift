import Foundation
import Synchronization

// MARK: - プレイリスト

nonisolated extension StubLibrary {
    /// 起動時点のプレイリスト。以降の作成や編集は代役サーバーの状態だけが持つ。
    var initialPlaylists: [StubPlaylist] {
        playlists.map {
            StubPlaylist(id: $0.id, name: $0.name, trackIDs: (tracksByContainer[$0.id] ?? []).map(\.id))
        }
    }
}

nonisolated extension StubJellyfinServer {
    var isOffline: Bool {
        get { state.withLock { $0.isOffline } }
        set { state.withLock { $0.isOffline = newValue } }
    }

    var readOnlyPlaylistIDs: Set<String> {
        get { state.withLock { $0.readOnlyPlaylistIDs } }
        set { state.withLock { $0.readOnlyPlaylistIDs = newValue } }
    }

    var storedPlaylists: [StubPlaylist] { state.withLock { $0.playlists } }

    var playlistItems: [StubItem] { storedPlaylists.map(\.item) }

    /// 画面の操作を経ずに、編集の対象になる一覧を用意する。
    @discardableResult
    func seedPlaylist(name: String, trackIDs: [String]) -> String {
        state.withLock { state in
            let playlist = StubPlaylist(id: "seeded-\(state.playlists.count + 1)", name: name, trackIDs: trackIDs)
            state.playlists.append(playlist)
            return playlist.id
        }
    }

    /// プレイリストでなければ nil。収録曲には、編集で指定する行の ID を添える。
    func playlistTracks(_ playlistID: String) -> [StubItem]? {
        guard let playlist = storedPlaylists.first(where: { $0.id == playlistID }) else { return nil }
        return playlist.entries.compactMap { entry in
            var track = library.itemsByID[entry.trackID]
            track?.playlistItemID = entry.entryID
            return track
        }
    }

    /// プレイリストの経路でなければ nil。
    func respondToPlaylists(_ request: Request) -> Response? {
        let path = request.segments
        let isItems = path.count >= 3 && path[0] == "Playlists" && path[2] == "Items"

        switch (request.method, path.count) {
        case ("GET", 3) where isItems, ("HEAD", 3) where isItems:
            guard let tracks = playlistTracks(path[1]) else { return .empty(404) }
            return page(tracks, query: request.query)
        case ("POST", 1) where path == ["Playlists"]:
            return createPlaylist(request.body)
        case ("POST", 2) where path[0] == "Playlists":
            let object = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any]
            guard let name = object?["Name"] as? String else { return .empty(400) }
            return editPlaylist(path[1]) { $0.name = name }
        case ("POST", 3) where isItems:
            let ids = Self.list(request.query["ids"])
            return editPlaylist(path[1]) { playlist in
                playlist.entries += StubPlaylist(id: "", name: "", trackIDs: ids).entries
            }
        case ("DELETE", 3) where isItems:
            let entryIDs = Set(Self.list(request.query["entryids"]))
            return editPlaylist(path[1]) { playlist in
                playlist.entries.removeAll { entryIDs.contains($0.entryID) }
            }
        case ("POST", 6) where isItems && path[4] == "Move":
            guard let newIndex = Int(path[5]) else { return .empty(400) }
            let entryID = path[3]
            return editPlaylist(path[1]) { playlist in
                guard let source = playlist.entries.firstIndex(where: { $0.entryID == entryID }) else { return }
                let entry = playlist.entries.remove(at: source)
                playlist.entries.insert(entry, at: min(max(newIndex, 0), playlist.entries.count))
                playlist.renumber()
            }
        case ("DELETE", 2) where path[0] == "Items":
            return deletePlaylist(path[1])
        default:
            return nil
        }
    }

    private static func list(_ value: String?) -> [String] {
        (value ?? "").split(separator: ",").map(String.init)
    }

    private func createPlaylist(_ body: Data) -> Response {
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        guard let name = object?["Name"] as? String else { return .empty(400) }
        let trackIDs = object?["Ids"] as? [String] ?? []
        let id = "created-\(UUID().uuidString.prefix(8))"
        state.withLock { $0.playlists.append(StubPlaylist(id: id, name: name, trackIDs: trackIDs)) }
        return .json(["Id": id])
    }

    private func editPlaylist(_ playlistID: String, _ change: @Sendable (inout StubPlaylist) -> Void) -> Response {
        state.withLock { state in
            guard let index = state.playlists.firstIndex(where: { $0.id == playlistID }) else { return .empty(404) }
            guard !state.readOnlyPlaylistIDs.contains(playlistID) else { return .empty(403) }
            change(&state.playlists[index])
            return .empty(204)
        }
    }

    private func deletePlaylist(_ playlistID: String) -> Response {
        state.withLock { state in
            guard let index = state.playlists.firstIndex(where: { $0.id == playlistID }) else { return .empty(404) }
            guard !state.readOnlyPlaylistIDs.contains(playlistID) else { return .empty(403) }
            state.playlists.remove(at: index)
            return .empty(204)
        }
    }
}
