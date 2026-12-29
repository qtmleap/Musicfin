import SwiftUI

enum LibraryRoute: Hashable {
    case albums, artists, playlists, songs, favorites, genres, downloaded
    /// 横スクロールの見出しから開く全件。題名は見出しと揃えるので呼び出し側が渡す。
    case albumFeed(LibraryFeed, title: String)
    case trackFeed(LibraryFeed)
    case genre(name: String, id: String?)
    /// ダウンロード済みから開くアルバム／プレイリスト。同じ項目でも、端末の保存分だけを見せる。
    case downloadedContainer(MediaItem)
}

/// `LibraryRoute` の行き先。ホームや検索からも同じ一覧を積むので、画面ごとではなく共通の登録から引く。
struct LibraryRouteView: View {
    let route: LibraryRoute

    var body: some View {
        switch route {
        case .albums: AlbumGridView(title: String(localized: "アルバム"))
        case .artists: LibraryCollectionView(kind: .artists)
        case .playlists: LibraryCollectionView(kind: .playlists)
        case .songs: SongsView()
        case .favorites: FavoriteTracksView()
        case .genres: GenreListView()
        case .downloaded: DownloadedLibraryView()
        case .albumFeed(let feed, let title): AlbumGridView(title: title, feed: feed)
        case .trackFeed(let feed): FavoriteTracksView(feed: feed)
        case .genre(let name, let id): GenreAlbumsView(genre: GenreEntry(name: name, genreID: id))
        case .downloadedContainer(let item): AlbumDetailView(album: item, downloadedOnly: true).id(item.id)
        }
    }
}

/// 項目の詳細へ値で進むリンク。種別ごとの行き先を一覧の側で書き分けると、
/// プレイリストをアルバムとして積む取り違えが起きるので、ここで一度だけ決める。
struct MediaItemLink<Label: View>: View {
    let item: MediaItem
    @ViewBuilder var label: Label

    var body: some View {
        switch item.type {
        case .musicArtist:
            NavigationLink(value: AppNavigationTarget.artist(id: item.id, name: item.name)) { label }
        case .playlist:
            NavigationLink(value: item) { label }
        default:
            NavigationLink(value: item.albumTarget) { label }
        }
    }
}

nonisolated extension MediaItem {
    /// アルバムとして開く行き先。参加者を並べた名前より、カードに出ているアルバムアーティストを優先する。
    var albumTarget: AppNavigationTarget {
        .album(id: id, name: name, artist: albumArtist ?? displayArtist)
    }
}

/// 並べ替えメニュー。Apple Music と同じく右上に置き、現在の並びに印を付ける。
struct LibrarySortMenu: ToolbarContent {
    @Binding var order: LibrarySort
    let options: [LibrarySort]

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Picker("並べ替え", selection: $order) {
                    ForEach(options, id: \.self) { option in
                        Text(option.label).tag(option)
                    }
                }
            } label: {
                // ツールバーの記号はアクセント色にしない（仕様 1.1 章）。
                // 階層スタイルの `.primary` は地の色（ここでは tint）を継いでしまうので、
                // ラベル色そのものを指す `Color.primary` を渡す。
                Image(systemName: "line.3.horizontal.decrease")
                    .foregroundStyle(Color.primary)
            }
            .accessibilityLabel("並べ替え")
        }
    }
}

/// ライブラリの入口。Apple Music と同じく種類のメニューを縦に並べ、その下に最近追加したアルバムを見せる。
struct LibraryView: View {
    @Environment(AuthStore.self) private var auth
    @Environment(LibraryStore.self) private var library
    /// カードの遷移は `NavigationLink` ではなくこれで経路へ積む。`List` の行に `NavigationLink` を置くと、
    /// カードごとではなく行全体の入口とみなされて右端に「›」が描かれてしまう。
    @Environment(\.appNavigate) private var appNavigate
    @State private var showsAccount = false

    private var accountName: String? {
        if case .signedIn(let user) = auth.state, !user.isEmpty { return user }
        return nil
    }

    private let menu: [(route: LibraryRoute, title: LocalizedStringResource, icon: String)] = [
        (.playlists, "プレイリスト", "music.note.list"),
        (.artists, "アーティスト", "music.mic"),
        (.albums, "アルバム", "square.stack"),
        (.songs, "曲", "music.note"),
        (.favorites, "お気に入りの曲", "star"),
        (.genres, "ジャンル", "guitars"),
        (.downloaded, "ダウンロード済み", "arrow.down.circle"),
    ]

    var body: some View {
        GeometryReader { geometry in
            List {
                if let album = library.lastPlayedAlbum { lastPlayedCard(album) }

                ForEach(menu, id: \.route) { entry in
                    NavigationLink(value: entry.route) {
                        // アイコン 24 pt ＋ 間隔 17 pt で、文字の左端が Apple 実機と同じ 61 pt になる。
                        HStack(spacing: 17) {
                            MenuIcon(systemImage: entry.icon)
                            Text(entry.title).font(.body)
                        }
                        // 行の高さは Apple 実機の 52 pt に合わせる（縦余白は行側で 0 にする）。
                        .frame(minHeight: 52)
                    }
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                    .accessibilityIdentifier("library.\(entry.route)")
                }

                if !library.recentlyAdded.isEmpty {
                    recentlyAdded(width: geometry.size.width)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .refreshable { await library.loadHome(force: true) }
        }
        .background(AppBackdrop())
        .prefetchArtwork(library.recentlyAdded, size: 200)
        .tabNavigationTitle(Text("ライブラリ"))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showsAccount = true
                } label: {
                    AccountAvatar(name: accountName, size: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("アカウント")
                .accessibilityIdentifier("library.account")
            }
            .compatibleSharedBackgroundHidden()
        }
        .sheet(isPresented: $showsAccount) { AccountView() }
        .task { await library.loadHome() }
    }

    /// 見出しとカテゴリの間に、最後に再生したアルバムを 1 件だけ中央に置く（仕様 1.1 章）。
    /// 履歴が無いときは `library.lastPlayedAlbum` が nil になり、領域ごと出さない。
    private func lastPlayedCard(_ album: MediaItem) -> some View {
        Button {
            appNavigate(album.albumTarget)
        } label: {
            VStack(spacing: 8) {
                ArtworkView(item: album, size: 110, cornerRadius: 8)
                // 画像と同じ幅に収め、はみ出す作品名は末尾を省略する。
                Text(album.displayName)
                    .font(.footnote)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: 110)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 20, trailing: 20))
        .listRowSeparator(.hidden)
    }

    /// メニューの下に最近追加を並べ、ライブラリ直下からもアルバムへ入れるようにする。
    private func recentlyAdded(width: CGFloat) -> some View {
        let metrics = AlbumGridMetrics(width: width)
        // plain List のセクション見出しは固定されるため、通常の行として本文と一緒に流す。
        return Group {
            Text("最近追加した項目")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
                .foregroundStyle(Color.primary)
                .textCase(nil)
                // 見出し自体の行間があるため、最後のカテゴリとの余白を行側で広げない。
                .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 5, trailing: 20))
                .listRowSeparator(.hidden)
            // List が巨大な一行の高さを推測すると末尾が先に現れるため、段ごとに行を分ける。
            ForEach(Array(stride(from: 0, to: library.recentlyAdded.count, by: metrics.columns)), id: \.self) { start in
                LazyVGrid(columns: metrics.gridItems, alignment: .leading, spacing: 0) {
                    ForEach(
                        Array(library.recentlyAdded[start..<min(start + metrics.columns, library.recentlyAdded.count)])
                    ) { album in
                        Button {
                            appNavigate(album.albumTarget)
                        } label: {
                            AlbumCard(item: album, size: metrics.size)
                        }
                        .buttonStyle(.plain)
                        .contextMenu { AlbumContextMenuItems(album: album) }
                        .accessibilityIdentifier("library.recent.\(album.id)")
                    }
                }
                .listRowInsets(
                    EdgeInsets(
                        top: start == 0 ? 8 : AlbumGridMetrics.rowSpacing,
                        leading: 20,
                        bottom: start + metrics.columns >= library.recentlyAdded.count ? 8 : 0,
                        trailing: 20
                    )
                )
                .listRowSeparator(.hidden)
            }
            LibraryFeedLoader(feed: .recentlyAdded)
                .listRowSeparator(.hidden)
        }
    }
}

#Preview {
    NavigationStack {
        LibraryView()
    }
    .environment(AuthStore())
    .environment(LibraryStore())
    .environment(PlaybackEngine())
    .environment(AlbumCatalog())
}
