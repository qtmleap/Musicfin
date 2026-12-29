import Foundation

nonisolated enum PlaybackEndAction: Equatable, Sendable {
    case advance
    case none
}

nonisolated enum PlaybackTimeControlState: Equatable, Sendable {
    case paused
    case waiting
    case playing
}

nonisolated enum PlaybackItemStatus: Equatable, Sendable {
    case unknown
    case readyToPlay
    case failed(String)
}

/// 曲そのものではなく通信の途切れによる失敗か。つなぎ直せば鳴る見込みがあるものだけを自動の再試行に回す。
nonisolated enum TransientNetworkError {
    private static let codes: Set<URLError.Code> = [
        .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost,
        .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff,
    ]
    /// CFNetwork は `URLError` と同じ番号を使う。
    private static let domains: Set<String> = [NSURLErrorDomain, "kCFErrorDomainCFNetwork"]

    /// AVFoundation は通信の失敗を自分のエラーで包むことがあるので、原因まで辿る。
    static func matches(_ error: (any Error)?) -> Bool {
        guard let error = error as NSError? else { return false }
        if domains.contains(error.domain), codes.contains(URLError.Code(rawValue: error.code)) { return true }
        return error.underlyingErrors.contains(where: matches)
    }
}

/// キュー上の 1 要素。同じ曲が複数回並ぶと `MediaItem.id` では位置を区別できないため、位置ごとの ID を持たせる。
nonisolated struct PlaybackQueueEntry: Codable, Equatable, Sendable {
    let entryID: UUID
    let item: MediaItem

    init(entryID: UUID = UUID(), item: MediaItem) {
        self.entryID = entryID
        self.item = item
    }
}

/// 再生を続けたまま接続先を差し替えてよいかの判断材料。トークンは同じ利用者でも変わるので含めない。
nonisolated struct PlaybackAccount: Codable, Equatable, Sendable {
    let serverURL: URL
    let userID: String
}

/// ロック画面などから届く操作。MediaPlayer に依存せずにエンジンから渡すための入れ物。
struct PlaybackRemoteCommands {
    var play: () -> Void
    var pause: () -> Void
    var toggle: () -> Void
    var next: () -> Void
    var previous: () -> Void
    var seek: (TimeInterval) -> Void
}

/// キュー再生器の抽象。AVPlayerItem を外へ出さず、装填ごとに発番したハンドルだけで曲を指す。
///
/// 通知は遅れて届きうるので、受け手は通知の引数ではなく `currentItemHandle` などの現在値を正とする。
@MainActor
protocol PlaybackQueueDriver: AnyObject {
    var currentItemHandle: UUID? { get }
    var currentItemDuration: TimeInterval? { get }
    /// シークが中断されたとき、実際にどこにいるかを確かめるために使う。
    var currentItemTime: TimeInterval? { get }
    var timeControlState: PlaybackTimeControlState { get }

    var onCurrentItemChange: ((UUID?) -> Void)? { get set }
    var onItemDidPlayToEnd: ((UUID) -> Void)? { get set }
    var onItemFailed: ((UUID, String) -> Void)? { get set }
    var onItemFailedToPlayToEnd: ((UUID, String) -> Void)? { get set }
    var onTimeUpdate: ((UUID, TimeInterval) -> Void)? { get set }
    var onTimeControlStateChange: ((PlaybackTimeControlState) -> Void)? { get set }

    func itemStatus(for handle: UUID) -> PlaybackItemStatus?
    /// 失敗の文言は表示用に翻訳されていて原因を読み取れないので、通信の途切れによる失敗かを別に答える。
    func isTransientNetworkError(for handle: UUID) -> Bool
    func setActionAtItemEnd(_ action: PlaybackEndAction)
    /// 積めなかったときは `nil` を返し、何も保持しない。
    @discardableResult
    func insert(url: URL, after previousHandle: UUID?) -> UUID?
    func remove(handle: UUID)
    /// 再生器が自分で送り終えた曲の追跡だけをやめる。再生器のキューには触らない。
    func retire(handle: UUID)
    /// 再生器を空にする。`handle` の曲は、遅れて届く失敗を見分けられるよう `retire` されるまで追跡を続ける。
    func removeAllItems(keeping handle: UUID?)
    func play()
    func pause()
    /// 目的の位置へ届かずに中断されたときは、完了に `false` を渡す。
    func seek(to time: TimeInterval, completion: @escaping @MainActor (Bool) -> Void)
}

extension PlaybackQueueDriver {
    /// 原因を区別できない再生器では、曲そのものの失敗として扱う。
    func isTransientNetworkError(for handle: UUID) -> Bool { false }
    func removeAllItems() { removeAllItems(keeping: nil) }
}

@MainActor
protocol PlaybackAudioSession: AnyObject {
    var onInterruptionBegan: (() -> Void)? { get set }
    var onInterruptionEnded: ((_ shouldResume: Bool) -> Void)? { get set }
    var onRouteUnavailable: (() -> Void)? { get set }
    /// 通知は有効化の前から届く。最初の読み込み中に出力先が失われても、再生意図を取り消せるようにするため。
    ///
    /// OS によっては後から完了するので、結果は `completion` で 1 度だけ返す。その場で呼んでもよい。
    func activate(completion: @escaping @MainActor ((any Error)?) -> Void)
}

@MainActor
protocol PlaybackNowPlayingSink: AnyObject {
    func update(item: MediaItem?, isPlaying: Bool, position: TimeInterval, duration: TimeInterval)
    func updateElapsed(_ position: TimeInterval, isPlaying: Bool)
    func clear()
}

nonisolated protocol PlaybackStreamResolving: Sendable {
    func resolvedAudioStreamURL(itemID: String, quality: StreamQuality) async throws -> URL
    /// 端末のファイルが鳴らせないと分かった曲のために、サーバーのストリームだけを返す。
    func remoteAudioStreamURL(itemID: String, quality: StreamQuality) async throws -> URL
}

nonisolated extension PlaybackStreamResolving {
    /// 端末のファイルを使わない解決では、どちらも同じ。
    func remoteAudioStreamURL(itemID: String, quality: StreamQuality) async throws -> URL {
        try await resolvedAudioStreamURL(itemID: itemID, quality: quality)
    }
}

/// 端末に保存済みの音声の在りか。ダウンロードの管理に依存せずに、エンジンだけで組み立てられるようにする。
nonisolated protocol LocalAudioProviding: Sendable {
    func localAudioURL(forTrackID trackID: String) async -> URL?
}

@MainActor
protocol NetworkPathMonitoring: AnyObject {
    var onCellularChange: ((Bool) -> Void)? { get set }
    /// テザリングなど、セルラーではないが通信量に課金される経路も含む。
    /// 再生の音質はセルラーかどうかで選ぶので、ダウンロードを止めるかの判断にだけ使う。
    var onExpensiveChange: ((Bool) -> Void)? { get set }
    func start()
}

extension NetworkPathMonitoring {
    /// 課金される経路を区別できない監視役は、何も知らせない。
    var onExpensiveChange: ((Bool) -> Void)? {
        get { nil }
        // 受け手を持たないので捨てる。空の本体だけでは unused_setter_value に掛かる。
        set { _ = newValue }
    }
}
