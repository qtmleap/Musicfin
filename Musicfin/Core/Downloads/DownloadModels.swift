import CryptoKit
import Foundation

/// ダウンロードの置き場所を分ける単位。同じ端末を使う別の利用者に、曲も履歴も見せない。
nonisolated struct DownloadAccountKey: Hashable, Codable, Sendable {
    let serverURL: URL
    let userID: String

    /// サーバーの URL や利用者の ID をファイル名に残さず、使えない文字も避ける。
    /// 再生位置の控えと同じフォルダに揃えるため、`FilePlaybackQueueStore` と同じ作り方にする。
    var directoryName: String {
        String(Self.digest("\(serverURL.absoluteString)|\(userID)").prefix(32))
    }

    static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

nonisolated struct DownloadedTrack: Codable, Sendable, Equatable, Identifiable {
    var id: String { item.id }
    var item: MediaItem
    /// アカウントのフォルダからの相対パス。アプリの更新でコンテナの場所が変わるので、絶対パスは残さない。
    var relativeAudioPath: String
    var artworkItemID: String?
    var hasLyrics: Bool
    var quality: DownloadQuality
    var fileSizeBytes: Int64
    var downloadedAt: Date
}

/// まとめて保存したアルバムやプレイリスト。
nonisolated struct DownloadedContainer: Codable, Sendable, Equatable, Identifiable {
    var id: String { item.id }
    var item: MediaItem
    /// 収録順。プレイリストには同じ曲が何度も入る。
    var trackIDs: [String]
    var downloadedAt: Date
}

/// 保存した順番の付いた控え。追い越された古い書き込みを見分けるために使う。
nonisolated struct VersionedContainer: Sendable, Equatable {
    let container: DownloadedContainer
    let version: Int
}

/// 終わっていない曲の控え。アプリが終了しても、頼まれた曲を忘れずに続きから始める。
nonisolated struct PendingDownloadJob: Codable, Sendable, Equatable, Identifiable {
    enum Status: String, Codable, Sendable, Equatable {
        case queued
        case paused
        case failed
    }

    var id: String { item.id }
    var item: MediaItem
    var quality: DownloadQuality
    var status: Status
    var progress: Double
    var failureMessage: String?
    var isAwaitingNetwork: Bool
    /// 頼まれた順。辞書で持つ側が、再起動の後も同じ順番で始められるようにする。
    var enqueuedOrder: Int
}

/// 一覧の読み込みの進み具合。読めなかったことを「1 曲も無い」と見せないために分ける。
nonisolated enum DownloadLedgerState: Equatable, Sendable {
    case idle
    case loading
    case loaded(hasUnreadableCatalog: Bool)
    case failed(message: String)
}

/// 開いたアカウントの保存先を指す札。消去や切り替えの後に届いた古い書き込みを見分けるために使う。
nonisolated struct DownloadStorageSession: Sendable, Equatable {
    let account: DownloadAccountKey
    let id: UUID
}

/// 開いた直後の保存先の様子。
nonisolated struct OpenedDownloadStorage: Sendable {
    let session: DownloadStorageSession
    let catalog: DownloadCatalog
    let hasUnreadableCatalog: Bool
    /// 一覧のどの曲にも使われていないのに残っている量。
    let orphanedBytes: Int64
}

nonisolated enum DownloadTaskState: Equatable, Sendable {
    case queued
    case downloading(progress: Double, bytesReceived: Int64, totalBytes: Int64?)
    case paused(progress: Double)
    case failed(message: String)

    var progress: Double {
        switch self {
        case .queued, .failed: 0
        case .downloading(let progress, _, _), .paused(let progress): progress
        }
    }
}

nonisolated enum ContainerDownloadStatus: Equatable, Sendable {
    case notDownloaded
    case inProgress(completed: Int, total: Int, fraction: Double, isPaused: Bool)
    case downloaded
    case partiallyDownloaded(completed: Int, total: Int)
    case failed(completed: Int, total: Int, failedCount: Int)

    /// - Parameter states: 保存済みの曲は `isDownloaded` が true。同じ曲は 1 回だけ渡す。
    init(tracks: [(isDownloaded: Bool, state: DownloadTaskState?)]) {
        let total = tracks.count
        let completed = tracks.count { $0.isDownloaded }
        let unfinished = tracks.filter { !$0.isDownloaded }.compactMap(\.state)
        let failed = unfinished.count { if case .failed = $0 { true } else { false } }
        let paused = unfinished.count { if case .paused = $0 { true } else { false } }
        let remaining = unfinished.count - failed
        if total > 0, completed == total {
            self = .downloaded
        } else if remaining > 0 {
            let partial = unfinished.reduce(0) { $0 + $1.progress }
            self = .inProgress(
                completed: completed, total: total, fraction: (Double(completed) + partial) / Double(total),
                isPaused: paused == remaining)
        } else if failed > 0 {
            self = .failed(completed: completed, total: total, failedCount: failed)
        } else {
            self = completed > 0 ? .partiallyDownloaded(completed: completed, total: total) : .notDownloaded
        }
    }
}

/// アルバムやプレイリストの状態と、その状態を数えた曲。
///
/// 状態だけを渡すと、操作する側が別の探し方で曲を選び、「ダウンロード済み」と出ているのに消せないことがある。
nonisolated struct ResolvedContainerDownload: Equatable, Sendable {
    let containerID: String
    /// 収録順。同じ曲は 1 回だけ入る。
    let trackIDs: [String]
    let status: ContainerDownloadStatus
}

/// 端末に残す一覧。1 件の破損ですべてを失わないよう、読めない要素だけを落とす。
nonisolated struct DownloadCatalog: Codable, Sendable, Equatable {
    static let currentSchemaVersion = 1

    var schemaVersion = currentSchemaVersion
    var tracks: [String: DownloadedTrack] = [:]
    var containers: [String: DownloadedContainer] = [:]
    /// 後から加えた項目。古い版は読み飛ばすだけで壊れないので、`schemaVersion` は上げない。
    var pendingJobs: [PendingDownloadJob] = []

    private enum CodingKeys: String, CodingKey { case schemaVersion, tracks, containers, pendingJobs }

    private struct Lossy<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: any Decoder) throws { value = try? Value(from: decoder) }
    }

    init() {}

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        let tracks = try container.decodeIfPresent([Lossy<DownloadedTrack>].self, forKey: .tracks) ?? []
        let containers = try container.decodeIfPresent([Lossy<DownloadedContainer>].self, forKey: .containers) ?? []
        let pendingJobs = try container.decodeIfPresent([Lossy<PendingDownloadJob>].self, forKey: .pendingJobs) ?? []
        self.pendingJobs = pendingJobs.compactMap(\.value)
        self.tracks = Dictionary(tracks.compactMap(\.value).map { ($0.id, $0) }) { _, last in last }
        self.containers = Dictionary(containers.compactMap(\.value).map { ($0.id, $0) }) { _, last in last }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        // 辞書のまま書くと 1 件の破損で全体が読めなくなるので、要素ごとに読める配列にする。
        try container.encode(tracks.values.sorted { $0.id < $1.id }, forKey: .tracks)
        try container.encode(containers.values.sorted { $0.id < $1.id }, forKey: .containers)
        try container.encode(
            pendingJobs.sorted { ($0.enqueuedOrder, $0.id) < ($1.enqueuedOrder, $1.id) }, forKey: .pendingJobs)
    }
}

nonisolated enum DownloadError: LocalizedError, Equatable, Sendable {
    /// サーバーの管理者がこの利用者のダウンロードを許可していない。やり直しても通らない。
    case permissionDenied
    case http(status: Int)
    case emptyFile
    /// 端末では鳴らせない形式か、そもそも音声ではない応答。
    case unsupportedFormat
    /// 応答は成功でも、音声が最後まで入っていない。
    case incompleteAudio
    case storageFull
    case wifiRequired
    case network
    case saveFailed
    case removalFailed
    case ledgerLoadFailed

    var errorDescription: String? {
        switch self {
        case .permissionDenied: String(localized: "サーバーでダウンロードが許可されていません。")
        case .unsupportedFormat:
            String(localized: "この端末で再生できる形式で受け取れませんでした。ダウンロードの音質を変えてお試しください。")
        case .incompleteAudio:
            String(localized: "音声ファイルが途中で切れていたためダウンロードできませんでした。もう一度お試しください。")
        case .storageFull: String(localized: "空き容量が不足しているためダウンロードできませんでした。")
        case .wifiRequired: String(localized: "Wi-Fi に接続するとダウンロードを開始します。")
        case .network: String(localized: "通信が途切れたためダウンロードできませんでした。")
        case .http, .emptyFile, .saveFailed: String(localized: "ダウンロードできませんでした。もう一度お試しください。")
        case .removalFailed: String(localized: "ダウンロードを削除できませんでした。もう一度お試しください。")
        case .ledgerLoadFailed: String(localized: "ダウンロード一覧を読み込めませんでした。もう一度お試しください。")
        }
    }

    /// 通信層やファイル操作の失敗を、画面で案内できる理由にまとめる。
    init(_ error: any Error) {
        if let error = error as? DownloadError {
            self = error
            return
        }
        let codes = Self.chain(error).map { ($0.domain, $0.code) }
        func has(_ domain: String, _ values: [Int]) -> Bool {
            codes.contains { $0.0 == domain && values.contains($0.1) }
        }
        if has(NSPOSIXErrorDomain, [Int(ENOSPC)]) || has(NSCocoaErrorDomain, [NSFileWriteOutOfSpaceError]) {
            self = .storageFull
        } else if has(
            NSURLErrorDomain,
            [
                NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut,
                NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed,
                NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff,
            ])
        {
            self = .network
        } else {
            self = .saveFailed
        }
    }

    private static func chain(_ error: any Error) -> [NSError] {
        let error = error as NSError
        return [error] + error.underlyingErrors.flatMap(chain)
    }
}

/// 受け取り終えた 1 ファイル。中身は要求時に渡した一時ファイルの場所にある。
nonisolated struct DownloadTransferResult: Codable, Sendable, Equatable {
    var byteCount: Int64
    var fileExtension: String
}

nonisolated extension DownloadTransferResult {
    /// 失敗の応答もファイルとして届く。確かめずに保存すると、エラーの本文を曲として扱ってしまう。
    init(validating file: URL, response: URLResponse?) throws {
        guard let http = response as? HTTPURLResponse else { throw DownloadError.emptyFile }
        guard (200..<300).contains(http.statusCode) else {
            throw http.statusCode == 403 ? DownloadError.permissionDenied : .http(status: http.statusCode)
        }
        guard let fileExtension = DownloadFileType.fileExtension(for: http) else {
            throw DownloadError.unsupportedFormat
        }
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0 else { throw DownloadError.emptyFile }
        self.init(byteCount: Int64(size), fileExtension: fileExtension)
    }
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

nonisolated extension URL {
    /// 何度でも取り直せる曲で、利用者の iCloud の容量を使わない（App Store 審査ガイドライン 2.23）。
    func excludeFromBackup() throws {
        var url = self
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }
}
