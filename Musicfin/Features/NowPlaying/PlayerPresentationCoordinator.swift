import SwiftUI
import UIKit

// MARK: - 提示と終了の担い手

/// 提示・終了・指追従をまとめて持つ。提示中の controller と進行中の遷移は SwiftUI の更新で
/// 作り直されてはいけないので、`Coordinator` 側に置く。
final class PlayerPresentationCoordinator: NSObject {
    /// 閉じると決める引きの割合と速さ。`.large` の sheet に合わせた操作上の決定値で、
    /// Apple Music の実測値ではない。実機で触ってから見直す。
    private static let dismissProgress = 0.33
    private static let dismissVelocity = 800.0

    /// 提示の段階。**遷移中は要求に従わず、終わってから最新の要求を見直す**（仕様 4.1.1 章）。
    /// 進行中の遷移へ重ねて `dismiss` を投げると、その遷移が取り消されたときに表示と
    /// `isPresented` が食い違い、以後 SwiftUI からの更新が来ないまま戻せなくなる。
    private enum Stage { case idle, presenting, presented, dismissing }

    private var stage: Stage = .idle
    /// 最新の表示要求。遷移の完了時にこれを見て、必要なら続けて提示・終了する。
    private var wantsPresented = false
    private var isPresented: Binding<Bool> = .constant(false)
    private weak var anchor: UIView?
    private var content: AnyView?
    private weak var source: PlayerSourceBox?
    private var style = PlayerPresentationStyle.slideUp
    private var hosting: UIHostingController<AnyView>?
    /// 標準 Zoom は custom delegate の完了通知を通らないため、終了処理の入口を分ける。
    private var usesSystemTransition = false
    private let transitioning = PlayerTransitioningDelegate()
    private var interaction: UIPercentDrivenInteractiveTransition?
    /// 終了 pan を始めた時点の本文の高さ。進行の分母に使う。
    private var dismissHeight: CGFloat = 1

    override init() {
        super.init()
        transitioning.onPresentEnded = { [weak self] completed in
            self?.presentEnded(completed: completed)
        }
        transitioning.onDismissEnded = { [weak self] completed in
            self?.dismissEnded(completed: completed)
        }
    }

    func update(
        anchor: UIView,
        isPresented: Binding<Bool>,
        source: PlayerSourceBox,
        style: PlayerPresentationStyle,
        content: AnyView
    ) {
        self.isPresented = isPresented
        self.anchor = anchor
        self.content = content
        self.source = source
        self.style = style
        // 帯そのものは渡さず、**箱を覗く手続き**を渡す。ミニプレイヤーは `.expanded` と `.inline` で
        // 高さが変わるので、提示・終了のたびに最新の帯が要る。ここで値を写し取ると、
        // 写すために幾何を SwiftUI の状態へ載せることになり、再レイアウトの輪へ戻ってしまう。
        transitioning.bandProvider =
            style == .expandFromMiniPlayer
            ? { [weak source] in
                // 弱参照は帯が畳まれた直後でもしばらく生き残る。`rect` は `RootView` が帯を消した
                // 瞬間に落とすので、**SwiftUI 側が畳んだ合図**として併せて見る。
                guard let source, source.rect != nil else { return nil }
                return source.bandView
            } : { nil }
        wantsPresented = isPresented.wrappedValue
        hosting?.rootView = content
        applyDesiredStage()
    }

    /// 段階と最新の要求を突き合わせる。遷移中は何もせず、`presentEnded` / `dismissEnded` から呼び直す。
    private func applyDesiredStage() {
        switch stage {
        case .presenting, .dismissing:
            return
        case .presented:
            if !wantsPresented { beginDismiss() }
        case .idle:
            if wantsPresented { present() }
        }
    }

    private func present() {
        // 窓に載る前は提示できない。ここへ来るのはミニプレイヤーを押したあとなので、待ち合わせは要らない。
        guard let content, let anchor, let presenter = Self.presenter(for: anchor) else { return }
        // 提示先が遷移の最中だと `present` は成立しない。**成立しなかったものを「表示済み」として
        // 覚えると、次の更新が `rootView` の差し替えへ入って二度と提示されない**。
        guard presenter.transitionCoordinator == nil, !presenter.isBeingPresented, !presenter.isBeingDismissed
        else { return }

        let controller = UIHostingController(rootView: content)
        // 地は常に暗い。SwiftUI の環境だけでは status bar まで届かず、暗い地に暗い文字が載る。
        controller.overrideUserInterfaceStyle = .dark
        // full screen でない提示は、指定しないと status bar の見た目を提示元が決め続ける。
        controller.modalPresentationCapturesStatusBarAppearance = true
        usesSystemTransition = style == .systemZoom && validZoomSource() != nil
        if usesSystemTransition {
            // 標準 Zoom を custom presentation と混ぜると UIKit の遷移 delegate が勝ってしまう。
            // source が実在するときだけ full screen の標準経路へ渡し、消えていれば従来のせり上がりへ落とす。
            controller.modalPresentationStyle = .fullScreen
            controller.preferredTransition = .zoom { [weak source] _ in
                guard let view = source?.view, Self.isValidZoomSource(view) else { return nil }
                return view
            }
        } else {
            controller.modalPresentationStyle = .custom
            controller.transitioningDelegate = transitioning
        }
        // 地は SwiftUI 側の帯が safe area を無視して敷くので、UIKit の地は透かす。
        // **静止している間は角を丸めない。**Apple Music のフルプレイヤーは四隅まで中身が詰まっており、
        // 画面の角丸はディスプレイの物理マスクだけが作っている。自前のクリップを静止時まで持たせると、
        // 物理マスクを持たない静止スクリーンショット（`capture-screens` の UI テスト）にだけ
        // 角丸が焼き付いてしまう。丸めるのは**引いている最中の上 2 角だけ**にする。
        // 半径は `layer.cornerRadius` で駆動する（公式に animatable で、遷移の進行に乗せられる）。
        // 下 2 角は `maskedCorners` から外したままなので、引いている間も角張ったままになる。
        controller.view.backgroundColor = .clear
        controller.view.clipsToBounds = true
        // 標準 Zoom の角形状は UIKit が遷移と一緒に管理するため、自作の提示だけに適用する。
        if !usesSystemTransition {
            controller.view.layer.cornerCurve = .continuous
            controller.view.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
            controller.view.layer.cornerRadius = 0
        }
        // `safeAreaRegions` は既定の `.all` のまま。上端を塞ぐのは提示枠の仕事であって、
        // 本文の safe area を削る話ではない（仕様 4.1.1 章）。`additionalSafeAreaInsets` も触らない。

        if controller.transitioningDelegate != nil {
            let pan = PlayerDismissPan(target: self, action: #selector(handleDismissPan))
            pan.delegate = self
            pan.maximumNumberOfTouches = 1
            controller.view.addGestureRecognizer(pan)
        }

        hosting = controller
        stage = .presenting
        presenter.present(controller, animated: true) { [weak self, weak controller] in
            guard let self, usesSystemTransition, controller?.presentingViewController != nil else { return }
            presentEnded(completed: true)
        }
        if usesSystemTransition, let presentationController = controller.presentationController {
            presentationController.delegate = self
        }
        // 提示が成立すれば関係はこの時点で立っている。立っていなければ覚えたものを捨て、次の更新でやり直す。
        guard controller.presentingViewController != nil else {
            hosting = nil
            stage = .idle
            return
        }
    }

    /// 画面側（VoiceOver のエスケープ）や再生の終了から閉じる。指追従ではないので `interaction` は渡さない。
    private func beginDismiss() {
        guard stage == .presented, let hosting, hosting.presentingViewController != nil else { return }
        stage = .dismissing
        hosting.dismiss(animated: true) { [weak self, weak hosting] in
            guard let self, usesSystemTransition, hosting?.presentingViewController == nil else { return }
            dismissEnded(completed: true)
        }
    }

    private func presentEnded(completed: Bool) {
        if completed {
            stage = .presented
        } else {
            stage = .idle
            hosting = nil
        }
        applyDesiredStage()
    }

    private func dismissEnded(completed: Bool) {
        interaction = nil
        transitioning.interaction = nil
        if completed {
            hosting = nil
            stage = .idle
            // 指で閉じきった場合はこれが最新の要求になる。先に落としておかないと、
            // この直後の見直しで再提示してしまう。
            wantsPresented = false
            if isPresented.wrappedValue { isPresented.wrappedValue = false }
        } else {
            // 取り消されたら提示は続くので、SwiftUI 側の状態も戻さない（仕様 4.1.1 章）。
            stage = .presented
        }
        // 取り消しの最中に来ていた「閉じる」要求は、ここで初めて処理できる。
        applyDesiredStage()
    }

    /// 橋渡しが捨てられたときに、所有している提示だけを畳む。SwiftUI 側へ書き戻す相手はもう居ないので、
    /// 呼び出しを外してから外す。進行中の終了は最後まで進めたほうが確実なので、追従だけ畳んで任せる。
    func tearDown() {
        wantsPresented = false
        isPresented = .constant(false)
        anchor = nil
        content = nil
        transitioning.onPresentEnded = nil
        transitioning.onDismissEnded = nil
        if stage == .dismissing {
            interaction?.finish()
        } else if let hosting, hosting.presentingViewController != nil {
            hosting.dismiss(animated: false)
        }
        interaction = nil
        transitioning.interaction = nil
        hosting = nil
        stage = .idle
    }

    @objc private func handleDismissPan(_ pan: UIPanGestureRecognizer) {
        guard let view = pan.view else { return }
        // 引き始めの高さで割り続ける。「ミニプレイヤーから展開」では引くほど本文が縮むので、
        // **その場の高さで割ると縮みが進行を押し上げ、途中から勝手に閉じきってしまう。**
        if pan.state == .began { dismissHeight = max(view.bounds.height, 1) }
        let progress = min(max(pan.translation(in: view).y / dismissHeight, 0), 1)
        switch pan.state {
        case .began:
            beginInteractiveDismiss()
        case .changed:
            interaction?.update(progress)
        case .ended:
            // 3 分の 1 まで引いたか、下向きに十分速ければ閉じる。どちらでもなければ元へ戻す。
            let velocity = pan.velocity(in: view).y
            let isFlicked = velocity > Self.dismissVelocity
            if progress > Self.dismissProgress || isFlicked {
                interaction?.finish()
            } else {
                // 戻りだけは離した瞬間の速さを引き継いだばねに差し替える。既定の完了曲線は
                // 残り時間が引いた割合に比例するので、浅く引いて離すとほぼ瞬間で戻ってしまう。
                transitioning.prepareCancel(velocity: velocity, distance: progress * dismissHeight)
                interaction?.cancel()
            }
            interaction = nil
        case .cancelled, .failed:
            interaction?.cancel()
            interaction = nil
        default:
            break
        }
    }

    private func beginInteractiveDismiss() {
        // 復帰アニメーションの最中はまだ `.dismissing` なので、ここで再入が止まる。
        guard stage == .presented, let hosting, interaction == nil else {
            return
        }
        stage = .dismissing
        let interaction = UIPercentDrivenInteractiveTransition()
        // 追従中は `update(_:)` が進行を決め、指を離したあとの残りだけシステムの曲線に任せる。
        interaction.wantsInteractiveStart = true
        interaction.completionCurve = .easeOut
        self.interaction = interaction
        transitioning.interaction = interaction
        hosting.dismiss(animated: true)
    }

    /// 標準 Zoom は窓に属し、表示中で、面積を持つ source しか受け取れない。
    /// 条件を満たさないときは `.custom` のせり上がりへ落とし、空の snapshot を拡大させない。
    private func validZoomSource() -> UIView? {
        guard let view = source?.view, Self.isValidZoomSource(view) else { return nil }
        return view
    }

    private static func isValidZoomSource(_ view: UIView) -> Bool {
        guard view.window != nil, !view.isHidden, view.alpha > 0.01 else { return false }
        let bounds = view.bounds
        guard bounds.width > 1, bounds.height > 1 else { return false }
        guard let screen = view.window?.windowScene?.screen else { return false }
        return view.convert(bounds, to: nil).intersects(screen.bounds)
    }

    /// 提示元。応答の連なりから最も近い controller を取り、その上に何か出ていれば更に上へ登る。
    /// 窓の根から出さないのは、設定などが先に出ているときに「既に提示中」で失敗するため。
    private static func presenter(for view: UIView) -> UIViewController? {
        var controller = sequence(first: view as UIResponder, next: \.next)
            .compactMap { $0 as? UIViewController }
            .first
        while let presented = controller?.presentedViewController {
            controller = presented
        }
        return view.window == nil ? nil : controller
    }
}

extension PlayerPresentationCoordinator: UIAdaptivePresentationControllerDelegate {
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        // 標準 Zoom の対話終了は UIKit が所有するため、完了だけ delegate から Binding へ戻す。
        guard usesSystemTransition, stage != .idle else { return }
        dismissEnded(completed: true)
    }
}

/// 終了 pan の調停。同時認識は既定の「しない」に任せ、ここでは失敗の依存だけを決める。
extension PlayerPresentationCoordinator: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? PlayerDismissPan, let view = pan.view else {
            return false
        }
        // 出入りの最中は終了を始めさせない。始めさせると進行中の遷移へ 2 つ目の終了が重なる。
        guard stage == .presented else { return false }
        pan.recordTouchStartIfNeeded(in: view)
        // UIKit 自身が管理する `translation(in:)` は `touchesMoved` が独自に間引いている変位と
        // 一致する保証がなく、実測で `(-4.0, 0.0)` のような横方向優勢の値が来て誤って拒否していた。
        // 同じ独自計測 (`directionDisplacement`) を使うことで、間引き判定と方向判定を揃える。
        let translation = pan.directionDisplacement
        // 下向きで縦が優勢な動きだけを終了に使う。横と上向きはシークと本文へ渡す。
        guard translation.y > 0, translation.y > abs(translation.x) else { return false }
        // 本文の中なら、接触を始めた時点で先頭にいた場合だけ終了にする。
        // 途中から始めたスクロールは先頭へ届いても終了へ取り替えない（仕様 4.1.1 章）。
        return pan.trackedScrollView == nil || pan.startedAtTop
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRequireFailureOf other: UIGestureRecognizer
    ) -> Bool {
        // シークが成立すれば終了は失敗し、シークが失敗してから終了が動く。
        // `isEnabled` の往復では認識開始の競争を防げないので、依存はこの 1 方向だけで作る（仕様 4.2 章）。
        other is SeekGestureRecognizer
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy other: UIGestureRecognizer
    ) -> Bool {
        guard gestureRecognizer is PlayerDismissPan else { return false }
        // 対象は触れた本文の scroll pan だけ。UIKit がこの問い合わせを出すのは同じ接触を追っている
        // 認識器の組に限られるので、`UIScrollView` 自身の pan かどうかで足りる。
        guard let scrollView = other.view as? UIScrollView else { return false }
        return other === scrollView.panGestureRecognizer
    }
}
