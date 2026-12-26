import Foundation
import Synchronization

/// プレイリストの応答だけを差し替える代役。応答の選別は本番の判定をそのまま呼ぶ。
private nonisolated final class FakeTransport: JellyfinTransport {
    struct Reply: Sendable {
        var status = 200
        var mimeType = "application/vnd.apple.mpegurl"
        var lines: [String] = []
        /// リダイレクト後の URL。nil なら要求した URL のまま。
        var finalURL: URL?
        /// 通信の完了と行き違いに、呼び出し元のタスクが取り消された状況を再現する。
        var cancelsCaller = false
    }

    private let reply: Reply?
    private let error: any Error
    private let cancelsCallerOnFailure: Bool
    private let sent = Mutex<[URLRequest]>([])

    /// - Parameter reply: nil なら通信そのものを `error` で失敗させる。
    init(
        _ reply: Reply?, error: any Error = URLError(.networkConnectionLost), cancelsCallerOnFailure: Bool = false
    ) {
        self.reply = reply
        self.error = error
        self.cancelsCallerOnFailure = cancelsCallerOnFailure
    }

    var requests: [URLRequest] { sent.withLock { $0 } }

    func data(for request: URLRequest, isReport: Bool) async throws -> (Data, URLResponse) {
        throw URLError(.unsupportedURL)
    }

    func playlistLines(
        for request: URLRequest,
        acceptingMIMETypes: Set<String>
    ) async throws -> (lines: [String], response: HTTPURLResponse)? {
        sent.withLock { $0.append(request) }
        if reply?.cancelsCaller == true || cancelsCallerOnFailure { withUnsafeCurrentTask { $0?.cancel() } }
        guard let reply, let url = reply.finalURL ?? request.url,
            let response = HTTPURLResponse(
                url: url, statusCode: reply.status, httpVersion: nil, headerFields: ["Content-Type": reply.mimeType])
        else { throw error }
        return URLSessionJellyfinTransport.playlistResponse(response, acceptingMIMETypes: acceptingMIMETypes)
            .map { (reply.lines, $0) }
    }
}

@main
struct JellyfinStreamURLTests {
    private static let master = [
        "#EXTM3U", "#EXT-X-STREAM-INF:BANDWIDTH=256000",
        "main.m3u8?TranscodeReasons=ContainerNotSupported, VideoCodecNotSupported",
    ]

    static func main() async throws {
        audioStreamRequiresCredentials()
        audioStreamReflectsQuality()
        artworkURLs()
        backdropURLs()
        extractsVariant()
        ignoresNonMasterPlaylists()
        try await resolvesMasterPlaylist()
        try await fallsBackToOriginalURL()
        await propagatesCancellation()
        await resolveRequiresCredentials()
        await rejectsUnsafeItemIDs()
        print("JellyfinStreamURL: audio, artwork, backdrop, variants, playlist resolution and cancellation passed")
    }

    // MARK: - 音声

    private static func audioStreamRequiresCredentials() {
        for (token, userID) in [(nil, "user"), ("token", nil), (nil, nil)] as [(String?, String?)] {
            let client = makeClient(token: token, userID: userID)
            expect(client.audioStreamURL(itemID: "a", quality: .high) == nil, "認証情報が欠けたら nil")
        }
    }

    private static func audioStreamReflectsQuality() {
        let lossy = "mp3,aac,m4a|aac,m4b|aac"
        let lossless = "mp3,aac,m4a|aac,m4b|aac,alac,m4a|alac,flac,wav,aiff"
        let cases: [(StreamQuality, String, String)] = [
            (.lossless, lossless, "10000000"), (.high, lossy, "256000"), (.saver, lossy, "128000"),
        ]
        for (quality, container, bitrate) in cases {
            let url = makeClient(base: "https://example.com/jellyfin/").audioStreamURL(itemID: "a", quality: quality)
            expect(url?.path == "/jellyfin/Audio/a/universal", "\(quality) のパス")
            let query = queryItems(url)
            expect(query["container"] == container, "\(quality) のコンテナ")
            expect(query["maxStreamingBitrate"] == bitrate, "\(quality) のビットレート上限")
            // Jellyfin 12 は旧来の api_key を 401 で拒否する。
            expect(query["ApiKey"] == "token" && query["api_key"] == nil, "認証クエリの名前")
            expect(query["userId"] == "user" && query["deviceId"] == "device", "利用者と端末")
            expect(query["transcodingProtocol"] == "hls" && query["audioCodec"] == "aac", "変換時の形式")
        }
    }

    // MARK: - 画像

    private static func artworkURLs() {
        let client = makeClient()
        var item = MediaItem(id: "track")
        expectArtwork(client.artworkURL(for: item, maxSize: 100), id: "track", tag: nil)
        item.albumId = "album"
        expectArtwork(client.artworkURL(for: item, maxSize: 100), id: "album", tag: nil)
        item.albumPrimaryImageTag = "album-tag"
        expectArtwork(client.artworkURL(for: item, maxSize: 100), id: "album", tag: "album-tag")
        item.imageTags = ImageTags(primary: "own-tag")
        expectArtwork(client.artworkURL(for: item, maxSize: 100), id: "track", tag: "own-tag")
    }

    private static func expectArtwork(_ url: URL?, id: String, tag: String?, line: UInt = #line) {
        expect(url?.path == "/Items/\(id)/Images/Primary", "画像のパス", line: line)
        var expected = ["maxWidth": "300", "maxHeight": "300", "quality": "90"]
        expected["tag"] = tag
        expect(queryItems(url) == expected, "画像のクエリ: \(queryItems(url))", line: line)
    }

    private static func backdropURLs() {
        let client = makeClient()
        let tagged = client.backdropURL(itemID: "a", tag: "t", maxWidth: 800)
        expect(tagged?.path == "/Items/a/Images/Backdrop", "背景のパス")
        expect(queryItems(tagged) == ["tag": "t", "maxWidth": "800", "quality": "80"], "背景のクエリ")
        let untagged = queryItems(client.backdropURL(itemID: "a", tag: nil))
        expect(untagged == ["maxWidth": "1600", "quality": "80"], "タグなしの背景")
    }

    // MARK: - プレイリスト

    private static func extractsVariant() {
        let base = makeURL("https://example.com/jellyfin/audio/a/master.m3u8?x=1")
        let cases = [
            (
                "main.m3u8?reasons=A, B&c=m4a%7Caac",
                "https://example.com/jellyfin/audio/a/main.m3u8?reasons=A,%20B&c=m4a%7Caac"
            ),
            ("/root/main.m3u8", "https://example.com/root/main.m3u8"),
            ("https://cdn.example/main.m3u8", "https://cdn.example/main.m3u8"),
        ]
        for (uri, expected) in cases {
            let lines = ["#EXTM3U", "#EXT-X-STREAM-INF:BANDWIDTH=1", "", "# comment", "  \(uri)  ", "second.m3u8"]
            let url = JellyfinClient.variantURL(inMasterPlaylist: lines, relativeTo: base)
            expect(url?.absoluteString == expected, "\(uri) の解決: \(String(describing: url))")
        }
    }

    private static func ignoresNonMasterPlaylists() {
        let base = makeURL("https://example.com/master.m3u8")
        let playlists = [
            ["#EXTM3U", "#EXTINF:3,", "segment0.ts"],
            ["#EXTM3U", "#EXT-X-STREAM-INF:BANDWIDTH=1", "main.m3u8", "#EXTINF:3,", "segment0.ts"],
            ["#EXTM3U", "main.m3u8"],
            ["#EXTM3U", "#EXT-X-STREAM-INF:BANDWIDTH=1"],
            ["#EXTM3U", "#EXT-X-STREAM-INF:BANDWIDTH=1", "", "# comment"],
            [],
        ]
        for lines in playlists {
            expect(JellyfinClient.variantURL(inMasterPlaylist: lines, relativeTo: base) == nil, "対象外: \(lines)")
        }
    }

    private static func resolvesMasterPlaylist() async throws {
        let suffix = "main.m3u8?TranscodeReasons=ContainerNotSupported,%20VideoCodecNotSupported"
        let transport = FakeTransport(.init(lines: master))
        let client = makeClient(transport: transport)
        let url = try await client.resolvedAudioStreamURL(itemID: "a", quality: .high)
        expect(url.absoluteString == "https://example.com/Audio/a/" + suffix, "子 URI を補正する: \(url)")
        expect(transport.requests.map(\.url) == [client.audioStreamURL(itemID: "a", quality: .high)], "先読みの要求先")
        expect(
            transport.requests.first?.value(forHTTPHeaderField: "Accept") == "application/vnd.apple.mpegurl, */*",
            "プレイリストを要求する")

        // MIME タイプは大文字小文字を区別せず、文字コードの指定が付くこともある。
        for mimeType in ["application/x-mpegURL", "audio/mpegurl; charset=utf-8"] {
            let variant = makeClient(transport: FakeTransport(.init(mimeType: mimeType, lines: master)))
            let variantURL = try await variant.resolvedAudioStreamURL(itemID: "a", quality: .high)
            expect(variantURL == url, "\(mimeType) をプレイリストとして扱う")
        }

        // 相対 URI はリダイレクト後の場所を基準に解決しないと、存在しない場所を指す。
        let redirected = makeURL("https://cdn.example/hls/master.m3u8")
        let moved = makeClient(transport: FakeTransport(.init(lines: master, finalURL: redirected)))
        let movedURL = try await moved.resolvedAudioStreamURL(itemID: "a", quality: .high)
        expect(movedURL.absoluteString == "https://cdn.example/hls/" + suffix, "リダイレクト先を基準にする")
    }

    private static func fallsBackToOriginalURL() async throws {
        let replies: [(String, FakeTransport.Reply?)] = [
            ("サーバー障害", .init(status: 500, lines: master)),
            ("一部だけの応答", .init(status: 206, lines: master)),
            ("音声ファイル", .init(mimeType: "audio/flac", lines: master)),
            ("メディアプレイリスト", .init(lines: ["#EXTM3U", "#EXTINF:3,", "segment0.ts"])),
            ("通信の失敗", nil),
        ]
        for (name, reply) in replies {
            let client = makeClient(transport: FakeTransport(reply))
            let url = try await client.resolvedAudioStreamURL(itemID: "a", quality: .lossless)
            expect(url == client.audioStreamURL(itemID: "a", quality: .lossless), "\(name)は元の URL を返す")
        }
        let timedOut = makeClient(transport: FakeTransport(nil, error: URLError(.timedOut)))
        let url = try await timedOut.resolvedAudioStreamURL(itemID: "a", quality: .high)
        expect(url == timedOut.audioStreamURL(itemID: "a", quality: .high), "時間切れは元の URL を返す")
    }

    /// 取り消しを先読みの失敗として扱うと、もう要らない曲の URL が再生器へ渡る。
    private static func propagatesCancellation() async {
        for error in [CancellationError(), URLError(.cancelled)] as [any Error] {
            let client = makeClient(transport: FakeTransport(nil, error: error))
            await expectCancellation { try await client.resolvedAudioStreamURL(itemID: "a", quality: .high) }
        }

        // 取り消しと行き違いに通信が終わったら、成功でも別の失敗でも取り消しを優先する。
        let racing = [
            FakeTransport(.init(lines: master, cancelsCaller: true)),
            FakeTransport(.init(mimeType: "audio/flac", cancelsCaller: true)),
            FakeTransport(nil, cancelsCallerOnFailure: true),
        ]
        for transport in racing {
            let client = makeClient(transport: transport)
            // テスト本体まで取り消さないよう、別のタスクで呼ぶ。
            let task = Task { try await client.resolvedAudioStreamURL(itemID: "a", quality: .high) }
            await expectCancellation { try await task.value }
            expect(transport.requests.count == 1, "通信が終わってから取り消しに気づく")
        }

        let unused = FakeTransport(.init(lines: master))
        let client = makeClient(transport: unused)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await client.resolvedAudioStreamURL(itemID: "a", quality: .high)
        }
        await expectCancellation { try await cancelled.value }
        expect(unused.requests.isEmpty, "取り消し済みなら要求を送らない")
    }

    private static func expectCancellation(line: UInt = #line, _ body: () async throws -> URL) async {
        do {
            let url = try await body()
            fail("元の URL に戻さず失敗するはず: \(url)", line: line)
        } catch {
            expect(error is CancellationError, "取り消しのまま伝える: \(error)", line: line)
        }
    }

    private static func rejectsUnsafeItemIDs() async {
        let transport = FakeTransport(.init(lines: master))
        for id in ["", ".", "..", "/", "a/b", "../a", #"a\b"#] {
            do {
                _ = try await makeClient(transport: transport).resolvedAudioStreamURL(itemID: id, quality: .high)
                fail("ID「\(id)」を拒否するはず", line: #line)
            } catch JellyfinError.invalidPathSegment {
            } catch { fail("想定外の失敗: \(error)", line: #line) }
        }
        expect(transport.requests.isEmpty, "不正な ID では要求を送らない")

        let client = makeClient()
        for id in ["", ".", "..", "/", "a/b", "../a", #"\"#, #"a\b"#] {
            expect(client.audioStreamURL(itemID: id, quality: .high) == nil, "音声の ID「\(id)」を拒否する")
            expect(client.artworkURL(itemID: id, tag: nil, maxSize: 100) == nil, "画像の ID「\(id)」を拒否する")
            expect(client.backdropURL(itemID: id, tag: nil) == nil, "背景の ID「\(id)」を拒否する")
        }
    }

    private static func resolveRequiresCredentials() async {
        let transport = FakeTransport(.init(lines: master))
        do {
            _ = try await makeClient(token: nil, transport: transport)
                .resolvedAudioStreamURL(itemID: "a", quality: .high)
            fail("認証情報なしでは失敗するはず", line: #line)
        } catch JellyfinError.missingCredentials {
            expect(transport.requests.isEmpty, "認証情報なしで要求を送らない")
        } catch { fail("想定外の失敗: \(error)", line: #line) }
    }

    // MARK: - 補助

    private static func queryItems(_ url: URL?) -> [String: String] {
        let items = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }) { first, _ in first }
    }

    private static func makeURL(_ string: String) -> URL {
        guard let url = URL(string: string) else { fail("URL を作れない: \(string)", line: #line) }
        return url
    }

    private static func makeClient(
        base: String = "https://example.com", token: String? = "token", userID: String? = "user",
        transport: FakeTransport = FakeTransport(nil)
    ) -> JellyfinClient {
        JellyfinClient(
            serverURL: makeURL(base), deviceID: "device", accessToken: token, userID: userID, transport: transport)
    }
}

// 最適化ビルドでも検証が消えないよう、`assert` を使わずに終了コードで失敗を伝える。
private func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: UInt = #line) {
    guard condition() else { fail(message, line: line) }
}

private func fail(_ message: String, line: UInt) -> Never {
    FileHandle.standardError.write(Data("JellyfinStreamURLTests:\(line) failed: \(message)\n".utf8))
    exit(1)
}
