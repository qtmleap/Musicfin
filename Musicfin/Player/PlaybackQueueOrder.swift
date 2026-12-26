import Foundation

/// 再生開始時のキューと元順を一度に確定し、シャッフル状態との食い違いを作らない。
nonisolated struct PlaybackQueueOrder<Item> {
    let queue: [Item]
    let original: [Item]
    let currentIndex: Int
    let isShuffled: Bool

    /// `index` が `nil` なら、選ばれた曲がないものとして扱う。
    /// シャッフルでは先頭の曲も抽選に含め、通常再生では先頭から始める。
    static func make(
        items: [Item],
        startingAt index: Int?,
        shuffled: Bool,
        shuffle: ([Item]) -> [Item]
    ) -> Self? {
        guard items.indices.contains(index ?? 0) else { return nil }
        guard shuffled else {
            return Self(queue: items, original: items, currentIndex: index ?? 0, isShuffled: false)
        }
        guard let index else {
            return Self(queue: shuffle(items), original: items, currentIndex: 0, isShuffled: true)
        }

        let startingItem = items[index]
        var remaining = items
        remaining.remove(at: index)
        return Self(
            queue: [startingItem] + shuffle(remaining),
            original: items,
            currentIndex: 0,
            isShuffled: true
        )
    }

    /// 抽選の偏りや再現性を確かめられるよう、乱数の出どころを差し替えられる入口も用意する。
    static func make(
        items: [Item],
        startingAt index: Int?,
        shuffled: Bool,
        using generator: inout some RandomNumberGenerator
    ) -> Self? {
        make(items: items, startingAt: index, shuffled: shuffled) { $0.shuffled(using: &generator) }
    }
}
