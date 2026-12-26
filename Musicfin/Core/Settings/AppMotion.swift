import Foundation

/// UI テストでは繰り返しアニメーションが XCUITest の待機を終わらせず、操作が極端に遅くなる。
/// 隔離セッションのときだけ動きを止め、画面の内容と操作の検証はそのまま行う。
nonisolated enum AppMotion {
    static var isReduced: Bool {
        ProcessInfo.processInfo.arguments.contains("-UITestIsolatedSession")
    }
}
