import SwiftUI
import UIKit

// ブラウズ画面で共有する部品。Apple Music 実機に合わせ、装飾を足さず素材そのものを見せる。

/// 各画面の背景。アートワークの色を邪魔しないよう、Apple Music と同じく無彩色の地にする。
/// `List` に重ねるときは `.scrollContentBackground(.hidden)` を併用する。
struct AppBackdrop: View {
    var body: some View {
        Color(.systemBackground)
            .ignoresSafeArea()
    }
}

/// アルバム／プレイリストのカード。影や大きな角丸は付けず、アートワーク自体を主役にする。
struct AlbumCard: View {
    let item: MediaItem
    var size: CGFloat = 160
    /// 省略時はアーティスト名。アーティスト詳細のように文脈で自明なときは別の文言（年など）に差し替える。
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Apple 実機の角の輪郭は一辺に比例せず、ライブラリの一覧の行は 5 pt、検索結果の行だけが 4 pt、
            // グリッドのカードは 8 pt で分かれる（仕様 1.1 章）。
            ArtworkView(item: item, size: size, cornerRadius: 8)

            // Apple 実機は作品名とアーティスト名を同じ大きさで置き、色の濃淡だけで主従を付ける。
            // 左端も画像に揃うので、文字側に横余白は入れない。
            VStack(alignment: .leading, spacing: 2) {
                Text(item.displayName)
                    .font(.footnote)
                    .lineLimit(1)
                Text(subtitle ?? item.albumArtist ?? item.displayArtist ?? item.albumSubtitle)
                    .font(.footnote)
                    // 階層スタイルの `.secondary` は現在の前景スタイルからの導出なので、`List` の中に
                    // 置いたときだけ白の半分になり、`ScrollView` に置いた同じカードと色が食い違う。
                    // 置き場所で副題の色が変わる理由は無いので、ラベル色を直に指して固定する。
                    // Apple 実機のライブラリは下部 UI に隠れて測れない。実測ではなく、ホーム・
                    // アルバム一覧に既に出ている側へ揃える一貫性の判断（仕様 1.1 章）。
                    .foregroundStyle(Color(.secondaryLabel))
                    .lineLimit(1)
            }
        }
        .frame(width: size)
    }
}

/// アーティスト一覧の 1 行。Apple Music と同じく円形のアートワークと名前だけで構成する。
struct ArtistRow: View {
    let artist: MediaItem

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(item: artist, size: 48, cornerRadius: 24)
            Text(artist.displayName)
                .font(.body)
                .lineLimit(1)
            Spacer()
        }
        .contentShape(.rect)
    }
}

/// アルバム／プレイリストなど「入れ物」の 1 行。Apple Music に合わせて画像を大きめに取る。
struct ContainerRow: View {
    let item: MediaItem
    var subtitle: String?

    var body: some View {
        HStack(spacing: 12) {
            // 一辺は 64 pt だが、ライブラリの一覧の行なので曲一覧と同じ 5 pt（仕様 1.1 章）。
            ArtworkView(item: item, size: 64, cornerRadius: 5)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.displayName)
                    .lineLimit(1)
                // 副題は作品名より一段だけ小さくする。Apple 実機は 17 pt に対して 15 pt。
                Text(subtitle ?? item.albumArtist ?? item.displayArtist ?? item.albumSubtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .contentShape(.rect)
    }
}

/// ホーム右上のアカウント導線。Jellyfin にユーザー画像の API がないので、頭文字か人物グリフで代用する。
struct AccountAvatar: View {
    let name: String?
    var size: CGFloat = 30

    private var initial: String? {
        guard let first = name?.trimmingCharacters(in: .whitespacesAndNewlines).first else { return nil }
        return String(first).uppercased()
    }

    var body: some View {
        ZStack {
            Circle().fill(.quaternary)
            if let initial {
                Text(initial)
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(Color.primary)
            } else {
                Image(systemName: "person.fill")
                    .font(.system(size: size * 0.4))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
    }
}

/// ライブラリのメニュー行に付けるアイコン。Apple Music と同じく tint 色のグリフだけで示す。
struct MenuIcon: View {
    let systemImage: String

    var body: some View {
        // Apple 実機のグリフは 22〜24 pt 幅。枠を 24 pt に取ると行の文字が左端 61 pt に揃う。
        Image(systemName: systemImage)
            .font(.system(size: 22, weight: .regular))
            .foregroundStyle(.tint)
            .frame(width: 24, alignment: .leading)
    }
}

/// 見出しと「すべて表示」を備えた横スクロールのセクション。
/// Apple Music と同じく、見出し自体を送り先へのリンクにして余計な装飾を足さない。
struct CarouselSection<Content: View, Destination: View>: View {
    let title: LocalizedStringResource
    @ViewBuilder var destination: Destination
    @ViewBuilder var content: Content

    /// 同じ画面のグリッドや大見出しと左端をそろえる。iPad の detail だけ 34.5 pt（仕様 6 章）。
    private var horizontalMargin: CGFloat {
        UIDevice.current.userInterfaceIdiom == .pad ? 34.5 : 20
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                NavigationLink {
                    destination
                } label: {
                    HStack(spacing: 8) {
                        Text(title)
                            .font(.title2.bold())
                            .foregroundStyle(Color.primary)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("\(title)をすべて表示"))
                Spacer(minLength: 8)
            }
            .padding(.horizontal, horizontalMargin)

            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    content
                }
                // 同じ画面のグリッドと同じ余白にして、見出しとカードの左端も揃える。
                .padding(.horizontal, horizontalMargin)
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .scrollIndicators(.hidden)
        }
    }
}

/// ホームとアルバム一覧で同じ列幅を使い、ウインドウのリサイズ時にも列を揃える。
/// 端末名ではなく利用可能幅で列数を決める（`docs/ui-spec.md` 6 章）。
struct AlbumGridMetrics {
    /// 列間（仕様 2 章）。列数の判定と実際の割り付けで同じ値を使わないと、選んだ列数と描く幅がずれる。
    private static let columnSpacing: CGFloat = 12
    /// 段間（仕様 2 章）。Apple 実機は画像上端から次段の画像上端までのうち画像以外が縦に 60.3 pt で、
    /// そのうち画像→文字と段間の内訳までは切り分けられていない。文字まわりは横送りでも使う寸法なので、
    /// 影響がこのグリッドだけで閉じる段間へ差を寄せている。列間と同じく、使う側で書き分けない。
    static let rowSpacing: CGFloat = 19
    /// 目安の帯 180〜220 pt の中心。帯の端ではなくここからの距離で列数を選ぶ（仕様 6 章）。
    private static let targetImageWidth: CGFloat = 200

    let columns: Int
    let size: CGFloat

    /// `horizontalMargin` は呼び出し側がグリッドに与える左右余白。iPhone の 20 pt が既定で、
    /// iPad の detail は 34.5 pt を渡す（仕様 6 章）。ここへ渡し忘れると列幅が余白ぶんだけはみ出す。
    init(width: CGFloat, horizontalMargin: CGFloat = 20) {
        // 左右余白ぶんを引いた残りに列を割る（仕様 2 章）。2 列なら画像幅は `(残り − 12) / 2` になる。
        let available = max(1, width - horizontalMargin * 2)
        // 画像幅 1 列あたり。列数を増やすほど単調に縮む。
        let imageWidth = { (count: Int) in
            (available - CGFloat(count - 1) * Self.columnSpacing) / CGFloat(count)
        }
        if width < 360 {
            columns = 1
        } else if width < 600 {
            columns = 2
        } else {
            // 180〜220 pt のどの列数でも帯に入らない幅があるので、帯に入る最小でも最大でもなく、
            // 中心 200 pt にもっとも近い画像幅になる列数を選ぶ（仕様 6 章）。
            // 単調に縮むので、200 pt を保てる最大の列数と、その 1 つ先だけ比べれば足りる。
            var fitting = 3
            while imageWidth(fitting + 1) >= Self.targetImageWidth { fitting += 1 }
            let overshoot = abs(imageWidth(fitting) - Self.targetImageWidth)
            let undershoot = abs(imageWidth(fitting + 1) - Self.targetImageWidth)
            columns = overshoot <= undershoot ? fitting : fitting + 1
        }
        size = max(1, imageWidth(columns))
    }

    var gridItems: [GridItem] {
        Array(repeating: GridItem(.fixed(size), spacing: Self.columnSpacing), count: columns)
    }
}
