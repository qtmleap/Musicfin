import Foundation

/// 端末に保存済みの曲はそのファイルを、無い曲はサーバーのストリームを再生先として返す。
///
/// 保存済みの曲では通信を一切行わないので、圏外でもそのまま鳴る。
nonisolated struct LocalFirstStreamResolver: PlaybackStreamResolving {
    let local: any LocalAudioProviding
    let remote: any PlaybackStreamResolving

    /// ファイルの確認でメインスレッドを塞がないよう、呼び出し元の隔離を引き継がない。
    @concurrent
    func resolvedAudioStreamURL(itemID: String, quality: StreamQuality) async throws -> URL {
        // 台帳に残っていても実体が消えていることがある。渡すと再生に失敗するので、その場で確かめてから使う。
        if let url = await local.localAudioURL(forTrackID: itemID), Self.isPlayableFile(url) {
            try Task.checkCancellation()
            return url
        }
        return try await remoteAudioStreamURL(itemID: itemID, quality: quality)
    }

    /// 読めるファイルでも、壊れていたり端末の対応しない形式だったりすると鳴らない。それは再生してみるまで分からない。
    func remoteAudioStreamURL(itemID: String, quality: StreamQuality) async throws -> URL {
        try await remote.remoteAudioStreamURL(itemID: itemID, quality: quality)
    }

    private static func isPlayableFile(_ url: URL) -> Bool {
        url.isFileURL && FileManager.default.isReadableFile(atPath: url.path)
    }
}
