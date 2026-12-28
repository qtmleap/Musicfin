import Foundation

/// 端末へ保存する曲の音質。再生用の `StreamQuality` と違い、変換後も 1 つのファイルとして受け取れる形だけを選ぶ。
nonisolated enum DownloadQuality: String, CaseIterable, Codable, Sendable, Identifiable {
    /// サーバーにあるファイルをそのまま保存する。
    case original
    case high320
    case standard192
    case low128

    var id: String { rawValue }

    /// 変換後の上限（bps）。元のファイルのまま受け取るときは nil。
    var bitrate: Int? {
        switch self {
        case .original: nil
        case .high320: 320_000
        case .standard192: 192_000
        case .low128: 128_000
        }
    }

    var title: String {
        switch self {
        case .original: String(localized: "オリジナル")
        case .high320: String(localized: "高音質")
        case .standard192: String(localized: "標準")
        case .low128: String(localized: "データ節約")
        }
    }

    var detail: String {
        switch self {
        case .original: String(localized: "サーバーのファイルをそのまま保存")
        case .high320: "AAC 320 kbps"
        case .standard192: "AAC 192 kbps"
        case .low128: "AAC 128 kbps"
        }
    }
}

/// アートワークのキャッシュに使う容量の上限。値は MB で、設定にもこのまま保存する。
nonisolated enum ArtworkCacheLimit: Int, CaseIterable, Codable, Sendable, Identifiable {
    case mb256 = 256
    case mb512 = 512
    case gb1 = 1024
    case gb2 = 2048

    var id: Int { rawValue }
    var bytes: Int { rawValue * 1024 * 1024 }

    var title: String {
        switch self {
        case .mb256: "256 MB"
        case .mb512: "512 MB"
        case .gb1: "1 GB"
        case .gb2: "2 GB"
        }
    }
}
