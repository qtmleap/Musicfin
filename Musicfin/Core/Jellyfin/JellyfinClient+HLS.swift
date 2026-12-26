import Foundation

nonisolated extension JellyfinClient {
    private static let hlsMIMETypes: Set<String> = [
        "application/vnd.apple.mpegurl", "application/x-mpegurl", "audio/mpegurl", "audio/x-mpegurl",
    ]

    /// AVPlayer に渡す最終的なストリーム URL。
    ///
    /// Jellyfin 12 はトランスコード時に返すマスタープレイリストの子 URI に生のスペースを含めるため
    /// （`TranscodeReasons=ContainerNotSupported, VideoCodecNotSupported`）、AVFoundation がそのまま要求して
    /// -1005 で失敗する。ここでマスターを先読みし、補正した子 URI（メディアプレイリスト）を直接渡す。
    /// 直接再生やメディアプレイリストの場合、また取得に失敗した場合は元の URL を返し、成否は AVPlayer に委ねる。
    /// 取り消されたときだけは `CancellationError` を投げる。
    @concurrent
    func resolvedAudioStreamURL(itemID: String, quality: StreamQuality) async throws -> URL {
        guard let url = try audioStreamURL(itemID: Self.pathSegment(itemID), quality: quality) else {
            throw JellyfinError.missingCredentials
        }

        var request = URLRequest(url: url)
        request.setValue("application/vnd.apple.mpegurl, */*", forHTTPHeaderField: "Accept")

        do {
            try Task.checkCancellation()
            let playlist = try await transport.playlistLines(for: request, acceptingMIMETypes: Self.hlsMIMETypes)
            // 取り消しと行き違いに通信が成功することもある。失敗だけを見ていると、要らない曲の URL を返してしまう。
            try Task.checkCancellation()
            guard let playlist else { return url }
            return Self.variantURL(inMasterPlaylist: playlist.lines, relativeTo: playlist.response.url ?? url) ?? url
        } catch {
            // 取り消しを先読みの失敗と混同すると、もう要らない曲の URL を返して再生器に積ませてしまう。
            if error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled {
                throw CancellationError()
            }
            return url
        }
    }

    /// マスタープレイリストから最初のバリアントの絶対 URL を取り出す。メディアプレイリストなら nil。
    static func variantURL(inMasterPlaylist lines: [String], relativeTo base: URL) -> URL? {
        guard !lines.contains(where: { $0.hasPrefix("#EXTINF") }) else { return nil }
        guard let streamInf = lines.firstIndex(where: { $0.hasPrefix("#EXT-X-STREAM-INF") }) else { return nil }
        guard
            let uri = lines[(streamInf + 1)...].map({ $0.trimmingCharacters(in: .whitespaces) })
                .first(where: { !$0.isEmpty && !$0.hasPrefix("#") })
        else { return nil }
        // 既に `%7C` などで符号化されている部分を二重に符号化しないよう、スペースだけを補正する。
        let escaped = uri.replacingOccurrences(of: " ", with: "%20")
        return URL(string: escaped, relativeTo: base)?.absoluteURL
    }
}
