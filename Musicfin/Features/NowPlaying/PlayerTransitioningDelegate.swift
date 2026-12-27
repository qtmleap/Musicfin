import UIKit

// MARK: - 提示枠

/// 提示枠を容器いっぱいにして、`.large` detent が空けていた上端 62 pt を塞ぐ（仕様 4.1.1 章）。
final class PlayerPresentationController: UIPresentationController {
    /// 枠の書き直しを止める合図。**「ミニプレイヤーから展開」は寸法そのものを動かす**ので、
    /// transform では見分けが付かない。途中のレイアウトで全面へ戻されるとアニメーションが飛ぶ。
    var isAnimatingFrame = false

    override var frameOfPresentedViewInContainerView: CGRect {
        containerView?.bounds ?? super.frameOfPresentedViewInContainerView
    }

    override func containerViewWillLayoutSubviews() {
        super.containerViewWillLayoutSubviews()
        // 遷移中もここは呼ばれる。移動はアニメーターが transform で持っているので、
        // 通常のレイアウトのときだけ枠を書き直して上書きを避ける。
        guard !isAnimatingFrame, let presentedView, presentedView.transform.isIdentity else { return }
        presentedView.frame = frameOfPresentedViewInContainerView
    }
}

// MARK: - 遷移

final class PlayerTransitioningDelegate: NSObject, UIViewControllerTransitioningDelegate {
    /// 指追従のときだけ入る。`nil` のままなら出入りはアニメーターに任せきりになる。
    var interaction: UIPercentDrivenInteractiveTransition?
    /// 「ミニプレイヤーから展開」の出発・帰着になる帯を、**遷移を始める瞬間に**取り出す手続き。
    /// 方式の判定は SwiftUI 側で済ませてあり、ここへ来るのは帯の有無だけにしてある。
    /// 手続きにしてあるのは、帯が作り直されるたびに SwiftUI へ知らせずに済ませるため。
    var bandProvider: () -> UIView? = { nil }
    var onPresentEnded: ((Bool) -> Void)?
    var onDismissEnded: ((Bool) -> Void)?
    /// 進行中の終了アニメーター。取り消しの戻りへ指の速さを渡すためだけに覚える。
    private weak var dismissAnimator: PlayerTransitionAnimator?
    /// 進行中の提示枠。寸法を動かす方式のときだけ、遷移中の枠の書き直しを止めるのに使う。
    private weak var presentation: PlayerPresentationController?

    /// 取り消しの戻りに使うばねを、離した瞬間の速さから作って渡す。
    func prepareCancel(velocity: CGFloat, distance: CGFloat) {
        dismissAnimator?.prepareCancel(velocity: velocity, distance: distance)
    }

    func presentationController(
        forPresented presented: UIViewController,
        presenting: UIViewController?,
        source: UIViewController
    ) -> UIPresentationController? {
        let controller = PlayerPresentationController(presentedViewController: presented, presenting: presenting)
        presentation = controller
        return controller
    }

    func animationController(
        forPresented presented: UIViewController,
        presenting: UIViewController,
        source: UIViewController
    ) -> UIViewControllerAnimatedTransitioning? {
        PlayerTransitionAnimator(
            isPresenting: true,
            isInteractive: false,
            band: bandProvider(),
            presentationProvider: { [weak self] in self?.presentation },
            onEnded: onPresentEnded
        )
    }

    func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        let animator = PlayerTransitionAnimator(
            isPresenting: false,
            isInteractive: interaction != nil,
            band: bandProvider(),
            presentationProvider: { [weak self] in self?.presentation },
            onEnded: onDismissEnded
        )
        dismissAnimator = animator
        return animator
    }

    func interactionControllerForDismissal(
        using animator: UIViewControllerAnimatedTransitioning
    ) -> UIViewControllerInteractiveTransitioning? {
        interaction
    }
}
