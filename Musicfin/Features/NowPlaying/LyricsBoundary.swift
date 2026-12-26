import CoreGraphics
import Foundation

/// 操作帯の判定に使う `ScrollView` の幾何（仕様 5.1 章 第 4 版）。
/// 縦位置と器の大きさを**同じ観測で一緒に受け取る**ためだけの型で、両者の届く順序に
/// 判定が左右されないようにする。**末尾の境界もここで出す**ので、内容の高さと差し込みも同じ観測に含める。
nonisolated struct LyricsScrollProbe: Equatable, Sendable {
    /// `contentInsets.top` を足して内容の先頭を 0 に揃えた縦位置。
    var offset: CGFloat
    var containerSize: CGSize
    var contentHeight: CGFloat
    /// 上下の差し込みの合計。器の高さから引くと、内容が実際に動ける幅が出る。
    var verticalInsets: CGFloat

    /// 末尾まで送り切った位置。`offset` がこれを超えている間は、ゴムで引き伸ばされているだけで
    /// 内容の続きを見ている訳ではない。
    var maximumOffset: CGFloat { max(0, contentHeight + verticalInsets - containerSize.height) }

    /// 末尾の境界に張り付いているか。ここに居る間だけ、境界が動くと指を止めていても `judgedOffset` が動く。
    var isAtBottomBoundary: Bool { offset >= maximumOffset }

    /// 境界が動いたせいで判定に使う位置が動く回かどうか（仕様 5.1 章 第 5 版）。
    /// **境界の内側を普通に読んでいる間は数え続ける。**そこでは `judgedOffset` が `offset` そのもので、
    /// 文字サイズなどの更新で内容の高さが変わっても、実際の送りを途中で捨てずに済む。
    static func boundaryMoved(from old: Self, to new: Self) -> Bool {
        // 末尾で挟まれている回だけが危ない。入る直前と出た直後のどちらも拾えるよう両方を見る。
        // 境界の比較には許容を入れない。小さな単調変化でも積もれば帯を出す量になるため、
        // `CGFloat` が別の値になった回をその都度捨てて累積への入口を塞ぐ。
        return old.maximumOffset != new.maximumOffset
            && (old.isAtBottomBoundary || new.isAtBottomBoundary)
    }

    /// 判定に使う位置。**器の外へ出たぶんは境界へ張り付かせる**（仕様 5.1 章 第 5 版）。
    /// 末尾で弾んで戻ってくる間はこの値が動かないので、戻りを「上へ送った」と読むことがなくなる。
    /// 末尾から本当に指で戻せば境界の内側へ入るため、利用者の意思はそのまま残る。
    var judgedOffset: CGFloat { min(max(offset, 0), maximumOffset) }
}

/// 現在行の算出。表示から切り離して、並びが崩れた歌詞でも単体で確かめられるようにする。
nonisolated enum LyricsActiveLine {
    /// 現在行は「再生位置以下で開始時刻が最大の行」（仕様 5.2 章）。
    /// 以前の `lastIndex` は「配列の後ろほど新しい時刻」を前提にしていたが、
    /// 並びは取得元の都合で、時刻順である保証がない。順序に寄りかからず最大値で選ぶ。
    static func index(in lines: [LyricLine], at time: TimeInterval) -> Int? {
        var best: Int?
        var bestStart = -TimeInterval.infinity
        for (index, line) in lines.enumerated() {
            guard let start = line.startSeconds, start <= time, start >= bestStart else { continue }
            best = index
            bestStart = start
        }
        return best
    }
}
