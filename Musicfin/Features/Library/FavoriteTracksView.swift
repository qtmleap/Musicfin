import SwiftUI
import UIKit

// MARK: - お気に入りの曲

struct FavoriteTracksView: View {
    var feed: LibraryFeed = .favoriteTracks
    private var title: LocalizedStringKey { feed == .favoriteTracks ? "お気に入りの曲" : "最近再生した曲" }
    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackEngine.self) private var player
    @State private var query = ""
    @State private var search = ServerTrackSearch()
    @State private var isPreparingShuffle = false

    /// サーバー全体から探したり混ぜたりできるのはお気に入りだけ。再生履歴は読み込んだ範囲で扱う。
    private var isFavorites: Bool { feed == .favoriteTracks }
    private var source: [MediaItem] {
        let items = library.page(for: feed).items
        return isFavorites ? items.filter { library.isFavorite(for: $0) } : items
    }
    private var tracks: [MediaItem] {
        let local = source.matching(query)
        guard isFavorites else { return local }
        // 検索結果の写しは切り替えで書き換わらないので、解除した曲はここで落とす。
        return search.merged(local, query: query).filter { library.isFavorite(for: $0) }
    }
    private var horizontalMargin: CGFloat {
        UIDevice.current.userInterfaceIdiom == .pad ? 34.5 : 20
    }

    var body: some View {
        List {
            if !source.isEmpty || !tracks.isEmpty {
                TrackListActions(
                    play: { player.play(items: tracks, startingAt: 0) },
                    shuffle: { shuffle() },
                    listInsets: horizontalMargin
                )
                .disabled(tracks.isEmpty || isPreparingShuffle)
            }

            ForEach(tracks) { track in
                HStack(spacing: 0) {
                    Button {
                        if let index = tracks.firstIndex(where: { $0.id == track.id }) {
                            player.play(items: tracks, startingAt: index)
                        }
                    } label: {
                        TrackRow(
                            track: track, showsArtwork: true, artworkSize: 48,
                            isCurrent: player.currentItem?.id == track.id
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("track-list.track.\(track.id)")

                    RowMenu {
                        Button {
                            player.playNext([track])
                        } label: {
                            Label("次に再生", systemImage: "text.line.first.and.arrowtriangle.forward")
                        }
                        Button {
                            Task { await library.toggleFavorite(track) }
                        } label: {
                            Label(
                                library.isFavorite(for: track) ? "お気に入りから削除" : "お気に入りに追加",
                                systemImage: library.isFavorite(for: track) ? "heart.slash" : "heart")
                        }
                    }
                    .accessibilityIdentifier("track-list.menu.\(track.id)")
                }
                .listRowInsets(
                    EdgeInsets(
                        top: 4,
                        leading: horizontalMargin,
                        bottom: 4,
                        trailing: horizontalMargin
                    )
                )
                .swipeActions {
                    Button {
                        Task { await library.toggleFavorite(track) }
                    } label: {
                        Label(
                            library.isFavorite(for: track) ? "お気に入りから削除" : "お気に入りに追加",
                            systemImage: library.isFavorite(for: track) ? "heart.slash" : "heart")
                    }
                    .tint(.pink)
                }
            }
            if query.isEmpty { LibraryFeedLoader(feed: feed).listRowSeparator(.hidden) }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(AppBackdrop())
        .prefetchArtwork(source, size: 48)
        .navigationTitle(title)
        // 一覧の画面名は左寄せの largeTitle（仕様 1.1 章）。中央インラインにはしない。
        .navigationBarTitleDisplayMode(.large)
        .librarySearchable(text: $query, prompt: "検索", horizontalMargin: horizontalMargin)
        .libraryNavigationMargins(horizontalMargin)
        .overlay {
            if tracks.isEmpty, isFavorites, search.isPending(query) {
                ProgressView()
            } else if !source.isEmpty, tracks.isEmpty {
                ContentUnavailableView.search(text: query)
            } else if tracks.isEmpty {
                switch library.homeState {
                case .idle, .loading: ProgressView()
                case .failed(let message):
                    LoadErrorView(message: message) { await library.loadHome(force: true) }
                case .loaded:
                    if feed == .favoriteTracks {
                        ContentUnavailableView("お気に入りの曲がありません", systemImage: "heart")
                    } else {
                        ContentUnavailableView("最近再生した曲がありません", systemImage: "clock")
                    }
                }
            }
        }
        .task { await library.loadHome() }
        .task(id: query) {
            guard isFavorites else { return }
            let found = await ServerTrackSearch.load(query: query) {
                try await library.searchTracks(query: $0, favoriteOnly: true)
            }
            if let found { search = found }
        }
        .refreshable { await library.loadHome(force: true) }
    }

    private func shuffle() {
        let displayed = tracks
        guard isFavorites, ServerTrackSearch.term(for: query).isEmpty else {
            player.play(items: displayed, shuffled: true)
            return
        }
        isPreparingShuffle = true
        Task {
            defer { isPreparingShuffle = false }
            var drawn: [MediaItem] = []
            do {
                drawn = try await library.fetchRandomTracks(favoriteOnly: true)
            } catch is CancellationError {
                return
            } catch {
                // 通信できないときは、下で読み込み済みの分を使う。
            }
            player.play(items: drawn.isEmpty ? displayed : drawn, shuffled: true)
        }
    }
}
