import Foundation
import Observation

/// 検索結果の 1 ページ分。続きの有無を決めるため、サーバーが申告した合計も持つ。
nonisolated struct SearchPage: Sendable {
    let items: [MediaItem]
    let totalRecordCount: Int
}

/// 検索の待機・取消・再試行を画面から切り離し、時計と通信を差し替えて競合を検証できるようにする。
///
/// 実行の寿命は持たない。入力変更と画面離脱での取り消しは、呼び出し側の `.task(id:)` に任せる。
@MainActor @Observable
final class SearchModel {
    typealias Search = @MainActor (_ term: String, _ client: JellyfinClient?) async throws -> [MediaItem]
    typealias PageSearch =
        @MainActor (_ term: String, _ startIndex: Int, _ client: JellyfinClient?) async throws -> SearchPage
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
    private(set) var totalRecordCount = 0
    /// 次に読む種別ごとの位置。
    private(set) var nextStartIndex = 0
    private(set) var hasMore = false
    private(set) var isLoadingMore = false
    /// 続きの失敗。先頭の結果は残すので `errorMessage` とは分ける。
    private(set) var loadMoreError: String?

    /// 取り消しが届かない通信でも、後から始まった入力の状態を上書きさせないための世代。
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var runningQuery: String?
    /// `results` がどの入力のものか。
    @ObservationIgnored private var loadedQuery: String?
    /// 重複を除く前の受信件数。
    @ObservationIgnored private var receivedCount = 0
    @ObservationIgnored private let search: PageSearch
    @ObservationIgnored private let sleep: Sleep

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
                return SearchPage(items: items, totalRecordCount: items.count)
            }, sleep: sleep)
    }

    static func term(for query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func searchServer(term: String, startIndex: Int, client: JellyfinClient?) async throws -> SearchPage {
        guard let client else { throw JellyfinError.missingCredentials }
        let result = try await client.search(term: term, startIndex: startIndex, limitPerType: pageSize)
        return SearchPage(items: result.items, totalRecordCount: result.totalRecordCount)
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
        if query == loadedQuery, nextStartIndex > Self.pageSize {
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
            let found = try await search(term, 0, client())
            guard isCurrent(requested) else { return }
            results = []
            append(found)
            loadedQuery = query
        } catch {
            if isCurrent(requested) { errorMessage = error.localizedDescription }
        }
    }

    /// 続きを 1 ページ足す。入力が変わった後に届いた応答は捨てる。
    func loadMore(search: (_ term: String, _ startIndex: Int) async throws -> SearchPage) async {
        guard hasMore, !isSearching, !isLoadingMore, let query = loadedQuery else { return }
        let requested = generation
        isLoadingMore = true
        loadMoreError = nil
        defer { if requested == generation { isLoadingMore = false } }
        do {
            let page = try await search(Self.term(for: query), nextStartIndex)
            guard isCurrent(requested) else { return }
            append(page)
        } catch {
            guard isCurrent(requested), !(error is CancellationError) else { return }
            loadMoreError = error.localizedDescription
        }
    }

    private func append(_ page: SearchPage) {
        var known = Set(results.map(\.id))
        let unique = page.items.filter { known.insert($0.id).inserted }
        results += unique
        receivedCount += page.items.count
        totalRecordCount = page.totalRecordCount
        // 続きはどの種別も同じ位置から読むので、受け取った件数ではなくページの幅だけ進める。
        nextStartIndex += Self.pageSize
        // 合計の申告が壊れていても終わるよう、新しい項目が無いページでも打ち切る。
        hasMore = !unique.isEmpty && receivedCount < totalRecordCount
    }

    private func resetPaging() {
        totalRecordCount = 0
        nextStartIndex = 0
        receivedCount = 0
        hasMore = false
        isLoadingMore = false
        loadMoreError = nil
        loadedQuery = nil
    }

    private func isCurrent(_ requested: Int) -> Bool {
        !Task.isCancelled && requested == generation
    }
}
