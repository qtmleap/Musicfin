import SwiftUI

/// 行末の「…」メニュー。中身が空のときは余白も作らない。
struct RowMenu<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        if Content.self == EmptyView.self {
            EmptyView()
        } else {
            Menu {
                content
            } label: {
                // Apple 実機の「…」は幅 15 pt ほど。tint にも secondary にも寄せず、地に対する前景色で描く。
                // `Color.primary` は固定のラベル色で、アートワーク由来の明るい地の上でも白のまま残る。
                // 階層のほうの `.primary` なら親の `foregroundStyle` を不透明度 100% で継ぐ（仕様 1.2 章）。
                Image(systemName: "ellipsis")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    // 当たり判定は 44×44 pt を確保する。行に返す幅は従来の 32 pt のままにして、
                    // 記号の見える位置を動かさないよう、はみ出す 6 pt ずつを負の余白で相殺する。
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
                    .padding(.horizontal, -6)
            }
            .accessibilityLabel("操作")
            .buttonStyle(.plain)
        }
    }
}

/// 検索の入力前に並べる分類タイル。Apple Music の編集画像は持てないので、色面と名前で見分ける。
struct BrowseTile: View {
    let title: String
    let index: Int
    var height: CGFloat = 96

    private static let palette: [Color] = [
        .pink, .purple, .indigo, .blue, .teal, .green, .orange, .red,
    ]

    var body: some View {
        // `hashValue` は起動ごとに変わり色が安定しないので、一覧内の位置から色を決める。
        let color = Self.palette[index % Self.palette.count]
        return Text(title)
            .font(.headline)
            .foregroundStyle(.white)
            .lineLimit(2)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(12)
            // アクセシビリティサイズの 2 行が入るよう、96 pt は下限として扱い内容の高さを親へ返す。
            .frame(minHeight: height)
            // 地は単色。Apple 実機のタイルは縦にも横にも階調を持たない（仕様 1.1 章）。
            // 14 pt は Apple 実機の角の後退量に合わせた値。§9 の検索結果の小画像 4 pt とは別物なので、
            // 片方に合わせて動かさない。
            .background(color, in: .rect(cornerRadius: 14, style: .continuous))
            .contentShape(.rect)
    }
}

/// 検索タイルの列数と高さ。アルバムグリッドと同じく端末名ではなく幅で決める。
struct BrowseTileMetrics {
    let columns: Int
    let height: CGFloat

    init(width: CGFloat) {
        // 左右 20 pt・間隔 12 pt の 2 列で、393 pt 幅なら 1 枚 170×96 pt（Apple 実機の実測）。
        columns = width < 360 ? 1 : 2
        height = 96
    }

    var gridItems: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 12), count: columns)
    }
}

/// 曲一覧の先頭に置く再生・シャッフル。Apple Music と同じく横並びの 2 ボタンにする。
struct TrackListActions: View {
    let play: () -> Void
    let shuffle: () -> Void
    var height: CGFloat = 48
    var listInsets: CGFloat? = 20

    var body: some View {
        // 左右 20 pt・間隔 16 pt なので、393 pt 幅なら 1 つ 168.5 pt。Apple 実機の実測に合う。
        HStack(spacing: 16) {
            Button(action: play) { capsule("再生", systemImage: "play.fill") }
            Button(action: shuffle) { capsule("シャッフル", systemImage: "shuffle") }
        }
        .font(.body.weight(.semibold))
        .buttonStyle(.plain)
        .foregroundStyle(.tint)
        .listRowInsets(
            EdgeInsets(top: 8, leading: listInsets ?? 0, bottom: 12, trailing: listInsets ?? 0)
        )
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    /// `Label` を横幅いっぱいの枠に置くと記号と文字が 18 pt ほど離れるので、
    /// Apple 実機の実測どおり 6 pt で並べ直す。
    private func capsule(_ title: LocalizedStringResource, systemImage: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
            Text(title)
        }
        .frame(maxWidth: .infinity, minHeight: height)
        .background(Color(.secondarySystemBackground), in: .capsule)
    }
}

/// 読み込み失敗時の案内。ガラスのカードに載せて背景と区別する。
struct LoadErrorView: View {
    let message: String
    let retry: () async -> Void
    @State private var isRetrying = false

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.circle")
                .font(.title2)
                .foregroundStyle(.pink)
            Text("読み込めませんでした").font(.headline)
            Text(message).font(.footnote).foregroundStyle(.secondary)
            Button("再試行") {
                isRetrying = true
                Task {
                    await retry()
                    isRetrying = false
                }
            }
            .compatibleGlassProminentButton()
            .foregroundStyle(.white)
            .disabled(isRetrying)
        }
        .multilineTextAlignment(.center)
        .padding(20)
        .frame(maxWidth: .infinity)
        .compatibleGlass(in: .rect(cornerRadius: 24, style: .continuous))
        .padding(.horizontal, 16)
    }
}
