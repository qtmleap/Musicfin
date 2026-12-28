import Foundation
import Observation

/// 再生に関するユーザー設定。アプリ全体で 1 つだけ存在し、変更は次に再生する曲から反映される。
@MainActor
@Observable
final class PlaybackSettings {
    private enum Defaults {
        static let wifiQuality = "playback.quality.wifi"
        static let cellularQuality = "playback.quality.cellular"
        static let downloadQuality = "download.quality"
        static let wifiOnlyDownloads = "download.wifiOnly"
        static let artworkCacheLimit = "cache.artworkLimitMB"
    }

    var wifiQuality: StreamQuality {
        didSet { defaults.set(wifiQuality.rawValue, forKey: Defaults.wifiQuality) }
    }

    var cellularQuality: StreamQuality {
        didSet { defaults.set(cellularQuality.rawValue, forKey: Defaults.cellularQuality) }
    }

    /// 保存する曲の音質。変更は次に始めるダウンロードから反映され、保存済みの曲は変わらない。
    var downloadQuality: DownloadQuality {
        didSet { defaults.set(downloadQuality.rawValue, forKey: Defaults.downloadQuality) }
    }

    var wifiOnlyDownloads: Bool {
        didSet { defaults.set(wifiOnlyDownloads, forKey: Defaults.wifiOnlyDownloads) }
    }

    var artworkCacheLimit: ArtworkCacheLimit {
        didSet { defaults.set(artworkCacheLimit.rawValue, forKey: Defaults.artworkCacheLimit) }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // モバイル回線は通信量を抑える側に倒し、Wi-Fi は聴き劣りしない圧縮を既定にする。
        wifiQuality = Self.stored(Defaults.wifiQuality, in: defaults) ?? .high
        cellularQuality = Self.stored(Defaults.cellularQuality, in: defaults) ?? .saver
        downloadQuality =
            defaults.string(forKey: Defaults.downloadQuality).flatMap(DownloadQuality.init(rawValue:)) ?? .high320
        // 未設定の `bool(forKey:)` は false になり、確認なしにモバイル回線で大きなファイルを落とし始めてしまう。
        wifiOnlyDownloads =
            defaults.object(forKey: Defaults.wifiOnlyDownloads) == nil
            || defaults.bool(forKey: Defaults.wifiOnlyDownloads)
        artworkCacheLimit = ArtworkCacheLimit(rawValue: defaults.integer(forKey: Defaults.artworkCacheLimit)) ?? .mb512
    }

    private static func stored(_ key: String, in defaults: UserDefaults) -> StreamQuality? {
        defaults.string(forKey: key).flatMap(StreamQuality.init(rawValue:))
    }
}
