import UIKit

// MARK: - 終了 pan

/// 終了 pan。接触が始まった時点の内側 `UIScrollView` と、その先頭にいたかを覚える（仕様 4.1.1 章）。
/// 本文先頭からの下向きだけを終了にし、途中から始めたスクロールはその接触が終わるまでスクロールに固定する。
final class PlayerDismissPan: UIPanGestureRecognizer {
    /// 先頭判定の許容。`adjustedContentInset` は小数になり、弾みの戻りも残るので厳密な等号では取り落とす。
    private static let topEpsilon: CGFloat = 0.5
    /// UIKit は `shouldBegin` を接触ごとに 1 回しか問い合わせず、その 1 回は内部の閾値に達した
    /// 直後の、まだ動きの向きが定まっていないサンプルで来ることがある（実測で `(±4..6, 0.0)`）。
    /// この移動量に届くまで `touchesMoved` を UIKit 自身の認識機構へ渡さないことで、
    /// 意味のある変位が出るまで最初の問い合わせそのものを遅らせる。
    private static let directionSlop: CGFloat = 10

    private var hasRecorded = false
    private(set) var trackedScrollView: UIScrollView?
    private(set) var startedAtTop = true
    /// 変位を測る基準点。`touchesBegan` の時点の座標を覚える。
    private var initialTouchLocation: CGPoint?
    /// `touchesMoved` が間引き判定に使う独自の変位。`shouldBegin` の方向判定もここから読み、
    /// UIKit 自身の `translation(in:)` との不一致を避ける。
    private(set) var directionDisplacement: CGPoint = .zero

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        recordTouchStartIfNeeded(in: view)
        if let touch = touches.first, let view {
            initialTouchLocation = touch.location(in: view)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if state == .possible {
            guard let view, let initialTouchLocation, let touch = touches.first else {
                // 基準点や座標が取れないと間引きも方向判定もできないので、素直に失敗させる。
                state = .failed
                return
            }
            let location = touch.location(in: view)
            // 間引き判定と `shouldBegin` の方向判定を同じ値で揃えるため、distance ガードより前に保存する。
            directionDisplacement = CGPoint(
                x: location.x - initialTouchLocation.x,
                y: location.y - initialTouchLocation.y
            )
            let distance = hypot(directionDisplacement.x, directionDisplacement.y)
            guard distance >= Self.directionSlop else { return }
        }
        super.touchesMoved(touches, with: event)
    }

    /// 最初の 1 回だけ覚える。UIKit が失敗の依存を問い合わせる順は `touchesBegan` より前になり得るので
    /// 両方から呼べるようにし、2 本目の指で先頭状態を上書きしない。
    func recordTouchStartIfNeeded(in view: UIView?) {
        guard !hasRecorded, let view, numberOfTouches > 0 else {
            return
        }
        hasRecorded = true
        let scrollView = Self.enclosingScrollView(at: location(in: view), in: view)
        trackedScrollView = scrollView
        startedAtTop =
            scrollView.map { $0.contentOffset.y <= -$0.adjustedContentInset.top + Self.topEpsilon } ?? true
    }

    override func reset() {
        super.reset()
        hasRecorded = false
        trackedScrollView = nil
        startedAtTop = true
        initialTouchLocation = nil
        directionDisplacement = .zero
    }

    /// 触れた点の下にある最も内側の `UIScrollView`。歌詞・キューの本文とアートワーク状態の外側がこれに当たる。
    private static func enclosingScrollView(at location: CGPoint, in view: UIView) -> UIScrollView? {
        var candidate = view.hitTest(location, with: nil)
        while let current = candidate, current !== view {
            if let scrollView = current as? UIScrollView { return scrollView }
            candidate = current.superview
        }
        return nil
    }
}
