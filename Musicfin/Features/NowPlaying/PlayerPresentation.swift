import SwiftUI
import UIKit

// MARK: - 提示の方式

/// フルプレイヤーの出入りの見せ方。**実機で見比べるための一時的な切り替え**で、
/// どちらが Apple Music に近いか決まったら片方だけ残して畳む（仕様 4.1.1 章）。
/// 保存先を `Core/Settings/` に足さず `@AppStorage` にしているのは、
/// 比較が済んだら消す設定を再生の設定と同じ器に混ぜないため。
nonisolated enum PlayerPresentationStyle: String, CaseIterable, Identifiable {
    /// 完成した寸法のまま下から上げる。現行の挙動で、これを既定にする。
    case slideUp
    /// ミニプレイヤーの矩形から画面全面へ、幅と高さの両方を広げる。
    case expandFromMiniPlayer
    /// UIKit が持つ標準 Zoom。自作の寸法補間と実機で見比べるために残す。
    case systemZoom

    /// `@AppStorage` のキー。設定画面と `RootView` の 2 か所から同じ値を読むので一つ置く。
    static let storageKey = "player.presentation.style"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .slideUp: String(localized: "せり上がり")
        case .expandFromMiniPlayer: String(localized: "ミニプレイヤーから展開")
        case .systemZoom: String(localized: "システムZoom")
        }
    }
}

/// ミニプレイヤーの矩形（窓座標）を入れておく箱。**値ではなく参照で持つのが要点**である。
/// `CGRect` を `@State` に入れると、幾何の報告 → `RootView` の再評価 →
/// `tabViewBottomAccessory` の作り直し → 再計測、が閉じた輪になる。`.expanded` と `.inline` で
/// 矩形が違うので、往復し始めると収束しない。参照型へ書くだけなら SwiftUI は何も無効化しないので、
/// **幾何の報告が親の再レイアウトを誘発しない**。
/// 監視も等値比較も要らない（読むのは提示・終了の瞬間だけ）ので、`@Observable` は付けない。
final class PlayerSourceBox {
    /// ミニプレイヤーが出ていない間は `nil`。**帯が出ているかどうかの合図**として使う。
    /// 展開の幾何そのものには使わない。`MiniPlayerView` が測れるのはガラスの帯ではなく内側の行で、
    /// 左右が数 pt 内側に入ってしまうため（実測で帯 360 pt に対し行は 344 pt）。
    var rect: CGRect?
    /// 標準 Zoom は矩形ではなく実在する view を要求する。帯を SwiftUI から直接渡せないため、
    /// その内側いっぱいに敷いた透明 view を source として弱く覚える。
    weak var view: UIView?
    /// 「ミニプレイヤーから展開」で**撮影と計測の両方に使う帯の実体**。`view` とは別に持つ。
    /// ガラスと角丸を描いているのはその祖先なので、透明な `view` を撮っても何も写らない。
    weak var bandView: UIView?
}

/// `tabViewBottomAccessory` の SwiftUI 行を、標準 Zoom が要求する `UIView` へ橋渡しする。
/// 透明かつ非対話にして、ミニプレイヤーのボタンやスワイプを奪わない。
struct PlayerZoomSource: UIViewRepresentable {
    let source: PlayerSourceBox

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        source.view = view
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        // SwiftUI の描画本体は representable 自身ではなく親の hosting view が持つ。次の run loop なら
        // アクセサリ内で寸法が確定しているので、同じ大きさを持つ最寄りの親を source にできる。
        DispatchQueue.main.async { [weak uiView, weak source] in
            guard let uiView, let source, uiView.window != nil else { return }
            source.bandView = Self.bandView(from: uiView)
            let size = uiView.bounds.size
            var candidate = uiView.superview
            while let view = candidate {
                let matchesWidth = abs(view.bounds.width - size.width) < 1
                let matchesHeight = abs(view.bounds.height - size.height) < 1
                if matchesWidth && matchesHeight {
                    source.view = view
                    return
                }
                candidate = view.superview
            }
        }
    }

    /// ガラスの帯を描いているビューを、**クラス名ではなく構造で**選ぶ。
    /// `tabViewBottomAccessory` の帯は UIKit 側の private なビューが持っており、外周を返す公開 API が無い。
    /// 実行時に祖先をたどると「透明な source と同寸法の並び → 帯そのもの → 画面幅の容器（タブバーを含む）」
    /// の順に並ぶので、**画面幅へ届く手前で最も外側の祖先**がちょうど帯だけを所有する。
    /// 画面幅で切ることで、タブバーごと隠してしまう祖先は原理的に選ばれない。
    /// Simulator の iPhone 17 Pro では窓座標 (21, 735, 360, 48) が返り、録画フレームで実測した
    /// 帯の可視範囲（y 735..783）と一致する。
    private static func bandView(from origin: UIView) -> UIView? {
        guard let window = origin.window else { return nil }
        var band: UIView?
        var candidate = origin.superview
        while let view = candidate, view !== window, view.bounds.width < window.bounds.width - 1 {
            band = view
            candidate = view.superview
        }
        return band
    }
}

// MARK: - SwiftUI からの入口

extension View {
    /// iPhone のフルプレイヤーを UIKit のカスタム提示で出す（仕様 4.1.1 章）。
    /// sheet の `.large` detent が上端に空ける 62 pt を塞ぐのが目的で、上角の丸みと下スワイプの
    /// 指追従はこの経路が自分で持つ。iPad の中央 sheet はこれを通さず `.sheet` のままにする。
    /// - Parameters:
    ///   - source: ミニプレイヤーの矩形を入れた箱。「ミニプレイヤーから展開」方式の出発・帰着に使い、
    ///     **中身を読むのは提示・終了の瞬間だけ**。箱が空のときは方式に関わらずせり上がりへ落とす。
    ///   - style: 出入りの見せ方。UIKit 側から `UserDefaults` は読まず、**必ずここから受け取る**。
    func playerPresentation(
        isPresented: Binding<Bool>,
        source: PlayerSourceBox,
        style: PlayerPresentationStyle,
        @ViewBuilder content: @escaping () -> some View
    ) -> some View {
        background(
            PlayerPresentationBridge(
                isPresented: isPresented,
                source: source,
                style: style,
                content: { AnyView(content()) }
            )
        )
    }
}

/// 提示の引き金だけを持つ、何も描かないビュー。SwiftUI から提示元の `UIViewController` を得る経路が
/// これしか無いので、表示物ではなく橋渡しとして置く。
private struct PlayerPresentationBridge: UIViewRepresentable {
    let isPresented: Binding<Bool>
    let source: PlayerSourceBox
    let style: PlayerPresentationStyle
    let content: () -> AnyView

    func makeCoordinator() -> PlayerPresentationCoordinator { PlayerPresentationCoordinator() }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        // 本文の背後に敷かれるので、当たり判定を持つとタブやミニプレイヤーの操作を吸ってしまう。
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.update(
            anchor: uiView,
            isPresented: isPresented,
            source: source,
            style: style,
            content: content()
        )
    }

    /// 橋渡しそのものが捨てられたときの後始末。body の再評価では呼ばれないが、`RootView` の identity が
    /// 替わったり画面ツリーから外れたときは呼ばれる。ここで畳まないと**UIKit 側のプレイヤーだけが残り、
    /// 終了させる担い手を失う**。
    static func dismantleUIView(_ uiView: UIView, coordinator: PlayerPresentationCoordinator) {
        coordinator.tearDown()
    }
}
