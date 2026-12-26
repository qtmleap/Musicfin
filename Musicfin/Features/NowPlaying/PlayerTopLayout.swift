import SwiftUI

/// 上部の 5 つの子を、アートワーク状態と歌詞・キュー状態の配置の間に置くレイアウト（仕様 5.1 章）。
/// `progress` が 0 で大画像、1 で 72 pt の見出し。同じ子を保ったまま**置き場所と提示する大きさだけ**を
/// 補間するので、画像や文字が状態ごとに別の View へ差し替わらず、遷移の途中で二重に写らない。
/// 帯の配分を持つのは `PlayerLayout` 側で、ここは受け取った高さの中の配置だけを決める。
/// `HStack` / `VStack` の差し替えにしないのは、大画像状態が「画像の下に曲情報」、
/// 歌詞状態が「画像の横に曲情報」で、同じ子のまま両方を表せる組み合わせが無いため。
struct PlayerTopLayout: Layout {
    /// 0 = アートワーク状態、1 = 歌詞・キュー状態。
    var progress: CGFloat
    /// アートワーク状態の一辺。帯の高さで縮めた後の値を受け取る。
    let bigArtworkSide: CGFloat
    /// 大画像の上端まで（仕様 4 章の 35 pt）。
    let artworkTop: CGFloat
    let mediaHeight: CGFloat
    let titleHeight: CGFloat
    /// アーティスト行を 1 行として数えるか。`Text("")` の実測幅で判定すると、
    /// 名前があっても幅が丸めで 0 になる状況に引きずられるので、呼び出し側の値で決める。
    let hasArtist: Bool
    /// 見出しと本文の間（仕様 5.1 章）。歌詞は 0、キューは `compactBottom`。
    /// `animatableData` に載せないので状態が変わった時点で切り替わるが、本文が見えているのは
    /// 歌詞・キューのときだけで、その 2 つの行き来では本文がクロスフェードして入れ替わる。
    let detailGap: CGFloat

    /// 歌詞・キュー時の見出しの寸法（仕様 5.1 章）。画像は 72 pt 角。
    static let compactArtworkSide: CGFloat = 72
    /// 大画像と違ってこちらは実測が 2.7 pt 大きかったので、共通の 35 ではなく 32 を使う。
    /// `artworkTop` を下げるとアートワーク状態の大画像の上端まで動いてしまい、そちらは一致済み。
    private static let compactTop: CGFloat = 32
    /// 見出しの下の余白。**歌詞では 0 を渡して使わない**ので、既定はキュー側の値と考える。
    static let compactBottom: CGFloat = 16
    /// 画像と曲情報の間、曲情報と右端の操作の間。
    private static let spacing: CGFloat = 12
    /// 外側の 24 pt より一段内側の 32 pt にするための差（仕様 4 章）。
    private static let sideInset: CGFloat = 8
    /// 右端の操作（お気に入りとメニュー）の高さ（仕様 4 章）。幅はボタンの数で変わるので、子から測る。
    private static let actionsHeight: CGFloat = 44

    /// `progress` を補間対象にする。子の identity は変わらないので、動くのは配置だけになる。
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        CGSize(
            width: proposal.replacingUnspecifiedDimensions().width,
            height: mediaHeight + titleHeight
        )
    }

    /// 添字は `topArea` の並び順（本文・画像・曲名・アーティスト・お気に入りを含む右端の操作）。
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        guard subviews.count == 5 else {
            assertionFailure("`topArea` の子は 5 つ（本文・画像・曲名・アーティスト・お気に入り）で固定")
            return
        }
        let width = bounds.width

        // 曲情報と右端の操作は同じ行に載るので、行の中心を共有する。
        // 歌詞・キュー状態の操作は行の右端に残す指定（仕様 5.1 章）なので、右の内側余白は足さない。
        let infoLeading = lerp(Self.sideInset, Self.sideInset + Self.compactArtworkSide + Self.spacing)
        let actionsTrailing = lerp(Self.sideInset, 0)
        let actionsWidth = subviews[4].sizeThatFits(.unspecified).width
        let infoWidth = max(0, width - infoLeading - actionsTrailing - actionsWidth - Self.spacing)
        let infoProposal = ProposedViewSize(width: infoWidth, height: nil)

        // 2 行の縦位置は、**行間だけが違う同じ組み方**を両状態ぶん作って補間する。
        // 高さは今のフォントのものしか測れないので、両端の計算に同じ高さを使う。
        // 落ち着いた状態ではそのフォントの高さで測れているので誤差は出ず、
        // 途中の数 pt のずれは中央合わせで半分になる。
        let titleSize = subviews[2].sizeThatFits(infoProposal)
        let artistSize = subviews[3].sizeThatFits(infoProposal)
        let artistHeight = hasArtist ? artistSize.height : 0
        let bigGap: CGFloat = hasArtist ? 4 : 0
        let compactGap: CGFloat = hasArtist ? 2 : 0

        // 歌詞・キュー状態の見出し行の高さは、**文字から決める**。72 pt に固定すると
        // 文字を大きくしたときに 2 行が行からあふれ、下の本文に重なる。
        // 既定の文字サイズでは 72 pt が最大になるので、これまでの配置と同じ値になる。
        let compactHeader = max(
            Self.compactArtworkSide,
            titleSize.height + compactGap + artistHeight,
            Self.actionsHeight
        )

        // 本文は歌詞・キュー状態の見出しの下に固定する。ここを `progress` で動かすと、
        // 出入りのフェードと縦移動が重なって文字が流れて見える。
        let detailTop = Self.compactTop + compactHeader + detailGap
        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + detailTop),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: width, height: max(0, mediaHeight + titleHeight - detailTop))
        )

        let side = lerp(bigArtworkSide, Self.compactArtworkSide)
        subviews[1].place(
            at: CGPoint(
                x: bounds.minX + lerp((width - bigArtworkSide) / 2, Self.sideInset),
                // 行が文字で伸びたときは、72 pt の画像を行の中で縦中央に置く。
                y: bounds.minY
                    + lerp(artworkTop, Self.compactTop + (compactHeader - Self.compactArtworkSide) / 2)
            ),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: side, height: side)
        )

        let rowCenter = lerp(mediaHeight + titleHeight / 2, Self.compactTop + compactHeader / 2)
        let bigBlockTop = rowCenter - (titleSize.height + bigGap + artistHeight) / 2
        let compactBlockTop = rowCenter - (titleSize.height + compactGap + artistHeight) / 2
        let titleCenter = lerp(bigBlockTop, compactBlockTop) + titleSize.height / 2
        let artistCenter =
            lerp(bigBlockTop + bigGap, compactBlockTop + compactGap) + titleSize.height + artistHeight / 2

        subviews[2].place(
            at: CGPoint(x: bounds.minX + infoLeading, y: bounds.minY + titleCenter),
            anchor: .leading,
            proposal: infoProposal
        )
        subviews[3].place(
            at: CGPoint(x: bounds.minX + infoLeading, y: bounds.minY + artistCenter),
            anchor: .leading,
            proposal: infoProposal
        )
        subviews[4].place(
            at: CGPoint(x: bounds.maxX - actionsTrailing - actionsWidth / 2, y: bounds.minY + rowCenter),
            anchor: .center,
            proposal: ProposedViewSize(width: actionsWidth, height: Self.actionsHeight)
        )
    }

    private func lerp(_ start: CGFloat, _ end: CGFloat) -> CGFloat {
        start + (end - start) * progress
    }
}
