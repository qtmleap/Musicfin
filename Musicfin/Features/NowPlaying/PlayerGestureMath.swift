import CoreGraphics

/// iPad の帯に全操作を並べられるかの判定。操作は 44 pt を割れないので、狭い detail では
/// 曲名の幅が先に尽きる。境界値を検証できるよう View から切り離す。
nonisolated enum PadMiniPlayerLayout {
    static let maxBarWidth: CGFloat = 689
    static let outerHorizontalPadding: CGFloat = 16
    /// 全操作と余白・画像で 430 pt を使うので、曲名に 170 pt 残る幅を下限にする。
    static let fullControlsMinBarWidth: CGFloat = 600

    static func isCompact(detailWidth: CGFloat) -> Bool {
        // 実測前の 0 を狭いと見なすと、広い画面でも最初の一瞬だけ操作が減って見える。
        guard detailWidth > 0 else { return false }
        return min(maxBarWidth, detailWidth - outerHorizontalPadding * 2) < fullControlsMinBarWidth
    }
}

/// シーク・本文スクロール・終了 pan の取り合いを決める幾何判定。
/// UIKit の認識器は実際の接触なしに動かせないので、境界値を検証できるようここへ分ける。
nonisolated enum PlayerGestureMath {
    // MARK: - シーク

    /// 方向を判定するまでの待機量と、横と認める比。**このアプリの操作上の決定値**であり、
    /// Apple Music の実測値でも `ScrollView` の内部しきい値でもない（仕様 4.2 章）。
    static let seekDecisionDistance: CGFloat = 10
    static let seekHorizontalRatio: CGFloat = 1.5

    enum SeekMove: Equatable {
        case undecided, yield, begin, change
    }

    static func seekMove(isTracking: Bool, movement: CGPoint) -> SeekMove {
        // 開始後は固定する。指が縦へ流れても、領域の外へ出ても同じ接触のまま続ける（仕様 4.2 章）。
        if isTracking { return .change }
        // 10 pt に届くまでは何も決めない。`.possible` のままなので本文のスクロールも妨げない。
        guard max(abs(movement.x), abs(movement.y)) >= seekDecisionDistance else { return .undecided }
        // 判定は一度だけ。横と言い切れない斜め・同値はスクロール側へ渡し、この接触ではもう戻らない。
        return abs(movement.x) > abs(movement.y) * seekHorizontalRatio ? .begin : .yield
    }

    enum SeekRelease: Equatable {
        case failed, ended, cancelled
    }

    /// 接触の終わり方。成立前はどう終わっても失敗にする。`.ended` にするとタップで押した位置へ飛ぶ。
    static func seekRelease(isTracking: Bool, isInterrupted: Bool) -> SeekRelease {
        guard isTracking else { return .failed }
        return isInterrupted ? .cancelled : .ended
    }

    // MARK: - 終了 pan

    /// 向きが定まる変位。これに届くまで終了 pan の認識を始めさせない。
    static let dismissDirectionSlop: CGFloat = 10
    /// 先頭判定の許容。`adjustedContentInset` は小数になり、弾みの戻りも残るので厳密な等号では取り落とす。
    static let topEpsilon: CGFloat = 0.5
    /// 閉じると決める引きの割合と速さ。`.large` の sheet に合わせた操作上の決定値で、
    /// Apple Music の実測値ではない。実機で触ってから見直す。
    static let dismissProgress: CGFloat = 0.33
    static let dismissVelocity: CGFloat = 800

    static func hasDismissDirectionSlop(_ displacement: CGPoint) -> Bool {
        hypot(displacement.x, displacement.y) >= dismissDirectionSlop
    }

    static func isAtTop(contentOffsetY: CGFloat, adjustedTopInset: CGFloat) -> Bool {
        contentOffsetY <= -adjustedTopInset + topEpsilon
    }

    /// 下向きで縦が優勢な動きだけを終了に使う。本文の中なら、接触を始めた時点で先頭にいた場合に限る。
    static func shouldBeginDismiss(translation: CGPoint, startsInScrollView: Bool, startedAtTop: Bool) -> Bool {
        guard translation.y > 0, translation.y > abs(translation.x) else { return false }
        return !startsInScrollView || startedAtTop
    }

    static func dismissFraction(translationY: CGFloat, height: CGFloat) -> CGFloat {
        min(max(translationY / max(height, 1), 0), 1)
    }

    /// 3 分の 1 まで引いたか、下向きに十分速ければ閉じる。
    static func shouldFinishDismiss(progress: CGFloat, velocityY: CGFloat) -> Bool {
        progress > dismissProgress || velocityY > dismissVelocity
    }
}
