import XCTest

/// Covers the login/register surface: keyboard dismissal on background tap,
/// and the register-first-then-code flow ordering.
final class CloudLoginUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launchLoginScreen() -> XCUIApplication {
        let app = launchApp(
            language: "zh-Hans",
            locale: "zh_CN",
            additionalArguments: ["-ui-testing", "-ui-require-login"]
        )
        return app
    }

    func testTappingBlankAreaDismissesKeyboard() {
        let app = launchLoginScreen()

        let email = app.textFields["邮箱"]
        XCTAssertTrue(email.waitForExistence(timeout: 4), app.debugDescription)
        email.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3), "Tapping the field must raise the keyboard")

        // Tap the blank header area above the form; the keyboard must collapse.
        let header = app.staticTexts["登录 Everly"]
        XCTAssertTrue(header.waitForExistence(timeout: 2))
        header.tap()
        XCTAssertTrue(
            app.keyboards.firstMatch.waitForNonExistence(timeout: 3),
            "Tapping blank space outside the form should dismiss the keyboard"
        )
    }

    func testRegisterFormShowsCodeFieldOnlyAfterRegistration() {
        let app = launchLoginScreen()

        // Enter the register tab through the "没有账号？注册" entry.
        let registerEntry = app.buttons["没有账号？注册"].firstMatch
        XCTAssertTrue(registerEntry.waitForExistence(timeout: 4), app.debugDescription)
        registerEntry.tap()
        XCTAssertTrue(app.staticTexts["注册账号"].waitForExistence(timeout: 3))

        // Before registration the verification-code field must not exist.
        XCTAssertFalse(
            app.textFields["邮件中的 6 位验证码"].exists,
            "The code field should stay hidden until the register request succeeds"
        )
        XCTAssertTrue(app.buttons["注册"].waitForExistence(timeout: 2))
    }

    private func launchApp(
        language: String,
        locale: String,
        additionalArguments: [String] = []
    ) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += [
            "-ui-testing",
            "-AppleLanguages", "(\(language))",
            "-AppleLocale", locale
        ]
        app.launchArguments += additionalArguments
        app.launch()
        return app
    }
}
