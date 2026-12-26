import Foundation

nonisolated enum LyricsFollowPolicy {
    static func canReacquire(
        activeIndex: Int?, visibleIndices: Set<Int>, introID: Int, isSynced: Bool, isUserScrolling: Bool
    ) -> Bool {
        isSynced && !isUserScrolling && visibleIndices.contains(activeIndex ?? introID)
    }

    static func blurMultiplier(
        index: Int, activeIndex: Int?, isSynced: Bool, isFollowing: Bool, reduceTransparency: Bool
    ) -> Double {
        guard isSynced, isFollowing, !reduceTransparency, index != activeIndex else { return 0 }
        // 前奏の間も、最初に歌う行だけは待ち構えて読めるようにする。
        guard let activeIndex else { return index == 0 ? 0.4 : 1 }
        // 次に歌う行ほど先に読むので、近いほどぼかしを浅くする。歌い終えた側は読み返す必要が薄く、強く退かせる。
        // どの比率も実機の観察に合わせた暫定値で、Apple の実測値ではない。
        switch index - activeIndex {
        case 1: return 0.35
        case 2: return 0.75
        case 3...: return 1
        case -1: return 1.1
        default: return 1.5
        }
    }
}
