import SwiftUI

/// ホーム。最近追加・よく聴く・お気に入り・アルバム探索の 4 セクションを縦に並べる。
struct HomeView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackEngine.self) private var player

    /// グリッドの列数は端末名ではなく実際の表示幅から決める。
    @State private var contentWidth: CGFloat = 0

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                // 空のセクションは見出しごと省く。
                if !library.recentlyAdded.isEmpty {
                    CarouselSection(title: "最近追加したアルバム") {
                        albumCards(library.recentlyAdded, size: 180)
                    }
                }
                if !library.frequentlyPlayed.isEmpty {
                    CarouselSection(title: "よく聴くアルバム") {
                        albumCards(library.frequentlyPlayed, size: 160)
                    }
                }
                if !library.favoriteTracks.isEmpty {
                    favoriteSection
                }
                if !library.albums.isEmpty, contentWidth > 0 {
                    browseSection
                }
            }
            .padding(.vertical, 12)
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            contentWidth = $0
        }
        .navigationTitle("ホーム")
        .overlay { stateOverlay }
        .refreshable {
            await library.loadHome(force: true)
        }
        .task {
            // ホームの 3 セクションと「アルバムを探す」は互いに独立なので同時に取る。
            async let home: Void = library.loadHome()
            async let albums: Void = library.loadAlbums()
            _ = await (home, albums)
        }
        .navigationDestination(for: MediaItem.self) { item in
            if item.type == .musicArtist {
                ArtistDetailView(artist: item)
            } else {
                AlbumDetailView(album: item)
            }
        }
    }

    // MARK: - カルーセル

    private func albumCards(_ items: [MediaItem], size: CGFloat) -> some View {
        ForEach(items) { item in
            NavigationLink(value: item) {
                AlbumCard(item: item, size: size)
            }
            .buttonStyle(.plain)
        }
    }

    /// お気に入りの曲。3 段組の横スクロールで、1 カラム 280pt に行を詰める。
    private var favoriteSection: some View {
        CarouselSection(title: "お気に入りの曲") {
            LazyHGrid(rows: Array(repeating: GridItem(.fixed(64), spacing: 0), count: 3), spacing: 12) {
                ForEach(Array(library.favoriteTracks.enumerated()), id: \.element.id) { index, track in
                    Button {
                        player.play(items: library.favoriteTracks, startingAt: index)
                    } label: {
                        TrackRow(track: track, showsArtwork: true, isPlaying: player.currentItem?.id == track.id)
                            .frame(width: 280)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - アルバムを探す

    /// 先頭 6 件だけを見せて、続きはライブラリのアルバム一覧へ誘導する。
    private var browseSection: some View {
        let metrics = albumGridMetrics(for: contentWidth)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("アルバムを探す")
                    .font(.title2.bold())
                Spacer()
                NavigationLink {
                    AlbumsListView()
                } label: {
                    Text("すべて表示").font(.subheadline)
                }
            }
            .padding(.horizontal)

            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: metrics.count),
                spacing: 16
            ) {
                ForEach(library.albums.prefix(6)) { album in
                    NavigationLink(value: album) {
                        AlbumCard(item: album, size: metrics.itemWidth)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    // MARK: - 状態表示

    private var isEmptyOverall: Bool {
        library.recentlyAdded.isEmpty && library.frequentlyPlayed.isEmpty
            && library.favoriteTracks.isEmpty && library.albums.isEmpty
    }

    @ViewBuilder
    private var stateOverlay: some View {
        if isEmptyOverall {
            switch library.homeState {
            case .idle, .loading:
                ProgressView()
            case .failed(let message):
                ContentUnavailableView {
                    Label("読み込めませんでした", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("再試行") { Task { await library.loadHome(force: true) } }
                }
            case .loaded:
                ContentUnavailableView(
                    "音楽がありません",
                    systemImage: "music.note",
                    description: Text("サーバーのライブラリに音楽を追加すると、ここに表示されます。")
                )
            }
        }
    }
}
