import Foundation

@main
struct PlaybackSettingsTests {
    static func main() {
        usesDefaultsWhenNothingIsStored()
        persistsChanges()
        fallsBackWhenStoredValueIsUnknown()
        print("PlaybackSettings: defaults, persistence and unknown values passed")
    }

    private static func usesDefaultsWhenNothingIsStored() {
        withDefaults { defaults in
            let settings = PlaybackSettings(defaults: defaults)
            expect(settings.wifiQuality == .high, "Wi-Fi の既定は高音質")
            expect(settings.cellularQuality == .saver, "モバイル回線の既定はデータ節約")
        }
    }

    private static func persistsChanges() {
        withDefaults { defaults in
            let settings = PlaybackSettings(defaults: defaults)
            settings.wifiQuality = .lossless
            settings.cellularQuality = .high

            let restored = PlaybackSettings(defaults: defaults)
            expect(restored.wifiQuality == .lossless, "Wi-Fi の設定が復元される")
            expect(restored.cellularQuality == .high, "モバイル回線の設定が復元される")

            // 保存先のキーが入れ替わると両方が同時に壊れるので、片方だけの変更も確かめる。
            restored.cellularQuality = .lossless
            restored.wifiQuality = .saver
            let again = PlaybackSettings(defaults: defaults)
            expect(again.wifiQuality == .saver && again.cellularQuality == .lossless, "回線ごとに独立して保存される")
        }
        withDefaults { other in
            expect(PlaybackSettings(defaults: other).wifiQuality == .high, "別の保存先へ漏れない")
        }
    }

    private static func fallsBackWhenStoredValueIsUnknown() {
        withDefaults { defaults in
            // キー名は既存ユーザーの保存値そのものなので、変えると設定が失われる。
            defaults.set("ultra", forKey: "playback.quality.wifi")
            defaults.set("lossless", forKey: "playback.quality.cellular")
            let settings = PlaybackSettings(defaults: defaults)
            expect(settings.wifiQuality == .high, "未知の値は既定値に戻す")
            expect(settings.cellularQuality == .lossless, "もう片方の有効な値は保つ")
        }
    }

    /// 空にしたドメインもファイルは残るので、利用者の設定フォルダではなく一時ディレクトリに置く。
    private static func withDefaults(_ body: (UserDefaults) -> Void) {
        let directory = FileManager.default.temporaryDirectory.path
        let suite = directory + "/musicfin-playback-settings-tests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { fail("保存先を作れない", line: #line) }
        body(defaults)
        defaults.removePersistentDomain(forName: suite)
    }
}

// 最適化ビルドでも検証が消えないよう、`assert` を使わずに終了コードで失敗を伝える。
private func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: UInt = #line) {
    guard condition() else { fail(message, line: line) }
}

private func fail(_ message: String, line: UInt) -> Never {
    FileHandle.standardError.write(Data("PlaybackSettingsTests:\(line) failed: \(message)\n".utf8))
    exit(1)
}
