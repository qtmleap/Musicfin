import Foundation

/// Jellyfin は既定で PascalCase の JSON を返すが、リバースプロキシや将来のバージョンで
/// camelCase になる可能性があるため、先頭 1 文字を小文字化する変換で両方を受け入れる。
nonisolated enum JellyfinCoding {
    struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int?

        init(stringValue: String) {
            self.stringValue = stringValue
            intValue = nil
        }

        init(intValue: Int) {
            stringValue = String(intValue)
            self.intValue = intValue
        }
    }

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .custom { path in
            guard let last = path.last else { return AnyKey(stringValue: "") }
            let key = last.stringValue
            guard let first = key.first, first.isUppercase else { return last }
            return AnyKey(stringValue: first.lowercased() + key.dropFirst())
        }
        decoder.dateDecodingStrategy = .custom { decoder in
            let raw = try decoder.singleValueContainer().decode(String.self)
            if let date = parseISO8601Date(raw) { return date }
            throw DecodingError.dataCorruptedError(
                in: try decoder.singleValueContainer(),
                debugDescription: "日付として解釈できません: \(raw)"
            )
        }
        return decoder
    }()

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .custom { path in
            guard let last = path.last else { return AnyKey(stringValue: "") }
            let key = last.stringValue
            guard let first = key.first, first.isLowercase else { return last }
            return AnyKey(stringValue: first.uppercased() + key.dropFirst())
        }
        return encoder
    }()
    // デコードは任意のスレッドから並行に走るので、共有しても安全な値型の書式を使う。
    // 参照型の `Formatter` を共有すると、安全性をコンパイラに確かめさせられない。
    private static let fractionalDateStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let plainDateStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

    /// Jellyfin の日時は小数秒の有無が項目や版で揺れるので、両方の書式を順に試す。
    static func parseISO8601Date(_ raw: String) -> Date? {
        (try? fractionalDateStyle.parse(raw)) ?? (try? plainDateStyle.parse(raw))
    }
}
