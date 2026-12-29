import Foundation
import Observation

/// 表示上の重複除去で取得位置がずれないよう、サーバーの件数を別に保持する。
@MainActor @Observable
final class MediaPageCollection {
    private(set) var items: [MediaItem] = []
    private(set) var isLoading = false
    private(set) var isComplete = false
    private(set) var hasLoaded = false
    private(set) var revision = 0
    /// サーバーが申告した全体の件数。まだ読んでいない範囲へ飛ぶときの上限に使う。
    private(set) var totalRecordCount = 0
    private(set) var needsManualContinuation = false
    private var duplicatePages = 0
    private(set) var errorMessage: String?
    /// 次に読むサーバー上の位置。実際より手前を指すのは重複除去で吸収できるが、先を指すと曲が欠けるので、
    /// 所属が変わりうる間は必ず手前へ寄せる。先頭付近では一時的に負になる。
    private var nextIndex = 0
    /// サーバーの一覧に残っているか確定していない項目の数と、変更が始まった回数。
    private var pendingMemberships = 0
    private var membershipRevision = 0
    private var generation = 0
    private var failedRefresh = false

    func reset() {
        generation += 1
        revision += 1
        duplicatePages = 0
        needsManualContinuation = false
        items = []
        totalRecordCount = 0
        nextIndex = 0
        pendingMemberships = 0
        isLoading = false
        isComplete = false
        hasLoaded = false
        errorMessage = nil
        failedRefresh = false
    }

    func loadNext(fetch: (Int) async throws -> QueryResult<MediaItem>) async {
        guard !isLoading else { return }
        if errorMessage != nil, failedRefresh {
            await refresh(fetch: fetch)
        } else if !isComplete {
            await request(refresh: false, fetch: fetch)
        }
    }

    func refresh(fetch: (Int) async throws -> QueryResult<MediaItem>) async {
        guard !Task.isCancelled else { return }
        generation += 1
        await request(refresh: true, fetch: fetch)
    }

    private func request(refresh: Bool, fetch: (Int) async throws -> QueryResult<MediaItem>) async {
        guard !Task.isCancelled else { return }
        let token = generation
        isLoading = true
        errorMessage = nil
        defer { if generation == token { isLoading = false } }
        do {
            var page: QueryResult<MediaItem>
            var offset: Int
            var uncertain: Int
            var membership: Int
            repeat {
                membership = membershipRevision
                uncertain = pendingMemberships
                offset = refresh ? 0 : max(0, nextIndex)
                page = try await fetch(offset)
                try Task.checkCancellation()
                // アカウント変更や更新前の応答を、新しい一覧へ混ぜない。
                guard token == generation else { return }
                // 待つ間に所属の変更が始まると、送った位置が応答時点では先へずれていた恐れがあるので読み直す。
            } while membership != membershipRevision
            if refresh {
                items = []
                duplicatePages = 0
            }
            var known = Set(items.map(\.id))
            let unique = page.items.filter { known.insert($0.id).inserted }
            items.append(contentsOf: unique)
            duplicatePages = unique.isEmpty && !page.items.isEmpty ? duplicatePages + 1 : 0
            needsManualContinuation = duplicatePages >= 3
            revision += 1
            // 終端は応答時点の位置と件数で決め、続きの位置だけを未確定の件数分手前へ寄せる。
            let end = offset + page.items.count
            nextIndex = end - uncertain
            totalRecordCount = max(0, page.totalRecordCount)
            isComplete = end >= page.totalRecordCount || page.items.isEmpty
            hasLoaded = true
            failedRefresh = false
        } catch {
            guard token == generation, !(error is CancellationError), !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
            failedRefresh = refresh
        }
    }

    /// 一覧の条件に関わる変更（お気に入りの切り替え）を送り始めた。確定するまで一覧に無いものとして数える。
    func membershipChangeBegan() {
        pendingMemberships += 1
        membershipRevision += 1
        nextIndex -= 1
    }

    /// 変更が確定した。サーバーの一覧に残ると分かったときだけ位置を戻す。
    func membershipChangeSettled(isMember: Bool) {
        pendingMemberships -= 1
        if isMember { nextIndex += 1 }
    }

    /// 取得済みの一覧に、今しがた加わった項目を足す。取り直すと読み込んだ続きが捨てられる。
    /// `nextIndex` はサーバー上の位置なので触らない。手前に入っていても、次の応答の重複として除かれる。
    func insertMember(_ item: MediaItem) {
        guard hasLoaded, !items.contains(where: { $0.id == item.id }) else { return }
        let index = items.firstIndex {
            item.displayName.localizedStandardCompare($0.displayName) == .orderedAscending
        }
        items.insert(item, at: index ?? items.endIndex)
    }

    func updateFavorite(_ value: Bool, itemID: String) {
        guard let index = items.firstIndex(where: { $0.id == itemID }) else { return }
        var data = items[index].userData ?? UserItemData()
        data.isFavorite = value
        items[index].userData = data
    }
}

// MARK: - `LibraryStore` と共有する部品

// 単体テストはソースを 1 つずつ指定して組み立てる。`MediaItem` だけに依存する部品はここへ置き、
// `LibraryStore` 本体を 400 行に収める。

/// 取得結果がどのアカウントのものかを見分ける値。どれか一つでも変われば中身を持ち越さない。
nonisolated struct LibraryAccountKey: Equatable, Sendable {
    let serverURL: URL
    let deviceID: String
    let userID: String?
    let accessToken: String?
}

/// 並列取得の結果を一覧の並びへ戻すための添字付きの箱。
/// タスクグループの外へ渡るので `MainActor` から切り離しておく。
nonisolated struct IndexedTracks: Sendable {
    let index: Int
    let tracks: [MediaItem]
}

/// ストアに溜めず、画面が必要なときだけ取りに行く問い合わせ。
nonisolated protocol LibraryBrowsing: Sendable {
    func fetchMusicGenres() async throws -> [MediaItem]
    func fetchAlbums(genreID: String) async throws -> [MediaItem]
    func fetchArtistTracks(artistID: String) async throws -> [MediaItem]
    func fetchRandomTracks(limit: Int, favoriteOnly: Bool) async throws -> [MediaItem]
    func searchTracks(query: String, favoriteOnly: Bool, limit: Int) async throws -> [MediaItem]
    func searchTracksPage(query: String, favoriteOnly: Bool, startIndex: Int, limit: Int) async throws
        -> QueryResult<MediaItem>
    func searchAlbumsPage(query: String, startIndex: Int, limit: Int) async throws -> QueryResult<MediaItem>
    /// 曲名順の全曲のうち、指定した位置からの一部。
    func fetchTracksPage(startIndex: Int, limit: Int) async throws -> QueryResult<MediaItem>
}

/// 接続先がその問い合わせを持たない。
nonisolated struct LibraryRequestUnsupported: Error {}

// 空の結果を既定にすると、実装の取り違えが「該当なし」に化けるので失敗にする。
nonisolated extension LibraryBrowsing {
    func fetchMusicGenres() async throws -> [MediaItem] { throw LibraryRequestUnsupported() }
    func fetchAlbums(genreID: String) async throws -> [MediaItem] { throw LibraryRequestUnsupported() }
    func fetchArtistTracks(artistID: String) async throws -> [MediaItem] { throw LibraryRequestUnsupported() }
    func fetchRandomTracks(limit: Int, favoriteOnly: Bool) async throws -> [MediaItem] {
        throw LibraryRequestUnsupported()
    }
    func searchTracks(query: String, favoriteOnly: Bool, limit: Int) async throws -> [MediaItem] {
        throw LibraryRequestUnsupported()
    }
    func searchTracksPage(query: String, favoriteOnly: Bool, startIndex: Int, limit: Int) async throws
        -> QueryResult<MediaItem>
    {
        throw LibraryRequestUnsupported()
    }
    func searchAlbumsPage(query: String, startIndex: Int, limit: Int) async throws -> QueryResult<MediaItem> {
        throw LibraryRequestUnsupported()
    }
    func fetchTracksPage(startIndex: Int, limit: Int) async throws -> QueryResult<MediaItem> {
        throw LibraryRequestUnsupported()
    }
}

nonisolated extension MediaItem {
    /// 再生回数などの他の利用状況は残し、お気に入りだけを差し替える。
    func settingFavorite(_ value: Bool) -> MediaItem {
        var copy = self
        copy.userData = userData ?? UserItemData()
        copy.userData?.isFavorite = value
        return copy
    }
}

nonisolated extension [MediaItem] {
    /// ディスク→トラック番号→曲名の順。問い合わせに `sortBy` を付けても従わないサーバーがあるので、
    /// 受け取った側でも整える。番号のない曲は同じディスクの末尾へ送る。先頭に来ると番号の付いた曲を押しのけてしまう。
    func inAlbumOrder() -> [MediaItem] {
        sorted { lhs, rhs in
            let leftDisc = lhs.parentIndexNumber ?? 1
            let rightDisc = rhs.parentIndexNumber ?? 1
            if leftDisc != rightDisc { return leftDisc < rightDisc }
            let leftIndex = lhs.indexNumber ?? .max
            let rightIndex = rhs.indexNumber ?? .max
            if leftIndex != rightIndex { return leftIndex < rightIndex }
            return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
        }
    }
}
