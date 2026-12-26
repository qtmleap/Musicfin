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

/// 検索の入力前に並べる分類タイル。Apple Music の編集画像は持てないので、色面と手元の画像か記号で見分ける。
struct BrowseTile: View {
    let title: String
    let index: Int
    var height: CGFloat = 96
    /// 分類を代表する作品。無ければ分類名に合わせた記号を置く。
    var artworkItem: MediaItem? = nil

    /// 白い文字が読めるよう、どちらの端も白との対比が 4.5:1 を超える濃さにする。
    private static let palette: [(top: UInt32, bottom: UInt32)] = [
        (0xB81D4E, 0x7F1034), (0x6A2C91, 0x431863), (0x37399C, 0x1F2068), (0x0F5499, 0x083466),
        (0x0D6B6E, 0x064548), (0x196B3D, 0x0D4525), (0xA64B00, 0x733100), (0xA82820, 0x731611),
    ]

    /// 分類名はサーバーの自由入力なので、よくある英語の綴りだけを拾い、外れたら音符にする。
    private static let symbols: [(keywords: [String], name: String)] = [
        (["rock", "metal", "punk"], "guitars.fill"),
        (["classic", "orchestra", "baroque"], "music.quarternote.3"),
        (["electro", "techno", "house", "dance", "edm", "trance"], "waveform.path.ecg"),
        (["jazz", "piano", "blues"], "pianokeys"),
        (["pop", "vocal", "hip", "rap", "r&b", "soul"], "music.mic"),
        (["anime", "game"], "sparkles"),
        (["soundtrack", "score", "compilation"], "music.note.list"),
    ]

    private var symbolName: String {
        let name = title.lowercased()
        return Self.symbols.first { entry in entry.keywords.contains { name.contains($0) } }?.name ?? "music.note"
    }

    private static func color(_ hex: UInt32) -> Color {
        Color(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255)
    }

    var body: some View {
        // `hashValue` は起動ごとに変わり色が安定しないので、一覧内の位置から色を決める。
        let colors = Self.palette[index % Self.palette.count]
        // 14 pt は Apple 実機の角の後退量に合わせた値。§9 の検索結果の小画像 4 pt とは別物なので、
        // 片方に合わせて動かさない。
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return Text(title)
            .font(.headline)
            .foregroundStyle(.white)
            .lineLimit(2)
            .multilineTextAlignment(.leading)
            // 右下の画像に文字が掛からないよう、右側を空ける。
            .padding(.trailing, 44)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(12)
            // アクセシビリティサイズの 2 行が入るよう、高さは下限として扱い内容の高さを親へ返す。
            .frame(minHeight: height)
            .background {
                ZStack(alignment: .bottomTrailing) {
                    LinearGradient(
                        colors: [Self.color(colors.top), Self.color(colors.bottom)],
                        startPoint: .topLeading, endPoint: .bottomTrailing)
                    accent
                }
                .clipShape(shape)
                .accessibilityHidden(true)
            }
            .contentShape(.rect)
    }

    @ViewBuilder
    private var accent: some View {
        if let artworkItem {
            ArtworkView(item: artworkItem, size: 56, cornerRadius: 8)
                .shadow(color: .black.opacity(0.3), radius: 6, y: 3)
                .rotationEffect(.degrees(12))
                .offset(x: 2, y: 2)
        } else {
            Image(systemName: symbolName)
                .font(.system(size: 44))
                .foregroundStyle(.white.opacity(0.22))
                .rotationEffect(.degrees(-10))
                .padding(.trailing, 8)
                .padding(.bottom, 8)
        }
    }
}

/// 検索タイルの列数と高さ。アルバムグリッドと同じく端末名ではなく幅で決める。
struct BrowseTileMetrics {
    let columns: Int
    let height: CGFloat

    init(width: CGFloat) {
        // 左右 20 pt・間隔 12 pt の 2 列で、393 pt 幅なら 1 枚 170×96 pt（Apple 実機の実測）。
        // 広い窓で 2 列のままだとタイルが横に間延びするので、列を増やす。
        columns =
            switch width {
            case ..<360: 1
            case ..<650: 2
            case ..<980: 3
            default: 4
            }
        height = width >= 650 ? 112 : 96
    }

    var gridItems: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 12), count: columns)
    }
}

/// 曲一覧の先頭に置く再生・シャッフル。Apple Music と同じく横並びの 2 ボタンにする。
struct TrackListActions: View {
    enum Action: Equatable { case play, shuffle }

    let play: () -> Void
    let shuffle: () -> Void
    var height: CGFloat = 48
    var listInsets: CGFloat? = 20
    /// 曲を集めている最中の操作。集め終わるまで二重に押させない。
    var preparing: Action? = nil

    @State private var tapCount = 0

    var body: some View {
        // 左右 20 pt・間隔 16 pt なので、393 pt 幅なら 1 つ 168.5 pt。Apple 実機の実測に合う。
        HStack(spacing: 16) {
            Button {
                tapCount += 1
                play()
            } label: {
                capsule("再生", systemImage: "play.fill", isPreparing: preparing == .play)
            }
            Button {
                tapCount += 1
                shuffle()
            } label: {
                capsule("シャッフル", systemImage: "shuffle", isPreparing: preparing == .shuffle)
            }
        }
        .font(.body.weight(.semibold))
        .buttonStyle(.plain)
        .foregroundStyle(.tint)
        .disabled(preparing != nil)
        .sensoryFeedback(.impact(flexibility: .soft), trigger: tapCount)
        .listRowInsets(
            EdgeInsets(top: 8, leading: listInsets ?? 0, bottom: 12, trailing: listInsets ?? 0)
        )
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    /// `Label` を横幅いっぱいの枠に置くと記号と文字が 18 pt ほど離れるので、
    /// Apple 実機の実測どおり 6 pt で並べ直す。
    private func capsule(_ title: LocalizedStringResource, systemImage: String, isPreparing: Bool) -> some View {
        HStack(spacing: 6) {
            // 記号の幅を残したまま回転表示を重ね、切り替えで文字が動かないようにする。
            Image(systemName: systemImage)
                .opacity(isPreparing ? 0 : 1)
                .overlay {
                    if isPreparing {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 16, height: 16)
                    }
                }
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
