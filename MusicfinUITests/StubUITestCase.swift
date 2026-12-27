import UIKit
import XCTest

/// 代役サーバーを相手にする iPhone の UI テストの土台。起動・ログイン・再生までの手順と待ち方を共有する。
class StubUITestCase: XCTestCase {
    /// 混み合った CI でも足りる上限。条件が整えばすぐ進むので、長くしても成功時の所要は変わらない。
    static let timeout: TimeInterval = 40

    /// 蔵書の規模。負荷を測るクラスだけが上書きする。
    class var datasetPreset: StubJellyfinServer.DatasetPreset { .compact }

    private(set) var server: StubJellyfinServer!
    private(set) var serverURL = ""
    private var didCheckKeyboardTutorial = false
    // クラスを MainActor にすると XCTestCase の nonisolated な override と衝突するので、メソッド側に付ける。
    private(set) var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        let server = try StubJellyfinServer(preset: Self.datasetPreset)
        serverURL = try server.start()
        self.server = server
    }

    override func tearDownWithError() throws {
        server?.stop()
        server = nil
    }

    // MARK: - 操作

    @MainActor
    func launchApp(keepingStorage: Bool = false, realPlayback: Bool = false) throws {
        // iPad は sidebar の構成が違うので、この手順は iPhone だけを対象にする。
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .phone, "iPhone の画面構成を前提にする")
        app = XCUIApplication()
        // 端末に残る実際のログイン状態を読みも消しもしないよう、アプリ側の保存先を丸ごと差し替える。
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-UITestIsolatedSession"]
        if keepingStorage { app.launchArguments.append("-UITestKeepStorage") }
        // 隔離セッションは時計で進む代役の再生器を使うので、実物で鳴らすテストだけが明示する。
        if realPlayback { app.launchArguments.append("-UITestRealPlayback") }
        app.launch()
    }

    @MainActor
    func connect(to url: String) {
        enter(url, into: "jellyfin.login.server-url")
        // 欄を消した間は接続ボタンが無効になる。打ち終えた直後だと、戻る前のタップが捨てられる。
        // descendants(.any) はキーボード表示中の iOS 27 Simulator でスナップショット取得がタイムアウトしやすいため型付きで引く。
        let field = app.textFields["jellyfin.login.server-url"].firstMatch
        let button = app.buttons["jellyfin.login.continue"].firstMatch
        waitUntil("接続先を入力できなかった") { self.enteredText(of: field) == url && button.isEnabled }
        button.tap()
    }

    @MainActor
    func signIn(password: String) {
        // パスワード欄とログインボタンはキーボードに隠れるので、タップせず return で欄の移動と送信を行う。
        enter(StubJellyfinServer.username + "\n", into: "jellyfin.login.username")
        // 失敗してもパスワードは欄に残るので、打つ前に消す。
        let secureField = app.secureTextFields["jellyfin.login.password"].firstMatch
        let field = secureField.exists ? secureField : element("jellyfin.login.password")
        // 遅い VM では return によるフォーカス移動が遅れるため、届いていなければ押し直して待つ。
        if !waitForKeyboardFocus(field, timeout: 5) {
            ensureKeyboardFocus(field)
        }
        let stale = String(repeating: XCUIKeyboardKey.delete.rawValue, count: enteredText(of: field).count)
        // 欄の読み取り中にキーボードの接続が切れて焦点が外れることがあるので、打つ直前に確かめ直す。
        ensureKeyboardFocus(field)
        field.typeText(stale + password + "\n")
    }

    @MainActor
    func signInToStub() {
        connect(to: serverURL)
        require(element("jellyfin.login.username"), "代役サーバーに接続できなかった")
        signIn(password: StubJellyfinServer.password)
        requireHome()
    }

    @MainActor
    func requireHome() {
        let account = app.buttons["Account"].firstMatch
        require(account, "ホームに到達しなかった")
        // Simulator の設定によってはパスワード保存の確認が重なり、以降の操作を塞ぐ。
        let notNow = app.buttons["Not Now"].firstMatch
        if notNow.waitForExistence(timeout: 2) { notNow.tap() }
    }

    @MainActor
    func openStubAlbum() {
        var card = element("home.top-pick.\(StubJellyfinServer.albumID)")
        if !card.waitForExistence(timeout: Self.timeout) {
            card = element("home.album.\(StubJellyfinServer.albumID)")
        }
        require(card, "代役のアルバムがホームに無い")
        card.tap()
        require(element("album.detail"), "アルバム詳細が開かなかった")
    }

    @MainActor
    func playStubAlbum() {
        openStubAlbum()
        // 収録曲を読み終えるまで再生ボタンは押せない。
        let play = element("album.play")
        require(play, "再生ボタンが無い")
        waitUntil("収録曲を読み込めなかった") { play.isEnabled }
        play.tap()
    }

    @MainActor
    func openFullPlayer() {
        let miniPlayer = element("miniplayer.open")
        require(miniPlayer, "ミニプレイヤーが出なかった")
        waitUntil("ミニプレイヤーを押せない") { miniPlayer.isHittable }
        miniPlayer.tap()
    }

    /// 同じ名前のボタンがミニプレイヤーと詳細画面にもあるので、フルプレイヤーの側だけを選ぶ。
    @MainActor
    func playerButton(_ label: String) -> XCUIElement {
        app.buttons.matching(
            NSPredicate(
                format: "label == %@ AND NOT (identifier IN %@)", label, ["miniplayer.play-pause", "album.play"])
        ).firstMatch
    }

    /// ボタンの表示は再生の意図だけで切り替わるので、音が進んでいることは再生位置で確かめる。
    @MainActor
    func requirePlaybackProgress() {
        require(playbackPosition, "再生位置が無い")
        // 途中の位置で止まっていても 0:00 ではなくなるので、読めた値どうしを比べて進みを確かめる。
        var first: Int?
        waitUntil("再生位置が進まなかった") {
            guard let seconds = self.playbackSeconds() else { return false }
            guard let start = first else {
                first = seconds
                return false
            }
            return seconds > start
        }
    }

    /// 画面に出ている再生位置の秒数。読めないときは nil。
    @MainActor
    func playbackSeconds() -> Int? {
        let position = playbackPosition
        // 消えた要素の value を読むとその場で失敗になり、待ち続けられない。
        guard position.exists else { return nil }
        return Self.elapsedSeconds(position.value as? String)
    }

    @MainActor private var playbackPosition: XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Playback Position")).firstMatch
    }

    /// `M:SS` か `H:MM:SS` だけを秒に直す。長さが未確定のときの代替表記などは nil にして、進んだと数えない。
    private static func elapsedSeconds(_ label: String?) -> Int? {
        guard let label, label.wholeMatch(of: /(\d+:[0-5]\d|\d+):[0-5]\d/) != nil else { return nil }
        return label.split(separator: ":").compactMap { Int($0) }.reduce(0) { $0 * 60 + $1 }
    }

    /// 一覧の中身へ操作を吸われないよう、上端のグラバーを掴んで下まで引く。
    @MainActor
    func closeFullPlayer() {
        let title = element("nowplaying.title")
        // 引く途中でシステムに取り消されることがあるので、閉じなかったときだけやり直す。
        for _ in 0..<3 where title.exists {
            let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08))
            top.press(
                forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)))
            if title.waitForNonExistence(timeout: 5) { break }
        }
        XCTAssertFalse(title.exists, "フルプレイヤーを閉じられなかった")
    }

    /// iOS 26 のタブバーは、下へ送った後と検索タブの間は、いまのタブだけに畳まれる。
    @MainActor
    func selectTab(_ title: String) {
        let tab = app.tabBars.buttons[title]
        if !tab.exists {
            // 検索欄の「閉じる」は語を消すだけで、タブバーは畳まれたまま残る。
            let close = app.buttons["Close"].firstMatch
            if close.exists { close.tap() }
            // 残った 1 つを押すと、検索の前にいたタブへ戻って全部のタブが並ぶ。
            if !tab.exists { app.tabBars.buttons.firstMatch.tap() }
        }
        require(tab, "\(title) タブが無い")
        tab.tap()
    }

    // MARK: - メニュー

    @MainActor
    func chooseMenuItem(_ label: String, from identifier: String) {
        let (_, item) = openMenu(identifier, showing: label)
        item.tap()
        XCTAssertTrue(item.waitForNonExistence(timeout: Self.timeout), "メニューが閉じなかった")
    }

    /// 項目を選ばずに、いま出ている名前だけを確かめる。
    @MainActor
    func requireMenuItem(_ label: String, in identifier: String) {
        let (_, item) = openMenu(identifier, showing: label)
        // 画面の余白を押すと検索欄など別の操作へ当たることがあるため、操作の無いナビゲーションバーを押して閉じる。
        app.navigationBars.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(item.waitForNonExistence(timeout: Self.timeout), "メニューが閉じなかった")
    }

    @MainActor
    private func openMenu(
        _ identifier: String, showing label: String
    ) -> (menu: XCUIElement, item: XCUIElement) {
        let menu = element(identifier)
        require(menu, "\(identifier) が無い")
        waitUntil("\(identifier) を押せない") { menu.isHittable }
        menu.tap()
        let item = app.buttons[label].firstMatch
        require(item, "\(identifier) に「\(label)」が無い")
        return (menu, item)
    }

    // MARK: - 入力

    @MainActor
    func enter(_ text: String, into identifier: String) {
        // キーボード表示中の全要素走査を避けるため、まず TextField / SecureTextField として直接引く。
        let textField = app.textFields[identifier].firstMatch
        let field: XCUIElement
        if textField.waitForExistence(timeout: 5) {
            field = textField
        } else {
            let secureField = app.secureTextFields[identifier].firstMatch
            field = secureField.exists ? secureField : element(identifier)
            require(field, "\(identifier) が無い")
        }
        ensureKeyboardFocus(field)
        if !enteredText(of: field).isEmpty {
            clearField(field)
        }
        // 欄の読み取りや消去の間に焦点が外れることがあるので、打つ直前に確かめ直す。
        ensureKeyboardFocus(field)
        field.typeText(text)
    }

    @MainActor
    private func clearField(_ field: XCUIElement) {
        for _ in 0..<2 {
            let current = enteredText(of: field)
            guard !current.isEmpty else { return }
            // 右寄りを触ってカーソルを末尾へ置く。サーバー欄では消去ボタンに当たり、その場合も空になる。
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
            let remaining = enteredText(of: field)
            guard !remaining.isEmpty else { return }
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: remaining.count))
        }
    }

    @MainActor
    private func ensureKeyboardFocus(_ field: XCUIElement) {
        // 画面遷移直後は一時的に hasKeyboardFocus が true でもキーボードが出ていないことがあるため、両方そろったときだけ省略する。
        if hasKeyboardFocus(field), app.keyboards.firstMatch.exists { return }
        field.tap()
        dismissKeyboardTutorial()
        if waitForKeyboardFocus(field, timeout: 5) { return }
        // 遅い VM では最初のタップが遷移アニメーションに吸われることがあるため、押し直して待つ。
        field.tap()
        dismissKeyboardTutorial()
        if waitForKeyboardFocus(field, timeout: 10) { return }
        field.tap()
        _ = waitForKeyboardFocus(field, timeout: Self.timeout)
    }

    @MainActor
    private func hasKeyboardFocus(_ field: XCUIElement) -> Bool {
        NSPredicate(format: "hasKeyboardFocus == true").evaluate(with: field)
    }

    @MainActor
    private func waitForKeyboardFocus(_ field: XCUIElement, timeout: TimeInterval) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: field)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    @MainActor
    func search(_ term: String) {
        let field = app.searchFields.firstMatch
        require(field, "検索欄が無い")
        // 1 文字目で結果一覧へ切り替わると焦点が外れて残りが落ちるため、足りない分を打ち足す。
        for _ in 0..<term.count {
            let current = enteredText(of: field)
            guard current != term, term.hasPrefix(current) else { break }
            ensureKeyboardFocus(field)
            field.typeText(String(term.dropFirst(current.count)))
            // 入力の反映が遅い環境では、打ち足す前に読んだ古い値のまま同じ語を重ねてしまう。
            waitUntil("検索語が入力欄へ反映されなかった") { self.enteredText(of: field) != current }
        }
        XCTAssertEqual(enteredText(of: field), term, "検索語を入力できなかった")
    }

    /// 検索を確定してキーボードを下げる。出たままだとミニプレイヤーとタブバーが隠れる。
    @MainActor
    func submitSearch() {
        let field = app.searchFields.firstMatch
        ensureKeyboardFocus(field)
        field.typeText("\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: Self.timeout), "キーボードが残った")
    }

    @MainActor
    func clearSearch() {
        let field = app.searchFields.firstMatch
        field.tap()
        let clear = app.buttons["Clear text"].firstMatch
        require(clear, "検索欄を消せない")
        clear.tap()
    }

    /// 未入力の欄は placeholder が value に出るので、空として扱う。
    @MainActor
    func enteredText(of field: XCUIElement) -> String {
        guard let value = field.value as? String, value != field.placeholderValue else { return "" }
        return value
    }

    /// 初回の Simulator に出るキーボードの説明は、閉じないと入力が届かない。
    @MainActor
    func dismissKeyboardTutorial() {
        guard !didCheckKeyboardTutorial else { return }
        didCheckKeyboardTutorial = true
        let button = app.keyboardTutorialButton
        if button.exists { button.tap() }
    }

    // MARK: - 照会

    @MainActor
    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    func require(
        _ element: XCUIElement, _ message: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertTrue(element.waitForExistence(timeout: Self.timeout), message, file: file, line: line)
    }

    /// 要素の有無だけでは表せない条件を待つ。固定時間は待たず、成り立った時点で先へ進む。
    @MainActor
    func waitUntil(
        _ message: String, file: StaticString = #filePath, line: UInt = #line,
        _ condition: @escaping @MainActor () -> Bool
    ) {
        // XCTest は待機中の判定をメインスレッドの run loop から呼ぶ。
        let predicate = NSPredicate { _, _ in MainActor.assumeIsolated { condition() } }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: nil)
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectation], timeout: Self.timeout), .completed, message, file: file, line: line)
    }
}

extension XCUIApplication {
    /// キーボードの説明を閉じるボタン。ログイン画面の接続ボタンと入力欄の return も同じ文言になり得るので、
    /// 説明の画面の中を先に探し、見つからなければ文言で引いて識別子で両者を除く。
    @MainActor var keyboardTutorialButton: XCUIElement {
        let introduction = descendants(matching: .any).matching(identifier: "UIContinuousPathIntroductionView")
            .firstMatch.buttons.firstMatch
        if introduction.exists { return introduction }
        return buttons.matching(
            NSPredicate(
                format: "label IN %@ AND NOT (identifier IN %@)",
                ["Continue", "続ける"], ["jellyfin.login.continue", "Continue"])
        ).firstMatch
    }
}
