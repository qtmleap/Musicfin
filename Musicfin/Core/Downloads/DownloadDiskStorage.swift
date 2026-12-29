import Foundation
import Synchronization
import os

/// 保存の材料。曲だけ先に見せると、歌詞や画像の無いまま圏外になることがあるので、揃えてから一度に渡す。
nonisolated struct DownloadPayload: Sendable {
    var item: MediaItem
    var quality: DownloadQuality
    var audioFile: URL
    var transfer: DownloadTransferResult
    var artwork: Data?
    /// 空は「歌詞が無いと確かめた」、nil は「確かめられなかった」。
    var lyrics: [LyricLine]?
    /// まだ書けていないアルバムなどの控え。曲と同時に書き、曲だけが残ってアルバムを失うのを防ぐ。
    var containersToPersist: [VersionedContainer] = []
}

/// ダウンロードしたファイルと一覧の読み書き。一覧はこのアクターだけが書き、ファイルとのずれを 1 か所で防ぐ。
actor DownloadDiskStorage {
    static let shared = DownloadDiskStorage(
        baseDirectory: URL.applicationSupportDirectory.appending(path: "Musicfin", directoryHint: .isDirectory))

    private static let logger = Logger(subsystem: "jp.qleap.musicfin", category: "DownloadStorage")

    private let baseDirectory: URL
    private let temporaryDirectory: URL
    /// 受信中のファイル。画面からの一時ファイルの消去で、書いている途中のものまで消さない。
    private nonisolated let reserved = Mutex<Set<String>>([])
    var current: (session: DownloadStorageSession, catalog: DownloadCatalog)?
    /// 控えごとに最後に書いた（または消した）順番。遅れて届いた古い控えで、新しい中身や削除を覆さない。
    private var containerVersions: [String: Int] = [:]

    /// - Parameters:
    ///   - baseDirectory: この下に `Accounts/<アカウント>/downloads` を作る。
    ///   - temporaryDirectory: 受信中のファイルの置き場所。中身はいつ消えてもよい。
    init(
        baseDirectory: URL,
        temporaryDirectory: URL = URL.cachesDirectory.appending(
            path: "MusicfinDownloadTemp", directoryHint: .isDirectory)
    ) {
        self.baseDirectory = baseDirectory
        self.temporaryDirectory = temporaryDirectory
    }

    // MARK: - 場所

    nonisolated func directory(for account: DownloadAccountKey) -> URL {
        baseDirectory.appending(path: "Accounts/\(account.directoryName)/downloads", directoryHint: .isDirectory)
    }

    nonisolated func artworkFile(itemID: String, account: DownloadAccountKey) -> URL {
        directory(for: account).appending(path: "artwork/\(Self.stem(itemID)).img", directoryHint: .notDirectory)
    }

    private nonisolated func lyricsFile(trackID: String, account: DownloadAccountKey) -> URL {
        directory(for: account).appending(path: "lyrics/\(Self.stem(trackID)).json", directoryHint: .notDirectory)
    }

    private nonisolated func catalogFile(for account: DownloadAccountKey) -> URL {
        directory(for: account).appending(path: "catalog.json", directoryHint: .notDirectory)
    }

    /// ID はサーバーから届く。区切りや `..` を含むものをそのまま使うと、別の場所を書き換えてしまう。
    nonisolated static func stem(_ id: String) -> String {
        let isSafe =
            !id.isEmpty && id.count <= 64
            && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        return isSafe ? id : DownloadAccountKey.digest(id)
    }

    // MARK: - 一覧

    /// 一覧を読み、実際のファイルと突き合わせてから使い始める。以前の札での書き込みは、これ以降受け付けない。
    ///
    /// 読めないだけのときは投げる。空とみなすと、次の保存で残っている一覧を上書きしてしまう。
    func open(_ account: DownloadAccountKey) throws -> OpenedDownloadStorage {
        (current, containerVersions) = (nil, [:])
        try prepareDirectories(for: account)
        removeTemporaryFiles()
        let stored = try readCatalog(for: account)
        var catalog = stored
        catalog.tracks = stored.tracks.filter {
            FileManager.default.fileExists(
                atPath: directory(for: account).appending(path: $0.value.relativeAudioPath).path)
        }
        catalog.pendingJobs = stored.pendingJobs.filter { catalog.tracks[$0.id] == nil }
        // 1 曲も残っていないアルバムは、開いても空なので一覧に出さない。これから届く曲があるなら残す。
        let pendingIDs = Set(catalog.pendingJobs.map(\.id))
        catalog.containers = stored.containers.filter { container in
            container.value.trackIDs.contains { catalog.tracks[$0] != nil || pendingIDs.contains($0) }
        }
        if catalog != stored { try writeCatalog(catalog, for: account) }
        let session = DownloadStorageSession(account: account, id: UUID())
        current = (session, catalog)
        if canTrustReferences(in: catalog, for: account) { removeUnreferencedFiles() }
        return OpenedDownloadStorage(
            session: session, catalog: catalog,
            hasUnreadableCatalog: unreadableCatalogs(for: account)?.isEmpty == false,
            orphanedBytes: orphanedByteCount(for: account))
    }

    func catalog(for session: DownloadStorageSession) -> DownloadCatalog? {
        current?.session == session ? current?.catalog : nil
    }

    /// 終わっていない曲の控えを入れ替える。行き違いで保存を終えた曲は、もう一度受け取らせない。
    func savePendingJobs(_ jobs: [PendingDownloadJob], session: DownloadStorageSession) throws {
        var catalog = try catalogForWriting(session)
        catalog.pendingJobs = jobs.filter { catalog.tracks[$0.id] == nil }
        try save(catalog, session: session)
    }

    /// 音声を所定の場所へ移し、一覧に載せて初めて保存済みになる。途中で失敗したら何も残さない。
    func commit(_ payload: DownloadPayload, session: DownloadStorageSession) throws -> DownloadedTrack {
        var catalog = try catalogForWriting(session)
        let account = session.account
        let id = payload.item.id
        let path = "audio/\(Self.stem(id)).\(payload.transfer.fileExtension)"
        let destination = directory(for: account).appending(path: path, directoryHint: .notDirectory)
        try prepareDirectories(for: account)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: payload.audioFile, to: destination)
        do {
            try destination.excludeFromBackup()
            let artworkID = payload.item.artworkSource?.itemID
            if let artwork = payload.artwork, let artworkID {
                try artwork.write(to: artworkFile(itemID: artworkID, account: account), options: .atomic)
            }
            if let lyrics = payload.lyrics {
                try JSONEncoder().encode(lyrics).write(to: lyricsFile(trackID: id, account: account), options: .atomic)
            }
            var item = payload.item
            // 曲そのものの控えなので、たまたま選んだプレイリストの中の位置は残さない。
            item.playlistItemId = nil
            let track = DownloadedTrack(
                item: item, relativeAudioPath: path, artworkItemID: artworkID,
                hasLyrics: payload.lyrics?.isEmpty == false, quality: payload.quality,
                fileSizeBytes: payload.transfer.byteCount, downloadedAt: Date())
            catalog.tracks[id] = track
            catalog.pendingJobs.removeAll { $0.id == id }
            var versions = containerVersions
            for entry in payload.containersToPersist where entry.version >= versions[entry.container.id] ?? 0 {
                catalog.containers[entry.container.id] = entry.container
                versions[entry.container.id] = entry.version
            }
            try save(catalog, session: session)
            containerVersions = versions
            return track
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    /// - Parameter version: 控えごとに増える番号。既に書いたものより古ければ何もしない。
    func saveContainer(_ container: DownloadedContainer, version: Int, session: DownloadStorageSession) throws {
        var catalog = try catalogForWriting(session)
        guard version >= containerVersions[container.id] ?? 0 else { return }
        catalog.containers[container.id] = container
        try save(catalog, session: session)
        containerVersions[container.id] = version
    }

    func saveContainer(_ container: DownloadedContainer, session: DownloadStorageSession) throws {
        try saveContainer(container, version: (containerVersions[container.id] ?? 0) + 1, session: session)
    }

    /// 一覧から先に外す。ファイルを先に消して途中で終了すると、再生できない曲が一覧に残る。
    /// - Parameter removalVersions: 消した時点の番号。これより古い控えが後から届いても復活させない。
    func remove(
        trackIDs: Set<String>, containerIDs: Set<String>, containerVersions removalVersions: [String: Int] = [:],
        session: DownloadStorageSession
    ) throws {
        let previous = try catalogForWriting(session)
        var catalog = previous
        for id in trackIDs { catalog.tracks[id] = nil }
        catalog.pendingJobs.removeAll { trackIDs.contains($0.id) }
        for id in containerIDs { catalog.containers[id] = nil }
        try save(catalog, session: session)
        for id in containerIDs {
            let written = containerVersions[id] ?? 0
            containerVersions[id] = max(written, removalVersions[id] ?? written + 1)
        }
        // 参照の無いファイルを残しているときも、頼まれた曲の分だけは消して容量を空ける。
        let isComplete = canTrustReferences(in: catalog, for: session.account)
        removeUnreferencedFiles(limitedTo: isComplete ? nil : Self.referencedFiles(in: previous))
    }

    /// 利用者がすべて消すと決めたときに呼ぶ。読めなかった一覧の曲も、次の削除で一緒に片付くようになる。
    func discardUnreadableCatalogs(session: DownloadStorageSession) {
        guard current?.session == session else { return }
        for file in unreadableCatalogs(for: session.account) ?? [] { try? FileManager.default.removeItem(at: file) }
    }

    /// アカウントの曲をすべて消す。開いていないアカウントにも使える。
    func erase(_ account: DownloadAccountKey) {
        do {
            try eraseChecked(account)
        } catch {
            Self.logger.error("Failed to erase downloads: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// 消し切れなかったら投げる。残っているのに消えたと見せると、利用者には空かない理由が分からない。
    func eraseChecked(_ account: DownloadAccountKey) throws {
        if current?.session.account == account { (current, containerVersions) = (nil, [:]) }
        let directory = directory(for: account)
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        // 大きなフォルダの削除は途中で終了しうる。先に一時領域へ移せば、残りは次の起動で片付く。
        let trash = temporaryDirectory.appending(path: "\(UUID().uuidString).trash", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: directory, to: trash)
        } catch {
            // 一時領域を使えなくても、その場で消せるなら消す。
            return try FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.removeItem(at: trash)
    }

    // MARK: - 画像と歌詞

    func hasArtwork(itemID: String, session: DownloadStorageSession) -> Bool {
        FileManager.default.fileExists(atPath: artworkFile(itemID: itemID, account: session.account).path)
    }

    /// アルバムやプレイリスト自身の画像。曲の画像と違って、音声の保存とは別に届く。
    func saveArtwork(_ data: Data, itemID: String, session: DownloadStorageSession) throws {
        _ = try catalogForWriting(session)
        try data.write(to: artworkFile(itemID: itemID, account: session.account), options: .atomic)
    }

    func lyrics(trackID: String, session: DownloadStorageSession) -> [LyricLine]? {
        guard let data = try? Data(contentsOf: lyricsFile(trackID: trackID, account: session.account)) else {
            return nil
        }
        return try? JSONDecoder().decode([LyricLine].self, from: data)
    }

    // MARK: - 一時ファイルと使用量

    nonisolated func reserveTemporaryFile(fileExtension: String = "part") -> URL {
        let name = "\(UUID().uuidString).\(fileExtension)"
        reserved.withLock { _ = $0.insert(name) }
        return temporaryDirectory.appending(path: name, directoryHint: .notDirectory)
    }

    nonisolated func releaseTemporaryFile(_ file: URL) {
        try? FileManager.default.removeItem(at: file)
        reserved.withLock { _ = $0.remove(file.lastPathComponent) }
    }

    /// 受信中のものを除いて消す。前回の終了で取り残された分も、起動時にここで片付く。
    func removeTemporaryFiles() {
        let files =
            (try? FileManager.default.contentsOfDirectory(at: temporaryDirectory, includingPropertiesForKeys: nil))
            ?? []
        for file in files where !reserved.withLock({ $0.contains(file.lastPathComponent) }) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    func temporaryByteCount() -> Int64 { Self.byteCount(of: temporaryDirectory) }

    /// 曲に添えた画像と歌詞も含む。消したときに実際に空く量を見せるため、一覧の合計ではなくファイルを数える。
    func byteCount(for account: DownloadAccountKey) -> Int64 { Self.byteCount(of: directory(for: account)) }

    static func byteCount(of directory: URL) -> Int64 {
        guard let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey])
        else {
            return 0
        }
        var total: Int64 = 0
        for case let file as URL in files {
            total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    // MARK: - 内部

    private func catalogForWriting(_ session: DownloadStorageSession) throws -> DownloadCatalog {
        // ログアウトや切り替えの後に届いた保存で、消したはずの曲を復活させない。
        guard let current, current.session == session else { throw CancellationError() }
        return current.catalog
    }

    private func save(_ catalog: DownloadCatalog, session: DownloadStorageSession) throws {
        try writeCatalog(catalog, for: session.account)
        current = (session, catalog)
    }

    private func writeCatalog(_ catalog: DownloadCatalog, for account: DownloadAccountKey) throws {
        try JSONEncoder().encode(catalog).write(to: catalogFile(for: account), options: .atomic)
    }

    private func readCatalog(for account: DownloadAccountKey) throws -> DownloadCatalog {
        let file = catalogFile(for: account)
        guard FileManager.default.fileExists(atPath: file.path) else { return DownloadCatalog() }
        let data = try Data(contentsOf: file)
        do {
            return try JSONDecoder().decode(DownloadCatalog.self, from: data)
        } catch {
            Self.logger.error(
                "Setting aside an unreadable download catalog: \(String(describing: error), privacy: .public)")
            // 投げ続けると以後ダウンロードが一切できなくなるので、空から始める。元の一覧は次の保存で上書きされないよう
            // 退けておく。退けられなければ投げる。印の無いまま始めると、残っている曲をすべて消してしまう。
            let name = "\(Self.unreadableCatalogPrefix)\(UUID().uuidString).json"
            try FileManager.default.moveItem(
                at: file, to: directory(for: account).appending(path: name, directoryHint: .notDirectory))
            return DownloadCatalog()
        }
    }

    static let unreadableCatalogPrefix = "catalog-unreadable-"

    private func prepareDirectories(for account: DownloadAccountKey) throws {
        let root = directory(for: account)
        for name in Self.mediaFolders {
            try FileManager.default.createDirectory(at: root.appending(path: name), withIntermediateDirectories: true)
        }
        try baseDirectory.excludeFromBackup()
        try root.excludeFromBackup()
    }
}
