import SwiftUI
import UIKit

/// 画面名はナビゲーションバーが描くので、SwiftUI 側の padding では左右を動かせない。
/// バーは既定で iPhone の最小余白 16 pt に従うため、バー自身のレイアウト余白を 20 pt へ上書きする（仕様 1.1 章）。
private struct NavigationBarMargins: UIViewRepresentable {
    let horizontal: CGFloat

    func makeUIView(context: Context) -> UIView { MarginView() }

    func updateUIView(_ uiView: UIView, context: Context) {
        guard let view = uiView as? MarginView else { return }
        view.horizontal = horizontal
        view.apply()
    }

    /// 生成時点ではまだ階層に入っていないので、窓に入ってから responder chain を辿って反映する。
    private final class MarginView: UIView {
        var horizontal: CGFloat = 20

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
        }

        /// iOS 26 は回転や窓幅の変更でバーの余白を既定へ戻すので、組み直しのたびに当て直す。
        override func layoutSubviews() {
            super.layoutSubviews()
            apply()
        }

        func apply() {
            guard window != nil else { return }
            var responder: UIResponder? = next
            while let current = responder {
                if let navigation = current as? UINavigationController {
                    let bar = navigation.navigationBar
                    // 安全領域からの再計算で 16 pt へ戻されないよう、継承を切ってから直に指定する。
                    // たまたま余白が一致していても継承は切っておくので、下の判定より前に置く。
                    if bar.insetsLayoutMarginsFromSafeArea { bar.insetsLayoutMarginsFromSafeArea = false }
                    if bar.preservesSuperviewLayoutMargins { bar.preservesSuperviewLayoutMargins = false }
                    // 組み直しのたびに呼ばれるので、違うときだけ書いて再レイアウトの輪を作らない。
                    let margins = bar.directionalLayoutMargins
                    guard margins.leading != horizontal || margins.trailing != horizontal else { return }
                    bar.directionalLayoutMargins.leading = horizontal
                    bar.directionalLayoutMargins.trailing = horizontal
                    bar.setNeedsLayout()
                    return
                }
                responder = current.next
            }
        }
    }
}

extension View {
    /// 画面名と検索欄の左右を、一覧本体と同じ 20 pt に揃える（仕様 1.1 章）。
    func libraryNavigationMargins(_ horizontal: CGFloat = 20) -> some View {
        background(NavigationBarMargins(horizontal: horizontal))
    }
}
