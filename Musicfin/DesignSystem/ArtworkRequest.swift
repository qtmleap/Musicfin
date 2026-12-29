import CryptoKit
import Foundation

/// 表示と先読みで同じ画像寸法を使い、細かなセル幅の違いを別ダウンロードにしない。
nonisolated struct ArtworkRequest: Hashable, Sendable {
    let url: URL
    let authorization: String?
    /// ダウンロード済みの画像を探すための ID。圏外では、保存した曲の画像をこれで引き当てる。
    let offlineItemID: String?
    /// 端末にある画像だけで済ませる要求か。ダウンロード済みの画面は、画像が欠けていても通信させない。
    /// 保存した画像は通信する要求と共有するので、`storageKey` には含めない。
    var cacheOnly = false
    private let authorizationScope: String

    /// - Parameters:
    ///   - cacheScope: 利用者を表す値。トークンの更新で保存済みの画像が無駄にならないよう、認証の代わりに使う。
    ///   - offlineItemID: 省くと、認証付きの要求に限って URL から読み取る。ロック画面のように URL しか持たない
    ///     経路でも、圏外で画像を出せるようにする。
    init(url: URL, authorization: String? = nil, cacheScope: String? = nil, offlineItemID: String? = nil) {
        self.url = Self.canonicalURL(url)
        self.authorization = authorization
        self.offlineItemID = offlineItemID ?? (authorization == nil ? nil : Self.primaryImageItemID(in: url))
        authorizationScope =
            cacheScope.map { Self.digest("account:" + $0) }
            ?? authorization.map { Self.digest("authorized:" + $0) } ?? "anonymous"
    }

    /// `init?(item:client:size:)` が返す値へ、そのまま続けて指定できるようにする。
    func restrictedToCache(_ cacheOnly: Bool) -> Self {
        var request = self
        request.cacheOnly = cacheOnly
        return request
    }

    /// 認証が切り替わったときに古い画像も共有要求も渡さず、保存名には資格情報を残さない。
    var storageKey: String { Self.digest(authorizationScope + "\n" + url.absoluteString) }

    /// 解像度だけの切り替えでは表示中の画像を保ち、別作品や新しいタグでは古い絵を消す。
    var sourceKey: String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return Self.digest(authorizationScope + "\n" + url.absoluteString)
        }
        components.queryItems = components.queryItems?.filter { $0.name != "maxWidth" && $0.name != "maxHeight" }
        return Self.digest(authorizationScope + "\n" + (components.string ?? url.absoluteString))
    }

    var urlRequest: URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        return request
    }

    /// `/Items/<ID>/Images/Primary` の ID。背景画像などは保存していないので対象にしない。
    private static func primaryImageItemID(in url: URL) -> String? {
        let segments = url.pathComponents.suffix(4)
        guard segments.count == 4, segments.first == "Items", segments.suffix(2) == ["Images", "Primary"] else {
            return nil
        }
        return segments.dropFirst().first
    }

    private static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func canonicalURL(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            var query = components.queryItems
        else { return url }
        for index in query.indices where query[index].name == "maxWidth" || query[index].name == "maxHeight" {
            guard let text = query[index].value, let pixels = Int(text), pixels > 0 else { continue }
            // JellyfinClient が渡す値は既に画素数。行・一覧・大画像の 3 段へ切り上げる。
            let bucket = [288, 960, 1800].first { $0 >= pixels } ?? pixels
            query[index].value = String(bucket)
        }
        components.queryItems = query.sorted { $0.name < $1.name }
        return components.url ?? url
    }
}

nonisolated enum ArtworkFailure: Error, Equatable, Sendable {
    case http(Int)
    case transport(Int)
    case invalidImage
    /// 端末だけを探す要求で、画像が無かった。
    case notCached

    var isRetryable: Bool {
        switch self {
        case .http(let status): status == 408 || status == 429 || (500..<600).contains(status)
        case .transport(let code):
            [
                URLError.timedOut.rawValue, URLError.notConnectedToInternet.rawValue,
                URLError.networkConnectionLost.rawValue, URLError.cannotConnectToHost.rawValue,
                URLError.cannotFindHost.rawValue, URLError.dnsLookupFailed.rawValue,
            ].contains(code)
        case .invalidImage, .notCached: false
        }
    }
}
