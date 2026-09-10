import SwiftUI

/// アルバムグリッドの列数と 1 枚あたりの幅。端末名ではなく利用可能幅で決める。
/// 基準は 2 列(画像幅 = (表示幅 − 44) / 2)。180pt の列が 3 つ入る幅からは
/// 180〜220pt を目安に列を増やし、極端に狭いウインドウでは 1 列に落とす。
func albumGridMetrics(for width: CGFloat) -> (count: Int, itemWidth: CGFloat) {
    let spacing: CGFloat = 12
    let usable = width - 32  // 左右余白 16pt ずつ
    let count: Int =
        if usable < 320 {
            1
        } else if usable >= 180 * 3 + spacing * 2 {
            Int((usable + spacing) / (180 + spacing))
        } else {
            2
        }
    let itemWidth = (usable - spacing * CGFloat(count - 1)) / CGFloat(count)
    return (count, itemWidth)
}

/// ライブラリ。5 つの分類から各一覧へ潜る入れ子構成。
struct LibraryView: View {
    var body: some View {
        List {
            NavigationLink {
                AlbumsListView()
            } label: {
                categoryLabel("アルバム", systemImage: "square.stack")
            }
            NavigationLink {
                ArtistsListView()
            } label: {
                categoryLabel("アーティスト", systemImage: "music.microphone")
            }
            NavigationLink {
                PlaylistsListView()
            } label: {
                categoryLabel("プレイリスト", systemImage: "music.note.list")
            }
            NavigationLink {
                FavoriteTracksListView()
            } label: {
                categoryLabel("お気に入りの曲", systemImage: "star")
            }
            NavigationLink {
                GenresListView()
            } label: {
                categoryLabel("ジャンル", systemImage: "guitars")
            }
        }
        .listStyle(.plain)
        .navigationTitle("ライブラリ")
        .navigationDestination(for: MediaItem.self) { item in
            if item.type == .musicArtist {
                ArtistDetailView(artist: item)
            } else {
                AlbumDetailView(album: item)
            }
        }
    }

    private func categoryLabel(_ title: String, systemImage: String) -> some View {
        Label {
            Text(title).font(.title3)
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(Color.accentColor)
        }
        .padding(.vertical, 6)
    }
}

// MARK: - アルバム

/// 全アルバムのグリッド。末尾に近づいたら次のページを読み足す。
struct AlbumsListView: View {
    @Environment(LibraryStore.self) private var library
    @State private var contentWidth: CGFloat = 0

    var body: some View {
        ScrollView {
            if contentWidth > 0 {
                let metrics = albumGridMetrics(for: contentWidth)
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: metrics.count),
                    spacing: 20
                ) {
                    ForEach(library.albums) { album in
                        NavigationLink(value: album) {
                            AlbumCard(item: album, size: metrics.itemWidth)
                        }
                        .buttonStyle(.plain)
                        .task { await library.loadMoreAlbumsIfNeeded(currentItem: album) }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                // 追加ページの取得中であることを末尾で示す。
                if case .loading = library.albumsState, !library.albums.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            contentWidth = $0
        }
        .navigationTitle("アルバム")
        .overlay { stateOverlay }
        .task { await library.loadAlbums() }
    }

    @ViewBuilder
    private var stateOverlay: some View {
        if library.albums.isEmpty {
            switch library.albumsState {
            case .idle, .loading:
                ProgressView()
            case .failed(let message):
                ContentUnavailableView {
                    Label("読み込めませんでした", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("再試行") { Task { await library.loadAlbums(force: true) } }
                }
            case .loaded:
                ContentUnavailableView("アルバムがありません", systemImage: "square.stack")
            }
        }
    }
}

// MARK: - アーティスト

struct ArtistsListView: View {
    @Environment(LibraryStore.self) private var library
    @State private var isLoading = true

    var body: some View {
        List(library.artists) { artist in
            NavigationLink(value: artist) {
                ArtistRow(artist: artist)
            }
        }
        .listStyle(.plain)
        .navigationTitle("アーティスト")
        .overlay {
            if isLoading, library.artists.isEmpty {
                ProgressView()
            } else if library.artists.isEmpty {
                ContentUnavailableView("アーティストがいません", systemImage: "music.microphone")
            }
        }
        .task {
            await library.loadArtists()
            isLoading = false
        }
    }
}

// MARK: - プレイリスト

struct PlaylistsListView: View {
    @Environment(LibraryStore.self) private var library
    @State private var isLoading = true

    var body: some View {
        List(library.playlists) { playlist in
            NavigationLink(value: playlist) {
                HStack(spacing: 12) {
                    ArtworkView(item: playlist, size: 52, cornerRadius: 6)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(playlist.displayName).lineLimit(1)
                        if let count = playlist.childCount {
                            Text("\(count)曲")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("プレイリスト")
        .overlay {
            if isLoading, library.playlists.isEmpty {
                ProgressView()
            } else if library.playlists.isEmpty {
                ContentUnavailableView("プレイリストがありません", systemImage: "music.note.list")
            }
        }
        .task {
            await library.loadPlaylists()
            isLoading = false
        }
    }
}

// MARK: - お気に入りの曲

struct FavoriteTracksListView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackEngine.self) private var player

    var body: some View {
        List {
            ForEach(Array(library.favoriteTracks.enumerated()), id: \.element.id) { index, track in
                Button {
                    player.play(items: library.favoriteTracks, startingAt: index)
                } label: {
                    TrackRow(track: track, showsArtwork: true, isPlaying: player.currentItem?.id == track.id)
                }
                .buttonStyle(.plain)
            }
        }
        .listStyle(.plain)
        .navigationTitle("お気に入りの曲")
        .overlay {
            if library.favoriteTracks.isEmpty {
                if case .loading = library.homeState {
                    ProgressView()
                } else {
                    ContentUnavailableView(
                        "お気に入りがありません",
                        systemImage: "star",
                        description: Text("曲をお気に入りに追加するとここに表示されます。")
                    )
                }
            }
        }
        .task { await library.loadHome() }
    }
}

// MARK: - ジャンル

/// ジャンル一覧。取得途中の分類を全件として見せないため、
/// 全アルバムのページを読み切ってから `genres` を集約する。
struct GenresListView: View {
    @Environment(LibraryStore.self) private var library
    @State private var isFullyLoaded = false

    private var genres: [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for album in library.albums {
            for genre in album.genres ?? [] {
                counts[genre, default: 0] += 1
            }
        }
        return counts.keys.sorted().map { ($0, counts[$0]!) }
    }

    var body: some View {
        List {
            if isFullyLoaded {
                ForEach(genres, id: \.name) { genre in
                    NavigationLink {
                        GenreAlbumsView(genre: genre.name)
                    } label: {
                        HStack {
                            Text(genre.name)
                            Spacer()
                            Text("\(genre.count)")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("ジャンル")
        .overlay { stateOverlay }
        .task { await loadAllPages() }
    }

    @ViewBuilder
    private var stateOverlay: some View {
        if !isFullyLoaded {
            if case .failed(let message) = library.albumsState {
                ContentUnavailableView {
                    Label("読み込めませんでした", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("再試行") { Task { await loadAllPages() } }
                }
            } else {
                ProgressView("すべてのアルバムを確認中…")
            }
        } else if genres.isEmpty {
            ContentUnavailableView("ジャンル情報がありません", systemImage: "guitars")
        }
    }

    /// 末尾のアイテムを踏み続けて全ページを読み切る。件数が増えなくなったら完了。
    private func loadAllPages() async {
        await library.loadAlbums()
        while true {
            if case .loading = library.albumsState {
                // 他画面のページ取得と重なったときは、その完了を待ってから続ける。
                try? await Task.sleep(for: .milliseconds(150))
                continue
            }
            guard case .loaded = library.albumsState else { return }
            guard let last = library.albums.last else {
                isFullyLoaded = true
                return
            }
            let before = library.albums.count
            await library.loadMoreAlbumsIfNeeded(currentItem: last)
            if library.albums.count == before {
                isFullyLoaded = true
                return
            }
        }
    }
}

/// 特定ジャンルのアルバム。集約済みの全アルバムから絞り込むだけで済む。
struct GenreAlbumsView: View {
    let genre: String

    @Environment(LibraryStore.self) private var library
    @State private var contentWidth: CGFloat = 0

    private var albums: [MediaItem] {
        library.albums.filter { $0.genres?.contains(genre) == true }
    }

    var body: some View {
        ScrollView {
            if contentWidth > 0 {
                let metrics = albumGridMetrics(for: contentWidth)
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: metrics.count),
                    spacing: 20
                ) {
                    ForEach(albums) { album in
                        NavigationLink(value: album) {
                            AlbumCard(item: album, size: metrics.itemWidth)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            contentWidth = $0
        }
        .navigationTitle(genre)
        .navigationBarTitleDisplayMode(.inline)
    }
}
