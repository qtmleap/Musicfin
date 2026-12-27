import AVFoundation
import Foundation

/// 実物の `AVQueuePlayer` で、通知・ハンドル・後始末の約束が守られることを確かめる。
@main
struct AVQueuePlayerDriverTests {
    static func main() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "musicfin-driver-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        explainsFailures()
        // 再生の完了を待つ時間が大半なので、独立した再生器ごとに同時に進める。
        async let gapless: Void = advancesThroughQueue(in: directory)
        async let insertion: Void = rejectsUnknownPredecessor(in: directory)
        async let seeking: Void = seeksBackWithoutAdvancing(in: directory)
        async let missing: Void = stopsAfterFailure(
            of: directory.appending(path: "missing.wav"), named: "missing file", in: directory)
        async let corrupt: Void = stopsAfterFailure(
            of: makeCorruptFile(in: directory), named: "corrupt file", in: directory)
        async let late: Void = deliversLateFailure(in: directory)
        _ = try await (gapless, insertion, seeking, missing, corrupt, late)
        print("AVQueuePlayerDriver: advance, late failure, release, insertion guard, seeking and cleanup passed")
    }

    /// AVFoundation の説明をそのまま出すと「Operation Stopped」のように対処が分からない。
    private static func explainsFailures() {
        func wrapped(_ underlying: any Error, code: AVError.Code = .unknown) -> NSError {
            NSError(domain: AVFoundationErrorDomain, code: code.rawValue, userInfo: [NSUnderlyingErrorKey: underlying])
        }
        let stopped = NSError(
            domain: AVFoundationErrorDomain, code: AVError.Code.operationNotSupportedForAsset.rawValue,
            userInfo: [NSLocalizedDescriptionKey: "Operation Stopped"])
        let cases: [(name: String, error: (any Error)?, expected: String)] = [
            ("stopped", stopped, "再生を続けられませんでした"), ("missing error", nil, "再生を続けられませんでした"),
            ("offline", wrapped(URLError(.networkConnectionLost)), "通信が途切れた"),
            ("deleted", wrapped(URLError(.fileDoesNotExist)), "サーバーから曲を読み込めませんでした"),
            ("format", AVError(.fileFormatNotRecognized), "この曲の形式を再生できませんでした"),
            ("nested format", wrapped(AVError(.decoderNotFound)), "この曲の形式を再生できませんでした"),
        ]
        for (name, error, expected) in cases {
            let text = PlaybackFailureMessage.text(for: error)
            expect(text.hasPrefix(expected), "\(name): \(text)")
        }
    }

    private static func advancesThroughQueue(in directory: URL) async throws {
        let driver = AVQueuePlayerDriver(isMuted: true)
        var ended: [UUID] = []
        var changes: [UUID?] = []
        driver.onItemDidPlayToEnd = { ended.append($0) }
        driver.onCurrentItemChange = { changes.append($0) }

        let first = driver.insert(url: try makeSilentWAV(in: directory), after: nil)
        guard let first else { fail("the first item must be inserted") }
        let second = driver.insert(url: try makeSilentWAV(in: directory), after: first)
        guard let second else { fail("the lookahead item must be inserted") }
        expect(driver.currentItemHandle == first, "the first item must be current immediately after insertion")
        expect(driver.trackedItemCount == 2, "both queued items must be tracked")

        driver.play()
        await wait("the queue must advance to the second item") {
            ended.contains(first) && changes.contains(second)
        }
        driver.retire(handle: first)
        expect(driver.trackedItemCount == 1, "retiring a finished item must release it")
        expect(driver.itemStatus(for: first) == nil, "a retired item must no longer report a status")

        await wait("the queue must become empty after the last item") {
            ended.contains(second) && driver.currentItemHandle == nil
        }
        expect(ended == [first, second], "each item must end exactly once and in order")
        driver.pause()
        driver.removeAllItems()
        expect(driver.trackedItemCount == 0, "clearing the queue must release every item")
    }

    private static func rejectsUnknownPredecessor(in directory: URL) async throws {
        let driver = AVQueuePlayerDriver(isMuted: true)
        let url = try makeSilentWAV(in: directory)
        expect(driver.insert(url: url, after: UUID()) == nil, "an unknown predecessor must be rejected")
        expect(driver.trackedItemCount == 0, "a rejected item must not be tracked")
        expect(driver.currentItemHandle == nil, "a rejected item must not fall back to the front of the queue")

        guard let removed = driver.insert(url: url, after: nil) else { fail("insertion into an empty queue failed") }
        driver.remove(handle: removed)
        expect(driver.insert(url: url, after: removed) == nil, "a removed predecessor must be rejected")
        expect(driver.trackedItemCount == 0, "removal and rejection must leave nothing tracked")
    }

    private static func seeksBackWithoutAdvancing(in directory: URL) async throws {
        let driver = AVQueuePlayerDriver(isMuted: true)
        var endCount = 0
        driver.onItemDidPlayToEnd = { _ in endCount += 1 }
        driver.setActionAtItemEnd(.none)
        guard let handle = driver.insert(url: try makeSilentWAV(in: directory), after: nil) else {
            fail("the repeated item must be inserted")
        }

        // 装填直後の頭出しは、準備が整う前のシークになる。ここで落ちたり完了が失われたりしてはならない。
        var initialSeekCompleted = false
        driver.seek(to: 0.05) { _ in
            MainActor.assertIsolated()
            initialSeekCompleted = true
        }
        await wait("a seek issued before the item is ready must complete") { initialSeekCompleted }

        driver.play()
        await wait("the item must reach its end") { endCount == 1 }
        expect(driver.currentItemHandle == handle, "the item must stay loaded when the end action is none")

        driver.pause()
        var finished: Bool?
        driver.seek(to: 0) { result in
            MainActor.assertIsolated()
            finished = result
        }
        expect(finished == nil, "the completion must not reenter the caller")
        await wait("the rewind must complete") { finished == true }
        driver.play()
        await wait("the rewound item must play to its end again") { endCount == 2 }
        driver.pause()
        driver.removeAllItems()
    }

    /// 実物の再生器で通信の途切れを起こすのは難しいので、送り終えた曲に対する失敗の通知だけを代わりに送る。
    private static func deliversLateFailure(in directory: URL) async throws {
        let driver = AVQueuePlayerDriver(isMuted: true)
        let url = try makeSilentWAV(in: directory)
        let finished = FinishedItem()
        let token = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main
        ) { notification in
            // 通知は .main で届く。同時に進む他のテストの再生器の曲は URL で除く。
            guard let item = notification.object as? AVPlayerItem else { return }
            MainActor.assumeIsolated {
                if (item.asset as? AVURLAsset)?.url == url { finished.item = item }
            }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        var failures: [UUID] = []
        driver.onItemFailedToPlayToEnd = { handle, _ in failures.append(handle) }

        guard let first = driver.insert(url: url, after: nil) else { fail("the first item must be inserted") }
        let second = driver.insert(url: try makeSilentWAV(in: directory), after: first)
        driver.play()
        await wait("the queue must leave the first item") {
            finished.item != nil && driver.currentItemHandle != first && second != nil
        }
        expect(driver.itemStatus(for: first) == .readyToPlay, "a departed item must still look healthy")

        func postFailure() {
            NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: finished.item)
        }
        postFailure()
        await wait("a departed item must still report its failure") { failures == [first] }
        driver.removeAllItems(keeping: first)
        expect(driver.trackedItemCount == 1, "only the kept item must survive clearing the queue")
        postFailure()
        await wait("a kept item must still report its failure") { failures == [first, first] }
        driver.retire(handle: first)
        expect(driver.trackedItemCount == 0 && driver.itemStatus(for: first) == nil, "retiring must release the item")
        postFailure()
        try await Task.sleep(for: .milliseconds(50))
        expect(failures == [first, first], "a retired item must no longer report failures")
        driver.pause()
    }

    private static func stopsAfterFailure(of url: URL, named name: String, in directory: URL) async throws {
        let released = try await playsBrokenItem(at: url, named: name, in: directory)
        await wait("\(name): the driver must be released with its observers") { released.driver == nil }
    }

    private static func playsBrokenItem(
        at url: URL, named name: String, in directory: URL
    ) async throws -> WeakDriver {
        let driver = AVQueuePlayerDriver(isMuted: true)
        var failures: [UUID] = []
        var endCount = 0
        driver.onItemFailed = { [weak driver] handle, message in
            expect(message.contains("ませんでした"), "\(name): a failure must be explained: \(message)")
            expect(driver?.itemStatus(for: handle) == .failed(message), "\(name): the status must match the failure")
            failures.append(handle)
        }
        driver.onItemDidPlayToEnd = { _ in endCount += 1 }

        guard let broken = driver.insert(url: url, after: nil) else { fail("\(name): insertion must succeed") }
        let next = driver.insert(url: try makeSilentWAV(in: directory), after: broken)
        expect(next != nil, "\(name): the following item must be inserted")
        driver.play()
        await wait("\(name): the failure must be reported") { failures.contains(broken) }

        driver.pause()
        driver.removeAllItems()
        let endedBeforeCleanup = endCount
        expect(driver.trackedItemCount == 0, "\(name): cleanup must release every item")
        // 次曲は 0.15 秒で終わるので、鳴り続けていればこの間に曲末が届く。
        try await Task.sleep(for: .milliseconds(400))
        expect(endCount == endedBeforeCleanup, "\(name): the next item must not keep playing after cleanup")
        expect(driver.timeControlState == .paused, "\(name): the player must stay paused after cleanup")
        expect(driver.currentItemHandle == nil, "\(name): nothing must remain current after cleanup")
        return WeakDriver(driver: driver)
    }

    // MARK: - 素材

    private static func makeSilentWAV(in directory: URL) throws -> URL {
        let sampleRate = 44_100
        let byteCount = Int(Double(sampleRate) * 0.15) * 2
        var data = Data("RIFF".utf8)
        data.append(littleEndian: UInt32(36 + byteCount))
        data.append(Data("WAVEfmt ".utf8))
        data.append(littleEndian: UInt32(16))
        data.append(littleEndian: UInt16(1))
        data.append(littleEndian: UInt16(1))
        data.append(littleEndian: UInt32(sampleRate))
        data.append(littleEndian: UInt32(sampleRate * 2))
        data.append(littleEndian: UInt16(2))
        data.append(littleEndian: UInt16(16))
        data.append(Data("data".utf8))
        data.append(littleEndian: UInt32(byteCount))
        data.append(Data(count: byteCount))
        let url = directory.appending(path: "\(UUID().uuidString).wav")
        try data.write(to: url)
        return url
    }

    private static func makeCorruptFile(in directory: URL) throws -> URL {
        let url = directory.appending(path: "corrupt.wav")
        try Data("this is not audio".utf8).write(to: url)
        return url
    }

    // MARK: - 検証

    /// 実再生の所要時間は機械の負荷で揺れるため、固定時間ではなく条件の成立を待つ。
    private static func wait(_ message: String, until condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            guard ContinuousClock.now < deadline else { fail(message) }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else { fail(message) }
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("AVQueuePlayerDriver failed: \(message)\n".utf8))
        exit(1)
    }
}

private final class FinishedItem {
    var item: AVPlayerItem?
}

private struct WeakDriver {
    weak var driver: AVQueuePlayerDriver?
}

extension Data {
    fileprivate mutating func append(littleEndian value: some FixedWidthInteger) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
