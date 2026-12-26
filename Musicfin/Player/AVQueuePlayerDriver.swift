import AVFoundation
import Foundation

/// `AVQueuePlayer` を `PlaybackQueueDriver` として見せる。再生の方針は持たず、状態と通知の橋渡しだけを行う。
@MainActor
final class AVQueuePlayerDriver: PlaybackQueueDriver {
    var onCurrentItemChange: ((UUID?) -> Void)?
    var onItemDidPlayToEnd: ((UUID) -> Void)?
    var onItemFailed: ((UUID, String) -> Void)?
    var onItemFailedToPlayToEnd: ((UUID, String) -> Void)?
    var onTimeUpdate: ((UUID, TimeInterval) -> Void)?
    var onTimeControlStateChange: ((PlaybackTimeControlState) -> Void)?

    private let player = AVQueuePlayer()
    private let cleanup = CleanupBox()

    private var itemsByHandle: [UUID: AVPlayerItem] = [:]
    private var handleByItemID: [ObjectIdentifier: UUID] = [:]
    private var statusObservations: [UUID: NSKeyValueObservation] = [:]
    /// 途中で途切れた曲は `status` が `.failed` にならないことがあるため、通知で知った失敗も控えておく。
    private var failuresByHandle: [UUID: Failure] = [:]
    private var currentItemObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?

    /// `any Error` は通知の境界を越えて渡せないので、必要な値だけを取り出しておく。
    private nonisolated struct Failure: Sendable {
        let message: String
        let isTransientNetworkError: Bool

        init(_ error: (any Error)?) {
            message = error?.localizedDescription ?? String(localized: "不明なエラー")
            isTransientNetworkError = TransientNetworkError.matches(error)
        }
    }

    /// 送り終えた曲を抱え込んでいないかをテストから確かめるための数。
    var trackedItemCount: Int { itemsByHandle.count }

    init(isMuted: Bool = false) {
        player.automaticallyWaitsToMinimizeStalling = true
        player.actionAtItemEnd = .advance
        player.isMuted = isMuted
        observePlayer()
        observeNotifications()
    }

    // MARK: - 現在値

    var currentItemHandle: UUID? {
        player.currentItem.flatMap { handleByItemID[ObjectIdentifier($0)] }
    }

    /// HLS では不定値になるので、有限の値だけを返す。
    var currentItemDuration: TimeInterval? {
        guard let seconds = player.currentItem?.duration.seconds, seconds.isFinite else { return nil }
        return seconds
    }

    var currentItemTime: TimeInterval? {
        guard let seconds = player.currentItem?.currentTime().seconds, seconds.isFinite else { return nil }
        return seconds
    }

    var timeControlState: PlaybackTimeControlState {
        switch player.timeControlStatus {
        case .paused: .paused
        case .waitingToPlayAtSpecifiedRate: .waiting
        case .playing: .playing
        @unknown default: .waiting
        }
    }

    /// 失敗の通知は次曲への切り替わりより遅れて届きうるので、エンジンが同期的に照合できるようにする。
    func itemStatus(for handle: UUID) -> PlaybackItemStatus? {
        if let failure = failuresByHandle[handle] { return .failed(failure.message) }
        guard let item = itemsByHandle[handle] else { return nil }
        switch item.status {
        case .failed: return .failed(Failure(item.error).message)
        case .readyToPlay: return .readyToPlay
        default: return .unknown
        }
    }

    func isTransientNetworkError(for handle: UUID) -> Bool {
        if let failure = failuresByHandle[handle] { return failure.isTransientNetworkError }
        return TransientNetworkError.matches(itemsByHandle[handle]?.error)
    }

    // MARK: - キュー

    func setActionAtItemEnd(_ action: PlaybackEndAction) {
        switch action {
        case .advance: player.actionAtItemEnd = .advance
        case .none: player.actionAtItemEnd = .none
        }
    }

    @discardableResult
    func insert(url: URL, after previousHandle: UUID?) -> UUID? {
        var previousItem: AVPlayerItem?
        if let previousHandle {
            // 直前の曲が既に無いのに末尾へ積むと順序が崩れるため、先頭・末尾への代替はしない。
            guard let item = itemsByHandle[previousHandle], player.items().contains(item) else { return nil }
            previousItem = item
        }

        let item = AVPlayerItem(asset: AVURLAsset(url: url))
        // 曲間で途切れないよう十分にバッファする。
        item.preferredForwardBufferDuration = 10
        guard player.canInsert(item, after: previousItem) else { return nil }

        let handle = UUID()
        // 挿入と同時に現在曲の通知が走るので、対応表は先に用意しておく。
        itemsByHandle[handle] = item
        handleByItemID[ObjectIdentifier(item)] = handle
        statusObservations[handle] = observeStatus(of: item, handle: handle)
        player.insert(item, after: previousItem)
        return handle
    }

    func remove(handle: UUID) {
        guard let item = forget(handle) else { return }
        player.remove(item)
    }

    func retire(handle: UUID) {
        forget(handle)
    }

    func removeAllItems(keeping handle: UUID?) {
        for tracked in Array(itemsByHandle.keys) where tracked != handle { forget(tracked) }
        player.removeAllItems()
    }

    @discardableResult
    private func forget(_ handle: UUID) -> AVPlayerItem? {
        statusObservations.removeValue(forKey: handle)
        failuresByHandle.removeValue(forKey: handle)
        guard let item = itemsByHandle.removeValue(forKey: handle) else { return nil }
        handleByItemID.removeValue(forKey: ObjectIdentifier(item))
        return item
    }

    // MARK: - トランスポート

    func play() { player.play() }

    func pause() { player.pause() }

    func seek(to time: TimeInterval, completion: @escaping @MainActor (Bool) -> Void) {
        let target = CMTime(seconds: time, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { finished in
            // 完了は任意のスレッドから、あるいは呼び出しの中で同期的に届くため、順序を揃えて渡す。
            Task { @MainActor in completion(finished) }
        }
    }

    // MARK: - 監視

    private func observePlayer() {
        // KVO の配送スレッドは保証されない。変化時点の曲の同一性だけを取り出して渡す。
        // 処理が遅れて次の曲へ進んでいても、通過した曲の通知を落とさないため。
        currentItemObservation = player.observe(\.currentItem, options: [.new]) { [weak self] _, change in
            let identifier = change.newValue.flatMap { $0 }.map(ObjectIdentifier.init)
            Task { @MainActor [weak self] in
                guard let self else { return }
                onCurrentItemChange?(identifier.flatMap { handleByItemID[$0] })
            }
        }
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                onTimeControlStateChange?(timeControlState)
            }
        }

        let interval = CMTime(seconds: 0.2, preferredTimescale: 600)
        let observer = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            let seconds = time.seconds
            MainActor.assumeIsolated {
                guard let self, seconds.isFinite, let handle = self.currentItemHandle else { return }
                self.onTimeUpdate?(handle, seconds)
            }
        }
        cleanup.add { [player] in player.removeTimeObserver(observer) }
    }

    private func observeNotifications() {
        // Notification から取り出せるのは非 Sendable な AVPlayerItem なので、
        // 同一性の判定に使う ObjectIdentifier だけを境界の外へ渡す。
        cleanup.observe(AVPlayerItem.didPlayToEndTimeNotification) { [weak self] notification in
            let identifier = (notification.object as? AVPlayerItem).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self, let identifier, let handle = self.handleByItemID[identifier] else { return }
                self.onItemDidPlayToEnd?(handle)
            }
        }

        cleanup.observe(AVPlayerItem.failedToPlayToEndTimeNotification) { [weak self] notification in
            let identifier = (notification.object as? AVPlayerItem).map(ObjectIdentifier.init)
            let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? any Error
            let failure = Failure(error)
            MainActor.assumeIsolated {
                guard let self, let identifier, let handle = self.handleByItemID[identifier] else { return }
                self.failuresByHandle[handle] = failure
                self.onItemFailedToPlayToEnd?(handle, failure.message)
            }
        }
    }

    private func observeStatus(of item: AVPlayerItem, handle: UUID) -> NSKeyValueObservation {
        item.observe(\.status, options: [.initial, .new]) { [weak self] observed, _ in
            guard observed.status == .failed else { return }
            let failure = Failure(observed.error)
            Task { @MainActor [weak self] in
                // 通知を待つ間に取り除かれた曲の失敗は、もう誰の関心事でもない。
                guard let self, itemsByHandle[handle] != nil else { return }
                failuresByHandle[handle] = failure
                onItemFailed?(handle, failure.message)
            }
        }
    }
}
