import SwiftUI

/// 操作帯の見た目と、歌詞が受け取る高さを同じ補間値から作る（仕様 5.1 章 第 6 版）。
/// 通常の `@State` だけではレイアウトへ最終値しか渡らないため、この View 自身を補間対象にして
/// 毎フレーム本文の frame・clip・当たり判定へ同じ `detailExtra` を提案し直す。
struct ControlsTransition<Content: View>: View, Animatable {
    var progress: CGFloat
    let controlsInset: CGFloat
    let safeAreaInset: CGFloat
    @ViewBuilder let content: (CGFloat, CGFloat, CGFloat) -> Content

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let visibleProgress = min(max(progress, 0), 1)
        let hiddenProgress = 1 - visibleProgress
        content(
            visibleProgress,
            controlsInset * hiddenProgress,
            safeAreaInset * hiddenProgress
        )
    }
}

/// 与えられた矩形を**下へ `extra` ぶんだけ**広げた形（仕様 5.1 章 第 4 版）。
/// 歌詞で操作帯を退避させている間、上部の切り抜きと当たり判定をこの形に揃えて、
/// 伸ばした本文が枠の下端で切られたり、そこだけ操作を受け付けなくなったりするのを防ぐ。
struct BottomExtendedRect: Shape {
    var extra: CGFloat

    /// 途中の値で切り抜けるようにする。帯の出し入れでは本文も切り抜きも即時に変わるので
    /// ここは使われないが、**歌詞から離れる切り替えだけは `withAnimation` の中で
    /// `detailExtra` が 0 へ戻る**（`switchMode(to:)`）。補間できないと、そのとき本文の高さだけが
    /// 動いて切り抜きが先に最終形へ飛び、縮み終わりで下端がちらつく。
    nonisolated var animatableData: CGFloat {
        get { extra }
        set { extra = newValue }
    }

    nonisolated func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height + max(0, extra)))
    }
}
