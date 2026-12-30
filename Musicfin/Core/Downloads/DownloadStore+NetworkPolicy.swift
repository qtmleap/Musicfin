import Foundation
import Observation

// MARK: - 回線の制限

extension DownloadStore {
    var isWiFiOnly: Bool { settings?.wifiOnlyDownloads ?? true }
    /// テザリングも従量課金なので、Wi-Fi としては扱わない。
    var isWaitingForWiFi: Bool {
        isWiFiOnly && ((cellularState ?? isOnCellularProvider()) || (expensiveNetworkState ?? false))
    }

    func setCellularState(_ isOnCellular: Bool) {
        cellularState = isOnCellular
        applyNetworkPolicy()
    }

    func setExpensiveNetworkState(_ isExpensive: Bool) {
        expensiveNetworkState = isExpensive
        applyNetworkPolicy()
    }

    func noteWaitingForWiFi() {
        if isWaitingForWiFi, !queue.isEmpty { errorMessage = DownloadError.wifiRequired.localizedDescription }
    }

    /// 設定を変えた瞬間に、待っている曲を始めたり、モバイル回線の受信を止めたりする。
    func observeNetworkPolicy() {
        withObservationTracking {
            _ = settings?.wifiOnlyDownloads
        } onChange: { [weak self] in
            // 知らせは値が変わる直前に届くので、変わった後に読み直す。
            Task { @MainActor in
                self?.applyNetworkPolicy()
                self?.observeNetworkPolicy()
            }
        }
    }
    func applyNetworkPolicy() {
        if isWiFiOnly { stopCellularTransfers() }
        if isWaitingForWiFi {
            for id in downloadingIDs {
                suspend(id, as: .queued)
                queue.insert(id, at: 0)
            }
        } else {
            let waiting = jobs.values.filter(\.isAwaitingNetwork).sorted { $0.enqueuedOrder < $1.enqueuedOrder }
            for job in waiting { requeue(job.item.id) }
            drainPendingContainerArtwork()
        }
        pump()
    }

    /// モバイル回線を許して始めた受信は、後から制限できない。今は Wi-Fi でも、離れた途端に使ってしまうので始め直す。
    private func stopCellularTransfers() {
        for (id, job) in jobs where job.allowsCellular { jobs[id]?.resumeData = nil }
        for id in downloadingIDs {
            guard let job = jobs[id], job.allowsCellular, let attempt = job.attempt else { continue }
            running[attempt]?.cancel()
            tasksByTrackID[id] = .queued
            queue.insert(id, at: 0)
            markPendingJobsDirty()
        }
        for (id, artwork) in containerArtworkTasks where artwork.allowsCellular {
            artwork.task.cancel()
            containerArtworkTasks[id] = nil
            pendingContainerArtworkIDs.insert(id)
        }
    }

    /// 後に頼まれた順。先頭へ 1 つずつ戻すと、元の順番に並ぶ。
    private var downloadingIDs: [String] {
        jobs.filter { if case .downloading = tasksByTrackID[$0.key] { true } else { false } }
            .sorted { $0.value.enqueuedOrder > $1.value.enqueuedOrder }.map(\.key)
    }

    // MARK: アルバムやプレイリスト自身の画像

    /// 画像も曲と同じ回線の制限に従う。今は使えない回線なら、使えるようになるまで覚えておく。
    func fetchContainerArtwork(_ id: String) {
        guard let session, let client, let container = containersByID[id], containerArtworkTasks[id] == nil else {
            return
        }
        guard !isWaitingForWiFi, !awaitingCredentialRenewal else {
            pendingContainerArtworkIDs.insert(id)
            return
        }
        let pipeline = pipeline(client: client, session: session)
        let allowsCellular = !isWiFiOnly
        let task = Task {
            let isSettled = await pipeline.saveArtworkOnly(for: container, allowsCellular: allowsCellular)
            // 取り消した側が印を外している。ここで外すと、始め直した方の印を消してしまう。
            guard !Task.isCancelled else { return }
            containerArtworkTasks[id] = nil
            if !isSettled, containersByID[id] != nil { pendingContainerArtworkIDs.insert(id) }
        }
        containerArtworkTasks[id] = (allowsCellular, task)
    }

    func drainPendingContainerArtwork() {
        guard session != nil, !isWaitingForWiFi, !awaitingCredentialRenewal else { return }
        let ids = pendingContainerArtworkIDs
        pendingContainerArtworkIDs = []
        for id in ids { fetchContainerArtwork(id) }
    }
}

// MARK: - 資格情報の失効と、前回の起動から残った受信

extension DownloadStore {
    /// 失効はやり直しても通らない。もう新しいトークンに替わっていれば、止めずにそちらで送り直す。
    func blockUntilRenewal(of credentialTag: String) {
        guard credentialTag == client?.downloadCredentialTag else { return }
        (awaitingCredentialRenewal, blockedCredentialTag) = (true, credentialTag)
        discardResumeData()
    }

    /// 続きのデータには、始めたときのトークンがそのまま入っている。
    func discardResumeData() {
        for id in jobs.keys { jobs[id]?.resumeData = nil }
    }

    func reconcileBackgroundTransfers(for session: DownloadStorageSession) async {
        guard self.session == session else { return }
        if let reconciling { return await reconciling.value }
        let owner = generation
        let task = Task {
            // OS に起こされたときは、届き終えた受信がまだ知らされていない。先に始めると、同じ曲を受け取り直してしまう。
            let bridge = BackgroundDownloadSessionBridge.shared
            await bridge.waitForEvents(identifier: bridge.expectedIdentifier)
            guard generation == owner else { return }
            var policy: (allowsCellular: Bool, credentialTag: String)
            repeat {
                policy = transferPolicy
                let report = await transfer.reconcilePendingTransfers(
                    for: session.account.directoryName, allowsCellular: policy.allowsCellular,
                    credentialTag: policy.credentialTag)
                guard generation == owner else { return }
                adopt(report)
                // 待つ間に設定やトークンが変わったら、前の条件で残した受信を選び直す。
            } while policy != transferPolicy
            reconciling = nil
            reconciledSessionID = session.id
            pump()
        }
        reconciling = task
        await task.value
    }

    private var transferPolicy: (allowsCellular: Bool, credentialTag: String) {
        (!isWiFiOnly, client?.downloadCredentialTag ?? "")
    }

    private func adopt(_ report: BackgroundTransferReconciliation) {
        restartFromStagedFiles(report.stagedTrackIDs)
        // 届き終えた曲は保存するだけなので、受信を待つ曲より先に片付ける。
        let arrived = queue.filter(report.stagedTrackIDs.contains)
        queue = arrived + queue.filter { !report.stagedTrackIDs.contains($0) }
        stagedTrackIDs.formUnion(report.stagedTrackIDs.filter { jobs[$0] != nil })
        for failure in report.failures { adopt(failure) }
    }

    /// 前回の起動の分が届いたと知る前に始めてしまった受信は、続けても同じ曲をもう一度受け取るだけになる。
    private func restartFromStagedFiles(_ stagedTrackIDs: Set<String>) {
        for id in stagedTrackIDs {
            guard case .downloading = tasksByTrackID[id], let attempt = jobs[id]?.attempt,
                attempts.phase(of: attempt) == .transferring
            else { continue }
            running[attempt]?.cancel()
            tasksByTrackID[id] = .queued
            queue.insert(id, at: 0)
            markPendingJobsDirty()
        }
    }

    private func adopt(_ failure: BackgroundFailedTransfer) {
        let descriptor = failure.descriptor
        let id = descriptor.trackID
        // もう始め直しているなら、その結果に任せる。
        guard var job = jobs[id], job.attempt == nil else { return }
        let isCurrent = descriptor.credentialTag == client?.downloadCredentialTag
        let canContinue =
            isCurrent && !awaitingCredentialRenewal && descriptor.quality == job.quality
            && !(descriptor.allowsCellular && isWiFiOnly)
        (job.resumeData, job.allowsCellular) = (canContinue ? failure.resumeData : nil, descriptor.allowsCellular)
        jobs[id] = job
        let reason = DownloadError(failure.error)
        if reason == .http(status: 401) {
            guard isCurrent, !awaitingCredentialRenewal else { return }
            blockUntilRenewal(of: descriptor.credentialTag)
            client?.onUnauthorized?()
            return
        }
        // アプリを強制終了すると、OS は受信を取り消す。利用者には失敗ではないので、待っている順番のまま始め直す。
        let error = failure.error as NSError
        if error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled { return }
        if tasksByTrackID[id] == .queued { markFailed(id, reason) }
    }

    /// 画面に戻ったとき。読めなかった一覧や、書けなかった控えをもう一度試す。
    func handleForegroundResume() async {
        let wasLoaded = session != nil
        loadIfNeeded()
        await waitUntilLoaded()
        guard let session else { return }
        // 読み込んだばかりなら、突き合わせも済んでいる。
        if wasLoaded { await reconcileBackgroundTransfers(for: session) }
        guard self.session == session else { return }
        retryPendingContainers()
        persistPendingJobsIfNeeded()
        await retryJobsAwaitingStorage()
        guard self.session == session else { return }
        let stranded = jobs.filter { id, job in
            tasksByTrackID[id] == .queued && job.attempt == nil && !queue.contains(id)
        }
        queue += stranded.sorted { $0.value.enqueuedOrder < $1.value.enqueuedOrder }.map(\.key)
        drainPendingContainerArtwork()
        pump()
    }

    /// 控えを書けずに失敗した曲。まだ書けないうちに始め直すと、画面に戻るたびに同じ失敗を知らせてしまう。
    private func retryJobsAwaitingStorage() async {
        func waiting() -> [DownloadJob] {
            jobs.values.filter { job in
                guard job.isAwaitingStorage, case .failed = tasksByTrackID[job.item.id] else { return false }
                return true
            }
        }
        guard !waiting().isEmpty else { return }
        await pendingJobsPersistTask?.value
        guard !pendingJobsDirty else { return }
        for job in waiting().sorted(by: { $0.enqueuedOrder < $1.enqueuedOrder }) { requeue(job.item.id) }
    }

    /// 背景での受信が終わり、OS に起こされたとき。届いた曲を保存し終え、次の曲を OS に任せてから、止めてよいと知らせる。
    func handleBackgroundSessionWakeup(identifier: String) async {
        let bridge = BackgroundDownloadSessionBridge.shared
        let registration = bridge.registration(for: identifier)
        loadIfNeeded()
        await waitUntilLoaded()
        // 知らせが揃う前に突き合わせると、これから届く曲を見落とす。
        await bridge.waitForEvents(identifier: identifier)
        if let session {
            // 揃う前に始まっていた突き合わせに合流すると、同じように見落とす。
            await reconciling?.value
            await reconcileBackgroundTransfers(for: session)
            pump()
            await waitUntilSuspendable(session)
        }
        bridge.markStoreSettled(identifier: identifier, registration: registration)
    }

    /// 1 曲済むたびに次の曲が始まり、控えも書き直される。どれも残っていないと一度に確かめられるまで待つ。
    private func waitUntilSuspendable(_ session: DownloadStorageSession) async {
        while self.session == session {
            if let task = stagedTrackIDs.compactMap({ jobs[$0]?.attempt }).compactMap({ running[$0] }).first {
                await task.value
            } else if !attempts.isHandedOff {
                await attempts.waitUntilHandedOff()
            } else if let saving = pendingJobsPersistTask {
                await saving.value
            } else {
                return
            }
        }
    }
}
