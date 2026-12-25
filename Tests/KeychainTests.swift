import Foundation
import Security
import Synchronization

/// 実物の Keychain に触れず、`Keychain` が Security へ渡す引数と、返る状態の扱いを検証する。
@main
struct KeychainTests {
    static func main() {
        let tests: [() -> Void] = [
            addsWhenMissing, updatesExistingValue, reportsStorageFailures, roundTripsJapaneseValues,
            rejectsCorruptData, removesWhenValueIsNil, removesTwice, isolatesAccounts, forwardsThroughTokenStorage,
        ]
        for test in tests {
            SecurityStub.reset()
            test()
        }
        print("Keychain: add, update, failures, encoding, removal and account isolation passed")
    }

    private static let account = "auth.accessToken"
    /// 項目を特定する 3 つの属性。余計な条件が混ざると、保存と削除で別の項目を指してしまう。
    private static let identity: Set<String> = [
        kSecClass as String, kSecAttrService as String, kSecAttrAccount as String,
    ]

    // MARK: - 保存

    private static func addsWhenMissing() {
        expect(Keychain.set("token-1", for: account), "初回の保存に成功する")
        let calls = SecurityStub.calls
        expect(calls.map(\.function) == [.update, .add], "更新を試してから追加する")
        expect(Set(calls[0].query.keys) == identity, "更新の対象は 3 つの属性だけで特定する")
        let added = calls[1].query
        expect(added.keys.count == 5, "追加に余計な属性を付けない")
        expect(added[kSecClass as String] == .text(kSecClassGenericPassword as String), "項目の種類")
        expect(added[kSecAttrService as String] == .text("jp.qleap.musicfin"), "サービス名")
        expect(added[kSecAttrAccount as String] == .text(account), "アカウント名")
        expect(added[kSecValueData as String] == .data(Data("token-1".utf8)), "保存する値")
        // 既定値のままだと、端末のロック中に起動されたときトークンを読めない。
        expect(
            added[kSecAttrAccessible as String] == .text(kSecAttrAccessibleAfterFirstUnlock as String),
            "初回のロック解除後は読める")
        expect(Keychain.get(account) == "token-1", "保存した値を読める")
    }

    private static func updatesExistingValue() {
        expect(Keychain.set("token-1", for: account), "準備の保存に失敗")
        SecurityStub.clearCalls()
        expect(Keychain.set("token-2", for: account), "既存の値を更新する")
        let calls = SecurityStub.calls
        expect(calls.map(\.function) == [.update], "既存の値があれば追加しない")
        expect(
            calls[0].attributes == [
                kSecValueData as String: .data(Data("token-2".utf8)),
                kSecAttrAccessible as String: .text(kSecAttrAccessibleAfterFirstUnlock as String),
            ], "更新では値と読める条件だけを変える")
        expect(Keychain.get(account) == "token-2", "更新後の値を読める")
        expect(SecurityStub.itemCount == 1, "項目を増やさない")
    }

    private static func reportsStorageFailures() {
        // 値がないこと以外の失敗で追加へ進むと、本当の原因を隠してしまう。
        for status in [errSecInteractionNotAllowed, errSecDuplicateItem, errSecAuthFailed] {
            SecurityStub.reset()
            SecurityStub.force(status, for: .update)
            expect(!Keychain.set("token-1", for: account), "更新の失敗を伝える: \(status)")
            expect(SecurityStub.calls.map(\.function) == [.update], "更新の失敗後は追加しない: \(status)")
        }
        for status in [errSecInteractionNotAllowed, errSecDuplicateItem] {
            SecurityStub.reset()
            SecurityStub.force(status, for: .add)
            expect(!Keychain.set("token-1", for: account), "追加の失敗を伝える: \(status)")
            expect(SecurityStub.calls.map(\.function) == [.update, .add], "追加を繰り返さない: \(status)")
            expect(Keychain.get(account) == nil, "失敗した値は残らない: \(status)")
        }

        SecurityStub.reset()
        expect(Keychain.set("token-1", for: account), "準備の保存に失敗")
        SecurityStub.force(errSecInteractionNotAllowed, for: .copy)
        expect(Keychain.get(account) == nil, "読み取りを拒否されたら値なしとする")
        SecurityStub.force(errSecInteractionNotAllowed, for: .delete)
        expect(!Keychain.remove(account), "削除の失敗を伝える")
        expect(!Keychain.set(nil, for: account), "nil の保存でも削除の失敗を伝える")
        SecurityStub.force(nil, for: .copy)
        expect(Keychain.get(account) == "token-1", "削除に失敗した値は残る")
    }

    // MARK: - 読み取り

    private static func roundTripsJapaneseValues() {
        for value in ["日本語のトークン🎵", "が", "か\u{3099}", ""] {
            expect(Keychain.set(value, for: account), "保存に失敗: \(value)")
            // `==` は正規等価なので、合成済みと結合文字の違いも見えるようバイト列で比べる。
            expect(Keychain.get(account).map { Data($0.utf8) } == Data(value.utf8), "値が変わった: \(value)")
        }
        let query = SecurityStub.calls.last { $0.function == .copy }?.query
        expect(query?[kSecReturnData as String] == .flag(true), "値の本体を要求する")
        expect(query?[kSecMatchLimit as String] == .text(kSecMatchLimitOne as String), "1 件だけを要求する")
    }

    private static func rejectsCorruptData() {
        expect(Keychain.set("token-1", for: account), "準備の保存に失敗")
        SecurityStub.corrupt(account: account, with: Data([0xFF, 0xFE, 0x80]))
        expect(Keychain.get(account) == nil, "UTF-8 でない値は読まない")
        expect(Keychain.set("token-2", for: account) && Keychain.get(account) == "token-2", "上書きで回復できる")
    }

    // MARK: - 削除

    private static func removesWhenValueIsNil() {
        expect(Keychain.set("token-1", for: account), "準備の保存に失敗")
        SecurityStub.clearCalls()
        expect(Keychain.set(nil, for: account), "nil の保存は削除として成功する")
        let calls = SecurityStub.calls
        expect(calls.map(\.function) == [.delete], "nil の保存は削除だけを行う")
        expect(Set(calls[0].query.keys) == identity, "削除の対象は 3 つの属性だけで特定する")
        expect(Keychain.get(account) == nil && SecurityStub.itemCount == 0, "値が残らない")
    }

    private static func removesTwice() {
        expect(Keychain.set("token-1", for: account), "準備の保存に失敗")
        SecurityStub.clearCalls()
        expect(Keychain.remove(account), "1 回目の削除に成功する")
        expect(Keychain.remove(account), "既に無い値の削除も成功とみなす")
        expect(SecurityStub.calls.map(\.status) == [errSecSuccess, errSecItemNotFound], "2 回目は値がない")
    }

    private static func isolatesAccounts() {
        expect(Keychain.set("first", for: "a") && Keychain.set("second", for: "b"), "準備の保存に失敗")
        expect(Keychain.get("a") == "first" && Keychain.get("b") == "second", "アカウントごとに値を持つ")
        expect(Keychain.set("third", for: "a") && Keychain.get("b") == "second", "更新が他へ及ばない")
        expect(Keychain.remove("a"), "削除に失敗")
        expect(Keychain.get("a") == nil && Keychain.get("b") == "second", "削除が他へ及ばない")
    }

    /// アプリが実際に使う入口も、成否を落とさずに同じ処理へ届く。
    private static func forwardsThroughTokenStorage() {
        let storage = KeychainTokenStorage()
        expect(storage.set("token-1", for: account) && storage.get(account) == "token-1", "保存と読み取り")
        SecurityStub.force(errSecInteractionNotAllowed, for: .update)
        expect(!storage.set("token-2", for: account), "保存の失敗を伝える")
        expect(storage.remove(account) && storage.get(account) == nil, "削除")
    }
}

// MARK: - Security の代役

// 同じモジュールの宣言は取り込んだものより優先されるので、`Keychain` からの呼び出しはすべてここへ届く。

nonisolated func SecItemUpdate(_ query: CFDictionary, _ attributesToUpdate: CFDictionary) -> OSStatus {
    SecurityStub.perform(.update, query, attributesToUpdate).status
}

nonisolated func SecItemAdd(_ attributes: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
    SecurityStub.perform(.add, attributes).status
}

nonisolated func SecItemCopyMatching(
    _ query: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?
) -> OSStatus {
    let (status, data) = SecurityStub.perform(.copy, query)
    if let data { result?.pointee = data as CFData }
    return status
}

nonisolated func SecItemDelete(_ query: CFDictionary) -> OSStatus {
    SecurityStub.perform(.delete, query).status
}

/// プロセス内だけの Keychain。実物と同じく、種類・サービス・アカウントの組で項目を見分ける。
private nonisolated enum SecurityStub {
    enum Function: Hashable {
        case update
        case add
        case copy
        case delete
    }

    /// 渡された値を比較できる形に写したもの。想定外の型は黙って捨てずに失敗にする。
    enum Value: Hashable {
        case text(String)
        case data(Data)
        case flag(Bool)
    }

    struct Call {
        let function: Function
        let query: [String: Value]
        let attributes: [String: Value]
        let status: OSStatus
    }

    private struct State {
        var items: [[Value]: Data] = [:]
        var forced: [Function: OSStatus] = [:]
        var calls: [Call] = []
    }

    private static let state = Mutex(State())

    static var calls: [Call] { state.withLock { $0.calls } }
    static var itemCount: Int { state.withLock { $0.items.count } }

    static func reset() { state.withLock { $0 = State() } }
    static func clearCalls() { state.withLock { $0.calls = [] } }
    static func force(_ status: OSStatus?, for function: Function) { state.withLock { $0.forced[function] = status } }

    static func corrupt(account: String, with data: Data) {
        state.withLock { state in
            for key in state.items.keys where key.contains(.text(account)) { state.items[key] = data }
        }
    }

    static func perform(
        _ function: Function, _ query: CFDictionary, _ attributes: CFDictionary = [:] as CFDictionary
    ) -> (status: OSStatus, data: Data?) {
        let query = convert(query)
        let attributes = convert(attributes)
        let key = [kSecClass, kSecAttrService, kSecAttrAccount].map { name -> Value in
            guard let value = query[name as String] else { fail("項目を特定する属性がない: \(name)", line: #line) }
            return value
        }
        return state.withLock { state in
            let status = state.forced[function] ?? apply(function, key, query, attributes, to: &state.items)
            state.calls.append(Call(function: function, query: query, attributes: attributes, status: status))
            return (status, function == .copy && status == errSecSuccess ? state.items[key] : nil)
        }
    }

    private static func apply(
        _ function: Function, _ key: [Value], _ query: [String: Value], _ attributes: [String: Value],
        to items: inout [[Value]: Data]
    ) -> OSStatus {
        let exists = items[key] != nil
        switch function {
        case .add:
            guard !exists else { return errSecDuplicateItem }
            guard case .data(let data)? = query[kSecValueData as String] else { return errSecParam }
            items[key] = data
        case .update:
            guard exists else { return errSecItemNotFound }
            guard case .data(let data)? = attributes[kSecValueData as String] else { return errSecParam }
            items[key] = data
        case .copy:
            guard exists else { return errSecItemNotFound }
        case .delete:
            guard items.removeValue(forKey: key) != nil else { return errSecItemNotFound }
        }
        return errSecSuccess
    }

    private static func convert(_ dictionary: CFDictionary) -> [String: Value] {
        guard let values = dictionary as? [String: Any] else { fail("辞書を読めない", line: #line) }
        return values.mapValues { value in
            switch value {
            case let text as String: .text(text)
            case let data as Data: .data(data)
            case let flag as Bool: .flag(flag)
            default: fail("想定外の値: \(value)", line: #line)
            }
        }
    }
}

// 最適化ビルドでも検証が消えないよう、`assert` を使わずに終了コードで失敗を伝える。
private nonisolated func expect(_ condition: Bool, _ message: String, line: UInt = #line) {
    guard condition else { fail(message, line: line) }
}

private nonisolated func fail(_ message: String, line: UInt) -> Never {
    FileHandle.standardError.write(Data("KeychainTests:\(line) failed: \(message)\n".utf8))
    exit(1)
}
