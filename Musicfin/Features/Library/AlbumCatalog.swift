import Foundation
import Observation

/// ジャンルを途中のページだけで確定しないよう、一覧の取得完了を保持する。
@MainActor @Observable
final class AlbumCatalog {
    private(set) var items: [MediaItem] = []
    private(set) var isLoading = false
    private(set) var isComplete = false
    private(set) var errorMessage: String?
    private(set) var revision = 0
    private(set) var needsManualContinuation = false
    private var duplicatePages = 0
    private var nextIndex = 0

    /// 一覧の描画は行ごとにジャンルを引くので、取得のたびに一度だけ集約して持つ。
    private(set) var genres: [String] = []
    private var albumsByGenre: [String: [MediaItem]] = [:]

    func albums(in genre: String) -> [MediaItem] { albumsByGenre[genre] ?? [] }

    func loadNext(fetch: (Int) async throws -> QueryResult<MediaItem>) async {
        await requestPage(reset: false, fetch: fetch)
    }

    func refresh(fetch: (Int) async throws -> QueryResult<MediaItem>) async {
        while isLoading {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
        await requestPage(reset: true, fetch: fetch)
    }

    private func requestPage(reset: Bool, fetch: (Int) async throws -> QueryResult<MediaItem>) async {
        guard !isLoading, reset || !isComplete, !Task.isCancelled else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let page = try await fetch(reset ? 0 : nextIndex)
            try Task.checkCancellation()
            // 更新に失敗したときは、直前まで見えていた一覧を残す。
            if reset {
                items = []
                nextIndex = 0
                duplicatePages = 0
            }
            var known = Set(items.map(\.id))
            let unique = page.items.filter { known.insert($0.id).inserted }
            items.append(contentsOf: unique)
            duplicatePages = unique.isEmpty && !page.items.isEmpty ? duplicatePages + 1 : 0
            needsManualContinuation = duplicatePages >= 3
            revision += 1
            // 重複を除いた表示件数ではなく、サーバーから受け取った件数で次の位置を決める。
            nextIndex += page.items.count
            isComplete = nextIndex >= page.totalRecordCount || page.items.isEmpty
            indexGenres()
        } catch {
            if !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }

    /// 途中の分類は見せないので、未完了のあいだは空にする。
    private func indexGenres() {
        var grouped: [String: [MediaItem]] = [:]
        for album in isComplete ? items : [] {
            // 空白違いで同じ名前になる値が 1 枚に並んでいても、同じ区分へ二度は入れない。
            let names = Set((album.genres ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            for name in names where !name.isEmpty { grouped[name, default: []].append(album) }
        }
        albumsByGenre = grouped
        genres = grouped.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func loadAll(fetch: (Int) async throws -> QueryResult<MediaItem>) async {
        while !isComplete, !Task.isCancelled {
            if isLoading {
                // 別タブの取得完了を待ち、同じページを二重に要求しない。
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                continue
            }
            await loadNext(fetch: fetch)
            if errorMessage != nil { return }
        }
    }
}
