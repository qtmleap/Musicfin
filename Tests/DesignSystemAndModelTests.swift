import CoreGraphics
import Foundation
import SwiftUI

private nonisolated func expect(_ condition: @autoclosure () -> Bool, _ message: String = "", line: UInt = #line) {
    guard !condition() else { return }
    FileHandle.standardError.write(Data("DesignSystemAndModelTests failed at line \(line): \(message)\n".utf8))
    exit(1)
}

private nonisolated func isClose(_ lhs: Double, _ rhs: Double, tolerance: Double = 0.01) -> Bool {
    abs(lhs - rhs) <= tolerance
}

private nonisolated func isClose(_ color: ArtworkPalette.Components, _ red: Double, _ green: Double, _ blue: Double)
    -> Bool
{
    isClose(color.red, red) && isClose(color.green, green) && isClose(color.blue, blue)
}

/// 単色の画像。取り出し結果が画素の混ざり方に左右されないようにする。
private nonisolated func solid(_ red: Double, _ green: Double, _ blue: Double, alpha: Double = 1) -> CGImage {
    stripes([(8, CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha))])
}

/// 指定した幅の色を左から並べた画像。幅の合計は 8 にする。
private nonisolated func stripes(_ colors: [(width: Int, color: CGColor)]) -> CGImage {
    let context = CGContext(
        data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    var x = 0
    for (width, color) in colors {
        context.setFillColor(color)
        context.fill(CGRect(x: x, y: 0, width: width, height: 8))
        x += width
    }
    return context.makeImage()!
}

private nonisolated func item(
    _ id: String, name: String? = nil, albumArtist: String? = nil, year: Int? = nil,
    configure: (inout MediaItem) -> Void = { _ in }
) -> MediaItem {
    var item = MediaItem(id: id, name: name ?? id)
    item.albumArtist = albumArtist
    item.productionYear = year
    configure(&item)
    return item
}

@main
struct DesignSystemAndModelTests {
    static func main() async throws {
        await extractsPalette()
        await extractsMeshAnchors()
        composesColors()
        sortsAndFiltersLibrary()
        dividesJapaneseSectionIndex()
        thinsSectionIndex()
        indexesWholeLibrary()
        try await locatesUnloadedSections()
        classifiesReleases()
        dividesPlayerHeight()
        formatsLabels()
        try decodesModels()
        print("DesignSystemAndModel: palette, sorting, classification, layout, formatting and models passed")
    }

    private static func extractsPalette() async {
        // 黒・白・透明は代表色の候補が残らないので、無彩色へ落ちる。
        for band in [ArtworkPalette.Band.detail, .player] {
            for image in [solid(0, 0, 0), solid(1, 1, 1), solid(1, 0, 0, alpha: 0)] {
                let palette = await ArtworkPalette.extract(from: image, band: band)
                expect(palette == .neutral(band: band))
            }
        }
        let neutralDetail = ArtworkPalette.neutral(band: .detail)
        expect(neutralDetail.prefersDarkForeground && isClose(neutralDetail.stops.middle, 0.78, 0.78, 0.78))
        let neutralPlayer = ArtworkPalette.neutral(band: .player)
        expect(!neutralPlayer.prefersDarkForeground && isClose(neutralPlayer.stops.middle, 0.36, 0.36, 0.36))

        // 赤: 彩度は上限へ寄せ、白文字だが上限には届かない。
        let red = await ArtworkPalette.extract(from: solid(0.8, 0.1, 0.1), band: .detail)
        expect(!red.prefersDarkForeground && isClose(red.stops.middle, 0.652, 0.443, 0.443))
        expect(red.stops.top == red.stops.middle.scaled(by: 0.94))
        expect(red.stops.bottom == red.stops.middle.scaled(by: 0.89))

        // 黄: 明るい地は黒文字になり、暗くしない。
        let yellow = await ArtworkPalette.extract(from: solid(0.8, 0.8, 0.1), band: .detail)
        expect(yellow.prefersDarkForeground && isClose(yellow.stops.middle, 0.652, 0.652, 0.443))
        expect(yellow.stops.middle.relativeLuminance > 0.24)

        // 緑: 白文字なのに地が明るすぎるので、色味を保ったまま上限まで暗くする。
        let green = await ArtworkPalette.extract(from: solid(0.1, 0.8, 0.1), band: .detail)
        let middle = green.stops.middle
        expect(!green.prefersDarkForeground)
        expect(middle.relativeLuminance <= 0.24 && middle.relativeLuminance > 0.23, "\(middle.relativeLuminance)")
        expect(isClose(middle.red / middle.green, 0.443 / 0.652) && middle.green < 0.64)

        let player = await ArtworkPalette.extract(from: solid(0.8, 0.8, 0.1), band: .player)
        expect(!player.prefersDarkForeground && isClose(player.stops.middle, 0.36, 0.36, 0.281))
        expect(player.stops.bottom == player.stops.middle.scaled(by: 0.475))
    }

    private static func extractsMeshAnchors() async {
        func anchors(_ image: CGImage) async -> ArtworkPalette.MeshAnchors {
            await ArtworkPalette.extract(from: image, band: .player).meshAnchors
        }
        func color(_ red: Double, _ green: Double, _ blue: Double) -> CGColor {
            CGColor(srgbRed: red, green: green, blue: blue, alpha: 1)
        }

        // 面積の広い順に、赤・青・緑がそのまま 3 色へ割り当たる。
        let mixed = await anchors(
            stripes([(4, color(0.8, 0.1, 0.1)), (3, color(0.1, 0.1, 0.8)), (1, color(0.1, 0.8, 0.1))]))
        expect(mixed.primary.red > mixed.primary.blue && isClose(mixed.primary.green, mixed.primary.blue))
        expect(mixed.secondary.blue > mixed.secondary.red && mixed.secondary.blue > mixed.secondary.green)
        expect(mixed.tertiary.green > mixed.tertiary.red && mixed.tertiary.green > mixed.tertiary.blue)
        expect(mixed.deep.relativeLuminance < mixed.primary.relativeLuminance)

        // 1 色だけなら両隣の色相（橙と赤紫）で補い、灰色なら色を作らない。
        let red = await anchors(solid(0.8, 0.1, 0.1))
        expect(red.secondary.green > red.secondary.blue && red.tertiary.blue > red.tertiary.green, "\(red)")
        let gray = await anchors(solid(0.5, 0.5, 0.5))
        for anchor in [gray.primary, gray.secondary, gray.tertiary, gray.deep] {
            expect(anchor.red == anchor.green && anchor.green == anchor.blue, "\(anchor)")
        }

        // どのジャケットでも、白い文字との比が 7.2 対 1 を割らない。
        let levels = [0.0, 0.25, 0.5, 0.75, 1.0]
        for red in levels {
            for green in levels {
                for blue in levels {
                    let mesh = await anchors(solid(red, green, blue))
                    for anchor in [mesh.primary, mesh.secondary, mesh.tertiary, mesh.deep] {
                        expect(anchor.relativeLuminance <= 0.096, "\(red) \(green) \(blue): \(anchor)")
                        expect(1.05 / (anchor.relativeLuminance + 0.05) >= 7.2)
                        expect(max(anchor.red, anchor.green, anchor.blue) >= 0.2, "the mesh must not go black")
                    }
                }
            }
        }

        expect(mixed + .zero == mixed && mixed - mixed == .zero)
        var doubled = mixed
        doubled.scale(by: 2)
        expect(doubled == mixed + mixed)
        expect(isClose(doubled.magnitudeSquared, mixed.magnitudeSquared * 4))
    }

    private static func composesColors() {
        typealias Components = ArtworkPalette.Components
        let white = Components(red: 1, green: 1, blue: 1)
        let half = Components(red: 0.5, green: 0.25, blue: 0.125)
        expect(isClose(white.luminance, 1) && isClose(white.relativeLuminance, 1))
        expect(Components.zero.luminance == 0 && Components.zero.relativeLuminance == 0)
        expect(half.capped(toRelativeLuminance: 1) == half)
        expect(isClose(white.blended(toward: 0, amount: 0.1), 0.9, 0.9, 0.9))
        expect(isClose(half.shifted(by: 0.6), 1, 0.85, 0.725))
        expect(isClose(half.shifted(by: -0.2), 0.3, 0.05, 0))

        expect(half + .zero == half && half - half == .zero)
        expect((white - half) + half == white)
        var doubled = half
        doubled.scale(by: 2)
        expect(doubled == half + half)
        expect(half.magnitudeSquared == 0.25 + 0.0625 + 0.015625)

        let stops = ArtworkPalette.Stops(top: white, middle: half, bottom: .zero)
        expect(stops + .zero == stops && stops - stops == .zero)
        var scaled = stops
        scaled.scale(by: 2)
        expect(scaled == stops + stops)
        expect(stops.magnitudeSquared == white.magnitudeSquared + half.magnitudeSquared)
    }

    private static func sortsAndFiltersLibrary() {
        let items = [
            item("c", name: "Cherry", albumArtist: "Beta", year: 2001),
            item("a", name: "Apple", albumArtist: "Beta"),
            item("b", name: "Banana", albumArtist: "Alpha", year: 2001),
            item("d", name: "Damson", year: 2020) { $0.artists = ["Gamma"] },
        ]
        expect(LibrarySort.title.sort(items).map(\.id) == ["a", "b", "c", "d"])
        expect(LibrarySort.artist.sort(items).map(\.id) == ["b", "a", "c", "d"])
        expect(LibrarySort.year.sort(items).map(\.id) == ["d", "b", "c", "a"])
        let server = [LibrarySort.title, .artist, .year, .recentlyAdded].map(\.jellyfinSort)
        expect(server.map(\.sortBy) == ["SortName", "AlbumArtist,SortName", "ProductionYear,SortName", "DateCreated"])
        expect(server.map(\.sortOrder) == ["Ascending", "Ascending", "Descending", "Descending"])
        expect(items.continuing(after: "a").map(\.id) == ["b", "d", "c", "a"] && items.continuing(after: nil) == items)

        expect(items.matching("  \n") == items)
        expect(items.matching(" bANa ").map(\.id) == ["b"])
        expect(items.matching("beta").map(\.id) == ["c", "a"])
        expect(items.matching("gamma").map(\.id) == ["d"])
        expect(items.matching("zzz").isEmpty)

        let keys = ["abc", "Zed", "1st", "!bang", "", "あい", "漢字"].map(LibrarySectionIndex.sectionKey)
        expect(keys == ["A", "Z", "#", "#", "#", "あ", "漢"], "\(keys)")
        let sections = LibrarySectionIndex.sections(from: [item("9"), item("apple"), item("Avocado"), item("banana")])
        expect(sections.map(\.key) == ["#", "A", "B"])
        expect(sections.map { $0.tracks.map(\.id) } == [["9"], ["apple", "Avocado"], ["banana"]])
    }

    private static func dividesJapaneseSectionIndex() {
        let names = ["ぁ", "ヴ", "ガ", "ｶﾞ", "ぞ", "ッ", "ナ", "ぱ", "も", "ょ", "レ", "ん", "ー", "々", "Ａ", "Éclair"]
        let keys = names.map(LibrarySectionIndex.sectionKey)
        let expected = ["あ", "あ", "か", "か", "さ", "た", "な", "は", "ま", "や", "ら", "わ", "#", "漢", "A", "E"]
        expect(keys == expected, "\(keys)")

        // 異なる漢字がいくら並んでも 1 区分に収まる。
        let kanji = (0..<200).map { offset in
            item("k\(offset)", name: String(Character(Unicode.Scalar(0x4E00 + offset)!)))
        }
        expect(LibrarySectionIndex.sections(from: kanji).map(\.key) == ["漢"])

        // 区分けしても、曲一覧の並び（再生順）は崩れない。
        let mixed = ["1st", "Apple", "あさ", "アメ", "かぜ", "ガラス", "わ", "愛", "夜"].map { item($0, name: $0) }
        let sorted = LibrarySort.title.sort(mixed.reversed())
        let flattened = LibrarySectionIndex.sections(from: sorted).flatMap(\.tracks)
        expect(flattened == sorted, "\(sorted.map(\.id)) != \(flattened.map(\.id))")
    }

    private static func thinsSectionIndex() {
        expect(LibrarySectionIndex.visiblePositions(count: 5, capacity: 10) == [0, 1, 2, 3, 4])
        expect(LibrarySectionIndex.visiblePositions(count: 5, capacity: 0).isEmpty)
        expect(LibrarySectionIndex.visiblePositions(count: 5, capacity: 1) == [0])
        for count in [30, 37, 120] {
            for capacity in [2, 7, 29] {
                let positions = LibrarySectionIndex.visiblePositions(count: count, capacity: capacity)
                expect(positions.count == capacity, "\(count)/\(capacity): \(positions.count)")
                expect(positions.first == 0 && positions.last == count - 1)
                expect(Set(positions).count == capacity, "duplicated label at \(count)/\(capacity)")
                // 帯の字の位置をなぞると、その字の区分に着く。
                for (row, position) in positions.enumerated() {
                    let fraction = Double(row) / Double(capacity - 1)
                    expect(LibrarySectionIndex.position(atFraction: fraction, count: count) == position)
                }
            }
        }
        expect(LibrarySectionIndex.position(atFraction: -1, count: 10) == 0)
        expect(LibrarySectionIndex.position(atFraction: 2, count: 10) == 9)
    }

    private static func indexesWholeLibrary() {
        let ascii = ["#"] + "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map(String.init)
        let kana = ["あ", "か", "さ", "た", "な", "は", "ま", "や", "ら", "わ", "漢"]
        let english = Locale(identifier: "en_US")
        expect(LibrarySectionIndex.fullIndexKeys(locale: english, loadedKeys: ["A"]) == ascii)
        expect(LibrarySectionIndex.fullIndexKeys(locale: Locale(identifier: "ja_JP")) == ascii + kana)
        expect(LibrarySectionIndex.fullIndexKeys(locale: english, loadedKeys: ["漢", "B"]) == ascii + kana)
        expect(LibrarySectionIndex.fullIndexKeys(locale: english, loadedKeys: ["Д"]) == ascii + ["Д"])
    }

    private static func locatesUnloadedSections() async throws {
        // 大文字と小文字を分けて並べる版（10.10 まで）と、区別しない版（10.11 以降）の両方で確かめる。
        let words = ["Apple", "Banana", "Undertow", "under", "夜", "かぜ"]
        let names = (0..<897).map { "\(words[$0 % 6]) \($0)" } + ["[x]", "_y", "1st"]
        for sorted in [names.sorted(), names.sorted { ($0.lowercased(), $0) < ($1.lowercased(), $1) }] {
            for key in ["A", "B", "U", "か", "漢", "Q", "龍"] {
                var requests = 0
                let start = try await LibrarySectionIndex.startIndex(of: key, total: 900, pageSize: 100) {
                    from, count in
                    requests += 1
                    return sorted.dropFirst(from).prefix(count).map { item($0) }
                }
                // 該当する曲が無いときだけ、ほかの照合順序でも探し直す。
                expect(requests <= (["Q", "龍"].contains(key) ? 12 : 5), "\(key): \(requests)")
                let found = sorted.dropFirst(start).first.map(LibrarySectionIndex.sectionKey)
                expect(found == ["Q": "U", "龍": nil][key, default: key], "\(key) -> \(found ?? "end")")
                expect(start == 0 || LibrarySectionIndex.sectionKey(for: sorted[start - 1]) != key, key)
            }
        }
    }

    private static func classifiesReleases() {
        func isShort(_ name: String, tracks: Int? = 10) -> Bool {
            ArtistReleaseClassifier.isSingleOrEP(item("x", name: name) { $0.childCount = tracks })
        }
        for name in ["Song Single", "Song-Single", "Night EP", "Night-ep", "A Single Edition", "A EP Remix"] {
            expect(isShort(name), name)
        }
        for name in ["Deep", "Epic", "Singles Collection"] {
            expect(!isShort(name), name)
        }
        expect(isShort("Short", tracks: 3) && !isShort("Long", tracks: 4) && !isShort("Unknown", tracks: nil))

        let artist = item("artist", name: "Beyonce") { $0.genres = ["Pop", "Soul"] }
        let related = [
            item("by-id") { $0.artistItems = [NameIdPair(id: "artist", name: nil)] },
            item("by-album-id") { $0.albumArtists = [NameIdPair(id: "artist", name: nil)] },
            item("by-name") { $0.artists = [" BEYONCÉ "] },
            item("by-album-artist", albumArtist: "beyoncé"),
            item("title", name: "Best of beyonce"),
            item("overview") { $0.overview = "Songs by BEYONCE." },
        ]
        let unrelated = item("other", albumArtist: "Someone")
        let playlists = ArtistReleaseClassifier.playlists(related + [unrelated], for: artist)
        expect(playlists == related, "\(playlists.map(\.id))")

        let candidates = [
            artist,
            item("soul") { $0.genres = [" SOUL "] },
            item("rock") { $0.genres = ["Rock"] },
            item("none"),
        ]
        expect(ArtistReleaseClassifier.similarArtists(to: artist, in: candidates).map(\.id) == ["soul"])
        expect(ArtistReleaseClassifier.similarArtists(to: item("artist"), in: candidates).isEmpty)
    }

    private static func dividesPlayerHeight() {
        func layout(_ height: CGFloat, media: CGFloat, title: CGFloat = 60, seek: CGFloat = 60) -> PlayerLayout {
            PlayerLayout(height: height, artworkMedia: media, titleMinimum: title, seekMinimum: seek)
        }
        func checkFloors(_ value: PlayerLayout, height: CGFloat, title: CGFloat = 60, seek: CGFloat = 80) {
            expect(value.title >= title - 0.001 && value.seek >= seek)
            expect(value.transport >= 64 - 0.001 && value.volume >= 44 - 0.001)
            expect(value.bottom == PlayerLayout.bottomHeight)
            expect(value.controlsHeight == value.seek + value.transport + value.volume + value.bottom)
            expect(value.media >= max(44, height * 0.07) + 96 - 0.001)
        }
        for height: CGFloat in [844, 667] {
            for media: CGFloat in [0, 400, 2000] { checkFloors(layout(height, media: media), height: height) }
        }
        for media: CGFloat in [0, 400, 2000] {
            checkFloors(layout(480, media: media, title: 140, seek: 110), height: 480, title: 140, seek: 110)
        }

        // 借りる順は音量 → 曲名 → 再生ボタン。
        let base = layout(844, media: 0)
        let fromVolume = layout(844, media: base.media + 10)
        expect(isClose(Double(fromVolume.volume), Double(base.volume - 10)))
        expect(fromVolume.title == base.title && fromVolume.transport == base.transport)

        let fromTitle = layout(844, media: base.media + 30)
        expect(isClose(Double(fromTitle.volume), 44) && fromTitle.title < base.title)
        expect(fromTitle.transport == base.transport)

        let fromTransport = layout(844, media: base.media + 70)
        expect(isClose(Double(fromTransport.title), 60) && fromTransport.transport < base.transport)
        expect(isClose(Double(fromTransport.media), Double(base.media + 70)))

        let exhausted = layout(844, media: 2000)
        expect(isClose(Double(exhausted.transport), 64) && exhausted.seek == base.seek)
        expect(exhausted.media < 2000)
    }

    private static func formatsLabels() {
        for value: TimeInterval in [-1, .nan, .infinity] { expect(value.timeLabel == "‒‒:‒‒") }
        let cases: [(TimeInterval, String)] = [
            (0, "0:00"), (59.4, "0:59"), (59.6, "1:00"), (3599, "59:59"), (3600, "1:00:00"), (3753, "1:02:33"),
        ]
        for (value, label) in cases { expect(value.timeLabel == label, "\(value) -> \(value.timeLabel)") }
        expect(TimeInterval(187).remainingLabel == "-3:07")

        // 年と曲数の字面は言語設定で桁区切りや語順が変わるので、構成だけを見る。
        let both = item("x", year: 2023) { $0.childCount = 12 }.albumSubtitle.components(separatedBy: " · ")
        expect(both.count == 2 && both[0].hasSuffix("年") && both[1].contains("12"), "\(both)")
        expect(!item("x", year: 2023).albumSubtitle.contains("·"))
        expect(item("x").albumSubtitle.isEmpty)
        let oldRelease = item("x", year: 1975).albumSubtitle
        expect(oldRelease.hasPrefix("1975"), "year must not be grouped: \(oldRelease)")
    }

    private static func decodesModels() throws {
        func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
            try JSONDecoder().decode(type, from: Data(json.utf8))
        }
        let empty = try decode(QueryResult<MediaItem>.self, "{}")
        expect(empty.items.isEmpty && empty.totalRecordCount == 0 && empty.startIndex == 0)
        let partial = try decode(QueryResult<MediaItem>.self, #"{"items":[{"id":"a","type":"Movie"},{"id":"b"}]}"#)
        expect(partial.totalRecordCount == 2)
        expect(partial.items[0].type == .unknown && partial.items[1].type == nil)
        expect(partial.items[1].displayName == String(localized: "不明なタイトル"))

        var track = item("track", albumArtist: "Album Artist")
        expect(track.displayArtist == "Album Artist")
        track.artists = ["One", "Two"]
        expect(track.displayArtist == "One、Two")
        track.artistItems = []
        expect(track.displayArtist == "One、Two")
        track.artistItems = [NameIdPair(id: "1", name: "First"), NameIdPair(id: "2", name: "Second")]
        expect(track.displayArtist == "First、Second")

        expect(track.artworkSource?.itemID == "track" && track.artworkSource?.tag == nil)
        track.albumId = "album"
        expect(track.artworkSource?.itemID == "album" && track.artworkSource?.tag == nil)
        track.albumPrimaryImageTag = "album-tag"
        expect(track.artworkSource?.itemID == "album" && track.artworkSource?.tag == "album-tag")
        track.imageTags = ImageTags(primary: "own-tag")
        expect(track.artworkSource?.itemID == "track" && track.artworkSource?.tag == "own-tag")

        expect(LyricLine(start: 25_000_000, text: "a").startSeconds == 2.5)
        expect(LyricLine(start: nil, text: "a").startSeconds == nil)
    }
}
