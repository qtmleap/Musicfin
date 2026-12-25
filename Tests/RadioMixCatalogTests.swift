import Foundation

@main
struct RadioMixCatalogTests {
    @MainActor static func main() async throws {
        let catalog = RadioMixCatalog()
        let seeds = try page("{\"items\":[{\"id\":\"s1\"},{\"id\":\"s2\"},{\"id\":\"s3\"}],\"totalRecordCount\":3}")
        let a = try page("{\"items\":[{\"id\":\"a\",\"type\":\"Audio\"}],\"totalRecordCount\":1}").items
        let b = try page("{\"items\":[{\"id\":\"b\",\"type\":\"Audio\"}],\"totalRecordCount\":1}").items
        var requested: [String] = []
        await catalog.loadNext(
            preferredSeed: nil, fetchSeeds: { _ in seeds },
            fetchMix: {
                requested.append($0)
                return a
            })
        enum Failure: Error { case offline }
        await catalog.loadNext(
            preferredSeed: nil, fetchSeeds: { _ in fatalError() },
            fetchMix: {
                requested.append($0)
                throw Failure.offline
            })
        expect(catalog.items.count == 1 && catalog.errorMessage != nil)
        await catalog.loadNext(
            preferredSeed: nil, fetchSeeds: { _ in fatalError() },
            fetchMix: {
                requested.append($0)
                return $0 == "s2" ? a : a + b
            })
        expect(requested == ["s1", "s2", "s2", "s3"])
        expect(catalog.items.map(\.id) == ["a", "b"])
        await catalog.loadNext(preferredSeed: nil, fetchSeeds: { _ in fatalError() }, fetchMix: { _ in fatalError() })
        expect(catalog.isComplete)
        catalog.reset()
        await catalog.loadNext(
            preferredSeed: nil, fetchSeeds: { _ in seeds },
            fetchMix: { _ in
                catalog.reset()
                return a
            })
        expect(catalog.items.isEmpty && !catalog.isLoading)
        catalog.reset()
        let moreSeeds = try page(
            "{\"items\":[{\"id\":\"s1\"},{\"id\":\"s2\"},{\"id\":\"s3\"},{\"id\":\"s4\"}],\"totalRecordCount\":4}")
        await catalog.loadNext(preferredSeed: nil, fetchSeeds: { _ in moreSeeds }, fetchMix: { _ in [] })
        expect(catalog.items.isEmpty && catalog.needsManualContinuation && !catalog.isComplete)
        await catalog.loadNext(
            preferredSeed: nil, fetchSeeds: { _ in fatalError() },
            fetchMix: { seed in
                expect(seed == "s4")
                return a
            })
        expect(catalog.items.map(\.id) == ["a"])
        try await prioritizesPreferredSeed()
        try await retriesFailedSeedFirst()
        try await excludesNonAudio()
        try await handlesCancellation()
        try await reusesAfterReset()
        print(
            "RadioMixCatalog: priority, deduplication, retry, filtering, cancellation, reset and exhaustion passed")
    }

    /// 優先する種は一覧より先に使い、一覧に同じ曲が出てきても二度は使わない。
    @MainActor private static func prioritizesPreferredSeed() async throws {
        let catalog = RadioMixCatalog()
        let seeds = try seedPage(["s1", "s2", "s3"])
        let preferred = seeds.items[1]
        var seedRequests = 0
        var requested: [String] = []
        for _ in 0..<4 {
            await catalog.loadNext(
                preferredSeed: preferred,
                fetchSeeds: { _ in
                    seedRequests += 1
                    return seeds
                },
                fetchMix: {
                    requested.append($0)
                    // 種が違っても同じ曲が返るので、重複は落ちる。
                    return try audio(["common", "from-" + $0])
                })
            if requested.count == 1 {
                expect(seedRequests == 0, "The preferred seed waited for the seed list")
            }
        }
        expect(requested == ["s2", "s1", "s3"], "\(requested)")
        expect(seedRequests == 1)
        expect(catalog.items.map(\.id) == ["common", "from-s2", "from-s1", "from-s3"])
        expect(catalog.isComplete && !catalog.needsManualContinuation)
    }

    /// 失敗した種は、後から来た優先の種や一覧の次の種より先に取り直す。
    @MainActor private static func retriesFailedSeedFirst() async throws {
        let seeds = try seedPage(["s1", "s2"])
        let extra = try seedPage(["p", "q"]).items
        for preferredFails in [true, false] {
            let catalog = RadioMixCatalog()
            let failed = preferredFails ? "p" : "s1"
            var requested: [String] = []
            await catalog.loadNext(
                preferredSeed: preferredFails ? extra[0] : nil, fetchSeeds: { _ in seeds },
                fetchMix: {
                    requested.append($0)
                    throw Offline()
                })
            expect(catalog.errorMessage != nil && catalog.items.isEmpty && !catalog.isLoading)
            for _ in 0..<2 {
                await catalog.loadNext(
                    preferredSeed: extra[1], fetchSeeds: { _ in seeds },
                    fetchMix: {
                        requested.append($0)
                        return try audio(["from-" + $0])
                    })
            }
            expect(requested == [failed, failed, "q"], "\(requested)")
            expect(catalog.errorMessage == nil)
            expect(catalog.items.map(\.id) == ["from-" + failed, "from-q"])
        }
    }

    @MainActor private static func excludesNonAudio() async throws {
        let catalog = RadioMixCatalog()
        let others = try page(
            "{\"items\":[{\"id\":\"album\",\"type\":\"MusicAlbum\"},"
                + "{\"id\":\"artist\",\"type\":\"MusicArtist\"},{\"id\":\"list\",\"type\":\"Playlist\"},"
                + "{\"id\":\"new\",\"type\":\"Video\"},{\"id\":\"none\"}]}"
        ).items
        let seeds = try seedPage(["s1", "s2"])
        var requested: [String] = []
        await catalog.loadNext(
            preferredSeed: nil, fetchSeeds: { _ in seeds },
            fetchMix: {
                requested.append($0)
                return $0 == "s1" ? others : try others + audio(["track"])
            })
        // 曲が 1 つも無い応答では止まらず、次の種へ進む。
        expect(requested == ["s1", "s2"], "\(requested)")
        expect(catalog.items.map(\.id) == ["track"], "\(catalog.items.map(\.id))")
    }

    @MainActor private static func handlesCancellation() async throws {
        let catalog = RadioMixCatalog()
        let seeds = try seedPage(["s1", "s2"])
        let late = try audio(["late"])
        let (started, didStart) = AsyncStream.makeStream(of: Void.self)
        let (release, open) = AsyncStream.makeStream(of: Void.self)
        let task = Task {
            await catalog.loadNext(
                preferredSeed: nil, fetchSeeds: { _ in seeds },
                fetchMix: { _ in
                    didStart.yield()
                    // 取り消しを無視して応答する通信を再現するため、別のタスクで待つ。
                    await Task.detached { for await _ in release { break } }.value
                    return late
                })
        }
        for await _ in started { break }
        expect(catalog.isLoading)
        // 取得中の呼び出しは、何も要求せずに戻る。
        await catalog.loadNext(preferredSeed: nil, fetchSeeds: { _ in fatalError() }, fetchMix: { _ in fatalError() })
        task.cancel()
        open.yield()
        await task.value
        expect(catalog.items.isEmpty && catalog.errorMessage == nil && !catalog.isLoading)

        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await catalog.loadNext(
                preferredSeed: nil, fetchSeeds: { _ in fatalError() }, fetchMix: { _ in fatalError() })
        }
        await cancelled.value
        expect(!catalog.isLoading)

        await catalog.loadNext(
            preferredSeed: nil, fetchSeeds: { _ in fatalError() }, fetchMix: { _ in throw CancellationError() })
        expect(catalog.errorMessage == nil && !catalog.isLoading)

        var requested: [String] = []
        await catalog.loadNext(
            preferredSeed: nil, fetchSeeds: { _ in fatalError() },
            fetchMix: {
                requested.append($0)
                return late
            })
        expect(requested == ["s1"], "A cancelled seed was skipped: \(requested)")
        expect(catalog.items.map(\.id) == ["late"])
    }

    @MainActor private static func reusesAfterReset() async throws {
        let catalog = RadioMixCatalog()
        let seeds = try seedPage(["s1"])
        let preferred = try seedPage(["p"]).items[0]
        var requested: [String] = []
        var offsets: [Int] = []
        for round in 0..<2 {
            for _ in 0..<3 {
                await catalog.loadNext(
                    preferredSeed: preferred,
                    fetchSeeds: {
                        offsets.append($0)
                        return seeds
                    },
                    fetchMix: {
                        requested.append($0)
                        return try audio(["\(round)-\($0)"])
                    })
            }
            expect(catalog.isComplete)
            expect(catalog.items.map(\.id) == ["\(round)-p", "\(round)-s1"])
            catalog.reset()
            expect(catalog.items.isEmpty && !catalog.isComplete && !catalog.isLoading)
            expect(catalog.errorMessage == nil && !catalog.needsManualContinuation)
        }
        expect(requested == ["p", "s1", "p", "s1"], "\(requested)")
        expect(offsets == [0, 0], "Seed paging did not restart: \(offsets)")

        // 失敗して残った種は、作り直した後へ持ち越さない。
        await catalog.loadNext(preferredSeed: preferred, fetchSeeds: { _ in seeds }, fetchMix: { _ in throw Offline() })
        catalog.reset()
        await catalog.loadNext(
            preferredSeed: nil, fetchSeeds: { _ in seeds },
            fetchMix: {
                expect($0 == "s1", "A failed seed survived reset: \($0)")
                return []
            })
        expect(catalog.items.isEmpty)
    }

    private struct Offline: Error {}

    private static func seedPage(_ ids: [String]) throws -> QueryResult<MediaItem> {
        let items = ids.map { "{\"id\":\"\($0)\",\"type\":\"Audio\"}" }.joined(separator: ",")
        return try page("{\"items\":[\(items)],\"totalRecordCount\":\(ids.count)}")
    }

    private static func audio(_ ids: [String]) throws -> [MediaItem] { try seedPage(ids).items }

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
