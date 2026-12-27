import Foundation

/// 更新の問い合わせ先の国を、端末の地域だけから決められることを確かめる。
@main
struct StorefrontCountryTests {
    static func main() {
        let cases: [(region: String?, expected: String)] = [
            ("JP", "JP"), ("US", "US"), ("gb", "GB"), (nil, "JP"), ("", "JP"),
            // 言語だけを選んだ端末では、国ではない広域の番号が返る。
            ("001", "JP"), ("419", "JP"), ("日本", "JP"),
        ]
        for (region, expected) in cases {
            let code = StorefrontCountry.code(for: region)
            guard code == expected else {
                FileHandle.standardError.write(
                    Data("StorefrontCountry failed: \(region ?? "nil") -> \(code), expected \(expected)\n".utf8))
                exit(1)
            }
        }
        print("StorefrontCountry: JP, US, missing and non-country regions passed")
    }
}
