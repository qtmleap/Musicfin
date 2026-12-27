import CryptoKit
import Foundation
import os

/// 再生中のキューの保存先。控えの型がエンジンに依存するので、再生器だけを組み立てるテストへ持ち込まないようここに置く。
nonisolated protocol PlaybackQueuePersisting: Sendable {
    func load(for account: PlaybackAccount) async -> PlaybackQueueSnapshot?
    func save(_ snapshot: PlaybackQueueSnapshot) async
    func clear(for account: PlaybackAccount) async
}

/// 再起動後に続きから聴けるよう保存する、キューと再生位置の控え。
nonisolated struct PlaybackQueueSnapshot: Codable, Sendable, Equatable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    var account: PlaybackAccount
    var entries: [PlaybackQueueEntry]
    var unshuffledEntries: [PlaybackQueueEntry]
    var currentIndex: Int
    var currentTime: TimeInterval
    var isShuffled: Bool
    var repeatMode: PlaybackEngine.RepeatMode
    var savedAt: Date
}

/// 曲の情報は 1 回だけ書き、元の並びは要素の ID で残す。数千曲のキューを繰り返し書いても量が倍にならない。
nonisolated extension PlaybackQueueSnapshot {
    private enum CodingKeys: String, CodingKey {
        case schemaVersion, account, entries, unshuffledEntryIDs, currentIndex, currentTime, isShuffled, repeatMode
        case savedAt
    }

    /// 1 曲の破損でキュー全体を失わないよう、読めない要素だけを落とす。
    private struct LossyEntry: Decodable {
        let entry: PlaybackQueueEntry?

        init(from decoder: any Decoder) throws { entry = try? PlaybackQueueEntry(from: decoder) }
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        account = try container.decode(PlaybackAccount.self, forKey: .account)
        isShuffled = (try? container.decode(Bool.self, forKey: .isShuffled)) ?? false
        repeatMode = (try? container.decode(PlaybackEngine.RepeatMode.self, forKey: .repeatMode)) ?? .off
        savedAt = (try? container.decode(Date.self, forKey: .savedAt)) ?? .distantPast

        let stored = try container.decode([LossyEntry].self, forKey: .entries).map(\.entry)
        let decoded = stored.compactMap(\.self)
        let index = (try? container.decode(Int.self, forKey: .currentIndex)) ?? 0
        let time = (try? container.decode(TimeInterval.self, forKey: .currentTime)) ?? 0
        let isCurrentReadable = stored.indices.contains(index) && stored[index] != nil
        // 落とした要素の分だけ位置を詰める。今の曲が読めなければ、別の曲の途中から始めないよう先頭へ戻す。
        let shifted = stored.prefix(max(index, 0)).count { $0 != nil }
        entries = decoded
        currentIndex = min(shifted, max(decoded.count - 1, 0))
        currentTime = isCurrentReadable && time.isFinite ? max(time, 0) : 0

        // 片方の並びにしかない曲があると、シャッフルの切り替えで曲が消えたり増えたりする。
        var remaining = Dictionary(decoded.map { ($0.entryID, $0) }, uniquingKeysWith: { first, _ in first })
        let order = (try? container.decode([UUID].self, forKey: .unshuffledEntryIDs)) ?? []
        let ordered = order.compactMap { remaining.removeValue(forKey: $0) }
        unshuffledEntries = ordered + decoded.filter { remaining.removeValue(forKey: $0.entryID) != nil }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(account, forKey: .account)
        try container.encode(entries, forKey: .entries)
        try container.encode(unshuffledEntries.map(\.entryID), forKey: .unshuffledEntryIDs)
        try container.encode(currentIndex, forKey: .currentIndex)
        try container.encode(currentTime, forKey: .currentTime)
        try container.encode(isShuffled, forKey: .isShuffled)
        try container.encode(repeatMode, forKey: .repeatMode)
        try container.encode(savedAt, forKey: .savedAt)
    }
}

/// キューの控えをアカウントごとに 1 ファイルで持つ。読み書きと JSON の変換をメインスレッドの外で行う。
///
/// 失敗しても再生は続けられるので、呼び出し元へは投げずに記録だけを残す。
actor FilePlaybackQueueStore: PlaybackQueuePersisting {
    static let shared = FilePlaybackQueueStore(
        baseDirectory: URL.applicationSupportDirectory.appending(path: "Musicfin", directoryHint: .isDirectory))

    private static let logger = Logger(subsystem: "jp.qleap.musicfin", category: "PlaybackQueueStore")
    private let baseDirectory: URL

    /// `baseDirectory` の下に `Accounts/<アカウント>/playback-state.json` を作る。
    init(baseDirectory: URL) {
        self.baseDirectory = baseDirectory
    }

    func load(for account: PlaybackAccount) async -> PlaybackQueueSnapshot? {
        let url = fileURL(for: account)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            let snapshot = try JSONDecoder().decode(PlaybackQueueSnapshot.self, from: Data(contentsOf: url))
            // 新しい版が書いた控えは意味が違いうるので使わない。版を戻しただけかもしれないので消しもしない。
            guard snapshot.schemaVersion == PlaybackQueueSnapshot.currentSchemaVersion,
                snapshot.account == account, !snapshot.entries.isEmpty
            else { return nil }
            return snapshot
        } catch {
            // 端末のロック中など一時的に読めないだけのこともあるので消さない。壊れていれば次の保存で置き換わる。
            Self.logger.error("Failed to load playback state: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    func save(_ snapshot: PlaybackQueueSnapshot) async {
        let url = fileURL(for: snapshot.account)
        do {
            let data = try JSONEncoder().encode(snapshot)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try excludeFromBackup(baseDirectory)
            // 書き込みの途中で終了しても前の控えが残るよう、別名で書いてから置き換える。
            try data.write(to: url, options: .atomic)
        } catch {
            Self.logger.error("Failed to save playback state: \(error.localizedDescription, privacy: .public)")
        }
    }

    func clear(for account: PlaybackAccount) async {
        let url = fileURL(for: account)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            Self.logger.error("Failed to clear playback state: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// サーバーの URL や利用者の ID をファイル名に残さず、使えない文字も避ける。
    private func fileURL(for account: PlaybackAccount) -> URL {
        let identity = Data("\(account.serverURL.absoluteString)|\(account.userID)".utf8)
        let name = SHA256.hash(data: identity).map { String(format: "%02x", $0) }.joined().prefix(32)
        return
            baseDirectory
            .appending(path: "Accounts/\(name)", directoryHint: .isDirectory)
            .appending(path: "playback-state.json", directoryHint: .notDirectory)
    }

    /// 作り直せる状態なので、利用者の iCloud の容量を使わない。
    private func excludeFromBackup(_ directory: URL) throws {
        var directory = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
    }
}
