import SwiftUI
import UIKit

/// 入力前にも探し方を示し、検索結果とブラウズを同じ素朴なリストでつなぐ。
struct SearchView: View {
    /// 検索欄は iOS 26 の検索タブとしてタブバー側に出すので、入力そのものは `RootView` が持つ。
    @Binding var query: String

    @Environment(AuthStore.self) private var auth
    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackEngine.self) private var player
    @Environment(AlbumCatalog.self) private var catalog
    /// 上端の罫線を 1 物理画素で描くため（仕様 9 章）。
    @Environment(\.displayScale) private var displayScale
    @State private var model = SearchModel()
    @State private var genres: [GenreEntry]?
    @State private var genreError: String?

    private var term: String { SearchModel.term(for: query) }
    private var tracks: [MediaItem] { model.results.filter { $0.type == .audio } }
    private var horizontalMargin: CGFloat {
        UIDevice.current.userInterfaceIdiom == .pad ? 34.5 : 20
    }

    var body: some View {
        Group {
            if term.isEmpty {
                browse
            } else {
                resultList
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppBackdrop())
        .tint(.pink)
        .tabNavigationTitle(Text("検索"))
        .accessibilityIdentifier("search.root")
        .overlay { searchStatus }
        .onChange(of: query) { _, value in model.queryChanged(value) }
        // 画面を離れた検索は task のキャンセルで破棄する。
        .task(id: [query, String(model.retryGeneration)]) {
            await model.run(query: query) { auth.client }
        }
        .prefetchArtwork(model.results, size: SearchResultRow.artworkSize)
    }

    private var resultList: some View {
        let separatorTrailingInset = horizontalMargin
        return List {
            // 一覧の上の罫線だけは左 20 pt から引き、**この 1 本だけ自分で描く**（仕様 9 章）。
            // システムの区切り線は太さを指定できず 1 pt（3 物理画素）で出るのに対し、
            // Apple 実機の上端の 1 本は 1 物理画素だったため。行どうしの罫線は 3 物理画素で
            // 一致しているので、そちらはシステムのまま触らない。
            // 届く範囲は `alignmentGuide` ではなく行の余白で作る。自分で描く矩形なので、
            // 左 20 pt・右 0 pt はそのまま `listRowInsets` で表せる。
            Rectangle()
                .fill(Color(.separator))
                .frame(height: 1 / displayScale)
                .listRowInsets(
                    EdgeInsets(top: 0, leading: horizontalMargin, bottom: 0, trailing: 0)
                )
                .listRowSeparator(.hidden)

            // 種別で分けず、サーバーが返した順のまま 1 つの一覧に混ぜる（仕様 9 章）。
            ForEach(model.results) { item in
                resultRow(item)
                    // 画像 56 pt に上下 10 pt で行ピッチ 76 pt。
                    .listRowInsets(
                        EdgeInsets(
                            top: 10,
                            leading: horizontalMargin,
                            bottom: 10,
                            trailing: horizontalMargin
                        )
                    )
                    .alignmentGuide(.listRowSeparatorLeading) { _ in
                        SearchResultRow.artworkSize + SearchResultRow.titleSpacing
                    }
                    // この画面だけ罫線を画面の右端まで伸ばす。仕様 1.1 章の 20 pt に対する例外で、
                    // 他の一覧へ広げてはいけない（仕様 9 章）。
                    .alignmentGuide(.listRowSeparatorTrailing) {
                        $0[.trailing] + separatorTrailingInset
                    }
            }

            if model.hasMore {
                SearchPageFooter(
                    failed: model.loadMoreError != nil, revision: model.cursor?.receivedCount ?? 0,
                    isLoading: { model.isLoadingMore }, load: loadMore
                )
                .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
    }

    private func loadMore() async {
        await model.loadMore { term, cursor in
            try await SearchModel.searchServer(term: term, cursor: cursor, client: auth.client)
        }
        if let message = model.loadMoreError { library.favoriteErrorMessage = message }
    }

    /// 入力前の画面。Apple Music の分類タイルに倣い、ジャンルを大きなタイルで並べる。
    private var browse: some View {
        GeometryReader { geometry in
            let metrics = BrowseTileMetrics(width: geometry.size.width)
            ScrollView {
                LazyVGrid(columns: metrics.gridItems, spacing: 12) {
                    ForEach(Array((genres ?? []).enumerated()), id: \.element.id) { index, genre in
                        NavigationLink(value: LibraryRoute.genre(name: genre.name, id: genre.genreID)) {
                            BrowseTile(
                                title: genre.name, index: index, height: metrics.height,
                                artworkItem: catalog.albums(in: genre.name).first)
                        }
                        .buttonStyle(.plain)
                    }
                }
                // iPad は split detail 共通の 34.5 pt、iPhone は一覧本体の 20 pt に揃える（仕様 1.1・6 章）。
                .padding(.horizontal, horizontalMargin)
                // 上端はツールバーが返す間隔だけで足りる。ここで足すと見出しとタイルが離れる。
                .padding(.bottom, 16)
            }
            .overlay {
                if let genres {
                    if genres.isEmpty {
                        ContentUnavailableView("ジャンルがありません", systemImage: "guitars")
                    }
                } else if let genreError {
                    LoadErrorView(message: genreError) { await loadGenres() }
                } else {
                    ProgressView()
                }
            }
        }
        .task { await loadGenres() }
    }

    private func loadGenres() async {
        genreError = nil
        do {
            genres = try await GenreEntry.load(from: library, fallback: catalog)
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            genreError = error.localizedDescription
        }
    }

    @ViewBuilder
    private func resultRow(_ item: MediaItem) -> some View {
        switch item.type {
        case .audio:
            // 曲の行だけ行末に「…」を置く。遷移する行は「›」が付く（仕様 9 章）。
            HStack(spacing: 0) {
                Button {
                    play(item)
                } label: {
                    SearchResultRow(
                        item: item, subtitle: subtitle(for: item),
                        isCurrent: player.currentItem?.id == item.id, isPlaying: player.isPlaying)
                }
                .buttonStyle(.plain)
                // 同名の曲が並ぶので、撮影テストは表示名ではなく item ID でこの行を選ぶ。
                .accessibilityIdentifier(searchResultIdentifier(for: item))

                RowMenu { TrackMenuItems(track: item) }
                    .accessibilityIdentifier("search.menu.\(item.id)")
            }
            .contextMenu { TrackMenuItems(track: item, onPlay: { play(item) }) }
        case .musicArtist:
            MediaItemLink(item: item) {
                SearchResultRow(item: item, subtitle: subtitle(for: item), isCircular: true)
            }
            .accessibilityIdentifier(searchResultIdentifier(for: item))
        default:
            MediaItemLink(item: item) {
                SearchResultRow(item: item, subtitle: subtitle(for: item))
            }
            .contextMenu {
                if item.type == .musicAlbum || item.type == .playlist {
                    AlbumContextMenuItems(album: item)
                }
            }
            .accessibilityIdentifier(searchResultIdentifier(for: item))
        }
    }

    /// 曲を選ぶと、結果に並ぶ曲だけを順番どおりに待ち行列へ積む。
    private func play(_ item: MediaItem) {
        guard let index = tracks.firstIndex(where: { $0.id == item.id }) else { return }
        player.play(items: tracks, startingAt: index)
    }

    /// 表示名が同じ結果でも Jellyfin の実体を取り違えないよう、種別と item ID を識別子へ含める。
    private func searchResultIdentifier(for item: MediaItem) -> String {
        "search.result.\(item.type?.rawValue ?? "Unknown").\(item.id)"
    }

    /// 副題は「種別を示す語 ＋ 中点 ＋ 補足」。区分見出しを出さないので、
    /// 種別がここでしか分からない（仕様 9 章）。補足は曲・アルバムのアーティストだけ。
    ///
    /// ここだけ明示キーを使う。日本語は同じ「曲」でも、ライブラリの分類名は集合を指すので
    /// 英語では "Songs"、ここは 1 件を指すので "Song" と、同じ語から 2 通りを引く必要がある。
    /// 既存のキーは分類名として複数形で埋まっているため、1 件を指す側に別のキーを与える。
    private func subtitle(for item: MediaItem) -> String {
        // 種別語はこの 4 種にだけ出す。`ItemKind` は他にもあり、`type` は省略もされうるので、
        // 当てはまらないものを「プレイリスト」に丸めると副題が嘘をつく。分からないときは黙る。
        let kind: String? =
            switch item.type {
            case .audio: String(localized: "search.type.song", defaultValue: "曲")
            case .musicAlbum: String(localized: "search.type.album", defaultValue: "アルバム")
            case .musicArtist: String(localized: "search.type.artist", defaultValue: "アーティスト")
            case .playlist: String(localized: "search.type.playlist", defaultValue: "プレイリスト")
            default: nil
            }
        guard let kind else { return "" }
        guard item.type == .audio || item.type == .musicAlbum,
            let artist = item.displayArtist ?? item.albumArtist
        else {
            return kind
        }
        return "\(kind) · \(artist)"
    }

    @ViewBuilder
    private var searchStatus: some View {
        if !term.isEmpty {
            if model.isSearching {
                ProgressView("検索中…")
            } else if let errorMessage = model.errorMessage {
                LoadErrorView(message: errorMessage) { model.retry() }
                    // 再試行ボタンを個別の要素に残したまま、状態の帯を識別できるようにする。
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("search.error")
            } else if model.results.isEmpty {
                ContentUnavailableView.search(text: term)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("search.empty")
            }
        }
    }
}

/// 検索結果の 1 行。種別で分けない 1 つの一覧に混ぜるので、骨格は全種別で共通にする（仕様 9 章）。
private struct SearchResultRow: View {
    /// 画像 56 pt、そこから本文まで 12 pt で、本文の左端が 88 pt になる。
    /// 罫線の左端も同じ基準で引くので、`alignmentGuide` の Sendable なクロージャから触れるようにする。
    nonisolated static let artworkSize: CGFloat = 56
    nonisolated static let titleSpacing: CGFloat = 12

    let item: MediaItem
    let subtitle: String
    /// アーティストだけは Apple 実機と同じく円で見せる（仕様 9 章）。
    var isCircular = false
    /// この行が今の曲か。曲の行だけが渡す。
    var isCurrent = false
    var isPlaying = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: Self.titleSpacing) {
            // 角丸はこの画面だけ 4 pt。Apple の輪郭の実測から円弧で近似した値（精度は約 ±0.5 pt）で、
            // 他画面の 8 pt へ波及させない（仕様 9 章）。アーティストは直径 56 pt の円のまま。
            ArtworkView(
                item: item, size: Self.artworkSize,
                cornerRadius: isCircular ? Self.artworkSize / 2 : 4
            )
            .overlay {
                // 画像の明暗は曲ごとに違うので、黒い幕の上に白い棒を載せる。
                if isCurrent {
                    ZStack {
                        Color.black.opacity(0.5)
                        PlayingEqualizer(
                            width: Self.artworkSize, isAnimating: isPlaying && !reduceMotion && !AppMotion.isReduced,
                            style: AnyShapeStyle(.white))
                    }
                    .clipShape(.rect(cornerRadius: 4))
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.displayName)
                    .font(.subheadline)
                    .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                    .lineLimit(1)
                // 種別も補足も無いときは行を作らない。空の 2 行目は題名を上へずらすだけで何も伝えない。
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.footnote)
                        // 階層的な `.secondary` は地に対する不透明度なので、黒地で Apple より暗く沈む。
                        // ラベル色そのものを指定して、地が変わっても同じ色になるようにする（仕様 9 章）。
                        .foregroundStyle(Color(.secondaryLabel))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
        }
        .contentShape(.rect)
    }
}

#Preview {
    NavigationStack { SearchView(query: .constant("")) }
        .environment(AuthStore())
        .environment(PlaybackEngine())
        .environment(LibraryStore())
        .tint(.pink)
        .environment(AlbumCatalog())
}
