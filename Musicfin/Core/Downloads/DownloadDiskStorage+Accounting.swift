import Foundation

// MARK: - 参照と使用量

/// ファイルと一覧の突き合わせ。どのファイルが要らないかと、消すとどれだけ空くかを、同じ基準で決める。
extension DownloadDiskStorage {
    static let mediaFolders = ["audio", "artwork", "lyrics"]

    /// 保存した曲と添えた画像・歌詞の量。正常な一覧は含めず、1 曲も無いアカウントでは 0 になる。
    func mediaByteCount(for account: DownloadAccountKey) -> Int64 {
        let root = directory(for: account)
        return Self.mediaFolders.reduce(unreadableCatalogByteCount(for: account)) {
            $0 + Self.byteCount(of: root.appending(path: $1, directoryHint: .isDirectory))
        }
    }

    /// 一覧のどの曲にも使われていない量。開いていないアカウントは参照が分からないので、すべて数える。
    func orphanedByteCount(for account: DownloadAccountKey) -> Int64 {
        let referenced =
            current.flatMap { $0.session.account == account ? Self.referencedFiles(in: $0.catalog) : nil } ?? [:]
        var total = unreadableCatalogByteCount(for: account)
        for name in Self.mediaFolders {
            let kept = referenced[name] ?? []
            for file in mediaFiles(in: name, for: account) where !kept.contains(file.lastPathComponent) {
                total += Self.fileSize(of: file)
            }
        }
        return total
    }

    /// 画面に出す値を端末の実際の状態から数え直す。別のログインの札には答えない。
    func storageAccounting(
        for session: DownloadStorageSession
    ) -> (hasUnreadableCatalog: Bool, orphanedBytes: Int64)? {
        guard current?.session == session else { return nil }
        return (
            unreadableCatalogs(for: session.account)?.isEmpty == false, orphanedByteCount(for: session.account)
        )
    }

    /// 退けた一覧。再起動の後も残るので、参照の分からない曲が端末にある印を兼ねる。確かめられなければ `nil`。
    func unreadableCatalogs(for account: DownloadAccountKey) -> [URL]? {
        let files = try? FileManager.default.contentsOfDirectory(
            at: directory(for: account), includingPropertiesForKeys: [.fileSizeKey])
        return files?.filter { $0.lastPathComponent.hasPrefix(Self.unreadableCatalogPrefix) }
    }

    /// 一覧に無いファイルを、要らないものとみなしてよいか。
    func canTrustReferences(in catalog: DownloadCatalog, for account: DownloadAccountKey) -> Bool {
        // 新しい版の一覧は読めない項目を含みうるので、参照が無く見えても使われているかもしれない。
        catalog.schemaVersion <= DownloadCatalog.currentSchemaVersion
            && unreadableCatalogs(for: account)?.isEmpty == true
    }

    /// 一覧が使うファイルの名前を、フォルダごとに集める。
    static func referencedFiles(in catalog: DownloadCatalog) -> [String: Set<String>] {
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
    func removeUnreferencedFiles(limitedTo candidates: [String: Set<String>]? = nil) {
        guard let current else { return }
        for (name, kept) in Self.referencedFiles(in: current.catalog) {
            for file in mediaFiles(in: name, for: current.session.account)
            where !kept.contains(file.lastPathComponent) {
                if let candidates, candidates[name]?.contains(file.lastPathComponent) != true { continue }
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    private func mediaFiles(in folder: String, for account: DownloadAccountKey) -> [URL] {
        let folder = directory(for: account).appending(path: folder, directoryHint: .isDirectory)
        return
            (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey]))
            ?? []
    }

    private func unreadableCatalogByteCount(for account: DownloadAccountKey) -> Int64 {
        (unreadableCatalogs(for: account) ?? []).reduce(0) { $0 + Self.fileSize(of: $1) }
    }

    private static func fileSize(of file: URL) -> Int64 {
        Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
}
