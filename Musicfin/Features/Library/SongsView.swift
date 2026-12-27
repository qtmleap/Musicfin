import SwiftUI
import UIKit

// MARK: - 曲

struct SongsView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackEngine.self) private var player
    @State private var query = ""
    @State private var search = ServerTrackSearch()
    @State private var searchError: String?
    @State private var searchAttempt = 0
    @State private var preparingAction: TrackListActions.Action?
    /// 行から始めた再生の続きの取得。
    @State private var continuation: Task<Void, Never>?

    private typealias TrackSection = (key: String, tracks: [MediaItem])
    private var horizontalMargin: CGFloat {
        UIDevice.current.userInterfaceIdiom == .pad ? 34.5 : 20
    }

    var body: some View {
        // 算出プロパティのままだと行を作るたびに全曲を並べ直すので、評価 1 回につき一度だけ作って配る。
        // 区分の頭文字は作品名から採るため、並びの基準も作品名に合わせる（仕様 1.1 章）。
        // サーバーの SortName 順のままだと B → T → C のように区分が前後して見える。
        let tracks = LibrarySort.title.sort(search.merged(library.tracks.matching(query), query: query))
        let sections = LibrarySectionIndex.sections(from: tracks)
        ScrollViewReader { proxy in
            list(tracks: tracks, sections: sections)
                .overlay(alignment: .trailing) {
                    if sections.count > 1 {
                        SectionIndexBar(keys: sections.map(\.key)) { proxy.scrollTo($0, anchor: .top) }
                    }
                }
        }
        .background(AppBackdrop())
        .prefetchArtwork(library.tracks, size: 48)
        // 一覧の画面名は左寄せの大見出し（仕様 1.1 章）。中央インラインにはしない。
        .libraryChildNavigationTitle(Text("曲"))
        .librarySearchable(text: $query, prompt: "検索", horizontalMargin: horizontalMargin)
        .overlay { status(hasMatches: !tracks.isEmpty) }
        .task { await library.loadTracks() }
        .serverSearch(
            query: query, attempt: searchAttempt, result: $search, errorMessage: $searchError,
            onFailure: { message in
                // 手元の一致があると全面の失敗表示は出ないので、サーバー分が欠けていることを浮き表示で知らせる。
                if !library.tracks.matching(query).isEmpty { library.favoriteErrorMessage = message }
            },
            fetch: { try await library.searchTracksPage(query: $0, startIndex: $1) }
        )
    }

    private func list(tracks: [MediaItem], sections: [TrackSection]) -> some View {
        List {
            if !library.tracks.isEmpty || !tracks.isEmpty {
                TrackListActions(
                    play: { playAll(tracks, shuffled: false) },
                    shuffle: { playAll(tracks, shuffled: true) },
                    listInsets: horizontalMargin,
                    preparing: preparingAction
                )
                .disabled(tracks.isEmpty)
            }

            ForEach(sections, id: \.key) { section in
                Section {
                    ForEach(section.tracks) { track in
                        SongListRow(
                            track: track, horizontalMargin: horizontalMargin,
                            play: { play(track, in: tracks) }
                        )
                        .accessibilityIdentifier("song.row")
                    }
                } header: {
                    Text(section.key)
                        .font(.system(size: 17, weight: .bold))
                        // 見出しの地は secondary なので、階層スタイルではなくラベル色を直に指す。
                        .foregroundStyle(Color.primary)
                        .textCase(nil)
                        .id(section.key)
                        // 下を 6 pt にしてあるのは、カプセル下端から先頭の画像までの合計 60.67 pt が
                        // Apple と一致したあとも、内訳が「見出しの字まで 36.67 / 字から画像まで 12.33」と
                        // Apple の 34.67 / 14.33 から 2 pt ずれていたため。足りないのは見出しの下だった（仕様 1.1 章）。
                        .listRowInsets(
                            EdgeInsets(
                                top: 8,
                                leading: horizontalMargin,
                                bottom: 6,
                                trailing: horizontalMargin
                            )
                        )
                }
            }

            if query.isEmpty {
                LibraryFeedLoader(feed: .tracks)
                    .listRowSeparator(.hidden)
            } else {
                ServerSearchPager(query: query, search: $search) {
                    try await library.searchTracksPage(query: $0, startIndex: $1)
                }
                .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        // 「再生 / シャッフル」から最初の頭文字見出しまでが 12 pt 広かった原因は
        // `listRowInsets` ではなく、`List` が節の前に足す既定の間隔（実測 22 pt）だった。
        // 見出し側の上余白 8 pt を削っても足りず、削れば見出しの字が行に貼り付く。
        // カプセル側（`TrackListActions`）はアルバム一覧と共用で、そちらは Apple と一致しているので触れない。
        // 10 pt は目標 34.3 pt から、カプセル下 12 pt・見出し上 8 pt・17 pt 太字の行内の余白約 4.3 pt を引いた残り（仕様 1.1 章）。
        // カプセル下端から先頭の画像の上端までの合計 60.67 pt は、この 10 pt と見出し下 6 pt で作る。
        // 一度この値を 12 pt にして合計を合わせたが、内訳を測ると見出しが 2 pt 下にいたので、
        // 足す場所を見出しの下へ移して 10 pt へ戻した。
        // 行送り・画像・罫線・左端は Apple と一致しているので触っていない。
        // この値は頭文字の区分どうしの間隔でもあるが、Apple 側の撮影に区分が 1 つしか写っておらず、
        // そちらが合っているかは**比較できていない**。
        .listSectionSpacing(10)
        .scrollContentBackground(.hidden)
        .refreshable { await library.loadTracks(force: true) }
    }

    private func play(_ track: MediaItem, in queue: [MediaItem]) {
        guard let index = queue.firstIndex(where: { $0.id == track.id }) else { return }
        continuation?.cancel()
        // 絞り込み中は見えている結果だけ。全件を読み終えていれば、足す続きはない。
        let isPartial = ServerTrackSearch.term(for: query).isEmpty && !library.page(for: .tracks).isComplete
        player.play(items: queue, startingAt: index)
        guard isPartial else { return }
        let generation = player.queueGeneration
        continuation = Task {
            await player.appendRemainingTracks(
                expectedQueueGeneration: generation, onFailure: { library.favoriteErrorMessage = $0 },
                fetchingAll: { LibrarySort.title.sort(try await library.fetchAllTracks()) })
        }
    }

    private func playAll(_ displayed: [MediaItem], shuffled: Bool) {
        continuation?.cancel()
        // 絞り込み中は、見えている結果だけを対象にする。
        guard ServerTrackSearch.term(for: query).isEmpty else {
            player.play(items: displayed, startingAt: shuffled ? nil : 0, shuffled: shuffled)
            return
        }
        let token = player.beginAsyncPlaybackRequest()
        preparingAction = shuffled ? .shuffle : .play
        Task {
            defer { preparingAction = nil }
            // 読み込み済みの分は先頭のページでしかないので、サーバーの全曲を対象にする。
            var fetched: [MediaItem] = []
            var failure: String?
            do {
                if shuffled {
                    fetched = try await library.fetchRandomTracks()
                } else {
                    // 一覧と同じ並びにしないと、先頭に見えている曲から始まらない。
                    fetched = LibrarySort.title.sort(try await library.fetchAllTracks())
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
            let items = fetched.isEmpty ? displayed : fetched
            player.play(items: items, startingAt: shuffled ? nil : 0, shuffled: shuffled)
        }
    }

    @ViewBuilder
    private func status(hasMatches: Bool) -> some View {
        if !hasMatches, let searchError {
            // 取れなかったことを「該当なし」と伝えない。
            LoadErrorView(message: searchError) { searchAttempt += 1 }
        } else if !hasMatches, search.isPending(query) {
            // サーバーの応答前に「該当なし」と言い切らない。
            ProgressView()
        } else if !library.tracks.isEmpty, !hasMatches {
            ContentUnavailableView.search(text: query)
        } else if library.tracks.isEmpty, !hasMatches {
            switch library.tracksState {
            case .idle, .loading: ProgressView()
            case .failed(let message):
                LoadErrorView(message: message) { await library.loadTracks() }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("songs.error")
            case .loaded: ContentUnavailableView("曲がありません", systemImage: "music.note")
            }
        }
    }
}

/// 右端の頭文字索引。幅 16 pt を右端に寄せると文字の中心が Apple 実機と同じ約 385 pt に来る。
/// 区分が多いと画面の高さを超えて端が押せなくなるので、入る数まで間引き、なぞって全区分を選べるようにする。
private struct SectionIndexBar: View {
    let keys: [String]
    let select: (String) -> Void

    /// 字が固定の 11 pt なので、行の高さも数で持てる。
    private static let rowHeight: CGFloat = 14
    private static let verticalMargin: CGFloat = 4

    var body: some View {
        GeometryReader { geometry in
            // キーボードや文字の大きい見出しで縮むので、入る数はその都度の高さから決める。
            let capacity = Int((geometry.size.height - Self.verticalMargin * 2) / Self.rowHeight)
            let positions = LibrarySectionIndex.visiblePositions(count: keys.count, capacity: capacity)
            VStack(spacing: 0) {
                ForEach(positions.map { keys[$0] }, id: \.self) { key in
                    Button {
                        select(key)
                    } label: {
                        Text(key)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.tint)
                            .frame(width: 16, height: Self.rowHeight)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .contentShape(.rect)
            // 子のボタンより優先しないと、なぞり終わりに始点のボタンが反応して元の区分へ戻る。
            .highPriorityGesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { value in
                        let span = Self.rowHeight * CGFloat(max(positions.count - 1, 1))
                        let fraction = (value.location.y - Self.rowHeight / 2) / span
                        select(keys[LibrarySectionIndex.position(atFraction: fraction, count: keys.count)])
                    }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 16)
    }
}

private struct SongListRow: View {
    let track: MediaItem
    let horizontalMargin: CGFloat
    let play: () -> Void

    @Environment(PlaybackEngine.self) private var player

    var body: some View {
        HStack(spacing: 0) {
            Button {
                play()
            } label: {
                TrackRow(
                    track: track, showsArtwork: true, artworkSize: 48,
                    isCurrent: player.currentItem?.id == track.id, isPlaying: player.isPlaying
                )
            }
            .buttonStyle(.plain)

            RowMenu { TrackMenuItems(track: track) }
        }
        .contextMenu { TrackMenuItems(track: track, onPlay: play) }
        // 画像 48 pt に上下 4 pt で行送り 56 pt。画像どうしの間隔が Apple 実機の 8 pt になる。
        .listRowInsets(
            EdgeInsets(
                top: 4,
                leading: horizontalMargin,
                bottom: 4,
                trailing: horizontalMargin
            )
        )
    }
}

/// 取得済みの一覧の絞り込みに足す、サーバー側の検索結果。まだ読み込んでいない曲やアルバムも見つかるようにする。
struct ServerTrackSearch {
    private var term = ""
    private var results: [MediaItem] = []
    /// サーバー上で次に読む位置。重複を除くと表示件数とはずれるので別に持つ。
    private(set) var nextIndex = 0
    private var reachedEnd = true
    private(set) var isLoadingMore = false
    private(set) var failedToLoadMore = false

    static func term(for query: String) -> String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// 今の入力に対する応答がまだ届いていない。
    func isPending(_ query: String) -> Bool {
        let current = Self.term(for: query)
        return !current.isEmpty && current != term
    }

    /// 手元の一致はアーティスト名でも引けるので残し、サーバーだけが見つけた項目を後ろへ足す。
    func merged(_ local: [MediaItem], query: String) -> [MediaItem] {
        // 前の入力への応答を、今の入力の結果として混ぜない。
        guard Self.term(for: query) == term else { return local }
        var known = Set(local.map(\.id))
        return local + results.filter { known.insert($0.id).inserted }
    }

    func hasMore(for query: String) -> Bool { Self.term(for: query) == term && !reachedEnd }

    /// 続きの取得を始め、問い合わせる語句と位置を返す。二重には走らせない。
    mutating func beginNextPage(for query: String) -> (term: String, startIndex: Int)? {
        guard hasMore(for: query), !isLoadingMore else { return nil }
        isLoadingMore = true
        failedToLoadMore = false
        return (term, nextIndex)
    }

    /// 取得の後始末。`page` が nil なら何も足さない。
    mutating func endNextPage(
        _ page: QueryResult<MediaItem>?, for request: (term: String, startIndex: Int), failed: Bool
    ) {
        // 待つ間に別の語句の結果へ差し替わっていたら、そちらの状態には触れない。
        guard request.term == term, request.startIndex == nextIndex else { return }
        isLoadingMore = false
        failedToLoadMore = failed
        if let page { append(page) }
    }

    private mutating func append(_ page: QueryResult<MediaItem>) {
        var known = Set(results.map(\.id))
        let unique = page.items.filter { known.insert($0.id).inserted }
        results += unique
        nextIndex += page.items.count
        // 件数の申告が壊れていても終わるよう、新しい項目が無いページでも打ち切る。
        reachedEnd = unique.isEmpty || nextIndex >= page.totalRecordCount
    }

    /// 入力のたびに呼ぶ。次の入力で取り消されたときは nil を返し、今の表示を変えない。
    /// 失敗は「該当なし」と区別して再試行を出せるよう、投げて返す。
    static func load(
        query: String, fetch: (_ term: String, _ startIndex: Int) async throws -> QueryResult<MediaItem>
    ) async throws -> Self? {
        let term = term(for: query)
        guard !term.isEmpty else { return Self() }
        do {
            // 打つたびに問い合わせない。
            try await Task.sleep(for: .milliseconds(300))
            let page = try await fetch(term, 0)
            guard !Task.isCancelled else { return nil }
            var search = Self()
            search.term = term
            search.append(page)
            return search
        } catch {
            if Task.isCancelled || error is CancellationError { return nil }
            throw error
        }
    }
}

/// 再試行でも問い合わせ直せるよう、入力と回数の組を task の鍵にする。
private nonisolated struct ServerSearchKey: Equatable {
    let query: String
    let attempt: Int
}

extension View {
    /// 曲・お気に入り・アルバムの一覧で、サーバー検索の手順と失敗の扱いを揃える。
    func serverSearch(
        query: String, attempt: Int, result: Binding<ServerTrackSearch>, errorMessage: Binding<String?>,
        onFailure: @escaping (String) -> Void,
        fetch: @escaping (_ term: String, _ startIndex: Int) async throws -> QueryResult<MediaItem>
    ) -> some View {
        task(id: ServerSearchKey(query: query, attempt: attempt)) {
            errorMessage.wrappedValue = nil
            do {
                if let found = try await ServerTrackSearch.load(query: query, fetch: fetch) {
                    result.wrappedValue = found
                }
            } catch {
                errorMessage.wrappedValue = error.localizedDescription
                onFailure(error.localizedDescription)
            }
        }
    }
}
