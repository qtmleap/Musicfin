import Foundation

/// 保存済みのファイルが壊れていて鳴らないときに、同じファイルを開き続けずサーバーの配信へ移ることを検証する。
extension PlaybackLocalFirstAndPersistenceTests {
    static func streamsAfterLocalFailure() async {
        await withPlayback(["A", "B"], downloaded: ["A"]) { rig, library, remote in
            rig.driver.tick(12)
            fail(rig)
            await rig.settle()
            expect(rig.driver.ids == ["A", "B"] && remote.requests.contains("A"), "the server must take over")
            expect(rig.driver.position == 12 && rig.driver.rate == 1, "playback must continue where it stopped")
            expect(rig.engine.playbackError == nil && rig.engine.isPlaying, "a covered failure must stay silent")

            // 配信も失敗したら、際限なく読み込み直さずに止める。
            fail(rig)
            await rig.settle()
            expect(rig.engine.actualState == .failed && rig.engine.playbackError?.trackID == "A", "it must stop")
            rig.engine.retryCurrentTrack()
            await rig.settle()
            expect(rig.driver.ids.first == "A", "a retry must not reopen the broken file")
            rig.engine.play(at: 1)
            await rig.settle()
            rig.engine.play(at: 0)
            await rig.settle()
            expect(rig.driver.ids.first == "A", "the broken file must be avoided for the whole session")

            // 再ログインでトークンだけが変わっても、壊れたファイルは壊れたまま。
            rig.engine.configureDependencies(
                account: account, streamResolver: LocalFirstStreamResolver(local: library, remote: remote),
                reportingClient: rig.client, nowPlaying: rig.sink)
            rig.engine.play(at: 0)
            await rig.settle()
            expect(rig.driver.ids.first == "A", "a renewed token must not forget the broken file")

            // 消して保存し直した曲は、また端末から鳴らす。
            library.remove("A")
            rig.engine.prepareForLocalFileDeletion(trackIDs: ["A"])
            library.add("A")
            rig.engine.play(at: 0)
            await rig.settle()
            expect(rig.driver.ids.first == "A.m4a", "a new download must be used again")
        }
        // 止めている間の失敗では、鳴らさずに配信を用意しておく。
        await withPlayback(["A"], downloaded: ["A"]) { rig, _, _ in
            rig.driver.tick(8)
            rig.engine.pause()
            rig.driver.calls = []
            fail(rig)
            await rig.settle()
            expect(rig.driver.ids == ["A"] && rig.engine.currentTime == 8, "the stream must be ready")
            expect(!rig.engine.isPlaying && !rig.driver.calls.contains("play"), "it must stay paused")
        }
    }

    static func keepsLocalFileOffline() async {
        await withPlayback(["A"], downloaded: ["A"]) { rig, _, remote in
            rig.engine.handleConnectivityChange(false)
            fail(rig)
            await rig.settle()
            expect(rig.engine.actualState == .failed && remote.requests.isEmpty, "there is nothing to fall back to")
            rig.engine.retryCurrentTrack()
            await rig.settle()
            expect(rig.driver.ids == ["A.m4a"], "the file is the only hope offline")
            rig.engine.handleConnectivityChange(true)
            fail(rig)
            await rig.settle()
            expect(rig.driver.ids == ["A"] && rig.engine.isPlaying, "the server must take over once connected")

            // 一度失敗したファイルでも、圏外では確実に失敗する配信より見込みがある。
            rig.engine.handleConnectivityChange(false)
            rig.engine.play(at: 0)
            await rig.settle()
            expect(rig.driver.ids == ["A.m4a"], "an offline retry must try the file again")
        }
    }

    static func replacesFailedLookahead() async {
        await withPlayback(["A", "B"], downloaded: ["A", "B"]) { rig, _, _ in
            let audible = rig.driver.currentItemHandle
            expect(rig.driver.ids == ["A.m4a", "B.m4a"], "both files must be queued")
            rig.driver.failToPlayToEnd(rig.driver.items[1].handle)
            await rig.settle()
            expect(rig.driver.ids == ["A.m4a", "B"], "the next track must be streamed before it is needed")
            expect(rig.driver.currentItemHandle == audible && rig.driver.rate == 1, "the audible track must survive")
        }
    }

    private static func fail(_ rig: Rig) {
        guard let handle = rig.driver.currentItemHandle else {
            return expect(false, "nothing is loaded")
        }
        rig.driver.failToPlayToEnd(handle)
    }
}
