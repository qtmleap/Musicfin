import Foundation

/// 送る前から保存が終わるまでの 1 曲。画面に見せる状態は `tasksByTrackID` に持つ。
nonisolated struct DownloadJob {
    let item: MediaItem
    var quality: DownloadQuality
    var progress = 0.0
    /// 続きから始めるためのデータ。回線の制限も中に含まれるので、設定が変わったら使えない。
    var resumeData: Data?
    var allowsCellular = false
    /// 実行中の受信。止めた後も、実際に止まるまでは残る。
    var attempt: UUID?
    var destination: URL?
    /// 通信の途切れで失敗した。つながれば自動で再開する。
    var isAwaitingNetwork = false

    /// 今の設定に合わせる。音質が違えば、受け取り済みの分は続きとして使えない。
    mutating func adopt(_ newQuality: DownloadQuality) {
        guard newQuality != quality else { return }
        (quality, resumeData, progress) = (newQuality, nil, 0)
    }

    /// 受信量から進み具合を求める。`expected` が 0 以下なら全体の長さは分かっていない。
    func progress(received: Int64, expected: Int64) -> Double {
        if expected > 0 { return min(Double(received) / Double(expected), 1) }
        // 変換しながらの配信は長さが分からない。曲の長さから見積もり、終わる前に満了と見せない。
        let estimate = (item.duration ?? 0) * Double(quality.bitrate ?? 900_000) / 8
        return estimate > 0 ? min(Double(received) / estimate, 0.95) : 0
    }
}

/// 1 曲を受け取って保存するまでの手順。`DownloadStore` は順番と状態だけを受け持ち、実際の仕事はここへ任せる。
nonisolated struct DownloadPipeline: Sendable {
    let client: JellyfinClient
    let session: DownloadStorageSession
    let storage: DownloadDiskStorage
    let transfer: any DownloadTransferClient

    struct Order: Sendable {
        var item: MediaItem
        var quality: DownloadQuality
        var allowsCellular: Bool
        var resumeData: Data?
        var destination: URL
    }

    /// - Parameter beginCommit: 保存する直前に呼ぶ。待つ間に要らなくなっていれば false を返して止める。
    @concurrent
    func run(
        _ order: Order, beginCommit: @MainActor @Sendable () -> Bool,
        onProgress: @escaping @Sendable (_ received: Int64, _ expected: Int64) -> Void
    ) async throws -> DownloadedTrack {
        defer { storage.releaseTemporaryFile(order.destination) }
        let (result, quality) = try await receivePlayable(order, onProgress: onProgress)
        async let artwork = artwork(for: order.item)
        async let lyrics = lyrics(for: order.item)
        let payload = await DownloadPayload(
            item: order.item, quality: quality, audioFile: order.destination, transfer: result,
            artwork: artwork, lyrics: lyrics)
        try Task.checkCancellation()
        guard await beginCommit() else { throw CancellationError() }
        return try await storage.commit(payload, session: session)
    }

    /// 元のファイルが端末で鳴らせない形式なら、代わりに変換したものを受け取る。返す音質は実際に受け取った方。
    private func receivePlayable(
        _ order: Order, onProgress: @escaping @Sendable (_ received: Int64, _ expected: Int64) -> Void
    ) async throws -> (DownloadTransferResult, DownloadQuality) {
        do {
            return (try await receive(order, onProgress: onProgress), order.quality)
        } catch DownloadError.unsupportedFormat where order.quality == .original {
            var converted = order
            (converted.quality, converted.resumeData) = (.high320, nil)
            do {
                return (try await receive(converted, onProgress: onProgress), converted.quality)
            } catch let interruption as DownloadTransferInterruption {
                // 続きのデータは変換した方のもの。渡すと、次に元のファイルの続きとして扱われてしまう。
                throw DownloadTransferInterruption(underlying: interruption.underlying, resumeData: nil)
            }
        }
    }

    private func receive(
        _ order: Order, onProgress: @escaping @Sendable (_ received: Int64, _ expected: Int64) -> Void
    ) async throws -> DownloadTransferResult {
        let request = try client.audioDownloadRequest(
            itemID: order.item.id, quality: order.quality, allowsCellular: order.allowsCellular)
        do {
            return try await transfer.download(
                request, resumeData: order.resumeData, to: order.destination, onProgress: onProgress)
        } catch DownloadError.http(status: 401) {
            // ファイルの受信は `JellyfinClient` の送受信を通らないので、失効はここから伝える。
            client.onUnauthorized?()
            throw DownloadError.http(status: 401)
        }
    }

    /// アルバムやプレイリストの控え。画像は無くても一覧に出せるので、先に控えだけを書く。
    @concurrent
    func save(_ container: DownloadedContainer) async throws {
        try await storage.saveContainer(container, session: session)
        guard let source = container.item.artworkSource, let data = await artwork(for: container.item) else { return }
        try await storage.saveArtwork(data, itemID: source.itemID, session: session)
    }

    /// 画像が無くても曲は聴けるので、取れなければ諦める。アルバムの曲は同じ画像を使うので、あれば取り直さない。
    private func artwork(for item: MediaItem) async -> Data? {
        guard let source = item.artworkSource, await !storage.hasArtwork(itemID: source.itemID, session: session),
            let request = client.artworkDownloadRequest(itemID: source.itemID, tag: source.tag),
            let (data, response) = try? await client.transport.data(for: request, isReport: false),
            let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), !data.isEmpty
        else { return nil }
        return data
    }

    private func lyrics(for item: MediaItem) async -> [LyricLine]? {
        do {
            return try await client.fetchLyrics(itemID: item.id) ?? []
        } catch {
            // 通信の失敗を「歌詞なし」として残すと、つながった後も歌詞が出なくなる。
            return nil
        }
    }
}
