import SwiftUI
import UIKit

// MARK: - アルバム一覧

/// アルバムのグリッド。`albums` を渡せばその一覧を、渡さなければカタログ全体を無限スクロールで出す。
struct AlbumGridView: View {
    let title: String
    var albums: [MediaItem]?
    var feed: LibraryFeed?
    /// ジャンルから開くときは、その分類のアルバムをこの画面が取得する。
    var genreID: String?
    /// タブの入口だけ画面名を出し、ライブラリから開く一覧の配置は保つ。
    var isTabRoot = false

    @Environment(AuthStore.self) private var auth
    @Environment(AlbumCatalog.self) private var catalog
    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackEngine.self) private var player
    @State private var query = ""
    @State private var order: LibrarySort?
    /// 収録曲を集めている間は二重に押させない。アルバム数だけ問い合わせが走るので時間がかかる。
    @State private var preparingAction: TrackListActions.Action?
    private var isPreparing: Bool { preparingAction != nil }
    @State private var genreAlbums: [MediaItem]?
    @State private var genreError: String?
    @State private var search = ServerTrackSearch()
    @State private var searchError: String?
    @State private var searchAttempt = 0
    /// 既定以外の並びでサーバーから読んだ一覧。カタログはホームやジャンルと共有しているので、並べ替えで読み直さない。
    @State private var sortedPage = MediaPageCollection()
    @State private var loadedSort: ServerSortKey?

    private var activeFeed: LibraryFeed? { isTabRoot ? .recentlyAdded : feed }
    private var source: [MediaItem] {
        if serverSort != nil { return sortedPage.items }
        if let activeFeed { return library.page(for: activeFeed).items }
        if genreID != nil { return genreAlbums ?? [] }
        return albums ?? catalog.items
    }
    /// ライブラリ全体を出している。読み込み済みのページは一部でしかない。
    private var browsesCatalog: Bool { activeFeed == nil && albums == nil && genreID == nil }
    /// カタログと最近追加はライブラリ全体を一部だけ読んでいるので、絞り込みにサーバー検索を足す。
    /// 渡された一覧・ジャンル・再生履歴の枠は範囲が決まっていて、全体を引くと範囲外が混ざる。
    private var searchesServer: Bool {
        albums == nil && genreID == nil && (activeFeed == nil || activeFeed == .recentlyAdded)
    }
    private var showsRecentlyAdded: Bool { activeFeed == .recentlyAdded }
    private var effectiveOrder: LibrarySort { order ?? (showsRecentlyAdded ? .recentlyAdded : .title) }
    /// サーバーに並べてもらう順。読み込み済みの分だけを並べ替えると、続きにある項目が先頭に出てこない。
    /// 最初からその順で届く一覧と、範囲が決まっていて全件ある一覧では nil。
    private var serverSort: LibrarySort? {
        if browsesCatalog { return effectiveOrder == .title ? nil : effectiveOrder }
        return showsRecentlyAdded && effectiveOrder != .recentlyAdded ? effectiveOrder : nil
    }
    private var sortOptions: [LibrarySort] {
        showsRecentlyAdded ? [.recentlyAdded, .title, .artist, .year] : [.title, .artist, .year]
    }
    private var selectedOrder: Binding<LibrarySort> {
        Binding(get: { effectiveOrder }, set: { order = $0 })
    }
    private var items: [MediaItem] {
        let local = source.matching(query)
        let filtered = searchesServer ? search.merged(local, query: query) : local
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
        .modifier(AlbumGridChildNavigationTitle(title: title, isTabRoot: isTabRoot))
        .librarySearchable(
            text: $query,
            prompt: "検索",
            horizontalMargin: usesPadPresentation ? 34.5 : 20,
            isEnabled: !isTabRoot
        )
        .toolbar {
            if usesPadPresentation {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !isTabRoot {
                        Button {
                            play(shuffled: false)
                        } label: {
                            toolbarGlyph("play.fill", isPreparing: preparingAction == .play)
                        }
                        .disabled(items.isEmpty || isPreparing)
                        .accessibilityLabel("再生")
                        Button {
                            play(shuffled: true)
                        } label: {
                            toolbarGlyph("shuffle", isPreparing: preparingAction == .shuffle)
                        }
                        .disabled(items.isEmpty || isPreparing)
                        .accessibilityLabel("シャッフル")
                    }
                    Menu {
                        Picker("並べ替え", selection: selectedOrder) {
                            ForEach(sortOptions, id: \.self) { option in
                                Text(option.label).tag(option)
                            }
                        }
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease")
                            .foregroundStyle(Color.primary)
                    }
                    .accessibilityLabel("並べ替え")
                }
            } else {
                LibrarySortMenu(order: selectedOrder, options: sortOptions)
            }
        }
        .tabNavigationTitle(Text(title), isEnabled: isTabRoot)
        .task(id: genreID) { await loadGenre() }
        .task(id: ServerSortKey(sort: serverSort, generation: library.generation)) { await loadServerSort() }
        .serverSearch(
            query: searchesServer ? query : "", attempt: searchAttempt, result: $search, errorMessage: $searchError,
            onFailure: { message in
                // 手元の一致があると全面の失敗表示は出ないので、浮き表示で知らせる。
                if !source.matching(query).isEmpty { library.favoriteErrorMessage = message }
            },
            fetch: { try await library.searchAlbumsPage(query: $0, startIndex: $1) }
        )
    }

    /// 曲を集める間は iPhone のカプセルと同じく、押した側だけを回転表示に替える。
    /// 記号の幅を残したまま重ね、切り替えで隣のボタンが動かないようにする。
    private func toolbarGlyph(_ systemImage: String, isPreparing: Bool) -> some View {
        Image(systemName: systemImage)
            .foregroundStyle(Color.primary)
            .opacity(isPreparing ? 0 : 1)
            .overlay {
                if isPreparing { ProgressView().controlSize(.small) }
            }
    }

    private var phoneGrid: some View {
        GeometryReader { geometry in
            let metrics = AlbumGridMetrics(width: geometry.size.width)
            ScrollView {
                LazyVStack(spacing: 0) {
                    // 上端へ固定すると帯の地が画面名を覆うので、一覧と一緒に流す。
                    if !isTabRoot, !items.isEmpty {
                        albumActions
                    }
                    albumGrid(columns: metrics.gridItems, size: metrics.size, horizontalMargin: 20)
                    pagination
                }
                .padding(.top, 14)
            }
            .overlay { emptyOverlay }
        }
    }

    private var albumActions: some View {
        TrackListActions(
            play: { play(shuffled: false) },
            shuffle: { play(shuffled: true) },
            listInsets: nil,
            preparing: preparingAction
        )
        .padding(.horizontal, 20)
        .padding(.bottom, 16)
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
                NavigationLink(value: album.albumTarget) {
                    AlbumCard(item: album, size: size)
                }
                .buttonStyle(.plain)
                .contextMenu { AlbumContextMenuItems(album: album) }
                // 撮影テストが位置ではなく識別子でアルバムを開けるようにする。
                .accessibilityIdentifier("album.card.\(album.id)")
            }
        }
        .padding(.horizontal, horizontalMargin)
        .padding(.bottom, 16)
    }

    @ViewBuilder
    private var pagination: some View {
        // 一覧の続きは全件表示のときだけ継ぎ足す。絞り込み中はサーバー検索の続きを読む。
        if query.isEmpty, serverSort != nil {
            // 最初の 1 ページは並びを選んだ時点で読むので、末尾からは続きだけを読む。
            if sortedPage.hasLoaded {
                pager(
                    error: sortedPage.errorMessage, isComplete: sortedPage.isComplete,
                    isManual: sortedPage.needsManualContinuation, revision: sortedPage.revision,
                    isLoading: { sortedPage.isLoading }, load: loadNextSorted)
            }
        } else if query.isEmpty, let activeFeed {
            LibraryFeedLoader(feed: activeFeed)
        } else if browsesCatalog, query.isEmpty {
            pager(
                error: catalog.errorMessage, isComplete: catalog.isComplete,
                isManual: catalog.needsManualContinuation, revision: catalog.revision,
                isLoading: { catalog.isLoading }, load: loadNext)
        } else if searchesServer {
            ServerSearchPager(query: query, search: $search) {
                try await library.searchAlbumsPage(query: $0, startIndex: $1)
            }
        }
    }

    @ViewBuilder
    private func pager(
        error: String?, isComplete: Bool, isManual: Bool, revision: Int,
        isLoading: @escaping () -> Bool, load: @escaping () async -> Void
    ) -> some View {
        if let error {
            LoadErrorView(message: error, retry: load)
        } else if !isComplete, isManual {
            Button("さらに読み込む") { Task { await load() } }
        } else if !isComplete {
            PaginationLoader(revision: revision, isLoading: isLoading, load: load)
        }
    }

    @ViewBuilder
    private var emptyOverlay: some View {
        if genreID != nil, genreAlbums == nil {
            if let genreError {
                LoadErrorView(message: genreError) { await loadGenre() }
            } else {
                ProgressView()
            }
        } else if items.isEmpty, !query.isEmpty {
            if searchesServer, let searchError {
                // 取れなかったことを「該当なし」と伝えない。
                LoadErrorView(message: searchError) { searchAttempt += 1 }
            } else if searchesServer, search.isPending(query) {
                ProgressView()
            } else {
                ContentUnavailableView.search(text: query)
            }
        } else if items.isEmpty, serverSort != nil, !sortedPage.isComplete {
            if let message = sortedPage.errorMessage, !sortedPage.hasLoaded {
                LoadErrorView(message: message) { await loadNextSorted() }
            } else {
                ProgressView()
            }
        } else if items.isEmpty, serverSort != nil || albums != nil || genreID != nil || catalog.isComplete {
            ContentUnavailableView("アルバムがありません", systemImage: "square.stack")
        }
    }

    /// 一覧に出ているアルバムの全曲を対象にする（仕様 1.1 章）。
    private func play(shuffled: Bool) {
        let albums = items
        // 全体を出しているときは読み込み済みのページに限らず、サーバーの全曲を対象にする。
        let drawsFromServer = browsesCatalog && query.isEmpty
        let token = player.beginAsyncPlaybackRequest()
        preparingAction = shuffled ? .shuffle : .play
        Task {
            defer { preparingAction = nil }
            var tracks: [MediaItem] = []
            if drawsFromServer {
                do {
                    if shuffled {
                        tracks = try await library.fetchRandomTracks()
                    } else {
                        let all = try await library.fetchAllTracks(sortBy: "Album,ParentIndexNumber,IndexNumber")
                        tracks = all.grouped(inOrderOf: albums)
                    }
                } catch is CancellationError {
                    return
                } catch {
                    // 取得できなければ下で一覧に出ている分を使うが、一部だけになる理由は知らせる。
                    guard player.isCurrentPlaybackRequest(token) else { return }
                    library.favoriteErrorMessage = error.localizedDescription
                }
            }
            if tracks.isEmpty { tracks = await library.tracks(forAll: albums) }
            // 集める間に別の曲を選んだりログアウトしたりしたら、古い要求で上書きしない。
            guard !tracks.isEmpty, player.isCurrentPlaybackRequest(token) else { return }
            player.play(items: tracks, shuffled: shuffled)
        }
    }

    private func loadGenre() async {
        guard let genreID else { return }
        genreError = nil
        do {
            genreAlbums = try await library.fetchAlbums(genreID: genreID)
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            genreError = error.localizedDescription
        }
    }

    private func loadNext() async {
        guard let client = auth.client else { return }
        await catalog.loadNext { try await client.fetchAlbums(startIndex: $0) }
    }

    /// 詳細から戻ったときにも呼ばれるので、同じ並びを読み終えていれば続きまで残す。
    private func loadServerSort() async {
        guard let serverSort else { return }
        let key = ServerSortKey(sort: serverSort, generation: library.generation)
        guard loadedSort != key || !sortedPage.hasLoaded else { return }
        loadedSort = key
        // 取り消された前の要求が片付く前でも、読み込み中とみなされて止まらないようにする。
        sortedPage.reset()
        await loadNextSorted()
    }

    private func loadNextSorted() async {
        guard let sort = serverSort?.jellyfinSort, let client = auth.client else { return }
        await sortedPage.loadNext {
            try await client.fetchAlbums(startIndex: $0, sortBy: sort.sortBy, sortOrder: sort.sortOrder)
        }
    }
}

/// アカウントが替わったら、同じ並びでも読み直す。
private nonisolated struct ServerSortKey: Equatable {
    let sort: LibrarySort?
    let generation: Int
}

private struct AlbumGridChildNavigationTitle: ViewModifier {
    let title: String
    let isTabRoot: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isTabRoot {
            // 子画面の inline 指定を重ねると、タブ共通の大見出しまで小さく中央に寄ってしまう。
            content
        } else {
            content.libraryChildNavigationTitle(Text(title))
        }
    }
}

nonisolated extension [MediaItem] {
    /// 曲をアルバム一覧の並びへ寄せる。サーバーの作品名順は画面の並べ替えや照合順と一致せず、
    /// 同名の作品は曲が交互に混ざる。一覧にまだ無い作品の曲は、届いた順のまま後ろへ回す。
    fileprivate func grouped(inOrderOf albums: [MediaItem]) -> [MediaItem] {
        let positions = Dictionary(albums.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        // 同じ作品の中の収録順を崩さないよう、元の位置を第 2 の鍵にする。
        return enumerated().sorted { lhs, rhs in
            let left = lhs.element.albumId.flatMap { positions[$0] } ?? albums.count
            let right = rhs.element.albumId.flatMap { positions[$0] } ?? albums.count
            return (left, lhs.offset) < (right, rhs.offset)
        }.map(\.element)
    }
}
