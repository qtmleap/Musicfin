import Foundation

@main
struct AlbumCatalogTests {
    @MainActor static func main() async throws {
        let catalog = AlbumCatalog()
        let first = try page(
            """
            {"items":[{"id":"a","genres":["Rock","Jazz"]}],"totalRecordCount":2,"startIndex":0}
            """)
        let second = try page(
            """
            {"items":[{"id":"b","genres":["Rock"," "]}],"totalRecordCount":2,"startIndex":1}
            """)
        await catalog.loadNext { start in
            expect(start == 0)
            return first
        }
        expect(catalog.items.count == 1)
        expect(!catalog.isComplete && catalog.genres.isEmpty)
        enum Failure: Error { case offline }
        await catalog.loadAll { _ in throw Failure.offline }
        expect(catalog.errorMessage != nil && !catalog.isComplete)
        expect(catalog.items.count == 1 && catalog.genres.isEmpty)
        await catalog.loadAll { start in
            expect(start == 1)
            return second
        }
        expect(catalog.isComplete && catalog.errorMessage == nil)
        expect(catalog.genres == ["Jazz", "Rock"])
        expect(catalog.albums(in: "Rock").count == 2)
        expect(catalog.albums(in: "Jazz").map(\.id) == ["a"])
        await catalog.loadNext { _ in fatalError("Completed catalog fetched again") }
        await catalog.refresh { start in
            expect(start == 0)
            return first
        }
        expect(catalog.items.map(\.id) == ["a"] && !catalog.isComplete)
        expect(catalog.genres.isEmpty)
        await catalog.refresh { _ in throw Failure.offline }
        expect(catalog.items.map(\.id) == ["a"] && catalog.errorMessage != nil)
        await catalog.loadAll { start in
            expect(start == 1)
            return second
        }
        expect(catalog.isComplete)
        await catalog.refresh { _ in throw Failure.offline }
        expect(catalog.isComplete && catalog.items.count == 2 && catalog.errorMessage != nil)
        await catalog.refresh { start in
            expect(start == 0)
            return first
        }
        expect(!catalog.isComplete && catalog.items.count == 1 && catalog.errorMessage == nil)
        let empty = AlbumCatalog()
        await empty.loadAll { _ in try page("{\"items\":[],\"totalRecordCount\":0}") }
        expect(empty.isComplete && empty.genres.isEmpty)
        let duplicateCatalog = AlbumCatalog()
        let repeated = try page("{\"items\":[{\"id\":\"same\"}],\"totalRecordCount\":10}")
        for _ in 0..<4 { await duplicateCatalog.loadNext { _ in repeated } }
        expect(duplicateCatalog.items.count == 1 && duplicateCatalog.revision == 4)
        expect(duplicateCatalog.needsManualContinuation && !duplicateCatalog.isComplete)
        try await verifyGenreIndex()
        print("AlbumCatalog: pagination, hidden partial genres, retry, grouping, empty and completion passed")
    }

    /// 集約済みの値が、一覧から都度計算した結果と一致することを確かめる。
    @MainActor static func verifyGenreIndex() async throws {
        let catalog = AlbumCatalog()
        let first = try page(
            """
            {"items":[{"id":"a","genres":[" Rock ","Rock","jazz",""]},{"id":"b"}],"totalRecordCount":4}
            """)
        let second = try page(
            """
            {"items":[{"id":"c","genres":["Pop 10","Pop 2","Rock\\n"]},{"id":"d","genres":["jazz","  "]}],
             "totalRecordCount":4}
            """)
        await catalog.loadNext { _ in first }
        expect(catalog.genres.isEmpty && catalog.albums(in: "Rock").isEmpty, "partial genres leaked")
        await catalog.loadNext { _ in second }
        expectIndex(catalog)
        expect(catalog.genres == ["jazz", "Pop 2", "Pop 10", "Rock"])
        expect(catalog.albums(in: "Rock").map(\.id) == ["a", "c"], "trimmed duplicates must list an album once")

        let replacement = try page("{\"items\":[{\"id\":\"e\",\"genres\":[\"Soul\"]}],\"totalRecordCount\":1}")
        await catalog.refresh { _ in replacement }
        expectIndex(catalog)
        expect(catalog.genres == ["Soul"] && catalog.albums(in: "Rock").isEmpty, "stale genres after refresh")
    }

    @MainActor static func expectIndex(_ catalog: AlbumCatalog) {
        func trimmed(_ item: MediaItem) -> [String] {
            (item.genres ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        let names = Set(catalog.items.flatMap(trimmed).filter { !$0.isEmpty })
        expect(catalog.genres == names.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        for name in names {
            expect(catalog.albums(in: name) == catalog.items.filter { trimmed($0).contains(name) }, name)
        }
    }

    static func page(_ json: String) throws -> QueryResult<MediaItem> {
        try JSONDecoder().decode(QueryResult<MediaItem>.self, from: Data(json.utf8))
    }
}

/// `assert` は `-O` で消えて検証が素通りするため、最適化に関係なく失敗させる。
private nonisolated func expect(
    _ condition: @autoclosure () -> Bool, _ message: String = "", file: StaticString = #fileID, line: UInt = #line
) {
    guard !condition() else { return }
    FileHandle.standardError.write(Data("\(file):\(line): expectation failed \(message)\n".utf8))
    exit(1)
}
