import SwiftUI

/// 曲一覧の 1 行。再生中の曲は既定では tint（ピンク）で示す。
/// アートワーク由来の地に載る画面だけは、地に埋もれないよう `currentStyle` で色を差し替える。
struct TrackRow: View {
    /// トラック番号の桁幅。曲名（＝アルバム詳細の区切り線）の左端を決めるので外からも参照する。
    /// 揃え位置の計算は `alignmentGuide` の Sendable なクロージャからも引くので分離する。
    nonisolated static let numberColumnWidth: CGFloat = 22
    /// 番号から曲名までの間隔。左端 20 pt と合わせて曲名の左端が 51 pt になる（Apple 実機の実測）。
    nonisolated static let numberTitleSpacing: CGFloat = 9
    /// 画像から曲名までの間隔。罫線の左端も同じ基準で引くので外からも参照する。
    nonisolated static let artworkTitleSpacing: CGFloat = 12
    /// 曲行の画像の角丸。ライブラリの一覧の行は 5 pt（仕様 1.1 章）。一辺からは計算できず、
    /// Apple 実機の輪郭を測って決まる値。再生中に重ねる幕も同じ形で切るので定数にまとめる。
    private static let artworkCornerRadius: CGFloat = 5

    /// 番号列の実幅。文字拡大に合わせて 22 pt から伸びる。
    /// 罫線の開始位置も同じ基準（`numberColumnWidth` を `.body` で拡大）で決めれば、拡大時もずれない。
    @ScaledMetric(relativeTo: .body) private var numberWidth: CGFloat = TrackRow.numberColumnWidth
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let track: MediaItem
    /// アルバム内ではトラック番号を、横断的な一覧ではアートワークを出す。
    var showsArtwork = false
    /// ライブラリ配下の一覧は 48 pt。ホームのお気に入り 3 段組だけは仕様 2 章の 44 pt を保つ。
    var artworkSize: CGFloat = 44
    /// この行が今の曲か。色とイコライザの有無を決める。
    var isCurrent = false
    /// 再生が進んでいるか。イコライザを動かすかどうかだけに効き、行の見た目は `isCurrent` が決める。
    var isPlaying = false
    /// 再生中の行の曲名と棒の色。無彩色の地に載る画面（ホーム・ライブラリ・キュー）は tint のままでよいが、
    /// アートワーク由来の地では固定色が地に埋もれるので、呼び出し側から前景色を渡してもらう（仕様 1.2 章）。
    var currentStyle: AnyShapeStyle = AnyShapeStyle(.tint)
    /// 画像付きの行で再生中の目印の下に敷く幕の色。地の色を渡す。
    /// `nil` なら黒の幕に白い棒を出す。
    var currentArtworkScrim: Color?

    var body: some View {
        // アートワークの行は 12 pt のままにし、番号の行だけ Apple 実機の 9 pt に詰める。
        HStack(spacing: showsArtwork ? Self.artworkTitleSpacing : Self.numberTitleSpacing) {
            leading

            VStack(alignment: .leading, spacing: 2) {
                Text(track.displayName)
                    .font(.body)
                    .foregroundStyle(isCurrent ? currentStyle : AnyShapeStyle(.primary))
                    .lineLimit(1)
                if showsArtwork, let artist = track.displayArtist {
                    Text(artist)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)
            // 行末は「…」だけで終える。再生時間もお気に入りの印も出さない（仕様 1.1 章）。
            // お気に入りかどうかは「…」の中の「お気に入りから削除／追加」で分かる。
        }
        .contentShape(.rect)
    }

    @ViewBuilder
    private var leading: some View {
        if showsArtwork {
            // 検索結果だけが 4 pt で、グリッドのカードは 8 pt（仕様 1.1 章）。一辺からは計算できない。
            ArtworkView(item: track, size: artworkSize, cornerRadius: Self.artworkCornerRadius)
                .overlay { currentArtworkMarker }
        } else if isCurrent {
            // 今の曲は番号を伏せて、上下に動く 3 本の棒を出す。止まっているときは動かさない。
            PlayingEqualizer(
                width: numberWidth,
                isAnimating: isPlaying && !reduceMotion && !AppMotion.isReduced,
                style: currentStyle
            )
        } else {
            // 番号は列の中央に置く。3 桁や文字拡大では切らずに列ごと広げる。
            Text(track.indexNumber.map(String.init) ?? "–")
                .font(.body)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize()
                .frame(minWidth: numberWidth, alignment: .center)
        }
    }

    /// 画像付きの行の再生中の目印。番号列が無いぶん棒の置き場が無いので、画像の上に重ねる。
    /// 幕を敷くのは、画像の明暗が曲ごとに違い、そのままでは棒を読めないため。
    /// アートワーク由来の地の画面は `currentArtworkScrim` に地の色を渡し、行の文字と同じ前景色で棒を描く。
    /// 画像がどの曲かも残したいので覆い切らず、棒が読める下限として 0.6 を採る。
    /// 無彩色の地の画面は地の色に寄せる理由が無いので、黒の幕に白い棒で揃える。
    /// Apple 実機のプレイリストにこの表示は無く、実測ではなくこちらの決定（仕様 8 章）。
    @ViewBuilder
    private var currentArtworkMarker: some View {
        if isCurrent {
            ZStack {
                if let currentArtworkScrim {
                    currentArtworkScrim.opacity(0.6)
                } else {
                    Color.black.opacity(0.5)
                }
                PlayingEqualizer(
                    width: artworkSize,
                    isAnimating: isPlaying && !reduceMotion && !AppMotion.isReduced,
                    style: currentArtworkScrim == nil ? AnyShapeStyle(.white) : currentStyle
                )
            }
            .clipShape(.rect(cornerRadius: Self.artworkCornerRadius))
        }
    }
}

/// 今の曲の行に出す 3 本の棒。下端を揃えて上へ伸び、棒ごとに周期をずらす。
/// 棒の太さ・間隔・振れ幅・周期は、参照にしている Apple 実機の静止画からは動きを測れないので、
/// こちらで決めた値。番号列と同じ幅に収め、罫線の左端が動かないようにする。
struct PlayingEqualizer: View {
    /// 3 本を同じ周期で振ると一体の塊に見えるので、互いに割り切れない長さをばらして与える。
    private static let periods: [Double] = [0.62, 0.47, 0.75]
    private static let barWidth: CGFloat = 3
    private static let barSpacing: CGFloat = 2.5
    private static let tallest: CGFloat = 13
    private static let shortest: CGFloat = 4

    /// 置き場の実幅。文字拡大で番号列が伸びても棒は太らせず、中央に置いたままにする。
    /// 画像へ重ねるときは画像の一辺を受け取り、同じく中央に置く。
    let width: CGFloat
    let isAnimating: Bool
    /// 棒の色。曲名と同じ色で描かないと、同じ行の中で再生中の印だけ別の配色になる。
    let style: AnyShapeStyle

    var body: some View {
        HStack(alignment: .bottom, spacing: Self.barSpacing) {
            ForEach(Array(Self.periods.enumerated()), id: \.offset) { _, period in
                bar(period: period)
            }
        }
        .frame(width: width, height: Self.tallest)
        .foregroundStyle(style)
    }

    /// 止めるときは `PhaseAnimator` ごと外す。繰り返しのアニメーションを状態の切り替えで駆動すると、
    /// 一時停止で値が片側に残ったまま戻らず、再開しても動き出さないため。
    @ViewBuilder
    private func bar(period: Double) -> some View {
        if isAnimating {
            PhaseAnimator([Self.shortest, Self.tallest]) { height in
                Capsule().frame(width: Self.barWidth, height: height)
            } animation: { _ in
                .easeInOut(duration: period)
            }
        } else {
            // 止まっていても棒は消さない。番号ではなく「この行が今の曲」であることの印だから。
            Capsule().frame(width: Self.barWidth, height: Self.shortest)
        }
    }
}
