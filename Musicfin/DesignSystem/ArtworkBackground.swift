import CoreGraphics
import SwiftUI
import UIKit

// MARK: - 画面の色

nonisolated extension ArtworkPalette.Components {
    var uiColor: UIColor { UIColor(red: red, green: green, blue: blue, alpha: 1) }

    /// 2 色の中間。相対輝度は暗くした 2 色の明るいほうを超えないので、上限は混ぜても守られる。
    func mixed(with other: Self) -> Self {
        (self + other).scaled(by: 0.5)
    }
}

// 配色の計算は UIKit 無しで検証できるよう `ArtworkPalette.swift` に置き、色への変換だけをここに残す。
nonisolated extension ArtworkPalette {
    /// 文字と記号の色。明るいアートワークでは黒へ反転する。**白で固定しない。**
    var foreground: Color { prefersDarkForeground ? .black : .white }
    /// 3 ボタンの中央カプセルの文字色。地が `foreground` なので、その上に乗るのは背景側の色になる（仕様 7 章）。
    var background: Color { Color(stops.middle.uiColor) }
    /// 罫線は背景から**前景の側へ**各成分 30 動かした色。白の半透明を重ねない（仕様 1.2 章）。
    /// 一律に暗くすると、白い文字を載せる暗い地で罫線がほとんど見えなくなる。
    /// 前景と同じ向きへ動かせば、地が明暗どちら側へ振れても同じだけ浮く。
    var separator: Color {
        Color(stops.middle.shifted(by: prefersDarkForeground ? -30.0 / 255 : 30.0 / 255).uiColor)
    }
    /// 左右の円の地。`背景`へ`前景`を約 10% 重ねた面（仕様 7 章）。
    /// 半透明を重ねずに色を合成しておくのは、下のグラデーションの位置で円の濃さが変わらないようにするため。
    var circleFill: Color {
        Color(stops.middle.blended(toward: prefersDarkForeground ? 0 : 1, amount: 0.10).uiColor)
    }
    /// 選択中の歌詞・キューのボタンの記号。円の地が明るいので、その上に乗るのは背景そのものの色になる（仕様 4 章）。
    /// `background` と同じ式だが、`background` は中央カプセル用の名前なので、役割ごとに入口を分ける。
    var selectedModeForeground: Color { background }
    /// 選択中の円の地。背景の各成分へ 0.45 を**足した**色（仕様 4 章）。
    /// 白の半透明を重ねる形ではない。Apple 実測 (187,167,166) から重ねる白の量を逆算すると
    /// R .634 / G .564 / B .562 と 3 成分でそろわず、単一の不透明度では説明が付かない。
    /// 一律に足す形なら (184,168,167) になり、3 成分とも実測と 3 階調以内で一致する。
    var selectedModeFill: Color { Color(stops.middle.shifted(by: 0.45).uiColor) }
    /// 無効なダウンロードの記号。**Apple 実測は左の円と同じ濃さ（100%）**で、40% は
    /// 「Musicfin はダウンロードを持たないので無効を形で示す」というこちら側の決定（仕様 7 章）。
    var disabledForeground: Color { foreground.opacity(0.4) }
}

// MARK: - 画面へ敷く

/// アートワーク由来の背景を全画面へ敷き、決まった配色を中身へ渡す（仕様 1.2 章）。
/// 詳細 2 画面とフルプレイヤーで帯だけが違うので、`band` を外から選ばせて 1 つの型で両方を賄う。
struct ArtworkBackdrop<Content: View>: View {
    let item: MediaItem?
    let band: ArtworkPalette.Band
    /// 画面に出している画像と同じ寸法を渡す。`ArtworkLoader` のキャッシュを共有して余計な取得を避ける。
    var artworkSize: CGFloat
    @ViewBuilder let content: (ArtworkPalette) -> Content

    @Environment(AuthStore.self) private var auth
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var palette: ArtworkPalette
    @State private var didFail = false
    @State private var retryGeneration = 0
    @Environment(\.scenePhase) private var scenePhase

    private var request: ArtworkRequest? {
        ArtworkRequest(item: item, client: auth.client, size: artworkSize)
    }

    private struct LoadKey: Equatable {
        let request: ArtworkRequest?
        let retry: Int
    }

    init(
        item: MediaItem?,
        band: ArtworkPalette.Band,
        artworkSize: CGFloat,
        @ViewBuilder content: @escaping (ArtworkPalette) -> Content
    ) {
        self.item = item
        self.band = band
        self.artworkSize = artworkSize
        self.content = content
        // 結果が届くまでは無彩色の既定色で待つ。透明にすると下の黒が透けて、後から色が飛び込む。
        _palette = State(initialValue: .neutral(band: band))
    }

    var body: some View {
        content(palette)
            .modifier(ArtworkBackgroundModifier(stops: palette.stops, anchors: palette.meshAnchors, band: band))
            // 同じ作品のまま画面の状態だけが変わったときは取り出し直さない（仕様 1.2 章）。
            .task(id: LoadKey(request: request, retry: retryGeneration)) { await load() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active, didFail { retryGeneration += 1 }
            }
    }

    private func load() async {
        didFail = false
        guard let request else { return }
        let result = await ArtworkLoader.shared.image(for: request)
        guard !Task.isCancelled, self.request == request else { return }
        let image: CGImage
        switch result {
        case .success(let loaded):
            guard let decoded = loaded.cgImage else { return }
            image = decoded
        case .failure(let failure):
            didFail = failure.isRetryable
            return
        }

        let extracted = await ArtworkPalette.extract(from: image, band: band)
        // await の間に別の作品へ移っていることがあるので、突き合わせてから反映する（仕様 1.2 章）。
        guard !Task.isCancelled, self.request == request else { return }
        // 前景が反転するときは背景も動かさず、両方まとめて差し替える。
        // 文字色だけ先に白へ返すと、まだ明るいままの背景の上に白い文字が 0.35 秒乗って読めなくなる。
        // 前景が変わらないとき（同系色の曲送りなど）だけ、背景を 0.35 秒かけて送る。
        let inverts = extracted.prefersDarkForeground != palette.prefersDarkForeground
        if reduceMotion || inverts {
            palette = extracted
        } else {
            withAnimation(.easeInOut(duration: 0.35)) {
                palette.stops = extracted.stops
                palette.meshAnchors = extracted.meshAnchors
            }
        }
    }
}

/// 背景の色を `animatableData` に載せる。グラデーションは値を差し替えても補間されないので、
/// 補間を modifier 側に持たせて毎フレーム作り直す（仕様 1.2 章）。
/// safe area を無視するのは背景だけで、本文には及ぼさない。タブバーは塗らず、下の色を Liquid Glass に拾わせる。
private struct ArtworkBackgroundModifier: ViewModifier, Animatable {
    var stops: ArtworkPalette.Stops
    var anchors: ArtworkPalette.MeshAnchors
    /// 停止点の数と位置は帯で違うので、形そのものを帯から引く（仕様 1.2 章）。
    /// 曲送りで変わるのは色だけなので、`animatableData` には入れない。
    let band: ArtworkPalette.Band

    /// 色のむらは飾りなので、「透明度を下げる」設定では単純な縦グラデーションへ戻す。
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    // 2 つを別々に補間すると、曲送りの途中で新旧の色が混ざった背景になる。
    var animatableData: AnimatablePair<ArtworkPalette.Stops, ArtworkPalette.MeshAnchors> {
        get { AnimatablePair(stops, anchors) }
        set {
            stops = newValue.first
            anchors = newValue.second
        }
    }

    func body(content: Content) -> some View {
        content.background { backdrop.ignoresSafeArea() }
    }

    @ViewBuilder
    private var backdrop: some View {
        if band == .player, !reduceTransparency {
            MeshGradient(
                width: 3, height: 3, points: Self.meshPoints, colors: meshColors, smoothsColors: true
            )
            // 色の滑らかな補間は両端の値を少し越えることがあるので、文字と操作が載る上下を幕で抑える。
            .overlay(Self.contrastScrim)
        } else {
            LinearGradient(stops: gradientStops, startPoint: .top, endPoint: .bottom)
        }
    }

    /// 中の点を格子からずらし、色の境目が縦横の帯に見えないようにする。
    private static let meshPoints: [SIMD2<Float>] = [
        [0, 0], [0.55, 0], [1, 0],
        [0, 0.45], [0.42, 0.4], [1, 0.52],
        [0, 1], [0.48, 1], [1, 1],
    ]

    private static let contrastScrim = LinearGradient(
        stops: [
            Gradient.Stop(color: .black.opacity(0.14), location: 0),
            Gradient.Stop(color: .black.opacity(0.08), location: 0.5),
            Gradient.Stop(color: .black.opacity(0.28), location: 1),
        ],
        startPoint: .top, endPoint: .bottom)

    /// 代表色を左上に、残りの色を右側へ置き、操作が並ぶ下端へ向けて沈める。
    private var meshColors: [Color] {
        [
            anchors.primary, anchors.primary.mixed(with: anchors.secondary), anchors.secondary,
            anchors.primary.mixed(with: anchors.tertiary), anchors.primary, anchors.tertiary,
            anchors.deep, anchors.deep.mixed(with: anchors.tertiary), anchors.deep,
        ].map { Color($0.uiColor) }
    }

    /// 両端は補間済みの `top` / `bottom` をそのまま使い、途中の点だけ基準色から作る。
    /// こうすると曲送りの補間で 3 点が動いたとき、途中の点も同じ比のまま付いて動く。
    private var gradientStops: [Gradient.Stop] {
        [Gradient.Stop(color: Color(stops.top.uiColor), location: 0)]
            + band.innerStops.map { inner in
                Gradient.Stop(
                    color: Color(stops.middle.scaled(by: inner.scale).uiColor), location: inner.location
                )
            }
            + [Gradient.Stop(color: Color(stops.bottom.uiColor), location: 1)]
    }
}
