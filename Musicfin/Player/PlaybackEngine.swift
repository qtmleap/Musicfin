import Foundation
import Observation
import os

/// キュー管理・再生制御・Jellyfin への再生報告をまとめた再生エンジン。
///
/// 再生意図（`wantsToPlay`）と再生器の実状態（`actualState`）を分けて持ち、公開状態はその 2 つから導く。
/// 片方だけで表すと、中断や読み込みの間に「再生したい」という意図が失われてしまう。
@MainActor
@Observable
final class PlaybackEngine {
    nonisolated struct PlaybackError: Equatable, Sendable {
        let trackID: String
        let message: String
    }

    enum ActualState: Equatable {
        case idle
        case loading
        case buffering
        case playing
        case paused
        case ended
        case failed
    }

    // MARK: - 公開状態

    private(set) var queue: [MediaItem] = []
    private(set) var currentIndex = 0
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    private(set) var currentTime: TimeInterval = 0
    private(set) var isShuffled = false
    private(set) var repeatMode: RepeatMode = .off
    private(set) var playbackError: PlaybackError?

    var currentItem: MediaItem? {
        queue.indices.contains(currentIndex) ? queue[currentIndex] : nil
    }

    /// Jellyfin のメタデータ由来の尺。HLS では AVPlayer 側が不定値を返すためこちらを正とする。
    var duration: TimeInterval {
        if let metadataDuration = currentItem?.duration, metadataDuration > 0 { return metadataDuration }
        return driver.currentItemDuration ?? 0
    }

    var progress: Double {
        guard duration > 0 else { return 0 }
        return min(max(currentTime / duration, 0), 1)
    }

    var hasNext: Bool { currentIndex + 1 < queue.count || repeatMode == .all }

    /// 「次に再生」リストとして表示するための残りのキュー。
    var upcoming: ArraySlice<MediaItem> {
        guard currentIndex + 1 < queue.count else { return [] }
        return queue[(currentIndex + 1)...]
    }

    // MARK: - 依存

    @ObservationIgnored let driver: any PlaybackQueueDriver
    @ObservationIgnored let audioSession: any PlaybackAudioSession
    @ObservationIgnored let entryShuffler: ([PlaybackQueueEntry]) -> [PlaybackQueueEntry]
    @ObservationIgnored let logger = Logger(subsystem: "jp.qleap.musicfin", category: "PlaybackEngine")
    /// ロック画面が補間している位置を見積もるための時計。時間待ちなしで検証できるよう差し替えられる。
    @ObservationIgnored let now: () -> ContinuousClock.Instant
    @ObservationIgnored private let networkMonitor: (any NetworkPathMonitoring)?
    @ObservationIgnored let queuePersistence: (any PlaybackQueuePersisting)?
    @ObservationIgnored private(set) var settings: PlaybackSettings?
    @ObservationIgnored private(set) var streamResolver: (any PlaybackStreamResolving)?
    @ObservationIgnored private(set) var nowPlaying: (any PlaybackNowPlayingSink)?
    @ObservationIgnored private(set) var reporter: PlaybackReporter?
    @ObservationIgnored private(set) var account: PlaybackAccount?

    /// 経路がモバイル回線かどうか。音質の選択にだけ使い、変化しても再生中の曲は差し替えない。
    @ObservationIgnored private var isOnCellular = false {
        didSet {
            refreshLookaheadQuality()
            onCellularChange?(isOnCellular)
        }
    }

    /// 回線の種別を使う他の機能へ伝える。経路の監視を二重に持たずに済み、登録した時点の値もその場で届ける。
    @ObservationIgnored var onCellularChange: ((Bool) -> Void)? {
        didSet { onCellularChange?(isOnCellular) }
    }

    // MARK: - 内部状態（extension 群と共有する）

    @ObservationIgnored var actualState: ActualState = .idle
    /// 利用者が再生を望んでいるか。再生器の都合による停止では落とさない。
    @ObservationIgnored var wantsToPlay = false
    @ObservationIgnored var resumeAfterInterruption = false

    @ObservationIgnored var activeHandle: UUID?
    @ObservationIgnored var activeTrackID: String?
    @ObservationIgnored var activePlayMethod = PlaybackReporter.defaultPlayMethod
    var activeIsLocalFile: Bool { activeHandle != nil && activePlayMethod == PlaybackReporter.localPlayMethod }
    /// サーバーが 1 回の再生を識別するための ID。同じ曲の繰り返しも別の再生なので、停止のたびに作り直す。
    @ObservationIgnored var playSessionID = UUID().uuidString
    /// 曲末に達したが、再生器がまだ次の曲へ進んでいない曲。
    @ObservationIgnored var endedHandle: UUID?
    @ObservationIgnored var lookahead: LookaheadEntry?
    /// 先読みを頼んだときの音質。設定や回線の変化で古くなったかを見分ける。
    @ObservationIgnored var lookaheadQuality: StreamQuality?
    /// 溜め込まないよう直前の 1 曲だけを持つ。
    @ObservationIgnored var departedItem: DepartedItem?
    /// 端末のファイルでは鳴らせなかった曲。覚えておかないと、再試行のたびに同じファイルを開いて失敗する。
    @ObservationIgnored var unplayableLocalTrackIDs: Set<String> = []
    @ObservationIgnored var networkRecovery = NetworkRecovery()
    @ObservationIgnored var persistence = PersistenceState()

    /// ストリーム URL の解決は非同期なので、解決中に曲が切り替わった古い結果を捨てるための世代番号。
    @ObservationIgnored var loadGeneration = 0
    @ObservationIgnored var loadTask: Task<Void, Never>?
    @ObservationIgnored var lookaheadTask: Task<Void, Never>?

    /// 再生する曲を取りに行っている間に別の再生や停止が選ばれたら、遅れて届いた曲で上書きさせないための世代番号。
    @ObservationIgnored private var playbackRequestGeneration: UInt64 = 0
    /// キューの中身が別物に替わった回数。一時停止や曲送りでは変えず、行から始めた再生の続きを足し損ねないようにする。
    @ObservationIgnored private(set) var queueGeneration: UInt64 = 0
    /// 今のキューから利用者が外した曲。取得中の続きが後から届いても、外した曲を戻さないために持つ。
    @ObservationIgnored var removedTrackIDs: Set<String> = []

    @ObservationIgnored var seekGeneration = 0
    @ObservationIgnored var pendingSeekGeneration: Int?
    /// シークの完了を待って再生を始めるか。再生中の通常のシークと区別し、余計な再開報告を避ける。
    @ObservationIgnored var startsAfterSeek = false
    /// 完了を待っているオーディオセッションの有効化。待つ間に選び直された再生へ、古い結果を届けない。
    @ObservationIgnored var pendingActivation: UUID?
    /// 曲が装填されていない間に指定された位置。次の装填で使う。
    @ObservationIgnored var pendingStartPosition: TimeInterval?

    /// ロック画面へ最後に伝えた位置と時刻。OS はここから経過時間を補間する。
    @ObservationIgnored var publishedElapsed: (position: TimeInterval, at: ContinuousClock.Instant)?

    @ObservationIgnored var queueEntries: [PlaybackQueueEntry] = []
    /// シャッフル解除時に元の並びへ戻すための控え。
    @ObservationIgnored var unshuffledEntries: [PlaybackQueueEntry] = []

    var currentEntry: PlaybackQueueEntry? {
        queueEntries.indices.contains(currentIndex) ? queueEntries[currentIndex] : nil
    }

    /// 現在の経路に応じた音質。設定が未注入なら高音質で再生する。
    var streamQuality: StreamQuality {
        guard let settings else { return .high }
        return isOnCellular ? settings.cellularQuality : settings.wifiQuality
    }

    init(
        driver: any PlaybackQueueDriver,
        audioSession: any PlaybackAudioSession,
        networkMonitor: (any NetworkPathMonitoring)? = nil,
        queuePersistence: (any PlaybackQueuePersisting)? = nil,
        now: @escaping () -> ContinuousClock.Instant = { .now },
        shuffle: @escaping ([PlaybackQueueEntry]) -> [PlaybackQueueEntry] = { $0.shuffled() }
    ) {
        self.driver = driver
        self.audioSession = audioSession
        self.networkMonitor = networkMonitor
        self.queuePersistence = queuePersistence
        self.now = now
        entryShuffler = shuffle

        driver.onCurrentItemChange = { [weak self] _ in self?.reconcileTrackTransition() }
        driver.onItemDidPlayToEnd = { [weak self] in self?.handleItemDidPlayToEnd($0) }
        driver.onItemFailed = { [weak self] in self?.handleDriverFailure($0, message: $1) }
        driver.onItemFailedToPlayToEnd = { [weak self] in self?.handleDriverFailure($0, message: $1) }
        driver.onTimeUpdate = { [weak self] in self?.handleTimeUpdate($0, seconds: $1) }
        driver.onTimeControlStateChange = { [weak self] in self?.handleTimeControlStateChange($0) }

        audioSession.onInterruptionBegan = { [weak self] in self?.handleInterruptionBegan() }
        audioSession.onInterruptionEnded = { [weak self] in self?.handleInterruptionEnded(shouldResume: $0) }
        audioSession.onRouteUnavailable = { [weak self] in self?.handleRouteUnavailable() }

        networkMonitor?.onCellularChange = { [weak self] in self?.isOnCellular = $0 }
        networkMonitor?.start()
    }

    // MARK: - 設定

    /// 音質設定を差し替える。鳴っている曲はそのままに、先読み済みの次の曲から反映される。
    func configure(settings: PlaybackSettings) {
        guard settings !== self.settings else { return }
        self.settings = settings
        observeStreamQuality(of: settings)
        refreshLookaheadQuality()
    }

    /// 接続先を差し替える。同じアカウントなら再生を続け、違えば古いサーバーの曲を持ち越さないよう止める。
    /// `account` が無いと同じ相手か判断できないので、別のアカウントとして扱う。
    func configureDependencies(
        account: PlaybackAccount? = nil,
        streamResolver: (any PlaybackStreamResolving)?,
        reportingClient: (any PlaybackReportingClient)?,
        nowPlaying: (any PlaybackNowPlayingSink)?
    ) {
        if let account, account == self.account, let streamResolver, let reportingClient, let reporter {
            // 再ログインでトークンだけが変わることがある。報告中のセッションは保ち、送り手だけを新しくする。
            self.streamResolver = streamResolver
            self.nowPlaying = nowPlaying
            reporter.updateClient(reportingClient)
            // 解決中・先読み済みの URL は古いトークンのものなので、鳴っている曲以外は取り直す。
            if actualState == .loading {
                loadCurrentTrack(shouldPlay: wantsToPlay, initialPosition: currentTime)
            } else {
                rebuildLookahead()
                // ロック画面の絵も古いトークンで取得中かもしれないので、新しい認証で取り直させる。
                if currentItem != nil { updateNowPlaying() }
            }
            return
        }
        // 失効からの再ログインで続きへ戻れるよう、空にする前の位置を残す。
        persistStateNow()
        // 停止は曲の取得中の再生要求も無効にするので、旧アカウントの曲が後から鳴り出すこともない。
        // 閉じた後は報告できないので、旧サーバーに残る再生セッションを先に終わらせる。
        stop()
        reporter?.close()

        unplayableLocalTrackIDs = []
        self.account = streamResolver == nil ? nil : account
        self.streamResolver = streamResolver
        self.nowPlaying = streamResolver == nil ? nil : nowPlaying
        reporter = streamResolver == nil ? nil : reportingClient.map { PlaybackReporter(client: $0) }
        restorePersistedState()
    }

    func makeRemoteCommands() -> PlaybackRemoteCommands {
        PlaybackRemoteCommands(
            play: { [weak self] in self?.play() },
            pause: { [weak self] in self?.pause() },
            toggle: { [weak self] in self?.toggle() },
            next: { [weak self] in self?.playNext() },
            previous: { [weak self] in self?.playPrevious() },
            seek: { [weak self] in self?.seek(to: $0) }
        )
    }

    /// 投入済みの再生報告が送り終わるまで待つ。送信順をテストから確かめるために使う。
    func flushReporter() async {
        await reporter?.flush()
    }

    // MARK: - 非同期の再生要求

    /// 曲を取りに行く前に呼び、届いたら `isCurrentPlaybackRequest` で確かめてから再生する。
    @discardableResult
    func beginAsyncPlaybackRequest() -> UInt64 {
        playbackRequestGeneration &+= 1
        return playbackRequestGeneration
    }

    /// 取得を始めてから、利用者が別の再生や停止を選んでいないか。
    func isCurrentPlaybackRequest(_ token: UInt64) -> Bool { token == playbackRequestGeneration }

    // MARK: - トランスポート操作

    func play() {
        guard currentItem != nil else { return }
        settleAdvancedLookahead()
        resumeAfterInterruption = false
        setPlaybackError(nil)

        // 読み込み直すと進行中の解決を捨ててしまうので、意図だけを残して完了を待つ。
        if actualState == .loading {
            wantsToPlay = true
            syncPublishedState()
            updateNowPlaying()
            return
        }
        guard isTrackLoaded else {
            let startAt = pendingStartPosition ?? (actualState == .ended ? 0 : currentTime)
            loadCurrentTrack(shouldPlay: true, initialPosition: startAt)
            return
        }

        wantsToPlay = true
        // 先に鳴らすとシーク前の位置の音が漏れるため、完了を待って始める。
        if pendingSeekGeneration != nil {
            startsAfterSeek = true
            actualState = .buffering
            syncPublishedState()
            updateNowPlaying()
            return
        }
        startPlaybackIfWanted()
    }

    func pause() {
        // 曲の取得中に止めたりイヤホンが外れたりした後で、届いた曲が勝手に鳴り出さないようにする。
        beginAsyncPlaybackRequest()
        resumeAfterInterruption = false
        // 利用者が止めた後に、回線の復帰で勝手に鳴り出さないようにする。
        networkRecovery.reset()
        suspendPlayback()
    }

    func toggle() { isPlaying ? pause() : play() }

    func stop() {
        beginAsyncPlaybackRequest()
        advanceQueueGeneration()
        finishCurrentTrackSession()
        invalidatePendingLoads()
        networkRecovery.reset()
        driver.pause()
        driver.removeAllItems()
        queueEntries = []
        unshuffledEntries = []
        syncQueueProjection(currentIndex: 0, isShuffled: false)
        setCurrentTime(0)
        setPlaybackError(nil)
        pendingStartPosition = nil
        wantsToPlay = false
        resumeAfterInterruption = false
        actualState = .idle
        syncPublishedState()
        nowPlaying?.clear()
    }

    func seek(to time: TimeInterval) {
        guard currentItem != nil else { return }
        settleAdvancedLookahead()
        // 利用者が今の曲の位置を選んだ以上、前の曲の失敗でそこから引き戻さない。
        forgetDepartedItem()
        let clamped = min(max(time, 0), max(duration, 0))
        setCurrentTime(clamped)
        updateNowPlaying()
        // 装填前や曲末ではシークする相手がいないので、次の装填に位置を引き継ぐ。
        guard isTrackLoaded else {
            pendingStartPosition = clamped
            return
        }
        reportProgress(at: clamped, isPaused: !isPlaying)
        seekDriver(to: clamped, startingAfterwards: false)
    }

    /// 再生器が操作できる曲を抱えているか。
    var isTrackLoaded: Bool {
        guard let activeHandle, driver.currentItemHandle == activeHandle else { return false }
        return ![.idle, .loading, .ended, .failed].contains(actualState)
    }

    // MARK: - 公開状態の書き込み口

    // 公開状態を `private(set)` に保つため、別ファイルの extension からの更新はここを通す。

    /// 再生中・読み込み中の表示を、意図と実状態から導き直す。
    func syncPublishedState() {
        let buffering = wantsToPlay && (actualState == .loading || actualState == .buffering)
        if isPlaying != wantsToPlay { isPlaying = wantsToPlay }
        if isBuffering != buffering { isBuffering = buffering }
    }

    /// 編集したキューを公開側へ写す。位置と並びが食い違う瞬間を見せないよう一度に更新する。
    func syncQueueProjection(currentIndex: Int, isShuffled: Bool) {
        queue = queueEntries.map(\.item)
        self.currentIndex = currentIndex
        self.isShuffled = isShuffled
        persistStateNow()
    }

    /// キューを丸ごと差し替えるか空にするときだけ呼ぶ。
    func advanceQueueGeneration() {
        queueGeneration &+= 1
        removedTrackIDs = []
    }

    func setCurrentIndex(_ index: Int) { currentIndex = index }

    func setCurrentTime(_ time: TimeInterval) { currentTime = time }

    func setRepeatMode(_ mode: RepeatMode) {
        repeatMode = mode
        persistStateNow()
    }

    func setPlaybackError(_ error: PlaybackError?) {
        if playbackError != error { playbackError = error }
    }

    /// 再生・停止・シーク・曲送りは必ずここを通るので、保存も合わせて頼む。同じ操作の中の重複は 1 回にまとまる。
    func updateNowPlaying() {
        persistStateNow()
        publishedElapsed = (currentTime, now())
        nowPlaying?.update(item: currentItem, isPlaying: isAdvancing, position: currentTime, duration: duration)
    }
}
