import Foundation
import Security

/// アクセストークンの保存先。Keychain に触れずに保存の成否を検証できるよう差し替え可能にする。
nonisolated protocol TokenStorage: Sendable {
    func get(_ account: String) -> String?
    @discardableResult func set(_ value: String?, for account: String) -> Bool
    @discardableResult func remove(_ account: String) -> Bool
}

nonisolated struct KeychainTokenStorage: TokenStorage {
    func get(_ account: String) -> String? { Keychain.get(account) }

    @discardableResult
    func set(_ value: String?, for account: String) -> Bool { Keychain.set(value, for: account) }

    @discardableResult
    func remove(_ account: String) -> Bool { Keychain.remove(account) }
}

/// アクセストークンのように秘匿すべき値を Keychain に保存する薄いラッパー。
nonisolated enum Keychain {
    private static let service = "jp.qleap.musicfin"

    /// - Returns: 保存できたら true。失敗を無視すると、次回起動時にだけログイン状態が失われる。
    @discardableResult
    static func set(_ value: String?, for account: String) -> Bool {
        guard let value, let data = value.data(using: .utf8) else { return remove(account) }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            return SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }

    static func get(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
            let data = result as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// - Returns: 値が残っていなければ true。元から無い場合も目的は達しているので成功とみなす。
    @discardableResult
    static func remove(_ account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
