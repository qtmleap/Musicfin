import SwiftUI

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

// MARK: - 索引で飛んだ先

/// まだ読んでいない頭文字へ飛んだときに出す、曲名順の途中から始まる一覧。
/// 先頭からの一覧に混ぜると間の曲が抜けたまま続いて見えるので、別に持つ。
struct TrackJump {
    typealias Fetch = (_ startIndex: Int, _ limit: Int) async throws -> QueryResult<MediaItem>

    /// 押した頭文字。該当する曲が無ければ `landingKey` とは異なる。
    let key: String
    let landingKey: String
    let page: MediaPageCollection
    private let start: Int
    private let fetch: Fetch

    /// 曲が 1 つも無ければ nil。
    static func load(key: String, total: Int, fetch: @escaping Fetch) async throws -> Self? {
        let pageSize = LibraryFeed.tracks.pageSize
        let found = try await LibrarySectionIndex.startIndex(of: key, total: total, pageSize: pageSize) {
            try await fetch($0, $1).items
        }
        // 後ろに 1 曲も無ければ空の画面にせず、一覧の末尾を見せる。
        let isPastEnd = found >= total
        let start = isPastEnd ? max(0, total - pageSize) : found
        // 続きの失敗と違って出せる一覧がまだ無いので、最初の 1 ページは失敗を呼び出し側へ投げる。
        let first = try await fetch(start, pageSize)
        let keys = LibrarySectionIndex.sections(from: LibrarySort.title.sort(first.items)).map(\.key)
        guard let head = first.items.first, let last = keys.last else { return nil }
        let nearest = isPastEnd ? last : LibrarySectionIndex.sectionKey(for: head.displayName)
        let jump = Self(
            key: key, landingKey: keys.contains(key) ? key : nearest, page: MediaPageCollection(), start: start,
            fetch: fetch)
        await jump.page.loadNext { _ in jump.relative(first) }
        return jump
    }

    func loadNext() async {
        await page.loadNext { relative(try await fetch(start + $0, LibraryFeed.tracks.pageSize)) }
    }

    /// 位置は飛んだ先から数えるので、件数も合わせないと終わりを過ぎて読み続ける。
    private func relative(_ result: QueryResult<MediaItem>) -> QueryResult<MediaItem> {
        var result = result
        result.totalRecordCount -= start
        return result
    }
}

struct TrackJumpPager: View {
    let jump: TrackJump

    var body: some View {
        let page = jump.page
        if let message = page.errorMessage {
            LoadErrorView(message: message) { await jump.loadNext() }
        } else if !page.isComplete, page.needsManualContinuation {
            Button("さらに読み込む") { Task { await jump.loadNext() } }
        } else if !page.isComplete {
            PaginationLoader(
                revision: page.revision, isLoading: { page.isLoading }, load: { await jump.loadNext() })
        }
    }
}
