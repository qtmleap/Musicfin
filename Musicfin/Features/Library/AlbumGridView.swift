import SwiftUI
import UIKit

// MARK: - アルバム一覧

/// アルバムのグリッド。`albums` を渡せばその一覧を、渡さなければカタログ全体を無限スクロールで出す。
struct AlbumGridView: View {
    let title: String
    var albums: [MediaItem]?
    var feed: LibraryFeed?
    /// タブの入口だけ画面名を出し、ライブラリから開く一覧の配置は保つ。
    var isTabRoot = false

    @Environment(AuthStore.self) private var auth
    @Environment(AlbumCatalog.self) private var catalog
    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackEngine.self) private var player
    @State private var query = ""
    @State private var order: LibrarySort?
    /// 収録曲を集めている間は二重に押させない。アルバム数だけ問い合わせが走るので時間がかかる。
    @State private var isPreparing = false

    private var activeFeed: LibraryFeed? { isTabRoot ? .recentlyAdded : feed }
    private var source: [MediaItem] {
        if let activeFeed { return library.page(for: activeFeed).items }
        return albums ?? catalog.items
    }
    private var items: [MediaItem] {
        let filtered = source.matching(query)
        if let order { return order.sort(filtered) }
        return activeFeed == nil ? LibrarySort.title.sort(filtered) : filtered
    }
    private var usesPadPresentation: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    var body: some View {
        Group {
            if usesPadPresentation {
                padGrid
            } else {
                phoneGrid
            }
        }
        .background(AppBackdrop())
        .prefetchArtwork(source, size: 200)
        .modifier(
            AlbumGridChildNavigationTitle(title: title, usesPadPresentation: usesPadPresentation, isTabRoot: isTabRoot)
        )
        .librarySearchable(
            text: $query,
            prompt: "検索",
            horizontalMargin: usesPadPresentation ? 34.5 : 20,
            isEnabled: !isTabRoot
        )
        .libraryNavigationMargins(usesPadPresentation ? 34.5 : 20)
        .toolbar {
            if usesPadPresentation {
                if !isTabRoot {
                    ToolbarItem(placement: .topBarLeading) {
                        Text(title)
                            .font(.largeTitle.bold())
                            .accessibilityAddTraits(.isHeader)
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !isTabRoot {
                        Button {
                            play(shuffled: false)
                        } label: {
                            Image(systemName: "play.fill")
                                .foregroundStyle(Color.primary)
                        }
                        .disabled(items.isEmpty || isPreparing)
                        .accessibilityLabel("再生")
                        Button {
                            play(shuffled: true)
                        } label: {
                            Image(systemName: "shuffle")
                                .foregroundStyle(Color.primary)
                        }
                        .disabled(items.isEmpty || isPreparing)
                        .accessibilityLabel("シャッフル")
                    }
                    Menu {
                        Picker("並べ替え", selection: Binding(get: { order ?? .title }, set: { order = $0 })) {
                            ForEach([LibrarySort.title, .artist, .year], id: \.self) { option in
                                Text(option.label).tag(option)
                            }
                        }
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease")
                            .foregroundStyle(Color.primary)
                    }
                    .accessibilityLabel("並べ替え")
                    Menu {
                        Button("情報", systemImage: "info.circle") {}
                    } label: {
                        Image(systemName: "ellipsis")
                            .foregroundStyle(Color.primary)
                    }
                    .accessibilityLabel("その他")
                }
            } else {
                LibrarySortMenu(
                    order: Binding(get: { order ?? .title }, set: { order = $0 }), options: [.title, .artist, .year])
            }
        }
        .tabNavigationTitle(Text(title), isEnabled: isTabRoot)
    }

    private var phoneGrid: some View {
        GeometryReader { geometry in
            let metrics = AlbumGridMetrics(width: geometry.size.width)
            ScrollView {
                LazyVStack(spacing: 0) {
                    albumGrid(columns: metrics.gridItems, size: metrics.size, horizontalMargin: 20)
                    pagination
                }
                .padding(.top, 14)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if !isTabRoot, !items.isEmpty {
                    albumActions
                }
            }
            .overlay { emptyOverlay }
        }
    }

    private var albumActions: some View {
        TrackListActions(
            play: { play(shuffled: false) },
            shuffle: { play(shuffled: true) },
            listInsets: nil
        )
        .disabled(isPreparing)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.bar)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.albums.actions")
    }

    private var padGrid: some View {
        GeometryReader { geometry in
            let spacing: CGFloat = 12
            let margin: CGFloat = 34.5
            let available = max(1, geometry.size.width - margin * 2)
            let columnCount = max(2, min(5, Int((available + spacing) / (180 + spacing))))
            let size = max(1, (available - spacing * CGFloat(columnCount - 1)) / CGFloat(columnCount))
            let columns = Array(repeating: GridItem(.fixed(size), spacing: spacing), count: columnCount)
            ScrollView {
                LazyVStack(spacing: 0) {
                    albumGrid(columns: columns, size: size, horizontalMargin: margin)
                    pagination
                }
                .padding(.top, 12)
            }
            .overlay { emptyOverlay }
        }
        .accessibilityIdentifier("library.albums.grid")
    }

    private func albumGrid(
        columns: [GridItem], size: CGFloat, horizontalMargin: CGFloat
    ) -> some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: AlbumGridMetrics.rowSpacing) {
            ForEach(items) { album in
                NavigationLink {
                    AlbumDetailView(album: album)
                } label: {
                    AlbumCard(item: album, size: size)
                }
                .buttonStyle(.plain)
                // 撮影テストが位置ではなく識別子でアルバムを開けるようにする。
                .accessibilityIdentifier("album.card.\(album.id)")
            }
        }
        .padding(.horizontal, horizontalMargin)
        .padding(.bottom, 16)
    }

    @ViewBuilder
    private var pagination: some View {
        // 絞り込み中に次ページを読み続けると一覧が飛ぶので、全件表示のときだけ継ぎ足す。
        if query.isEmpty, let activeFeed {
            LibraryFeedLoader(feed: activeFeed)
        } else if albums == nil, query.isEmpty {
            if let message = catalog.errorMessage {
                LoadErrorView(message: message) { await loadNext() }
            } else if !catalog.isComplete, catalog.needsManualContinuation {
                Button("さらに読み込む") { Task { await loadNext() } }
            } else if !catalog.isComplete {
                PaginationLoader(
                    revision: catalog.revision, isLoading: { catalog.isLoading }, load: { await loadNext() })
            }
        }
    }

    @ViewBuilder
    private var emptyOverlay: some View {
        if items.isEmpty, !query.isEmpty {
            ContentUnavailableView.search(text: query)
        } else if items.isEmpty, albums != nil || catalog.isComplete {
            ContentUnavailableView("アルバムがありません", systemImage: "square.stack")
        }
    }

    /// 一覧に出ているアルバムの全曲を対象にする（仕様 1.1 章）。
    private func play(shuffled: Bool) {
        let albums = items
        isPreparing = true
        Task {
            defer { isPreparing = false }
            let tracks = await library.tracks(forAll: albums)
            guard !tracks.isEmpty else { return }
            player.play(items: tracks, startingAt: 0, shuffled: shuffled)
        }
    }

    private func loadNext() async {
        guard let client = auth.client else { return }
        await catalog.loadNext { try await client.fetchAlbums(startIndex: $0) }
    }
}

private struct AlbumGridChildNavigationTitle: ViewModifier {
    let title: String
    let usesPadPresentation: Bool
    let isTabRoot: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isTabRoot {
            // 子画面の inline 指定を重ねると、タブ共通の大見出しまで小さく中央に寄ってしまう。
            content
        } else {
            content
                .navigationTitle(usesPadPresentation ? "" : title)
                .navigationBarTitleDisplayMode(usesPadPresentation ? .inline : .large)
        }
    }
}
