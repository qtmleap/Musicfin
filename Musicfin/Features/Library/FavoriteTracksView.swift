import SwiftUI
import UIKit

// MARK: - お気に入りの曲

struct FavoriteTracksView: View {
    var feed: LibraryFeed = .favoriteTracks
    private var title: LocalizedStringKey { feed == .favoriteTracks ? "お気に入りの曲" : "最近再生した曲" }
    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackEngine.self) private var player
    @State private var query = ""

    private var source: [MediaItem] {
        let items = library.page(for: feed).items
        return feed == .favoriteTracks ? items.filter(\.isFavorite) : items
    }
    private var tracks: [MediaItem] { source.matching(query) }
    private var horizontalMargin: CGFloat {
        UIDevice.current.userInterfaceIdiom == .pad ? 34.5 : 20
    }

    var body: some View {
        List {
            if !source.isEmpty {
                TrackListActions(
                    play: { player.play(items: tracks, startingAt: 0) },
                    shuffle: { player.play(items: tracks, startingAt: 0, shuffled: true) },
                    listInsets: horizontalMargin
                )
                .disabled(tracks.isEmpty)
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
                                track.isFavorite ? "お気に入りから削除" : "お気に入りに追加",
                                systemImage: track.isFavorite ? "heart.slash" : "heart")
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
                            track.isFavorite ? "お気に入りから削除" : "お気に入りに追加",
                            systemImage: track.isFavorite ? "heart.slash" : "heart")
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
            if !source.isEmpty, tracks.isEmpty {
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
        .refreshable { await library.loadHome(force: true) }
    }
}
