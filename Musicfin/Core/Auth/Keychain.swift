import Foundation
import JellyfinSDK

/// アクセストークンの保存先。Keychain に触れずに保存の成否を検証できるよう差し替え可能にする。
nonisolated protocol TokenStorage: Sendable {
    func get(_ account: String) -> String?
    @discardableResult func set(_ value: String?, for account: String) -> Bool
    @discardableResult func remove(_ account: String) -> Bool
    /// JellyfinSDK に渡す保存先。
    var secretStore: any JellyfinSecretStore { get }
}

nonisolated extension TokenStorage {
    var secretStore: any JellyfinSecretStore { TokenStorageSecretStore(storage: self) }
}

/// 端末の Keychain。サービス名と読める条件は、SDK を使う前の版が保存したトークンと同じもの。
nonisolated struct KeychainTokenStorage: TokenStorage {
    // 読み取りの失敗と値なしを区別できるよう、SDK にはアダプタを挟まず直接渡す。
    var secretStore: any JellyfinSecretStore { SecureKeychainSecretStore.musicfin }

    func get(_ account: String) -> String? { try? secretStore.string(forKey: account) }

    @discardableResult
    func set(_ value: String?, for account: String) -> Bool {
        guard let value else { return remove(account) }
        return (try? secretStore.set(value, forKey: account)) != nil
    }

    @discardableResult
    func remove(_ account: String) -> Bool { (try? secretStore.remove(account)) != nil }
}

/// 差し替えた `TokenStorage` を SDK の保存先として使う。
private nonisolated struct TokenStorageSecretStore: JellyfinSecretStore {
    struct Failure: Error {}

    let storage: any TokenStorage

    func string(forKey key: String) throws -> String? { storage.get(key) }

    func set(_ value: String, forKey key: String) throws {
        guard storage.set(value, for: key) else { throw Failure() }
    }

    func remove(_ key: String) throws {
        guard storage.remove(key) else { throw Failure() }
    }
}
