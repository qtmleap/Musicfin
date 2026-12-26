import SwiftUI

// iOS 26 の見た目を正とし、iOS 18〜25 では標準部品の範囲で近い姿へ落とす。
// 分岐を画面ごとに散らすと、下限を上げるときに消し漏らすので、修飾子で済むものはここへ集める。

// MARK: - 面とボタン

extension View {
    /// ガラスの面。旧 OS の material は縁の光を持たず地に溶けるので、細い縁と淡い影で輪郭を補う。
    @ViewBuilder
    func compatibleGlass(in shape: some InsettableShape) -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular, in: shape)
        } else {
            legacyGlass(.regularMaterial, in: shape)
        }
    }

    /// 旧 OS だけで使う面の実体。帯のように、カードより薄い material を選びたい所からも呼ぶ。
    func legacyGlass(_ material: Material, in shape: some InsettableShape) -> some View {
        background {
            // 影は面にだけ付ける。本文ごと掛けると、文字や記号にまで影が落ちる。
            shape.fill(material)
                .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
        }
        .overlay {
            shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    func compatibleGlassProminentButton() -> some View {
        if #available(iOS 26, *) {
            buttonStyle(.glassProminent)
        } else {
            buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder
    func compatibleGlassButton() -> some View {
        if #available(iOS 26, *) {
            buttonStyle(.glass)
        } else {
            buttonStyle(.bordered)
        }
    }
}

// MARK: - 端の帯

extension View {
    /// 下端の帯と、その下を通る一覧のぼかし。旧 OS には端の効果が無く、`safeAreaInset` だけでは
    /// 帯の文字と一覧の行が重なって読めないので、`legacyShape` の形で地を敷いて補う。
    @ViewBuilder
    func compatibleBottomBar(
        legacyShape: some Shape,
        @ViewBuilder content: () -> some View
    ) -> some View {
        if #available(iOS 26, *) {
            safeAreaBar(edge: .bottom, spacing: 0, content: content)
                // 端の効果は既定（hard）だと地を敷いたように見える。参照のぼかしは soft のほう。
                .scrollEdgeEffectStyle(.soft, for: .bottom)
        } else {
            safeAreaInset(edge: .bottom, spacing: 0) {
                content().background(.regularMaterial, in: legacyShape)
            }
        }
    }
}

// MARK: - ツールバー

extension ToolbarContent {
    /// iOS 26 が項目の背後に敷く共有のガラスを外す。旧 OS は元から何も敷かないので、そのまま返す。
    @ToolbarContentBuilder
    func compatibleSharedBackgroundHidden() -> some ToolbarContent {
        if #available(iOS 26, *) {
            sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}
