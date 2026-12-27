import SwiftUI

nonisolated extension ArtworkRequest {
    /// 認証情報は送信ヘッダーだけへ置き、URL・ファイル名・ログには含めない。
    init?(item: MediaItem?, client: JellyfinClient?, size: CGFloat) {
        guard let item, let client, let url = client.artworkURL(for: item, maxSize: Int(size)) else { return nil }
        // トークンは再ログインで変わるが、画像は利用者とサーバーが同じなら使い回せる。
        let scope = client.userID.map { "\(client.serverURL.absoluteString)|\($0)" }
        self.init(
            url: url, authorization: client.authorizationHeader, cacheScope: scope,
            offlineItemID: item.artworkSource?.itemID)
    }
}

/// 先読みをやり直す条件。`body` のたびに要求を組み立てない（URL の組み立てとハッシュが件数分走る）よう、
/// 要求の元になる値だけを持つ。
private nonisolated struct ArtworkPrefetchKey: Equatable {
    let items: [MediaItem]
    /// サーバー・利用者・トークンのどれが変わっても要求の中身が変わる。未ログインからの切り替えも拾う。
    let client: JellyfinClient?
    let size: Int

    static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.size == rhs.size, lhs.client == rhs.client else { return false }
        // 同じ配列なら `==` は中身を辿らずに終わる。違う場合も、お気に入りなど画像に無関係な変化では
        // やり直さないよう、作品と画像タグだけを比べる。
        return lhs.items == rhs.items
            || lhs.items.elementsEqual(rhs.items) {
                guard let left = $0.artworkSource, let right = $1.artworkSource else { return false }
                return left == right
            }
    }
}

/// セルの生成に依存せず、受信済みの一覧だけを少数ずつ温める。
private struct ArtworkPrefetchModifier: ViewModifier {
    let items: [MediaItem]
    let size: CGFloat
    @Environment(AuthStore.self) private var auth

    func body(content: Content) -> some View {
        let key = ArtworkPrefetchKey(items: items, client: auth.client, size: Int(size))
        content.task(id: key) {
            let requests = key.items.compactMap {
                ArtworkRequest(item: $0, client: key.client, size: CGFloat(key.size))
            }
            await ArtworkDataStore.shared.prefetch(requests)
        }
    }
}

extension View {
    func prefetchArtwork(_ items: [MediaItem], size: CGFloat) -> some View {
        modifier(ArtworkPrefetchModifier(items: items, size: size))
    }
}
