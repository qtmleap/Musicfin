import MediaPlayer
import UIKit

/// ロック画面へ渡す情報と、遅れて届くアートワークの扱い、リモートコマンドの寿命を検証する。
@main
struct NowPlayingCenterTests {
    static func main() async {
        // 終わらない読み込みを待つ不具合はハングになるので、見張りで失敗にする。
        let watchdog = Task.detached {
            try await Task.sleep(for: .seconds(30))
            fail("timed out", line: #line)
        }
        defer { watchdog.cancel() }

        bindsEachSystemCommand()
        publishesTrackInformation()
        omitsMissingFields()
        updatesElapsedTimeOnly()
        await loadsArtworkOncePerTrack()
        await ignoresArtworkOfPreviousTrack()
        await discardsArtworkAfterClear()
        await toleratesMissingArtwork()
        releasesRemoteCommands()
        print("NowPlayingCenter: commands, track information, artwork and release passed")
    }

    // MARK: - リモートコマンド

    /// 実物の登録役に偽の受け口を渡し、どの操作がどの処理へ届くかを本番の対応付けのまま確かめる。
    private static func bindsEachSystemCommand() {
        var events: [String] = []
        let slots = FakeRemoteCommandSlots()
        let skips = [slots.skipForwardCommand, slots.skipBackwardCommand]
        // 無効化の漏れが見えるよう、有効な状態から始める。
        for skip in skips { skip.isEnabled = true }
        let center = NowPlayingCenter(
            commands: commands { events.append($0) }, infoStore: FakeNowPlayingInfoStore(),
            commandRegistrar: SystemRemoteCommandRegistrar(center: slots))
        withExtendedLifetime(center) {
            let bindings: [(slot: FakeRemoteCommandSlot, position: TimeInterval?, event: String)] = [
                (slots.playCommand, nil, "play"), (slots.pauseCommand, nil, "pause"),
                (slots.togglePlayPauseCommand, nil, "toggle"), (slots.nextTrackCommand, nil, "next"),
                (slots.previousTrackCommand, nil, "previous"),
                (slots.changePlaybackPositionCommand, 42.5, "seek 42.5"),
            ]
            for (slot, position, event) in bindings {
                events = []
                expect(slot.isEnabled, "\(event) must be enabled")
                expect(slot.send(position) == [.success], "\(event) must be handled exactly once")
                expect(events == [event], "\(event) reached the wrong handler: \(events)")
            }
            events = []
            expect(
                slots.changePlaybackPositionCommand.send(nil) == [.commandFailed] && events.isEmpty,
                "an event without a position must be refused without seeking: \(events)")
            expect(skips.allSatisfy { !$0.isEnabled }, "skipping must give way to track changes")
        }
    }

    /// 解除の漏れは、登録先が処理を持ち続けること、つまり処理が捕捉した物の生存として現れる。
    private static func releasesRemoteCommands() {
        weak var registrar: SystemRemoteCommandRegistrar?
        weak var first: Probe?
        weak var second: Probe?
        autoreleasepool {
            let strong = SystemRemoteCommandRegistrar()
            registrar = strong
            autoreleasepool {
                let probe = Probe()
                first = probe
                strong.register(commands { _ in probe.touch() })
            }
            expect(first != nil, "registered handlers must stay alive")
            autoreleasepool {
                let probe = Probe()
                second = probe
                strong.register(commands { _ in probe.touch() })
            }
            expect(first == nil, "registering again must replace the previous handlers")
            expect(second != nil, "the replacing handlers must stay alive")

            let center = MPRemoteCommandCenter.shared()
            let enabled = [
                center.playCommand, center.pauseCommand, center.togglePlayPauseCommand, center.nextTrackCommand,
                center.previousTrackCommand, center.changePlaybackPositionCommand,
            ]
            expect(enabled.allSatisfy(\.isEnabled), "every supported command must be enabled")
            expect(
                !center.skipForwardCommand.isEnabled && !center.skipBackwardCommand.isEnabled,
                "skipping must give way to track changes")
        }
        expect(registrar == nil, "the handlers must not retain the registrar")
        expect(second == nil, "releasing the registrar must remove its handlers")

        // 本体が登録役を手放すと、登録した直後に操作が届かなくなる。
        weak var owned: Probe?
        autoreleasepool {
            var center: NowPlayingCenter?
            autoreleasepool {
                let probe = Probe()
                owned = probe
                center = NowPlayingCenter(
                    commands: commands { _ in probe.touch() }, infoStore: FakeNowPlayingInfoStore(),
                    commandRegistrar: SystemRemoteCommandRegistrar())
            }
            expect(center != nil && owned != nil, "the center must keep its commands registered")
            center = nil
        }
        expect(owned == nil, "releasing the center must unregister its commands")
    }

    // MARK: - 曲の情報

    private static func publishesTrackInformation() {
        let rig = Rig()
        rig.center.update(item: track("A"), isPlaying: true, position: 12, duration: 180)
        expect(rig.string(MPMediaItemPropertyTitle) == "Title A", "the title must be published")
        expect(rig.string(MPMediaItemPropertyArtist) == "Artist A", "the artist must be published")
        expect(rig.string(MPMediaItemPropertyAlbumTitle) == "Album A", "the album must be published")
        expect(rig.number(MPMediaItemPropertyPlaybackDuration) == 180, "the duration must be published")
        expect(rig.number(MPMediaItemPropertyAlbumTrackNumber) == 3, "the track number must be published")
        expect(rig.number(MPMediaItemPropertyDiscNumber) == 2, "the disc number must be published")
        expect(rig.number(MPNowPlayingInfoPropertyElapsedPlaybackTime) == 12, "the position must be published")
        expect(rig.number(MPNowPlayingInfoPropertyPlaybackRate) == 1, "a playing track must advance")
        expect(
            rig.number(MPMediaItemPropertyMediaType) == Double(MPMediaType.music.rawValue), "the type must be music")
        expect(
            rig.store.nowPlayingInfo?[MPNowPlayingInfoPropertyIsLiveStream] as? Bool == false,
            "a track must not be shown as a live stream")
        expect(rig.store.playbackState == .playing, "the state must follow playback")

        rig.center.update(item: track("A"), isPlaying: false, position: 13, duration: 180)
        expect(rig.number(MPNowPlayingInfoPropertyPlaybackRate) == 0, "a paused track must not advance")
        expect(rig.store.playbackState == .paused, "the state must follow the pause")

        rig.center.update(item: nil, isPlaying: true, position: 0, duration: 0)
        expect(rig.store.nowPlayingInfo == nil, "a missing track must clear the information")
        expect(rig.store.playbackState == .stopped, "a missing track must stop the state")
    }

    /// 前の曲の値が残ると、別の曲の情報として表示されてしまう。
    private static func omitsMissingFields() {
        let rig = Rig()
        rig.center.update(item: track("A"), isPlaying: true, position: 0, duration: 180)
        rig.center.update(item: MediaItem(id: "bare"), isPlaying: true, position: 0, duration: 0)
        let optional = [
            MPMediaItemPropertyArtist, MPMediaItemPropertyAlbumTitle, MPMediaItemPropertyPlaybackDuration,
            MPMediaItemPropertyAlbumTrackNumber, MPMediaItemPropertyDiscNumber, MPMediaItemPropertyArtwork,
        ]
        for key in optional {
            expect(rig.store.nowPlayingInfo?[key] == nil, "\(key) must be omitted when unknown")
        }
        expect(rig.string(MPMediaItemPropertyTitle)?.isEmpty == false, "an unnamed track must still have a title")
    }

    private static func updatesElapsedTimeOnly() {
        let rig = Rig()
        rig.center.updateElapsed(5, isPlaying: true)
        expect(rig.store.nowPlayingInfo == nil, "a late tick must not revive cleared information")

        rig.center.update(item: track("A"), isPlaying: true, position: 0, duration: 180)
        let keys = rig.store.nowPlayingInfo.map { Set($0.keys) }
        rig.center.updateElapsed(7, isPlaying: false)
        expect(rig.number(MPNowPlayingInfoPropertyElapsedPlaybackTime) == 7, "the elapsed time must be replaced")
        expect(rig.number(MPNowPlayingInfoPropertyPlaybackRate) == 0, "the rate must be replaced")
        expect(rig.store.nowPlayingInfo.map { Set($0.keys) } == keys, "the other fields must survive")
        expect(rig.string(MPMediaItemPropertyTitle) == "Title A", "the title must survive")
        expect(rig.number(MPMediaItemPropertyPlaybackDuration) == 180, "the duration must survive")
    }

    // MARK: - アートワーク

    private static func loadsArtworkOncePerTrack() async {
        let rig = Rig(expecting: ["/A"])
        rig.center.update(item: track("A"), isPlaying: true, position: 0, duration: 180)
        await rig.loader.waitForRequests(1)
        rig.center.updateElapsed(4, isPlaying: true)
        rig.loader.finish(0, with: image(side: 2))
        await rig.center.waitForArtworkTask()
        let artwork = rig.artwork
        expect(artwork?.bounds.width == 2, "the loaded artwork must be published")
        expect(rig.number(MPNowPlayingInfoPropertyElapsedPlaybackTime) == 4, "the artwork must not rewind the time")

        rig.center.update(item: track("A"), isPlaying: false, position: 9, duration: 180)
        rig.center.update(item: track("A"), isPlaying: true, position: 9, duration: 180)
        await rig.center.waitForArtworkTask()
        expect(artwork != nil && rig.artwork === artwork, "the same track must keep its artwork")
        rig.expectSettled()
    }

    private static func ignoresArtworkOfPreviousTrack() async {
        let rig = Rig(expecting: ["/A", "/B"])
        rig.center.update(item: track("A"), isPlaying: true, position: 0, duration: 180)
        await rig.loader.waitForRequests(1)
        let stale = await rig.pendingArtworkTask()

        rig.center.update(item: track("B"), isPlaying: true, position: 0, duration: 180)
        await rig.loader.waitForRequests(2)
        rig.loader.finish(1, with: image(side: 3))
        await rig.center.waitForArtworkTask()
        expect(rig.artwork?.bounds.width == 3, "the current artwork must be published")

        rig.loader.finish(0, with: image(side: 2))
        await stale.value
        expect(rig.artwork?.bounds.width == 3, "a late artwork must not replace the current one")
        expect(rig.string(MPMediaItemPropertyTitle) == "Title B", "a late artwork must not touch the track")
        rig.expectSettled()
    }

    private static func discardsArtworkAfterClear() async {
        let rig = Rig(expecting: ["/A", "/A", "/A"])
        rig.center.update(item: track("A"), isPlaying: true, position: 0, duration: 180)
        await rig.loader.waitForRequests(1)
        let cleared = await rig.pendingArtworkTask()
        rig.center.clear()
        expect(rig.store.nowPlayingInfo == nil, "clearing must remove the information")
        expect(rig.store.playbackState == .stopped, "clearing must stop the state")
        rig.loader.finish(0, with: image(side: 2))
        await cleared.value
        expect(rig.store.nowPlayingInfo == nil, "a late artwork must not revive the information")

        // 同じ曲を鳴らし直すと曲の ID では古い結果を見分けられないため、取り消しだけが頼りになる。
        rig.center.update(item: track("A"), isPlaying: true, position: 0, duration: 180)
        await rig.loader.waitForRequests(2)
        let replaced = await rig.pendingArtworkTask()
        rig.center.clear()
        rig.center.update(item: track("A"), isPlaying: true, position: 0, duration: 180)
        await rig.loader.waitForRequests(3)
        rig.loader.finish(1, with: image(side: 2))
        await replaced.value
        expect(rig.artwork == nil, "a cancelled artwork must not reach the restarted track")
        rig.loader.finish(2, with: image(side: 3))
        await rig.center.waitForArtworkTask()
        expect(rig.artwork?.bounds.width == 3, "the restarted track must load its own artwork")
        rig.expectSettled()
    }

    private static func toleratesMissingArtwork() async {
        let rig = Rig(expecting: ["/A"])
        rig.center.update(item: track("A"), isPlaying: true, position: 0, duration: 180)
        await rig.loader.waitForRequests(1)
        rig.loader.finish(0, with: nil)
        await rig.center.waitForArtworkTask()
        expect(rig.artwork == nil && rig.string(MPMediaItemPropertyTitle) == "Title A", "a failed load must be quiet")

        rig.center.updateArtworkURLProvider(nil)
        rig.center.update(item: track("B"), isPlaying: true, position: 0, duration: 180)
        await rig.center.waitForArtworkTask()
        expect(rig.string(MPMediaItemPropertyTitle) == "Title B", "a track without a URL must still be published")
        rig.expectSettled()
    }

    // MARK: - 補助

    private static func commands(_ record: @escaping (String) -> Void) -> NowPlayingCenter.Commands {
        NowPlayingCenter.Commands(
            play: { record("play") }, pause: { record("pause") }, toggle: { record("toggle") },
            next: { record("next") }, previous: { record("previous") }, seek: { record("seek \($0)") })
    }

    private static func track(_ id: String) -> MediaItem {
        MediaItem(
            id: id, name: "Title \(id)", album: "Album \(id)", artists: ["Artist \(id)"], indexNumber: 3,
            parentIndexNumber: 2)
    }

    /// どの読み込みの結果かを大きさで見分ける。
    private static func image(side: Int) -> UIImage {
        let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let image = context?.makeImage() else { fail("the fixture image must be created", line: #line) }
        return UIImage(cgImage: image)
    }

    fileprivate static func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: UInt = #line) {
        guard condition() else { fail(message, line: line) }
    }

    fileprivate nonisolated static func fail(_ message: String, line: UInt) -> Never {
        FileHandle.standardError.write(Data("NowPlayingCenter failed (line \(line)): \(message)\n".utf8))
        exit(1)
    }
}

/// 退行したときに CI を止め続けないよう、待ち時間に上限を設ける。
private func waitUntil(_ message: String, _ condition: () -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(10)
    while !condition() {
        NowPlayingCenterTests.expect(ContinuousClock.now < deadline, message)
        await Task.yield()
    }
}

// MARK: - 組み立て

private final class Rig {
    let store = FakeNowPlayingInfoStore()
    let loader: GatedArtworkLoader
    let center: NowPlayingCenter

    /// 画像を扱わない検証に終わらない取得を残さないよう、期待する取得を挙げたときだけ URL を渡す。
    init(expecting artworkPaths: [String] = []) {
        loader = GatedArtworkLoader(expecting: artworkPaths)
        center = NowPlayingCenter(
            commands: .init(play: {}, pause: {}, toggle: {}, next: {}, previous: {}, seek: { _ in }),
            infoStore: store, commandRegistrar: SystemRemoteCommandRegistrar(center: FakeRemoteCommandSlots()),
            artworkLoader: { [loader] in await loader.load($0) })
        guard !artworkPaths.isEmpty else { return }
        center.updateArtworkURLProvider { URL(filePath: "/\($0.id)") }
    }

    var artwork: MPMediaItemArtwork? { store.nowPlayingInfo?[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork }

    func string(_ key: String) -> String? { store.nowPlayingInfo?[key] as? String }
    func number(_ key: String) -> Double? { (store.nowPlayingInfo?[key] as? NSNumber)?.doubleValue }

    func expectSettled(line: UInt = #line) {
        NowPlayingCenterTests.expect(loader.isSettled, "every expected artwork must be loaded once", line: line)
    }

    /// 曲が変わると今の取得は差し替わって待てなくなるため、待ち始めたことを確かめてから渡す。
    func pendingArtworkTask() async -> Task<Void, Never> {
        var isWaiting = false
        let task = Task {
            isWaiting = true
            await center.waitForArtworkTask()
        }
        await waitUntil("the artwork task must be awaited") { isWaiting }
        return task
    }
}

// MARK: - 偽物

private final class Probe {
    func touch() {}
}

private final class FakeNowPlayingInfoStore: NowPlayingInfoStoring {
    var nowPlayingInfo: [String: Any]?
    var playbackState = MPNowPlayingPlaybackState.unknown
}

private final class FakeRemoteCommandSlot: RemoteCommandSlot {
    var isEnabled = false
    private var handlers: [(TimeInterval?) -> MPRemoteCommandHandlerStatus] = []

    func addHandler(_ handler: @escaping (TimeInterval?) -> MPRemoteCommandHandlerStatus) -> Any {
        handlers.append(handler)
        return handlers.count
    }

    /// 解除の検証は実物の側で行うので、ここでは 1 件ずつの区別をしない。
    func removeTarget(_ target: Any?) { handlers = [] }

    func send(_ positionTime: TimeInterval?) -> [MPRemoteCommandHandlerStatus] { handlers.map { $0(positionTime) } }
}

private final class FakeRemoteCommandSlots: RemoteCommandSlots {
    let playCommand = FakeRemoteCommandSlot()
    let pauseCommand = FakeRemoteCommandSlot()
    let togglePlayPauseCommand = FakeRemoteCommandSlot()
    let nextTrackCommand = FakeRemoteCommandSlot()
    let previousTrackCommand = FakeRemoteCommandSlot()
    let changePlaybackPositionCommand = FakeRemoteCommandSlot()
    let skipForwardCommand = FakeRemoteCommandSlot()
    let skipBackwardCommand = FakeRemoteCommandSlot()
}

/// 取り消しに応じず、指示した順にだけ完了する読み込み。遅れて届く結果を時間待ちなしで再現する。
private final class GatedArtworkLoader {
    private let expected: [String]
    private var requests: [String] = []
    private var unfinished = 0
    private var waiters: [CheckedContinuation<UIImage?, Never>] = []

    init(expecting expected: [String]) { self.expected = expected }

    var isSettled: Bool { requests == expected && unfinished == 0 }

    func load(_ url: URL) async -> UIImage? {
        requests.append(url.path())
        // 余分な読み込みは誰も完了させないので、待ち続ける前にその場で失敗にする。
        NowPlayingCenterTests.expect(expected.starts(with: requests), "unexpected artwork requests: \(requests)")
        unfinished += 1
        defer { unfinished -= 1 }
        return await withCheckedContinuation { waiters.append($0) }
    }

    func finish(_ index: Int, with image: UIImage?) { waiters[index].resume(returning: image) }

    func waitForRequests(_ count: Int) async {
        await waitUntil("\(count) artworks must be requested") { requests.count >= count }
    }
}
