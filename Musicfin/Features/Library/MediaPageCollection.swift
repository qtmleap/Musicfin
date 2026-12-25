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

    func updateFavorite(_ value: Bool, itemID: String) {
        guard let index = items.firstIndex(where: { $0.id == itemID }) else { return }
        var data = items[index].userData ?? UserItemData()
        data.isFavorite = value
        items[index].userData = data
    }
}
