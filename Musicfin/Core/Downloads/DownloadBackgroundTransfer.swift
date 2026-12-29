import Foundation

// MARK: - 受信の境界

/// 受信 1 回の段階。OS に任せてある間だけは、アプリを止められても失うものがない。
nonisolated enum DownloadAttemptPhase: Sendable, Equatable {
    /// 控えを書いてから、受信を始め終えるまで。
    case handingOff
    /// OS に任せた受信。止められていても続き、終われば起こされる。
    case transferring
    /// 受け取った後の検査・画像と歌詞の取得・保存。ここで止められると、受け取った曲が保存されない。
    case finalizing
}

/// 途中で止まった受信。`resumeData` があれば、受け取り済みの分を捨てずに続きから始められる。
nonisolated struct DownloadTransferInterruption: Error {
    var underlying: any Error
    var resumeData: Data?
}

/// ファイルの受信だけを切り出した境界。通信なしでダウンロードの順番と状態の変化を検証できるようにする。
nonisolated protocol DownloadTransferClient: Sendable {
    /// 完了したファイルを `destination` に置く。`Task` を取り消すと受け取り済みの分も捨てる。
    /// - Parameter onProgress: 受信量と全体の量。全体が分からない間は 0 以下の値を渡す。
    func download(
        _ request: URLRequest, resumeData: Data?, to destination: URL,
        onProgress: @escaping @Sendable (_ received: Int64, _ expected: Int64) -> Void
    ) async throws -> DownloadTransferResult

    /// アプリの終了をまたぐ受信。前回から続いている受信や、届き終えて待っているファイルがあれば、それを使う。
    /// - Parameters:
    ///   - descriptor: 次の起動で同じ曲と分かるようにする札。
    ///   - onPhase: 受信を任せ終えたときと、受信が終わったときに呼ぶ。終わりの方は `download` が戻るより先に知らせる。
    func download(
        _ request: URLRequest, descriptor: BackgroundTaskDescriptor?, resumeData: Data?, to destination: URL,
        onPhase: @escaping @Sendable (DownloadAttemptPhase) -> Void,
        onProgress: @escaping @Sendable (_ received: Int64, _ expected: Int64) -> Void
    ) async throws -> DownloadTransferResult

    /// 前回の起動から残っている受信を、今の設定で使えるものだけにして知らせる。失敗は 1 度だけ渡す。
    func reconcilePendingTransfers(
        for accountDirectoryName: String, allowsCellular: Bool, credentialTag: String
    ) async -> BackgroundTransferReconciliation

    /// 利用者の受信をすべて止め、受け取り手を待っているファイルも消す。
    func cancelAndPurgeAccount(accountDirectoryName: String) async

    /// 続きから始められる形で止める。止まると `download` が `DownloadTransferInterruption` を投げる。
    func pause(destination: URL)
}

// MARK: - 前回の起動から残った受信

nonisolated extension JellyfinClient {
    /// トークン本体を残さずに資格情報の世代を見分けるための短いハッシュ。
    var downloadCredentialTag: String {
        String(DownloadAccountKey.digest(accessToken ?? "").prefix(16))
    }
}

/// 受信に付けておく札。アプリが終了した後に OS が続けた受信を、次の起動で元の曲に結び付ける。
nonisolated struct BackgroundTaskDescriptor: Codable, Sendable, Equatable {
    let accountDirectoryName: String
    let trackID: String
    let quality: DownloadQuality
    let allowsCellular: Bool
    let attemptID: UUID
    let credentialTag: String

    init(
        accountDirectoryName: String, trackID: String, quality: DownloadQuality, allowsCellular: Bool,
        attemptID: UUID, credentialTag: String
    ) {
        self.accountDirectoryName = accountDirectoryName
        self.trackID = trackID
        self.quality = quality
        self.allowsCellular = allowsCellular
        self.attemptID = attemptID
        self.credentialTag = credentialTag
    }

    init?(task: URLSessionTask) {
        guard let description = task.taskDescription,
            let descriptor = try? JSONDecoder().decode(Self.self, from: Data(description.utf8))
        else { return nil }
        self = descriptor
    }

    var taskDescription: String? {
        (try? JSONEncoder().encode(self)).flatMap { String(bytes: $0, encoding: .utf8) }
    }

    func isSameTrack(as other: Self) -> Bool {
        accountDirectoryName == other.accountDirectoryName && trackID == other.trackID
    }

    /// 回線の制限と資格情報は要求に焼き込まれているので、違えば受信の途中からは引き継げない。
    func matchesLiveTask(_ other: Self) -> Bool {
        isSameTrack(as: other) && quality == other.quality && allowsCellular == other.allowsCellular
            && credentialTag == other.credentialTag
    }

    /// 受け取り終えたファイルなら、どの回線や資格情報で届いたかは問わない。
    func matchesStagedCompletion(_ other: Self) -> Bool {
        isSameTrack(as: other) && quality == other.quality
    }
}

/// 受け取り手がいない間に届き終えた 1 曲。
nonisolated struct BackgroundStagedEntry: Codable, Sendable, Equatable {
    let descriptor: BackgroundTaskDescriptor
    let audioFilename: String
    let result: DownloadTransferResult
}

nonisolated struct BackgroundFailedTransfer: Sendable {
    let descriptor: BackgroundTaskDescriptor
    let error: any Error
    let resumeData: Data?
}

/// 前回の起動から残っていた受信の様子。
nonisolated struct BackgroundTransferReconciliation: Sendable {
    var stagedTrackIDs: Set<String> = []
    var liveTrackIDs: Set<String> = []
    var failures: [BackgroundFailedTransfer] = []
}

// MARK: - 受け取り手を待つファイル

/// 受け取り手がいない間に届いたファイルの仮置き場。端末の中身だけを正とし、いつ終了しても次の起動で拾える。
///
/// 書き込みと走査が重なると、書いている途中のものを残骸とみなして消してしまう。呼び出し側が 1 つのロックで直列にする。
nonisolated struct BackgroundStagingStore: Sendable {
    /// 一時ファイルの消去に巻き込まれないよう、受信中のファイルとは別の場所に置く。
    static let defaultDirectory = URL.applicationSupportDirectory.appending(
        path: "Musicfin/DownloadStaging", directoryHint: .isDirectory)
    private static let sidecarExtension = "meta"

    let stagingDirectory: URL

    /// 控えを先に書く。音声だけが残ると誰のものか分からず、消すことも使うこともできない。
    @discardableResult
    func stage(
        location: URL, descriptor: BackgroundTaskDescriptor, result: DownloadTransferResult
    ) throws -> BackgroundStagedEntry {
        try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        try stagingDirectory.excludeFromBackup()
        let name = "\(Self.prefix(for: descriptor))\(descriptor.attemptID.uuidString).\(result.fileExtension)"
        let entry = BackgroundStagedEntry(descriptor: descriptor, audioFilename: name, result: result)
        let audio = audioURL(of: entry)
        try? FileManager.default.removeItem(at: audio)
        try JSONEncoder().encode(entry).write(to: sidecarURL(of: entry), options: .atomic)
        do {
            try FileManager.default.moveItem(at: location, to: audio)
            try audio.excludeFromBackup()
        } catch {
            remove(entry)
            throw error
        }
        return entry
    }

    func findMatching(for descriptor: BackgroundTaskDescriptor) -> BackgroundStagedEntry? {
        entries(withPrefix: Self.prefix(for: descriptor)).first {
            $0.descriptor.matchesStagedCompletion(descriptor)
        }
    }

    func stagedTrackIDs(for accountDirectoryName: String) -> Set<String> {
        Set(entries(withPrefix: "\(accountDirectoryName)-").map(\.descriptor.trackID))
    }

    /// 音声から先に移す。途中で終了しても、残った控えは次の走査で片付く。
    func moveClaimed(_ entry: BackgroundStagedEntry, to destination: URL) throws {
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: audioURL(of: entry), to: destination)
        try? FileManager.default.removeItem(at: sidecarURL(of: entry))
    }

    /// 音質を変えた後などに残った、もう使われない分を消す。
    func purgeTrack(of descriptor: BackgroundTaskDescriptor) { removeFiles(withPrefix: Self.prefix(for: descriptor)) }

    func purgeAccount(_ accountDirectoryName: String) { removeFiles(withPrefix: "\(accountDirectoryName)-") }

    /// 曲の ID はサーバーから届くので、そのままファイル名に使わない。
    private static func prefix(for descriptor: BackgroundTaskDescriptor) -> String {
        "\(descriptor.accountDirectoryName)-\(DownloadAccountKey.digest(descriptor.trackID))-"
    }

    private func entries(withPrefix prefix: String) -> [BackgroundStagedEntry] {
        files(withPrefix: prefix).filter { $0.pathExtension == Self.sidecarExtension }.compactMap { sidecar in
            // 端末のロックなどで読めないだけのものは、消さずに次の機会を待つ。
            guard let data = try? Data(contentsOf: sidecar) else { return nil }
            let audio = sidecar.deletingPathExtension()
            guard let entry = try? JSONDecoder().decode(BackgroundStagedEntry.self, from: data),
                entry.audioFilename == audio.lastPathComponent, FileManager.default.fileExists(atPath: audio.path)
            else {
                for file in [audio, sidecar] { try? FileManager.default.removeItem(at: file) }
                return nil
            }
            return entry
        }
    }

    private func files(withPrefix prefix: String) -> [URL] {
        let files = try? FileManager.default.contentsOfDirectory(at: stagingDirectory, includingPropertiesForKeys: nil)
        return files?.filter { $0.lastPathComponent.hasPrefix(prefix) } ?? []
    }

    private func removeFiles(withPrefix prefix: String) {
        for file in files(withPrefix: prefix) { try? FileManager.default.removeItem(at: file) }
    }

    private func remove(_ entry: BackgroundStagedEntry) {
        for file in [audioURL(of: entry), sidecarURL(of: entry)] { try? FileManager.default.removeItem(at: file) }
    }

    private func audioURL(of entry: BackgroundStagedEntry) -> URL {
        stagingDirectory.appending(path: entry.audioFilename, directoryHint: .notDirectory)
    }

    private func sidecarURL(of entry: BackgroundStagedEntry) -> URL {
        audioURL(of: entry).appendingPathExtension(Self.sidecarExtension)
    }
}

// MARK: - 背景での起動

/// OS から預かった完了の知らせを、受信の通知と保存の両方が済んでから返す。
///
/// 先に返すとその場で止められて保存が終わらず、返さないと以後の背景での起動を減らされる。
@MainActor
final class BackgroundDownloadSessionBridge {
    static let shared = BackgroundDownloadSessionBridge()

    var expectedIdentifier: String = URLSessionDownloadTransferClient.backgroundSessionIdentifier
    /// OS が許す時間（約 30 秒）より前に、終わっていなくても返す。
    var deadline: Duration = .seconds(25)
    var onBackgroundSessionEvents: ((_ identifier: String) -> Void)?

    private var pendingHandlers: [String: () -> Void] = [:]
    private var finishedEventIdentifiers: Set<String> = []
    private var settledIdentifiers: Set<String> = []
    private var deadlineTasks: [String: Task<Void, Never>] = [:]
    private var eventWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    /// 預かった回数。前の回の保存が済んだ知らせで、後から預かった分を返さない。
    private var registrations: [String: Int] = [:]

    func register(identifier: String, completionHandler: @escaping () -> Void) {
        // 知らないセッションの通知は届かないので、待たせると期限まで返せない。
        guard identifier == expectedIdentifier else { return completionHandler() }
        let superseded = pendingHandlers.updateValue(completionHandler, forKey: identifier)
        registrations[identifier, default: 0] += 1
        // 前の回を預かっている間に届いた印は、前の回のもの。
        if superseded != nil { finishedEventIdentifiers.remove(identifier) }
        settledIdentifiers.remove(identifier)
        deadlineTasks[identifier]?.cancel()
        deadlineTasks[identifier] = Task { [deadline] in
            // 取り消されたときも待ちは終わる。そのまま進むと、次に預かった分を早く返してしまう。
            guard (try? await Task.sleep(for: deadline)) != nil else { return }
            complete(identifier: identifier)
        }
        superseded?()
        onBackgroundSessionEvents?(identifier)
        completeIfReady(identifier: identifier)
    }

    func markEventsFinished(identifier: String) {
        finishedEventIdentifiers.insert(identifier)
        resumeEventWaiters(identifier: identifier)
        completeIfReady(identifier: identifier)
    }

    func registration(for identifier: String) -> Int { registrations[identifier] ?? 0 }

    /// 預かっている間は、OS が届き終えた受信をすべて知らせるまで待つ。期限を過ぎたら待つのをやめる。
    func waitForEvents(identifier: String) async {
        while pendingHandlers[identifier] != nil, !finishedEventIdentifiers.contains(identifier) {
            await withCheckedContinuation { eventWaiters[identifier, default: []].append($0) }
        }
    }

    private func resumeEventWaiters(identifier: String) {
        for waiter in eventWaiters.removeValue(forKey: identifier) ?? [] { waiter.resume() }
    }

    /// - Parameter registration: 渡すと、その後に預かり直していれば何もしない。
    func markStoreSettled(identifier: String, registration: Int? = nil) {
        if let registration, registration != self.registration(for: identifier) { return }
        settledIdentifiers.insert(identifier)
        completeIfReady(identifier: identifier)
    }

    private func completeIfReady(identifier: String) {
        guard finishedEventIdentifiers.contains(identifier), settledIdentifiers.contains(identifier) else { return }
        complete(identifier: identifier)
    }

    private func complete(identifier: String) {
        // 知らせは預かる前にも届く。返す相手がいないうちは、届いた印を残しておく。
        guard let handler = pendingHandlers.removeValue(forKey: identifier) else { return }
        deadlineTasks.removeValue(forKey: identifier)?.cancel()
        finishedEventIdentifiers.remove(identifier)
        settledIdentifiers.remove(identifier)
        resumeEventWaiters(identifier: identifier)
        handler()
    }
}

// MARK: - 背景での受信を持たない実装の既定

nonisolated extension DownloadTransferClient {
    func download(
        _ request: URLRequest, descriptor: BackgroundTaskDescriptor?, resumeData: Data?, to destination: URL,
        onPhase: @escaping @Sendable (DownloadAttemptPhase) -> Void,
        onProgress: @escaping @Sendable (_ received: Int64, _ expected: Int64) -> Void
    ) async throws -> DownloadTransferResult {
        onPhase(.transferring)
        defer { onPhase(.finalizing) }
        return try await download(request, resumeData: resumeData, to: destination, onProgress: onProgress)
    }

    func download(
        _ request: URLRequest, descriptor: BackgroundTaskDescriptor?, resumeData: Data?, to destination: URL,
        onProgress: @escaping @Sendable (_ received: Int64, _ expected: Int64) -> Void
    ) async throws -> DownloadTransferResult {
        try await download(
            request, descriptor: descriptor, resumeData: resumeData, to: destination, onPhase: { _ in },
            onProgress: onProgress)
    }

    func reconcilePendingTransfers(
        for accountDirectoryName: String, allowsCellular: Bool, credentialTag: String
    ) async -> BackgroundTransferReconciliation { BackgroundTransferReconciliation() }

    func cancelAndPurgeAccount(accountDirectoryName: String) async {}
}
