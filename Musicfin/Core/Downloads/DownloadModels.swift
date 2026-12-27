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

/// 端末に残す一覧。1 件の破損ですべてを失わないよう、読めない要素だけを落とす。
nonisolated struct DownloadCatalog: Codable, Sendable, Equatable {
    static let currentSchemaVersion = 1

    var schemaVersion = currentSchemaVersion
    var tracks: [String: DownloadedTrack] = [:]
    var containers: [String: DownloadedContainer] = [:]

    private enum CodingKeys: String, CodingKey { case schemaVersion, tracks, containers }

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
        self.tracks = Dictionary(tracks.compactMap(\.value).map { ($0.id, $0) }) { _, last in last }
        self.containers = Dictionary(containers.compactMap(\.value).map { ($0.id, $0) }) { _, last in last }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        // 辞書のまま書くと 1 件の破損で全体が読めなくなるので、要素ごとに読める配列にする。
        try container.encode(tracks.values.sorted { $0.id < $1.id }, forKey: .tracks)
        try container.encode(containers.values.sorted { $0.id < $1.id }, forKey: .containers)
    }
}

nonisolated enum DownloadError: LocalizedError, Equatable, Sendable {
    /// サーバーの管理者がこの利用者のダウンロードを許可していない。やり直しても通らない。
    case permissionDenied
    case http(status: Int)
    case emptyFile
    /// 端末では鳴らせない形式か、そもそも音声ではない応答。
    case unsupportedFormat
    case storageFull
    case wifiRequired
    case network
    case saveFailed
    case removalFailed

    var errorDescription: String? {
        switch self {
        case .permissionDenied: String(localized: "サーバーでダウンロードが許可されていません。")
        case .unsupportedFormat:
            String(localized: "この端末で再生できる形式で受け取れませんでした。ダウンロードの音質を変えてお試しください。")
        case .storageFull: String(localized: "空き容量が不足しているためダウンロードできませんでした。")
        case .wifiRequired: String(localized: "Wi-Fi に接続するとダウンロードを開始します。")
        case .network: String(localized: "通信が途切れたためダウンロードできませんでした。")
        case .http, .emptyFile, .saveFailed: String(localized: "ダウンロードできませんでした。もう一度お試しください。")
        case .removalFailed: String(localized: "ダウンロードを削除できませんでした。もう一度お試しください。")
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
