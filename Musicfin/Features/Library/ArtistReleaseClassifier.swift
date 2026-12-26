import Foundation

/// アーティスト詳細の振り分け。画面の状態に依らないので、単体で確かめられる形に置く。
nonisolated enum ArtistReleaseClassifier {
    static func isSingleOrEP(_ album: MediaItem) -> Bool {
        let name = normalizedMetadata(album.displayName)
        let hasReleaseSuffix =
            name.hasSuffix(" single") || name.hasSuffix("-single") || name.hasSuffix(" ep")
            || name.hasSuffix("-ep") || name.contains(" single ") || name.contains(" ep ")
        return hasReleaseSuffix || (album.childCount.map { $0 <= 3 } ?? false)
    }

    /// そのアーティストに関係するプレイリストだけを残す。名前か説明に触れていれば関連とみなす。
    static func playlists(_ playlists: [MediaItem], for artist: MediaItem) -> [MediaItem] {
        playlists.filter { item in
            itemReferencesArtist(item, artist: artist)
                || item.displayName.localizedCaseInsensitiveContains(artist.displayName)
                || item.overview?.localizedCaseInsensitiveContains(artist.displayName) == true
        }
    }

    /// ジャンルが一つでも重なる他のアーティスト。ジャンルが無ければ手掛かりが無いので出さない。
    static func similarArtists(to artist: MediaItem, in candidates: [MediaItem]) -> [MediaItem] {
        let genres = Set((artist.genres ?? []).map(normalizedMetadata))
        guard !genres.isEmpty else { return [] }
        return candidates.filter { candidate in
            candidate.id != artist.id
                && !genres.isDisjoint(with: Set((candidate.genres ?? []).map(normalizedMetadata)))
        }
    }

    static func itemReferencesArtist(_ item: MediaItem, artist: MediaItem) -> Bool {
        item.artistItems?.contains { $0.id == artist.id } == true
            || item.albumArtists?.contains { $0.id == artist.id } == true
            || item.artists?.contains {
                normalizedMetadata($0) == normalizedMetadata(artist.displayName)
            } == true
            || item.albumArtist.map(normalizedMetadata) == normalizedMetadata(artist.displayName)
    }

    static func normalizedMetadata(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
