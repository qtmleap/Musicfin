import Foundation
import Observation

/// 検索の待機・取消・再試行を画面から切り離し、時計と通信を差し替えて競合を検証できるようにする。
///
/// 実行の寿命は持たない。入力変更と画面離脱での取り消しは、呼び出し側の `.task(id:)` に任せる。
@MainActor @Observable
final class SearchModel {
    typealias Search = @MainActor (_ term: String, _ client: JellyfinClient?) async throws -> [MediaItem]
    typealias Sleep = @MainActor (Duration) async throws -> Void

    /// 入力のたびに通信しないための待ち時間。
    private static let debounce: Duration = .milliseconds(300)

    private(set) var results: [MediaItem] = []
    private(set) var isSearching = false
    private(set) var errorMessage: String?
    /// `.task(id:)` に含め、同じ語句のまま検索をやり直させる。
    private(set) var retryGeneration = 0

    /// 取り消しが届かない通信でも、後から始まった入力の状態を上書きさせないための世代。
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var runningQuery: String?
    @ObservationIgnored private let search: Search
    @ObservationIgnored private let sleep: Sleep

    init(
        search: @escaping Search = SearchModel.searchServer,
        sleep: @escaping Sleep = { try await Task.sleep(for: $0) }
    ) {
        self.search = search
        self.sleep = sleep
    }

    static func term(for query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func searchServer(term: String, client: JellyfinClient?) async throws -> [MediaItem] {
        guard let client else { throw JellyfinError.missingCredentials }
        return try await client.search(term: term).items
    }

    func queryChanged(_ query: String) {
        // `.task` が先に始まっていた場合に、その実行まで古い扱いにしない。
        if query != runningQuery {
            generation += 1
            runningQuery = nil
        }
        // 古い語句の結果を新しい検索結果と誤認させないため、入力変更時に消す。
        results = []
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
        generation += 1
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
            let found = try await search(term, client())
            guard isCurrent(requested) else { return }
            results = found
        } catch {
            if isCurrent(requested) { errorMessage = error.localizedDescription }
        }
    }

    private func isCurrent(_ requested: Int) -> Bool {
        !Task.isCancelled && requested == generation
    }
}
