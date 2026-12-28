import Foundation

/// UI テストでは繰り返しアニメーションが XCUITest の待機を終わらせず、操作が極端に遅くなる。
/// 隔離セッションのときだけ動きを止め、画面の内容と操作の検証はそのまま行う。
/// 配布版は起動引数で挙動が変わらないように、常に `false` を返す。
nonisolated enum AppMotion {
    static var isReduced: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-UITestIsolatedSession")
        #else
        return false
        #endif
    }
}
