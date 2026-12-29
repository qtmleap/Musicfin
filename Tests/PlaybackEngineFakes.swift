import Foundation

// MARK: - 偽物

/// 実機と同じく、キューを空にしても再生レートは残り、残ったまま曲を積むと鳴り始める。
final class FakePlaybackQueueDriver: PlaybackQueueDriver {
    var onCurrentItemChange: ((UUID?) -> Void)?
    var onItemDidPlayToEnd: ((UUID) -> Void)?
    var onItemFailed: ((UUID, String) -> Void)?
    var onItemFailedToPlayToEnd: ((UUID, String) -> Void)?
    var onTimeUpdate: ((UUID, TimeInterval) -> Void)?
    var onTimeControlStateChange: ((PlaybackTimeControlState) -> Void)?

    var items: [(handle: UUID, id: String)] = []
    var tracked: Set<UUID> = []
    var statuses: [UUID: PlaybackItemStatus] = [:]
    var rate = 0.0
    var endAction = PlaybackEndAction.advance
    var failsNextInsert = false
    var holdsSeeks = false
    /// この回数だけ、位置を動かさずにシークを中断する。
    var interruptedSeeks = 0
    var position: TimeInterval = 0
    var calls: [String] = []
    private var seeks: [@MainActor (Bool) -> Void] = []

    var ids: [String] { items.map(\.id) }
    var currentItemHandle: UUID? { items.first.map(\.handle).flatMap { tracked.contains($0) ? $0 : nil } }
    var currentItemDuration: TimeInterval? { nil }
    var currentItemTime: TimeInterval? { items.isEmpty ? nil : position }
    var timeControlState: PlaybackTimeControlState { rate == 0 ? .paused : items.isEmpty ? .waiting : .playing }

    func itemStatus(for handle: UUID) -> PlaybackItemStatus? {
        statuses[handle] ?? (tracked.contains(handle) ? .readyToPlay : nil)
    }

    func setActionAtItemEnd(_ action: PlaybackEndAction) { endAction = action }

    func insert(url: URL, after previousHandle: UUID?) -> UUID? {
        defer { failsNextInsert = false }
        let previous = items.firstIndex { $0.handle == previousHandle }
        guard !failsNextInsert, previousHandle == nil || previous != nil else { return nil }
        let handle = UUID()
        tracked.insert(handle)
        items.insert((handle, url.lastPathComponent), at: previous.map { $0 + 1 } ?? items.count)
        if items.count == 1 { notifyCurrentItem() }
        return handle
    }

    func remove(handle: UUID) {
        tracked.remove(handle)
        let wasCurrent = items.first?.handle == handle
        items.removeAll { $0.handle == handle }
        if wasCurrent { notifyCurrentItem() }
    }

    func retire(handle: UUID) { tracked.remove(handle) }

    func removeAllItems(keeping handle: UUID?) {
        calls.append("removeAll")
        let kept = handle.flatMap { tracked.contains($0) ? ($0, statuses[$0]) : nil }
        clearSilently()
        if let kept {
            tracked = [kept.0]
            statuses[kept.0] = kept.1
        }
        notifyCurrentItem()
    }

    func play() {
        calls.append("play")
        rate = 1
        onTimeControlStateChange?(timeControlState)
    }

    func pause() {
        calls.append("pause")
        systemPause()
    }

    func seek(to time: TimeInterval, completion: @escaping @MainActor (Bool) -> Void) {
        calls.append("seek \(Int(time))")
        seeks.append(completion)
        guard !holdsSeeks else { return }
        if interruptedSeeks > 0 {
            interruptedSeeks -= 1
            completeSeek(finished: false)
        } else {
            position = time
            completeSeek()
        }
    }

    // 以下はテストから起こす出来事。

    func completeSeek(finished: Bool = true) { seeks.removeFirst()(finished) }
    func systemPause() {
        rate = 0
        onTimeControlStateChange?(.paused)
    }
    func end() { if let handle = currentItemHandle { onItemDidPlayToEnd?(handle) } }
    /// 実物と同じく、追跡をやめた曲の失敗は届けない。
    func failToPlayToEnd(_ handle: UUID) {
        guard tracked.contains(handle) else { return }
        statuses[handle] = .failed("offline")
        onItemFailedToPlayToEnd?(handle, "offline")
    }
    func tick(_ seconds: TimeInterval) {
        position = seconds
        if let handle = currentItemHandle { onTimeUpdate?(handle, seconds) }
    }
    func advance(notifies: Bool = true) {
        if !items.isEmpty { items.removeFirst() }
        position = 0
        if notifies { notifyCurrentItem() }
    }
    func clearSilently() {
        items = []
        tracked = []
        statuses = [:]
    }
    private func notifyCurrentItem() {
        onCurrentItemChange?(currentItemHandle)
        onTimeControlStateChange?(timeControlState)
    }
}

final class FakeClock {
    private(set) var now = ContinuousClock.now

    func advance(by duration: Duration) { now += duration }
}

final class FakeAudioSession: PlaybackAudioSession {
    var onInterruptionBegan: (() -> Void)?
    var onInterruptionEnded: ((_ shouldResume: Bool) -> Void)?
    var onRouteUnavailable: (() -> Void)?
    var activations = 0
    var failure: (any Error)?
    /// iOS 27 のように、有効化の完了を後から届ける。
    var holdsActivation = false
    private var completions: [@MainActor ((any Error)?) -> Void] = []

    func activate(completion: @escaping @MainActor ((any Error)?) -> Void) {
        activations += 1
        if holdsActivation { completions.append(completion) } else { completion(failure) }
    }

    /// 要求した順に 1 件だけ完了させる。
    func completeActivation(_ error: (any Error)? = nil) { completions.removeFirst()(error) }
}

final class FakeNetworkPathMonitor: NetworkPathMonitoring {
    var onCellularChange: ((Bool) -> Void)?
    var onExpensiveChange: ((Bool) -> Void)?
    private(set) var started = false

    func start() { started = true }
    func setCellular(_ isCellular: Bool) { onCellularChange?(isCellular) }
    func setExpensive(_ isExpensive: Bool) { onExpensiveChange?(isExpensive) }
}
