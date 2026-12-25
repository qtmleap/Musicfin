import UIKit

// MARK: - アニメーター

/// 指を離したあとの続きだけ、渡されたばねに差し替えるアニメーター。
/// `UIPercentDrivenInteractiveTransition` の `completionCurve` は cubic の 4 種しか取らないので、
/// **離した瞬間の速さをそこから持ち込めない。**UIKit が「残りを進めてくれ」と頼む窓口はこの 1 つなので、
/// ここで受け取ったばねに置き換える。`continuation` が無いときは頼まれたとおりに進める。
private final class PlayerContinuationAnimator: UIViewPropertyAnimator {
    /// 次の継続で使うばねと、それを収める時間。1 回使ったら捨てて、以降は既定の曲線に戻す。
    /// **時間まで持つのが要点**である。`durationFactor` に 0 を渡せばばね自身の時間で進む、というのは
    /// 誤りで、Simulator で測ると続きの所要時間は `duration × durationFactor` そのものだった
    /// （factor 1 → 0.353 秒、5 → 1.752 秒、20 → 7.017 秒。`duration` は 0.35）。
    /// **0 を渡していた間は 0.066 秒で終わっており、ばねに差し替えた意味が無かった**（実機報告 build 9）。
    var continuation: (timing: UITimingCurveProvider, duration: TimeInterval)?

    override func continueAnimation(
        withTimingParameters parameters: UITimingCurveProvider?,
        durationFactor: CGFloat
    ) {
        guard let continuation, duration > 0 else {
            super.continueAnimation(withTimingParameters: parameters, durationFactor: durationFactor)
            return
        }
        self.continuation = nil
        // 欲しい時間を `duration` との比に直して渡す。UIKit はばねの形を保ったままこの時間へ伸縮する。
        super.continueAnimation(
            withTimingParameters: continuation.timing,
            durationFactor: CGFloat(continuation.duration / duration)
        )
    }
}

/// 出入りのアニメーター。動かすのは**姿の 1 つだけ**にする（仕様 4.1.1 章）。上 2 角の丸みだけは
/// 例外で、指追従の終了のときに姿と同じアニメーターへ相乗りさせる。
/// 動かす姿は出発の帯の有無で決まり、無ければ本文そのものの移動（transform）、
/// あればスナップショットを収めたクリップの拡縮（`PlayerExpansionVisuals`）になる。
/// **選ぶのは幾何だけ**で、曲線・取り消しのばね・完了時の置き直しは 2 方式で共通にする。
/// UIKit は遷移中に同じインスタンスを返すことを要求するので、
/// `animateTransition(using:)` も `interruptibleAnimator(using:)` の結果をそのまま使う。
final class PlayerTransitionAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    /// 取り消しの戻りに使うばねの応答時間と減衰比。**Apple Music の実機録画からの実測値**である
    /// （`docs/org/movie.mov` の 4.26 秒と 6.49 秒の 2 回。板の縦位置を 1 フレームずつ相関で拾い、
    /// 残距離の減り方を臨界減衰の `(1 + ωt)e^(-ωt)` に当てると 5 点すべてで ω = 18.6〜20.3 rad/s）。
    /// 0.31 秒はその ω = 20.3 rad/s に対応する応答時間。
    /// **減衰比は 1.0 で、行き過ぎは 1 フレームも無い。**0.8 では行き過ぎるので下げてはいけない。
    /// 減衰比は開くときのばねにも使う（Apple は開閉で同じばねだった）。
    private static let cancelResponse = 0.31
    private static let springDampingRatio = 1.0
    /// 戻りに掛ける時間。**ばねの形と別に時間を決めなければならない**（`PlayerContinuationAnimator` の註）。
    /// Apple の実測は完全停止まで 0.404 / 0.438 秒で、引いた深さが 213 pt でも 314 pt でも変わらない。
    /// 上の ω・減衰比なら振幅 0.3 % 到達が ≒ 0.40 秒なので、ここを 0.40 にすればばねは素の速さで鳴り切る。
    /// これ以上伸ばすと、止まって見えてから掴み直せるまでの間（`Stage` が `.dismissing` の間）が空く。
    private static let cancelDuration = 0.40
    /// 引き継ぐ初速の上限（戻り距離の何倍／秒まで許すか）。行き過ぎの量は臨界減衰ならおよそ
    /// `初速 ÷ (固有角振動数 × e)` なので、20.3 rad/s に対して 6 なら戻り距離の約 1 割で頭を打つ。
    /// 浅く引いて速く離したときに、家の位置を大きく越えて跳ね上がるのを防ぐ。
    private static let cancelVelocityLimit: CGFloat = 6

    private let isPresenting: Bool
    private let isInteractive: Bool
    /// 出発（＝帰着）になるミニプレイヤーの帯。`nil` なら完成した寸法のまま画面の外へ出し入れする。
    /// **遷移を始める瞬間に一度だけ受け取り、その遷移の間は差し替えない。**
    private weak var sourceBand: UIView?
    private let onEnded: ((Bool) -> Void)?
    /// 提示枠を後から引く手。**作られる順に依存しないよう**、初期化時ではなくアニメーターを作る
    /// 時点で呼ぶ。寸法を動かす方式でしか使わない。
    private let presentationProvider: () -> PlayerPresentationController?
    private var animator: PlayerContinuationAnimator?
    /// 遷移中だけ枠の書き直しを止めてもらう相手。
    private weak var presentation: PlayerPresentationController?
    /// 「ミニプレイヤーから展開」のときだけ作られる。後始末の入口もこれが持つ。
    private var expansion: PlayerExpansionVisuals?

    init(
        isPresenting: Bool,
        isInteractive: Bool,
        band: UIView?,
        presentationProvider: @escaping () -> PlayerPresentationController?,
        onEnded: ((Bool) -> Void)?
    ) {
        self.isPresenting = isPresenting
        self.isInteractive = isInteractive
        sourceBand = band
        self.presentationProvider = presentationProvider
        self.onEnded = onEnded
    }

    /// 開くときは Apple の実測に合わせて 0.42 秒（`docs/org/movie.mov` の 1.614→2.035 秒）。
    /// 閉じ切るときは追従からの続きなので、これまでどおり少し短く取る。
    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval {
        isPresenting ? 0.42 : 0.35
    }

    func animateTransition(using transitionContext: UIViewControllerContextTransitioning) {
        interruptibleAnimator(using: transitionContext).startAnimation()
    }

    /// 取り消しの戻りへ、離した瞬間の速さを持ち込んだばねを載せる。`cancel()` より前に呼ぶ。
    /// 上向き（画面座標で負）が戻る向きなので符号を反転させ、残りの距離で割って
    /// 「残りの何倍／秒」へ直す。`UISpringTimingParameters` の初速はこの単位で受ける。
    func prepareCancel(velocity: CGFloat, distance: CGFloat) {
        guard distance > 0 else { return }
        let normalized = -velocity / distance
        let limit = Self.cancelVelocityLimit
        let omega = 2 * CGFloat.pi / Self.cancelResponse
        let spring = UISpringTimingParameters(
            mass: 1,
            stiffness: omega * omega,
            damping: 2 * Self.springDampingRatio * omega,
            initialVelocity: CGVector(dx: 0, dy: min(max(normalized, -limit), limit))
        )
        // **ばねと一緒に時間も渡す。**渡さないと UIKit は残り時間で進めてしまい、
        // 浅く引いたときほど戻りが短いという、直したかった性質がそのまま残る。
        animator?.continuation = (spring, Self.cancelDuration)
    }

    func interruptibleAnimator(
        using transitionContext: UIViewControllerContextTransitioning
    ) -> UIViewImplicitlyAnimating {
        if let animator { return animator }
        let animator = makeAnimator(using: transitionContext)
        self.animator = animator
        return animator
    }

    func animationEnded(_ transitionCompleted: Bool) {
        animator = nil
        // 完了通知が来ないまま終わる経路（割り込み・強制終了）でも取りこぼさない。何度呼んでも安全。
        expansion?.restore()
        expansion = nil
        // 止めていた枠の書き直しを戻す。忘れると回転や幅の変化で提示枠が追従しなくなる。
        presentation?.isAnimatingFrame = false
        presentation = nil
        onEnded?(transitionCompleted)
    }

    private func makeAnimator(using context: UIViewControllerContextTransitioning) -> PlayerContinuationAnimator {
        let container = context.containerView
        let key: UITransitionContextViewKey = isPresenting ? .to : .from
        let controllerKey: UITransitionContextViewControllerKey = isPresenting ? .to : .from
        let presented = context.view(forKey: key)
        if let presented, let controller = context.viewController(forKey: controllerKey) {
            // 提示側で枠を決めるので、容器へ載せるのもここで済ませる。二重に足さないよう親だけ見る。
            if presented.superview == nil { container.addSubview(presented) }
            // **枠を書くのは提示のときだけ。**`finalFrame(for:)` は「遷移の終わりに窓から外れるビュー」
            // に対して `CGRectZero` を返してよいと SDK が明記しており、終了時の `.from` はまさにそれに
            // 当たる。入れば本文が 0 になり、取消経路は transform しか戻さないので寸法が復元されない。
            // iOS 26 の Simulator では実測で全面が返ってきたが、**返さないことが許されている以上**
            // 当てにはしない。終了は開いたときの枠のまま滑らせる。
            if isPresenting, presented.transform.isIdentity {
                presented.frame = context.finalFrame(for: controller)
            }
        }

        // 動かす姿を 1 つ選ぶ。開いた姿はどちらも容器いっぱい（＝提示枠と同じ）で、
        // 閉じた姿だけが方式で変わる。**置き直しをこの 1 つの関数に集めるので、
        // 完了・取り消しの扱いは 2 方式で一字も変わらない。**
        let settle: (Bool) -> Void
        if let presented, let expansion = makeExpansion(presented: presented, container: container) {
            self.expansion = expansion
            // 実体の寸法は動かさないが、遷移中に提示枠から書き直されると撮影済みの写しと食い違う。
            // 提示枠は遷移の始まりに作られているので、**アニメーターを作るこの時点で引けば取り違えない**。
            presentation = presentationProvider()
            presentation?.isAnimatingFrame = true
            settle = { staysOpen in expansion.apply(open: staysOpen) }
        } else {
            let offscreen = CGAffineTransform(translationX: 0, y: container.bounds.height)
            settle = { staysOpen in presented?.transform = staysOpen ? .identity : offscreen }
        }
        // 提示は閉じた姿から始めて開いた姿へ、終了はその逆へ動かす。
        settle(!isPresenting)

        // 引いている最中の上 2 角。**半径を進行へ乗せない。**乗せていた頃は終端値へ線形に近づける
        // 作りで、実際に引く量（2 割前後）では十数 pt にしかならず丸く見えなかった。しかも半径を
        // 読む側が `cornerConfiguration` を当てた直後に `effectiveRadius` を引いており、解決に
        // レイアウトが要るので NaN が返って**丸みが一切出ていなかった**（実機報告 #3、実測で上端が
        // 完全な直線）。掴んだ瞬間に `cornerConfiguration` を当てて UIKit に解決させ、進行に
        // 乗せるのは移動だけにする。取り消しは戻り切ってから完了で外すので、途中で角は立たない。
        if isInteractive, !isPresenting, let presented {
            PlayerDraggingCorners.apply(to: presented, in: container)
        }

        // 追従中は線形にして指と 1 対 1 で動かす。自動で出入りするときだけ弾みと減速を付ける。
        let timing: UITimingCurveProvider
        if isInteractive {
            timing = UICubicTimingParameters(animationCurve: .linear)
        } else if isPresenting {
            // Apple は開くときも戻すときも同じばねで、行き過ぎが 1 フレームも無い（実測）。
            // 減衰比だけの初期化子はばねを `duration` に合わせて作るので、0.42 秒を渡せば
            // 上の取り消しと同じ ω ≒ 20 rad/s 相当になり、定数を二重に書かずに揃う。
            timing = UISpringTimingParameters(dampingRatio: CGFloat(Self.springDampingRatio))
        } else {
            timing = UICubicTimingParameters(animationCurve: .easeOut)
        }
        let animator = PlayerContinuationAnimator(
            duration: transitionDuration(using: context),
            timingParameters: timing
        )
        animator.addAnimations { [isPresenting] in
            settle(isPresenting)
        }
        animator.addCompletion { [isPresenting, weak self] _ in
            // 取り消しでは始まりの側、完了では終わりの側へ明示的に置き直す。
            // 提示ビューと地は取り消しでも階層から外さない（仕様 4.1.1 章）。
            let isCancelled = context.transitionWasCancelled
            let staysOpen = isPresenting != isCancelled
            settle(staysOpen)
            // 開いたまま終わったときだけ丸みを外す。静止した本文と撮影に角丸を残さないため。
            if staysOpen, let presented { PlayerDraggingCorners.clear(from: presented) }
            // 展開経路の実体・帯・写しは、取り消しでも成功でもこの 1 か所を通して戻す。
            self?.expansion?.restore()
            if !staysOpen, !isPresenting { presented?.removeFromSuperview() }
            context.completeTransition(!isCancelled)
        }
        return animator
    }

    /// 展開の道具を用意する。帯が居ない・画面に出ていない・空のときは `nil` を返して
    /// **せり上がりへ落とす**（居ない帯から広がって見えるより良い）。
    private func makeExpansion(presented: UIView, container: UIView) -> PlayerExpansionVisuals? {
        guard let band = sourceBand, band.window != nil, !band.isHidden, band.alpha > 0.01 else { return nil }
        return PlayerExpansionVisuals(
            presented: presented,
            band: band,
            container: container,
            isPresenting: isPresenting,
            isInteractiveDismiss: isInteractive && !isPresenting
        )
    }
}
