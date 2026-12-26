import CoreGraphics
import Foundation
import SwiftUI

/// アートワークから作った画面の配色（仕様 1.2 章）。
/// 数値だけを持つ値型にしてあるのは、走査を MainActor の外で回して結果だけを戻すため。
/// 型ごと `nonisolated` にするのは、既定が MainActor 隔離のこの設定では、
/// 走査を外へ出しても途中で呼ぶ変換や定数が MainActor に残って戻されてしまうため。
nonisolated struct ArtworkPalette: Equatable, Sendable {
    /// 明度の帯。詳細 2 画面は明るく、フルプレイヤー側は暗い。同じ色を使い回さない（仕様 1.2 章）。
    enum Band: Sendable {
        case detail
        case player

        /// 彩度の上限。取り出した色がこれより鮮やかでも、帯の側へ寄せる。
        var maximumSaturation: Double {
            switch self {
            case .detail: 0.32
            case .player: 0.22
            }
        }

        /// 帯の明度。詳細は実測 2 点（彩度 32%→明度 65%、彩度 11%→明度 74%）を通る直線、
        /// フルプレイヤーは固定（仕様 1.2 章）。**点が 2 つしか無いので、3 例目が外れたら式を直す。**
        func value(forSaturation saturation: Double) -> Double {
            switch self {
            case .detail: 0.78 - 0.4 * saturation
            case .player: 0.36
            }
        }

        /// 上端の倍率。基準色（倍率 1.0 の点）に対する比（仕様 1.2 章 手順 5）。
        var topScale: Double {
            switch self {
            case .detail: 0.94
            case .player: 0.99
            }
        }

        /// 下端の倍率。フルプレイヤーは詳細の 0.89 では足りず、Apple の実測は 0.475 まで落ちる。
        var bottomScale: Double {
            switch self {
            case .detail: 0.89
            case .player: 0.475
            }
        }

        /// 両端の間に置く点。位置と、基準色に対する倍率の組。**数も位置も帯で違う。**
        /// `.detail` は最大付近が平坦で一点に決められないので、その範囲の中の 30% を 1 点だけ置く。
        /// `.player` は最大が 10% にあり、そこから下端まで直線では下りない。
        /// 0.10→1.0 と 1.0→0.475 を直線で結ぶと 30% が 0.883・60% が 0.708 になり、
        /// 実測の 0.93 / 0.845 から離れるので、途中の 2 点を省かない（仕様 1.2 章）。
        var innerStops: [(location: Double, scale: Double)] {
            switch self {
            case .detail: [(0.3, 1.0)]
            case .player: [(0.1, 1.0), (0.3, 0.93), (0.6, 0.845)]
            }
        }
    }

    /// 縦グラデーションの両端と基準色。途中の点は帯ごとに数が違うので、基準色から作る（仕様 1.2 章 手順 5）。
    var stops: Stops
    /// フルプレイヤーのメッシュの 4 色。詳細の帯は縦グラデーションだけで塗るので、`stops` の写しを持つ。
    var meshAnchors: MeshAnchors
    /// 前景を暗くするか。基準色の輝度だけで決まり、場所ごとには変えない（仕様 1.2 章 手順 6）。
    var prefersDarkForeground: Bool

    /// アートワークが取れないときの無彩色。定数を別に置かず、彩度 0 を帯の式へ入れて作る。
    /// 詳細は明度 78%（灰 199・前景は黒）、フルプレイヤーは 36%（灰 92・前景は白）になる。
    /// 78% 自体に根拠があるわけではなく、**帯の式の端がそこだから**であって、
    /// 帯を直せば既定色も一緒に動く。数値を別に書くと片方だけ古くなる（仕様 1.2 章 手順 3）。
    static func neutral(band: Band) -> Self { make(hue: 0, saturation: 0, band: band) }
}

// MARK: - グラデーションの 3 点

nonisolated extension ArtworkPalette {
    /// sRGB の 0…1。`VectorArithmetic` にしてあるのは、曲が変わったときに RGB で補間するため。
    /// HSV の色相で補間すると関係のない色を一周する（仕様 1.2 章）。
    struct Components: Equatable, Sendable, VectorArithmetic {
        var red: Double = 0
        var green: Double = 0
        var blue: Double = 0

        /// BT.601 の輝度。**sRGB の値をそのまま入れ、線形化しない**（仕様 1.2 章）。
        /// **前景を白と黒のどちらにするかだけ**を決める値で、下の `relativeLuminance` とは別物。
        /// WCAG の相対輝度で計算するとアルバムもプレイリストも同じ側へ落ち、実測の反転を再現できない。
        var luminance: Double { 0.299 * red + 0.587 * green + 0.114 * blue }

        /// WCAG の相対輝度。**線形化してから重み付ける**。**文字との比を決めるのはこちら**で、
        /// 上の BT.601 とは係数も線形化の有無も違う。取り違えると白黒の判定が変わる。
        /// 緑 0.7152 と赤 0.2126 で重みが 3 倍以上違うので、HSV の V が同じでも比は色相で大きく変わる。
        var relativeLuminance: Double {
            func linear(_ component: Double) -> Double {
                component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }

        /// 3 成分へ同じ係数を掛ける。HSV の色相と彩度は比で決まるので変わらず、V だけが下がる。
        func scaled(by factor: Double) -> Self {
            Self(red: red * factor, green: green * factor, blue: blue * factor)
        }

        /// 相対輝度が `limit` を超えないところまで暗くする。
        /// 線形化の式に定数項があって係数を解析的に解けないので、単調性を使って 20 回で挟み込む。
        func capped(toRelativeLuminance limit: Double) -> Self {
            guard relativeLuminance > limit else { return self }
            var low = 0.0
            var high = 1.0
            for _ in 0..<20 {
                let mid = (low + high) / 2
                if scaled(by: mid).relativeLuminance > limit { high = mid } else { low = mid }
            }
            return scaled(by: low)
        }

        /// 純白（`target` 1）か純黒（0）へ `amount` だけ寄せる。
        func blended(toward target: Double, amount: Double) -> Self {
            Self(
                red: red * (1 - amount) + target * amount,
                green: green * (1 - amount) + target * amount,
                blue: blue * (1 - amount) + target * amount
            )
        }

        /// 3 成分に同じ量を足す（負なら引く）。色相と彩度の関係を崩さないための形。
        func shifted(by amount: Double) -> Self {
            Self(
                red: min(max(red + amount, 0), 1),
                green: min(max(green + amount, 0), 1),
                blue: min(max(blue + amount, 0), 1)
            )
        }

        static var zero: Self { Self() }

        static func + (lhs: Self, rhs: Self) -> Self {
            Self(red: lhs.red + rhs.red, green: lhs.green + rhs.green, blue: lhs.blue + rhs.blue)
        }

        static func - (lhs: Self, rhs: Self) -> Self {
            Self(red: lhs.red - rhs.red, green: lhs.green - rhs.green, blue: lhs.blue - rhs.blue)
        }

        mutating func scale(by rhs: Double) {
            red *= rhs
            green *= rhs
            blue *= rhs
        }

        var magnitudeSquared: Double { red * red + green * green + blue * blue }
    }

    /// 上端・基準・下端の 3 点。前景の判定に使うのは `middle` の 1 つだけ（仕様 1.2 章 手順 6）。
    /// 曲送りの補間はこの 3 点で行い、途中の点は描くときに `middle` から作る。
    /// 途中の点を持たせると帯ごとに要素数が変わり、`VectorArithmetic` の足し引きが組めない。
    struct Stops: Equatable, Sendable, VectorArithmetic {
        var top: Components = .zero
        var middle: Components = .zero
        var bottom: Components = .zero

        static var zero: Self { Self() }

        static func + (lhs: Self, rhs: Self) -> Self {
            Self(top: lhs.top + rhs.top, middle: lhs.middle + rhs.middle, bottom: lhs.bottom + rhs.bottom)
        }

        static func - (lhs: Self, rhs: Self) -> Self {
            Self(top: lhs.top - rhs.top, middle: lhs.middle - rhs.middle, bottom: lhs.bottom - rhs.bottom)
        }

        mutating func scale(by rhs: Double) {
            top.scale(by: rhs)
            middle.scale(by: rhs)
            bottom.scale(by: rhs)
        }

        var magnitudeSquared: Double {
            top.magnitudeSquared + middle.magnitudeSquared + bottom.magnitudeSquared
        }
    }

    /// メッシュの格子へ配る色。`Stops` と同じく RGB で補間する。
    struct MeshAnchors: Equatable, Sendable, VectorArithmetic {
        var primary: Components = .zero
        var secondary: Components = .zero
        var tertiary: Components = .zero
        var deep: Components = .zero

        static var zero: Self { Self() }

        static func + (lhs: Self, rhs: Self) -> Self {
            Self(
                primary: lhs.primary + rhs.primary, secondary: lhs.secondary + rhs.secondary,
                tertiary: lhs.tertiary + rhs.tertiary, deep: lhs.deep + rhs.deep)
        }

        static func - (lhs: Self, rhs: Self) -> Self {
            Self(
                primary: lhs.primary - rhs.primary, secondary: lhs.secondary - rhs.secondary,
                tertiary: lhs.tertiary - rhs.tertiary, deep: lhs.deep - rhs.deep)
        }

        mutating func scale(by rhs: Double) {
            primary.scale(by: rhs)
            secondary.scale(by: rhs)
            tertiary.scale(by: rhs)
            deep.scale(by: rhs)
        }

        var magnitudeSquared: Double {
            primary.magnitudeSquared + secondary.magnitudeSquared + tertiary.magnitudeSquared + deep.magnitudeSquared
        }
    }
}

// MARK: - 色の取り出し

nonisolated extension ArtworkPalette {
    /// 走査する一辺。原寸を全画素なめない（仕様 1.2 章 手順 1）。
    private static let sampleSide = 32
    /// 捨てる明度の上下。アルバムの最頻色が白になったのは上を捨てなかったため（仕様 1.2 章 手順 2）。
    private static let valueRange = 0.12...0.92
    /// 色相の桶の数。30° ごと（仕様 1.2 章 手順 3）。
    private static let hueBucketCount = 12

    /// アートワークから配色を作る。**呼び出し元の actor では走らせない。**
    /// `nonisolated` だけだと `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` の下で MainActor に残り、
    /// 32×32 とはいえ描画と走査で画面を止める。境界を越えるのは `Sendable` な `CGImage` と数値だけ。
    @concurrent nonisolated static func extract(from image: CGImage, band: Band) async -> Self {
        guard let pixels = downsample(image) else { return neutral(band: band) }

        // 桶ごとに `彩度 × 明度` の合計と、色相・彩度の素の平均を貯める。
        // 選ぶのは重みの最大の桶だが、そこから取る H と S は仕様どおり桶の平均にする。
        var weights = [Double](repeating: 0, count: hueBucketCount)
        var hues = [Double](repeating: 0, count: hueBucketCount)
        var saturations = [Double](repeating: 0, count: hueBucketCount)
        var counts = [Int](repeating: 0, count: hueBucketCount)

        for offset in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Double(pixels[offset + 3]) / 255
            // 透明な画素は捨てる。ここで黒を合成すると、余白の多いジャケットが黒を代表色にしてしまう。
            guard alpha > 0.01 else { continue }
            // premultiplied を戻してから HSV へ。戻さないと半透明部が実際より暗く見える。
            let red = Double(pixels[offset]) / 255 / alpha
            let green = Double(pixels[offset + 1]) / 255 / alpha
            let blue = Double(pixels[offset + 2]) / 255 / alpha
            let hsv = hsv(red: min(red, 1), green: min(green, 1), blue: min(blue, 1))
            guard valueRange.contains(hsv.value) else { continue }

            let bucket = min(Int(hsv.hue / 360 * Double(hueBucketCount)), hueBucketCount - 1)
            weights[bucket] += hsv.saturation * hsv.value
            hues[bucket] += hsv.hue
            saturations[bucket] += hsv.saturation
            counts[bucket] += 1
        }

        guard let best = weights.indices.max(by: { weights[$0] < weights[$1] }), counts[best] > 0 else {
            // 全画素を捨てたとき。白黒だけのジャケットはここへ来るので、無彩色の既定色で塗る。
            return neutral(band: band)
        }

        func average(_ bucket: Int) -> Tone {
            (hues[bucket] / Double(counts[bucket]), saturations[bucket] / Double(counts[bucket]))
        }
        let accents = weights.indices
            .filter { $0 != best && weights[$0] > weights[best] * minimumAccentShare }
            .sorted { weights[$0] > weights[$1] }
            .prefix(2)
        let dominant = average(best)
        return make(
            hue: dominant.hue, saturation: dominant.saturation, accents: accents.map(average), band: band)
    }

    private typealias Tone = (hue: Double, saturation: Double)
    /// 代表色に対してこの重みに届かない色は、にじみや圧縮の雑音とみなして画面へ広げない。Musicfin の決定値。
    private static let minimumAccentShare = 0.05
    /// メッシュの 1 色ごとの上限。白い文字に 7.2 対 1 以上を残し、どの色がどこへ来ても読めるようにする。
    private static let maximumMeshLuminance = 0.095

    /// 背景が 1 色に沈まないよう、足りない色は代表色の両隣の色相で補う。
    /// 無彩色のジャケットは彩度がほぼ 0 なので、色相をずらしても灰色のまま残る。
    private static func meshAnchors(dominant: Tone, accents: [Tone]) -> MeshAnchors {
        func ambient(_ tone: Tone, value: Double) -> Components {
            components(hue: tone.hue, saturation: min(tone.saturation, 0.42), value: value)
                .capped(toRelativeLuminance: maximumMeshLuminance)
        }
        let second = accents.first ?? (dominant.hue + 30, dominant.saturation)
        let third = accents.dropFirst().first ?? (dominant.hue - 30, dominant.saturation)
        return MeshAnchors(
            primary: ambient(dominant, value: 0.34), secondary: ambient(second, value: 0.31),
            tertiary: ambient(third, value: 0.28), deep: ambient(dominant, value: 0.22))
    }

    /// 白い文字を載せる地の相対輝度の上限。Apple のアルバム詳細の実測 0.238 に合わせた（仕様 1.2 章）。
    private static let maximumRelativeLuminance = 0.24

    /// 白い文字を載せる地にだけ上限を掛ける。**帯の式そのものは直さず、後から抑えるだけ**。
    /// 黒い文字のときは地が明るいほど読めるので触らない（Apple 実測 0.443 で 9.86 対 1）。
    /// フルプレイヤーの暗い帯も実測 0.071〜0.096 でもともと 7 対 1 以上あるため、
    /// 上限に掛からないことを当てにせず、掛けない側へ明示的に分ける。
    private static func limited(_ base: Components, band: Band, prefersDarkForeground: Bool) -> Components {
        switch band {
        case .detail where !prefersDarkForeground:
            base.capped(toRelativeLuminance: maximumRelativeLuminance)
        case .detail, .player:
            base
        }
    }

    /// 取り出した色相・彩度を帯へ正規化し、グラデーションと前景を決める（仕様 1.2 章 手順 4〜6）。
    private static func make(hue: Double, saturation: Double, accents: [Tone] = [], band: Band) -> Self {
        let dominant: Tone = (hue, saturation)
        let saturation = min(saturation, band.maximumSaturation)
        let value = band.value(forSaturation: saturation)
        let base = components(hue: hue, saturation: saturation, value: value)
        // 判定するのは基準色 1 つだけ。場所ごとに文字色を切り替えると、同じ画面で白黒が混ざる。
        // **暗くする前に決める。**暗くしても BT.601 は下がるだけなので、あとから白黒が覆ることはない。
        let prefersDarkForeground = base.luminance >= 0.6
        let middle = limited(base, band: band, prefersDarkForeground: prefersDarkForeground)
        let stops = Stops(
            // 両端の比は帯から引く。詳細は実測のアルバム詳細 162→172→153、
            // フルプレイヤーは Apple 実測の 0.99→…→0.475 に合わせた比。
            // 上限で基準色を暗くした場合も、同じ比のまま 3 点そろって下がる。
            top: middle.scaled(by: band.topScale),
            middle: middle,
            bottom: middle.scaled(by: band.bottomScale)
        )
        let mesh =
            switch band {
            case .detail:
                MeshAnchors(primary: stops.top, secondary: middle, tertiary: middle, deep: stops.bottom)
            case .player: meshAnchors(dominant: dominant, accents: accents)
            }
        return Self(stops: stops, meshAnchors: mesh, prefersDarkForeground: prefersDarkForeground)
    }

    /// `CGImage` を 32×32 の sRGB へ描き直して画素を取り出す。
    /// `ImageIO` で読み直さないのは、`ArtworkLoader` が `UIImage` しか持たず元データを返さないため。
    private nonisolated static func downsample(_ image: CGImage) -> [UInt8]? {
        let side = sampleSide
        let bytesPerRow = side * 4
        guard
            let context = CGContext(
                data: nil,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { return nil }

        context.interpolationQuality = .high
        // 切り抜かず全体を描く。正方形でないジャケットは縦横比が崩れるが、代表色は変わらない。
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = context.data else { return nil }
        let buffer = data.bindMemory(to: UInt8.self, capacity: bytesPerRow * side)
        return Array(UnsafeBufferPointer(start: buffer, count: bytesPerRow * side))
    }

    private nonisolated static func hsv(red: Double, green: Double, blue: Double) -> (
        hue: Double, saturation: Double, value: Double
    ) {
        let maximum = max(red, green, blue)
        let minimum = min(red, green, blue)
        let delta = maximum - minimum
        guard delta > 0, maximum > 0 else { return (0, 0, maximum) }

        let hue: Double
        switch maximum {
        case red: hue = 60 * ((green - blue) / delta).truncatingRemainder(dividingBy: 6)
        case green: hue = 60 * ((blue - red) / delta + 2)
        default: hue = 60 * ((red - green) / delta + 4)
        }
        return (hue < 0 ? hue + 360 : hue, delta / maximum, maximum)
    }

    private nonisolated static func components(hue: Double, saturation: Double, value: Double) -> Components {
        let sector = (hue.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 60
        let chroma = value * saturation
        let secondary = chroma * (1 - abs(sector.truncatingRemainder(dividingBy: 2) - 1))
        let base = value - chroma
        let (red, green, blue): (Double, Double, Double) =
            switch Int(sector) {
            case 0: (chroma, secondary, 0)
            case 1: (secondary, chroma, 0)
            case 2: (0, chroma, secondary)
            case 3: (0, secondary, chroma)
            case 4: (secondary, 0, chroma)
            default: (chroma, 0, secondary)
            }
        return Components(red: red + base, green: green + base, blue: blue + base)
    }
}
