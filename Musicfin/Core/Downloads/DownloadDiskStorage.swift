import Foundation
import Synchronization
import os

/// 開いたアカウントの保存先を指す札。消去や切り替えの後に届いた古い書き込みを見分けるために使う。
nonisolated struct DownloadStorageSession: Sendable, Equatable {
    let account: DownloadAccountKey
    let id: UUID
}

/// 保存の材料。曲だけ先に見せると、歌詞や画像の無いまま圏外になることがあるので、揃えてから一度に渡す。
nonisolated struct DownloadPayload: Sendable {
    var item: MediaItem
    var quality: DownloadQuality
    var audioFile: URL
    var transfer: DownloadTransferResult
    var artwork: Data?
    /// 空は「歌詞が無いと確かめた」、nil は「確かめられなかった」。
    var lyrics: [LyricLine]?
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
    private var current: (session: DownloadStorageSession, catalog: DownloadCatalog)?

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
    private nonisolated static func stem(_ id: String) -> String {
        let isSafe =
            !id.isEmpty && id.count <= 64
            && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        return isSafe ? id : DownloadAccountKey.digest(id)
    }

    // MARK: - 一覧

    /// 一覧を読み、実際のファイルと突き合わせてから使い始める。以前の札での書き込みは、これ以降受け付けない。
    ///
    /// 読めないだけのときは投げる。空とみなすと、次の保存で残っている一覧を上書きしてしまう。
    func open(_ account: DownloadAccountKey) throws -> (session: DownloadStorageSession, catalog: DownloadCatalog) {
        current = nil
        try prepareDirectories(for: account)
        removeTemporaryFiles()
        let stored = try readCatalog(for: account)
        var catalog = stored
        catalog.tracks = stored.tracks.filter {
            FileManager.default.fileExists(
                atPath: directory(for: account).appending(path: $0.value.relativeAudioPath).path)
        }
        // 1 曲も残っていないアルバムは、開いても空なので一覧に出さない。
        catalog.containers = stored.containers.filter { container in
            container.value.trackIDs.contains { catalog.tracks[$0] != nil }
        }
        if catalog != stored { try writeCatalog(catalog, for: account) }
        let session = DownloadStorageSession(account: account, id: UUID())
        current = (session, catalog)
        if canTrustReferences(in: catalog, for: account) { removeUnreferencedFiles() }
        return (session, catalog)
    }

    func catalog(for session: DownloadStorageSession) -> DownloadCatalog? {
        current?.session == session ? current?.catalog : nil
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
            try Self.excludeFromBackup(destination)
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
            try save(catalog, session: session)
            return track
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    func saveContainer(_ container: DownloadedContainer, session: DownloadStorageSession) throws {
        var catalog = try catalogForWriting(session)
        catalog.containers[container.id] = container
        try save(catalog, session: session)
    }

    /// 一覧から先に外す。ファイルを先に消して途中で終了すると、再生できない曲が一覧に残る。
    func remove(trackIDs: Set<String>, containerIDs: Set<String>, session: DownloadStorageSession) throws {
        let previous = try catalogForWriting(session)
        var catalog = previous
        for id in trackIDs { catalog.tracks[id] = nil }
        for id in containerIDs { catalog.containers[id] = nil }
        try save(catalog, session: session)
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
        if current?.session.account == account { current = nil }
        let directory = directory(for: account)
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        do {
            // 大きなフォルダの削除は途中で終了しうる。先に一時領域へ移せば、残りは次の起動で片付く。
            try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
            let trash = temporaryDirectory.appending(path: "\(UUID().uuidString).trash", directoryHint: .isDirectory)
            try FileManager.default.moveItem(at: directory, to: trash)
            try FileManager.default.removeItem(at: trash)
        } catch {
            Self.logger.error("Failed to erase downloads: \(error.localizedDescription, privacy: .public)")
            try? FileManager.default.removeItem(at: directory)
        }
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

    nonisolated func reserveTemporaryFile() -> URL {
        let name = "\(UUID().uuidString).part"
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

    private static func byteCount(of directory: URL) -> Int64 {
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

    private static let unreadableCatalogPrefix = "catalog-unreadable-"

    /// 退けた一覧。再起動の後も残るので、参照の分からない曲が端末にある印を兼ねる。確かめられなければ `nil`。
    private func unreadableCatalogs(for account: DownloadAccountKey) -> [URL]? {
        let files = try? FileManager.default.contentsOfDirectory(
            at: directory(for: account), includingPropertiesForKeys: nil)
        return files?.filter { $0.lastPathComponent.hasPrefix(Self.unreadableCatalogPrefix) }
    }

    /// 一覧に無いファイルを、要らないものとみなしてよいか。
    private func canTrustReferences(in catalog: DownloadCatalog, for account: DownloadAccountKey) -> Bool {
        // 新しい版の一覧は読めない項目を含みうるので、参照が無く見えても使われているかもしれない。
        catalog.schemaVersion <= DownloadCatalog.currentSchemaVersion
            && unreadableCatalogs(for: account)?.isEmpty == true
    }

    /// 何度でも取り直せる曲で、利用者の iCloud の容量を使わない（App Store 審査ガイドライン 2.23）。
    private func prepareDirectories(for account: DownloadAccountKey) throws {
        let root = directory(for: account)
        for name in ["audio", "artwork", "lyrics"] {
            try FileManager.default.createDirectory(at: root.appending(path: name), withIntermediateDirectories: true)
        }
        try Self.excludeFromBackup(baseDirectory)
        try Self.excludeFromBackup(root)
    }

    private static func excludeFromBackup(_ url: URL) throws {
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    /// 一覧が使うファイルの名前を、フォルダごとに集める。
    private static func referencedFiles(in catalog: DownloadCatalog) -> [String: Set<String>] {
        let tracks = catalog.tracks.values
        let artwork =
            tracks.compactMap(\.artworkItemID) + catalog.containers.values.compactMap { $0.item.artworkSource?.itemID }
        return [
            "audio": Set(tracks.map { ($0.relativeAudioPath as NSString).lastPathComponent }),
            "artwork": Set(artwork.map { stem($0) + ".img" }),
            "lyrics": Set(tracks.map { stem($0.id) + ".json" }),
        ]
    }

    /// 同じアルバムの曲は 1 枚の画像を分け合うので、曲ごとに消さず、どこからも使われなくなったものだけを消す。
    /// - Parameter candidates: 渡すと、この中のファイルだけを消す。
    private func removeUnreferencedFiles(limitedTo candidates: [String: Set<String>]? = nil) {
        guard let current else { return }
        for (name, kept) in Self.referencedFiles(in: current.catalog) {
            let folder = directory(for: current.session.account).appending(path: name, directoryHint: .isDirectory)
            let files =
                (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files where !kept.contains(file.lastPathComponent) {
                if let candidates, candidates[name]?.contains(file.lastPathComponent) != true { continue }
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}
