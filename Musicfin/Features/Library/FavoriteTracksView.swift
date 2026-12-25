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
    @State private var searchError: String?
    @State private var searchAttempt = 0
    @State private var isPreparing = false
    /// 行から始めた再生の続きの取得。
    @State private var continuation: Task<Void, Never>?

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
                    play: { playAll(shuffled: false) },
                    shuffle: { playAll(shuffled: true) },
                    listInsets: horizontalMargin
                )
                .disabled(tracks.isEmpty || isPreparing)
            }

            ForEach(tracks) { track in
                HStack(spacing: 0) {
                    Button {
                        play(track)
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
            if query.isEmpty {
                LibraryFeedLoader(feed: feed).listRowSeparator(.hidden)
            } else if isFavorites {
                ServerSearchPager(query: query, search: $search) {
                    try await library.searchTracksPage(query: $0, favoriteOnly: true, startIndex: $1)
                }
                .listRowSeparator(.hidden)
            }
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
            if tracks.isEmpty, isFavorites, let searchError {
                // 取れなかったことを「該当なし」と伝えない。
                LoadErrorView(message: searchError) { searchAttempt += 1 }
            } else if tracks.isEmpty, isFavorites, search.isPending(query) {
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
        .serverSearch(
            query: isFavorites ? query : "", attempt: searchAttempt, result: $search, errorMessage: $searchError,
            onFailure: { message in
                // 手元の一致があると全面の失敗表示は出ないので、浮き表示で知らせる。
                if !source.matching(query).isEmpty { library.favoriteErrorMessage = message }
            },
            fetch: { try await library.searchTracksPage(query: $0, favoriteOnly: true, startIndex: $1) }
        )
        .refreshable { await library.loadHome(force: true) }
    }

    private func play(_ track: MediaItem) {
        let queue = tracks
        guard let index = queue.firstIndex(where: { $0.id == track.id }) else { return }
        continuation?.cancel()
        // 再生履歴と絞り込み中は見えている範囲だけ。全件を読み終えていれば、足す続きはない。
        guard isFavorites, ServerTrackSearch.term(for: query).isEmpty, !library.page(for: feed).isComplete else {
            player.play(items: queue, startingAt: index)
            return
        }
        continuation = player.play(queue, startingAt: index, reportingTo: library) {
            try await library.fetchAllTracks(favoriteOnly: true).filter { library.isFavorite(for: $0) }
        }
    }

    private func playAll(shuffled: Bool) {
        continuation?.cancel()
        let displayed = tracks
        // 絞り込み中は見えている結果、再生履歴は読み込んだ範囲だけを対象にする。
        guard isFavorites, ServerTrackSearch.term(for: query).isEmpty else {
            player.play(items: displayed, startingAt: shuffled ? nil : 0, shuffled: shuffled)
            return
        }
        let token = player.beginAsyncPlaybackRequest()
        isPreparing = true
        Task {
            defer { isPreparing = false }
            var fetched: [MediaItem] = []
            var failure: String?
            do {
                if shuffled {
                    fetched = try await library.fetchRandomTracks(favoriteOnly: true)
                } else {
                    fetched = try await library.fetchAllTracks(favoriteOnly: true)
                }
            } catch is CancellationError {
                return
            } catch {
                // 通信できないときは、下で読み込み済みの分を使う。
                failure = error.localizedDescription
            }
            // 待つ間に別の曲を選んだりログアウトしたりしたら、古い要求で上書きしない。
            guard player.isCurrentPlaybackRequest(token) else { return }
            // 一部しか積まれないことに気付けるよう、理由を知らせる。
            if let failure { library.favoriteErrorMessage = failure }
            // 取得の後に解除した曲は混ぜない。
            fetched = fetched.filter { library.isFavorite(for: $0) }
            let items = fetched.isEmpty ? displayed : fetched
            player.play(items: items, startingAt: shuffled ? nil : 0, shuffled: shuffled)
        }
    }
}

// MARK: - 一覧の共通部品

extension PlaybackEngine {
    /// 選んだ曲はすぐ鳴らし、読み込んでいない続きは届いてから足す。全件を待つと、押しても鳴らないように見える。
    ///
    /// 全件の取得は要求が何十回にもなるので、次の再生で止められるよう Task を返す。
    func play(
        _ queue: [MediaItem], startingAt index: Int, reportingTo library: LibraryStore,
        fetchingAll fetch: @escaping () async throws -> [MediaItem]
    ) -> Task<Void, Never> {
        play(items: queue, startingAt: index)
        // `play` が世代を進めるので、番号はその後に取る。
        let token = beginAsyncPlaybackRequest()
        return Task {
            do {
                let all = try await fetch()
                guard isCurrentPlaybackRequest(token) else { return }
                // 並びが手元と完全には一致しないので、件数ではなく ID で積み済みを除く。
                // 取得中に一覧がずれるとページをまたいで同じ曲が届くので、届いた中の重複も落とす。
                var queued = Set(queue.map(\.id))
                appendToQueue(all.filter { queued.insert($0.id).inserted })
            } catch {
                // 取り消した通信は `CancellationError` 以外で返ることもある。
                guard !Task.isCancelled, !(error is CancellationError), isCurrentPlaybackRequest(token) else { return }
                library.favoriteErrorMessage = error.localizedDescription
            }
        }
    }
}

/// 検索結果の末尾。失敗した後は自動で繰り返さず、押して読み直す。
struct SearchPageFooter: View {
    let failed: Bool
    let revision: Int
    let isLoading: () -> Bool
    let load: () async -> Void

    var body: some View {
        if failed {
            Button("さらに読み込む") { Task { await load() } }
        } else {
            PaginationLoader(revision: revision, isLoading: isLoading, load: load)
        }
    }
}

/// サーバー検索の続きがある間だけ出し、末尾が見えたら次のページを足す。
struct ServerSearchPager: View {
    let query: String
    @Binding var search: ServerTrackSearch
    let fetch: (_ term: String, _ startIndex: Int) async throws -> QueryResult<MediaItem>
    @Environment(LibraryStore.self) private var library

    var body: some View {
        if search.hasMore(for: query) {
            SearchPageFooter(
                failed: search.failedToLoadMore, revision: search.nextIndex,
                isLoading: { search.isLoadingMore }, load: loadMore)
        }
    }

    private func loadMore() async {
        guard let request = search.beginNextPage(for: query) else { return }
        do {
            let page = try await fetch(request.term, request.startIndex)
            search.endNextPage(Task.isCancelled ? nil : page, for: request, failed: false)
        } catch {
            // 画面外へ送って取り消されただけなら、次に見えたときに読み直す。
            let cancelled = Task.isCancelled || error is CancellationError
            search.endNextPage(nil, for: request, failed: !cancelled)
            if !cancelled { library.favoriteErrorMessage = error.localizedDescription }
        }
    }
}
