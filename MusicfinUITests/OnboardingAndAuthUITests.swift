import XCTest

/// 初めて使う人がつまずきやすい、つながらない接続先と空のサーバーで、理由が分かり先へ進めることを確かめる。
final class OnboardingAndAuthUITests: StubUITestCase {
    // MARK: - 接続先

    @MainActor
    func testUnreachableServerShowsErrorAndRecoversOnValidServer() throws {
        // 使い終えたポートは他のプロセスに再利用され得る。1 番は特権ポートで、待ち受ける相手がまず居ない。
        let unreachable = "http://127.0.0.1:1"
        try launchApp()
        connect(to: unreachable)

        require(element("jellyfin.login.error"), "つながらない接続先のエラーが出なかった")
        requireServerStep(keeping: unreachable)
        // 遮断の案内は https への変更を促すもので、相手が応答しないだけのときに出すと誤解させる。
        XCTAssertFalse(app.alerts.firstMatch.exists, "応答が無いだけで遮断の案内が出た")

        signInToStub()
    }

    @MainActor
    func testNonLocalPlainHTTPShowsATSGuidanceOrError() throws {
        // 送信前に iOS が止めるので、実在しないホストでも外部への通信や名前解決の結果に左右されない。
        let insecure = "http://jellyfin.example.com"
        try launchApp()
        connect(to: insecure)

        let alert = app.alerts.firstMatch
        require(alert, "暗号化されていない接続の案内が出なかった")
        let guidance =
            "iOS blocked the unencrypted connection. "
            + "Use an https:// address, a .local hostname, or a local IP address."
        require(alert.staticTexts[guidance], "どのアドレスなら使えるのかが示されなかった")
        alert.buttons["Close"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: Self.timeout), "案内を閉じられなかった")

        require(element("jellyfin.login.error"), "案内を閉じると失敗したことが分からなくなった")
        requireServerStep(keeping: insecure)

        signInToStub()
    }

    // MARK: - 空のサーバー

    @MainActor
    func testEmptyLibraryOnboardingShowsEmptyStatesCleanly() throws {
        server.isEmptyLibrary = true
        try launchApp()
        signInToStub()
        requireEmptyState("No Music Yet")
        XCTAssertFalse(element("home.error").exists, "空なだけでホームの取得に失敗したと表示された")

        selectTab("Library")
        openLibrary("albums")
        requireEmptyState("No Albums")
        let back = app.navigationBars.buttons.firstMatch
        waitUntil("戻るボタンを押せない") { back.exists && back.isHittable }
        back.tap()

        openLibrary("songs")
        requireEmptyState("No Songs")
        XCTAssertFalse(element("songs.error").exists, "空なだけで曲の取得に失敗したと表示された")
    }

    // MARK: - 補助

    /// 失敗しても先の手順へ進まず、打った内容を直してやり直せる状態に居ること。
    @MainActor
    private func requireServerStep(
        keeping url: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        let field = app.textFields["jellyfin.login.server-url"].firstMatch
        require(field, "接続先の入力に留まらなかった", file: file, line: line)
        XCTAssertEqual(enteredText(of: field), url, "打った接続先が消えた", file: file, line: line)
        XCTAssertFalse(
            element("jellyfin.login.username").exists, "つながっていないのにログインへ進んだ", file: file, line: line)
    }

    @MainActor
    private func openLibrary(_ route: String) {
        let entry = element("library.\(route)")
        require(entry, "\(route) の入口が無い")
        waitUntil("\(route) の入口を押せない") { entry.isHittable }
        entry.tap()
    }

    /// 空の案内に、読み込み中や失敗の表示が重なって残らないことまで確かめる。
    @MainActor
    private func requireEmptyState(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
        require(app.staticTexts[title], "「\(title)」が出なかった", file: file, line: line)
        // 引いて更新する一覧は、止まった回転表示を隠したまま持つことがあるので、有無ではなく見えているかで判断する。
        waitUntil("読み込み中の表示が残った", file: file, line: line) {
            self.app.activityIndicators.allElementsBoundByIndex.allSatisfy { !$0.isHittable }
        }
        XCTAssertFalse(app.buttons["Try Again"].exists, "空なだけで失敗の表示が出た", file: file, line: line)
    }
}
