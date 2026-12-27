import Foundation
import Synchronization

/// 受け取り終えた 1 ファイル。中身は要求時に渡した一時ファイルの場所にある。
nonisolated struct DownloadTransferResult: Sendable, Equatable {
    var byteCount: Int64
    var fileExtension: String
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

    /// 続きから始められる形で止める。止まると `download` が `DownloadTransferInterruption` を投げる。
    func pause(destination: URL)
}

/// 端末で鳴らせるファイルかを、応答の名前と種類から見分ける。
///
/// 鳴らせないものを保存すると、圏外で初めて再生に失敗し、そのときにはもう取り直せない。
nonisolated enum DownloadFileType {
    /// AVFoundation が読める入れ物の拡張子と、保存に使う名前。`alac` の名前のままでは中身が正しくても開けない。
    private static let playable: [String: String] = [
        "m4a": "m4a", "m4b": "m4b", "mp4": "mp4", "alac": "m4a", "aac": "aac", "mp3": "mp3", "flac": "flac",
        "wav": "wav", "aiff": "aiff", "aif": "aif", "aifc": "aifc", "caf": "caf",
    ]
    /// 名前がこれなら、応答の種類が何であっても鳴らせない。
    private static let unplayable: Set<String> = [
        "ogg", "oga", "opus", "webm", "weba", "mka", "mkv", "wma", "asf", "ape", "wv", "tta", "tak", "mpc", "dsf",
        "dff", "htm", "html", "json", "xml", "txt",
    ]
    private static let mimeTypes: [String: String] = [
        "audio/flac": "flac", "audio/x-flac": "flac",
        "audio/mp4": "m4a", "audio/x-m4a": "m4a", "audio/m4a": "m4a", "video/mp4": "m4a", "audio/alac": "m4a",
        "audio/m4b": "m4b", "audio/x-m4b": "m4b",
        "audio/mpeg": "mp3", "audio/mp3": "mp3",
        "audio/aac": "aac", "audio/x-aac": "aac", "audio/aacp": "aac", "audio/vnd.dlna.adts": "aac",
        "audio/wav": "wav", "audio/x-wav": "wav", "audio/wave": "wav", "audio/vnd.wave": "wav",
        "audio/aiff": "aiff", "audio/x-aiff": "aiff", "audio/x-caf": "caf",
    ]
    /// サーバーが中身を知らないときの種類。鳴らせない証拠にはならない。
    private static let unknownTypes: Set<String> = ["application/octet-stream", "binary/octet-stream"]

    /// AVFoundation はローカルのファイルを拡張子で見分けるので、合わない名前で保存すると再生できない。
    /// 元のファイル名を優先し、無ければ応答の種類から決める。端末で鳴らせないものは `nil`。
    static func fileExtension(for response: URLResponse) -> String? {
        let type = response.mimeType?.lowercased()
        // 公衆 Wi-Fi のログイン画面や JSON エラー応答は、ファイル名に拡張子が付いていても拒否する。
        if let type, !unknownTypes.contains(type), mimeTypes[type] == nil { return nil }
        var name = ""
        if (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition") != nil {
            name = ((response.suggestedFilename ?? "") as NSString).pathExtension.lowercased()
        }
        // 名前はサーバーから届くので、知っている音声の拡張子だけをパスに使う。
        if let known = playable[name] { return known }
        if unplayable.contains(name) { return nil }
        guard let type, !unknownTypes.contains(type) else { return nil }
        return mimeTypes[type]
    }
}

/// `URLSessionDownloadTask` による実装。ロスレスの曲は大きいので、本文をメモリに載せずファイルへ直接書かせる。
nonisolated final class URLSessionDownloadTransferClient: DownloadTransferClient {
    private let delegate = DownloadSessionDelegate()
    private let session: URLSession

    static func sessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.default
        // 保存先はダウンロードの領域だけにし、同じ曲を URLCache に二重に残さない。
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        // 変換を伴う応答は最初の 1 バイトまで時間がかかるので、画面の取得より長く待つ。
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 6 * 60 * 60
        return configuration
    }

    init(configuration: URLSessionConfiguration = sessionConfiguration()) {
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    deinit {
        // セッションは無効にするまで delegate を手放さない。
        session.invalidateAndCancel()
    }

    func download(
        _ request: URLRequest, resumeData: Data?, to destination: URL,
        onProgress: @escaping @Sendable (_ received: Int64, _ expected: Int64) -> Void
    ) async throws -> DownloadTransferResult {
        try Task.checkCancellation()
        defer { delegate.forgetPause(destination: destination) }
        let task =
            resumeData.map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard
                    delegate.register(
                        task, destination: destination, onProgress: onProgress, continuation: continuation)
                else { return }
                task.resume()
                // 登録より先に取り消されていると、完了の通知が届かず待ち続けてしまう。
                if Task.isCancelled { delegate.cancel(task) }
            }
        } onCancel: {
            delegate.cancel(task)
        }
    }

    func pause(destination: URL) { delegate.pause(destination: destination) }
}

/// 不変条件: 可変の状態はすべて `state` のロックの中だけで触る。`continuation` はロック内で取り外した側だけが、
/// ロックを放してから 1 度だけ再開する。再開した先が同じロックを取っても行き詰まらず、二重にも再開しない。
private nonisolated final class DownloadSessionDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    typealias Continuation = CheckedContinuation<DownloadTransferResult, any Error>

    private struct Job {
        let task: URLSessionDownloadTask
        let destination: URL
        let onProgress: @Sendable (Int64, Int64) -> Void
        let continuation: Continuation
        var outcome: Result<DownloadTransferResult, any Error>?
        var lastReport: ContinuousClock.Instant?
    }

    private struct State {
        var jobs: [Int: Job] = [:]
        /// 登録より先に届いた一時停止。覚えておかないと、止めたはずの受信が始まってしまう。
        var earlyPauses: Set<URL> = []
    }

    private let state = Mutex(State())

    /// 既に止められていたら登録せずに失敗させ、false を返す。
    func register(
        _ task: URLSessionDownloadTask, destination: URL,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void, continuation: Continuation
    ) -> Bool {
        let isPaused = state.withLock { state in
            if state.earlyPauses.remove(destination) != nil { return true }
            state.jobs[task.taskIdentifier] = Job(
                task: task, destination: destination, onProgress: onProgress, continuation: continuation)
            return false
        }
        guard isPaused else { return true }
        task.cancel()
        continuation.resume(
            throwing: DownloadTransferInterruption(underlying: URLError(.cancelled), resumeData: nil))
        return false
    }

    func forgetPause(destination: URL) { state.withLock { _ = $0.earlyPauses.remove(destination) } }

    func cancel(_ task: URLSessionDownloadTask, throwing error: any Error = CancellationError()) {
        let job = state.withLock { $0.jobs.removeValue(forKey: task.taskIdentifier) }
        task.cancel()
        job?.continuation.resume(throwing: error)
    }

    func pause(destination: URL) {
        let task = state.withLock { state in
            let task = state.jobs.values.first { $0.destination == destination }?.task
            if task == nil { state.earlyPauses.insert(destination) }
            return task
        }
        // 続きのデータは完了の通知のエラーにも入っていて、通信の途切れと同じ経路で受け取れる。
        task?.cancel { _ in }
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
            return job.onProgress
        }
        report?(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL
    ) {
        guard let destination = state.withLock({ $0.jobs[downloadTask.taskIdentifier]?.destination }) else { return }
        // このメソッドから戻ると一時ファイルは消されるので、ここで同期的に移し終える。
        let outcome = Result { try Self.accept(location, response: downloadTask.response, destination: destination) }
        let isAccepted = state.withLock { state in
            guard state.jobs[downloadTask.taskIdentifier] != nil else { return false }
            state.jobs[downloadTask.taskIdentifier]?.outcome = outcome
            return true
        }
        // 移している間に取り消されたら、受け取り手がいないファイルを残さない。
        if !isAccepted { try? FileManager.default.removeItem(at: destination) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let job = state.withLock({ $0.jobs.removeValue(forKey: task.taskIdentifier) }) else { return }
        if let error {
            let resumeData = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
            job.continuation.resume(
                throwing: DownloadTransferInterruption(underlying: error, resumeData: resumeData))
        } else {
            job.continuation.resume(with: job.outcome ?? .failure(DownloadError.emptyFile))
        }
    }

    private static func accept(
        _ location: URL, response: URLResponse?, destination: URL
    ) throws -> DownloadTransferResult {
        guard let http = response as? HTTPURLResponse else { throw DownloadError.emptyFile }
        // 失敗の応答もファイルとして届く。確かめずに保存すると、エラーの本文を曲として扱ってしまう。
        guard (200..<300).contains(http.statusCode) else {
            throw http.statusCode == 403 ? DownloadError.permissionDenied : .http(status: http.statusCode)
        }
        guard let fileExtension = DownloadFileType.fileExtension(for: http) else {
            throw DownloadError.unsupportedFormat
        }
        let size = try location.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0 else { throw DownloadError.emptyFile }
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: location, to: destination)
        return DownloadTransferResult(byteCount: Int64(size), fileExtension: fileExtension)
    }
}
