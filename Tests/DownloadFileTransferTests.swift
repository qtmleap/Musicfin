import Foundation
import Synchronization

private nonisolated func expect(_ condition: @autoclosure () -> Bool, _ message: String = "", line: UInt = #line) {
    guard !condition() else { return }
    FileHandle.standardError.write(Data("DownloadFileTransferTests failed at line \(line): \(message)\n".utf8))
    exit(1)
}

/// サーバーの代役。`URLSession` の実物の通知の順番を通し、外部へは通信しない。
private nonisolated final class StubServer: URLProtocol, @unchecked Sendable {
    static let started = Mutex(0)

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.started.withLock { $0 += 1 }
        let url = request.url!
        // 応答しない曲。取り消しと一時停止を確かめるために使う。
        if url.lastPathComponent == "hang" { return }
        if url.lastPathComponent.hasPrefix("type-") { return respondWithType(of: url) }
        let status = Int(url.lastPathComponent) ?? 200
        let headers = ["Content-Type": "audio/flac", "Content-Disposition": #"attachment; filename="song.flac""#]
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if url.lastPathComponent != "empty" { client?.urlProtocol(self, didLoad: Data("flac-bytes".utf8)) }
        client?.urlProtocolDidFinishLoading(self)
    }

    /// 種類と名前を問い合わせで指定する。`type-endless` は、本文が途中のまま終わらない応答。
    private func respondWithType(of url: URL) {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        var headers: [String: String] = [:]
        for item in query { headers[item.name] = item.value }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(repeating: 1, count: 1 << 20))
        if url.lastPathComponent != "type-endless" { client?.urlProtocolDidFinishLoading(self) }
    }
}

@main
struct DownloadFileTransferTests {
    static let root = FileManager.default.temporaryDirectory.appending(path: "transfer-\(UUID().uuidString)")

    static func main() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let configuration = URLSessionDownloadTransferClient.sessionConfiguration()
        expect(configuration.urlCache == nil && !configuration.waitsForConnectivity)
        configuration.protocolClasses = [StubServer.self]
        let client = URLSessionDownloadTransferClient(configuration: configuration)

        let file = root.appending(path: "temp/a.part")
        let result = try await client.download(request("ok"), resumeData: nil, to: file) { _, _ in }
        expect(result == DownloadTransferResult(byteCount: 10, fileExtension: "flac"))
        expect((try? Data(contentsOf: file)) == Data("flac-bytes".utf8))

        for (path, expected) in [
            ("403", DownloadError.permissionDenied), ("401", .http(status: 401)), ("500", .http(status: 500)),
            ("empty", .emptyFile),
        ] {
            let target = root.appending(path: "temp/\(path).part")
            let error = await failure {
                try await client.download(request(path), resumeData: nil, to: target) { _, _ in }
            }
            expect(error as? DownloadError == expected, "\(path): \(String(describing: error))")
            expect(!FileManager.default.fileExists(atPath: target.path), "失敗の応答を曲として残した")
        }

        await rejectsUnplayableFiles(client)
        await stops(client)
        print(
            "DownloadFileTransfer: streaming, status, playable formats, empty bodies, cancellation and pausing passed")
    }

    private static func rejectsUnplayableFiles(_ client: URLSessionDownloadTransferClient) async {
        func attempt(_ path: String, _ type: String, _ name: String?) async -> (String?, (any Error)?) {
            let target = root.appending(path: "temp/\(UUID().uuidString).part")
            var url = URLComponents(string: "https://example.invalid/\(path)")!
            url.queryItems = [URLQueryItem(name: "Content-Type", value: type)]
            if let name {
                url.queryItems?.append(
                    URLQueryItem(name: "Content-Disposition", value: "attachment; filename=\"\(name)\""))
            }
            let request = URLRequest(url: url.url!)
            var saved: String?
            let error = await failure {
                let result = try await client.download(request, resumeData: nil, to: target) { _, _ in }
                saved = result.fileExtension
                return result
            }
            expect(FileManager.default.fileExists(atPath: target.path) == (error == nil), "\(type) \(name ?? "-")")
            return (saved, error)
        }
        for (type, name) in [
            ("audio/x-ms-wma", "song.wma"), ("audio/x-ape", "song.ape"), ("audio/dsf", "song.dsf"),
            ("audio/ogg", "song.ogg"), ("audio/ogg", "song.opus"), ("audio/webm", "song.webm"),
            ("application/octet-stream", "song.wma"), ("application/octet-stream", "song.xyz"),
            ("text/html", "index.html"), ("text/html", nil), ("application/json", nil), ("audio/ogg", nil),
        ] as [(String, String?)] {
            let (_, error) = await attempt("type-whole", type, name)
            expect(
                error as? DownloadError == .unsupportedFormat, "\(type) \(name ?? "-"): \(String(describing: error))")
        }
        for (type, name, expected) in [
            ("application/octet-stream", "song.FLAC", "flac"), ("audio/mp4", nil, "m4a"), ("audio/aac", nil, "aac"),
            ("audio/mp4", "song.alac", "m4a"), ("audio/x-caf", "song.caf", "caf"), ("video/mp4", "song.mp4", "mp4"),
        ] as [(String, String?, String)] {
            let (saved, error) = await attempt("type-whole", type, name)
            expect(saved == expected, "\(type) \(name ?? "-"): \(saved ?? String(describing: error))")
        }
        // 終わらない応答でも、種類が分かった時点で失敗する。最後まで待つと、ここで止まったままになる。
        let (_, early) = await attempt("type-endless", "audio/dsf", "song.dsf")
        expect(early as? DownloadError == .unsupportedFormat, "鳴らせないファイルを最後まで受け取った")
    }

    private static func stops(_ client: URLSessionDownloadTransferClient) async {
        let started = StubServer.started.withLock { $0 }
        let cancelled = Task { () -> (any Error)? in
            await failure { try await client.download(request("hang"), resumeData: nil, to: root) { _, _ in } }
        }
        while StubServer.started.withLock({ $0 }) == started { await Task.yield() }
        cancelled.cancel()
        let cancellation = await cancelled.value
        expect(cancellation is CancellationError, "\(String(describing: cancellation))")

        let target = root.appending(path: "temp/paused.part")
        let paused = Task { () -> (any Error)? in
            await failure { try await client.download(request("hang"), resumeData: nil, to: target) { _, _ in } }
        }
        while StubServer.started.withLock({ $0 }) == started + 1 { await Task.yield() }
        client.pause(destination: target)
        let interruption = await paused.value
        expect(interruption is DownloadTransferInterruption, "\(String(describing: interruption))")

        // 始まる前に止めた受信を、後から始めない。
        let early = root.appending(path: "temp/early.part")
        client.pause(destination: early)
        let refused = await failure {
            try await client.download(request("ok"), resumeData: nil, to: early) { _, _ in }
        }
        expect(refused is DownloadTransferInterruption && !FileManager.default.fileExists(atPath: early.path))
    }

    private static func failure(_ body: () async throws -> DownloadTransferResult) async -> (any Error)? {
        do {
            _ = try await body()
            return nil
        } catch {
            return error
        }
    }

    private static func request(_ path: String) -> URLRequest {
        URLRequest(url: URL(string: "https://example.invalid/\(path)")!)
    }
}
