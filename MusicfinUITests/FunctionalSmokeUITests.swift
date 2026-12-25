import UIKit
import XCTest

/// 主要な操作が通ることを、代役サーバー相手に毎回同じ結果で確かめる。
/// 撮影テストと違い実サーバーにも前回のログイン状態にも依存しない。
final class FunctionalSmokeUITests: XCTestCase {
    private var server: StubJellyfinServer!
    private var serverURL = ""
    // クラスを MainActor にすると XCTestCase の nonisolated な override と衝突するので、メソッド側に付ける。
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        let server = try StubJellyfinServer()
        serverURL = try server.start()
        self.server = server
    }

    override func tearDownWithError() throws {
        server?.stop()
        server = nil
    }

    // MARK: - テスト

    @MainActor
    func testLoginFailureAndSuccess() throws {
        try launchApp()
        let error = element("login.error")

        connect(to: "ftp://invalid.example")
        require(error, "http 以外の URL を受け付けた")

        connect(to: serverURL)
        require(element("login.username"), "代役サーバーに接続できなかった")

        signIn(password: "wrong-password")
        require(error, "誤ったパスワードのエラーが出なかった")

        signIn(password: StubJellyfinServer.password)
        requireHome()
    }

    @MainActor
    func testPlayAlbumMiniPlayerAndFullPlayer() throws {
        try launchApp()
        signInToStub()
        playStubAlbum()
        openFullPlayer()

        let title = element("nowplaying.title")
        require(title, "フルプレイヤーが開かなかった")
        XCTAssertEqual(title.label, StubJellyfinServer.firstTrackName)
        requirePlaybackProgress()

        let pause = playerButton("Pause")
        require(pause, "再生中の操作が出なかった")
        pause.tap()
        require(playerButton("Play"), "一時停止にならなかった")
    }

    @MainActor
    func testPlaybackErrorBannerRetryAndDismiss() throws {
        server.shouldFailAudio = true
        try launchApp()
        signInToStub()
        playStubAlbum()
        openFullPlayer()

        let banner = element("playback.error.banner")
        require(banner, "再生の失敗が表示されなかった")
        element("playback.error.dismiss").tap()
        XCTAssertTrue(banner.waitForNonExistence(timeout: 10), "エラーを閉じられなかった")

        let play = playerButton("Play")
        require(play, "失敗後に再生ボタンへ戻らなかった")
        play.tap()
        require(banner, "失敗が再び表示されなかった")

        server.shouldFailAudio = false
        element("playback.error.retry").tap()
        XCTAssertTrue(banner.waitForNonExistence(timeout: 10), "再試行してもエラーが残った")
        require(playerButton("Pause"), "再試行で再生が始まらなかった")
        requirePlaybackProgress()
    }

    @MainActor
    func testSearchEmptyErrorRetryAndResults() throws {
        try launchApp()
        signInToStub()
        let tab = app.tabBars.buttons["Search"]
        require(tab, "検索タブが無い")
        tab.tap()

        // 検索欄は先頭を大文字にするので、初めから大文字で始めて入力の照合を成立させる。
        search("Zzznomatch")
        require(element("search.empty"), "該当なしが表示されなかった")

        server.shouldFailSearch = true
        clearSearch()
        search("Stub")
        require(element("search.error"), "検索の失敗が表示されなかった")

        server.shouldFailSearch = false
        let retry = app.buttons["Try Again"].firstMatch
        require(retry, "再試行ボタンが無い")
        retry.tap()
        require(element("search.result.Audio.\(StubJellyfinServer.firstTrackID)"), "再試行後に結果が出なかった")
    }

    @MainActor
    func testSignOutReturnsToLogin() throws {
        try launchApp()
        signInToStub()
        app.buttons["Account"].firstMatch.tap()

        let signOut = element("account.sign-out")
        require(signOut, "ログアウトが無い")
        if !signOut.isHittable { app.swipeUp() }
        signOut.tap()

        // 確認ダイアログの同名ボタンは、入口の識別子を除いて選ぶ。
        let confirm = app.buttons.matching(
            NSPredicate(format: "label == %@ AND identifier != %@", "Sign Out", "account.sign-out")
        ).firstMatch
        require(confirm, "確認ダイアログが出なかった")
        confirm.tap()

        require(element("login.connect"), "ログイン画面へ戻らなかった")
    }

    // MARK: - 操作

    @MainActor
    private func launchApp() throws {
        // iPad は sidebar の構成が違うので、この手順は iPhone だけを対象にする。
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .phone, "iPhone の画面構成を前提にする")
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-UITestResetSession"]
        app.launch()
        // 代役へのログイン状態を残すと、後で走る撮影テストが止まったサーバーを見に行く。
        addTeardownBlock { @MainActor in
            let app = XCUIApplication()
            app.launchArguments = ["-UITestResetSession"]
            app.launch()
            app.terminate()
        }
    }

    @MainActor
    private func connect(to url: String) {
        enter(url, into: "login.server-url")
        element("login.connect").tap()
    }

    @MainActor
    private func signIn(password: String) {
        // パスワード欄とログインボタンはキーボードに隠れるので、タップせず return で欄の移動と送信を行う。
        // パスワードは試行のたびにアプリが消すので、打つ前に消す操作は要らない。
        enter(StubJellyfinServer.username + "\n", into: "login.username")
        element("login.password").typeText(password + "\n")
    }

    @MainActor
    private func signInToStub() {
        connect(to: serverURL)
        require(element("login.username"), "代役サーバーに接続できなかった")
        signIn(password: StubJellyfinServer.password)
        requireHome()
    }

    @MainActor
    private func requireHome() {
        let account = app.buttons["Account"].firstMatch
        require(account, "ホームに到達しなかった")
        // Simulator の設定によってはパスワード保存の確認が重なり、以降の操作を塞ぐ。
        let notNow = app.buttons["Not Now"].firstMatch
        if notNow.waitForExistence(timeout: 2) { notNow.tap() }
    }

    @MainActor
    private func playStubAlbum() {
        var card = element("home.top-pick.\(StubJellyfinServer.albumID)")
        if !card.waitForExistence(timeout: 20) {
            card = element("home.album.\(StubJellyfinServer.albumID)")
        }
        require(card, "代役のアルバムがホームに無い")
        card.tap()
        require(element("album.detail"), "アルバム詳細が開かなかった")

        // 収録曲を読み終えるまで再生ボタンは押せない。
        let play = element("album.play")
        require(play, "再生ボタンが無い")
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: play)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 20), .completed, "収録曲を読み込めなかった")
        play.tap()
    }

    @MainActor
    private func openFullPlayer() {
        let miniPlayer = element("miniplayer.open")
        require(miniPlayer, "ミニプレイヤーが出なかった")
        miniPlayer.tap()
    }

    /// 同じ名前のボタンがミニプレイヤーと詳細画面にもあるので、フルプレイヤーの側だけを選ぶ。
    @MainActor
    private func playerButton(_ label: String) -> XCUIElement {
        app.buttons.matching(
            NSPredicate(
                format: "label == %@ AND NOT (identifier IN %@)", label, ["miniplayer.play-pause", "album.play"])
        ).firstMatch
    }

    /// ボタンの表示は再生の意図だけで切り替わるので、音が進んでいることは再生位置で確かめる。
    @MainActor
    private func requirePlaybackProgress() {
        let position = app.descendants(matching: .any).matching(
            NSPredicate(format: "label == %@", "Playback Position")
        ).firstMatch
        require(position, "再生位置が無い")
        // 途中の位置で止まっていても 0:00 ではなくなるので、読めた値どうしを比べて進みを確かめる。
        guard let first = waitForElapsedSeconds(of: position, where: { _ in true }) else {
            XCTFail("再生位置を時刻として読めなかった")
            return
        }
        XCTAssertNotNil(
            waitForElapsedSeconds(of: position, where: { $0 > first }), "再生位置が \(first) 秒から進まなかった")
    }

    /// 条件を満たす再生位置が読めるまで待つ。時間内に読めなければ nil。
    @MainActor
    private func waitForElapsedSeconds(of element: XCUIElement, where isAccepted: (Int) -> Bool) -> Int? {
        let deadline = Date(timeIntervalSinceNow: 20)
        repeat {
            // 消えた要素の value を読むとその場で失敗になり、待ち続けられない。
            if element.exists, let seconds = Self.elapsedSeconds(element.value as? String), isAccepted(seconds) {
                return seconds
            }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.25))
        } while Date() < deadline
        return nil
    }

    /// `M:SS` か `H:MM:SS` だけを秒に直す。長さが未確定のときの代替表記などは nil にして、進んだと数えない。
    private static func elapsedSeconds(_ label: String?) -> Int? {
        guard let label, label.wholeMatch(of: /(\d+:[0-5]\d|\d+):[0-5]\d/) != nil else { return nil }
        return label.split(separator: ":").compactMap { Int($0) }.reduce(0) { $0 * 60 + $1 }
    }

    // MARK: - 入力

    @MainActor
    private func enter(_ text: String, into identifier: String) {
        let field = element(identifier)
        require(field, "\(identifier) が無い")
        // 前の入力が残っていても末尾から消せるよう、右端を触ってカーソルを置く。
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        dismissKeyboardTutorial()
        let current = enteredText(of: field)
        if !current.isEmpty {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        field.typeText(text)
    }

    @MainActor
    private func search(_ term: String) {
        let field = app.searchFields.firstMatch
        require(field, "検索欄が無い")
        // 1 文字目で結果一覧へ切り替わると焦点が外れて残りが落ちるため、足りない分を打ち足す。
        for _ in 0..<term.count {
            let current = enteredText(of: field)
            guard current != term, term.hasPrefix(current) else { break }
            field.tap()
            dismissKeyboardTutorial()
            field.typeText(String(term.dropFirst(current.count)))
        }
        XCTAssertEqual(enteredText(of: field), term, "検索語を入力できなかった")
    }

    @MainActor
    private func clearSearch() {
        let field = app.searchFields.firstMatch
        field.tap()
        let clear = app.buttons["Clear text"].firstMatch
        require(clear, "検索欄を消せない")
        clear.tap()
    }

    /// 未入力の欄は placeholder が value に出るので、空として扱う。
    @MainActor
    private func enteredText(of field: XCUIElement) -> String {
        guard let value = field.value as? String, value != field.placeholderValue else { return "" }
        return value
    }

    /// 初回の Simulator に出るキーボードの説明は、閉じないと入力が届かない。
    @MainActor
    private func dismissKeyboardTutorial() {
        let button = app.buttons["Continue"]
        if button.exists { button.tap() }
    }

    // MARK: - 照会

    @MainActor
    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    private func require(
        _ element: XCUIElement, _ message: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertTrue(element.waitForExistence(timeout: 20), message, file: file, line: line)
    }
}
