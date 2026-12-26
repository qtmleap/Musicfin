/// 自前の検索欄が binding へ送った値と、遅れて戻ってくる再評価を突き合わせる。
/// UIKit に依存させないのは、欄を組み立てずに判定を検証できるようにするため。
nonisolated struct SearchFieldEchoTracker {
    /// この欄が binding へ送った値を送った順に憶える。
    private(set) var sentTexts: [String] = []

    mutating func recordSent(_ text: String) {
        sentTexts.append(text)
    }

    /// 再評価で届いた `incoming` を欄へ書き戻すべきなら `true`。
    mutating func shouldApply(_ incoming: String, fieldText: String?, hasMarkedText: Bool) -> Bool {
        // 変換途中の文字を SwiftUI の再評価で壊さない。
        guard !hasMarkedText else { return false }
        // 再評価は入力より遅れて届くので、この欄が自分で送った値が古いまま返ってくる。
        // 速く打つと「Ray」が「R」に戻るのはこれ。ただし編集中を丸ごと除くと、sidebar の
        // 検索を選び直したときの `searchQuery = ""` まで届かなくなる。そこで「自分が送った値」
        // だけを無視し、外から来た値は編集中でも反映する。
        // 欄の今の文字と同じ値でも履歴は消す。先に同値で抜けると、一度空にした履歴が残ったままになり、
        // 後から来た外部の空文字まで自分の echo と見なして無視してしまう。
        if let echo = sentTexts.firstIndex(of: incoming) {
            sentTexts.removeFirst(echo + 1)
            return false
        }
        guard fieldText != incoming else { return false }
        sentTexts.removeAll()
        return true
    }

    /// 編集を抜けたら憶えた値を捨てる。次の編集まで持ち越すと、外からの変更を取りこぼす。
    mutating func endEditing() {
        sentTexts.removeAll()
    }
}
