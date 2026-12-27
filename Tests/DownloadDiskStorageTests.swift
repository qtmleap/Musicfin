import Foundation

private nonisolated func expect(_ condition: @autoclosure () -> Bool, _ message: String = "", line: UInt = #line) {
    guard !condition() else { return }
    FileHandle.standardError.write(Data("DownloadDiskStorageTests failed at line \(line): \(message)\n".utf8))
    exit(1)
}

/// 専用の一時フォルダで動かし、実際の保存先に触れない。
private struct Rig {
    let root = FileManager.default.temporaryDirectory.appending(path: "download-storage-\(UUID().uuidString)")
    let account = DownloadAccountKey(serverURL: URL(string: "https://example.com")!, userID: "user")
    var base: URL { root.appending(path: "support") }
    var temporary: URL { root.appending(path: "temp") }

    func storage() -> DownloadDiskStorage { DownloadDiskStorage(baseDirectory: base, temporaryDirectory: temporary) }

    func payload(
        _ id: String, album: String? = "album", ext: String = "m4a", artwork: Bool = true, lyrics: [LyricLine]? = nil,
        in storage: DownloadDiskStorage
    ) throws -> DownloadPayload {
        let file = storage.reserveTemporaryFile()
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        try Data("audio-\(id)".utf8).write(to: file)
        var item = MediaItem(id: id, name: id, type: .audio)
        item.albumId = album
        item.playlistItemId = "entry"
        return DownloadPayload(
            item: item, quality: .high320, audioFile: file,
            transfer: DownloadTransferResult(byteCount: Int64(6 + id.count), fileExtension: ext),
            artwork: artwork ? Data("art".utf8) : nil, lyrics: lyrics)
    }

    func files(_ folder: String, _ storage: DownloadDiskStorage) -> [String] {
        let url = storage.directory(for: account).appending(path: folder)
        return ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted()
    }
}

@main
struct DownloadDiskStorageTests {
    static func main() async throws {
        try await commitsAtomically()
        try await survivesCorruption()
        try await keepsFilesOfUnreadableCatalog()
        try await reconcilesOnOpen()
        try await countsArtworkReferences()
        try await storesLyrics()
        try await rejectsStaleWrites()
        try await keepsHostileIDsInside()
        print("DownloadDiskStorage: commit, recovery, reconciliation, shared artwork, lyrics and sessions passed")
    }

    private static func commitsAtomically() async throws {
        let rig = Rig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let storage = rig.storage()
        let session = try await storage.open(rig.account).session
        let payload = try rig.payload("a", ext: "flac", in: storage)
        let track = try await storage.commit(payload, session: session)
        expect(track.relativeAudioPath == "audio/a.flac" && track.item.playlistItemId == nil && !track.hasLyrics)
        let audio = storage.directory(for: rig.account).appending(path: track.relativeAudioPath)
        expect((try? Data(contentsOf: audio)) == Data("audio-a".utf8))
        expect(!FileManager.default.fileExists(atPath: payload.audioFile.path), "受信用のファイルが残った")
        for url in [rig.base, storage.directory(for: rig.account), audio] {
            // URL は値を控えるので、作り直して実際の属性を読む。
            let values = try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.isExcludedFromBackupKey])
            expect(values.isExcludedFromBackup == true, "バックアップの対象になっている: \(url.path)")
        }
        let reopened = try await rig.storage().open(rig.account)
        expect(reopened.catalog.tracks == ["a": track], "再起動で一覧が戻らない")

        // 音声が無ければ何も残さない。
        var missing = try rig.payload("b", in: storage)
        missing.audioFile = rig.temporary.appending(path: "missing.part")
        let failed = try? await storage.commit(missing, session: session)
        let catalog = await storage.catalog(for: session)
        expect(failed == nil && catalog?.tracks.keys.sorted() == ["a"] && rig.files("audio", storage) == ["a.flac"])
    }

    private static func survivesCorruption() async throws {
        let rig = Rig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let storage = rig.storage()
        let session = try await storage.open(rig.account).session
        for id in ["a", "b"] { _ = try await storage.commit(rig.payload(id, in: storage), session: session) }
        let file = storage.directory(for: rig.account).appending(path: "catalog.json")
        guard var json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any],
            var tracks = json["tracks"] as? [[String: Any]]
        else { return expect(false, "一覧の形が変わった") }
        tracks[0]["quality"] = 42
        json["tracks"] = tracks
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        let recovered = try await rig.storage().open(rig.account).catalog
        expect(recovered.tracks.keys.sorted() == ["b"], "1 件の破損で全体を失った")
        expect(rig.files("audio", storage) == ["b.m4a"], "一覧に無いファイルが容量を使い続ける")

        try Data("not json".utf8).write(to: file)
        let empty = try await rig.storage().open(rig.account).catalog
        expect(empty == DownloadCatalog(), "全体が壊れたら空から始める")

        // 読めないだけのときは、空とみなして上書きしない。
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        let unreadable = try? await rig.storage().open(rig.account)
        expect(unreadable == nil, "読めない一覧を空とみなした")
    }

    private static func keepsFilesOfUnreadableCatalog() async throws {
        let rig = Rig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let storage = rig.storage()
        let session = try await storage.open(rig.account).session
        for id in ["a", "b"] {
            let payload = try rig.payload(id, album: id, lyrics: [LyricLine(start: 0, text: id)], in: storage)
            _ = try await storage.commit(payload, session: session)
        }
        let directory = storage.directory(for: rig.account)
        let broken = Data("{\"schemaVersion\": 1, \"tracks\": [".utf8)
        try broken.write(to: directory.appending(path: "catalog.json"))

        let next = rig.storage()
        let opened = try await next.open(rig.account)
        expect(opened.catalog == DownloadCatalog(), "読めない一覧でも使い始められる")
        func keepsAll(_ line: UInt = #line) {
            expect(Set(rig.files("audio", next)).isSuperset(of: ["a.m4a", "b.m4a"]), "音声を消した", line: line)
            expect(Set(rig.files("artwork", next)).isSuperset(of: ["a.img", "b.img"]), "画像を消した", line: line)
            expect(Set(rig.files("lyrics", next)).isSuperset(of: ["a.json", "b.json"]), "歌詞を消した", line: line)
        }
        keepsAll()
        let audio = try? Data(contentsOf: directory.appending(path: "audio/a.m4a"))
        expect(audio == Data("audio-a".utf8), "音声の中身が変わった")
        let backups = rig.files("", next).filter { $0.hasPrefix("catalog-unreadable-") }
        expect(backups.count == 1, "元の一覧を退けていない: \(backups)")
        expect((try? Data(contentsOf: directory.appending(path: backups[0]))) == broken, "元の一覧の中身を失った")

        // 新しい一覧が正しく読めるようになった後も、残した曲を孤児として消さない。
        _ = try await next.commit(rig.payload("c", album: "c", in: next), session: opened.session)
        keepsAll()
        let reopened = try await next.open(rig.account)
        expect(reopened.catalog.tracks.keys.sorted() == ["c"])
        keepsAll()
        // 頼まれた曲だけは、これまで通りファイルごと消える。
        try await next.remove(trackIDs: ["c"], containerIDs: [], session: reopened.session)
        expect(rig.files("audio", next) == ["a.m4a", "b.m4a"] && rig.files("artwork", next) == ["a.img", "b.img"])
        keepsAll()

        await next.discardUnreadableCatalogs(session: reopened.session)
        try await next.remove(trackIDs: [], containerIDs: [], session: reopened.session)
        for folder in ["audio", "artwork", "lyrics"] {
            expect(rig.files(folder, next).isEmpty, "すべて消しても \(folder) が容量を使い続ける")
        }
    }

    private static func reconcilesOnOpen() async throws {
        let rig = Rig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let storage = rig.storage()
        let session = try await storage.open(rig.account).session
        for id in ["a", "b"] { _ = try await storage.commit(rig.payload(id, album: id, in: storage), session: session) }
        for id in ["a", "b"] {
            try await storage.saveContainer(
                DownloadedContainer(
                    item: MediaItem(id: id, type: .musicAlbum), trackIDs: [id], downloadedAt: Date()), session: session)
        }
        let directory = storage.directory(for: rig.account)
        try FileManager.default.removeItem(at: directory.appending(path: "audio/a.m4a"))
        try Data("orphan".utf8).write(to: directory.appending(path: "audio/orphan.m4a"))
        let abandoned = rig.temporary.appending(path: "abandoned.part")
        try Data("partial".utf8).write(to: abandoned)

        let next = rig.storage()
        let active = next.reserveTemporaryFile()
        try Data("active".utf8).write(to: active)
        let opened = try await next.open(rig.account).catalog
        expect(opened.tracks.keys.sorted() == ["b"] && opened.containers.keys.sorted() == ["b"])
        expect(rig.files("audio", next) == ["b.m4a"] && rig.files("artwork", next) == ["b.img"])
        expect(!FileManager.default.fileExists(atPath: abandoned.path), "前回の受信途中のファイルが残った")
        expect(FileManager.default.fileExists(atPath: active.path), "受信中のファイルを消した")
        next.releaseTemporaryFile(active)
        expect(!FileManager.default.fileExists(atPath: active.path))
    }

    private static func countsArtworkReferences() async throws {
        let rig = Rig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let storage = rig.storage()
        let session = try await storage.open(rig.account).session
        for id in ["a", "b"] { _ = try await storage.commit(rig.payload(id, in: storage), session: session) }
        expect(rig.files("artwork", storage) == ["album.img"], "同じアルバムの画像は 1 枚だけ持つ")
        try await storage.remove(trackIDs: ["a"], containerIDs: [], session: session)
        expect(rig.files("artwork", storage) == ["album.img"] && rig.files("audio", storage) == ["b.m4a"])
        try await storage.remove(trackIDs: ["b"], containerIDs: [], session: session)
        expect(rig.files("artwork", storage).isEmpty && rig.files("audio", storage).isEmpty)
    }

    private static func storesLyrics() async throws {
        let rig = Rig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let storage = rig.storage()
        let session = try await storage.open(rig.account).session
        let lines = [LyricLine(start: 10_000_000, text: "la")]
        let track = try await storage.commit(rig.payload("a", lyrics: lines, in: storage), session: session)
        _ = try await storage.commit(rig.payload("none", lyrics: [], in: storage), session: session)
        _ = try await storage.commit(rig.payload("unknown", in: storage), session: session)
        let stored = await storage.lyrics(trackID: "a", session: session)
        let none = await storage.lyrics(trackID: "none", session: session)
        let unknown = await storage.lyrics(trackID: "unknown", session: session)
        expect(track.hasLyrics && stored == lines && none == [] && unknown == nil, "歌詞なしと未確認を区別する")
        let bytes = await storage.byteCount(for: rig.account)
        expect(bytes > 0)
        try await storage.remove(trackIDs: ["a", "none"], containerIDs: [], session: session)
        expect(rig.files("lyrics", storage).isEmpty)
    }

    private static func rejectsStaleWrites() async throws {
        let rig = Rig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let storage = rig.storage()
        let first = try await storage.open(rig.account).session
        _ = try await storage.commit(rig.payload("a", in: storage), session: first)
        await storage.erase(rig.account)
        let directory = storage.directory(for: rig.account)
        expect(!FileManager.default.fileExists(atPath: directory.path), "消去後にファイルが残った")
        let stale = try? await storage.commit(rig.payload("b", in: storage), session: first)
        expect(stale == nil && !FileManager.default.fileExists(atPath: directory.path), "消去した曲が復活した")

        let second = try await storage.open(rig.account)
        expect(second.catalog.tracks.isEmpty)
        let reused = try? await storage.commit(rig.payload("c", in: storage), session: first)
        expect(reused == nil, "前のログインの保存を受け付けた")
        let other = DownloadAccountKey(serverURL: rig.account.serverURL, userID: "other")
        expect(storage.directory(for: other) != directory, "利用者ごとに分かれていない")
        await storage.removeTemporaryFiles()
        let sibling = try await storage.open(other)
        _ = try await storage.commit(rig.payload("d", in: storage), session: sibling.session)
        await storage.erase(rig.account)
        let kept = await storage.catalog(for: sibling.session)
        expect(kept?.tracks.count == 1, "別の利用者の曲まで消した")
    }

    private static func keepsHostileIDsInside() async throws {
        let rig = Rig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let storage = rig.storage()
        let session = try await storage.open(rig.account).session
        let track = try await storage.commit(rig.payload("../../escape", album: "../x", in: storage), session: session)
        expect(!track.relativeAudioPath.contains("..") && rig.files("audio", storage).count == 1)
        expect(rig.files("artwork", storage).count == 1)
    }
}
