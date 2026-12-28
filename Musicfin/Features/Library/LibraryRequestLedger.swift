import Foundation

/// 収録曲の要求と、取得済みの一覧の新旧。追い越して届いた応答や、更新より前の応答を見分ける。
nonisolated struct TrackRequestLedger {
    private var clock = 0
    private var cached: [String: (clock: Int, isPlaylist: Bool)] = [:]
    /// これ以前に要求したプレイリストの収録曲は、一覧の取り直しで古くなった。
    private var playlistsExpiredAt = 0

    /// 今までに出した最後の要求。
    var latest: Int { clock }

    mutating func begin() -> Int {
        clock += 1
        return clock
    }

    /// 後から出した要求の結果が、もう入っているか。
    func isOvertaken(_ request: Int, for id: String) -> Bool {
        (cached[id]?.clock ?? 0) > request
    }

    /// 保存してよければ記録して `true` を返す。
    mutating func accept(_ request: Int, for id: String, isPlaylist: Bool) -> Bool {
        // 一覧の取り直しより前の応答は、今回の表示には使えても、次に開いたときには古い。
        guard !isPlaylist || request > playlistsExpiredAt else { return false }
        cached[id] = (request, isPlaylist)
        return true
    }

    /// 古くなったプレイリストの ID を返す。更新を始めた後に取った収録曲は十分に新しいので残す。
    mutating func expirePlaylists(requestedBy limit: Int) -> [String] {
        playlistsExpiredAt = max(playlistsExpiredAt, limit)
        let expired = cached.filter { $0.value.isPlaylist && $0.value.clock <= limit }.map(\.key)
        for id in expired { cached[id] = nil }
        return expired
    }

    /// 順番は戻さない。待っている要求が、リセット後の要求より新しく見えてしまう。
    mutating func removeAll() { cached = [:] }
}

/// 送信中のお気に入り。連打の途中で失敗しても、新しい操作を巻き戻さないために持つ。
nonisolated struct FavoriteMutation {
    /// 連打を始める前の値。ここから増えた曲だけを一覧へ足す。
    let original: Bool
    /// サーバーが最後に受け付けた値。すべて送り終えた時点の表示はこれに揃える。
    var confirmed: Bool
    var remaining: Int
    /// 最後に積んだ送信。次の操作はこれが終わるのを待つ。
    var request: Task<Void, Never>
}

/// プレイリストの編集の状態。`LibraryStore` の拡張は値を保存できないので、まとめてここに置く。
nonisolated struct PlaylistEditingState {
    var errorMessage: String?
    /// サーバーが編集を拒んだプレイリスト。押しても必ず失敗する操作を、画面が出し続けないようにする。
    var nonEditableIDs: Set<String> = []
    /// 送信待ちを含む編集の数。残っている間に収録曲を取り直すと、画面の並びが途中の状態へ巻き戻って見える。
    var pendingCounts: [String: Int] = [:]
    /// 最後に積んだ編集。位置の指定は前の編集の結果に依存するので、次の編集はこれが終わるのを待つ。
    var tail: Task<Void, Never>?
}
