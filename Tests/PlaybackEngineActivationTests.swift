import Foundation

private struct ActivationFailure: LocalizedError {
    var errorDescription: String? { "session unavailable" }
}

/// 有効化が後から完了する OS で、音を出す順序と、待つ間の操作・失敗の扱いを確かめる。
extension PlaybackEngineTests {
    static func activatesSessionBeforePlaying() async {
        await waitsForActivation()
        await reportsActivationFailure()
        await ignoresActivationAfterPause()
        await ignoresActivationOfReplacedTrack()
        await waitsForSeekStartedDuringActivation()
    }

    private static func pendingRig() async -> Rig {
        let rig = Rig()
        rig.session.holdsActivation = true
        rig.engine.play(items: tracks(["A", "B"]))
        await rig.settle()
        expect(rig.session.activations == 1 && rig.driver.rate == 0, "nothing may sound before the activation")
        return rig
    }

    private static func waitsForActivation() async {
        let rig = await pendingRig()
        expect(rig.engine.isPlaying && rig.engine.isBuffering, "the wait must look like buffering")
        // 再生器の停止の知らせが遅れて届いても、止まったとは見せない。
        rig.driver.systemPause()
        expect(rig.engine.isBuffering, "a late pause notice must not end the wait")
        await rig.expectReports([], "a waiting track must not be reported")
        rig.session.completeActivation()
        expect(rig.driver.rate == 1 && rig.engine.actualState == .playing, "the activation must start the player")
        await rig.expectReports(["start A 0"], "the start must be reported once")
    }

    private static func reportsActivationFailure() async {
        let rig = await pendingRig()
        rig.session.completeActivation(ActivationFailure())
        expect(!rig.driver.calls.contains("play"), "a failed activation must stay silent")
        expect(
            rig.engine.playbackError == .init(trackID: "A", message: "session unavailable"),
            "the failure must reach the screen")
        expect(!rig.engine.isPlaying && rig.engine.actualState == .failed, "the failure must stop the playback")

        rig.session.holdsActivation = false
        rig.engine.retryCurrentTrack()
        await rig.settle()
        expect(rig.driver.rate == 1 && rig.engine.playbackError == nil, "a retry must recover")

        let immediate = Rig()
        immediate.session.failure = ActivationFailure()
        immediate.engine.play(items: tracks(["A"]))
        await immediate.settle()
        expect(
            immediate.engine.playbackError != nil && !immediate.driver.calls.contains("play"),
            "an immediate failure must be handled the same way")
    }

    private static func ignoresActivationAfterPause() async {
        let rig = await pendingRig()
        rig.engine.pause()
        rig.session.completeActivation()
        expect(rig.driver.rate == 0 && !rig.engine.isPlaying, "a paused track must not start by itself")

        rig.engine.play()
        rig.engine.pause()
        rig.engine.play()
        rig.session.completeActivation(ActivationFailure())
        expect(rig.engine.playbackError == nil, "a superseded failure must be ignored")
        expect(rig.driver.rate == 0, "a superseded activation must not start the player")
        rig.session.completeActivation()
        expect(rig.driver.rate == 1, "the latest activation must start the player")
    }

    private static func ignoresActivationOfReplacedTrack() async {
        let rig = await pendingRig()
        rig.resolver.gated = ["C"]
        rig.engine.play(items: tracks(["C"]))
        await rig.resolver.waitForRequest("C")
        rig.session.completeActivation(ActivationFailure())
        expect(rig.engine.playbackError == nil && rig.engine.isBuffering, "the old failure must not hit the new track")
        rig.resolver.open()
        await rig.settle()
        rig.session.completeActivation()
        expect(rig.driver.ids == ["C"] && rig.driver.rate == 1, "the new track must start after its own activation")
        await rig.expectReports(["start C 0"], "the replaced track never sounded")
    }

    private static func waitsForSeekStartedDuringActivation() async {
        let rig = await pendingRig()
        rig.driver.holdsSeeks = true
        rig.engine.seek(to: 30)
        rig.session.completeActivation()
        expect(rig.driver.rate == 0, "the old position must not sound")
        rig.session.holdsActivation = false
        rig.driver.completeSeek()
        expect(rig.driver.rate == 1 && rig.engine.currentTime == 30, "the chosen position must start")
    }
}
