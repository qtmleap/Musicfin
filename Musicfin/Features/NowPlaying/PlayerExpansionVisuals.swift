import UIKit

/// 「ミニプレイヤーから展開」の見た目一式。**寸法が動くのは角丸のクリップだけ**で、本文は
/// 全画面のままレイアウトしたスナップショットを一様に拡縮する。
/// 本文の frame を帯まで縮めていた頃は、縮んだ枠に対して SwiftUI が毎フレーム組み直すので
/// 中身が拡大されず、しかも全画面ぶんの safe area（上 59 pt）だけが残っていた（録画の実測）。
/// 実体の寸法と safe area を最後まで動かさないことが、この作り直しを断つ唯一の手になる。
final class PlayerExpansionVisuals {
    /// 帯 ⇄ 全面で寸法が動く唯一のビュー。角丸もここが一手に持つ。
    /// `layer.mask` ではなく `clipsToBounds` にしてあるのは、マスク用のレイヤーを別途
    /// 同じ曲線で補間する手間を作らないため。
    private let clipView = UIView()
    /// 全画面でレイアウトした本文の写し。**bounds は全画面のまま固定**し、transform だけで縮める。
    private let fullSnapshot: UIView
    /// ガラスの帯の写し。撮れなかったときは本文の淡入だけになる。
    private let miniSnapshot: UIView?
    private let openRect: CGRect
    private let bandRect: CGRect
    private let bandRadius: CGFloat
    /// 旧 OS で引いている最中だけ入る、進行に乗せずに保つ半径。
    private var draggingRadius: CGFloat?
    private let presented: UIView
    private let presentedAlpha: CGFloat
    private weak var bandView: UIView?
    private let bandAlpha: CGFloat
    private var isRestored = false

    /// 撮影と差し替えをここで済ませる。帰着先が空・画面外なら作らず、呼び手をせり上がりへ落とす。
    /// `isInteractiveDismiss` は**指で引いて閉じている最中かどうか**。この経路だけ外側の丸みを
    /// 上 2 角へ絞る（要件は「引いているときは上だけ」）。自動の出入りでは渡ってこない。
    init?(
        presented: UIView, band: UIView, container: UIView, isPresenting: Bool,
        isInteractiveDismiss: Bool
    ) {
        let openRect = container.bounds
        let bandRect = band.convert(band.bounds, to: container)
        guard bandRect.width > 1, bandRect.height > 1, bandRect.intersects(openRect) else { return nil }

        // 撮る前に全画面で組み上げさせる。ここで寸法が確定していないと safe area が入らない本文を撮る。
        // transform を畳んでから bounds/center で置くのは、前の遷移が移動で終わっていることがあるため。
        presented.transform = .identity
        presented.bounds = CGRect(origin: .zero, size: openRect.size)
        presented.center = CGPoint(x: openRect.midX, y: openRect.midY)
        presented.layoutIfNeeded()
        // 開くときの本文はまだ画面に出ていないので強制描画が要る。閉じるときは既に出ており、
        // 強制するとその 1 コミットが表へ漏れかねないので頼まない。
        guard let full = presented.snapshotView(afterScreenUpdates: isPresenting) else { return nil }

        self.openRect = openRect
        self.bandRect = bandRect
        self.presented = presented
        // 静止している実体は角を丸めていないので、写しの輪郭を決めるのは `clipView` だけになる。
        fullSnapshot = full
        presentedAlpha = presented.alpha
        // 実体は小さい親へ移さず、描画だけ写しへ引き継ぐ。移すと寸法と safe area の変化が本文へ伝わる。
        presented.alpha = 0

        bandView = band
        bandAlpha = band.alpha
        // 帯は既に画面に出ているので強制描画は要らない。
        miniSnapshot = band.snapshotView(afterScreenUpdates: false)
        band.alpha = 0
        bandRadius = Self.radius(of: band, rect: bandRect)

        clipView.clipsToBounds = true
        clipView.backgroundColor = .clear
        clipView.isUserInteractionEnabled = false
        clipView.layer.cornerCurve = .continuous
        // 帯は四隅とも丸いので、`layer` 側は四隅を丸めたままにする。上 2 角へ絞ると
        // 帯の姿のときに下 2 角が角張って見えるため。引いて閉じている最中だけは下が直角になるが、
        // それは次の `cornerConfiguration` が受け持つ。
        clipView.layer.maskedCorners = [
            .layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner,
        ]
        // **引いて閉じている最中だけ**、帯へ寄る途中でも上 2 角をフルプレイヤーと同じ丸みで保つ。
        // 帯の半径（24 pt）へ進行で近づける作りだと、実際に引く量では数 pt にしかならず
        // 丸く見えなかった（実機報告 #3）。`cornerConfiguration` を当てると `layer.cornerRadius`
        // より優先されるので、`apply(open:)` の書き込みは無視される。自動の出入りは従来どおり
        // 四隅を丸めたままにする（上 2 角へ絞ると帯の姿で下 2 角が角張って見えるため）。
        if isInteractiveDismiss {
            draggingRadius = PlayerDraggingCorners.apply(to: clipView, in: container)
        }
        full.bounds = CGRect(origin: .zero, size: openRect.size)
        clipView.addSubview(full)
        if let miniSnapshot {
            miniSnapshot.bounds = CGRect(origin: .zero, size: bandRect.size)
            // 帯を本文より上に重ねる。交差の途中で本文の地が帯を透かしてしまわないように。
            clipView.addSubview(miniSnapshot)
        }
        container.addSubview(clipView)
    }

    /// 開いた姿と帯の姿を書き分ける。**幾何も透明度も角丸もここ 1 か所**にまとめてあるので、
    /// 同じアニメーターへ載せるだけで、対話中の取り消しでも全部が一緒に戻る。
    func apply(open isOpen: Bool) {
        let rect = isOpen ? openRect : bandRect
        clipView.bounds = CGRect(origin: .zero, size: rect.size)
        clipView.center = CGPoint(x: rect.midX, y: rect.midY)
        clipView.layer.cornerRadius = draggingRadius ?? (isOpen ? 0 : bandRadius)

        let center = CGPoint(x: rect.width / 2, y: rect.height / 2)
        // **非等方に潰さない。**帯の幅へ合わせた一様縮小なので本文の上下は帯からはみ出し、
        // 帯の高さの窓に隠れる。縦も潰すと中身の比率が壊れて、拡大ではなく変形に見える。
        let scale = isOpen ? 1 : bandRect.width / openRect.width
        fullSnapshot.center = center
        fullSnapshot.transform = CGAffineTransform(scaleX: scale, y: scale)
        fullSnapshot.alpha = isOpen ? 1 : 0
        miniSnapshot?.center = center
        miniSnapshot?.alpha = isOpen ? 0 : 1
    }

    /// 展開経路だけの後始末。**何度呼んでも安全**にしてあるのは、完了・`animationEnded`・`tearDown` の
    /// どこから来ても取りこぼしを作らないため。取り消しても実体が戻らず黒い帯が残る、という
    /// 録画で見えた症状を「寸法を動かすのをやめたから自然に直る」で済ませない。
    /// 実体を先に全画面へ戻してから写しを外す。逆にすると、戻す前の 1 フレームが表に出る。
    func restore() {
        guard !isRestored else { return }
        isRestored = true
        UIView.performWithoutAnimation {
            presented.transform = .identity
            presented.bounds = CGRect(origin: .zero, size: openRect.size)
            presented.center = CGPoint(x: openRect.midX, y: openRect.midY)
            presented.alpha = presentedAlpha
            presented.layoutIfNeeded()
        }
        clipView.removeFromSuperview()
        bandView?.alpha = bandAlpha
    }

    /// 帯の角の半径。**画面側の concentric 値（Simulator で 62 pt）は流用しない。**あれは
    /// `UIDropShadowView` が持つ画面の丸みで、帯の丸みとは別物である。
    /// 帯を描くビューは `cornerConfiguration` が `.unspecified`、`layer.cornerRadius` が NaN で、
    /// 解決値を返す公開 API が無い（実行時ダンプで確認）。取れたときだけそれを使い、
    /// 取れなければ高さの半分＝カプセルに落とす。録画フレームの帯の左端を円で当てると
    /// 高さ 48 pt に対し半径 24 pt が最良適合で、カプセルであることは実測で裏が取れている。
    private static func radius(of band: UIView, rect: CGRect) -> CGFloat {
        let capsule = min(rect.width, rect.height) / 2
        let resolved: CGFloat
        if #available(iOS 26, *) {
            resolved = band.effectiveRadius(corner: .topLeft)
        } else {
            // 旧 OS の帯は SwiftUI が描くカプセルで `layer` は半径を持たず、下のカプセルへ落ちる。
            resolved = band.layer.cornerRadius
        }
        guard resolved.isFinite, resolved > 0 else { return capsule }
        return min(resolved, capsule)
    }
}
