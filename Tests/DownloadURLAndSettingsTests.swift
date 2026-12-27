import Foundation

/// `assert` は `-O` で消えて検証が素通りするため、最適化に関係なく失敗させる。
private nonisolated func expect(_ condition: @autoclosure () -> Bool, _ message: String = "", line: UInt = #line) {
    guard !condition() else { return }
    FileHandle.standardError.write(Data("DownloadURLAndSettingsTests failed at line \(line): \(message)\n".utf8))
    exit(1)
}

@main
struct DownloadURLAndSettingsTests {
    static func main() throws {
        try requestsTheOriginalFile()
        try requestsASingleTranscodedFile()
        try rejectsUnusableRequests()
        try requestsArtwork()
        scopesOfflineArtwork()
        try persistsSettings()
        infersFileExtensions()
        print("Downloads: original, transcoded and artwork requests, settings and file types passed")
    }

    private static func requestsTheOriginalFile() throws {
        let request = try client().audioDownloadRequest(itemID: "track", quality: .original, allowsCellular: false)
        expect(request.url?.absoluteString == "https://example.com/jellyfin/Items/track/Download", "\(request)")
        expect(request.value(forHTTPHeaderField: "Authorization")?.contains(#"Token="secret""#) == true)
        expect(!request.allowsCellularAccess, "Wi-Fi だけの設定を要求へ反映する")
        let cellular = try client().audioDownloadRequest(itemID: "track", quality: .original, allowsCellular: true)
        expect(cellular.allowsCellularAccess)
    }

    private static func requestsASingleTranscodedFile() throws {
        for (quality, bitrate) in [(DownloadQuality.high320, "320000"), (.standard192, "192000"), (.low128, "128000")] {
            let request = try client().audioDownloadRequest(itemID: "track", quality: quality, allowsCellular: true)
            expect(request.url?.path() == "/jellyfin/Audio/track/universal")
            let expected = [
                "userId": "user", "deviceId": "device", "container": "m4a|aac,aac", "transcodingContainer": "m4a",
                "transcodingProtocol": "http", "audioCodec": "aac", "maxStreamingBitrate": bitrate,
                "audioBitRate": bitrate, "enableRedirection": "true", "enableRemoteMedia": "false",
            ]
            // 全体を比べ、トークンがクエリに紛れ込んでいないことも確かめる。
            expect(query(request) == expected, "\(quality): \(query(request))")
            expect(request.value(forHTTPHeaderField: "Authorization")?.contains("secret") == true)
        }
    }

    private static func rejectsUnusableRequests() throws {
        let anonymous = JellyfinClient(serverURL: URL(string: "https://example.com")!, deviceID: "device")
        for (client, id) in [(anonymous, "track"), (client(), "../Users"), (client(), "")] {
            for quality in DownloadQuality.allCases {
                let request = try? client.audioDownloadRequest(itemID: id, quality: quality, allowsCellular: true)
                expect(request == nil, "\(id) \(quality)")
            }
        }
        expect(client().artworkDownloadRequest(itemID: "a/b", tag: nil) == nil)
    }

    private static func requestsArtwork() throws {
        let request = client().artworkDownloadRequest(itemID: "album", tag: "v1")!
        expect(request.url?.path() == "/jellyfin/Items/album/Images/Primary")
        expect(query(request) == ["tag": "v1", "maxWidth": "960", "maxHeight": "960", "quality": "90"])
        expect(request.value(forHTTPHeaderField: "Authorization")?.contains("secret") == true)
    }

    private static func scopesOfflineArtwork() {
        let url = client().artworkURL(itemID: "album", tag: "v1", maxSize: 100)!
        let old = ArtworkRequest(url: url, authorization: "old", cacheScope: "server|a", offlineItemID: "album")
        let renewed = ArtworkRequest(url: url, authorization: "new", cacheScope: "server|a", offlineItemID: "album")
        let other = ArtworkRequest(url: url, authorization: "new", cacheScope: "server|b", offlineItemID: "album")
        expect(old.storageKey == renewed.storageKey, "トークンの更新で保存済みの画像を捨てない")
        expect(old.storageKey != other.storageKey, "利用者が違えば分け合わない")
        expect(ArtworkRequest(url: url, authorization: "old").offlineItemID == "album", "URL だけの経路でも引き当てる")
        expect(ArtworkRequest(url: url).offlineItemID == nil, "匿名の要求には利用者の画像を渡さない")
        let backdrop = client().backdropURL(itemID: "album", tag: nil)!
        expect(ArtworkRequest(url: backdrop, authorization: "old").offlineItemID == nil, "背景画像とは取り違えない")
    }

    private static func persistsSettings() throws {
        let suite = "musicfin.download-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = PlaybackSettings(defaults: defaults)
        expect(settings.downloadQuality == .high320 && settings.wifiOnlyDownloads)
        expect(settings.artworkCacheLimit == .mb512)
        settings.downloadQuality = .original
        settings.wifiOnlyDownloads = false
        settings.artworkCacheLimit = .gb2
        let restored = PlaybackSettings(defaults: defaults)
        expect(restored.downloadQuality == .original && !restored.wifiOnlyDownloads)
        expect(restored.artworkCacheLimit == .gb2)
        // キーは利用者の保存値そのものなので、変えると設定が失われる。
        expect(defaults.string(forKey: "download.quality") == "original")
        expect(defaults.object(forKey: "download.wifiOnly") as? Bool == false)
        expect(defaults.integer(forKey: "cache.artworkLimitMB") == 2048)
        defaults.set("ultra", forKey: "download.quality")
        defaults.set(3, forKey: "cache.artworkLimitMB")
        let unknown = PlaybackSettings(defaults: defaults)
        expect(unknown.downloadQuality == .high320 && unknown.artworkCacheLimit == .mb512, "未知の値は既定に戻す")
        expect(ArtworkCacheLimit.gb1.bytes == 1_073_741_824)
    }

    private static func infersFileExtensions() {
        func type(_ mime: String, _ disposition: String? = nil) -> String? {
            var headers = ["Content-Type": mime]
            headers["Content-Disposition"] = disposition
            return DownloadFileType.fileExtension(
                for: HTTPURLResponse(
                    url: URL(string: "https://example.com/universal")!, statusCode: 200, httpVersion: nil,
                    headerFields: headers)!)
        }
        for (mime, expected) in [
            ("audio/flac", "flac"), ("audio/mp4", "m4a"), ("audio/mpeg", "mp3"), ("audio/wav", "wav"),
            ("audio/aiff", "aiff"), ("audio/ogg", nil), ("audio/aac", "aac"), ("application/octet-stream", nil),
        ] as [(String, String?)] {
            expect(type(mime) == expected, "\(mime): \(type(mime) ?? "nil")")
        }
        expect(type("application/octet-stream", #"attachment; filename="01 Song.FLAC""#) == "flac", "元の名前を優先する")
        expect(type("application/json", #"attachment; filename="song.mp3""#) == nil, "JSON 応答は拡張子があっても拒否する")
        expect(type("audio/mpeg", #"attachment; filename="song.exe""#) == "mp3", "知らない拡張子はパスに使わない")
    }

    private static func client() -> JellyfinClient {
        JellyfinClient(
            serverURL: URL(string: "https://example.com/jellyfin")!, deviceID: "device", accessToken: "secret",
            userID: "user")
    }

    private static func query(_ request: URLRequest) -> [String: String] {
        let items = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }
}
