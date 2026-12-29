import Foundation
import Observation
import Synchronization
import os

/// ダウンロードの順番と状態を管理し、保存済みの曲を画面と再生へ公開する。アプリ全体で 1 つだけ存在する。
@MainActor
@Observable
final class DownloadStore {
    var tracksByID: [String: DownloadedTrack] = [:]
    var containersByID: [String: DownloadedContainer] = [:]
    /// 終わっていない曲だけを持つ。保存が済むと `tracksByID` へ移る。
    var tasksByTrackID: [String: DownloadTaskState] = [:]
    var ledgerState: DownloadLedgerState = .idle
    /// 一覧のどの曲にも使われていないのに、端末に残っている量。
    var orphanedBytes: Int64 = 0
    var errorMessage: String?
    /// ファイルを消す直前に呼ぶ。再生中の曲を先に手放させ、消えたファイルを読ませない。
    @ObservationIgnored var onBeforeDeleteTracks: ((Set<String>) -> Void)?
    @ObservationIgnored let storage: DownloadDiskStorage

    @ObservationIgnored let transfer: any DownloadTransferClient
    @ObservationIgnored let durationProbe: any AudioDurationProbing
    @ObservationIgnored private let maxConcurrentDownloads: Int
    @ObservationIgnored let isOnCellularProvider: @MainActor () -> Bool
    @ObservationIgnored var cellularState: Bool?
    /// テザリングなど、Wi-Fi に見えても従量課金の回線にいるか。
    @ObservationIgnored var expensiveNetworkState: Bool?
    @ObservationIgnored var client: JellyfinClient?
    @ObservationIgnored var settings: PlaybackSettings?
    @ObservationIgnored var account: DownloadAccountKey?
    /// ログアウトの通知が接続先の変更より後に届いても、消す相手が分かるようにする。
    @ObservationIgnored var lastAccount: DownloadAccountKey?
    /// 一覧を読み終えるまで nil。それまでに頼まれた曲は待たせる。
    @ObservationIgnored var session: DownloadStorageSession?
    @ObservationIgnored var loading: Task<Void, Never>?
    /// 接続先を切り替えた回数。待っている間に変わっていたら、その結果は前の利用者のもの。
    @ObservationIgnored var generation = 0
    @ObservationIgnored var jobs: [String: DownloadJob] = [:]
    @ObservationIgnored var queue: [String] = []
    /// 取り消した受信も、止まり終えるまでは数に入れて同時実行の上限を守る。
    @ObservationIgnored var running: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored let attempts = DownloadAttemptTracker()

    /// 前回の起動から残った受信との突き合わせ。済むまで始めると、同じ曲を二重に受け取ってしまう。
    @ObservationIgnored var reconciling: Task<Void, Never>?
    @ObservationIgnored var reconciledSessionID: UUID?
    /// 前回の起動で届き終えていて、保存を待っている曲。
    @ObservationIgnored var stagedTrackIDs: Set<String> = []

    @ObservationIgnored var pendingJobsPersistTask: Task<Void, Never>?
    /// 接続先を離れるときの後始末。次の一覧は、これが済んでから読む。
    @ObservationIgnored var pendingResetFlushTask: Task<Void, Never>?
    @ObservationIgnored var pendingJobsDirty = false
    /// 書いている間に変わったかを見分ける。変わっていれば、もう一度書くまで控えは古いまま。
    @ObservationIgnored var pendingJobsMutationVersion = 0
    /// 端末に書けた最後の `pendingJobsMutationVersion`。
    @ObservationIgnored var pendingJobsPersistedVersion = 0
    @ObservationIgnored var pendingJobsPersistError: (any Error)?
    @ObservationIgnored var nextEnqueueOrder = 0

    /// 端末にまだ書けていない控え。書けるまで覚えておき、次の曲の保存と一緒に書く。
    @ObservationIgnored var unpersistedContainerIDs: Set<String> = []
    @ObservationIgnored var containerVersions: [String: Int] = [:]
    @ObservationIgnored var containerSaves: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var pendingContainerArtworkIDs: Set<String> = []
    @ObservationIgnored var containerArtworkTasks: [String: (allowsCellular: Bool, task: Task<Void, Never>)] = [:]

    /// 失効したトークンで送り続けないよう、新しいトークンが届くまで止める。
    @ObservationIgnored var awaitingCredentialRenewal = false
    @ObservationIgnored var blockedCredentialTag: String?
    @ObservationIgnored var lastCredentialTag: String?
    /// 画像の読み込みは別のアクターから呼ばれる。メインスレッドを待たせず場所だけを渡す。
    @ObservationIgnored nonisolated let artworkAccount = Mutex<DownloadAccountKey?>(nil)
    @ObservationIgnored let logger = Logger(subsystem: "jp.qleap.musicfin", category: "DownloadStore")

    init(
        storage: DownloadDiskStorage = .shared,
        transfer: any DownloadTransferClient = URLSessionDownloadTransferClient(),
        durationProbe: (any AudioDurationProbing)? = nil,
        maxConcurrentDownloads: Int = 2,
        isOnCellularProvider: @escaping @MainActor () -> Bool = { false }
    ) {
        self.storage = storage
        self.transfer = transfer
        // 調べている間の別名も予約し、画面からの一時ファイルの消去に巻き込ませない。
        self.durationProbe =
            durationProbe
            ?? AVAssetAudioDurationProbe(
                reserveLink: { storage.reserveTemporaryFile(fileExtension: $0) },
                releaseLink: { storage.releaseTemporaryFile($0) })
        self.maxConcurrentDownloads = max(1, maxConcurrentDownloads)
        self.isOnCellularProvider = isOnCellularProvider
    }

    // MARK: - 接続先と回線

    /// 接続先か設定が決まるたびに呼ぶ。同じ利用者のトークンの更新では、進行中の受信を止めない。
    func configure(client: JellyfinClient?, settings: PlaybackSettings) {
        if self.settings !== settings {
            self.settings = settings
            observeNetworkPolicy()
        }
        let account = client.flatMap { client in
            client.isAuthenticated
                ? client.userID.map { DownloadAccountKey(serverURL: client.serverURL, userID: $0) } : nil
        }
        self.client = account == nil ? nil : client
        let credentialTag = self.client?.downloadCredentialTag
        if account != self.account {
            reset()
            self.account = account
            artworkAccount.withLock { $0 = account }
        } else if credentialTag != lastCredentialTag {
            discardResumeData()
        }
        lastCredentialTag = credentialTag
        if credentialTag == nil || credentialTag != blockedCredentialTag {
            (awaitingCredentialRenewal, blockedCredentialTag) = (false, nil)
        }
        if let account { lastAccount = account }
        loadIfNeeded()
        drainPendingContainerArtwork()
        pump()
    }

    // MARK: - ダウンロードの操作

    func download(track: MediaItem) {
        guard account != nil else { return }
        loadIfNeeded()
        enqueue(track)
        noteWaitingForWiFi()
        pump()
    }

    func download(container: MediaItem, tracks: [MediaItem]) {
        guard account != nil, !tracks.isEmpty else { return }
        loadIfNeeded()
        containersByID[container.id] = DownloadedContainer(
            item: container, trackIDs: tracks.map(\.id), downloadedAt: Date())
        containerVersions[container.id, default: 0] += 1
        unpersistedContainerIDs.insert(container.id)
        persistContainer(container.id)
        for track in tracks { enqueue(track) }
        noteWaitingForWiFi()
        pump()
    }

    func pauseDownload(trackID: String) {
        guard let job = jobs[trackID] else { return }
        switch tasksByTrackID[trackID] {
        case .queued, .downloading: suspend(trackID, as: .paused(progress: job.progress))
        case .paused, .failed, nil: break
        }
    }

    func resumeDownload(trackID: String) {
        loadIfNeeded()
        requeue(trackID)
        noteWaitingForWiFi()
        pump()
    }

    func retryDownload(trackID: String) { resumeDownload(trackID: trackID) }

    func cancelDownload(trackID: String) {
        discardJob(trackID)
        markPendingJobsDirty()
        persistRemoval(ofContainers: dropEmptyContainers())
        pump()
    }

    func pauseContainer(containerID: String, trackIDs: [String] = []) {
        let targets = resolvedContainerDownload(containerID: containerID, trackIDs: trackIDs).trackIDs
        for id in targets { pauseDownload(trackID: id) }
    }

    func resumeContainer(containerID: String, trackIDs: [String] = []) {
        loadIfNeeded()
        let targets = resolvedContainerDownload(containerID: containerID, trackIDs: trackIDs).trackIDs
        for id in targets { requeue(id) }
        noteWaitingForWiFi()
        pump()
    }

    /// 失敗した曲だけをやり直す。利用者が自分で止めた曲は動かさない。
    func retryContainer(containerID: String, trackIDs: [String] = []) {
        let targets = resolvedContainerDownload(containerID: containerID, trackIDs: trackIDs).trackIDs
        for id in targets {
            if case .failed = tasksByTrackID[id] { retryDownload(trackID: id) }
        }
    }

    /// 保存済みの曲は残す。
    func cancelContainer(containerID: String, trackIDs: [String] = []) {
        let targets = resolvedContainerDownload(containerID: containerID, trackIDs: trackIDs).trackIDs
        // 画面に出ていない控えの曲も取り消す。残すと、利用者の知らないところで受信が続く。
        for id in targets + (containersByID[containerID]?.trackIDs ?? []) { discardJob(id) }
        markPendingJobsDirty()
        persistRemoval(ofContainers: dropEmptyContainers())
        pump()
    }
}

// MARK: - 順番待ちと受信

extension DownloadStore {
    func enqueue(_ track: MediaItem) {
        guard tracksByID[track.id] == nil else { return }
        if jobs[track.id] != nil { return requeue(track.id) }
        jobs[track.id] = DownloadJob(
            item: track, quality: settings?.downloadQuality ?? .high320, enqueuedOrder: takeEnqueueOrder())
        tasksByTrackID[track.id] = .queued
        queue.append(track.id)
        markPendingJobsDirty()
    }

    func requeue(_ id: String) {
        guard var job = jobs[id] else { return }
        switch tasksByTrackID[id] {
        case .paused, .failed: break
        case .queued, .downloading, nil: return
        }
        // 許可されない音質を変えてからやり直せるよう、今の設定に合わせる。
        if let quality = settings?.downloadQuality { job.adopt(quality) }
        (job.isAwaitingNetwork, job.isAutomaticRetry, job.isAwaitingStorage) = (false, false, false)
        job.enqueuedOrder = takeEnqueueOrder()
        jobs[id] = job
        tasksByTrackID[id] = .queued
        queue.append(id)
        markPendingJobsDirty()
    }

    private func takeEnqueueOrder() -> Int {
        defer { nextEnqueueOrder += 1 }
        return nextEnqueueOrder
    }

    func pipeline(client: JellyfinClient, session: DownloadStorageSession) -> DownloadPipeline {
        DownloadPipeline(
            client: client, session: session, storage: storage, transfer: transfer, durationProbe: durationProbe)
    }

    func pump() {
        guard let client, let session, reconciledSessionID == session.id, !awaitingCredentialRenewal,
            !isWaitingForWiFi
        else { return }
        let pipeline = pipeline(client: client, session: session)
        while running.count < maxConcurrentDownloads,
            // 止めている途中の受信が終わるまでは、同じ曲を始めない。
            let index = queue.firstIndex(where: { jobs[$0]?.attempt == nil })
        {
            start(queue.remove(at: index), with: pipeline)
        }
    }

    private func start(_ id: String, with pipeline: DownloadPipeline) {
        guard var job = jobs[id] else { return }
        let attempt = UUID()
        if job.allowsCellular == isWiFiOnly { job.resumeData = nil }
        if job.resumeData == nil { job.progress = 0 }
        (job.attempt, job.allowsCellular, job.committingContainers) = (attempt, !isWiFiOnly, [])
        job.isAwaitingStorage = false
        jobs[id] = job
        tasksByTrackID[id] = .downloading(progress: job.progress, bytesReceived: 0, totalBytes: nil)
        attempts.begin(attempt)
        running[attempt] = Task { [attempts] in
            let result: Result<DownloadedTrack, any Error>
            do {
                let order = try await prepare(id, attempt, session: pipeline.session)
                let track = try await pipeline.run(order) {
                    // 受け取り終えていれば、止める操作と行き違いになっても捨てずに保存する。
                    guard self.jobs[id]?.attempt == attempt else { return nil }
                    let containers = self.unpersistedContainers(using: id)
                    self.jobs[id]?.committingContainers = containers
                    return containers
                } onFallbackQuality: { quality in
                    try await self.adoptFallback(quality, for: id, attempt, session: pipeline.session)
                } onPhase: { phase in
                    attempts.advance(attempt, to: phase)
                } onProgress: { received, expected in
                    Task { @MainActor in self.noteProgress(id, attempt, received: received, expected: expected) }
                }
                result = .success(track)
            } catch {
                result = .failure(error)
            }
            finish(id, attempt, job.quality, pipeline: pipeline, result)
        }
    }

    /// 頼まれたことを端末に書いてから受信を始める。逆の順だと、直後に終了したときに誰も受け取らない受信が残る。
    /// 同じ理由で、書けなければ受信も始めない。
    private func prepare(
        _ id: String, _ attempt: UUID, session: DownloadStorageSession
    ) async throws -> DownloadPipeline.Order {
        let job = try await persistBeforeTransfer(id, attempt, session: session)
        let destination = storage.reserveTemporaryFile()
        jobs[id]?.destination = destination
        return DownloadPipeline.Order(
            item: job.item, quality: job.quality, allowsCellular: job.allowsCellular, resumeData: job.resumeData,
            destination: destination, attemptID: attempt)
    }

    private func noteProgress(_ id: String, _ attempt: UUID, received: Int64, expected: Int64) {
        // 別々のタスクで届くので、追い越された古い値で進み具合を戻さない。
        guard let job = jobs[id], job.attempt == attempt, case .downloading(_, let previous, _) = tasksByTrackID[id],
            received > previous
        else { return }
        let progress = job.progress(received: received, expected: expected)
        jobs[id]?.progress = progress
        tasksByTrackID[id] = .downloading(
            progress: progress, bytesReceived: received, totalBytes: expected > 0 ? expected : nil)
    }

    private func finish(
        _ id: String, _ attempt: UUID, _ quality: DownloadQuality, pipeline: DownloadPipeline,
        _ result: Result<DownloadedTrack, any Error>
    ) {
        running[attempt] = nil
        attempts.end(attempt)
        defer { pump() }
        guard session == pipeline.session else { return }
        guard var job = jobs[id], job.attempt == attempt else {
            // 保存と行き違いに取り消された。
            if case .success = result, jobs[id] == nil, tracksByID[id] == nil { persistRemoval(ofTracks: [id]) }
            return
        }
        stagedTrackIDs.remove(id)
        switch result {
        case .success(let track):
            discardJob(id)
            tracksByID[id] = track
            // 書いている間に中身が変わった控えは、まだ書けていない。
            for entry in job.committingContainers where containerVersions[entry.container.id] == entry.version {
                unpersistedContainerIDs.remove(entry.container.id)
            }
            markPendingJobsDirty()
            // 取り直した曲で片付くことがある。普段は数え直さず、曲ごとにフォルダ全体を調べるのを避ける。
            if orphanedBytes > 0 || hasUnreadableCatalog {
                Task { await refreshAccounting(for: pipeline.session) }
            }
        case .failure(let error):
            let interruption = error as? DownloadTransferInterruption
            let credentialTag = pipeline.client.downloadCredentialTag
            (job.attempt, job.destination) = (nil, nil)
            // 止めている間に音質やトークンが変わっていたら、前の要求の続きは使えない。
            let canContinue =
                job.quality == quality && credentialTag == client?.downloadCredentialTag
                && !awaitingCredentialRenewal
            job.resumeData = canContinue ? interruption?.resumeData : nil
            jobs[id] = job
            markPendingJobsDirty()
            // こちらから止めたのなら、状態はもう書き換えてある。
            guard case .downloading = tasksByTrackID[id] else { return }
            let reason = DownloadError(interruption?.underlying ?? error)
            if reason == .http(status: 401) {
                blockUntilRenewal(of: credentialTag)
                tasksByTrackID[id] = .queued
                queue.insert(id, at: 0)
            } else {
                markFailed(id, reason)
            }
        }
    }

    func markFailed(_ id: String, _ reason: DownloadError) {
        logger.error("Download failed: \(String(describing: reason), privacy: .public)")
        queue.removeAll { $0 == id }
        jobs[id]?.isAwaitingNetwork = reason == .network
        tasksByTrackID[id] = .failed(message: reason.localizedDescription)
        if reason != .network || jobs[id]?.isAutomaticRetry != true { errorMessage = reason.localizedDescription }
        markPendingJobsDirty()
    }

    /// 受け取り済みの分を残して止める。
    func suspend(_ id: String, as state: DownloadTaskState) {
        queue.removeAll { $0 == id }
        tasksByTrackID[id] = state
        if let destination = jobs[id]?.destination { transfer.pause(destination: destination) }
        markPendingJobsDirty()
    }

    func discardJob(_ id: String) {
        if let attempt = jobs[id]?.attempt { running[attempt]?.cancel() }
        jobs[id] = nil
        tasksByTrackID[id] = nil
        stagedTrackIDs.remove(id)
        queue.removeAll { $0 == id }
    }
}
