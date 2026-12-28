import Foundation
import Observation
import Synchronization
import os

/// ダウンロードの順番と状態を管理し、保存済みの曲を画面と再生へ公開する。アプリ全体で 1 つだけ存在する。
@MainActor
@Observable
final class DownloadStore {
    private(set) var tracksByID: [String: DownloadedTrack] = [:]
    private(set) var containersByID: [String: DownloadedContainer] = [:]
    /// 終わっていない曲だけを持つ。保存が済むと `tracksByID` へ移る。
    private(set) var tasksByTrackID: [String: DownloadTaskState] = [:]
    var errorMessage: String?
    /// ファイルを消す直前に呼ぶ。再生中の曲を先に手放させ、消えたファイルを読ませない。
    @ObservationIgnored var onBeforeDeleteTracks: ((Set<String>) -> Void)?
    @ObservationIgnored let storage: DownloadDiskStorage

    @ObservationIgnored private let transfer: any DownloadTransferClient
    @ObservationIgnored private let maxConcurrentDownloads: Int
    @ObservationIgnored let isOnCellularProvider: @MainActor () -> Bool
    @ObservationIgnored var cellularState: Bool?
    @ObservationIgnored private var client: JellyfinClient?
    @ObservationIgnored private(set) var settings: PlaybackSettings?
    @ObservationIgnored private(set) var account: DownloadAccountKey?
    /// ログアウトの通知が接続先の変更より後に届いても、消す相手が分かるようにする。
    @ObservationIgnored private var lastAccount: DownloadAccountKey?
    /// 一覧を読み終えるまで nil。それまでに頼まれた曲は待たせる。
    @ObservationIgnored private(set) var session: DownloadStorageSession?
    @ObservationIgnored private var loading: Task<Void, Never>?
    /// 接続先を切り替えた回数。待っている間に変わっていたら、その結果は前の利用者のもの。
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var jobs: [String: DownloadJob] = [:]
    @ObservationIgnored private(set) var queue: [String] = []
    /// 取り消した受信も、止まり終えるまでは数に入れて同時実行の上限を守る。
    @ObservationIgnored private var running: [UUID: Task<Void, Never>] = [:]
    /// 画像の読み込みは別のアクターから呼ばれる。メインスレッドを待たせず場所だけを渡す。
    @ObservationIgnored nonisolated let artworkAccount = Mutex<DownloadAccountKey?>(nil)
    @ObservationIgnored private let logger = Logger(subsystem: "jp.qleap.musicfin", category: "DownloadStore")

    init(
        storage: DownloadDiskStorage = .shared,
        transfer: any DownloadTransferClient = URLSessionDownloadTransferClient(),
        maxConcurrentDownloads: Int = 2,
        isOnCellularProvider: @escaping @MainActor () -> Bool = { false }
    ) {
        self.storage = storage
        self.transfer = transfer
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
        if account != self.account {
            reset()
            self.account = account
            artworkAccount.withLock { $0 = account }
        }
        if let account { lastAccount = account }
        loadIfNeeded()
        pump()
    }

    /// 保存済みの一覧を読み終えるまで待つ。
    func waitUntilLoaded() async { await loading?.value }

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
        if session != nil { persistContainer(container.id) }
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
        requeue(trackID)
        noteWaitingForWiFi()
        pump()
    }

    func retryDownload(trackID: String) { resumeDownload(trackID: trackID) }

    func cancelDownload(trackID: String) {
        discardJob(trackID)
        persistRemoval(ofContainers: dropEmptyContainers())
        pump()
    }

    func pauseContainer(containerID: String) {
        for id in trackIDs(inContainer: containerID) { pauseDownload(trackID: id) }
    }

    func resumeContainer(containerID: String) {
        for id in trackIDs(inContainer: containerID) { requeue(id) }
        noteWaitingForWiFi()
        pump()
    }

    /// 保存済みの曲は残す。
    func cancelContainer(containerID: String) {
        for id in trackIDs(inContainer: containerID) { discardJob(id) }
        persistRemoval(ofContainers: dropEmptyContainers())
        pump()
    }

    func removeDownload(trackID: String) async { await remove(trackIDs: [trackID], containerIDs: []) }

    /// ほかに保存したアルバムやプレイリストが使っている曲は残す。
    func removeContainer(_ containerID: String) async {
        let shared = Set(containersByID.values.filter { $0.id != containerID }.flatMap(\.trackIDs))
        await remove(
            trackIDs: Set(trackIDs(inContainer: containerID)).subtracting(shared), containerIDs: [containerID])
    }

    func removeAllDownloads() async {
        if let session { await storage.discardUnreadableCatalogs(session: session) }
        await remove(trackIDs: Set(tracksByID.keys).union(jobs.keys), containerIDs: Set(containersByID.keys))
    }

    /// ログアウトした利用者の曲を端末に残さない。再生は呼び出し側が先に止めておく。
    func eraseCurrentAccountDownloads() async {
        guard let target = account ?? lastAccount else { return }
        reset()
        // 同じ利用者がログインし直したときに、空の一覧から読み直させる。
        (client, account, lastAccount) = (nil, nil, nil)
        artworkAccount.withLock { $0 = nil }
        await storage.erase(target)
    }
}

// MARK: - 順番待ちと受信

extension DownloadStore {
    private func enqueue(_ track: MediaItem) {
        guard tracksByID[track.id] == nil else { return }
        if jobs[track.id] != nil { return requeue(track.id) }
        jobs[track.id] = DownloadJob(item: track, quality: settings?.downloadQuality ?? .high320)
        tasksByTrackID[track.id] = .queued
        queue.append(track.id)
    }

    private func requeue(_ id: String) {
        guard var job = jobs[id] else { return }
        switch tasksByTrackID[id] {
        case .paused, .failed: break
        case .queued, .downloading, nil: return
        }
        // 許可されない音質を変えてからやり直せるよう、今の設定に合わせる。
        if let quality = settings?.downloadQuality { job.adopt(quality) }
        job.isAwaitingNetwork = false
        jobs[id] = job
        tasksByTrackID[id] = .queued
        queue.append(id)
    }

    private func pump() {
        guard let client, let session, !isWaitingForWiFi else { return }
        let pipeline = DownloadPipeline(client: client, session: session, storage: storage, transfer: transfer)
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
        let destination = storage.reserveTemporaryFile()
        if job.allowsCellular == isWiFiOnly { job.resumeData = nil }
        if job.resumeData == nil { job.progress = 0 }
        (job.attempt, job.destination, job.allowsCellular) = (attempt, destination, !isWiFiOnly)
        jobs[id] = job
        tasksByTrackID[id] = .downloading(progress: job.progress, bytesReceived: 0, totalBytes: nil)
        let order = DownloadPipeline.Order(
            item: job.item, quality: job.quality, allowsCellular: job.allowsCellular, resumeData: job.resumeData,
            destination: destination)
        running[attempt] = Task {
            let result: Result<DownloadedTrack, any Error>
            do {
                let track = try await pipeline.run(order) {
                    // 受け取り終えていれば、止める操作と行き違いになっても捨てずに保存する。
                    self.jobs[id]?.attempt == attempt
                } onProgress: { received, expected in
                    Task { @MainActor in self.noteProgress(id, attempt, received: received, expected: expected) }
                }
                result = .success(track)
            } catch {
                result = .failure(error)
            }
            finish(id, attempt, order.quality, session: pipeline.session, result)
        }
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
        _ id: String, _ attempt: UUID, _ quality: DownloadQuality, session: DownloadStorageSession,
        _ result: Result<DownloadedTrack, any Error>
    ) {
        running[attempt] = nil
        defer { pump() }
        guard self.session == session else { return }
        guard jobs[id]?.attempt == attempt else {
            // 保存と行き違いに取り消された。
            if case .success = result, jobs[id] == nil, tracksByID[id] == nil { persistRemoval(ofTracks: [id]) }
            return
        }
        switch result {
        case .success(let track):
            discardJob(id)
            tracksByID[id] = track
        case .failure(let error):
            let interruption = error as? DownloadTransferInterruption
            guard var job = jobs[id] else { return }
            (job.attempt, job.destination) = (nil, nil)
            // 止めている間に音質を変えていたら、前の音質の続きは使えない。
            job.resumeData = job.quality == quality ? interruption?.resumeData : nil
            jobs[id] = job
            // こちらから止めたのなら、状態はもう書き換えてある。
            guard case .downloading = tasksByTrackID[id] else { return }
            let reason = DownloadError(interruption?.underlying ?? error)
            logger.error("Download failed: \(String(describing: reason), privacy: .public)")
            jobs[id]?.isAwaitingNetwork = reason == .network
            tasksByTrackID[id] = .failed(message: reason.localizedDescription)
            errorMessage = reason.localizedDescription
        }
    }

    /// 受け取り済みの分を残して止める。
    private func suspend(_ id: String, as state: DownloadTaskState) {
        queue.removeAll { $0 == id }
        tasksByTrackID[id] = state
        if let destination = jobs[id]?.destination { transfer.pause(destination: destination) }
    }

    private func discardJob(_ id: String) {
        if let attempt = jobs[id]?.attempt { running[attempt]?.cancel() }
        jobs[id] = nil
        tasksByTrackID[id] = nil
        queue.removeAll { $0 == id }
    }

    func applyNetworkPolicy() {
        if isWaitingForWiFi {
            for case (let id, .downloading) in tasksByTrackID {
                suspend(id, as: .queued)
                queue.insert(id, at: 0)
            }
        } else {
            for (id, job) in jobs where job.isAwaitingNetwork { requeue(id) }
        }
        pump()
    }
}

// MARK: - 一覧の読み書き

extension DownloadStore {
    /// 前の利用者の曲を画面にも受信にも残さない。端末のファイルには触れない。
    private func reset() {
        generation += 1
        for task in running.values { task.cancel() }
        (jobs, queue, loading, session) = ([:], [], nil, nil)
        (tracksByID, containersByID, tasksByTrackID, errorMessage) = ([:], [:], [:], nil)
    }

    private func loadIfNeeded() {
        guard let account, session == nil, loading == nil else { return }
        let currentGeneration = generation
        loading = Task {
            do {
                let opened = try await storage.open(account)
                guard generation == currentGeneration else { return }
                adopt(opened.catalog, session: opened.session)
            } catch {
                guard generation == currentGeneration else { return }
                // 端末のロック中など読めないだけのこともある。次に接続先が決まったときか、次の操作で読み直す。
                logger.error("Failed to open downloads: \(error.localizedDescription, privacy: .public)")
                loading = nil
            }
        }
    }

    private func adopt(_ catalog: DownloadCatalog, session: DownloadStorageSession) {
        self.session = session
        tracksByID = catalog.tracks
        // 読み終える前に頼まれた分は、まだ端末に書いていない。
        let requested = containersByID.keys
        containersByID.merge(catalog.containers) { requested, _ in requested }
        for id in requested { persistContainer(id) }
        for id in jobs.keys where tracksByID[id] != nil { discardJob(id) }
        pump()
    }

    private func persistContainer(_ id: String) {
        guard let session, let client, let container = containersByID[id] else { return }
        let pipeline = DownloadPipeline(client: client, session: session, storage: storage, transfer: transfer)
        Task {
            do {
                try await pipeline.save(container)
                // 書いている間に取り消されたアルバムを、次の起動で復活させない。
                if self.session == session, containersByID[id] == nil { return persistRemoval(ofContainers: [id]) }
            } catch {
                logger.error("Failed to save a container: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// 保存済みの曲も待っている曲も無くなったアルバムを外す。
    private func dropEmptyContainers() -> Set<String> {
        let empty = containersByID.values.filter { container in
            !container.trackIDs.contains { tracksByID[$0] != nil || jobs[$0] != nil }
        }.map(\.id)
        for id in empty { containersByID[id] = nil }
        return Set(empty)
    }

    private func persistRemoval(ofTracks trackIDs: Set<String> = [], ofContainers containerIDs: Set<String> = []) {
        guard !trackIDs.isEmpty || !containerIDs.isEmpty else { return }
        Task { await erase(trackIDs: trackIDs, containerIDs: containerIDs) }
    }

    /// 順番が大事。先に一覧から外して新しい再生に使わせず、次に再生中の曲を手放させ、最後にファイルを消す。
    private func remove(trackIDs: Set<String>, containerIDs: Set<String>) async {
        let removed = trackIDs.filter { tracksByID[$0] != nil }
        for id in trackIDs {
            discardJob(id)
            tracksByID[id] = nil
        }
        for id in containerIDs { containersByID[id] = nil }
        let emptied = dropEmptyContainers()
        if !removed.isEmpty { onBeforeDeleteTracks?(removed) }
        await erase(trackIDs: removed, containerIDs: containerIDs.union(emptied))
        pump()
    }

    private func erase(trackIDs: Set<String>, containerIDs: Set<String>) async {
        guard let session else { return }
        do {
            try await storage.remove(trackIDs: trackIDs, containerIDs: containerIDs, session: session)
        } catch {
            guard self.session == session else { return }
            logger.error("Failed to remove downloads: \(error.localizedDescription, privacy: .public)")
            errorMessage = DownloadError.removalFailed.localizedDescription
            // ファイルが残っているのに消えたと見せると、容量だけが減らない。
            guard let catalog = await storage.catalog(for: session), self.session == session else { return }
            (tracksByID, containersByID) = (catalog.tracks, catalog.containers)
        }
    }
}
