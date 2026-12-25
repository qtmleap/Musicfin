import SwiftUI
import UIKit

/// アルバム／プレイリストの詳細。大きなアートワークと収録曲リスト。
/// 画像・題名・再生操作・メニューの実行処理は共用し、ヘッダーの内訳と曲行だけを種別で分ける（仕様 8 章）。
struct AlbumDetailView: View {
    let album: MediaItem

    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackEngine.self) var player
    @State var tracks: [MediaItem] = []
    @State private var isLoading = true
    /// 罫線の左端は `TrackRow` の番号列と同じ基準で拡大させ、文字拡大時も曲名の左端に揃える。
    @ScaledMetric(relativeTo: .body) private var numberWidth: CGFloat = TrackRow.numberColumnWidth
    /// 再生カプセルの基準寸法。通常サイズでは仕様 7 章の 160×48 pt になる。
    @ScaledMetric(relativeTo: .headline) var playWidth: CGFloat = 160
    @ScaledMetric(relativeTo: .headline) var playHeight: CGFloat = 48
    /// プレイリストの曲行の画像。一覧（曲・お気に入り）と同じ 48 pt で、曲名の左端が 80 pt になる。
    /// 罫線の位置は `alignmentGuide` の Sendable なクロージャからも引くので隔離を外す。
    nonisolated private static let playlistArtworkSize: CGFloat = 48
    /// プレイリストは曲ごとに作品も番号も違うため、番号・ディスク・作品情報を出さない（仕様 8 章）。
    var isPlaylist: Bool { album.type == .playlist }
    /// 曲行と罫線の左右余白。iPad は表題（`wideHeader`）と同じ 34.5 pt へ揃える（仕様 6 章）。
    /// 20 pt のままだと同じ画面の中で表題より曲名だけが左へ出る。
    private var horizontalMargin: CGFloat {
        UIDevice.current.userInterfaceIdiom == .pad ? 34.5 : 20
    }

    var body: some View {
        GeometryReader { _ in
            let usesWideLayout = UIDevice.current.userInterfaceIdiom == .pad
            // iPhone は従来のアートワーク配色、iPad は Apple Music の表形式を使う。
            ArtworkBackdrop(item: album, band: .detail, artworkSize: 257) { palette in
                list(palette: palette, usesWideLayout: usesWideLayout)
            }
        }
    }

    private func list(palette: ArtworkPalette, usesWideLayout: Bool) -> some View {
        List {
            header(palette: palette, usesWideLayout: usesWideLayout)
                .listRowInsets(EdgeInsets())
                // 収録曲の始まりを示す区切り線を 1 本だけ残す（Apple 実機に合わせる）。
                .listRowSeparator(.hidden, edges: .top)
                .alignmentGuide(.listRowSeparatorLeading) { [horizontalMargin] _ in horizontalMargin }
                // 罫線の右端は既定で 16 pt どまりなので、左と同じ余白まで寄せる。
                .alignmentGuide(.listRowSeparatorTrailing) { [horizontalMargin] in
                    $0[.trailing] - horizontalMargin
                }
                .listRowBackground(Color.clear)
                // 収録曲の上の 1 本はこのヘッダー行が引くので、色もここで渡す。
                .listRowSeparatorTint(palette.separator)
                .id(palette.separator)

            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else {
                trackList(palette: palette)
            }
        }
        .listStyle(.plain)
        // 行の地を透明にしないと `List` の黒が残って背景が見えない（仕様 1.2 章）。
        .scrollContentBackground(.hidden)
        // 文字と記号は前景色に従わせる。`TrackRow` などの `.primary` / `.secondary` はここから派生する。
        .foregroundStyle(usesWideLayout ? Color.white : palette.foreground)
        .background(usesWideLayout ? Color.black : Color.clear)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent(palette: palette) }
        .task { await load() }
        .prefetchArtwork(isPlaylist ? tracks : [], size: Self.playlistArtworkSize)
    }

    // MARK: - 収録曲

    /// 罫線の色を `List` ではなく行ごとに渡すのは、`listRowSeparatorTint` が行の修飾子で、
    /// `List` 全体に掛けても無視されるため。黒を渡して 1 階調も動かないことを撮って確かめた。
    @ViewBuilder
    private func trackList(palette: ArtworkPalette) -> some View {
        let separator = palette.separator
        if isPlaylist {
            // 取得した順がプレイリストの並び順そのもの。ディスク番号で組み替えると
            // 再生は元の順のまま走るので、表示順と再生順が食い違う（仕様 8 章）。
            ForEach(tracks) { trackRow($0, palette: palette).id(RowKey($0.id, separator)) }
        } else {
            let grouped = Dictionary(grouping: tracks) { $0.parentIndexNumber ?? 1 }
            let discs = grouped.keys.sorted()

            ForEach(discs, id: \.self) { disc in
                Section {
                    ForEach(grouped[disc] ?? []) {
                        trackRow($0, palette: palette).id(RowKey($0.id, separator))
                    }
                } header: {
                    // ディスクが 1 枚だけならヘッダーは出さない。
                    if discs.count > 1 {
                        Text("ディスク \(disc)")
                            // 節の見出しは `plain` でも地を持つので、ここも透かさないと
                            // 貼り付いた見出しの帯だけ背景が切れて見える（仕様 1.2 章）。
                            .listRowBackground(Color.clear)
                    }
                }
            }
        }
    }

    private func trackRow(_ track: MediaItem, palette: ArtworkPalette) -> some View {
        HStack(spacing: 0) {
            Button {
                if let index = tracks.firstIndex(where: { $0.id == track.id }) {
                    player.play(items: tracks, startingAt: index)
                }
            } label: {
                // プレイリストの番号は収録アルバム内の位置なので出さず、代わりに画像と
                // 曲ごとのアーティストで一覧と同じ見分け方にする（仕様 8 章）。
                // 再生中の行も曲名は他の行と同じ前景色にする。tint（ピンク）のままだと
                // アートワーク由来の地に埋もれて読めない（仕様 1.2 章）。区別は棒に任せる。
                TrackRow(
                    track: track,
                    showsArtwork: isPlaylist,
                    artworkSize: Self.playlistArtworkSize,
                    isCurrent: player.currentItem?.id == track.id,
                    isPlaying: player.isPlaying,
                    currentStyle: AnyShapeStyle(palette.foreground),
                    currentArtworkScrim: palette.background
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(
                isPlaylist ? "playlist.track.\(track.id)" : "album.track.\(track.id)"
            )

            // 再生ボタンの外へ出し、「…」だけを押したときに曲を再生しない。
            RowMenu {
                Button {
                    player.playNext([track])
                } label: {
                    Label("次に再生", systemImage: "text.line.first.and.arrowtriangle.forward")
                }
                Button {
                    player.appendToQueue([track])
                } label: {
                    Label("最後に追加", systemImage: "text.line.last.and.arrowtriangle.forward")
                }
                Button {
                    Task { await library.toggleFavorite(track) }
                } label: {
                    Label(
                        library.isFavorite(for: track) ? "お気に入りから削除" : "お気に入りに追加",
                        systemImage: library.isFavorite(for: track) ? "heart.slash" : "heart"
                    )
                }
            }
            .accessibilityIdentifier("track.menu.\(track.id)")
        }
        .listRowBackground(Color.clear)
        .listRowSeparatorTint(palette.separator)
        // 行送り 52 pt。区切り線から曲名の中心までが Apple 実機と同じ 26 pt になる。
        // プレイリストは画像 48 pt なので同じ上下 4 pt で 56 pt になる。
        .listRowInsets(
            EdgeInsets(top: 4, leading: horizontalMargin, bottom: 4, trailing: horizontalMargin)
        )
        // 区切り線は番号や画像の列に食い込ませず、曲名の左端から引く。
        .alignmentGuide(.listRowSeparatorLeading) { [numberWidth, isPlaylist] _ in
            isPlaylist
                ? Self.playlistArtworkSize + TrackRow.artworkTitleSpacing
                : numberWidth + TrackRow.numberTitleSpacing
        }
        // 右端も既定の 16 pt ではなく、行の右端（左右 20 pt）に揃える。
        .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
        .swipeActions(edge: .leading) {
            Button {
                player.playNext([track])
            } label: {
                Label("次に再生", systemImage: "text.line.first.and.arrowtriangle.forward")
            }
            .tint(.orange)
        }
        .swipeActions(edge: .trailing) {
            Button {
                Task { await library.toggleFavorite(track) }
            } label: {
                Label("お気に入り", systemImage: library.isFavorite(for: track) ? "heart.slash" : "heart")
            }
            .tint(.pink)
        }
    }

    @ToolbarContentBuilder
    private func toolbarContent(palette: ArtworkPalette) -> some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button {
                    player.appendToQueue(tracks)
                } label: {
                    Label("最後に追加", systemImage: "text.line.last.and.arrowtriangle.forward")
                }
                Button {
                    player.playNext(tracks)
                } label: {
                    Label("次に再生", systemImage: "text.line.first.and.arrowtriangle.forward")
                }
                Button {
                    Task { await library.toggleFavorite(album) }
                } label: {
                    Label(
                        library.isFavorite(for: album) ? "お気に入りから削除" : "お気に入りに追加",
                        systemImage: library.isFavorite(for: album) ? "heart.slash" : "heart"
                    )
                }
            } label: {
                // ツールバーの記号はアクセント色にしない（仕様 1.1 章）。
                // `Color.primary` は固定のラベル色で背景に追従しないので、前景色を直に渡す（仕様 1.2 章）。
                Image(systemName: "ellipsis")
                    .foregroundStyle(palette.foreground)
            }
            .accessibilityLabel(
                isPlaylist ? String(localized: "プレイリストの操作") : String(localized: "アルバムの操作")
            )
            .disabled(tracks.isEmpty)
        }
    }

    private func load() async {
        tracks = await library.tracks(for: album)
        isLoading = false
    }
}

/// 行の同一性に罫線の色を混ぜるための鍵。`listRowSeparatorTint` は行ができた時点の色で貼られ、
/// あとからアートワークの色が届いても、使い回されたセルには貼り直されない
/// （アルバムを次々に開く経路で、既定の灰色のまま残るのを撮って確かめた）。
/// 色が変わったら別の行として作り直させることで、指定した色が必ず出る。
private struct RowKey: Hashable {
    let id: String
    let separator: Color

    init(_ id: String, _ separator: Color) {
        self.id = id
        self.separator = separator
    }
}

#Preview {
    NavigationStack {
        AlbumDetailView(album: MediaItem(id: "preview", name: "Preview Album", type: .musicAlbum))
    }
    .environment(AuthStore())
    .environment(LibraryStore())
    .environment(PlaybackEngine())
}
