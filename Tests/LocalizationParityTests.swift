import Foundation

/// `assert` は `-O` で消えて検証が素通りするため、最適化に関係なく失敗させる。
private nonisolated func expect(_ condition: @autoclosure () -> Bool, _ message: String = "", line: UInt = #line) {
    guard !condition() else { return }
    FileHandle.standardError.write(Data("LocalizationParityTests failed at line \(line): \(message)\n".utf8))
    exit(1)
}

private struct Table {
    let directory: String
    let strings: [String: String]
    let plurals: [String: [String: Any]]

    init(_ language: String) throws {
        directory = "Musicfin/Resources/\(language).lproj"
        let text = try String(contentsOfFile: "\(directory)/Localizable.strings", encoding: .utf8)
        let parsed = try PropertyListSerialization.propertyList(from: Data(text.utf8), format: nil)
        let dictData = try Data(contentsOf: URL(fileURLWithPath: "\(directory)/Localizable.stringsdict"))
        let dict = try PropertyListSerialization.propertyList(from: dictData, format: nil)
        guard let strings = parsed as? [String: String], let plurals = dict as? [String: [String: Any]] else {
            throw CocoaError(.propertyListReadCorrupt)
        }
        self.strings = strings
        self.plurals = plurals
        // 重複キーは読み込みで後勝ちになって黙って消えるので、行数と突き合わせる。
        let entries = text.split(separator: "\n").count { $0.hasPrefix("\"") }
        expect(entries == strings.count, "\(language): duplicate key (\(entries) entries, \(strings.count) keys)")
    }
}

/// 書式引数を「位置:型」の並びにする。語順の入れ替えは位置指定で一致とみなす。
private func specifiers(_ text: String) -> [String] {
    let pattern = /%(?:([0-9]+)\$)?[-+ #0']*[0-9]*(?:\.[0-9]+)?((?:hh|h|ll|l|q|z|t|j|L)?[@dDiuUxXoOfFeEgGaAcCsSp])/
    let matches = text.replacingOccurrences(of: "%%", with: "").matches(of: pattern)
    return matches.enumerated().map { index, match in
        "\(match.1.map(String.init) ?? String(index + 1)):\(match.2)"
    }.sorted()
}

private func isJapanese(_ text: String) -> Bool {
    text.unicodeScalars.contains {
        (0x3040...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value)
    }
}

@main
struct LocalizationParityTests {
    /// 英語の原文をキーにした文言。英語表示はキーへのフォールバックで成り立つ。
    private static let englishSourceKeys: Set<String> = [
        "Top Picks for You", "Made By You", "Favorite Songs",
        "Songs you favorite will appear here.", "Your favorite songs in one collection.", "Recently Played",
        "Jellyfin Account", "Similar Artists", "Albums", "Artist Playlists", "Singles & EPs",
    ]

    /// ソース中の日本語のうち、翻訳を求めないもの。補間は `{}` に置き換えて比べる。
    private static let untranslated: Set<String> = [
        // 保留: 歌詞の前奏ドットの読み上げ名。英訳の追加は表示の変更になるので別途判断する。
        "前奏",
        // 表示ではなく名前の区切り。
        "、",
        // プレビュー用のダミー曲名。
        "夜の散歩",
        // 開発者向けのログと停止理由。
        "ログイン情報を読めません: {}",
        "ログイン情報を削除できません: {}",
        "デコード失敗 {}: {}",
        "日付として解釈できません: {}",
        "アーティストの取得に失敗: {}",
        "プレイリストの取得に失敗: {}",
        "トラックの取得に失敗: {}",
        "アルバムのトラック番号が未設定: {}/{} 曲",
        "お気に入りの更新に失敗: {}",
        "再生に失敗: {}",
        "シークが完了しませんでした",
        "オーディオセッションの有効化に失敗: {}",
        "先読みできませんでした: {}",
        "再生状況の報告に失敗: {}",
        "UI テスト用の保存先を作れない",
        "`topArea` の子は 5 つ（本文・画像・曲名・アーティスト・お気に入り）で固定",
        // 曲一覧の索引の区分名。並びの区切りであって訳さない。
        "あ", "か", "さ", "た", "な", "は", "ま", "や", "ら", "わ", "漢",
    ]

    static func main() throws {
        let japanese = try Table("ja")
        let english = try Table("en")
        matchesKeys(japanese, english)
        matchesSpecifiers(japanese, english)
        expandsPlurals(japanese, language: "ja", expected: ["0 曲", "1 曲", "2 曲"])
        expandsPlurals(english, language: "en", expected: ["0 songs", "1 song", "2 songs"])
        try translatesSourceLiterals(japanese, english)
        try listsLinkedPackageLicenses()
        print("Localization: keys, format specifiers, plurals, source literals and licenses passed")
    }

    /// 解決はされるがアプリへリンクされない依存。`QuantumLeap` 本体のターゲットだけが使う。
    private static let unlinkedPackages: Set<String> = [
        "bettersafariview", "licenselist", "swiftui-introspect",
    ]

    /// ライセンス画面は手で持つので、依存を足したのに表示を足し忘れると配布物の表記が欠ける。
    private static func listsLinkedPackageLicenses() throws {
        struct Resolved: Decodable {
            struct Pin: Decodable { let identity: String }
            let pins: [Pin]
        }
        let resolved = try JSONDecoder().decode(
            Resolved.self,
            from: Data(
                contentsOf: URL(
                    fileURLWithPath: "Musicfin.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")))
        let source = try String(contentsOfFile: "Musicfin/Features/Settings/SettingsView.swift", encoding: .utf8)
        // コメントなど一覧の外に名前があるだけで通らないよう、配列の中だけを見る。
        guard let start = source.range(of: "static let packages"),
            let end = source.range(of: "var body: some View", range: start.upperBound..<source.endIndex)
        else { return expect(false, "license list not found") }
        let list = source[start.upperBound..<end.lowerBound].lowercased()
        let required = Set(resolved.pins.map(\.identity)).subtracting(unlinkedPackages)
        // `QuantumLeapKeychain` は同じパッケージの別製品なので、解決結果の名前には現れない。
        let missing = (required.union(["quantumleapkeychain", "quantumleapupdates"])).filter { !list.contains($0) }
        expect(missing.isEmpty, "no license entry for \(missing.sorted())")
    }

    private static func matchesKeys(_ japanese: Table, _ english: Table) {
        let ja = Set(japanese.strings.keys)
        let en = Set(english.strings.keys)
        expect(en.subtracting(ja).isEmpty, "missing from ja: \(en.subtracting(ja).sorted())")
        let fallbacks = ja.subtracting(en)
        expect(
            fallbacks == englishSourceKeys,
            "missing from en: \(fallbacks.subtracting(englishSourceKeys).sorted()), "
                + "stale fallbacks: \(englishSourceKeys.subtracting(fallbacks).sorted())")
        expect(englishSourceKeys.allSatisfy { !isJapanese($0) })
        expect(Set(japanese.plurals.keys) == Set(english.plurals.keys), "stringsdict keys differ")
        for (key, value) in english.strings {
            expect(!value.isEmpty && !isJapanese(value), "untranslated en value: \(key)")
        }
        for (key, value) in japanese.strings { expect(!value.isEmpty, "empty ja value: \(key)") }
    }

    private static func matchesSpecifiers(_ japanese: Table, _ english: Table) {
        for (key, value) in japanese.strings {
            // en に無いキーは、キー自体が英語の表示になる。
            let fallback = english.strings[key] ?? key
            expect(specifiers(value) == specifiers(fallback), "ja/en specifiers differ: \(key)")
        }
        for table in [japanese, english] {
            for (key, value) in table.strings {
                // 意味キー（`search.type.*`）は引数を持たないので、同じ比較で通る。
                expect(specifiers(key) == specifiers(value), "\(table.directory) key/value differ: \(key)")
            }
        }
    }

    private static func expandsPlurals(_ table: Table, language: String, expected: [String]) {
        guard let bundle = Bundle(path: table.directory) else { return expect(false, "no bundle \(language)") }
        expect(table.plurals["%lld 曲"] != nil, "\(language): song count rule is missing")
        for (key, entry) in table.plurals {
            let arguments = specifiers(key)
            expect(arguments.count == 1, "only single-argument plurals are covered: \(key)")
            let type = arguments.first?.split(separator: ":").last.map(String.init) ?? ""
            let format = entry["NSStringLocalizedFormatKey"] as? String ?? ""
            let variables = format.matches(of: /%#@([^@]+)@/).map { String($0.1) }
            expect(!variables.isEmpty, "\(language): no variable in \(key)")
            for variable in variables {
                guard let rule = entry[variable] as? [String: String] else {
                    return expect(false, "\(language): undefined variable \(variable)")
                }
                expect(rule["NSStringFormatSpecTypeKey"] == "NSStringPluralRuleType")
                expect(rule["NSStringFormatValueTypeKey"] == type, "\(language): value type of \(key)")
                expect(specifiers(rule["other"] ?? "") == ["1:\(type)"], "\(language): other of \(key)")
                if language == "en" { expect(rule["one"] != nil, "en needs a singular: \(key)") }
            }
            let localized = bundle.localizedString(forKey: key, value: nil, table: nil)
            let expanded = (0...2).map { String(format: localized, locale: Locale(identifier: language), $0) }
            expect(!expanded.contains { $0.contains("%") }, "\(language): unexpanded \(expanded)")
            if key == "%lld 曲" { expect(expanded == expected, "\(language): \(expanded)") }
        }
    }

    /// 表に無いまま画面へ出る日本語は、表同士の比較では見つからない。ソースの文字列から逆に引く。
    private static func translatesSourceLiterals(_ japanese: Table, _ english: Table) throws {
        let specifier = /%(?:lld|ld|d|@)/
        func normalized(_ table: Table) -> Set<String> {
            Set((Array(table.strings.keys) + Array(table.plurals.keys)).map { $0.replacing(specifier, with: "{}") })
        }
        let translated = normalized(japanese).intersection(normalized(english))
        guard let files = FileManager.default.enumerator(atPath: "Musicfin") else {
            return expect(false, "sources not found")
        }
        var found = 0
        var missing: [String] = []
        for case let path as String in files where path.hasSuffix(".swift") {
            let source = try String(contentsOfFile: "Musicfin/\(path)", encoding: .utf8)
            for literal in literals(in: source) where isJapanese(literal) || literal == "、" {
                found += 1
                if !translated.contains(literal), !untranslated.contains(literal) {
                    missing.append("\(path): \(literal)")
                }
            }
        }
        expect(found > 100, "literal scan is broken (\(found) found)")
        expect(missing.isEmpty, "no translation for \(missing.sorted())")
    }

    /// コメントを除いた 1 行の文字列リテラルを取り出し、補間を `{}` に畳む。
    private static func literals(in source: String) -> [String] {
        var result: [String] = []
        for line in source.split(separator: "\n") {
            var literal: String?
            var depth = 0
            var index = line.startIndex
            while index < line.endIndex {
                let character = line[index]
                let next = line.index(after: index)
                let following = next < line.endIndex ? line[next] : " "
                if depth > 0 {
                    if character == "(" { depth += 1 }
                    if character == ")" { depth -= 1 }
                } else if literal != nil, character == "\\" {
                    if following == "(" {
                        literal?.append("{}")
                        depth = 1
                    } else {
                        literal?.append(following)
                    }
                    index = line.index(index, offsetBy: 2, limitedBy: line.endIndex) ?? line.endIndex
                    continue
                } else if character == "\"" {
                    if let finished = literal { result.append(finished) }
                    literal = literal == nil ? "" : nil
                } else if literal != nil {
                    literal?.append(character)
                } else if character == "/", following == "/" {
                    break
                }
                index = next
            }
        }
        return result
    }
}
