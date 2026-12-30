import Foundation

nonisolated extension JellyfinClient {
    /// 曲を 1 つのファイルとして受け取る要求。
    ///
    /// AVPlayer と違って自分でヘッダーを付けられるので、トークンを URL に載せない。URL はログや履歴に残りやすい。
    func audioDownloadRequest(itemID: String, quality: DownloadQuality, allowsCellular: Bool) throws -> URLRequest {
        guard accessToken != nil, let userID else { throw JellyfinError.missingCredentials }
        let itemID = try Self.pathSegment(itemID)
        let target: URL?
        if let bitrate = quality.bitrate {
            // HLS は細切れのファイルになり保存に向かないので、1 本の m4a として流させる。
            target = url(
                "/Audio/\(itemID)/universal",
                query: [
                    "userId": userID,
                    "deviceId": deviceID,
                    // 上限以下の AAC は変換せずに受け取り、サーバーの負荷と音の劣化を避ける。
                    "container": "m4a|aac,aac",
                    "transcodingContainer": "m4a",
                    "transcodingProtocol": "http",
                    "audioCodec": "aac",
                    "maxStreamingBitrate": String(bitrate),
                    "audioBitRate": String(bitrate),
                    "enableRedirection": "true",
                    "enableRemoteMedia": "false",
                ])
        } else {
            target = url("/Items/\(itemID)/Download")
        }
        guard let target else { throw JellyfinError.invalidServerURL }
        var request = authorizedRequest(target, accept: "audio/*, */*")
        DownloadNetworkPolicy(allowsCellular: allowsCellular).apply(to: &request)
        return request
    }

    /// 保存する曲に添える画像の要求。圏外でも全画面の再生画面に使えるよう、大きめの 1 枚だけを取る。
    /// - Parameters:
    ///   - maxSize: 画素数。画面の倍率は掛けない。
    ///   - allowsCellular: 渡し忘れてもモバイル通信を使わないよう、既定では許可しない。
    func artworkDownloadRequest(
        itemID: String, tag: String?, maxSize: Int = 960, allowsCellular: Bool = false
    ) -> URLRequest? {
        guard let itemID = try? Self.pathSegment(itemID),
            let url = url(
                "/Items/\(itemID)/Images/Primary",
                query: ["tag": tag, "maxWidth": String(maxSize), "maxHeight": String(maxSize), "quality": "90"])
        else { return nil }
        var request = authorizedRequest(url, accept: "image/*")
        DownloadNetworkPolicy(allowsCellular: allowsCellular).apply(to: &request)
        return request
    }

    private func authorizedRequest(_ url: URL, accept: String) -> URLRequest {
        // 保存先はダウンロードの領域だけにし、URLCache に同じ中身を残さない。
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue(authorizationHeader, forHTTPHeaderField: "Authorization")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        return request
    }
}
