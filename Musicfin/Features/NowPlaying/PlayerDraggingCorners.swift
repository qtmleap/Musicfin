import UIKit

// MARK: - 引いている最中の角

/// 引いて閉じている最中の上 2 角。iOS 26 は `cornerConfiguration` で画面の角に合わせ、
/// それが無い旧 OS は `layer` の角丸で近い姿を作る。
enum PlayerDraggingCorners {
    /// 旧 OS で使う上 2 角の半径。画面の角の半径を返す公開 API が無いので、対応機種
    /// （約 39〜62 pt）の中ほどの値に決める。引いている間は画面の角から離れており、差は目立たない。
    private static let legacyScreenRadius: CGFloat = 47
    /// 画面の角が直角の機種（ホームボタン搭載機）で使う、標準の sheet 相当の半径。
    private static let legacySquareScreenRadius: CGFloat = 10

    /// **数を直書きしない**（画面の角は端末ごとに違う）。解決は UIKit に任せ、
    /// こちら側で `effectiveRadius` を読まない——読むにはレイアウトを 1 回挟む必要があり、
    /// 挟まずに読んだ値を使っていたのが丸みの出なかった原因だった。下 2 角は要件どおり直角。
    @available(iOS 26, *)
    private static var configuration: UICornerConfiguration {
        .uniformTopRadius(.containerConcentric(), bottomLeftRadius: 0, bottomRightRadius: 0)
    }

    /// 上 2 角だけを丸める。旧 OS では当てた半径を返す。`layer.cornerRadius` を自分でも動かす
    /// 呼び手が、同じ値を保ち続けるために要る。iOS 26 は `cornerConfiguration` が優先されるので `nil`。
    @discardableResult
    static func apply(to view: UIView, in container: UIView) -> CGFloat? {
        if #available(iOS 26, *) {
            view.cornerConfiguration = configuration
            return nil
        }
        // ホームインジケータの余白の有無が、画面の角が丸い機種かどうかと一致する。
        let hasRoundedScreen = container.safeAreaInsets.bottom > 0
        let radius = hasRoundedScreen ? legacyScreenRadius : legacySquareScreenRadius
        view.layer.cornerCurve = .continuous
        view.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        view.layer.cornerRadius = radius
        return radius
    }

    /// 静止した本文と撮影に角丸を残さないよう、直角へ戻す。
    static func clear(from view: UIView) {
        if #available(iOS 26, *) {
            view.cornerConfiguration = .uniformCorners(radius: .fixed(0))
        } else {
            view.layer.cornerRadius = 0
        }
    }
}
