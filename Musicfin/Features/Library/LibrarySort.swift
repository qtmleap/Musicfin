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
    /// 仮名の行。濁音・半濁音・小書きは並べ替えでも清音の行に混ざるので、符号位置の範囲でまとめる。
    private static let kanaRows: [(range: ClosedRange<UInt32>, key: String)] = [
        (0x3041...0x304A, "あ"), (0x304B...0x3054, "か"), (0x3055...0x305E, "さ"), (0x305F...0x3069, "た"),
        (0x306A...0x306E, "な"), (0x306F...0x307D, "は"), (0x307E...0x3082, "ま"), (0x3083...0x3088, "や"),
        (0x3089...0x308D, "ら"), (0x308E...0x3093, "わ"), (0x3094...0x3094, "あ"), (0x3095...0x3096, "か"),
    ]

    /// 数字と記号は Apple Music と同じく «#» にまとめる。仮名は五十音の行にまとめ、漢字は読みを持たず
    /// 文字ごとに分けると索引が画面に収まらないので 1 区分にする。並べ替えでも仮名の後ろに固まるため、
    /// 区分けで表示順と再生順がずれない。
    static func sectionKey(for name: String) -> String {
        guard let first = name.first, first.isLetter else { return "#" }
        // 大半は ASCII なので、行を作るたびの正規化を避ける。
        if first.isASCII { return first.uppercased() }
        // 半角仮名と全角英字は並べ替えで同じ字として扱われるので、区分も揃える。
        let normalized = String(first).precomposedStringWithCompatibilityMapping
        guard let scalar = normalized.unicodeScalars.first else { return "#" }
        // 片仮名は平仮名と同じ位置に並ぶので、行も共有する。
        let kana = (0x30A1...0x30F6).contains(scalar.value) ? scalar.value - 0x60 : scalar.value
        if let row = kanaRows.first(where: { $0.range.contains(kana) }) { return row.key }
        if (0x30F7...0x30FA).contains(scalar.value) { return "わ" }
        if scalar.properties.isIdeographic || scalar.value == 0x3005 { return "漢" }
        // 長音符などの仮名の記号は行を持たない。
        if (0x3040...0x30FF).contains(scalar.value) { return "#" }
        let folded = normalized.folding(options: .diacriticInsensitive, locale: nil).uppercased()
        return String(folded.prefix(1))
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

    /// 帯の上端を 0、下端を 1 とした位置が指す区分。間引いた帯でも、なぞればすべての区分へ届く。
    static func position(atFraction fraction: Double, count: Int) -> Int {
        guard count > 1 else { return 0 }
        return Int((min(max(fraction, 0), 1) * Double(count - 1)).rounded())
    }

    /// 帯に出す区分の位置。入り切らないときは両端を残して等間隔に間引く。
    /// `position(atFraction:count:)` と同じ式で選ぶので、押した字となぞった先が食い違わない。
    static func visiblePositions(count: Int, capacity: Int) -> [Int] {
        guard count > 0, capacity > 0 else { return [] }
        guard count > capacity else { return Array(0..<count) }
        guard capacity > 1 else { return [0] }
        return (0..<capacity).map { position(atFraction: Double($0) / Double(capacity - 1), count: count) }
    }
}
