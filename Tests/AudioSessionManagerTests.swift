import AVFoundation
import Foundation

/// オーディオセッションを有効化しないまま、通知が届くことと監視が残らないことを確かめる。
@main
struct AudioSessionManagerTests {
    static func main() async {
        deliversNotificationsBeforeActivation()
        releasesObservers()
        activatesCategoryBeforeSessionAndRetriesOnFailure()
        print("AudioSessionManager: notifications before activation, release and activation order passed")
    }

    private static func deliversNotificationsBeforeActivation() {
        let manager = AudioSessionManager()
        var events: [String] = []
        manager.onInterruptionBegan = { events.append("began") }
        manager.onInterruptionEnded = { events.append("ended \($0)") }
        manager.onRouteUnavailable = { events.append("route") }

        postRouteChange(.newDeviceAvailable)
        expect(events.isEmpty, "a new device must not pause")
        postRouteChange(.oldDeviceUnavailable)
        postInterruption(.began)
        postInterruption(.ended, options: .shouldResume)
        postInterruption(.ended)
        expect(
            events == ["route", "began", "ended true", "ended false"],
            "notifications must arrive before activation: \(events)")
    }

    private static func releasesObservers() {
        weak var released: AudioSessionManager?
        var events = 0
        do {
            let manager = AudioSessionManager()
            manager.onInterruptionBegan = { events += 1 }
            manager.onRouteUnavailable = { events += 1 }
            released = manager
            postInterruption(.began)
        }
        expect(events == 1, "the manager must observe while it is alive")
        expect(released == nil, "the observers must not retain their owner")
        postInterruption(.began)
        postRouteChange(.oldDeviceUnavailable)
        expect(events == 1, "a released manager must no longer be notified")
    }

    private static func activatesCategoryBeforeSessionAndRetriesOnFailure() {
        let category = "category playback default longFormAudio"
        let backend = FakeAudioSessionBackend()
        let manager = AudioSessionManager(backend: backend)
        expect(backend.calls.isEmpty, "creating the manager must not take the audio session")
        manager.activate()
        expect(backend.calls == [category, "active true"], "the category must precede activation: \(backend.calls)")

        // カテゴリーが決まらないまま有効化すると、サイレントスイッチで消音される設定のまま鳴り始める。
        backend.calls = []
        backend.failsCategory = true
        manager.activate()
        expect(backend.calls == [category], "a rejected category must not activate: \(backend.calls)")
        backend.calls = []
        backend.failsCategory = false
        manager.activate()
        expect(backend.calls == [category, "active true"], "a rejected category must be retried: \(backend.calls)")

        backend.calls = []
        backend.failsActivation = true
        manager.activate()
        expect(backend.calls == [category, "active true"], "a failed activation must not loop: \(backend.calls)")
        backend.calls = []
        backend.failsActivation = false
        manager.activate()
        expect(backend.calls == [category, "active true"], "a failed activation must be retried: \(backend.calls)")
    }

    // メインスレッドから送ると .main キューの監視はその場で呼ばれるので、待たずに結果を確かめられる。

    private static func postInterruption(
        _ type: AVAudioSession.InterruptionType, options: AVAudioSession.InterruptionOptions = []
    ) {
        NotificationCenter.default.post(
            name: AVAudioSession.interruptionNotification, object: nil,
            userInfo: [
                AVAudioSessionInterruptionTypeKey: type.rawValue,
                AVAudioSessionInterruptionOptionKey: options.rawValue,
            ])
    }

    private static func postRouteChange(_ reason: AVAudioSession.RouteChangeReason) {
        NotificationCenter.default.post(
            name: AVAudioSession.routeChangeNotification, object: nil,
            userInfo: [AVAudioSessionRouteChangeReasonKey: reason.rawValue])
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else {
            FileHandle.standardError.write(Data("AudioSessionManager failed: \(message)\n".utf8))
            exit(1)
        }
    }
}

private final class FakeAudioSessionBackend: AudioSessionBackend {
    var calls: [String] = []
    var failsCategory = false
    var failsActivation = false

    func setCategory(
        _ category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        policy: AVAudioSession.RouteSharingPolicy
    ) throws {
        let names = [
            category == .playback ? "playback" : category.rawValue,
            mode == .default ? "default" : mode.rawValue,
            policy == .longFormAudio ? "longFormAudio" : "policy \(policy.rawValue)",
        ]
        calls.append("category " + names.joined(separator: " "))
        if failsCategory { throw CocoaError(.featureUnsupported) }
    }

    func setActive(_ active: Bool) throws {
        calls.append("active \(active)")
        if failsActivation { throw CocoaError(.featureUnsupported) }
    }
}
