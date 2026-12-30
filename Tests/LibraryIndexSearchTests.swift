import Foundation

/// 読み終えていない曲一覧で頭文字を選んだときの着地点。サーバーの照合順序は問い合わせても分からないので、
/// ありうる順序のどれで並んでいても、目当ての曲を飛び越えないことを確かめる。
@main
struct LibraryIndexSearchTests {
    /// 1 件目で止めると、どの順序で外したのかが分からない。
    private static var failures: [String] = []

    static func main() async throws {
        try await landsOnBothLatinCases()
        try await landsOnBothKanaScripts()
        try await landsOnSymbolsAndAccents()
        try await landsOnAccentOnlySections()
        routesUnloadedSymbolsToServer()
        routesLoadedKeysLocally()
        try await fallsBackToNearestSection()
        try await survivesShrinkingLibrary()
        try await matchesLinearScan()
        guard failures.isEmpty else {
            let report = failures.prefix(30).joined(separator: "\n")
            FileHandle.standardError.write(
                Data("LibraryIndexSearchTests: \(failures.count) failures\n\(report)\n".utf8))
            exit(1)
        }
        print("LibraryIndexSearch: case, kana, symbol, accent, routing, nearest, shrinking and collation sweeps passed")
    }

    private static func landsOnBothLatinCases() async throws {
        let caseSensitive = titles([(200, "Apple"), (100, "Zulu"), (600, "apple")])
        try await expectStart("Z", in: caseSensitive, at: 200)
        try await expectStart("A", in: caseSensitive, at: 0)
        try await expectStart("Z", in: titles([(200, "Apple"), (600, "apple"), (100, "Zulu")]), at: 800)
        // 小文字の曲しか無い頭文字にも着く。
        try await expectStart("Z", in: titles([(200, "Apple"), (100, "Beta"), (600, "zebra")]), at: 300)
        try await expectStart("B", in: titles([(100, "Apple"), (500, "Zulu"), (200, "apple"), (100, "beta")]), at: 800)
    }

    private static func landsOnBothKanaScripts() async throws {
        try await expectStart("か", in: titles([(300, "さくら"), (100, "カラス")]), at: 300)
        try await expectStart("か", in: titles([(300, "さくら"), (100, "カラス"), (500, "ワルツ")]), at: 300)
        try await expectStart("さ", in: titles([(100, "あさ"), (200, "さくら"), (600, "アメ")]), at: 100)
        // 英字の大小だけを区別しない順序でも、仮名は平仮名と片仮名に分かれる。
        try await expectStart(
            "か", in: titles([(100, "apple"), (100, "Banana"), (300, "さくら"), (100, "カラス"), (300, "ワルツ")]), at: 500)
        try await expectStart("か", in: titles([(300, "あさ"), (100, "カラス"), (500, "さくら")]), at: 300)
        try await expectStart("漢", in: titles([(100, "々"), (800, "あさ")]), at: 0)
    }

    private static func landsOnSymbolsAndAccents() async throws {
        try await expectStart("#", in: titles([(2, "!bang"), (300, "1st"), (300, "Apple")]), at: 0)
        try await expectStart("#", in: titles([(500, "Apple"), (100, "[x]"), (300, "apple")]), at: 500)
        // アクセント付きの字は E の区分に入るが、符号位置の順では Z より後ろに並ぶ。
        try await expectStart("Z", in: titles([(200, "Apple"), (100, "Zulu"), (600, "École")]), at: 200)
        try await expectStart(
            "Z", in: titles([(100, "apple"), (100, "Banana"), (100, "Zulu"), (600, "École")]), at: 200)
    }

    /// 素の E が 1 曲も無くても、Z より後ろに並ぶアクセント付きの曲へ着く。
    private static func landsOnAccentOnlySections() async throws {
        for accented in ["École", "école", "Ēriks", "ēriks"] {
            let binary = titles([(200, "Apple"), (600, "Zulu"), (100, "zebra"), (100, accented)])
            try await expectStart("E", in: binary, at: 900)
            let nocase = titles([(200, "Apple"), (100, "zebra"), (600, "Zulu"), (100, accented)])
            try await expectStart("E", in: nocase, at: 900)
        }
        // 別のアクセント付きの字が手前や後ろに並んでいても、そちらでは止まらない。
        let mixed = titles([(300, "Apple"), (200, "Ávila"), (150, "École"), (200, "Über"), (150, "ÿ"), (200, "Šimon")])
        for (key, expected) in [("E", 500), ("U", 650), ("Y", 850), ("S", 1000)] {
            try await expectStart(key, in: mixed, at: expected)
        }
        // 小文字の後ろに並ぶ記号にも着く。
        try await expectStart("#", in: titles([(500, "Apple"), (300, "apple"), (100, "{x}")]), at: 800)
        try await expectStart("#", in: titles([(500, "Apple"), (300, "École"), (100, "“Heroes”")]), at: 800)
        // 記号の曲が無ければ、後ろにもっと近い字があっても先頭のままにする。
        try await expectStart("#", in: titles([(500, "Beta"), (300, "apple"), (100, "École")]), at: 0)
    }

    /// 1 ページ目に記号が無くても、後ろに `[x]` があるかもしれないうちは先頭へ送らない。
    private static func routesUnloadedSymbolsToServer() {
        expectRoute(route("#", shown: ["A"]), .search("#"))
        expectRoute(route("#", shown: ["Z"], main: ["A"], jump: ("Z", "Z")), .search("#"))
        expectRoute(route("Q", shown: ["A"]), .search("Q"))
        expectRoute(route("Q", shown: ["Z"], main: ["A"], jump: ("Z", "Z")), .search("Q"))
    }

    private static func routesLoadedKeysLocally() {
        expectRoute(route("#", shown: ["#", "A"]), .scroll(to: "#"))
        expectRoute(route("#", shown: ["Z"], main: ["#", "A"], jump: ("Z", "Z")), .leaveJump(scrollTo: "#"))
        expectRoute(route("#", shown: ["#", "A"], main: ["A"], jump: ("#", "#")), .scroll(to: "#"))
        expectRoute(route("A", shown: ["A", "B"], main: ["A"], jump: ("#", "#")), .leaveJump(scrollTo: "A"))
        // 無いと分かった頭文字は、着いた先へ送るだけで探し直さない。
        expectRoute(route("Q", shown: ["R"], main: ["A"], jump: ("Q", "R")), .scroll(to: "R"))
        expectRoute(route("#", shown: ["B"], main: ["A"], jump: ("#", "B")), .scroll(to: "B"))
        // 全曲が手元にあれば、記号が無いことは確かなので先頭で済ませる。
        expectRoute(route("#", shown: ["A", "B"], isComplete: true), .scroll(to: "A"))
        expectRoute(
            route("#", shown: ["Z"], main: ["A", "Z"], jump: ("Z", "Z"), isComplete: true), .leaveJump(scrollTo: "A"))
    }

    private static func fallsBackToNearestSection() async throws {
        let caseSensitive = titles([(200, "Apple"), (100, "Zulu"), (600, "apple")])
        try await expectStart("Q", in: caseSensitive, at: 200)
        try await expectStart("か", in: caseSensitive, at: 900)
        // 大文字の側に無くても、小文字の側にもっと近い区分があればそちらを選ぶ。
        try await expectStart("Q", in: titles([(300, "Apple"), (300, "Zulu"), (300, "rain")]), at: 600)
        try await expectStart("Q", in: titles([(300, "Apple"), (300, "apple"), (300, "Rain")]), at: 600)
        try await expectStart("か", in: titles([(300, "あさ"), (300, "た"), (300, "サクラ")]), at: 600)
        try await expectStart("Z", in: titles([(300, "Apple"), (300, "{x}"), (300, "あさ")]), at: 300)
        try await expectStart("Z", in: titles([(300, "Apple"), (300, "apple")]), at: 600)
        try await expectStart("Z", in: [], at: 0)
    }

    private static func survivesShrinkingLibrary() async throws {
        let names = titles([(200, "Apple"), (50, "Zulu"), (150, "apple")])
        for (key, expected) in [("A", 0), ("Z", 200), ("Q", 200), ("か", 900)] {
            let start = try await search(key, in: names, total: 900).start
            check(start == expected, "shrunk \(key): \(start) != \(expected)")
        }
    }

    /// 先頭から順に見て得た答えと比べる。並びの割合を変え、二分する位置に来る曲を散らす。
    private static func matchesLinearScan() async throws {
        let words = [
            "1st", "[x]", "Apple", "apple", "Beta", "echo", "Echo", "École", "Kilo", "rain", "Šimon", "Under", "über",
            "zebra", "Zulu", "{x}", "“Heroes”", "あさ", "アメ", "かぜ", "カラス", "さくら", "タンゴ", "ゆめ", "ワルツ", "ヴィオラ", "愛", "夜",
        ]
        let collations: [(name: String, areInOrder: (String, String) -> Bool)] = [
            ("binary", { $0.utf8.lexicographicallyPrecedes($1.utf8) }),
            ("nocase", { asciiLowercased($0).utf8.lexicographicallyPrecedes(asciiLowercased($1).utf8) }),
            ("localized", { $0.localizedStandardCompare($1) == .orderedAscending }),
        ]
        let keys = LibrarySectionIndex.fullIndexKeys(locale: Locale(identifier: "ja_JP"))
        var seed: UInt64 = 42
        for round in 0..<40 {
            let counts = words.map { word -> (Int, String) in
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                let value = Int(seed >> 40)
                return ([0, 0, 3, 40, 250, 900][value % 6], word)
            }
            for collation in collations {
                let names = titles(counts.sorted { collation.areInOrder($0.1, $1.1) })
                let sections = names.map(LibrarySectionIndex.sectionKey)
                for key in keys where sections.contains(key) {
                    let (start, requests) = try await search(key, in: names, total: names.count)
                    let label = "\(collation.name) #\(round) \(key)"
                    let landed = sections.indices.contains(start) ? sections[start] : "end"
                    check(landed == key, "\(label): landed on \(landed)")
                    check(start == 0 || sections[start - 1] != key, "\(label): inside the section")
                    check(requests <= requestLimit(names.count), "\(label): \(requests) requests")
                }
            }
        }
    }

    // MARK: - 道具

    /// 比べ方は多くて 10 通りほどだが、届いた曲名を使い回すので、実際に二分し直すのは 6 回分に収まる。
    /// どれも二分なので、件数が増えても対数でしか増えない。
    private static func requestLimit(_ total: Int) -> Int {
        6 * (Int(log2(Double(max(100, total)) / 100).rounded(.up)) + 2)
    }

    private static func asciiLowercased(_ name: String) -> String {
        String(name.map { $0.isASCII ? Character($0.lowercased()) : $0 })
    }

    private static func titles(_ runs: [(count: Int, name: String)]) -> [String] {
        runs.flatMap { Array(repeating: $0.name, count: $0.count) }
    }

    private static func search(_ key: String, in names: [String], total: Int) async throws -> (
        start: Int, requests: Int
    ) {
        var requested: Set<[Int]> = []
        let start = try await LibrarySectionIndex.startIndex(of: key, total: total, pageSize: 100) { from, count in
            check(count <= 100, "\(key): asked for \(count) items")
            check(requested.insert([from, count]).inserted, "\(key): asked twice for \(from)+\(count)")
            return names.dropFirst(from).prefix(count).map { MediaItem(id: $0, name: $0) }
        }
        return (start, requested.count)
    }

    private static func expectStart(
        _ key: String, in names: [String], at expected: Int, line: UInt = #line
    ) async throws {
        let (start, requests) = try await search(key, in: names, total: names.count)
        check(start == expected, "line \(line): \(key) -> \(start), expected \(expected)")
        check(requests <= requestLimit(names.count), "line \(line): \(key) took \(requests) requests")
    }

    private static func route(
        _ key: String, shown: [String], main: [String]? = nil, jump: (key: String, landing: String)? = nil,
        isComplete: Bool = false
    ) -> LibraryIndexRoute {
        LibraryIndexRoute(
            key: key, shownKeys: shown, mainKeys: main ?? shown, activeJumpKey: jump?.key,
            activeJumpLandingKey: jump?.landing, isComplete: isComplete)
    }

    private static func expectRoute(_ route: LibraryIndexRoute, _ expected: LibraryIndexRoute, line: UInt = #line) {
        check(route == expected, "line \(line): \(route), expected \(expected)")
    }

    private static func check(_ condition: Bool, _ message: String) {
        if !condition { failures.append(message) }
    }
}
