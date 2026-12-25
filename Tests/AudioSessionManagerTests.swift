import AVFoundation
import Foundation

/// オーディオセッションを有効化しないまま、通知が届くことと監視が残らないことを確かめる。
@main
struct AudioSessionManagerTests {
    static func main() async {
        deliversNotificationsBeforeActivation()
        releasesObservers()
        print("AudioSessionManager: notifications before activation and release passed")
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
