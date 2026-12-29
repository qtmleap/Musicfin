import Foundation
import Synchronization
import os

// MARK: - 一覧の読み込みと切り替え

extension DownloadStore {
    /// 保存済みの一覧を読み終え、前回の起動から残った受信を引き取るまで待つ。
    func waitUntilLoaded() async {
        // 待つ間に接続先が切り替わったら、新しい方を待つ。
        while let current = loading {
            await current.value
            if loading == current { return }
        }
    }

    /// 前の利用者の曲を画面にも受信にも残さない。端末のファイルには触れない。
    /// - Parameter flushesPendingJobs: まだ書けていない頼みごとを、離れる前に端末へ残す。
    func reset(flushesPendingJobs: Bool = true) {
        let unsaved =
            flushesPendingJobs && (pendingJobsDirty || !unpersistedContainerIDs.isEmpty)
            ? session.map { (session: $0, jobs: pendingJobsSnapshot, containers: unpersistedContainers()) } : nil
        // 前の読み込みや書き込みが後から届くと、次に開いた一覧を閉じたり、古い控えで上書きしたりする。
        let predecessors = [pendingResetFlushTask, loading, reconciling, pendingJobsPersistTask].compactMap(\.self)
        generation += 1
        for task in running.values { task.cancel() }
        for artwork in containerArtworkTasks.values { artwork.task.cancel() }
        pendingResetFlushTask = Task { [storage, logger] in
            for task in predecessors { await task.value }
            guard let unsaved else { return }
            do {
                for entry in unsaved.containers {
                    try await storage.saveContainer(entry.container, version: entry.version, session: unsaved.session)
                }
                try await storage.savePendingJobs(unsaved.jobs, session: unsaved.session)
            } catch {
                logger.error("Failed to flush pending downloads: \(error.localizedDescription, privacy: .public)")
            }
        }
        (jobs, queue, loading, session, stagedTrackIDs) = ([:], [], nil, nil, [])
        (reconciling, reconciledSessionID, pendingJobsPersistTask) = (nil, nil, nil)
        (pendingJobsDirty, nextEnqueueOrder) = (false, 0)
        (unpersistedContainerIDs, containerVersions, containerSaves) = ([], [:], [:])
        (pendingContainerArtworkIDs, containerArtworkTasks) = ([], [:])
        (awaitingCredentialRenewal, blockedCredentialTag) = (false, nil)
        (tracksByID, containersByID, tasksByTrackID, errorMessage) = ([:], [:], [:], nil)
        (ledgerState, orphanedBytes) = (.idle, 0)
    }

    func loadIfNeeded() {
        guard let account, session == nil, loading == nil else { return }
        let owner = generation
        ledgerState = .loading
        loading = Task { [previous = pendingResetFlushTask] in
            await previous?.value
            guard generation == owner else { return }
            do {
                let opened = try await storage.open(account)
                guard generation == owner else { return }
                adopt(opened)
                await reconcileBackgroundTransfers(for: opened.session)
            } catch {
                guard generation == owner else { return }
                // 端末のロック中など読めないだけのこともある。次に接続先が決まったときか、次の操作で読み直す。
                logger.error("Failed to open downloads: \(error.localizedDescription, privacy: .public)")
                failLoading()
            }
        }
    }

    /// 待っている曲を「待機中」のまま残すと、いつまでも進まない理由が利用者に分からない。
    private func failLoading() {
        let message = DownloadError.ledgerLoadFailed.localizedDescription
        loading = nil
        ledgerState = .failed(message: message)
        errorMessage = message
        for case (let id, .queued) in tasksByTrackID { tasksByTrackID[id] = .failed(message: message) }
        queue = []
    }

    private func adopt(_ opened: OpenedDownloadStorage) {
        let catalog = opened.catalog
        session = opened.session
        (ledgerState, orphanedBytes) = (
            .loaded(hasUnreadableCatalog: opened.hasUnreadableCatalog), opened.orphanedBytes
        )
        tracksByID = catalog.tracks
        // 読み終える前に頼まれた分の方が新しい。
        containersByID.merge(catalog.containers) { requested, _ in requested }
        for id in jobs.keys where tracksByID[id] != nil { discardJob(id) }
        // 前に読めなかったせいで止めた曲は、読めたので改めて待たせる。
        let loadFailure = DownloadError.ledgerLoadFailed.localizedDescription
        if errorMessage == loadFailure { errorMessage = nil }
        let stopped = jobs.filter { tasksByTrackID[$0.key] == .failed(message: loadFailure) }
        for id in stopped.sorted(by: { $0.value.enqueuedOrder < $1.value.enqueuedOrder }).map(\.key) { requeue(id) }
        restore(catalog.pendingJobs)

        for id in unpersistedContainerIDs { persistContainer(id) }
        // 画像を取る前に終了したアルバムは、曲が残っているうちに取り直す。もう端末にあれば何も送らない。
        let unfinished = catalog.containers.values.filter { $0.trackIDs.contains { jobs[$0] != nil } }
        pendingContainerArtworkIDs.formUnion(unfinished.map(\.id))
        drainPendingContainerArtwork()
        if pendingJobsSnapshot != catalog.pendingJobs { markPendingJobsDirty() }
    }

    /// 前回の起動で頼まれた曲を、読み終える前に頼まれた曲より先に並べる。
    private func restore(_ pendingJobs: [PendingDownloadJob]) {
        let restored = pendingJobs.sorted { ($0.enqueuedOrder, $0.id) < ($1.enqueuedOrder, $1.id) }
        for id in jobs.keys { jobs[id]?.enqueuedOrder += restored.count }
        nextEnqueueOrder += restored.count
        var waiting: [String] = []
        for (order, pending) in restored.enumerated() where jobs[pending.id] == nil && tracksByID[pending.id] == nil {
            var job = DownloadJob(restoring: pending, order: order)
            var state = pending.restoredState
            // つながった知らせは一覧を読む前に届いていることがある。待たずに 1 度だけ試す。
            if case .failed = state, job.isAwaitingNetwork {
                (job.isAwaitingNetwork, job.isAutomaticRetry, state) = (false, true, .queued)
            }
            jobs[pending.id] = job
            tasksByTrackID[pending.id] = state
            if state == .queued { waiting.append(pending.id) }
        }
        queue.insert(contentsOf: waiting, at: 0)
    }
}

// MARK: - 終わっていない曲の控え

extension DownloadStore {
    var pendingJobsSnapshot: [PendingDownloadJob] {
        jobs.map { $0.value.pending(in: tasksByTrackID[$0.key]) }
            .sorted { ($0.enqueuedOrder, $0.id) < ($1.enqueuedOrder, $1.id) }
    }

    func markPendingJobsDirty() {
        pendingJobsMutationVersion += 1
        pendingJobsDirty = true
        persistPendingJobsIfNeeded()
    }

    /// 書いている間の変更は 1 回にまとめて書く。書けなければ印を残し、次の変更か画面に戻ったときに試す。
    /// 書けなかったときも、終わるまでに届いた変更はすべて 1 度は試している。
    func persistPendingJobsIfNeeded() {
        guard pendingJobsDirty, pendingJobsPersistTask == nil, let session else { return }
        let owner = generation
        pendingJobsPersistTask = Task {
            // 切り替えの後なら、印はもう次の利用者のもの。
            defer { if generation == owner { pendingJobsPersistTask = nil } }
            while generation == owner, pendingJobsDirty {
                let version = pendingJobsMutationVersion
                do {
                    try await storage.savePendingJobs(pendingJobsSnapshot, session: session)
                } catch {
                    logger.error("Failed to save pending downloads: \(error.localizedDescription, privacy: .public)")
                    guard generation == owner else { return }
                    pendingJobsPersistError = error
                    // 試している間に届いた変更を、試さないまま書けなかったことにしない。
                    if pendingJobsMutationVersion != version { continue }
                    return
                }
                guard generation == owner else { return }
                (pendingJobsPersistedVersion, pendingJobsPersistError) = (version, nil)
                if pendingJobsMutationVersion == version { pendingJobsDirty = false }
            }
        }
    }

    /// - Returns: 控えを書けなかった理由。書けていれば nil。利用者が切り替わったかは呼び出し側が確かめる。
    func flushPendingJobsBeforeTransfer(trackID: String, session: DownloadStorageSession) async -> (any Error)? {
        guard self.session == session else { return nil }
        for entry in unpersistedContainers(using: trackID) {
            persistContainer(entry.container.id)
            await containerSaves[entry.container.id]?.value
        }
        guard self.session == session else { return nil }
        // この後の変更まで待つと、ほかの曲の操作が続く間は始められない。今の中身が書けていればよい。
        let required = pendingJobsMutationVersion
        persistPendingJobsIfNeeded()
        await pendingJobsPersistTask?.value
        guard self.session == session, pendingJobsDirty, pendingJobsPersistedVersion < required else { return nil }
        return pendingJobsPersistError ?? DownloadError.saveFailed
    }

    /// 控えを書き終え、この受信を始めてよいことを確かめる。書けないか、書いている間に要らなくなっていれば投げる。
    func persistBeforeTransfer(
        _ id: String, _ attempt: UUID, session: DownloadStorageSession
    ) async throws -> DownloadJob {
        let writeFailure = await flushPendingJobsBeforeTransfer(trackID: id, session: session)
        let job = try activeJob(id, attempt, session: session)
        if let writeFailure {
            jobs[id]?.isAwaitingStorage = true
            throw DownloadTransferInterruption(underlying: writeFailure, resumeData: job.resumeData)
        }
        return job
    }

    private func activeJob(_ id: String, _ attempt: UUID, session: DownloadStorageSession) throws -> DownloadJob {
        guard !Task.isCancelled, self.session == session, let job = jobs[id], job.attempt == attempt else {
            throw CancellationError()
        }
        // 止められていても、まだ何も始めていないので、前の続きのデータをそのまま返す。
        guard case .downloading = tasksByTrackID[id] else {
            throw DownloadTransferInterruption(underlying: URLError(.cancelled), resumeData: job.resumeData)
        }
        return job
    }

    /// 変換した方を受け取り始める前に、その音質を控えに残す。次の起動は、控えと音質の合う受信や仮置きだけを引き継ぐ。
    func adoptFallback(
        _ quality: DownloadQuality, for id: String, _ attempt: UUID, session: DownloadStorageSession
    ) async throws {
        var job = try activeJob(id, attempt, session: session)
        let destination = job.destination
        job.adopt(quality)
        // 書いている間は止める相手がいない。渡しておくと、止めた印だけが受信の側に残り続ける。
        job.destination = nil
        jobs[id] = job
        // 受信量は 0 から数え直す。前の値を残すと、追い越すまで進み具合が動かない。
        tasksByTrackID[id] = .downloading(progress: 0, bytesReceived: 0, totalBytes: nil)
        markPendingJobsDirty()
        _ = try await persistBeforeTransfer(id, attempt, session: session)
        jobs[id]?.destination = destination
    }
}

// MARK: - 削除

extension DownloadStore {
    func removeDownload(trackID: String) async { await remove(trackIDs: [trackID], containerIDs: []) }

    /// ほかに保存したアルバムやプレイリストが使っている曲は残す。
    func removeContainer(_ containerID: String, trackIDs: [String] = []) async {
        let shared = Set(containersByID.values.filter { $0.id != containerID }.flatMap(\.trackIDs))
        let shown = resolvedContainerDownload(containerID: containerID, trackIDs: trackIDs).trackIDs
        // 控えごと忘れるので、画面に出ていない控えの曲も消す。残すと、ばらの曲になるか後から受信が再開する。
        let targets = Set(shown).union(containersByID[containerID]?.trackIDs ?? [])
        await remove(trackIDs: targets.subtracting(shared), containerIDs: [containerID])
    }

    /// 一覧に載っていないファイルも含めて空にする。消し切れなければ、端末に実際に残っている状態を見せる。
    func removeAllDownloads() async {
        guard let target = account else { return }
        let removed = Set(tracksByID.keys)
        reset(flushesPendingJobs: false)
        if !removed.isEmpty { onBeforeDeleteTracks?(removed) }
        // 待つ間に利用者が切り替わったら、続きは行わない。
        let owner = generation
        let erasure = Task { [previous = pendingResetFlushTask] in
            await previous?.value
            guard generation == owner else { return }
            await transfer.cancelAndPurgeAccount(accountDirectoryName: target.directoryName)
            guard generation == owner else { return }
            do {
                try await storage.eraseChecked(target)
            } catch {
                logger.error("Failed to erase downloads: \(error.localizedDescription, privacy: .public)")
                if generation == owner { errorMessage = DownloadError.removalFailed.localizedDescription }
            }
        }
        // 消している間に頼まれた曲も、消し終えてから開く一覧に載せる。
        pendingResetFlushTask = erasure
        loadIfNeeded()
        await erasure.value
        guard generation == owner else { return }
        await waitUntilLoaded()
    }

    /// ログアウトした利用者の曲を端末に残さない。再生は呼び出し側が先に止めておく。
    func eraseCurrentAccountDownloads() async {
        guard let target = account ?? lastAccount else { return }
        reset(flushesPendingJobs: false)
        // 同じ利用者がログインし直したときに、空の一覧から読み直させる。
        (client, account, lastAccount, lastCredentialTag) = (nil, nil, nil, nil)
        artworkAccount.withLock { $0 = nil }
        // 自分で選んだログアウトなので、途中で別の利用者に切り替わっても最後まで消す。
        let erasure = Task { [previous = pendingResetFlushTask] in
            await previous?.value
            // 先に OS の受信を止めないと、消した後に届いた曲が仮置き場に残る。
            await transfer.cancelAndPurgeAccount(accountDirectoryName: target.directoryName)
            await storage.erase(target)
        }
        pendingResetFlushTask = erasure
        await erasure.value
    }
}

// MARK: - アルバムやプレイリストの控え

extension DownloadStore {
    /// - Parameter trackID: 渡すと、この曲が入っているものだけを返す。
    func unpersistedContainers(using trackID: String? = nil) -> [VersionedContainer] {
        unpersistedContainerIDs.compactMap { id in
            guard let container = containersByID[id], trackID.map(container.trackIDs.contains) ?? true else {
                return nil
            }
            return VersionedContainer(container: container, version: containerVersions[id] ?? 0)
        }
    }

    func persistContainer(_ id: String) {
        guard let session, containersByID[id] != nil, containerSaves[id] == nil else { return }
        let owner = generation
        containerSaves[id] = Task {
            defer { if generation == owner { containerSaves[id] = nil } }
            while generation == owner, unpersistedContainerIDs.contains(id), let container = containersByID[id] {
                let version = containerVersions[id] ?? 0
                do {
                    try await storage.saveContainer(container, version: version, session: session)
                } catch {
                    logger.error("Failed to save a container: \(error.localizedDescription, privacy: .public)")
                    if generation == owner { pendingContainerArtworkIDs.insert(id) }
                    return
                }
                if generation == owner, containerVersions[id] == version { unpersistedContainerIDs.remove(id) }
            }
            // 控えより先に置いた画像は、どこからも使われていないものとして消されうる。
            if generation == owner { fetchContainerArtwork(id) }
        }
    }

    func retryPendingContainers() {
        for id in unpersistedContainerIDs { persistContainer(id) }
    }

    /// 番号を進めておくと、行き違いに届いた古い書き込みで、消したアルバムが復活しない。
    private func forgetContainer(_ id: String) {
        containersByID[id] = nil
        containerVersions[id, default: 0] += 1
        unpersistedContainerIDs.remove(id)
        pendingContainerArtworkIDs.remove(id)
        containerArtworkTasks.removeValue(forKey: id)?.task.cancel()
    }

    /// 保存済みの曲も待っている曲も無くなったアルバムを外す。
    func dropEmptyContainers() -> Set<String> {
        let empty = containersByID.values.filter { container in
            !container.trackIDs.contains { tracksByID[$0] != nil || jobs[$0] != nil }
        }.map(\.id)
        for id in empty { forgetContainer(id) }
        return Set(empty)
    }

    func persistRemoval(ofTracks trackIDs: Set<String> = [], ofContainers containerIDs: Set<String> = []) {
        guard !trackIDs.isEmpty || !containerIDs.isEmpty else { return }
        Task { await erase(trackIDs: trackIDs, containerIDs: containerIDs) }
    }

    /// 順番が大事。先に一覧から外して新しい再生に使わせず、次に再生中の曲を手放させ、最後にファイルを消す。
    func remove(trackIDs: Set<String>, containerIDs: Set<String>) async {
        let downloaded = trackIDs.filter { tracksByID[$0] != nil }
        let removed = downloaded.union(trackIDs.filter { jobs[$0] != nil })
        for id in trackIDs {
            discardJob(id)
            tracksByID[id] = nil
        }
        for id in containerIDs { forgetContainer(id) }
        let emptied = dropEmptyContainers()
        if !downloaded.isEmpty { onBeforeDeleteTracks?(downloaded) }
        if removed != downloaded { markPendingJobsDirty() }
        await erase(trackIDs: removed, containerIDs: containerIDs.union(emptied))
        pump()
    }

    private func erase(trackIDs: Set<String>, containerIDs: Set<String>) async {
        guard let session else { return }
        // 消すのを待つ間に頼み直されたものは、もう消さない。
        let trackIDs = trackIDs.filter { tracksByID[$0] == nil }
        let containerIDs = containerIDs.filter { containersByID[$0] == nil }
        do {
            try await storage.remove(
                trackIDs: trackIDs, containerIDs: containerIDs,
                containerVersions: containerVersions.filter { containerIDs.contains($0.key) }, session: session)
            guard self.session == session else { return }
            // 行き違いに頼み直されたものは、控えも一緒に消えているので書き直す。
            for id in containerIDs where containersByID[id] != nil {
                unpersistedContainerIDs.insert(id)
                persistContainer(id)
            }
        } catch {
            guard self.session == session else { return }
            logger.error("Failed to remove downloads: \(error.localizedDescription, privacy: .public)")
            errorMessage = DownloadError.removalFailed.localizedDescription
            // ファイルが残っているのに消えたと見せると、容量だけが減らない。
            guard let catalog = await storage.catalog(for: session), self.session == session else { return }
            tracksByID = catalog.tracks
            containersByID = containersByID.filter { unpersistedContainerIDs.contains($0.key) }
                .merging(catalog.containers) { requested, _ in requested }
        }
        if trackIDs.contains(where: { jobs[$0] != nil }) { markPendingJobsDirty() }
        await refreshAccounting(for: session)
    }

    func refreshAccounting(for session: DownloadStorageSession) async {
        guard let accounting = await storage.storageAccounting(for: session), self.session == session else { return }
        (ledgerState, orphanedBytes) = (
            .loaded(hasUnreadableCatalog: accounting.hasUnreadableCatalog), accounting.orphanedBytes
        )
    }
}
