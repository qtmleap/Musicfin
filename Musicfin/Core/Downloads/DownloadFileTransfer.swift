import Foundation
import Synchronization

/// `URLSessionDownloadTask` による実装。ロスレスの曲は大きいので、本文をメモリに載せずファイルへ直接書かせる。
nonisolated final class URLSessionDownloadTransferClient: DownloadTransferClient {
    static let backgroundSessionIdentifier = "jp.qleap.musicfin.downloads.background"

    private let delegate: DownloadSessionDelegate
    /// 前回の起動から残った受信をテストで再現するため、外からも触れるようにしておく。
    let session: URLSession

    static func sessionConfiguration() -> URLSessionConfiguration { configured(.default) }

    /// アプリが止まっている間も OS に受信を続けさせる。
    static func backgroundSessionConfiguration(
        identifier: String = backgroundSessionIdentifier
    ) -> URLSessionConfiguration {
        let configuration = configured(.background(withIdentifier: identifier))
        // 利用者が今ほしいと頼んだ曲なので、OS の都合のよい時間まで待たせない。
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        return configuration
    }

    private static func configured(_ configuration: URLSessionConfiguration) -> URLSessionConfiguration {
        // 保存先はダウンロードの領域だけにし、同じ曲を URLCache に二重に残さない。
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        // 変換を伴う応答は最初の 1 バイトまで時間がかかるので、画面の取得より長く待つ。
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 6 * 60 * 60
        return configuration
    }

    init(
        configuration: URLSessionConfiguration = sessionConfiguration(),
        stagingDirectory: URL = BackgroundStagingStore.defaultDirectory
    ) {
        delegate = DownloadSessionDelegate(staging: BackgroundStagingStore(stagingDirectory: stagingDirectory))
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    deinit {
        // セッションは無効にするまで delegate を手放さない。背景の受信は次の起動で引き継ぐので、止めずに離れる。
        if session.configuration.identifier == nil {
            session.invalidateAndCancel()
        } else {
            session.finishTasksAndInvalidate()
        }
    }

    func download(
        _ request: URLRequest, resumeData: Data?, to destination: URL,
        onProgress: @escaping @Sendable (_ received: Int64, _ expected: Int64) -> Void
    ) async throws -> DownloadTransferResult {
        try await download(
            request, descriptor: nil, resumeData: resumeData, to: destination, onProgress: onProgress)
    }

    func download(
        _ request: URLRequest, descriptor: BackgroundTaskDescriptor?, resumeData: Data?, to destination: URL,
        onPhase: @escaping @Sendable (DownloadAttemptPhase) -> Void,
        onProgress: @escaping @Sendable (_ received: Int64, _ expected: Int64) -> Void
    ) async throws -> DownloadTransferResult {
        try Task.checkCancellation()
        defer { delegate.forgetPause(destination: destination) }
        let existing = descriptor == nil ? [] : await downloadTasks()
        // 待つ間に取り消されていたら、届き終えたファイルを引き取らずに残す。引き取ると、一緒に捨ててしまう。
        try Task.checkCancellation()
        let session = session
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.begin(
                    DownloadSessionDelegate.Ticket(
                        destination: destination, descriptor: descriptor, onPhase: onPhase,
                        onProgress: onProgress, continuation: continuation), existing: existing
                ) {
                    let task =
                        resumeData.map { session.downloadTask(withResumeData: $0) }
                        ?? session.downloadTask(with: request)
                    task.taskDescription = descriptor?.taskDescription
                    return task
                }
                // 登録より先に取り消されていると、完了の通知が届かず待ち続けてしまう。
                if Task.isCancelled { delegate.cancel(destination: destination) }
            }
        } onCancel: {
            delegate.cancel(destination: destination)
        }
    }

    func pause(destination: URL) { delegate.pause(destination: destination) }

    func reconcilePendingTransfers(
        for accountDirectoryName: String, allowsCellular: Bool, credentialTag: String
    ) async -> BackgroundTransferReconciliation {
        delegate.reconcile(
            await downloadTasks(), account: accountDirectoryName, allowsCellular: allowsCellular,
            credentialTag: credentialTag)
    }

    func cancelAndPurgeAccount(accountDirectoryName: String) async {
        delegate.purge(await downloadTasks(), account: accountDirectoryName)
    }

    private func downloadTasks() async -> [URLSessionDownloadTask] {
        await session.allTasks.compactMap { $0 as? URLSessionDownloadTask }
    }
}

/// 不変条件: 可変の状態と仮置き場はすべて `state` のロックの中だけで触る。`continuation` はロック内で取り外した側だけが、
/// ロックを放してから 1 度だけ再開する。再開した先が同じロックを取っても行き詰まらず、二重にも再開しない。
private nonisolated final class DownloadSessionDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    struct Ticket: Sendable {
        let destination: URL
        let descriptor: BackgroundTaskDescriptor?
        let onPhase: @Sendable (DownloadAttemptPhase) -> Void
        let onProgress: @Sendable (Int64, Int64) -> Void
        let continuation: CheckedContinuation<DownloadTransferResult, any Error>

        /// 待っている側が動き出すより先に、OS の完了の知らせが届きうる。まだ受信中と見せないよう、先に段階を進める。
        func finish(with result: Result<DownloadTransferResult, any Error>) {
            onPhase(.finalizing)
            continuation.resume(with: result)
        }
    }

    private struct Job {
        let task: URLSessionDownloadTask
        let ticket: Ticket
        var outcome: Result<DownloadTransferResult, any Error>?
        var lastReport: ContinuousClock.Instant?
    }

    private struct State {
        var jobs: [Int: Job] = [:]
        /// 登録より先に届いた一時停止。覚えておかないと、止めたはずの受信が始まってしまう。
        var earlyPauses: Set<URL> = []
        /// こちらから止めた受信。後から届く通知を、前回の起動から残った失敗と取り違えない。
        var locallyCancelledTaskIDs: Set<Int> = []
        /// 受け取り手のいない受信の結果。HTTP の失敗は完了の通知ではエラーにならないので、ここで覚えておく。
        var orphanOutcomes: [Int: Result<BackgroundStagedEntry, any Error>] = [:]
        var orphanFailures: [BackgroundFailedTransfer] = []
    }

    private enum Start {
        case finished(Result<DownloadTransferResult, any Error>)
        case running(URLSessionDownloadTask)
    }

    private let state = Mutex(State())
    private let staging: BackgroundStagingStore

    init(staging: BackgroundStagingStore) { self.staging = staging }

    /// 届き終えたファイル、続いている受信の順に探し、どちらも無いときだけ新しく始める。
    func begin(_ ticket: Ticket, existing: [URLSessionDownloadTask], makeTask: () -> URLSessionDownloadTask) {
        let (start, superseded) = state.withLock { state -> (Start, [URLSessionDownloadTask]) in
            if state.earlyPauses.remove(ticket.destination) != nil {
                let refusal = DownloadTransferInterruption(underlying: URLError(.cancelled), resumeData: nil)
                return (.finished(.failure(refusal)), [])
            }
            guard let descriptor = ticket.descriptor else {
                return (.running(Self.register(makeTask(), for: ticket, in: &state)), [])
            }
            // やり直す曲の古い失敗を、後から新しい受信の失敗として知らせない。
            state.orphanFailures.removeAll { $0.descriptor.isSameTrack(as: descriptor) }
            var live = existing.filter { task in
                Self.isLive(task) && state.jobs[task.taskIdentifier] == nil
                    && !state.locallyCancelledTaskIDs.contains(task.taskIdentifier)
                    && BackgroundTaskDescriptor(task: task)?.isSameTrack(as: descriptor) == true
            }
            let staged = staging.findMatching(for: descriptor)
            let attached =
                staged == nil
                ? live.firstIndex { BackgroundTaskDescriptor(task: $0)?.matchesLiveTask(descriptor) == true }
                    .map { live.remove(at: $0) } : nil
            // 条件の合わない受信を残すと、同じ曲を二重に受け取り、許していない回線も使い続ける。
            state.locallyCancelledTaskIDs.formUnion(live.map(\.taskIdentifier))
            if let staged {
                let claimed = Result {
                    try staging.moveClaimed(staged, to: ticket.destination)
                    return staged.result
                }
                return (.finished(claimed), live)
            }
            // 音質を変える前に届いた分などは、もう受け取り手が現れない。
            staging.purgeTrack(of: descriptor)
            return (.running(Self.register(attached ?? makeTask(), for: ticket, in: &state)), live)
        }
        for task in superseded { task.cancel() }
        switch start {
        case .finished(let result): ticket.finish(with: result)
        case .running(let task):
            if task.countOfBytesReceived > 0 {
                ticket.onProgress(task.countOfBytesReceived, task.countOfBytesExpectedToReceive)
            }
            task.resume()
            ticket.onPhase(.transferring)
        }
    }

    private static func register(
        _ task: URLSessionDownloadTask, for ticket: Ticket, in state: inout State
    ) -> URLSessionDownloadTask {
        var job = Job(task: task, ticket: ticket)
        // 引き継ぐ直前に失敗の応答を受け取り終えていたら、その理由を失わない。
        if case .failure(let error) = state.orphanOutcomes.removeValue(forKey: task.taskIdentifier) {
            job.outcome = .failure(error)
        }
        state.jobs[task.taskIdentifier] = job
        return task
    }

    private static func isLive(_ task: URLSessionTask) -> Bool { task.state == .running || task.state == .suspended }

    func forgetPause(destination: URL) { state.withLock { _ = $0.earlyPauses.remove(destination) } }

    func cancel(destination: URL) {
        let task = state.withLock { $0.jobs.values.first { $0.ticket.destination == destination }?.task }
        if let task { cancel(task) }
    }

    private func cancel(_ task: URLSessionDownloadTask, throwing error: any Error = CancellationError()) {
        let job = state.withLock { state in
            state.locallyCancelledTaskIDs.insert(task.taskIdentifier)
            return state.jobs.removeValue(forKey: task.taskIdentifier)
        }
        task.cancel()
        job?.ticket.finish(with: .failure(error))
    }

    func pause(destination: URL) {
        let task = state.withLock { state in
            let task = state.jobs.values.first { $0.ticket.destination == destination }?.task
            if task == nil { state.earlyPauses.insert(destination) }
            return task
        }
        // 続きのデータは完了の通知のエラーにも入っていて、通信の途切れと同じ経路で受け取れる。
        task?.cancel { _ in }
    }

    func reconcile(
        _ tasks: [URLSessionDownloadTask], account: String, allowsCellular: Bool, credentialTag: String
    ) -> BackgroundTransferReconciliation {
        let (result, unusable) = state.withLock { state in
            var result = BackgroundTransferReconciliation()
            var unusable: [URLSessionDownloadTask] = []
            for task in tasks where Self.isLive(task) && !state.locallyCancelledTaskIDs.contains(task.taskIdentifier) {
                guard let descriptor = BackgroundTaskDescriptor(task: task), descriptor.accountDirectoryName == account
                else { continue }
                let isAllowed = allowsCellular || !descriptor.allowsCellular
                if state.jobs[task.taskIdentifier] != nil || (isAllowed && descriptor.credentialTag == credentialTag) {
                    result.liveTrackIDs.insert(descriptor.trackID)
                } else {
                    state.locallyCancelledTaskIDs.insert(task.taskIdentifier)
                    unusable.append(task)
                }
            }
            result.stagedTrackIDs = staging.stagedTrackIDs(for: account)
            result.failures = state.orphanFailures.filter { $0.descriptor.accountDirectoryName == account }
            state.orphanFailures.removeAll { $0.descriptor.accountDirectoryName == account }
            return (result, unusable)
        }
        for task in unusable { task.cancel() }
        return result
    }

    func purge(_ tasks: [URLSessionDownloadTask], account: String) {
        let (cancelled, dropped) = state.withLock { state in
            // 一覧を待つ間に始まった受信も逃さない。
            let dropped = state.jobs.values.filter { $0.ticket.descriptor?.accountDirectoryName == account }
            let orphans = tasks.filter { BackgroundTaskDescriptor(task: $0)?.accountDirectoryName == account }
            let cancelled = orphans + dropped.map(\.task)
            for id in cancelled.map(\.taskIdentifier) {
                state.locallyCancelledTaskIDs.insert(id)
                (state.jobs[id], state.orphanOutcomes[id]) = (nil, nil)
            }
            state.orphanFailures.removeAll { $0.descriptor.accountDirectoryName == account }
            staging.purgeAccount(account)
            return (cancelled, dropped)
        }
        for task in cancelled { task.cancel() }
        for job in dropped { job.ticket.finish(with: .failure(CancellationError())) }
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        // 通知は 1 秒に何十回も届く。そのまま渡すと、進み具合を出している画面がその回数だけ描き直される。
        let now = ContinuousClock.now
        // 鳴らせない形式と分かっている大きなファイルを、最後まで受け取ってから捨てない。
        if let http = downloadTask.response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
            DownloadFileType.fileExtension(for: http) == nil
        {
            return cancel(downloadTask, throwing: DownloadError.unsupportedFormat)
        }
        let report = state.withLock { state -> (@Sendable (Int64, Int64) -> Void)? in
            guard let job = state.jobs[downloadTask.taskIdentifier] else { return nil }
            if let last = job.lastReport, now - last < .milliseconds(250) { return nil }
            state.jobs[downloadTask.taskIdentifier]?.lastReport = now
            return job.ticket.onProgress
        }
        report?(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL
    ) {
        // このメソッドから戻ると一時ファイルは消されるので、ここで同期的に移し終える。移すのは名前の付け替えだけで、
        // ロックの中で済ませれば、その間の取り消しや引き継ぎと行き違わない。
        state.withLock { state in
            let id = downloadTask.taskIdentifier
            guard !state.locallyCancelledTaskIDs.contains(id) else { return }
            if let job = state.jobs[id] {
                state.jobs[id]?.outcome = Result {
                    let result = try DownloadTransferResult(validating: location, response: downloadTask.response)
                    let destination = job.ticket.destination
                    try FileManager.default.createDirectory(
                        at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try FileManager.default.moveItem(at: location, to: destination)
                    return result
                }
            } else if let descriptor = BackgroundTaskDescriptor(task: downloadTask) {
                state.orphanOutcomes[id] = Result {
                    let result = try DownloadTransferResult(validating: location, response: downloadTask.response)
                    return try staging.stage(location: location, descriptor: descriptor, result: result)
                }
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let resumeData = (error as NSError?)?.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        let job = state.withLock { state -> Job? in
            let outcome = state.orphanOutcomes.removeValue(forKey: task.taskIdentifier)
            if state.locallyCancelledTaskIDs.remove(task.taskIdentifier) != nil { return nil }
            if let job = state.jobs.removeValue(forKey: task.taskIdentifier) { return job }
            guard let descriptor = BackgroundTaskDescriptor(task: task) else { return nil }
            var failure = error
            if failure == nil {
                switch outcome {
                case .success: return nil
                case .failure(let rejection): failure = rejection
                case nil: failure = DownloadError.emptyFile
                }
            }
            if let failure {
                state.orphanFailures.append(
                    BackgroundFailedTransfer(descriptor: descriptor, error: failure, resumeData: resumeData))
            }
            return nil
        }
        guard let job else { return }
        if let error {
            job.ticket.finish(
                with: .failure(DownloadTransferInterruption(underlying: error, resumeData: resumeData)))
        } else {
            job.ticket.finish(with: job.outcome ?? .failure(DownloadError.emptyFile))
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        guard let identifier = session.configuration.identifier else { return }
        Task { @MainActor in BackgroundDownloadSessionBridge.shared.markEventsFinished(identifier: identifier) }
    }
}
