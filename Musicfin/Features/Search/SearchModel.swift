import Foundation
import Observation

/// 検索の待機・取消・再試行を画面から切り離し、時計と通信を差し替えて競合を検証できるようにする。
///
/// 実行の寿命は持たない。入力変更と画面離脱での取り消しは、呼び出し側の `.task(id:)` に任せる。
@MainActor @Observable
final class SearchModel {
    typealias Search = @MainActor (_ term: String, _ client: JellyfinClient?) async throws -> [MediaItem]
    typealias PageSearch =
        @MainActor (_ term: String, _ cursor: SearchCursor, _ client: JellyfinClient?) async throws
        -> CrossTypeSearchPage
    typealias Sleep = @MainActor (Duration) async throws -> Void

    /// 種別ごとに 1 回で受け取る件数。
    static let pageSize = 50

    /// 入力のたびに通信しないための待ち時間。
    private static let debounce: Duration = .milliseconds(300)

    private(set) var results: [MediaItem] = []
    private(set) var isSearching = false
    private(set) var errorMessage: String?
    /// `.task(id:)` に含め、同じ語句のまま検索をやり直させる。
    private(set) var retryGeneration = 0
    /// 種別ごとに次に読む位置。先頭のページが届くまでは nil。
    private(set) var cursor: SearchCursor?
    private(set) var isLoadingMore = false
    /// 続きの失敗。先頭の結果は残すので `errorMessage` とは分ける。
    private(set) var loadMoreError: String?

    /// 取り消しが届かない通信でも、後から始まった入力の状態を上書きさせないための世代。
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var runningQuery: String?
    /// `results` がどの入力のものか。
    @ObservationIgnored private var loadedQuery: String?
    /// 先頭より後のページを読んだか。
    @ObservationIgnored private var hasLoadedFurtherPage = false
    @ObservationIgnored private let search: PageSearch
    @ObservationIgnored private let sleep: Sleep

    var hasMore: Bool { cursor?.hasMore ?? false }

    init(
        page: @escaping PageSearch = SearchModel.searchServer,
        sleep: @escaping Sleep = { try await Task.sleep(for: $0) }
    ) {
        search = page
        self.sleep = sleep
    }

    /// 続きを持たない検索を差し込む。
    convenience init(search: @escaping Search, sleep: @escaping Sleep = { try await Task.sleep(for: $0) }) {
        self.init(
            page: { term, _, client in
                let items = try await search(term, client)
                let none = QueryResult<MediaItem>(items: [], totalRecordCount: 0, startIndex: 0)
                return CrossTypeSearchPage(
                    after: .initial, artists: none, albums: none, playlists: none,
                    tracks: QueryResult(items: items, totalRecordCount: items.count, startIndex: 0))
            }, sleep: sleep)
    }

    static func term(for query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func searchServer(
        term: String, cursor: SearchCursor, client: JellyfinClient?
    ) async throws -> CrossTypeSearchPage {
        guard let client else { throw JellyfinError.missingCredentials }
        return try await client.searchPage(term: term, cursor: cursor, limitPerType: pageSize)
    }

    func queryChanged(_ query: String) {
        // `.task` が先に始まっていた場合に、その実行まで古い扱いにしない。
        if query != runningQuery {
            generation += 1
            runningQuery = nil
        }
        // 古い語句の結果を新しい検索結果と誤認させないため、入力変更時に消す。
        results = []
        resetPaging()
        errorMessage = nil
        isSearching = !Self.term(for: query).isEmpty
    }

    func retry() {
        retryGeneration += 1
    }

    /// 接続先は待機後に読む。待っている間の再ログインを、古い接続先で検索しないため。
    func run(query: String, client: () -> JellyfinClient?) async {
        // 始まる前に取り消された実行が、後続の世代を追い越さないようにする。
        guard !Task.isCancelled else { return }
        // 詳細から戻ると task が走り直る。続きまで読んだ一覧を先頭ページへ戻すと、見ていた位置を失う。
        if query == loadedQuery, hasLoadedFurtherPage {
            isSearching = false
            return
        }
        generation += 1
        resetPaging()
        runningQuery = query
        let requested = generation
        let term = Self.term(for: query)
        guard !term.isEmpty else {
            results = []
            isSearching = false
            return
        }
        isSearching = true
        errorMessage = nil
        // 取り消された検索の後始末は、後続の入力か再表示が引き取る。
        defer { if isCurrent(requested) { isSearching = false } }
        do {
            try await sleep(Self.debounce)
            guard isCurrent(requested) else { return }
            let found = try await search(term, .initial, client())
            guard isCurrent(requested) else { return }
            results = []
            append(found)
            loadedQuery = query
        } catch {
            if isCurrent(requested) { errorMessage = error.localizedDescription }
        }
    }

    /// 続きを 1 ページ足す。入力が変わった後に届いた応答は捨てる。
    func loadMore(search: (_ term: String, _ cursor: SearchCursor) async throws -> CrossTypeSearchPage) async {
        guard let cursor, cursor.hasMore, !isSearching, !isLoadingMore, let query = loadedQuery else { return }
        let requested = generation
        isLoadingMore = true
        loadMoreError = nil
        defer { if requested == generation { isLoadingMore = false } }
        do {
            let page = try await search(Self.term(for: query), cursor)
            guard isCurrent(requested) else { return }
            append(page)
            hasLoadedFurtherPage = true
        } catch {
            guard isCurrent(requested), !(error is CancellationError) else { return }
            loadMoreError = error.localizedDescription
        }
    }

    private func append(_ page: CrossTypeSearchPage) {
        var known = Set(results.map(\.id))
        results += page.items.filter { known.insert($0.id).inserted }
        // 重複しか無いページの先にも未読の項目があり得るので、終わりは表示件数ではなく種別ごとの位置で決める。
        cursor = page.cursor
    }

    private func resetPaging() {
        cursor = nil
        hasLoadedFurtherPage = false
        isLoadingMore = false
        loadMoreError = nil
        loadedQuery = nil
    }

    private func isCurrent(_ requested: Int) -> Bool {
        !Task.isCancelled && requested == generation
    }
}
