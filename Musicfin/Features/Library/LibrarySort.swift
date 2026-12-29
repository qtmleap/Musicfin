import Foundation

/// 一覧の並べ替え。読み込み済みの範囲だけを並べ替えると、まだ読んでいない項目が先頭に来るべきときも出てこない。
/// 全体の並びはサーバーに任せ、手元では届いた分の同順や未設定の扱いを揃える。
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

    /// アルバム一覧をサーバー側で並べるための指定。版によって複数の向きの扱いが違うので、向きは 1 つだけ送る。
    var jellyfinSort: (sortBy: String, sortOrder: String) {
        switch self {
        case .title: ("SortName", "Ascending")
        case .artist: ("AlbumArtist,SortName", "Ascending")
        case .year: ("ProductionYear,SortName", "Descending")
        case .recentlyAdded: ("DateCreated", "Descending")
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

    /// 途中から始めたキューの続きに積む順。先頭から足すと、選んだ頭文字の残りより前に一覧の最初へ戻ってしまう。
    func continuing(after id: String?) -> [MediaItem] {
        guard let position = firstIndex(where: { $0.id == id }) else { return self }
        return Array(self[(position + 1)...] + self[...position])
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

// MARK: - 全体への索引

nonisolated extension LibrarySectionIndex {
    private static let asciiKeys = ["#"] + (0x41...0x5A).map { String(UnicodeScalar(UInt8($0))) }
    private static let japaneseKeys = kanaRows.prefix(10).map(\.key) + ["漢"]
    /// アクセント付きの字（ラテン 1 補助とラテン拡張 A）が区分ごとに連なる範囲の、始まりの符号位置。
    /// 大文字と小文字が離れていたり間に別の字が挟まったりするので、手で並べず区分の規則から求めて漏れを防ぐ。
    private static let accentedStarts: [String: [UInt32]] = {
        var starts: [String: [UInt32]] = [:]
        var previous: String?
        for scalar in (0xC0...0x17F).compactMap({ UnicodeScalar($0 as UInt32) }) {
            let key = sectionKey(for: String(scalar))
            if key != previous { starts[key, default: []].append(scalar.value) }
            previous = key
        }
        return starts
    }()

    /// 全曲を読み終える前に出す索引。読み込んだ分だけを並べると、続きを何十ページも送らないと後ろの頭文字を選べない。
    /// 五十音は、日本語の利用者か、日本語の曲があると分かったときだけ足す。
    static func fullIndexKeys(locale: Locale = .current, loadedKeys: [String] = []) -> [String] {
        var keys = Set(asciiKeys).union(loadedKeys)
        if locale.language.languageCode == .japanese || !keys.isDisjoint(with: japaneseKeys) {
            keys.formUnion(japaneseKeys)
        }
        return keys.sorted { position(ofKey: $0) < position(ofKey: $1) }
    }

    /// 曲名順の一覧で、`key` の区分が始まる位置。該当する曲が無ければ次の区分の先頭、後ろに何も無ければ `total`。
    /// 「#」は索引でも一覧でも最初の区分なので、該当する曲が無ければ一覧の先頭にする。
    ///
    /// サーバーの頭文字の絞り込みは番号入りの SortName を見るので、曲には使えない。並びは確かなので、
    /// 範囲が 1 ページに収まるまで 1 曲ずつ二分して探す。ただし照合順序はサーバーの版とデータベースで違い、
    /// 問い合わせても分からない。順序に合わない比べ方で二分すると、目当ての区分ごと範囲を捨ててしまうので、
    /// 目当ての字に着くまで比べ方を替えて探し直す。同じ頭文字が 2 か所に分かれる順序では、そのどちらかの先頭に落ち着く。
    @MainActor
    static func startIndex(
        of key: String, total: Int, pageSize: Int,
        fetch: (_ startIndex: Int, _ limit: Int) async throws -> [MediaItem]
    ) async throws -> Int {
        // 探し直しで同じ位置を問い合わせないよう、届いた曲名は比べ方をまたいで使い回す。
        var names: [Int: String] = [:]
        var end = max(0, total)
        var nearest: (position: UInt32, index: Int)?
        for boundary in boundaries(of: key) {
            guard var range = boundary.range(in: names, end: end) else { continue }
            while range.count > max(1, pageSize) {
                try Task.checkCancellation()
                let middle = range.lowerBound + range.count / 2
                if let item = try await fetch(middle, 1).first {
                    names[middle] = item.displayName
                    range =
                        boundary.isReached(by: item.displayName)
                        ? range.lowerBound..<middle : (middle + 1)..<range.upperBound
                } else {
                    // 探す間に曲が減って届かなくなった位置は、末尾より後ろとして扱う。
                    end = middle
                    range = range.lowerBound..<middle
                }
            }
            var index = range.upperBound
            if !range.isEmpty {
                try Task.checkCancellation()
                let items = try await fetch(range.lowerBound, range.count)
                if items.isEmpty { end = range.lowerBound }
                for (offset, item) in items.enumerated() { names[range.lowerBound + offset] = item.displayName }
                index = range.first { names[$0].map(boundary.isReached) ?? false } ?? index
            }
            guard let name = names[index] else { continue }
            if sectionKey(for: name) == key { return index }
            // 合わない比べ方では手前の区分に着くこともあるので、`key` より後ろで最も近いものだけを残す。
            let landed = (position: fallbackPosition(of: name), index: index)
            if landed.position > position(ofKey: key), nearest.map({ landed < $0 }) ?? true { nearest = landed }
        }
        return key == "#" ? 0 : nearest?.index ?? total
    }

    /// `key` の区分が始まりうる境目を、確かめる順に並べる。
    private static func boundaries(of key: String) -> [SectionBoundary] {
        let start = position(ofKey: key)
        var codePoints: [UInt32]
        switch key {
        // 空白や「!」は「#」より手前、「[」などは大文字の後ろ、「{」などは小文字の後ろに並ぶ。
        // 「“」などの約物は、さらにアクセント付きの字を越えた先にある。
        case "#":
            return [SectionBoundary(collation: .localized, start: 0)]
                + [0x5B, 0x7B, 0x2010].map { SectionBoundary(collation: .codePoint, start: $0) }
        // 「々」だけは仮名より手前にある。
        case "漢": codePoints = [0x3400, 0x3005]
        default:
            // 符号位置の順では、平仮名がすべて並んだ後に片仮名が来る。
            let rows = kanaRows.filter { $0.key == key }.map(\.range.lowerBound)
            codePoints = rows + rows.map { $0 + 0x60 }
        }
        var boundaries = [SectionBoundary(collation: .localized, start: start)]
        if codePoints.isEmpty {
            // 符号位置の順では、大文字がすべて並んだ後に小文字が来る。
            let lowercase = position(ofKey: key.lowercased())
            boundaries.append(SectionBoundary(collation: .asciiCaseInsensitive, start: lowercase))
            codePoints = lowercase == start ? [start] : [start, lowercase]
            // アクセント付きの字は、英字の大小を区別しない順序でも Z より後ろの符号位置に残る。
            // 素の字が見つからないときにだけ届くよう最後に置き、普段の問い合わせを増やさない。
            codePoints += accentedStarts[key] ?? []
        }
        return boundaries + codePoints.map { SectionBoundary(collation: .codePoint, start: $0) }
    }

    /// 該当する曲が無いときに、着いた先どうしの近さを比べるための位置。
    private static func fallbackPosition(of name: String) -> UInt32 {
        let section = sectionKey(for: name)
        let first = name.unicodeScalars.first?.value ?? 0
        // «#» に集める記号も文字の間や後ろに並ぶものは元の字の位置で比べる。「[」などは大文字と小文字の間にあり、
        // 後ろにまだ英字が続くので、次の区分とは見なさない。
        return section == "#" && !(0x5B...0x60).contains(first) ? first : position(ofKey: section)
    }

    /// 区分の名前は符号位置の順に並べると、そのまま一覧の並び（記号 → 英字 → 仮名 → 漢字）になる。
    fileprivate static func position(ofKey key: String) -> UInt32 { key.unicodeScalars.first?.value ?? 0 }
}

/// 索引で選んだ頭文字の開き方。画面の状態から切り離して、読み込みの途中でも取り違えないことを単体で確かめられるようにする。
nonisolated enum LibraryIndexRoute: Equatable {
    /// 今出している一覧の見出しへ送る。
    case scroll(to: String)
    /// 飛んだ先を閉じ、先頭からの一覧の見出しへ送る。
    case leaveJump(scrollTo: String)
    /// まだ読んでいないので、サーバーの並びから探す。
    case search(String)

    /// `activeJumpKey` が nil なら先頭からの一覧を出していて、`shownKeys` がその区分になる。
    init(
        key: String, shownKeys: [String], mainKeys: [String], activeJumpKey: String?, activeJumpLandingKey: String?,
        isComplete: Bool
    ) {
        // 記号は大文字の後ろにも並ぶので、読み終えるまでは「#」が見えなくても無いとは言えない。
        // 全曲が手元にあって初めて、一覧の先頭をその位置と見なせる。
        let isKnownMissingSymbol = isComplete && key == "#"
        guard let activeJumpKey else {
            if shownKeys.contains(key) {
                self = .scroll(to: key)
            } else if isKnownMissingSymbol, let first = shownKeys.first {
                self = .scroll(to: first)
            } else {
                self = .search(key)
            }
            return
        }
        // 先頭からの一覧にもある区分は、前後の曲まで続けて見られるそちらへ戻す。
        if mainKeys.contains(key) {
            self = .leaveJump(scrollTo: key)
        } else if shownKeys.contains(key) {
            self = .scroll(to: key)
        } else if isKnownMissingSymbol, let first = mainKeys.first {
            self = .leaveJump(scrollTo: first)
        } else if activeJumpKey == key, let activeJumpLandingKey {
            // 該当する曲が無いと分かっている頭文字を、押すたびに探し直さない。
            self = .scroll(to: activeJumpLandingKey)
        } else {
            self = .search(key)
        }
    }
}

/// サーバーが曲名を並べるときにありうる順序。先頭の 1 文字だけで比べる。
private nonisolated enum ServerCollation {
    /// 大文字と小文字、平仮名と片仮名、アクセントの有無を区別しない（PostgreSQL の ICU など）。
    case localized
    /// 英字の大文字と小文字だけを区別しない（SQLite の NOCASE）。仮名やアクセント付きの字は符号位置の順になる。
    case asciiCaseInsensitive
    /// 符号位置の順（SQLite の既定）。
    case codePoint

    func position(of name: String) -> UInt32 {
        let first = name.unicodeScalars.first?.value ?? 0
        switch self {
        case .localized:
            // 言語に沿った順序では、「{」や「“」のような符号位置が後ろの記号も、すべての文字より前に集まる。
            return LibrarySectionIndex.position(ofKey: LibrarySectionIndex.sectionKey(for: name))
        case .asciiCaseInsensitive:
            return (0x41...0x5A).contains(first) ? first + 0x20 : first
        case .codePoint:
            return first
        }
    }
}

/// ある順序で並んでいると見なしたときの、区分の始まり。
private nonisolated struct SectionBoundary {
    let collation: ServerCollation
    let start: UInt32

    func isReached(by name: String) -> Bool { collation.position(of: name) >= start }

    /// 届いている曲名から絞れる、境目のある範囲。境目の前後が入り乱れていれば、
    /// サーバーはこの順序で並べていないので nil を返し、無駄な問い合わせを省く。
    func range(in names: [Int: String], end: Int) -> Range<Int>? {
        var low = 0
        var high = end
        for (index, name) in names {
            if isReached(by: name) { high = min(high, index) } else { low = max(low, index + 1) }
        }
        return low <= high ? low..<high : nil
    }
}
