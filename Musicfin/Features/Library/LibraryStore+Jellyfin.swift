import Foundation

// 通信層への依存をこのファイルに閉じ込め、`LibraryStore` 本体を `JellyfinClient` 無しで検証できるようにする。
nonisolated extension JellyfinClient: LibraryDataSource {
    func fetchFeed(_ feed: LibraryFeed, userID: String, startIndex: Int) async throws -> QueryResult<MediaItem> {
        try await get("/Items", query: feed.query(userID: userID, startIndex: startIndex))
    }
}

extension LibraryStore {
    func configure(client: JellyfinClient?) {
        configure(
            dataSource: client,
            accountKey: client.map {
                LibraryAccountKey(
                    serverURL: $0.serverURL, deviceID: $0.deviceID, userID: $0.userID, accessToken: $0.accessToken)
            })
    }
}
