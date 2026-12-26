import SwiftUI

// MARK: - 行送りの動き方

/// 歌詞が次の行へ送られるときの動き方。**実機で見比べるための一時的な切り替え**で、
/// どれが Apple Music に近いか決まったら 1 つだけ残して畳む（仕様 5.2 章）。
/// 保存先を `Core/Settings/` に足さず `@AppStorage` にしているのは、
/// 比較が済んだら消す設定を再生の設定と同じ器に混ぜないため。
nonisolated enum LyricsScrollAnimation: String, CaseIterable, Identifiable {
    /// 弾まない加減速。現行の挙動で、これを既定にする。
    case easeInOut
    /// ばねだが行き過ぎない。加減速との差は終わり際の詰まり方だけになる。
    case smooth
    /// preset が持つ 0.15 の弾みで、行き過ぎてから戻る。
    case snappy
    /// preset が持つ 0.3 の弾みで、はっきり行き過ぎる。
    case bouncy

    /// `@AppStorage` のキー。設定画面と歌詞本文の 2 か所から同じ値を読むので一つ置く。
    static let storageKey = "lyrics.scroll.animation"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .easeInOut: String(localized: "加減速")
        case .smooth: String(localized: "弾まないばね")
        case .snappy: String(localized: "小さく弾むばね")
        case .bouncy: String(localized: "大きく弾むばね")
        }
    }

    /// `extraBounce: 0` は「弾まない」ではなく「**preset 自身の弾みに上乗せしない**」の意味で、
    /// `.snappy` は 0.15、`.bouncy` は 0.3 の弾みが残る。3 つのばねはそこだけが違う。
    var animation: Animation {
        switch self {
        case .easeInOut: .easeInOut(duration: 0.3)
        case .smooth: .smooth(duration: 0.3, extraBounce: 0)
        case .snappy: .snappy(duration: 0.3, extraBounce: 0)
        case .bouncy: .bouncy(duration: 0.3, extraBounce: 0)
        }
    }
}
