import Foundation

@main
struct MediaPageCollectionTests {
    @MainActor static func main() async throws {
        let history = LibraryFeed.recentlyPlayedTracks.query(userID: "user", startIndex: 20)
        expect(history["includeItemTypes"] == "Audio" && history["sortBy"] == "DatePlayed")
        expect(history["filters"] == "IsPlayed" && history["startIndex"] == "20")
        let recent = LibraryFeed.recentlyAdded.query(userID: "user", startIndex: 40)
        expect(recent["sortBy"] == "DateCreated" && recent["sortOrder"] == "Descending")
        queriesTracksByName()
        try await tracksServerTotal()
        let collection = MediaPageCollection()
        var offsets: [Int] = []
        for _ in 0..<3 {
            await collection.loadNext { offset in
                offsets.append(offset)
                let end = min(offset + 100, 250)
                let entries = (offset..<end).map { "{\"id\":\"\($0)\"}" }.joined(separator: ",")
                return try decode("{\"items\":[\(entries)],\"totalRecordCount\":250}")
            }
        }
        expect(offsets == [0, 100, 200])
        expect(collection.items.count == 250 && collection.isComplete)
        await collection.loadNext { _ in fatalError("Fetched past end") }
        await collection.refresh { _ in try decode("{\"items\":[{\"id\":\"a\"}],\"totalRecordCount\":4}") }
        await collection.loadNext { offset in
            expect(offset == 1)
            return try decode("{\"items\":[{\"id\":\"a\"},{\"id\":\"b\"}],\"totalRecordCount\":4}")
        }
        enum Failure: Error { case offline }
        await collection.loadNext { offset in
            expect(offset == 3)
            throw Failure.offline
        }
        expect(collection.items.map(\.id) == ["a", "b"] && collection.errorMessage != nil)
        await collection.loadNext { offset in
            expect(offset == 3)
            return try decode("{\"items\":[{\"id\":\"c\"}],\"totalRecordCount\":4}")
        }
        expect(collection.isComplete && collection.items.count == 3)
        await collection.refresh { _ in throw Failure.offline }
        expect(collection.items.count == 3 && collection.isComplete)
        await collection.loadNext { offset in
            expect(offset == 0)
            return try decode("{\"items\":[{\"id\":\"refreshed\"}],\"totalRecordCount\":1}")
        }
        expect(collection.items.map(\.id) == ["refreshed"] && collection.errorMessage == nil)
        await collection.refresh { _ in
            collection.reset()
            return try decode("{\"items\":[{\"id\":\"stale\"}],\"totalRecordCount\":1}")
        }
        expect(collection.items.isEmpty && !collection.isLoading && !collection.isComplete)
        await collection.loadNext { _ in
            await collection.loadNext { _ in fatalError("Duplicate concurrent request") }
            throw CancellationError()
        }
        expect(collection.errorMessage == nil && collection.items.isEmpty)
        await collection.loadNext { _ in try decode("{\"items\":[{\"id\":\"a\"}],\"totalRecordCount\":10}") }
        let revision = collection.revision
        for offset in 1...3 {
            await collection.loadNext { start in
                expect(start == offset)
                return try decode("{\"items\":[{\"id\":\"a\"}],\"totalRecordCount\":10}")
            }
        }
        expect(collection.items.count == 1 && collection.revision == revision + 3)
        expect(!collection.isComplete && collection.needsManualContinuation)
        collection.reset()
        await collection.loadNext { _ in
            let cancelled = Task { @MainActor in
                await collection.refresh { _ in fatalError("Cancelled refresh fetched") }
            }
            cancelled.cancel()
            await cancelled.value
            return try decode("{\"items\":[{\"id\":\"active\"}],\"totalRecordCount\":1}")
        }
        expect(collection.items.map(\.id) == ["active"] && !collection.isLoading)
        print(
            "MediaPageCollection: 250 items, raw offsets, deduplication, retry, refresh, invalidation and cancellation passed"
        )
    }

    /// 曲の SortName は番号から始まるので、曲名順の一覧と索引の位置は Name で並べないと揃わない。
    private static func queriesTracksByName() {
        let feed = LibraryFeed.tracks.query(userID: "user", startIndex: 100)
        expect(feed["limit"] == "100" && feed["sortBy"] == "Name,SortName" && feed["sortOrder"] == "Ascending")
        expect(LibraryFeed.tracksQuery(userID: "user", startIndex: 100) == feed)
        let probe = LibraryFeed.tracksQuery(userID: "user", startIndex: 1250, limit: 1)
        expect(probe["startIndex"] == "1250" && probe["limit"] == "1")
        // 件数以外の条件が一覧と違うと、探した位置と表示する位置がずれる。
        for (key, value) in feed where key != "startIndex" && key != "limit" { expect(probe[key] == value, key) }
        expect(LibraryFeed.favoriteTracks.query(userID: "user", startIndex: 0)["sortBy"] == "SortName")
        expect(LibraryFeed.frequentlyPlayed.query(userID: "user", startIndex: 0)["sortBy"] == "PlayCount")
    }

    @MainActor private static func tracksServerTotal() async throws {
        let collection = MediaPageCollection()
        expect(collection.totalRecordCount == 0)
        await collection.loadNext { _ in try decode("{\"items\":[{\"id\":\"a\"}],\"totalRecordCount\":2500}") }
        expect(collection.totalRecordCount == 2500 && collection.items.count == 1)
        await collection.refresh { _ in try decode("{\"items\":[{\"id\":\"a\"}],\"totalRecordCount\":2400}") }
        expect(collection.totalRecordCount == 2400)
        // 申告が壊れていても、飛ぶ先の計算へ負の件数を渡さない。
        await collection.refresh { _ in try decode("{\"items\":[{\"id\":\"a\"}],\"totalRecordCount\":-1}") }
        expect(collection.totalRecordCount == 0)
        await collection.refresh { _ in try decode("{\"items\":[{\"id\":\"a\"}],\"totalRecordCount\":9}") }
        collection.reset()
        expect(collection.totalRecordCount == 0)
    }

    static func decode(_ json: String) throws -> QueryResult<MediaItem> {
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
