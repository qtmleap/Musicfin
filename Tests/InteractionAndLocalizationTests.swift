import CoreGraphics
import Foundation
import ImageIO
import SwiftUI

/// `assert` は `-O` で消えて検証が素通りするため、最適化に関係なく失敗させる。
private nonisolated func expect(_ condition: @autoclosure () -> Bool, _ message: String = "", line: UInt = #line) {
    guard !condition() else { return }
    FileHandle.standardError.write(Data("InteractionAndLocalizationTests failed at line \(line): \(message)\n".utf8))
    exit(1)
}

/// `BrowseComponents.swift` を画像読み込みの一式なしで組み立てるための代役。
struct ArtworkView: View {
    init(item: MediaItem, size: CGFloat, cornerRadius: CGFloat) {}
    var body: some View { EmptyView() }
}

@main
struct InteractionAndLocalizationTests {
    static func main() throws {
        suppressesSearchEcho()
        arbitratesSeek()
        arbitratesDismiss()
        try pinsCoordinatorDecisions()
        selectsPadMiniPlayerLayout()
        dividesAlbumGrid()
        try appliesEveryOrientation()
        try decodesExplicitNull()
        print("Interaction: search echo, gestures, iPad mini player, grid, EXIF and explicit null passed")
    }

    // MARK: - 検索欄の echo

    private static func suppressesSearchEcho() {
        var tracker = SearchFieldEchoTracker()
        func type(_ texts: String...) {
            for text in texts { tracker.recordSent(text) }
        }
        func apply(_ incoming: String, over field: String, marked: Bool = false) -> Bool {
            tracker.shouldApply(incoming, fieldText: field, hasMarkedText: marked)
        }

        type("R", "Ra", "Ray")
        expect(!apply("R", over: "Ray"), "stale echo overwrote newer input")
        expect(tracker.sentTexts == ["Ra", "Ray"])
        expect(!apply("Ra", over: "Ray"))
        expect(tracker.sentTexts == ["Ray"])

        // sidebar の選び直しは、未消化の履歴があっても届く。
        expect(apply("", over: "Ray"), "external clear was ignored")
        expect(tracker.sentTexts.isEmpty)

        type("a", "")
        expect(!apply("", over: ""))
        expect(tracker.sentTexts.isEmpty, "identical value must consume the echo history")
        type("b")
        expect(apply("", over: "b"), "consumed empty echo swallowed an external clear")

        type("x", "y")
        expect(!apply("z", over: "z"))
        expect(tracker.sentTexts == ["x", "y"], "unsent identical value must not touch history")
        tracker.endEditing()

        // 同値で消費した値がもう一度遅れて届くと、外からの値として書き戻す。履歴を残さない代償。
        type("R")
        expect(!apply("R", over: "R"))
        type("Ra")
        expect(apply("R", over: "Ra"))
        expect(tracker.sentTexts.isEmpty)

        type("a", "", "a")
        expect(!apply("a", over: "a"))
        expect(tracker.sentTexts == ["", "a"], "only the oldest matching echo may be consumed")
        tracker.endEditing()

        type("に", "にほ")
        expect(!apply("", over: "にほ", marked: true), "marked text was overwritten")
        expect(!apply("に", over: "にほ", marked: true))
        expect(tracker.sentTexts == ["に", "にほ"], "marked text must not consume history")
        expect(apply("", over: "日本"), "external value was lost after composition")

        type("a")
        tracker.endEditing()
        expect(tracker.sentTexts.isEmpty)
        expect(apply("a", over: "b"), "history survived the end of editing")
        expect(tracker.shouldApply("a", fieldText: nil, hasMarkedText: false))
    }

    // MARK: - ジェスチャー

    private static func arbitratesSeek() {
        func first(_ x: CGFloat, _ y: CGFloat) -> PlayerGestureMath.SeekMove {
            PlayerGestureMath.seekMove(isTracking: false, movement: CGPoint(x: x, y: y))
        }
        for sign in [CGFloat(1), -1] {
            expect(first(9.999 * sign, 0) == .undecided)
            expect(first(0, 9.999 * sign) == .undecided)
            expect(first(10 * sign, 0) == .begin)
            expect(first(0, 10 * sign) == .yield)
            expect(first(14.999 * sign, 10) == .yield)
            expect(first(15 * sign, 10) == .yield, "exactly 1.5 is not horizontal")
            expect(first(15.001 * sign, -10) == .begin)
        }
        // 距離は長いほうの軸で測る。斜めの移動量の合成ではない。
        expect(first(9, 9) == .undecided)
        for movement in [CGPoint(x: 0, y: 200), CGPoint(x: -200, y: 0), .zero] {
            expect(PlayerGestureMath.seekMove(isTracking: true, movement: movement) == .change)
        }
        for interrupted in [false, true] {
            expect(PlayerGestureMath.seekRelease(isTracking: false, isInterrupted: interrupted) == .failed)
        }
        expect(PlayerGestureMath.seekRelease(isTracking: true, isInterrupted: false) == .ended)
        expect(PlayerGestureMath.seekRelease(isTracking: true, isInterrupted: true) == .cancelled)
    }

    private static func arbitratesDismiss() {
        func slop(_ x: CGFloat, _ y: CGFloat) -> Bool {
            PlayerGestureMath.hasDismissDirectionSlop(CGPoint(x: x, y: y))
        }
        expect(!slop(9.999, 0) && slop(10, 0) && slop(0, -10))
        expect(slop(6, 8) && slop(-6, -8) && !slop(6, 7.99), "slop is the euclidean distance")

        func atTop(_ offset: CGFloat, inset: CGFloat) -> Bool {
            PlayerGestureMath.isAtTop(contentOffsetY: offset, adjustedTopInset: inset)
        }
        expect(atTop(-100, inset: 100) && atTop(-99.5, inset: 100) && atTop(-140, inset: 100))
        expect(!atTop(-99.49, inset: 100) && !atTop(200, inset: 100))
        expect(atTop(0.5, inset: 0) && !atTop(0.501, inset: 0))

        func begins(_ x: CGFloat, _ y: CGFloat, inScroll: Bool = false, atTop: Bool = true) -> Bool {
            PlayerGestureMath.shouldBeginDismiss(
                translation: CGPoint(x: x, y: y), startsInScrollView: inScroll, startedAtTop: atTop)
        }
        expect(begins(0, 10) && begins(9.999, 10) && begins(-9.999, 10))
        expect(!begins(10, 10) && !begins(-10.001, 10))
        expect(!begins(0, 0) && !begins(0, -10), "upward drags belong to the content")
        expect(begins(0, 10, inScroll: true, atTop: true))
        expect(!begins(0, 10, inScroll: true, atTop: false), "mid-scroll start must stay a scroll")
        expect(begins(0, 10, inScroll: false, atTop: false))

        func fraction(_ y: CGFloat, of height: CGFloat) -> CGFloat {
            PlayerGestureMath.dismissFraction(translationY: y, height: height)
        }
        expect(fraction(33, of: 100) == 0.33 && fraction(-10, of: 100) == 0 && fraction(150, of: 100) == 1)
        expect(fraction(0.5, of: 0) == 0.5, "a zero height must not divide by zero")

        func finishes(_ progress: CGFloat, _ velocity: CGFloat) -> Bool {
            PlayerGestureMath.shouldFinishDismiss(progress: progress, velocityY: velocity)
        }
        expect(!finishes(0.33, 800) && finishes(0.3301, 0) && finishes(0, 800.001))
        expect(!finishes(0.2, -2000), "an upward flick must not dismiss")
        expect(finishes(0.5, -2000), "progress alone is enough")
    }

    /// 担い手は実際の接触なしに動かせないので、共有判定を通っていることをソースで固定する。
    /// 条件を写して持ち直すと、ここで検証した境界値と実機の挙動がずれる。
    private static func pinsCoordinatorDecisions() throws {
        let source = try String(
            contentsOfFile: "Musicfin/Features/NowPlaying/PlayerPresentationCoordinator.swift", encoding: .utf8)
        expect(
            source.contains("PlayerGestureMath.shouldFinishDismiss("),
            "coordinator must use the shared finish rule")
        expect(
            source.contains("PlayerGestureMath.shouldBeginDismiss("),
            "coordinator must use the shared begin rule")
    }

    // MARK: - iPad のミニプレイヤー

    private static func selectsPadMiniPlayerLayout() {
        func check(_ width: CGFloat, compact: Bool) {
            expect(PadMiniPlayerLayout.isCompact(detailWidth: width) == compact, "detail width \(width)")
        }
        // 実測前の 0 では操作を減らさない。
        check(0, compact: false)
        // iPad mini・無印・11 インチの縦向き。
        for width in [CGFloat(464.5), 540.5, 554.5] { check(width, compact: true) }
        check(631.9, compact: true)
        check(632, compact: false)
        // 13 インチは両方の向きで全操作を保つ。
        for width in [CGFloat(744.5), 1086.5] { check(width, compact: false) }
    }

    // MARK: - グリッド寸法

    private static func dividesAlbumGrid() {
        func check(_ width: CGFloat, margin: CGFloat = 20, columns: Int, size: CGFloat) {
            let metrics = AlbumGridMetrics(width: width, horizontalMargin: margin)
            expect(metrics.columns == columns, "width \(width): \(metrics.columns) columns")
            expect(abs(metrics.size - size) < 0.001, "width \(width): size \(metrics.size)")
        }
        check(0, columns: 1, size: 1)
        check(359.999, columns: 1, size: 319.999)
        check(360, columns: 2, size: 154)
        check(599.999, columns: 2, size: 273.9995)
        check(600, columns: 3, size: 536.0 / 3)
        // 3 列と 4 列が 200 pt から等距離になるのは 754.857 pt。
        check(754.8, columns: 3, size: (714.8 - 24) / 3)
        check(754.9, columns: 4, size: (714.9 - 36) / 4)
        check(900, margin: 34.5, columns: 4, size: 198.75)

        for width in stride(from: CGFloat(600), through: 2000, by: 0.5) {
            let metrics = AlbumGridMetrics(width: width)
            let count = CGFloat(metrics.columns)
            expect(abs(metrics.size * count + 12 * (count - 1) - (width - 40)) < 0.001, "overflow at \(width)")
            for neighbor in [metrics.columns - 1, metrics.columns + 1] where neighbor >= 3 {
                let other = (width - 40 - CGFloat(neighbor - 1) * 12) / CGFloat(neighbor)
                expect(abs(metrics.size - 200) <= abs(other - 200) + 0.001, "\(neighbor) is closer at \(width)")
            }
        }
        let metrics = AlbumGridMetrics(width: 1000)
        expect(metrics.gridItems.count == metrics.columns)
        for item in metrics.gridItems {
            guard case .fixed(let size) = item.size else { return expect(false, "column is not fixed") }
            expect(size == metrics.size && item.spacing == 12)
        }
        expect(AlbumGridMetrics.rowSpacing == 19)
    }

    // MARK: - EXIF

    /// 4 象限を左上・右上・左下・右下の順に読む。向きごとの期待値は原画の並べ替えで表せる。
    private static func appliesEveryOrientation() throws {
        let permutations: [Int: [Int]] = [
            1: [0, 1, 2, 3], 2: [1, 0, 3, 2], 3: [3, 2, 1, 0], 4: [2, 3, 0, 1],
            5: [0, 2, 1, 3], 6: [2, 0, 3, 1], 7: [3, 1, 2, 0], 8: [1, 3, 0, 2],
        ]
        let source = Array("RGBW")
        for (orientation, order) in permutations.sorted(by: { $0.key < $1.key }) {
            guard let image = ArtworkImageDecoder.decode(try quadrants(orientation: orientation)) else {
                return expect(false, "orientation \(orientation) did not decode")
            }
            let swapsAxes = orientation >= 5
            expect(image.width == (swapsAxes ? 32 : 64) && image.height == (swapsAxes ? 64 : 32), "\(orientation)")
            let actual = try readQuadrants(image)
            let expected = order.map { source[$0] }
            expect(actual == expected, "orientation \(orientation): \(actual) != \(expected)")
        }
    }

    private enum FixtureFailure: Error { case image }

    private static func canvas(width: Int, height: Int) throws -> CGContext {
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw FixtureFailure.image }
        return context
    }

    private static func quadrants(orientation: Int) throws -> Data {
        let context = try canvas(width: 64, height: 32)
        // CGContext の原点は左下なので、画像の上段は y = 16 になる。
        let fills: [(x: Int, y: Int, red: CGFloat, green: CGFloat, blue: CGFloat)] = [
            (0, 16, 1, 0, 0), (32, 16, 0, 1, 0), (0, 0, 0, 0, 1), (32, 0, 1, 1, 1),
        ]
        for fill in fills {
            context.setFillColor(CGColor(red: fill.red, green: fill.green, blue: fill.blue, alpha: 1))
            context.fill(CGRect(x: fill.x, y: fill.y, width: 32, height: 16))
        }
        let data = NSMutableData()
        guard let image = context.makeImage(),
            let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)
        else { throw FixtureFailure.image }
        let properties: [CFString: Any] = [
            kCGImagePropertyOrientation: orientation,
            kCGImageDestinationLossyCompressionQuality: 1.0,
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw FixtureFailure.image }
        return data as Data
    }

    /// 象限の中心だけを読み、JPEG の境界のにじみに依存しない。
    private static func readQuadrants(_ image: CGImage) throws -> [Character] {
        let width = image.width
        let height = image.height
        let context = try canvas(width: width, height: height)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { throw FixtureFailure.image }
        return [(1, 1), (3, 1), (1, 3), (3, 3)].map { column, row in
            let start = (height * row / 4 * width + width * column / 4) * 4
            let lit = (0..<3).map { bytes[start + $0] > 128 }
            switch lit {
            case [true, false, false]: return "R"
            case [false, true, false]: return "G"
            case [false, false, true]: return "B"
            case [true, true, true]: return "W"
            default: return "?"
            }
        }
    }

    // MARK: - 明示 null

    private static func decode<Value: Decodable>(_ type: Value.Type, _ json: String) throws -> Value {
        try JellyfinCoding.decoder.decode(type, from: Data(json.utf8))
    }

    private static func rejects<Value: Decodable>(_ type: Value.Type, _ json: String) -> Bool {
        do {
            _ = try decode(type, json)
            return false
        } catch {
            return error is DecodingError
        }
    }

    private static func decodesExplicitNull() throws {
        let keys = [
            "Name", "Type", "ServerId", "Album", "AlbumId", "AlbumArtist", "AlbumArtists", "ArtistItems", "Artists",
            "IndexNumber", "ParentIndexNumber", "ProductionYear", "RunTimeTicks", "ChildCount", "Genres", "Overview",
            "ImageTags", "AlbumPrimaryImageTag", "BackdropImageTags", "ParentBackdropImageTags", "UserData",
        ]
        let fields = keys.map { "\"\($0)\":null" }.joined(separator: ",")
        let item = try decode(MediaItem.self, "{\"Id\":\"a\",\(fields)}")
        expect(item == MediaItem(id: "a"), "explicit null must equal an omitted field")
        expect(item.displayArtist == nil && item.duration == nil && !item.isFavorite)
        expect(item.artworkSource?.itemID == "a" && item.artworkSource?.tag == nil)

        let nested = try decode(
            MediaItem.self,
            """
            {"Id":"a","AlbumId":"al","AlbumPrimaryImageTag":null,
            "ImageTags":{"Primary":null,"Backdrop":null,"Logo":null,"Banner":null},
            "UserData":{"IsFavorite":null,"Played":null,"PlayCount":null,"PlaybackPositionTicks":null}}
            """)
        expect(nested.imageTags == ImageTags() && nested.userData == UserItemData() && !nested.isFavorite)
        expect(nested.artworkSource?.itemID == "al" && nested.artworkSource?.tag == nil)
        expect(rejects(MediaItem.self, "{\"Id\":null}"), "id is required")

        let response = try decode(
            LyricResponse.self, "{\"Lyrics\":[{\"Start\":null,\"Text\":\"x\"},{\"Start\":0,\"Text\":\"y\"}]}")
        let lines = response.lyrics ?? []
        expect(lines.count == 2)
        expect(lines.first?.start == nil && lines.first?.startSeconds == nil && lines.first?.id == "-1-x")
        expect(lines.last?.startSeconds == 0, "zero must stay distinct from null")
        let empty = try decode(LyricResponse.self, "{\"Lyrics\":null}")
        expect(empty.lyrics == nil)
        expect(rejects(LyricLine.self, "{\"Start\":0,\"Text\":null}"), "text is required")

        let page = try decode(
            QueryResult<MediaItem>.self, "{\"Items\":null,\"TotalRecordCount\":null,\"StartIndex\":null}")
        expect(page.items.isEmpty && page.totalRecordCount == 0 && page.startIndex == 0)
    }
}
