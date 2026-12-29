import AVFoundation
import Foundation

/// 保存する前に、受け取ったファイルが最後まで鳴らせるかを確かめる境界。
nonisolated protocol AudioDurationProbing: Sendable {
    /// 音声として末尾付近まで復号できた実尺（秒）を返す。復号できなければ nil。
    func verifyAudio(at fileURL: URL, fileExtension: String, expectedDuration: TimeInterval?) async throws
        -> TimeInterval?
}

/// 変換しながらの配信は、サーバーが途中で止まっても成功の応答のまま終わる。長さを比べないと切れた曲を見逃す。
nonisolated enum AudioDurationValidator {
    /// 変換の前後や、メタデータの丸めで生じる差。
    static func tolerance(for expectedDuration: TimeInterval) -> TimeInterval {
        guard expectedDuration.isFinite, expectedDuration > 0 else { return 0 }
        if expectedDuration < 10 { return expectedDuration * 0.20 }
        return min(max(expectedDuration * 0.05, 2.0), 15.0)
    }

    static func isAcceptable(actual: TimeInterval?, expected: TimeInterval?) -> Bool {
        // メタデータの尺が無い曲でも、音声サンプルを最後まで復号できることを必須にする。
        guard let actual, actual.isFinite, actual > 0 else { return false }
        guard let expected, expected.isFinite, expected > 0 else { return true }
        return actual >= expected - tolerance(for: expected)
    }
}

/// 入れ物に書かれた長さは、中身が途中で切れていても元のまま残る。末尾を実際に復号して確かめる。
nonisolated struct AVAssetAudioDurationProbe: AudioDurationProbing {
    private static let tailWindow: TimeInterval = 2

    private let reserveLink: (@Sendable (_ fileExtension: String) -> URL)?
    private let releaseLink: (@Sendable (URL) -> Void)?

    /// - Parameters:
    ///   - reserveLink: 調べる間だけ使う名前を予約する。一時ファイルの消去に巻き込まれない場所を渡す。
    ///   - releaseLink: 予約した名前を消して返す。
    init(
        reserveLink: (@Sendable (_ fileExtension: String) -> URL)? = nil,
        releaseLink: (@Sendable (URL) -> Void)? = nil
    ) {
        self.reserveLink = reserveLink
        self.releaseLink = releaseLink
    }

    /// 復号は同期的に進むので、呼び出し元のアクターを止めない。
    @concurrent
    func verifyAudio(
        at fileURL: URL, fileExtension: String, expectedDuration: TimeInterval?
    ) async throws -> TimeInterval? {
        // AVFoundation は拡張子で中身を見分ける。受信用の名前のままでは正しいファイルも開けないので、別名を付ける。
        let link =
            reserveLink?(fileExtension)
            ?? fileURL.deletingLastPathComponent().appending(
                path: "probe-\(UUID().uuidString).\(fileExtension)", directoryHint: .notDirectory)
        defer {
            if let releaseLink { releaseLink(link) } else { try? FileManager.default.removeItem(at: link) }
        }
        try FileManager.default.linkItem(at: fileURL, to: link)
        do {
            return try await Self.decodedDuration(of: link, expectedDuration: expectedDuration)
        } catch {
            // 取り消しを「壊れている」と取り違えない。
            try Task.checkCancellation()
            return nil
        }
    }

    private static func decodedDuration(of file: URL, expectedDuration: TimeInterval?) async throws -> TimeInterval? {
        let asset = AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return nil }
        let declared = try await asset.load(.duration).seconds
        guard declared.isFinite, declared > 0 else { return nil }
        let expected = expectedDuration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        if let expected, declared < expected - AudioDurationValidator.tolerance(for: expected) { return declared }

        // 全体を復号すると長い曲で電池と時間を使う。切れていれば必ず欠ける末尾だけを読む。
        let end = expected.map { min(declared, $0) } ?? declared
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: max(0, end - tailWindow), preferredTimescale: 90_000),
            end: CMTime(seconds: end, preferredTimescale: 90_000))
        guard reader.startReading() else { return nil }
        var decodedSamples = 0
        var decodedEnd = 0.0
        while let buffer = output.copyNextSampleBuffer() {
            if Task.isCancelled {
                reader.cancelReading()
                throw CancellationError()
            }
            decodedSamples += buffer.numSamples
            let bufferEnd = (buffer.presentationTimeStamp + buffer.duration).seconds
            if bufferEnd.isFinite { decodedEnd = max(decodedEnd, bufferEnd) }
        }
        guard reader.status == .completed, decodedSamples > 0 else { return nil }
        return decodedEnd > 0 ? decodedEnd : declared
    }
}
