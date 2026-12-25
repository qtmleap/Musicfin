import Foundation

@main
// 並行デコードの検証が MainActor へ直列化されないようにする。
nonisolated struct JellyfinCodingTests {
    private struct Stamp: Decodable {
        let date: Date
    }

    private struct Payload: Codable, Equatable {
        let itemId: String
        let playSessionId: String
        let positionTicks: Int64
    }

    static func main() async throws {
        try decodesDates()
        try rejectsInvalidDates()
        try convertsKeys()
        try await decodesConcurrently()
        print("JellyfinCodingTests: passed")
    }

    private static func decodesDates() throws {
        // 2024-01-02T03:04:05Z。
        let base = 1_704_164_645.0
        let cases: [(String, TimeInterval)] = [
            ("2024-01-02T03:04:05.1234567Z", base + 0.1234567),
            ("2024-01-02T03:04:05.5000000Z", base + 0.5),
            ("2024-01-02T03:04:05.500Z", base + 0.5),
            ("2024-01-02T03:04:05.5Z", base + 0.5),
            ("2024-01-02T12:04:05+09:00", base),
            ("2024-01-02T12:04:05.5000000+09:00", base + 0.5),
            ("2024-01-01T22:04:05.500-05:00", base + 0.5),
            ("2024-01-02T03:04:05.0000000+00:00", base),
            ("2024-01-02T03:04:05Z", base),
        ]
        for (raw, expected) in cases {
            let decoded = try decodeDate(raw)
            // 解析器が保持する小数秒の桁数には依存しないよう、ミリ秒の精度で比べる。
            expect(abs(decoded.timeIntervalSince1970 - expected) < 0.001, "\(raw) -> \(decoded.timeIntervalSince1970)")
        }
    }

    private static func rejectsInvalidDates() throws {
        for raw in ["", "not-a-date", "2024-01-02", "03:04:05Z"] {
            do {
                let date = try decodeDate(raw)
                expect(false, "不正な日付を受理した: \(raw) -> \(date)")
            } catch is DecodingError {
                // 期待どおり。他の型の例外はテストの失敗として外へ抜ける。
            }
        }
    }

    private static func convertsKeys() throws {
        let expected = Payload(itemId: "item", playSessionId: "session", positionTicks: 42)
        let pascal = #"{"ItemId":"item","PlaySessionId":"session","PositionTicks":42}"#
        let camel = #"{"itemId":"item","playSessionId":"session","positionTicks":42}"#
        for json in [pascal, camel] {
            let decoded = try JellyfinCoding.decoder.decode(Payload.self, from: Data(json.utf8))
            expect(decoded == expected)
        }

        let encoded = try JellyfinCoding.encoder.encode(expected)
        let object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        expect(object.map { Set($0.keys) } == ["ItemId", "PlaySessionId", "PositionTicks"])
        let roundTripped = try JellyfinCoding.decoder.decode(Payload.self, from: encoded)
        expect(roundTripped == expected)
    }

    /// 共有している decoder と日付の書式が、並行に使っても同じ結果を返すことを確かめる。
    private static func decodesConcurrently() async throws {
        let base = 1_704_164_645.0
        let count = try await withThrowingTaskGroup(of: Int.self) { group in
            for task in 0..<64 {
                group.addTask {
                    let hasFraction = task.isMultiple(of: 2)
                    let raw = hasFraction ? "2024-01-02T03:04:05.5000000Z" : "2024-01-02T03:04:05Z"
                    let expected = hasFraction ? base + 0.5 : base
                    for _ in 0..<50 {
                        let decoded = try decodeDate(raw)
                        expect(abs(decoded.timeIntervalSince1970 - expected) < 0.001)
                    }
                    return 50
                }
            }
            return try await group.reduce(0, +)
        }
        expect(count == 64 * 50)
    }

    private static func decodeDate(_ raw: String) throws -> Date {
        let data = try JSONSerialization.data(withJSONObject: ["Date": raw])
        return try JellyfinCoding.decoder.decode(Stamp.self, from: data).date
    }
}

/// `assert` は `-O` で消えて検証が素通りするため、最適化に関係なく失敗させる。
private nonisolated func expect(
    _ condition: @autoclosure () -> Bool, _ message: String = "", file: StaticString = #fileID, line: UInt = #line
) {
    guard !condition() else { return }
    FileHandle.standardError.write(Data("\(file):\(line): expectation failed \(message)\n".utf8))
    exit(1)
}
