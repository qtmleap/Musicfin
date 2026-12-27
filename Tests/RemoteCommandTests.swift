import Foundation
import MediaPlayer
import Synchronization

/// リモートコマンドの対応付けと、どのスレッドから届いても安全に 1 回だけ動くことを確かめる。
extension NowPlayingCenterTests {
    private typealias Binding = (slot: FakeRemoteCommandSlot, position: TimeInterval?, event: String)

    private static func bindings(_ slots: FakeRemoteCommandSlots) -> [Binding] {
        [
            (slots.playCommand, nil, "play"), (slots.pauseCommand, nil, "pause"),
            (slots.togglePlayPauseCommand, nil, "toggle"), (slots.nextTrackCommand, nil, "next"),
            (slots.previousTrackCommand, nil, "previous"), (slots.changePlaybackPositionCommand, 42.5, "seek 42.5"),
        ]
    }

    /// 操作は届いた順に `MainActor` へ積まれるので、後ろに並べば実行済みになる。
    private static func drainMainActor() async { await Task { @MainActor in }.value }

    /// 実物の登録役に偽の受け口を渡し、どの操作がどの処理へ届くかを本番の対応付けのまま確かめる。
    static func bindsEachSystemCommand() async {
        var events: [String] = []
        let slots = FakeRemoteCommandSlots()
        let skips = [slots.skipForwardCommand, slots.skipBackwardCommand]
        // 無効化の漏れが見えるよう、有効な状態から始める。
        for skip in skips { skip.isEnabled = true }
        let center = NowPlayingCenter(
            commands: commands { events.append($0) }, infoStore: FakeNowPlayingInfoStore(),
            commandRegistrar: SystemRemoteCommandRegistrar(center: slots))
        for (slot, position, event) in bindings(slots) {
            events = []
            expect(slot.isEnabled, "\(event) must be enabled")
            expect(slot.send(position) == [.success], "\(event) must be handled exactly once")
            await drainMainActor()
            expect(events == [event], "\(event) reached the wrong handler: \(events)")
        }
        events = []
        let refused = slots.changePlaybackPositionCommand.send(nil)
        await drainMainActor()
        expect(
            refused == [.commandFailed] && events.isEmpty,
            "an event without a position must be refused without seeking: \(events)")
        expect(skips.allSatisfy { !$0.isEnabled }, "skipping must give way to track changes")
        withExtendedLifetime(center) {}
    }

    /// 配送スレッドを決めつけていると、メイン以外から届いた時点で落ちる。
    static func survivesBackgroundDelivery() async {
        var events: [String] = []
        let slots = FakeRemoteCommandSlots()
        let registrar = SystemRemoteCommandRegistrar(center: slots)
        registrar.register(
            commands {
                MainActor.assertIsolated()
                events.append($0)
            })
        for (slot, position, event) in bindings(slots) {
            events = []
            let handlers = slot.handlers
            let statuses = await withCheckedContinuation { continuation in
                DispatchQueue.global().async {
                    dispatchPrecondition(condition: .notOnQueue(.main))
                    continuation.resume(returning: handlers.map { $0(position) })
                }
            }
            await drainMainActor()
            expect(statuses == [.success] && events == [event], "\(event) must run once: \(events)")
        }
        withExtendedLifetime(registrar) {}
    }

    /// 解除と行き違いに届いた操作で、次の利用者の再生を動かさない。
    static func ignoresCommandsAfterUnregistering() async {
        var events: [String] = []
        let slots = FakeRemoteCommandSlots()
        var registrar: SystemRemoteCommandRegistrar? = SystemRemoteCommandRegistrar(center: slots)
        registrar?.register(commands { events.append("old \($0)") })
        let old = bindings(slots).map { (handlers: $0.slot.handlers, position: $0.position) }
        // 受け付けた後、実行される前に登録し直す。
        for entry in old { expect(entry.handlers.map { $0(entry.position) } == [.success], "must be accepted") }
        registrar?.register(commands { events.append("new \($0)") })
        await drainMainActor()
        expect(events.isEmpty, "a replaced registration must drop its queued commands: \(events)")
        expect(slots.playCommand.send(nil) == [.success], "the new registration must be the only one")
        await drainMainActor()
        expect(events == ["new play"], "only the new registration may run: \(events)")

        events = []
        let last = slots.playCommand.handlers
        registrar = nil
        expect(slots.playCommand.handlers.isEmpty, "releasing the registrar must remove its handlers")
        expect((old[0].handlers + last).map { $0(nil) } == [.commandFailed, .commandFailed], "must be refused")
        await drainMainActor()
        expect(events.isEmpty, "an unregistered handler must do nothing: \(events)")
    }
}

final class FakeRemoteCommandSlot: RemoteCommandSlot {
    var isEnabled = false
    private(set) var handlers: [@Sendable (TimeInterval?) -> MPRemoteCommandHandlerStatus] = []

    func addHandler(_ handler: @escaping @Sendable (TimeInterval?) -> MPRemoteCommandHandlerStatus) -> Any {
        handlers.append(handler)
        return handlers.count
    }

    /// 解除の検証は実物の側でも行うので、ここでは 1 件ずつの区別をしない。
    func removeTarget(_ target: Any?) { handlers = [] }

    func send(_ positionTime: TimeInterval?) -> [MPRemoteCommandHandlerStatus] { handlers.map { $0(positionTime) } }
}

final class FakeRemoteCommandSlots: RemoteCommandSlots {
    let playCommand = FakeRemoteCommandSlot()
    let pauseCommand = FakeRemoteCommandSlot()
    let togglePlayPauseCommand = FakeRemoteCommandSlot()
    let nextTrackCommand = FakeRemoteCommandSlot()
    let previousTrackCommand = FakeRemoteCommandSlot()
    let changePlaybackPositionCommand = FakeRemoteCommandSlot()
    let skipForwardCommand = FakeRemoteCommandSlot()
    let skipBackwardCommand = FakeRemoteCommandSlot()
}
