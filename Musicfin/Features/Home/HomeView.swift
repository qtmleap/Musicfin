import SwiftUI

/// ホーム。Top Picks・最近再生したアルバムと曲・お気に入りの曲・アルバム探索を縦に並べる（`docs/ui-spec.md` 2 章）。
struct HomeView: View {
    let showAlbums: () -> Void
    @Environment(AuthStore.self) private var auth
    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackEngine.self) private var player
    @Environment(AlbumCatalog.self) private var catalog
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var showsAccount = false

    private var favorites: [MediaItem] { library.favoriteTracks.filter(\.isFavorite) }
    private var accountName: String? {
        if case .signedIn(let user) = auth.state, !user.isEmpty { return user }
        return nil
    }
    private var isEmpty: Bool {
        library.recentlyAdded.isEmpty && library.recentlyPlayedAlbums.isEmpty && library.frequentlyPlayed.isEmpty
            && library.recentlyPlayedTracks.isEmpty && favorites.isEmpty && catalog.items.isEmpty
    }
    private var topPicks: [HomeTopPick] {
        HomeTopPicksBuilder.picks(
            recentlyPlayed: library.recentlyPlayedAlbums, frequentlyPlayed: library.frequentlyPlayed,
            recentlyAdded: library.recentlyAdded)
    }
    /// iPad の広い窓は sidebar の下端にアカウントがあり、右上にも置くと入口が 2 つ並ぶ。
    /// iPhone の横向きも広い幅になるがタブの shell のままなので、端末の種類も併せて見る。
    private var hasSidebarAccount: Bool {
        UIDevice.current.userInterfaceIdiom == .pad && horizontalSizeClass == .regular
    }
    /// iPad は detail の本文左端を sidebar の板から 34.5 pt 離す（仕様 6 章）。
    /// ここを 20 pt のままにすると、同じ detail の一覧画面より本文だけ左に出てしまう。
    private var horizontalMargin: CGFloat {
        UIDevice.current.userInterfaceIdiom == .pad ? 34.5 : 20
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 32) {
                    let picks = topPicks
                    if !picks.isEmpty || !favorites.isEmpty {
                        HomeTopPicksSection(
                            picks: picks, hasFavorites: !favorites.isEmpty, horizontalMargin: horizontalMargin)
                    }
                    if !library.recentlyPlayedAlbums.isEmpty {
                        albumCarousel(
                            "Recently Played", items: library.recentlyPlayedAlbums,
                            size: 160)
                    }
                    if !library.recentlyPlayedTracks.isEmpty { trackCarousel(feed: .recentlyPlayedTracks) }
                    if !favorites.isEmpty { trackCarousel(feed: .favoriteTracks) }
                    if !catalog.items.isEmpty { exploreAlbums(width: geometry.size.width) }
                    if case .failed(let message) = library.homeState {
                        LoadErrorView(message: message) { await library.loadHome(force: true) }
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("home.error")
                    }
                    if let message = catalog.errorMessage {
                        LoadErrorView(message: message) { await loadAlbums(force: true) }
                    }
                }
                .padding(.top, 25)
                .padding(.bottom, 16)
            }
            .overlay { emptyState }
            .refreshable { await load(force: true) }
        }
        .background(AppBackdrop())
        .tint(.pink)
        .tabNavigationTitle(Text("ホーム"))
        .toolbar {
            if !hasSidebarAccount {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showsAccount = true
                    } label: {
                        AccountAvatar(name: accountName, size: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("アカウント")
                }
                .compatibleSharedBackgroundHidden()
            }
        }
        .sheet(isPresented: $showsAccount) { AccountView() }
        .task { await load() }
        .prefetchArtwork(
            library.recentlyAdded + library.recentlyPlayedAlbums + catalog.items, size: 200
        )
        .prefetchArtwork(favorites, size: 48)
    }

    private func albumCarousel(_ title: LocalizedStringResource, items: [MediaItem], size: CGFloat)
        -> some View
    {
        HomeCarouselSection(
            title: title, route: .albumFeed(.recentlyPlayedAlbums, title: String(localized: title)),
            horizontalMargin: horizontalMargin,
            content: {
                ForEach(items) { album in
                    NavigationLink(value: album.albumTarget) {
                        AlbumCard(item: album, size: size)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { AlbumContextMenuItems(album: album) }
                }
                LibraryFeedLoader(feed: .recentlyPlayedAlbums).frame(width: size)
            })
    }

    private func trackCarousel(feed: LibraryFeed) -> some View {
        let favorites = feed == .favoriteTracks ? favorites : library.recentlyPlayedTracks
        let title: LocalizedStringResource = feed == .favoriteTracks ? "お気に入りの曲" : "最近再生した曲"
        return
            HomeCarouselSection(
                title: title, route: .trackFeed(feed), horizontalMargin: horizontalMargin,
                content: {
                    ForEach(Array(stride(from: 0, to: favorites.count, by: 3)), id: \.self) { start in
                        VStack(spacing: 0) {
                            ForEach(start..<min(start + 3, favorites.count), id: \.self) { index in
                                let track = favorites[index]
                                // 操作をスワイプに隠さず、行末の「…」から出す（仕様 1.1 章）。
                                HStack(spacing: 0) {
                                    Button {
                                        player.play(items: favorites, startingAt: index)
                                    } label: {
                                        // 3 段組の行は仕様 2 章どおり画像 44 pt のまま（一覧の 48 pt とは別）。
                                        TrackRow(
                                            track: track, showsArtwork: true,
                                            isCurrent: player.currentItem?.id == track.id,
                                            isPlaying: player.isPlaying
                                        )
                                        // 文字拡大時は行を伸ばし、3 段の固定高で文字を押し潰さない。
                                        .frame(minHeight: 64)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("home.track.\(track.id)")

                                    RowMenu { TrackMenuItems(track: track) }
                                }
                                .contentShape(.contextMenuPreview, .rect(cornerRadius: 8))
                                .contextMenu {
                                    TrackMenuItems(
                                        track: track, onPlay: { player.play(items: favorites, startingAt: index) })
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(width: 280, alignment: .top)
                    }
                    LibraryFeedLoader(feed: feed).frame(width: 280)
                })
    }

    private func exploreAlbums(width: CGFloat) -> some View {
        let metrics = AlbumGridMetrics(width: width, horizontalMargin: horizontalMargin)
        return VStack(alignment: .leading, spacing: 12) {
            exploreHeader
            LazyVGrid(
                columns: metrics.gridItems, alignment: .leading, spacing: AlbumGridMetrics.rowSpacing
            ) {
                ForEach(catalog.items) { album in
                    NavigationLink(value: album.albumTarget) {
                        AlbumCard(item: album, size: metrics.size)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home.album.\(album.id)")
                    .contextMenu { AlbumContextMenuItems(album: album) }
                }
            }
            if !catalog.isComplete, catalog.errorMessage == nil, catalog.needsManualContinuation {
                Button("さらに読み込む") { Task { await loadNextAlbums() } }
            } else if !catalog.isComplete, catalog.errorMessage == nil {
                PaginationLoader(
                    revision: catalog.revision, isLoading: { catalog.isLoading }, load: { await loadNextAlbums() })
            }
        }
        .padding(.horizontal, horizontalMargin)
    }

    private var exploreHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) {
                exploreTitle
                Spacer(minLength: 16)
                exploreLink
            }
            VStack(alignment: .leading, spacing: 4) {
                exploreTitle
                exploreLink
            }
        }
    }

    private var exploreTitle: some View {
        Text("アルバムを探す")
            .font(.title2.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
    }

    private var exploreLink: some View {
        Button("すべて表示", action: showAlbums)
            .font(.subheadline)
            .frame(minHeight: 44)
            .accessibilityLabel("アルバムを探す、すべて表示")
    }

    @ViewBuilder
    private var emptyState: some View {
        if isEmpty {
            if library.homeState == .idle || library.homeState == .loading
                || catalog.isLoading || (catalog.errorMessage == nil && !catalog.isComplete)
            {
                ProgressView()
            } else if library.homeState == .loaded, catalog.isComplete {
                ContentUnavailableView(
                    "音楽がまだありません",
                    systemImage: "music.note",
                    description: Text("Jellyfin サーバーに音楽を追加すると、ここに表示されます。")
                )
            }
        }
    }

    private func load(force: Bool = false) async {
        async let home: Void = library.loadHome(force: force)
        async let albums: Void = loadAlbums(force: force)
        _ = await (home, albums)
    }

    private func loadNextAlbums() async {
        guard let client = auth.client else { return }
        await catalog.loadNext { try await client.fetchAlbums(startIndex: $0) }
    }

    private func loadAlbums(force: Bool = false) async {
        guard let client = auth.client else { return }
        if force {
            await catalog.refresh { try await client.fetchAlbums(startIndex: $0) }
        } else if catalog.items.isEmpty || catalog.errorMessage != nil {
            await catalog.loadNext { try await client.fetchAlbums(startIndex: $0) }
        }
    }
}

/// 見出しから全件へ進める横スクロールの区分。見出しの行き先も値で積み、
/// 全件の一覧からアルバムへ進んだ後も一覧へ戻れるようにする。
private struct HomeCarouselSection<Content: View>: View {
    let title: LocalizedStringResource
    let route: LibraryRoute
    let horizontalMargin: CGFloat
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: route) {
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

#Preview {
    NavigationStack { HomeView {} }
        .environment(AuthStore())
        .environment(LibraryStore())
        .environment(PlaybackEngine())
        .environment(PlaybackSettings())
        .environment(AlbumCatalog())
}
