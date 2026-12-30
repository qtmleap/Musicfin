import Foundation

/// 収録曲の要求と、取得済みの一覧の新旧。追い越して届いた応答や、更新より前の応答を見分ける。
nonisolated struct TrackRequestLedger {
    private var clock = 0
    private var cached: [String: (clock: Int, isPlaylist: Bool)] = [:]
    /// これ以前に要求したプレイリストの収録曲は、一覧の取り直しで古くなった。
    private var playlistsExpiredAt = 0
    /// 編集で古くなった時点。それより前に要求した応答は、編集前の並びかもしれない。
    private var expiredAt: [String: Int] = [:]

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
        guard !isPlaylist || request > playlistsExpiredAt, request > expiredAt[id, default: 0] else { return false }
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

    /// 編集が通った直後に呼ぶ。控えを消すだけでは、編集前に出した要求の応答が新しい一覧として入ってしまう。
    mutating func expire(containerID: String) {
        cached[containerID] = nil
        expiredAt[containerID] = clock
    }

    /// 順番は戻さない。待っている要求が、リセット後の要求より新しく見えてしまう。
    mutating func removeAll() {
        cached = [:]
        expiredAt = [:]
    }
}

/// 1 つの一覧の取り直しの新旧。遅れて届いた古い応答で、新しい一覧や手元の変更を上書きさせない。
nonisolated struct ListRefreshGate: Equatable, Sendable {
    private(set) var latestIssued = 0
    private(set) var lastCommitted = 0

    mutating func begin() -> Int {
        latestIssued &+= 1
        return latestIssued
    }

    /// 最後の要求だけでなく、取り込み済みより新しければ受け入れる。後の要求が失敗しても、前の応答で一覧を出せる。
    mutating func commit(_ token: Int) -> Bool {
        guard token > lastCommitted else { return false }
        lastCommitted = token
        return true
    }

    /// 追い越された要求の失敗は、後の要求の結果が出るので案内しない。
    func shouldReportError(_ token: Int) -> Bool {
        token == latestIssued && token > lastCommitted
    }

    /// 手元で一覧を書き換えたときに呼ぶ。待っている要求の応答は、書き換える前の内容になる。
    mutating func raiseFloor() {
        lastCommitted = latestIssued
    }
}

nonisolated struct ListRefreshGenerations: Equatable, Sendable {
    var artists = ListRefreshGate()
    var playlists = ListRefreshGate()

    mutating func invalidateAll() {
        artists.raiseFloor()
        playlists.raiseFloor()
    }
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
    /// 全曲を受け取れたと確かめられていないプレイリスト。見えていない曲があるまま位置や行で編集させない。
    var incompletePlaylistIDs: Set<String> = []
    /// 上のプレイリストについてサーバーが申告した曲数。
    var incompleteTotals: [String: Int] = [:]
}

/// 詳細画面で先に動かした並びと、サーバーが受け付けた並びの対応。
///
/// 送信にも取り直しにも失敗したとき、動かした後の並びを残すと、サーバーと違う位置を次の編集で指してしまう。
nonisolated struct PlaylistOptimisticEditor {
    /// どの画面の状態に対する編集か。待つ間に対象やアカウントが替わったら、結果を今の画面へ書かせない。
    struct MutationTicket: Equatable, Sendable {
        let accountGeneration: Int
        let playlistID: String
        let epoch: Int
    }

    enum FinishAction: Equatable, Sendable {
        /// 収録曲を読み直し、`completeReconciliation` で締める。
        case reconcile(ticket: MutationTicket, forceReload: Bool, fallbackTracks: [MediaItem])
    }

    private(set) var pendingMutations = 0
    private(set) var isReconciling = false
    private var accountGeneration = 0
    private var playlistID = ""
    /// 同じプレイリストへ戻ってきても前回の編集と区別できるよう、やり直すたびに進めて戻さない。
    private var epoch = 0
    /// サーバーが最後に受け付けた並び。
    private var confirmedTracks: [MediaItem]?
    private var anyFailed = false

    /// 読み直しが終わるまでは行の ID も位置も古いので、次の編集を受け付けない。
    var isBusy: Bool { pendingMutations > 0 || isReconciling }

    mutating func reset(accountGeneration: Int, playlistID: String) {
        self.accountGeneration = accountGeneration
        self.playlistID = playlistID
        epoch &+= 1
        pendingMutations = 0
        isReconciling = false
        confirmedTracks = nil
        anyFailed = false
    }

    func isValid(_ ticket: MutationTicket) -> Bool {
        ticket == MutationTicket(accountGeneration: accountGeneration, playlistID: playlistID, epoch: epoch)
    }

    /// - Parameter currentTracks: 手元の並びを動かす前の一覧。
    mutating func beginMutation(
        accountGeneration: Int, playlistID: String, currentTracks: [MediaItem]
    ) -> MutationTicket {
        if accountGeneration != self.accountGeneration || playlistID != self.playlistID {
            reset(accountGeneration: accountGeneration, playlistID: playlistID)
        }
        if pendingMutations == 0 {
            confirmedTracks = currentTracks
            anyFailed = false
        }
        pendingMutations += 1
        return MutationTicket(accountGeneration: accountGeneration, playlistID: playlistID, epoch: epoch)
    }

    /// - Returns: 送信がすべて終わったら次にすること。まだ残っている、または古い編集なら nil。
    mutating func finishMutation(
        ticket: MutationTicket, succeeded: Bool, tracksAfterSuccess: [MediaItem]
    ) -> FinishAction? {
        guard isValid(ticket), pendingMutations > 0 else { return nil }
        if succeeded { confirmedTracks = tracksAfterSuccess } else { anyFailed = true }
        pendingMutations -= 1
        guard pendingMutations == 0 else { return nil }
        isReconciling = true
        return .reconcile(ticket: ticket, forceReload: anyFailed, fallbackTracks: confirmedTracks ?? [])
    }

    /// - Returns: 読み直しに失敗して画面を戻す必要があるときの並び。
    mutating func completeReconciliation(
        ticket: MutationTicket, reloadSucceeded: Bool, fallbackTracks: [MediaItem]
    ) -> [MediaItem]? {
        guard isValid(ticket) else { return nil }
        isReconciling = false
        confirmedTracks = nil
        return reloadSucceeded ? nil : fallbackTracks
    }
}
