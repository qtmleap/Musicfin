import SwiftUI
import UIKit

/// アルバム／プレイリストの詳細。大きなアートワークと収録曲リスト。
/// 画像・題名・再生操作・メニューの実行処理は共用し、ヘッダーの内訳と曲行だけを種別で分ける（仕様 8 章）。
struct AlbumDetailView: View {
    let album: MediaItem
    /// ダウンロード済みから開いた画面か。端末に無い曲を並べたり再生の列へ入れたりしないよう、通信せずに組み立てる。
    var downloadedOnly = false

    @Environment(AuthStore.self) private var auth
    @Environment(LibraryStore.self) var library
    @Environment(PlaybackEngine.self) var player
    @Environment(\.appNavigate) var appNavigate
    @Environment(AppToastCenter.self) var toastCenter: AppToastCenter?
    @Environment(DownloadStore.self) var downloads: DownloadStore?
    @Environment(PlaylistPickerCoordinator.self) var picker: PlaylistPickerCoordinator?
    @Environment(\.dismiss) var dismiss
    @State var tracks: [MediaItem] = []
    /// 見出しの再生・シャッフルを押した回数。手応えを返すきっかけにだけ使う。
    @State var playFeedback = 0
    @State private var hydrated: MediaItem?
    @State var isLoading = true
    @State var loadError: String?
    /// 通信できず、保存済みの曲だけを出しているか。
    @State var showsDownloadedFallback = false
    @State var editing = PlaylistDetailEditing()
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
    /// 見出しとお気に入りの判定に使う値。取り直せたときはそちらを優先する。
    var detail: MediaItem { hydrated ?? album }
    /// 曲行と罫線の左右余白。iPad は表題（`wideHeader`）と同じ 34.5 pt へ揃える（仕様 6 章）。
    /// 20 pt のままだと同じ画面の中で表題より曲名だけが左へ出る。
    private var horizontalMargin: CGFloat {
        UIDevice.current.userInterfaceIdiom == .pad ? 34.5 : 20
    }

    var body: some View {
        GeometryReader { geometry in
            // 横並びのヘッダーは幅が要る。iPad でもサイドバーで本文が狭いときは縦積みにする。
            let usesWideLayout =
                UIDevice.current.userInterfaceIdiom == .pad && geometry.size.width >= 640
            // 縦積みはアートワーク配色、横並びは Apple Music の表形式を使う。
            ArtworkBackdrop(item: album, band: .detail, artworkSize: 257) { palette in
                list(palette: palette, usesWideLayout: usesWideLayout)
            }
            // 背景・見出し・曲行の画像が欠けていても、ダウンロード済みの画面からは取りに行かない。
            .environment(\.artworkCacheOnly, downloadedOnly)
        }
    }

    private func list(palette: ArtworkPalette, usesWideLayout: Bool) -> some View {
        // 横並びはアートワーク由来の地を使わないので、行の色も外観（ライト・ダーク）に従わせる。
        let colors =
            usesWideLayout
            ? RowColors(
                foreground: .primary, background: Color(.systemBackground), separator: Color(.separator))
            : RowColors(
                foreground: palette.foreground, background: palette.background, separator: palette.separator)
        return List {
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
                .listRowSeparatorTint(colors.separator)
                .id(colors.separator)

            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else if downloadedOnly, tracks.isEmpty {
                ContentUnavailableView("ダウンロードした音楽はありません", systemImage: "arrow.down.circle")
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else if let loadError, tracks.isEmpty {
                LoadErrorView(message: loadError) { await load() }
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else if editing.isEditing {
                editableTrackList(foreground: colors.foreground, separator: colors.separator, margin: horizontalMargin)
            } else {
                trackList(colors: colors)
            }
        }
        .environment(\.editMode, .constant(editing.isEditing ? .active : .inactive))
        .listStyle(.plain)
        // 行の地を透明にしないと `List` の黒が残って背景が見えない（仕様 1.2 章）。
        .scrollContentBackground(.hidden)
        // 文字と記号は前景色に従わせる。`TrackRow` などの `.primary` / `.secondary` はここから派生する。
        .foregroundStyle(colors.foreground)
        .background(usesWideLayout ? Color(.systemBackground) : Color.clear)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent(foreground: colors.foreground) }
        // アートワーク由来の地ではステータスバーも地の明暗に合わせないと、ライトで文字が沈む。
        .toolbarColorScheme(
            usesWideLayout ? nil : (palette.prefersDarkForeground ? .light : .dark), for: .navigationBar
        )
        .sensoryFeedback(.impact(flexibility: .soft), trigger: playFeedback)
        .playlistEditingDialogs($editing, onRename: renamePlaylist, onDelete: deletePlaylist)
        // 途中で書き換えを断られたら、編集を続けさせない。
        .onChange(of: library.isPlaylistNonEditable(album.id)) { _, isDenied in
            if isDenied { editing.isEditing = false }
        }
        // 見えていない曲があるまま続けると、位置や行の指定が別の曲に当たる。
        .onChange(of: library.isPlaylistIncomplete(album.id)) { _, isIncomplete in
            if isIncomplete { editing.isEditing = false }
        }
        // 前のアカウントで送った編集の結果を、切り替え後の画面へ書かせない。
        .onChange(of: library.generation) { _, generation in
            editing.optimistic.reset(accountGeneration: generation, playlistID: album.id)
        }
        // サーバー側で曲目が変わっても、取得済みの一覧は自分からは取り直さない。
        .refreshable {
            // 名前の変更は一覧の側にしか現れない。
            if isPlaylist, !downloadedOnly { await library.loadPlaylists(force: true) }
            await load(force: true)
        }
        // iPad のサイドバーは同じ画面のまま対象だけが替わるので、前の曲を消してから読み直す。
        .task(id: album.id) {
            tracks = []
            hydrated = nil
            isLoading = true
            loadError = nil
            showsDownloadedFallback = false
            // 編集の世代だけは引き継ぐ。初めに戻すと、同じ一覧へ戻ったときに前回の編集の結果を取り違える。
            let optimistic = editing.optimistic
            editing = PlaylistDetailEditing(optimistic: optimistic)
            editing.optimistic.reset(accountGeneration: library.generation, playlistID: album.id)
            await load()
            await hydrateHeader()
        }
        // ダウンロード済みの画面では、ここで削除した曲を並びに残さない。
        .onChange(of: downloadedOnly ? storedTracks.map(\.id) : []) {
            if downloadedOnly { showStoredTracks() }
        }
        .prefetchArtwork(isPlaylist && !downloadedOnly ? tracks : [], size: Self.playlistArtworkSize)
    }

    // MARK: - 収録曲

    /// 罫線の色を `List` ではなく行ごとに渡すのは、`listRowSeparatorTint` が行の修飾子で、
    /// `List` 全体に掛けても無視されるため。黒を渡して 1 階調も動かないことを撮って確かめた。
    @ViewBuilder
    private func trackList(colors: RowColors) -> some View {
        let separator = colors.separator
        let current = currentRow
        // プレイリストには同じ曲が何度も入るので、行の同一性と再生開始は位置で決める。
        let numbered = Array(tracks.enumerated())
        if isPlaylist {
            // 取得した順がプレイリストの並び順そのもの。ディスク番号で組み替えると
            // 再生は元の順のまま走るので、表示順と再生順が食い違う（仕様 8 章）。
            ForEach(numbered, id: \.offset) { index, track in
                trackRow(track, at: index, isCurrent: index == current, colors: colors)
                    .id(RowKey(index, track.id, separator))
            }
        } else {
            let grouped = Dictionary(grouping: numbered) { $0.element.parentIndexNumber ?? 1 }
            let discs = grouped.keys.sorted()

            ForEach(discs, id: \.self) { disc in
                Section {
                    ForEach(grouped[disc] ?? [], id: \.offset) { index, track in
                        trackRow(track, at: index, isCurrent: index == current, colors: colors)
                            .id(RowKey(index, track.id, separator))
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

    /// 再生中として示す行。ID だけで比べると、同じ曲の行がすべて再生中になる。
    private var currentRow: Int? {
        guard let id = player.currentItem?.id else { return nil }
        // キューがこの一覧そのものなら位置まで分かる。混ぜた後などは最初の 1 件を指す。
        if tracks.map(\.id) == player.queue.map(\.id) { return player.currentIndex }
        return tracks.firstIndex { $0.id == id }
    }

    private func trackRow(
        _ track: MediaItem, at index: Int, isCurrent: Bool, colors: RowColors
    ) -> some View {
        HStack(spacing: 0) {
            Button {
                player.play(items: tracks, startingAt: index)
            } label: {
                // プレイリストの番号は収録アルバム内の位置なので出さず、代わりに画像と
                // 曲ごとのアーティストで一覧と同じ見分け方にする（仕様 8 章）。
                // 再生中の行も曲名は他の行と同じ前景色にする。tint（ピンク）のままだと
                // アートワーク由来の地に埋もれて読めない（仕様 1.2 章）。区別は棒に任せる。
                TrackRow(
                    track: track,
                    showsArtwork: isPlaylist,
                    artworkSize: Self.playlistArtworkSize,
                    isCurrent: isCurrent,
                    isPlaying: player.isPlaying,
                    currentStyle: AnyShapeStyle(colors.foreground),
                    currentArtworkScrim: colors.background
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(
                isPlaylist ? "playlist.track.\(track.id)" : "album.track.\(track.id)"
            )

            rowDownloadState(track, foreground: colors.foreground)

            // 再生ボタンの外へ出し、「…」だけを押したときに曲を再生しない。
            // アルバムの中の曲には、今いる画面へ移る項目を出さない。
            RowMenu { TrackMenuItems(track: track, showsAlbumNavigation: isPlaylist) }
                .accessibilityIdentifier("track.menu.\(track.id)")
        }
        .contextMenu {
            TrackMenuItems(
                track: track, showsAlbumNavigation: isPlaylist,
                onPlay: { player.play(items: tracks, startingAt: index) })
        }
        .listRowBackground(Color.clear)
        .listRowSeparatorTint(colors.separator)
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
                playNext([track])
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

    /// 行末は「…」だけが基本なので、取得の途中と失敗のときだけ状態を出す（仕様 10 章）。
    @ViewBuilder
    private func rowDownloadState(_ track: MediaItem, foreground: Color) -> some View {
        if let downloads, downloads.taskState(for: track.id) != nil, !downloads.isDownloaded(trackID: track.id) {
            DownloadStatusButton(target: .track(track), diameter: 32, symbolSize: 13, foreground: foreground)
                .accessibilityIdentifier("track.download.state.\(track.id)")
        }
    }

    /// 操作しても画面が変わらないので、待ち行列へ入ったことを知らせる。
    func playNext(_ items: [MediaItem]) {
        player.playNext(items)
        toastCenter?.showSuccess(
            String(localized: "次に再生に追加"), systemImage: "text.line.first.and.arrowtriangle.forward")
    }

    /// 曲やメニューから移ってきた画面は ID と名前しか持たないので、見出しの情報を取り直す。
    /// 取れなくても収録曲は見せられるので、失敗は知らせない。
    private func hydrateHeader() async {
        guard !downloadedOnly, !isPlaylist, album.genres == nil, album.productionYear == nil, let client = auth.client
        else { return }
        let fetched = try? await client.fetchItem(id: album.id)
        guard !Task.isCancelled else { return }
        hydrated = fetched
    }
}

/// 行の同一性に罫線の色を混ぜるための鍵。`listRowSeparatorTint` は行ができた時点の色で貼られ、
/// あとからアートワークの色が届いても、使い回されたセルには貼り直されない
/// （アルバムを次々に開く経路で、既定の灰色のまま残るのを撮って確かめた）。
/// 色が変わったら別の行として作り直させることで、指定した色が必ず出る。
private struct RowKey: Hashable {
    /// 同じ曲が 2 回入る一覧でも行が衝突しないよう、位置も含める。
    let index: Int
    let id: String
    let separator: Color

    init(_ index: Int, _ id: String, _ separator: Color) {
        self.index = index
        self.id = id
        self.separator = separator
    }
}

/// 曲行が地に合わせて使う色。横並びと縦積みで出どころが違う。
private struct RowColors {
    let foreground: Color
    let background: Color
    let separator: Color
}

#Preview {
    NavigationStack {
        AlbumDetailView(album: MediaItem(id: "preview", name: "Preview Album", type: .musicAlbum))
    }
    .environment(AuthStore())
    .environment(LibraryStore())
    .environment(PlaybackEngine())
}
