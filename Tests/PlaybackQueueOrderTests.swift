import Foundation

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        FileHandle.standardError.write(Data("PlaybackQueueOrder: \(message)\n".utf8))
        exit(1)
    }
}

/// 種が同じなら同じ並びを返す乱数（SplitMix64）。
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}

private func makeOrder(
    _ items: [Int],
    startingAt index: Int?,
    shuffled: Bool
) -> PlaybackQueueOrder<Int>? {
    PlaybackQueueOrder.make(
        items: items,
        startingAt: index,
        shuffled: shuffled,
        shuffle: { Array($0.reversed()) }
    )
}

let original = [10, 20, 30, 40]
let shuffled = makeOrder(original, startingAt: 2, shuffled: true)
expect(shuffled?.queue == [30, 40, 20, 10], "選んだ曲を先頭にして残りを注入順に並べる")
expect(shuffled?.original == original, "元順を保持する")
expect(shuffled?.currentIndex == 0, "shuffle時の開始位置を先頭にする")
expect(shuffled?.isShuffled == true, "shuffle状態を同時に確定する")
expect(shuffled?.queue.sorted() == original.sorted(), "重複や欠落を作らない")

let ordered = makeOrder(original, startingAt: 2, shuffled: false)
expect(ordered?.queue == original, "通常再生は元順を保つ")
expect(ordered?.currentIndex == 2, "通常再生は指定位置から始める")
expect(ordered?.isShuffled == false, "通常再生状態を同時に確定する")

expect(makeOrder([], startingAt: 0, shuffled: true) == nil, "空配列を拒否する")
expect(makeOrder(original, startingAt: -1, shuffled: true) == nil, "負の位置を拒否する")
expect(makeOrder(original, startingAt: original.count, shuffled: true) == nil, "範囲外を拒否する")

let unchosen = makeOrder(original, startingAt: nil, shuffled: true)
expect(unchosen?.queue == [40, 30, 20, 10], "選んだ曲がなければ先頭の曲も並べ替えに含める")
expect(unchosen?.original == original && unchosen?.currentIndex == 0, "抽選しても元順と先頭からの開始を保つ")
let unchosenOrdered = makeOrder(original, startingAt: nil, shuffled: false)
expect(unchosenOrdered?.queue == original && unchosenOrdered?.currentIndex == 0, "通常再生は先頭から始める")
expect(makeOrder([], startingAt: nil, shuffled: true) == nil, "選んだ曲がなくても空配列を拒否する")
expect(makeOrder([], startingAt: nil, shuffled: false) == nil, "通常再生でも空配列を拒否する")

private func randomQueues(startingAt index: Int?) -> [[Int]] {
    var generator = SeededGenerator(state: 1)
    return (0..<200).compactMap { _ in
        PlaybackQueueOrder.make(items: original, startingAt: index, shuffled: true, using: &generator)?.queue
    }
}
let drawn = randomQueues(startingAt: nil)
expect(drawn == randomQueues(startingAt: nil), "同じ乱数なら同じ並びになる")
expect(drawn.count == 200 && drawn.allSatisfy { $0.sorted() == original }, "抽選で重複や欠落を作らない")
expect(Set(drawn.compactMap(\.first)) == Set(original), "どの曲も最初の曲になりうる")
expect(randomQueues(startingAt: 2).allSatisfy { $0.first == 30 }, "選んだ曲は乱数に関係なく先頭に置く")

print("PlaybackQueueOrder: atomic ordered, shuffled and random starts passed")
