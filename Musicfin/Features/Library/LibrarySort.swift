import Foundation

/// 一覧の並べ替え。Jellyfin へ再問い合わせせず、取得済みの一覧をその場で並べ替える。
nonisolated enum LibrarySort: Hashable, Sendable {
    case title, artist, year, recentlyAdded

    var label: String {
        switch self {
        case .title: String(localized: "タイトル")
        case .artist: String(localized: "アーティスト")
        case .year: String(localized: "リリース年")
        case .recentlyAdded: String(localized: "最近追加した順")
        }
    }

    func sort(_ items: [MediaItem]) -> [MediaItem] {
        switch self {
        // 追加日時はモデルに持たないので、最近追加の一覧が返した順をそのまま使う。
        case .recentlyAdded:
            items
        case .title:
            items.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        case .artist:
            items.sorted {
                let left = $0.albumArtist ?? $0.displayArtist ?? ""
                let right = $1.albumArtist ?? $1.displayArtist ?? ""
                if left == right {
                    return $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
                }
                return left.localizedStandardCompare(right) == .orderedAscending
            }
        case .year:
            // 年が無い項目を上へ出さないよう、未設定は最後にまとめる。
            items.sorted {
                let left = $0.productionYear ?? Int.min
                let right = $1.productionYear ?? Int.min
                if left == right {
                    return $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
                }
                return left > right
            }
        }
    }
}

nonisolated extension [MediaItem] {
    /// 一覧内の絞り込み。作品名とアーティスト名のどちらでも引けるようにする。
    func matching(_ query: String) -> [MediaItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return self }
        return filter { item in
            let fields = [item.displayName, item.albumArtist ?? "", item.displayArtist ?? ""]
            return fields.contains { $0.localizedStandardContains(trimmed) }
        }
    }
}

/// 曲一覧の頭文字区分。画面から切り離して、区分の切り方を単体で確かめられるようにする。
nonisolated enum LibrarySectionIndex {
    /// 数字と記号は Apple Music と同じく «#» にまとめる。読み仮名が無いので、
    /// 英字以外の文字はその文字自体を見出しにする。
    static func sectionKey(for name: String) -> String {
        guard let first = name.first, first.isLetter else { return "#" }
        return String(first).uppercased()
    }

    /// 並べ替えの基準（曲一覧はタイトル順）どおりに頭文字でまとめる。
    /// 並びは呼び出し元で既に整っているので、ここでは出現順にまとめるだけでよい。
    static func sections(from tracks: [MediaItem]) -> [(key: String, tracks: [MediaItem])] {
        var order: [String] = []
        var buckets: [String: [MediaItem]] = [:]
        for track in tracks {
            let key = sectionKey(for: track.displayName)
            if buckets[key] == nil { order.append(key) }
            buckets[key, default: []].append(track)
        }
        return order.map { ($0, buckets[$0] ?? []) }
    }
}
