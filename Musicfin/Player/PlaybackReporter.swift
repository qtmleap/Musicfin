import Foundation
import Synchronization
import os

/// 再生状況の送り先。テストで差し替えられるように HTTP クライアントから切り離し、
/// レポーターと DTO だけで単体コンパイルできるようこのファイルに置く。
nonisolated protocol PlaybackReportingClient: Sendable {
    func reportPlaybackStart(_ body: PlaybackProgressBody) async throws
    func reportPlaybackProgress(_ body: PlaybackProgressBody) async throws
    func reportPlaybackStopped(_ body: PlaybackStoppedBody) async throws
}

/// Jellyfin に再生状況を伝える。他のクライアントとの再生位置の共有や再生回数の集計に使われる。
@MainActor
final class PlaybackReporter {
    static let defaultPlayMethod = "DirectStream"
    /// 端末に保存済みのファイルの再生。
    static let localPlayMethod = "DirectPlay"

    private let queue: ReportQueue

    /// サーバーが 1 回の再生を識別するための ID。開始から停止まで同じ値を送る。
    private var playSessionID = UUID().uuidString
    private var playMethod = PlaybackReporter.defaultPlayMethod
    private var repeatMode = "RepeatNone"
    private var reportingItemID: String?
    private var lastProgressReport: TimeInterval = 0

    /// 進捗報告の間隔。短くしすぎるとサーバーへのリクエストが無駄に増える。
    private let progressInterval: TimeInterval

    init(client: any PlaybackReportingClient, progressInterval: TimeInterval = 10) {
        queue = ReportQueue(client: client)
        self.progressInterval = progressInterval
    }

    deinit {
        // 投入済みの報告は送り切ってから、送信側のタスクを終わらせる。
        queue.finish()
    }

    /// 解決済みのストリーム URL から、サーバーが変換して配信しているかを見分ける。
    /// Jellyfin への要求では変換時の配信に HLS を指定しているので、プレイリストなら変換中とみなせる。
    static func playMethod(for url: URL) -> String {
        if url.isFileURL { return localPlayMethod }
        return url.pathExtension.lowercased() == "m3u8" ? "Transcode" : defaultPlayMethod
    }

    /// `playSessionID` を省くと、この再生のための ID をここで発番する。
    func start(
        itemID: String?, position: TimeInterval, playMethod: String = PlaybackReporter.defaultPlayMethod,
        repeatMode: String = "RepeatNone", playSessionID: String? = nil
    ) {
        guard let itemID else { return }
        // 同じ曲の再開で開始を送り直すと、サーバー側で再生回数が水増しされる。
        guard reportingItemID != itemID else {
            progress(itemID: itemID, position: position, isPaused: false, repeatMode: repeatMode)
            return
        }
        self.playSessionID = playSessionID ?? UUID().uuidString
        self.playMethod = playMethod
        self.repeatMode = repeatMode
        reportingItemID = itemID
        lastProgressReport = position
        queue.enqueue(.start(makeBody(itemID: itemID, position: position, isPaused: false)))
    }

    /// 報告中の曲なら再生中への復帰だけを伝え、そうでなければ新しいセッションを始める。
    func resumeOrStart(
        itemID: String?, position: TimeInterval, playMethod: String = PlaybackReporter.defaultPlayMethod,
        repeatMode: String = "RepeatNone", playSessionID: String? = nil
    ) {
        if reportingItemID == itemID {
            progress(itemID: itemID, position: position, isPaused: false, repeatMode: repeatMode)
        } else {
            start(
                itemID: itemID, position: position, playMethod: playMethod, repeatMode: repeatMode,
                playSessionID: playSessionID)
        }
    }

    /// 一時停止・再開・シークの報告。状態の変化を失わないよう間引かない。
    /// 再生方式とセッションは途中で変わらないので開始時の値を使い、`repeatMode` は省くと前回の値を引き継ぐ。
    func progress(itemID: String?, position: TimeInterval, isPaused: Bool, repeatMode: String? = nil) {
        report(itemID: itemID, position: position, isPaused: isPaused, repeatMode: repeatMode, coalescible: false)
    }

    /// 定期的な進捗報告。前回から一定時間経っていなければ何もしない。
    func progressIfNeeded(itemID: String?, position: TimeInterval, isPaused: Bool, repeatMode: String? = nil) {
        guard abs(position - lastProgressReport) >= progressInterval else { return }
        report(itemID: itemID, position: position, isPaused: isPaused, repeatMode: repeatMode, coalescible: true)
    }

    func stop(itemID: String?, position: TimeInterval) {
        guard let itemID, reportingItemID == itemID else { return }
        reportingItemID = nil
        let body = PlaybackStoppedBody(
            itemId: itemID,
            playSessionId: playSessionID,
            positionTicks: position.ticks
        )
        queue.enqueue(.stop(body))
    }

    /// ここまでに投入した報告が送り終わる（または失敗する）まで待つ。終了後はすぐに戻る。
    func flush() async {
        await withCheckedContinuation { queue.enqueue(.barrier($0)) }
    }

    /// 同じアカウントのままトークンが変わったときに使う。まだ送っていない報告から新しい送り先を使う。
    func updateClient(_ client: any PlaybackReportingClient) {
        queue.updateClient(client)
    }

    /// 以降の報告は受け付けない。投入済みの分は送り切る。
    func close() {
        queue.finish()
    }

    private func report(
        itemID: String?, position: TimeInterval, isPaused: Bool, repeatMode: String?, coalescible: Bool
    ) {
        guard let itemID, reportingItemID == itemID else { return }
        if let repeatMode { self.repeatMode = repeatMode }
        lastProgressReport = position
        let body = makeBody(itemID: itemID, position: position, isPaused: isPaused)
        queue.enqueue(.progress(body, coalescible: coalescible))
    }

    private func makeBody(itemID: String, position: TimeInterval, isPaused: Bool) -> PlaybackProgressBody {
        PlaybackProgressBody(
            itemId: itemID,
            playSessionId: playSessionID,
            positionTicks: position.ticks,
            isPaused: isPaused,
            playMethod: playMethod,
            repeatMode: repeatMode
        )
    }
}

private nonisolated enum ReportEvent: Sendable {
    case start(PlaybackProgressBody)
    case progress(PlaybackProgressBody, coalescible: Bool)
    case stop(PlaybackStoppedBody)
    case barrier(CheckedContinuation<Void, Never>)
}

/// 報告を投入順に 1 件ずつ送る。曲ごとに別々のタスクで送ると、停止が次の曲の開始を追い越しうる。
/// 投入を同期処理にしているので、`stop` の直後に閉じられても順序が崩れず、取りこぼさない。
private nonisolated final class ReportQueue: Sendable {
    private struct State {
        var client: any PlaybackReportingClient
        var pending: [ReportEvent] = []
        var waiter: CheckedContinuation<Void, Never>?
        var isClosed = false
    }

    private static let logger = Logger(subsystem: "jp.qleap.musicfin", category: "PlaybackReporter")

    private let state: Mutex<State>

    init(client: any PlaybackReportingClient) {
        state = Mutex(State(client: client))
        // レポーターではなくキューだけを捕捉し、解放を妨げないようにする。
        Task.detached(priority: .utility) { [self] in
            while let (event, client) = await next() {
                await Self.deliver(event, to: client)
            }
        }
    }

    func updateClient(_ client: any PlaybackReportingClient) {
        state.withLock { $0.client = client }
    }

    func enqueue(_ event: ReportEvent) {
        let resumable = state.withLock { state -> CheckedContinuation<Void, Never>? in
            guard !state.isClosed else {
                // 送信側はもう終わっているかもしれないので、待っている側をここで解放する。
                if case .barrier(let continuation) = event { return continuation }
                return nil
            }
            // 通信が滞っている間の定期報告は古い位置に意味がないので、最新の 1 件に置き換える。
            if case .progress(let body, coalescible: true) = event,
                case .progress(let last, coalescible: true) = state.pending.last,
                last.playSessionId == body.playSessionId, last.itemId == body.itemId
            {
                state.pending[state.pending.count - 1] = event
            } else {
                state.pending.append(event)
            }
            defer { state.waiter = nil }
            return state.waiter
        }
        resumable?.resume()
    }

    func finish() {
        let waiter = state.withLock { state -> CheckedContinuation<Void, Never>? in
            state.isClosed = true
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume()
    }

    /// 次の 1 件を取り出す。閉じられていて残りもなければ nil。
    private func next() async -> (ReportEvent, any PlaybackReportingClient)? {
        await withCheckedContinuation { continuation in
            // 空かどうかの確認と待機の登録を同じロックで行い、起こし損ねを防ぐ。
            let isReady = state.withLock { state in
                guard state.pending.isEmpty, !state.isClosed else { return true }
                state.waiter = continuation
                return false
            }
            if isReady { continuation.resume() }
        }
        // 取り出し手は 1 つだけなので、ここに来た時点で何か積まれたか閉じられたかのどちらか。
        return state.withLock { $0.pending.isEmpty ? nil : ($0.pending.removeFirst(), $0.client) }
    }

    /// 報告の失敗は再生を妨げないので、記録するだけで次へ進む。
    private static func deliver(_ event: ReportEvent, to client: any PlaybackReportingClient) async {
        do {
            switch event {
            case .start(let body): try await client.reportPlaybackStart(body)
            case .progress(let body, _): try await client.reportPlaybackProgress(body)
            case .stop(let body): try await client.reportPlaybackStopped(body)
            case .barrier(let continuation): continuation.resume()
            }
        } catch {
            logger.debug("再生状況の報告に失敗: \(error.localizedDescription, privacy: .public)")
        }
    }
}
