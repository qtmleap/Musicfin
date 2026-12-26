import SwiftUI

/// 新着。注目の新着作品・最近追加した曲・最近追加したアルバムを縦に並べる。
struct NewView: View {
    @Environment(AuthStore.self) private var auth
    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackEngine.self) private var player
    @Environment(AlbumCatalog.self) private var catalog
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var showsAccount = false
    @State private var recentSongs: [MediaItem] = []
    /// 曲を取った接続先。アカウントが替わったら前の曲を残さない。
    @State private var songsClient: JellyfinClient?
    @State private var songsError: String?

    private static let featuredCount = 6
    private static let songLimit = 18
    private static let songColumnWidth: CGFloat = 280

    private var albums: [MediaItem] { library.recentlyAdded }
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    /// iPad の detail だけ本文を 34.5 pt 離す（仕様 6 章）。
    private var horizontalMargin: CGFloat { isPad ? 34.5 : 20 }
    /// iPad の広い窓は sidebar の下端にアカウントがある。
    private var hasSidebarAccount: Bool { isPad && horizontalSizeClass == .regular }
    private var accountName: String? {
        if case .signedIn(let user) = auth.state, !user.isEmpty { return user }
        return nil
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 32) {
                    if !albums.isEmpty {
                        featured(cardWidth: isPad ? 360 : max(1, min(340, geometry.size.width - 40)))
                    }
                    if !recentSongs.isEmpty {
                        songSection
                    } else if let songsError {
                        LoadErrorView(message: songsError) { await loadSongs() }
                    }
                    if !albums.isEmpty {
                        albumSection(width: geometry.size.width)
                    }
                    LibraryFeedLoader(feed: .recentlyAdded)
                }
                .padding(.top, 14)
                .padding(.bottom, 16)
            }
            .overlay { emptyState }
            .refreshable { await load(force: true) }
        }
        .background(AppBackdrop())
        .tint(.pink)
        .tabNavigationTitle(Text("新着"))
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
        .task(id: auth.client) { await load() }
        .prefetchArtwork(albums, size: 200)
        .prefetchArtwork(recentSongs, size: 48)
    }

    // MARK: - 注目の新着

    private func featured(cardWidth: CGFloat) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(albums.prefix(Self.featuredCount)) { album in
                    FeaturedReleaseCard(album: album, width: cardWidth)
                }
            }
            .padding(.horizontal, horizontalMargin)
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.hidden)
    }

    // MARK: - 最近追加した曲

    private var songSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("最近追加した曲")
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(Array(stride(from: 0, to: recentSongs.count, by: 3)), id: \.self) { start in
                        VStack(spacing: 0) {
                            ForEach(start..<min(start + 3, recentSongs.count), id: \.self) { index in
                                songRow(recentSongs[index], at: index)
                            }
                        }
                        .frame(width: Self.songColumnWidth, alignment: .top)
                    }
                }
                .padding(.horizontal, horizontalMargin)
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .scrollIndicators(.hidden)
        }
    }

    private func songRow(_ track: MediaItem, at index: Int) -> some View {
        HStack(spacing: 0) {
            Button {
                player.play(items: recentSongs, startingAt: index)
            } label: {
                TrackRow(
                    track: track, showsArtwork: true, artworkSize: 48,
                    isCurrent: player.currentItem?.id == track.id, isPlaying: player.isPlaying
                )
                .frame(minHeight: 64)
            }
            .buttonStyle(.plain)

            RowMenu { TrackMenuItems(track: track) }
        }
        .contentShape(.contextMenuPreview, .rect(cornerRadius: 8))
        .contextMenu {
            TrackMenuItems(track: track, onPlay: { player.play(items: recentSongs, startingAt: index) })
        }
    }

    // MARK: - 最近追加したアルバム

    private func albumSection(width: CGFloat) -> some View {
        let metrics = AlbumGridMetrics(width: width, horizontalMargin: horizontalMargin)
        return VStack(alignment: .leading, spacing: 12) {
            heading("最近追加したアルバム")
            LazyVGrid(columns: metrics.gridItems, alignment: .leading, spacing: AlbumGridMetrics.rowSpacing) {
                ForEach(albums) { album in
                    NavigationLink(
                        value: AppNavigationTarget.album(
                            id: album.id, name: album.name, artist: album.displayArtist)
                    ) {
                        AlbumCard(item: album, size: metrics.size)
                    }
                    .buttonStyle(.plain)
                    // 撮影テストが位置ではなく識別子でアルバムを開けるようにする。
                    .accessibilityIdentifier("album.card.\(album.id)")
                    .contextMenu { AlbumContextMenuItems(album: album) }
                }
            }
            .padding(.horizontal, horizontalMargin)
        }
    }

    private func heading(_ title: LocalizedStringResource) -> some View {
        Text(title)
            .font(.title2.weight(.semibold))
            .padding(.horizontal, horizontalMargin)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private var emptyState: some View {
        if albums.isEmpty, recentSongs.isEmpty, songsError == nil {
            let page = library.page(for: .recentlyAdded)
            if page.hasLoaded {
                ContentUnavailableView(
                    "音楽がまだありません",
                    systemImage: "music.note",
                    description: Text("Jellyfin サーバーに音楽を追加すると、ここに表示されます。")
                )
            } else if page.errorMessage == nil {
                ProgressView()
            }
        }
    }

    // MARK: - 取得

    private func load(force: Bool = false) async {
        // 取得済みの一覧に `loadFeed` を重ねると次のページを読むので、初回と引き下げ更新に限る。
        if force || !library.page(for: .recentlyAdded).hasLoaded {
            async let albums: Void = library.loadFeed(.recentlyAdded, force: force)
            async let songs: Void = loadSongs()
            _ = await (albums, songs)
        } else {
            await loadSongs()
        }
    }

    private func loadSongs() async {
        let client = auth.client
        if songsClient != client {
            songsClient = client
            recentSongs = []
        }
        songsError = nil
        guard let client, let userID = client.userID else { return }
        let query: [String: String?] = [
            "userId": userID,
            "includeItemTypes": "Audio",
            "recursive": "true",
            "fields": "PrimaryImageAspectRatio,ParentId,Genres,ChildCount",
            "enableUserData": "true",
            "sortBy": "DateCreated",
            "sortOrder": "Descending",
            "limit": String(Self.songLimit),
        ]
        do {
            // この起動で切り替えたお気に入りと突き合わせ、アカウントが替わった後の応答は捨てる。
            recentSongs = try await library.fetchForCurrentAccount { _ in
                let result: QueryResult<MediaItem> = try await client.get("/Items", query: query)
                return result.items
            }
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            songsError = error.localizedDescription
        }
    }
}

/// 注目の新着の 1 枚。作品の色を地にして、文字の下に大きな画像を置く。
private struct FeaturedReleaseCard: View {
    let album: MediaItem
    let width: CGFloat

    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackEngine.self) private var player

    private static let inset: CGFloat = 16
    private static let cornerRadius: CGFloat = 16

    private var artworkSize: CGFloat { max(1, width - Self.inset * 2) }
    private var artist: String? { album.displayArtist ?? album.albumArtist }
    /// 並びは追加順で発売順ではないので、「新着リリース」とは呼ばない。
    private var eyebrow: String {
        // 年は整数のまま補間すると桁区切りが付くので、文字列にしてから渡す。
        [String(localized: "最近追加"), album.productionYear.map { String(localized: "\(String($0))年") }]
            .compactMap(\.self)
            .joined(separator: " · ")
    }

    var body: some View {
        NavigationLink(
            value: AppNavigationTarget.album(id: album.id, name: album.name, artist: album.displayArtist)
        ) {
            card
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("new.featured.\(album.id)")
        .contentShape(.contextMenuPreview, .rect(cornerRadius: Self.cornerRadius))
        .contextMenu { AlbumContextMenuItems(album: album) }
        // リンクの中へ入れるとタップが詳細への遷移と競合するので、兄弟として画像の角に重ねる。
        .overlay(alignment: .bottomTrailing) { playButton }
    }

    private var card: some View {
        ArtworkBackdrop(item: album, band: .detail, artworkSize: artworkSize) { palette in
            VStack(alignment: .leading, spacing: 0) {
                caption(palette)
                    .padding([.horizontal, .top], Self.inset)
                    .padding(.bottom, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background { textScrim(palette) }
                ArtworkView(item: album, size: artworkSize, cornerRadius: 10)
                    .padding([.horizontal, .bottom], Self.inset)
            }
            .frame(width: width, alignment: .leading)
        }
        .clipShape(.rect(cornerRadius: Self.cornerRadius, style: .continuous))
        .contentShape(.rect)
    }

    private func caption(_ palette: ArtworkPalette) -> some View {
        let secondary = palette.foreground.opacity(TintedCardScrim.secondaryOpacity)
        return VStack(alignment: .leading, spacing: 2) {
            Text(eyebrow)
                .font(.caption.weight(.semibold))
                .foregroundStyle(secondary)
                .lineLimit(1)
            // 画像の上端を隣のカードと揃える空きは、作品名とアーティストの間ではなく下へ送る。
            ZStack(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(" ").font(.title3.bold()).lineLimit(2, reservesSpace: true)
                    Text(" ").font(.subheadline)
                }
                .hidden()
                VStack(alignment: .leading, spacing: 2) {
                    Text(album.displayName)
                        .font(.title3.bold())
                        .foregroundStyle(palette.foreground)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                    if let artist {
                        Text(artist)
                            .font(.subheadline)
                            .foregroundStyle(secondary)
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    /// 文字の下は一様に沈め、溶け際は下へはみ出させる。後から描く画像が中央を覆い、左右の余白だけに残る。
    private func textScrim(_ palette: ArtworkPalette) -> some View {
        let color = TintedCardScrim.color(for: palette)
        return VStack(spacing: 0) {
            color
            LinearGradient(colors: [color, .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: TintedCardScrim.fadeHeight)
        }
        .padding(.bottom, -TintedCardScrim.fadeHeight)
    }

    private var playButton: some View {
        Button {
            player.playContents(of: album, from: library)
        } label: {
            Image(systemName: "play.fill")
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.primary)
                .frame(width: 44, height: 44)
                .background(.ultraThinMaterial, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .padding(Self.inset + 10)
        .accessibilityLabel("再生")
    }
}
