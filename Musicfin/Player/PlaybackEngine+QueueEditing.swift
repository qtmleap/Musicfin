import Foundation

/// 積んだ後のキューから曲を外す・並べ替える操作。
///
/// 同じ曲が複数並ぶことがあるため、位置は曲の ID ではなく要素の ID で追う。
/// キューを丸ごと差し替える操作ではないので `queueGeneration` は進めず、取得中の続きはそのまま末尾へ足させる。
extension PlaybackEngine {
    /// 一覧の行を要素ごとに見分けるための ID。曲の ID では重複した曲の行が混ざる。
    func queueEntryID(at index: Int) -> UUID? {
        queueEntries.indices.contains(index) ? queueEntries[index].entryID : nil
    }

    /// 今の曲を外したときは、再生意図を保ったまま次の曲へ移る。
    func removeFromQueue(at index: Int) {
        // 通知前に進んでいた曲を先に確定させないと、鳴っていない曲を今の曲とみなして外してしまう。
        settleAdvancedLookahead()
        guard queueEntries.indices.contains(index) else { return }
        let removed = queueEntries.remove(at: index)
        unshuffledEntries.removeAll { $0.entryID == removed.entryID }
        removedTrackIDs.insert(removed.item.id)

        guard !queueEntries.isEmpty else {
            stop()
            // 停止は接続先の変更でも起きるので控えを消さない。利用者が空にしたキューだけを、次の起動で戻さない。
            clearPersistedState(for: nil)
            return
        }
        guard index == currentIndex else {
            syncQueueProjection(
                currentIndex: index < currentIndex ? currentIndex - 1 : currentIndex, isShuffled: isShuffled)
            rebuildLookahead()
            return
        }
        replaceRemovedCurrentTrack()
    }

    /// 詰まった位置に来た曲を今の曲にする。続きが無ければ、勝手に巻き戻さず最後の曲で止める。
    private func replaceRemovedCurrentTrack() {
        let hasFollowing = queueEntries.indices.contains(currentIndex)
        let continues = hasFollowing || repeatMode == .all
        let nextIndex = hasFollowing ? currentIndex : (repeatMode == .all ? 0 : queueEntries.count - 1)
        let shouldPlay = continues && wantsToPlay

        // 取得中の曲より後に選ばれた操作なので、遅れて届いた曲で上書きさせない。
        beginAsyncPlaybackRequest()
        // 中断の終わりに、止めて見せているだけの曲が鳴り出さないようにする。
        if !continues { resumeAfterInterruption = false }
        // 投影を先に動かすと、外した曲の停止が次の曲の位置で報告される。
        finishCurrentTrackSession()
        syncQueueProjection(currentIndex: nextIndex, isShuffled: isShuffled)
        loadCurrentTrack(shouldPlay: shouldPlay, initialPosition: 0)
    }

    /// `destination` は、動かす曲を抜いた後の並びでの位置。
    func moveQueueItem(from source: Int, to destination: Int) {
        guard queueEntries.indices.contains(source), queueEntries.indices.contains(destination),
            source != destination
        else { return }
        settleAdvancedLookahead()
        let playing = currentIndex
        queueEntries.insert(queueEntries.remove(at: source), at: destination)

        let newIndex =
            if source == playing {
                destination
            } else if source < playing, destination >= playing {
                playing - 1
            } else if source > playing, destination <= playing {
                playing + 1
            } else {
                playing
            }
        commitReorderedQueue(currentIndex: newIndex)
    }

    /// 「次に再生」の一覧の並べ替え。位置はどちらも一覧の先頭を 0 とし、
    /// `destination` は SwiftUI の `onMove` と同じく、動かす曲を抜く前の並びでの差し込み位置。
    func moveUpcomingItems(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        // 画面が数えた位置は操作した時点の今の曲が基準なので、曲が進む前に絶対位置へ直す。
        let base = currentIndex + 1
        let count = queueEntries.count - base
        guard destination >= 0, destination <= count, offsets.allSatisfy({ $0 < count }) else { return }
        settleAdvancedLookahead()

        // 直前に鳴り始めた曲を動かすと、飛び越えた曲が再生済みの側へ回って鳴らなくなる。残りだけを並べ替える。
        let firstUpcoming = currentIndex + 1
        let sources = offsets.map { $0 + base }.filter { $0 >= firstUpcoming }
        let target = max(destination + base, firstUpcoming)
        guard !sources.isEmpty else { return }

        let moved = sources.map { queueEntries[$0] }
        let movedIDs = Set(moved.map(\.entryID))
        var reordered = queueEntries.filter { !movedIDs.contains($0.entryID) }
        // 差し込み位置より前から抜いた分だけ、位置が前へずれる。
        reordered.insert(contentsOf: moved, at: target - sources.count { $0 < target })
        // 元の場所へ戻しただけなら、積み終えた先読みを捨てない。
        guard reordered.map(\.entryID) != queueEntries.map(\.entryID) else { return }
        queueEntries = reordered
        commitReorderedQueue(currentIndex: currentIndex)
    }

    private func commitReorderedQueue(currentIndex: Int) {
        // シャッフル中の並べ替えは今の並びだけのもの。控えまで変えると元の順へ戻せなくなる。
        if !isShuffled { unshuffledEntries = queueEntries }
        syncQueueProjection(currentIndex: currentIndex, isShuffled: isShuffled)
        rebuildLookahead()
    }
}
