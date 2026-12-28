import Foundation

/// 更新の有無を問い合わせる App Store の国。
///
/// 配信していない国の版を見に行くと更新に気付けないので、端末の地域に合わせる。
nonisolated enum StorefrontCountry {
    /// 地域が分からないときに使う、最初に配信した国。
    static let fallback = "JP"

    static func code(for region: String?) -> String {
        guard let region = region?.uppercased(), region.count == 2,
            region.allSatisfy({ $0.isASCII && $0.isLetter })
        else {
            // 「001」のような広域の番号は国ではなく、App Store の問い合わせ先にならない。
            return fallback
        }
        return region
    }

    static var current: String { code(for: Locale.current.region?.identifier) }
}
