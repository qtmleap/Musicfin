import Foundation
import Observation

/// 再生に関するユーザー設定。アプリ全体で 1 つだけ存在し、変更は次に再生する曲から反映される。
@MainActor
@Observable
final class PlaybackSettings {
    private enum Defaults {
        static let wifiQuality = "playback.quality.wifi"
        static let cellularQuality = "playback.quality.cellular"
    }

    var wifiQuality: StreamQuality {
        didSet { defaults.set(wifiQuality.rawValue, forKey: Defaults.wifiQuality) }
    }

    var cellularQuality: StreamQuality {
        didSet { defaults.set(cellularQuality.rawValue, forKey: Defaults.cellularQuality) }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // モバイル回線は通信量を抑える側に倒し、Wi-Fi は聴き劣りしない圧縮を既定にする。
        wifiQuality = Self.stored(Defaults.wifiQuality, in: defaults) ?? .high
        cellularQuality = Self.stored(Defaults.cellularQuality, in: defaults) ?? .saver
    }

    private static func stored(_ key: String, in defaults: UserDefaults) -> StreamQuality? {
        defaults.string(forKey: key).flatMap(StreamQuality.init(rawValue:))
    }
}
