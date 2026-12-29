import Foundation
import Synchronization

/// 送る前から保存が終わるまでの 1 曲。画面に見せる状態は `tasksByTrackID` に持つ。
nonisolated struct DownloadJob {
    let item: MediaItem
    var quality: DownloadQuality
    /// 頼まれた順。再起動の後も同じ順番で始める。
    var enqueuedOrder: Int
    var progress = 0.0
    /// 続きから始めるためのデータ。回線の制限も中に含まれるので、設定が変わったら使えない。
    var resumeData: Data?
    var allowsCellular = false
    /// 実行中の受信。止めた後も、実際に止まるまでは残る。
    var attempt: UUID?
    var destination: URL?
    /// 通信の途切れで失敗した。つながれば自動で再開する。
    var isAwaitingNetwork = false
    /// 起動時に自動でやり直している。圏外で起動するたびに、同じ失敗を知らせない。
    var isAutomaticRetry = false
    /// 控えを端末に書けず、受信を始めずに失敗した。書けるようになれば自動で再開する。
    var isAwaitingStorage = false
    /// 曲と同時に書いているアルバムなどの控え。保存が済んだら、書き残しから外す。
    var committingContainers: [VersionedContainer] = []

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

nonisolated extension DownloadJob {
    /// 前回の起動から残っていた曲。受け取り済みの分は `DownloadTransferClient` が持っている。
    init(restoring pending: PendingDownloadJob, order: Int) {
        self.init(item: pending.item, quality: pending.quality, enqueuedOrder: order)
        progress = pending.progress
        isAwaitingNetwork = pending.isAwaitingNetwork
    }

    /// 端末に残す控え。受信中の曲は、次の起動で続きから始められるよう待っている扱いにする。
    func pending(in state: DownloadTaskState?) -> PendingDownloadJob {
        var pending = PendingDownloadJob(
            item: item, quality: quality, status: .queued, progress: progress, failureMessage: nil,
            isAwaitingNetwork: isAwaitingNetwork, enqueuedOrder: enqueuedOrder)
        switch state {
        case .queued, .downloading, nil: break
        case .paused: pending.status = .paused
        case .failed(let message): (pending.status, pending.failureMessage) = (.failed, message)
        }
        return pending
    }
}

nonisolated extension PendingDownloadJob {
    var restoredState: DownloadTaskState {
        switch status {
        case .queued: .queued
        case .paused: .paused(progress: progress)
        case .failed: .failed(message: failureMessage ?? DownloadError.saveFailed.localizedDescription)
        }
    }
}

/// 実行中の受信それぞれの段階。背景での起動を、止められても困らないところまで終わらせずに待つために使う。
///
/// 受信が終わった知らせのすぐ後に、OS の完了の知らせが届く。メインスレッドへ移ってから書くと追い越されるので、
/// 知らせを受けたその場で書けるようにする。
nonisolated final class DownloadAttemptTracker: Sendable {
    private struct State {
        var phases: [UUID: DownloadAttemptPhase] = [:]
        var waiters: [CheckedContinuation<Void, Never>] = []
        /// どの受信も OS に任せ終えているか。
        var isHandedOff: Bool { phases.values.allSatisfy { $0 == .transferring } }
    }

    private let state = Mutex(State())
    var isHandedOff: Bool { state.withLock(\.isHandedOff) }

    func phase(of attempt: UUID) -> DownloadAttemptPhase? { state.withLock { $0.phases[attempt] } }

    func begin(_ attempt: UUID) { update { $0.phases[attempt] = .handingOff } }

    func end(_ attempt: UUID) { update { $0.phases[attempt] = nil } }

    func advance(_ attempt: UUID, to phase: DownloadAttemptPhase) {
        update { state in
            guard let current = state.phases[attempt] else { return }
            // すぐに終わる受信では、始めた知らせが終わった知らせより後に届く。
            if phase == .transferring, current != .handingOff { return }
            state.phases[attempt] = phase
        }
    }

    /// 1 曲済むと次の曲が始まるので、戻った後にもう一度 `isHandedOff` を確かめる。
    func waitUntilHandedOff() async {
        await withCheckedContinuation { continuation in
            let isReady = state.withLock { state in
                if !state.isHandedOff { state.waiters.append(continuation) }
                return state.isHandedOff
            }
            if isReady { continuation.resume() }
        }
    }

    private func update(_ change: (inout State) -> Void) {
        let ready = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            change(&state)
            guard state.isHandedOff else { return [] }
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in ready { waiter.resume() }
    }
}

/// 1 曲を受け取って保存するまでの手順。`DownloadStore` は順番と状態だけを受け持ち、実際の仕事はここへ任せる。
nonisolated struct DownloadPipeline: Sendable {
    let client: JellyfinClient
    let session: DownloadStorageSession
    let storage: DownloadDiskStorage
    let transfer: any DownloadTransferClient
    let durationProbe: any AudioDurationProbing

    struct Order: Sendable {
        var item: MediaItem
        var quality: DownloadQuality
        var allowsCellular: Bool
        var resumeData: Data?
        var destination: URL
        var attemptID: UUID
    }

    /// - Parameters:
    ///   - beginCommit: 保存する直前に呼び、曲と同時に書く控えを受け取る。待つ間に要らなくなっていれば
    ///     nil を返して止める。
    ///   - onFallbackQuality: 音質を変えて受け取り直す直前に呼ぶ。端末に書き終えるまで戻らず、書けなければ投げて止める。
    ///   - onPhase: 受信の段階が変わったその場で呼ぶ。
    @concurrent
    func run(
        _ order: Order, beginCommit: @MainActor @Sendable () -> [VersionedContainer]?,
        onFallbackQuality: @MainActor @Sendable (DownloadQuality) async throws -> Void,
        onPhase: @escaping @Sendable (DownloadAttemptPhase) -> Void,
        onProgress: @escaping @Sendable (_ received: Int64, _ expected: Int64) -> Void
    ) async throws -> DownloadedTrack {
        defer { storage.releaseTemporaryFile(order.destination) }
        let (result, quality) = try await receivePlayable(
            order, onFallbackQuality: onFallbackQuality, onPhase: onPhase, onProgress: onProgress)
        // 途中で切れた曲を保存すると、圏外で聴いて初めて気付き、そのときにはもう取り直せない。
        let expected = order.item.duration
        let actual = try await durationProbe.verifyAudio(
            at: order.destination, fileExtension: result.fileExtension, expectedDuration: expected)
        guard AudioDurationValidator.isAcceptable(actual: actual, expected: expected) else {
            throw DownloadError.incompleteAudio
        }
        async let artwork = artwork(for: order.item, allowsCellular: order.allowsCellular)
        async let lyrics = lyrics(for: order.item, allowsCellular: order.allowsCellular)
        var payload = await DownloadPayload(
            item: order.item, quality: quality, audioFile: order.destination, transfer: result,
            artwork: artwork, lyrics: lyrics)
        try Task.checkCancellation()
        guard let containers = await beginCommit() else { throw CancellationError() }
        payload.containersToPersist = containers
        return try await storage.commit(payload, session: session)
    }

    /// 元のファイルが端末で鳴らせない形式なら、代わりに変換したものを受け取る。返す音質は実際に受け取った方。
    private func receivePlayable(
        _ order: Order, onFallbackQuality: @MainActor @Sendable (DownloadQuality) async throws -> Void,
        onPhase: @escaping @Sendable (DownloadAttemptPhase) -> Void,
        onProgress: @escaping @Sendable (_ received: Int64, _ expected: Int64) -> Void
    ) async throws -> (DownloadTransferResult, DownloadQuality) {
        do {
            return (try await receive(order, onPhase: onPhase, onProgress: onProgress), order.quality)
        } catch DownloadError.unsupportedFormat where order.quality == .original {
            var converted = order
            (converted.quality, converted.resumeData) = (.high320, nil)
            do {
                onPhase(.handingOff)
                // 控えが元の音質のまま終了すると、次の起動で変換した方を別物とみなして捨て、何度でも受け取り直してしまう。
                try await onFallbackQuality(converted.quality)
                let result = try await receive(converted, onPhase: onPhase, onProgress: onProgress)
                return (result, converted.quality)
            } catch let interruption as DownloadTransferInterruption {
                // 続きのデータは変換した方のもの。渡すと、次に元のファイルの続きとして扱われてしまう。
                throw DownloadTransferInterruption(underlying: interruption.underlying, resumeData: nil)
            }
        }
    }

    private func receive(
        _ order: Order, onPhase: @escaping @Sendable (DownloadAttemptPhase) -> Void,
        onProgress: @escaping @Sendable (_ received: Int64, _ expected: Int64) -> Void
    ) async throws -> DownloadTransferResult {
        let request = try client.audioDownloadRequest(
            itemID: order.item.id, quality: order.quality, allowsCellular: order.allowsCellular)
        let descriptor = BackgroundTaskDescriptor(
            accountDirectoryName: session.account.directoryName, trackID: order.item.id, quality: order.quality,
            allowsCellular: order.allowsCellular, attemptID: order.attemptID,
            credentialTag: client.downloadCredentialTag)
        do {
            return try await transfer.download(
                request, descriptor: descriptor, resumeData: order.resumeData, to: order.destination,
                onPhase: onPhase, onProgress: onProgress)
        } catch DownloadError.http(status: 401) {
            // ファイルの受信は `JellyfinClient` の送受信を通らないので、失効はここから伝える。
            client.onUnauthorized?()
            throw DownloadError.http(status: 401)
        }
    }

    /// アルバムやプレイリスト自身の画像。無くても一覧に出せるので、控えとは別に後から取る。
    /// - Returns: 通信が途切れて確かめられなかったら false。後で取り直す。
    @concurrent
    func saveArtworkOnly(for container: DownloadedContainer, allowsCellular: Bool) async -> Bool {
        guard let source = container.item.artworkSource else { return true }
        do {
            guard let data = try await fetchArtwork(source, allowsCellular: allowsCellular) else { return true }
            try Task.checkCancellation()
            try await storage.saveArtwork(data, itemID: source.itemID, session: session)
            return true
        } catch {
            return false
        }
    }

    /// 画像が無くても曲は聴けるので、取れなければ諦める。
    private func artwork(for item: MediaItem, allowsCellular: Bool) async -> Data? {
        guard let source = item.artworkSource else { return nil }
        return try? await fetchArtwork(source, allowsCellular: allowsCellular)
    }

    /// アルバムの曲は同じ画像を使うので、あれば取り直さない。通信の失敗だけを投げ、サーバーに無いときは nil を返す。
    private func fetchArtwork(_ source: (itemID: String, tag: String?), allowsCellular: Bool) async throws -> Data? {
        guard await !storage.hasArtwork(itemID: source.itemID, session: session),
            let request = client.artworkDownloadRequest(
                itemID: source.itemID, tag: source.tag, allowsCellular: allowsCellular)
        else { return nil }
        let (data, response) = try await client.transport.data(for: request, isReport: false)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), !data.isEmpty else {
            return nil
        }
        return data
    }

    private func lyrics(for item: MediaItem, allowsCellular: Bool) async -> [LyricLine]? {
        do {
            return try await client.fetchLyrics(itemID: item.id, allowsCellular: allowsCellular) ?? []
        } catch {
            // 通信の失敗を「歌詞なし」として残すと、つながった後も歌詞が出なくなる。
            return nil
        }
    }
}
