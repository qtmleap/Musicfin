import SwiftUI

enum LibraryRoute: Hashable {
    case albums, artists, playlists, songs, favorites, genres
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
    @State private var showsAccount = false
    /// グリッドの遷移は `NavigationLink` ではなくここに入れる。`List` の行に `NavigationLink` を置くと、
    /// カードごとではなく行全体の入口とみなされて右端に「›」が描かれてしまう。
    @State private var selectedAlbum: MediaItem?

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
        .navigationDestination(for: LibraryRoute.self) { route in
            switch route {
            case .albums: AlbumGridView(title: String(localized: "アルバム"))
            case .artists: LibraryCollectionView(kind: .artists)
            case .playlists: LibraryCollectionView(kind: .playlists)
            case .songs: SongsView()
            case .favorites: FavoriteTracksView()
            case .genres: GenreListView()
            }
        }
        .navigationDestination(item: $selectedAlbum) { AlbumDetailView(album: $0) }
        .task { await library.loadHome() }
    }

    /// 見出しとカテゴリの間に、最後に再生したアルバムを 1 件だけ中央に置く（仕様 1.1 章）。
    /// 履歴が無いときは `library.lastPlayedAlbum` が nil になり、領域ごと出さない。
    private func lastPlayedCard(_ album: MediaItem) -> some View {
        Button {
            selectedAlbum = album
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
                            selectedAlbum = album
                        } label: {
                            AlbumCard(item: album, size: metrics.size)
                        }
                        .buttonStyle(.plain)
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
