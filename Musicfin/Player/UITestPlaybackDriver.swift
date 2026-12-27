#if DEBUG
import AVFoundation
import Foundation

/// ヘッドレス VM の Simulator では実音声出力の引き込みが詰まり、再生位置が進まないことがある。
/// UI テストの隔離セッションでは、音声 URL の成否だけを確かめ、時計で進む再生器に差し替える。
@MainActor
final class UITestPlaybackDriver: PlaybackQueueDriver {
    private struct Entry {
        let handle: UUID
        let url: URL
        var status: PlaybackItemStatus = .unknown
        var task: URLSessionDataTask?
    }

    private enum LoadResult {
        case ready
        case failed(String)
    }

    var onCurrentItemChange: ((UUID?) -> Void)?
    var onItemDidPlayToEnd: ((UUID) -> Void)?
    var onItemFailed: ((UUID, String) -> Void)?
    var onItemFailedToPlayToEnd: ((UUID, String) -> Void)?
    var onTimeUpdate: ((UUID, TimeInterval) -> Void)?
    var onTimeControlStateChange: ((PlaybackTimeControlState) -> Void)?

    // 遅い CI VM で操作に数分かかっても再生中に意図せず曲送りされないよう、十分長い曲尺にしておく。
    private let duration: TimeInterval = 3600
    private let session: URLSession = .shared
    private var entries: [Entry] = []
    private var currentHandle: UUID?
    private var state: PlaybackTimeControlState = .paused
    private var actionAtItemEnd: PlaybackEndAction = .advance
    private var wantsPlayback = false
    private var baseTime: TimeInterval = 0
    private var startedAt: Date?
    private var timer: Timer?

    var currentItemHandle: UUID? { currentHandle }

    var currentItemDuration: TimeInterval? {
        currentHandle == nil ? nil : duration
    }

    var currentItemTime: TimeInterval? {
        guard currentHandle != nil else { return nil }
        return min(currentTime, duration)
    }

    var timeControlState: PlaybackTimeControlState { state }

    private var currentTime: TimeInterval {
        guard state == .playing, let startedAt else { return baseTime }
        return min(baseTime + Date().timeIntervalSince(startedAt), duration)
    }

    func itemStatus(for handle: UUID) -> PlaybackItemStatus? {
        entries.first { $0.handle == handle }?.status
    }

    func isTransientNetworkError(for handle: UUID) -> Bool { false }

    func setActionAtItemEnd(_ action: PlaybackEndAction) {
        actionAtItemEnd = action
    }

    @discardableResult
    func insert(url: URL, after previousHandle: UUID?) -> UUID? {
        let handle = UUID()
        let entry = Entry(handle: handle, url: url)
        if let previousHandle {
            guard let index = entries.firstIndex(where: { $0.handle == previousHandle }) else { return nil }
            entries.insert(entry, at: entries.index(after: index))
        } else {
            entries.insert(entry, at: 0)
            currentHandle = handle
            baseTime = 0
            startedAt = nil
            onCurrentItemChange?(handle)
        }
        startLoading(handle)
        return handle
    }

    func remove(handle: UUID) {
        guard let index = entries.firstIndex(where: { $0.handle == handle }) else { return }
        let wasCurrent = currentHandle == handle
        entries[index].task?.cancel()
        entries.remove(at: index)
        if wasCurrent {
            let previousState = state
            stopTimer()
            state = .paused
            baseTime = 0
            startedAt = nil
            let next = entries.first?.handle
            currentHandle = next
            onCurrentItemChange?(next)
            if previousState != .paused { onTimeControlStateChange?(.paused) }
            updateStateAfterCurrentChange()
        }
    }

    func retire(handle: UUID) {
        guard let index = entries.firstIndex(where: { $0.handle == handle }) else { return }
        entries[index].task?.cancel()
        entries.remove(at: index)
        if currentHandle == handle {
            currentHandle = entries.first?.handle
            onCurrentItemChange?(currentHandle)
        }
    }

    func removeAllItems(keeping handle: UUID?) {
        for entry in entries where entry.handle != handle {
            entry.task?.cancel()
        }
        entries = entries.filter { $0.handle == handle }
        let previousState = state
        stopTimer()
        state = .paused
        baseTime = 0
        startedAt = nil
        let next = entries.first?.handle
        if currentHandle != next {
            currentHandle = next
            onCurrentItemChange?(next)
        }
        if previousState != .paused { onTimeControlStateChange?(.paused) }
    }

    func play() {
        wantsPlayback = true
        guard let handle = currentHandle, let entry = entries.first(where: { $0.handle == handle }) else {
            setState(.paused)
            return
        }
        switch entry.status {
        case .readyToPlay:
            setState(.playing)
            startTimer()
        case .failed(let message):
            onItemFailed?(handle, message)
        case .unknown:
            setState(.waiting)
        }
    }

    func pause() {
        wantsPlayback = false
        stopTimer()
        setState(.paused)
    }

    func seek(to time: TimeInterval, completion: @escaping @MainActor (Bool) -> Void) {
        baseTime = min(max(time, 0), duration)
        startedAt = state == .playing ? Date() : nil
        completion(true)
    }

    // MARK: - 読み込み

    private func startLoading(_ handle: UUID) {
        guard let index = entries.firstIndex(where: { $0.handle == handle }) else { return }
        let url = entries[index].url
        // ファイルの応答は HTTP ではなく状態コードを持たないので、通信せずに実体の有無だけで決める。
        guard !url.isFileURL else {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            // 実物と同じく、積んだ後から結果が届くようにする。
            Task { [weak self] in
                self?.finishLoading(handle, result: size > 0 ? .ready : .failed("Missing local file"))
            }
            return
        }
        var request = URLRequest(url: url)
        request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        let task = session.dataTask(with: request) { [weak self] _, response, error in
            let result: LoadResult
            if let error {
                result = .failed(error.localizedDescription)
            } else if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                result = .ready
            } else {
                let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                result = .failed("HTTP \(status)")
            }
            Task { @MainActor [weak self] in
                self?.finishLoading(handle, result: result)
            }
        }
        entries[index].task = task
        task.resume()
    }

    private func finishLoading(_ handle: UUID, result: LoadResult) {
        guard let index = entries.firstIndex(where: { $0.handle == handle }) else { return }
        entries[index].task = nil
        switch result {
        case .ready:
            entries[index].status = .readyToPlay
            if handle == currentHandle, wantsPlayback {
                setState(.playing)
                startTimer()
            }
        case .failed(let message):
            entries[index].status = .failed(message)
            if handle == currentHandle {
                stopTimer()
                setState(.paused)
            }
            onItemFailed?(handle, message)
        }
    }

    private func updateStateAfterCurrentChange() {
        guard let handle = currentHandle, let entry = entries.first(where: { $0.handle == handle }) else {
            setState(.paused)
            return
        }
        if wantsPlayback {
            if case .readyToPlay = entry.status {
                setState(.playing)
                startTimer()
            } else {
                setState(.waiting)
            }
        } else {
            setState(.paused)
        }
    }

    private func setState(_ new: PlaybackTimeControlState) {
        guard state != new else {
            if new == .playing, startedAt == nil { startedAt = Date() }
            return
        }
        if state == .playing { baseTime = currentTime }
        if new == .playing {
            startedAt = Date()
        } else {
            startedAt = nil
        }
        state = new
        onTimeControlStateChange?(new)
    }

    // MARK: - 再生時計

    private func startTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard state == .playing, let handle = currentHandle else { return }
        let time = currentTime
        onTimeUpdate?(handle, time)
        guard time >= duration else { return }
        baseTime = duration
        startedAt = nil
        stopTimer()
        onItemDidPlayToEnd?(handle)
        if actionAtItemEnd == .advance, currentHandle == handle {
            remove(handle: handle)
        }
    }
}

/// 音を出さない再生器と組む、必ず成功するオーディオセッション。
/// ヘッドレス VM では実物の有効化が失敗したり完了しなかったりし、音と関係のない画面の検証まで止まる。
@MainActor
final class UITestAudioSessionBackend: AudioSessionBackend {
    func setCategory(
        _ category: AVAudioSession.Category, mode: AVAudioSession.Mode, policy: AVAudioSession.RouteSharingPolicy
    ) throws {}

    func activate(completion: @escaping @MainActor ((any Error)?) -> Void) { completion(nil) }
}
#endif
