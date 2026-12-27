import Foundation

/// 積んだ後のキューの削除と並べ替え。鳴っている曲・先読み・元の並びの 3 つが食い違わないことを確かめる。
extension PlaybackEngineTests {
    static func editsQueue() async {
        await removesUpcomingAndPlayedTracks()
        await removesCurrentTrack()
        await removesLastTracks()
        await removesWhileShuffled()
        await movesTracksAroundCurrent()
        await movesUpcomingTracks()
        await movesWhileShuffled()
        await editsDuplicatedTracks()
        await editsAfterUnnotifiedAdvance()
        await ignoresInvalidEdits()
        await keepsRemovedTracksOutOfTheContinuation()
    }

    /// 続きの取得は一覧の全曲を返すので、待つ間に外した曲も含まれる。
    private static func keepsRemovedTracksOutOfTheContinuation() async {
        let rig = await Rig.playing(["A", "B", "C"])
        let generation = rig.engine.queueGeneration
        await rig.engine.appendRemainingTracks(
            expectedQueueGeneration: generation, onFailure: { expect(false, "must not fail: \($0)") },
            fetchingAll: {
                rig.engine.removeFromQueue(at: 1)
                rig.engine.removeFromQueue(at: 0)
                return tracks(["A", "B", "C", "D"])
            })
        await rig.settle()
        expectQueue(rig, ["C", "D"], index: 0, queued: ["C", "D"], "removed tracks must stay removed")

        // 外した記録は次のキューへ持ち越さない。
        rig.engine.play(items: tracks(["C"]))
        await rig.engine.appendRemainingTracks(
            expectedQueueGeneration: rig.engine.queueGeneration, onFailure: { _ in },
            fetchingAll: { tracks(["A", "B", "C"]) })
        await rig.settle()
        expectQueue(rig, ["C", "A", "B"], index: 0, queued: ["C", "A"], "a new queue must accept every track")
    }

    // MARK: - 削除

    private static func removesUpcomingAndPlayedTracks() async {
        let rig = await Rig.playing(["A", "B", "C", "D"], startingAt: 1)
        let audible = rig.driver.currentItemHandle
        rig.driver.tick(5)
        rig.engine.removeFromQueue(at: 2)
        await rig.settle()
        expectQueue(rig, ["A", "B", "D"], index: 1, queued: ["B", "D"], "removing the next track")
        rig.engine.removeFromQueue(at: 0)
        await rig.settle()
        expectQueue(rig, ["B", "D"], index: 0, queued: ["B", "D"], "removing a played track")
        expect(rig.driver.currentItemHandle == audible, "the audible track must not be reloaded")
        expect(rig.engine.isPlaying && rig.engine.currentTime == 5, "the audible track must keep its position")
        // 位置がずれた後も先読みが次の曲として使えることを、実際に進めて確かめる。
        rig.driver.end()
        rig.driver.advance()
        await rig.settle()
        expectQueue(rig, ["B", "D"], index: 1, queued: ["D"], "advancing after the removals")
        await rig.expectReports(["start B 0", "stop B 100", "start D 0"], "editing must not touch the session")

        // 折り返しの先読みは先頭の曲なので、先頭を外したら積み直す。
        let wrapping = await Rig.playing(["A", "B", "C"], startingAt: 2, repeatMode: .all)
        expect(wrapping.driver.ids == ["C", "A"], "repeat all must look ahead to the first track")
        wrapping.engine.removeFromQueue(at: 0)
        await wrapping.settle()
        expectQueue(wrapping, ["B", "C"], index: 1, queued: ["C", "B"], "removing the wrapped lookahead")
    }

    private static func removesCurrentTrack() async {
        let rig = await Rig.playing(["A", "B", "C"], startingAt: 1)
        rig.driver.tick(7)
        let request = rig.engine.beginAsyncPlaybackRequest()
        let generation = rig.engine.queueGeneration
        rig.engine.removeFromQueue(at: 1)
        await rig.settle()
        expectQueue(rig, ["A", "C"], index: 1, queued: ["C"], "removing the audible track")
        expect(rig.engine.isPlaying && rig.driver.rate == 1, "the following track must keep playing")
        expect(rig.engine.currentTime == 0, "the following track must start from its beginning")
        expect(!rig.engine.isCurrentPlaybackRequest(request), "a pending request must not override the edit")
        expect(rig.engine.queueGeneration == generation, "an edit must keep the remaining tracks arriving")
        await rig.expectReports(["start B 0", "stop B 7", "start C 0"], "the removed track must be reported once")

        let paused = await Rig.playing(["A", "B"])
        paused.engine.pause()
        paused.driver.calls = []
        paused.engine.removeFromQueue(at: 0)
        await paused.settle()
        expectQueue(paused, ["B"], index: 0, queued: ["B"], "removing the paused track")
        expect(!paused.engine.isPlaying && !paused.driver.calls.contains("play"), "a paused queue must stay silent")
    }

    private static func removesLastTracks() async {
        let ended = await Rig.playing(["A", "B"], startingAt: 1)
        ended.session.onInterruptionBegan?()
        ended.engine.removeFromQueue(at: 1)
        await ended.settle()
        ended.session.onInterruptionEnded?(true)
        expectQueue(ended, ["A"], index: 0, queued: ["A"], "removing the last track")
        expect(!ended.engine.isPlaying && ended.driver.rate == 0, "a played track must not start again by itself")
        ended.engine.play()
        expect(ended.engine.isPlaying && ended.driver.rate == 1, "the remaining track must stay playable")

        let wrapping = await Rig.playing(["A", "B"], startingAt: 1, repeatMode: .all)
        wrapping.engine.removeFromQueue(at: 1)
        await wrapping.settle()
        expectQueue(wrapping, ["A"], index: 0, queued: ["A", "A"], "repeat all must wrap to the first track")
        expect(wrapping.engine.isPlaying && wrapping.driver.rate == 1, "repeat all must keep playing")

        wrapping.engine.removeFromQueue(at: 0)
        await wrapping.settle()
        expectQueue(wrapping, [], index: 0, queued: [], "removing the sole track")
        expect(wrapping.engine.actualState == .idle && wrapping.sink.isCleared, "an empty queue must stop")
        expect(wrapping.engine.unshuffledEntries.isEmpty, "an empty queue must not keep the original order")
    }

    private static func removesWhileShuffled() async {
        let rig = await Rig.playing(["A", "B", "C", "D"])
        rig.engine.toggleShuffle()
        await rig.settle()
        expect(rig.engine.queue.map(\.id) == ["A", "D", "C", "B"], "the fake shuffle must reverse the rest")
        rig.engine.removeFromQueue(at: 1)
        await rig.settle()
        expectQueue(rig, ["A", "C", "B"], index: 0, queued: ["A", "C"], "removing while shuffled")
        rig.engine.toggleShuffle()
        await rig.settle()
        expectQueue(rig, ["A", "B", "C"], index: 0, queued: ["A", "B"], "a removed track must not come back")
    }

    // MARK: - 並べ替え

    private static func movesTracksAroundCurrent() async {
        let cases: [(from: Int, to: Int, order: [String], index: Int)] = [
            (2, 0, ["C", "A", "B", "D"], 0), (2, 3, ["A", "B", "D", "C"], 3), (0, 3, ["B", "C", "D", "A"], 1),
            (0, 2, ["B", "C", "A", "D"], 1), (3, 0, ["D", "A", "B", "C"], 3), (3, 2, ["A", "B", "D", "C"], 3),
            (0, 1, ["B", "A", "C", "D"], 2),
        ]
        for (from, to, order, index) in cases {
            let rig = await Rig.playing(["A", "B", "C", "D"], startingAt: 2)
            let audible = rig.driver.currentItemHandle
            rig.engine.moveQueueItem(from: from, to: to)
            await rig.settle()
            let queued = Array(order[index...].prefix(2))
            expectQueue(rig, order, index: index, queued: queued, "moving \(from) to \(to)")
            expect(rig.driver.currentItemHandle == audible, "moving \(from) to \(to) must not interrupt the sound")
            expect(rig.engine.unshuffledEntries == rig.engine.queueEntries, "the original order must follow the edit")
        }
    }

    private static func movesUpcomingTracks() async {
        // SwiftUI の `onMove` が渡す値での結果。差し込み位置は抜く前の並びで数える。
        let cases: [(offsets: IndexSet, to: Int, order: [String])] = [
            ([0], 2, ["C", "B", "D", "E"]), ([0], 4, ["C", "D", "E", "B"]), ([3], 0, ["E", "B", "C", "D"]),
            ([2], 1, ["B", "D", "C", "E"]), ([0, 2], 4, ["C", "E", "B", "D"]), ([1, 3], 2, ["B", "C", "E", "D"]),
        ]
        for (offsets, destination, order) in cases {
            let rig = await Rig.playing(["X", "A", "B", "C", "D", "E"], startingAt: 1)
            rig.engine.moveUpcomingItems(fromOffsets: offsets, toOffset: destination)
            await rig.settle()
            let context = "moving upcoming \(Array(offsets)) to \(destination)"
            expectQueue(rig, ["X", "A"] + order, index: 1, queued: ["A", order[0]], context)
            expect(rig.engine.upcoming.map(\.id) == order, "\(context): the visible list")
            expect(rig.engine.unshuffledEntries == rig.engine.queueEntries, "\(context): the original order")
        }

        let unchanged = await Rig.playing(["A", "B", "C"])
        let lookahead = unchanged.driver.items.last?.handle
        for destination in 0...1 { unchanged.engine.moveUpcomingItems(fromOffsets: [0], toOffset: destination) }
        await unchanged.settle()
        expect(unchanged.driver.items.last?.handle == lookahead, "dropping in place must keep the lookahead")
        expect(unchanged.resolver.requests == ["A", "B"], "dropping in place must not resolve again")
    }

    private static func movesWhileShuffled() async {
        let rig = await Rig.playing(["A", "B", "C", "D"])
        rig.engine.toggleShuffle()
        rig.engine.moveUpcomingItems(fromOffsets: [2], toOffset: 0)
        await rig.settle()
        expectQueue(rig, ["A", "B", "D", "C"], index: 0, queued: ["A", "B"], "moving while shuffled")
        rig.engine.moveQueueItem(from: 3, to: 1)
        await rig.settle()
        expectQueue(rig, ["A", "C", "B", "D"], index: 0, queued: ["A", "C"], "moving a single track while shuffled")
        rig.engine.toggleShuffle()
        await rig.settle()
        expectQueue(rig, ["A", "B", "C", "D"], index: 0, queued: ["A", "B"], "the original order must survive moves")
    }

    // MARK: - 境界

    private static func editsDuplicatedTracks() async {
        let rig = await Rig.playing(["A", "B", "A", "A"])
        let ids = (0..<4).compactMap { rig.engine.queueEntryID(at: $0) }
        expect(Set(ids).count == 4, "duplicated tracks must have their own IDs")
        rig.engine.removeFromQueue(at: 2)
        await rig.settle()
        expectQueue(rig, ["A", "B", "A"], index: 0, queued: ["A", "B"], "removing one of the duplicates")
        expect(
            (0..<3).map { rig.engine.queueEntryID(at: $0) } == [ids[0], ids[1], ids[3]],
            "only the chosen duplicate must go")
        rig.engine.moveUpcomingItems(fromOffsets: [1], toOffset: 0)
        await rig.settle()
        expect(rig.engine.queueEntryID(at: 1) == ids[3], "the chosen duplicate must move")
        expect(rig.engine.currentIndex == 0 && rig.driver.ids == ["A", "A"], "the audible duplicate must stay current")
    }

    /// 再生器だけが先に進み、画面はまだ前の曲を基準に位置を数えている間の操作。
    private static func editsAfterUnnotifiedAdvance() async {
        let removing = await Rig.playing(["A", "B", "C"])
        removing.driver.advance(notifies: false)
        removing.engine.removeFromQueue(at: 0)
        await removing.settle()
        expectQueue(removing, ["B", "C"], index: 0, queued: ["B", "C"], "removing the track that just finished")

        let passing = await Rig.playing(["A", "B", "C", "D"])
        passing.driver.advance(notifies: false)
        // 一覧の 2 行目（C）を末尾へ。
        passing.engine.moveUpcomingItems(fromOffsets: [1], toOffset: 3)
        await passing.settle()
        expectQueue(passing, ["A", "B", "D", "C"], index: 1, queued: ["B", "D"], "offsets must keep their rows")

        let audible = await Rig.playing(["A", "B", "C", "D"])
        audible.driver.advance(notifies: false)
        // 鳴り始めた B を後ろへ動かしても、C を飛ばさない。
        audible.engine.moveUpcomingItems(fromOffsets: [0], toOffset: 2)
        await audible.settle()
        expectQueue(audible, ["A", "B", "C", "D"], index: 1, queued: ["B", "C"], "the audible track must not move")
    }

    private static func ignoresInvalidEdits() async {
        let rig = await Rig.playing(["A", "B", "C"], startingAt: 1)
        let lookahead = rig.driver.items.last?.handle
        for index in [-1, 3] {
            rig.engine.removeFromQueue(at: index)
            rig.engine.moveQueueItem(from: index, to: 0)
            rig.engine.moveQueueItem(from: 0, to: index)
            expect(rig.engine.queueEntryID(at: index) == nil, "an invalid position must have no ID")
        }
        rig.engine.moveQueueItem(from: 1, to: 1)
        rig.engine.moveUpcomingItems(fromOffsets: [], toOffset: 1)
        rig.engine.moveUpcomingItems(fromOffsets: [1], toOffset: 0)
        rig.engine.moveUpcomingItems(fromOffsets: [0], toOffset: 2)
        rig.engine.moveUpcomingItems(fromOffsets: [0], toOffset: -1)
        await rig.settle()
        expectQueue(rig, ["A", "B", "C"], index: 1, queued: ["B", "C"], "invalid edits")
        expect(rig.driver.items.last?.handle == lookahead, "invalid edits must keep the lookahead")

        let empty = Rig()
        empty.engine.removeFromQueue(at: 0)
        empty.engine.moveUpcomingItems(fromOffsets: [0], toOffset: 0)
        expect(empty.engine.queue.isEmpty && empty.engine.loadTask == nil, "an empty queue must ignore edits")
    }

    private static func expectQueue(
        _ rig: Rig, _ ids: [String], index: Int, queued: [String], _ context: String, line: UInt = #line
    ) {
        let engine = rig.engine
        expect(engine.queue.map(\.id) == ids, "\(context): the order \(engine.queue.map(\.id))", line: line)
        expect(engine.queueEntries.map(\.item.id) == ids, "\(context): the entries must match the queue", line: line)
        expect(engine.currentIndex == index, "\(context): the index \(engine.currentIndex)", line: line)
        expect(rig.driver.ids == queued, "\(context): the player holds \(rig.driver.ids)", line: line)
    }
}
