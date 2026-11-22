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
            additionalArguments: ["-ui-require-login"]
        )
        return app
    }

    func testTappingBlankAreaDismissesKeyboard() {
        let app = launchLoginScreen()

        let email = app.textFields["login.account"]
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

    func testRegisterButtonShowsValidationThenSubmitsWhileKeyboardIsOpen() {
        let app = launchLoginScreen()
        let registerEntry = app.buttons["没有账号？注册"]
        XCTAssertTrue(registerEntry.waitForExistence(timeout: 4))
        registerEntry.tap()

        let submit = app.buttons["注册"]
        XCTAssertTrue(submit.waitForExistence(timeout: 4))
        XCTAssertTrue(submit.isEnabled)
        submit.tap()
        XCTAssertTrue(app.staticTexts["请输入有效的邮箱地址。"].waitForExistence(timeout: 3))

        let email = app.textFields["邮箱"]
        email.tap()
        email.typeText("keyboard-regression@example.com")

        let password = app.secureTextFields["密码（至少 6 位）"]
        enterPassword(in: password, app: app)
        let confirm = app.secureTextFields["确认密码（再次输入密码）"]
        enterPassword(in: confirm, app: app)

        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.exists)
        let scroll = app.scrollViews.firstMatch
        if !submit.isHittable {
            // Start above the keyboard so the gesture scrolls the form itself.
            scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.82))
                .press(forDuration: 0.05, thenDragTo: scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)))
        }
        XCTAssertTrue(submit.isHittable)
        XCTAssertLessThanOrEqual(submit.frame.maxY, keyboard.frame.minY + 1)
        submit.tap()
        XCTAssertTrue(app.textFields["邮件中的 6 位验证码"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["keyboard-regression@example.com"].exists)
        XCTAssertFalse(password.exists)
    }

    /// Regression for the layout feedback loop that froze the app once the
    /// keyboard appeared on the register form, and for the half-applied
    /// avoidance that left content behind the keyboard: focusing each field
    /// in turn must keep the app responsive and the lowest field reachable.
    func testRegisterFormStaysResponsiveAndFullyAboveKeyboard() {
        let app = launchLoginScreen()

        let registerEntry = app.buttons["没有账号？注册"].firstMatch
        XCTAssertTrue(registerEntry.waitForExistence(timeout: 4), app.debugDescription)
        registerEntry.tap()

        let email = app.textFields["邮箱"]
        XCTAssertTrue(email.waitForExistence(timeout: 4), app.debugDescription)

        // Move from the email keyboard to the confirmation field while
        // editing, without relying on the optional system AutoFill prompt.
        email.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3), "The keyboard must appear for the email field")
        email.typeText("keyboard-regression@example.com")

        // A layout feedback loop would freeze the app before this tap.
        let confirm = app.secureTextFields["确认密码（再次输入密码）"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 2))
        confirm.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3), "Tapping a field after the keyboard cycled must raise it again without freezing")

        // The lowest field of the form must stay visible and hittable above
        // the keyboard: avoidance lifts the content by the full overlap.
        XCTAssertTrue(confirm.isHittable, "The lowest register field must clear the keyboard, not sit behind a leftover band")

        // Dismiss and re-focus: the second raise must not enter the layout
        // loop either.
        app.staticTexts["注册账号"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        confirm.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3), "Re-focusing after dismissal must raise the keyboard again without freezing")
    }

    /// Regression for the lost FocusState writes: the email field's return key
    /// must hand focus to the password field so the keyboard stays up.
    func testReturnKeyJumpsFocusToPasswordField() {
        let app = launchLoginScreen()

        let email = app.textFields["login.account"]
        XCTAssertTrue(email.waitForExistence(timeout: 4))
        email.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        email.typeText("focus-jump@example.com\n")
        XCTAssertTrue(
            app.keyboards.firstMatch.waitForExistence(timeout: 3),
            "Return must move focus to the password field and keep the keyboard up"
        )
    }

    func testCloudAccountLogoutUIDLoginAndColdLaunch() {
        let app = XCUIApplication()
        app.launchArguments += [
            "-ui-testing", "-ui-require-login", "-ui-require-adult-gate", "-ui-credential-fixture",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ]
        app.launchEnvironment["EVERLY_UI_GATE_FIXTURE"] = UUID().uuidString
        app.launch()

        signIn(app, account: "keyboard-regression@example.com")
        let confirm = app.buttons["adultGate.continue"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        let year = String(Calendar.current.component(.year, from: Date()))
        let yearWheel = app.pickerWheels.matching(NSPredicate(format: "value == %@", year)).firstMatch
        XCTAssertTrue(yearWheel.waitForExistence(timeout: 3), app.debugDescription)
        yearWheel.adjust(toPickerWheelValue: "1990")
        let declaration = app.switches["adultGate.declaration"]
        if !declaration.isHittable { app.swipeUp() }
        XCTAssertTrue(declaration.isHittable, app.debugDescription)
        declaration.tap()
        if !confirm.isHittable { app.swipeUp() }
        XCTAssertTrue(confirm.isHittable, app.debugDescription)
        confirm.tap()

        let drawer = app.buttons["navigation.open"].firstMatch
        XCTAssertTrue(drawer.waitForExistence(timeout: 5), app.debugDescription)
        drawer.tap()
        let profile = app.buttons["navigation.profile"]
        let profileReady = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true && hittable == true && enabled == true"),
            object: profile
        )
        XCTAssertEqual(XCTWaiter.wait(for: [profileReady], timeout: 5), .completed)
        profile.tap()
        let accountCard = app.buttons["profile.cloudAccount"]
        XCTAssertTrue(accountCard.waitForExistence(timeout: 5), app.debugDescription)
        accountCard.tap()
        XCTAssertTrue(app.staticTexts["cloudAccount.uid"].waitForExistence(timeout: 5))

        let logout = app.buttons["退出登录"].firstMatch
        app.swipeUp()
        XCTAssertTrue(logout.waitForExistence(timeout: 3))
        logout.tap()
        signIn(app, account: "1000000")
        XCTAssertTrue(drawer.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(accountCard.exists)
        XCTAssertFalse(confirm.exists)

        app.terminate()
        app.launch()
        let ageGate = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true"),
            object: confirm
        )
        ageGate.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [ageGate], timeout: 2), .completed)
        XCTAssertTrue(drawer.waitForExistence(timeout: 5), app.debugDescription)
    }

    func testSubscriptionStoreSeparatesPeriodsAndAllowsSameTierSwitch() {
        let app = XCUIApplication()
        app.launchArguments += [
            "-ui-testing", "-ui-require-login", "-ui-subscription-fixture", "-ui-credential-fixture",
            "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"
        ]
        app.launchEnvironment["EVERLY_UI_GATE_FIXTURE"] = UUID().uuidString
        app.launch()
        signIn(app, account: "keyboard-regression@example.com")

        let drawer = app.buttons["navigation.open"].firstMatch
        XCTAssertTrue(drawer.waitForExistence(timeout: 5))
        let sidebarCredits = app.descendants(matching: .any)["navigation.sidebarCredits"].firstMatch
        XCTAssertFalse(sidebarCredits.exists)
        drawer.tap()
        let profile = app.buttons["navigation.profile"]
        guard profile.waitForExistence(timeout: 5) else {
            XCTFail("Profile destination did not appear")
            return
        }
        XCTAssertTrue(profile.label.contains("UID 1000000"), profile.label)
        XCTAssertTrue(sidebarCredits.waitForExistence(timeout: 5))
        XCTAssertTrue(sidebarCredits.label.contains("剩余积分 200"), sidebarCredits.label)
        profile.tap()
        XCTAssertTrue(sidebarCredits.waitForNonExistence(timeout: 5))
        let account = app.buttons["profile.cloudAccount"]
        XCTAssertTrue(account.waitForExistence(timeout: 5))
        account.tap()
        let store = app.buttons["订阅与积分"].firstMatch
        XCTAssertTrue(store.waitForExistence(timeout: 5), app.debugDescription)
        store.tap()

        let base = app.buttons["subscription.plan.base"]
        let ultra = app.buttons["subscription.plan.ultra"]
        XCTAssertTrue(base.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(ultra.isHittable)
        XCTAssertTrue(base.label.contains("69"))
        XCTAssertTrue(base.label.contains("当前订阅"))
        XCTAssertTrue(base.label.contains("每月赠送积分"))
        XCTAssertTrue(ultra.label.contains("每日自主互动"))

        let annual = app.buttons["年付"].firstMatch
        XCTAssertTrue(annual.waitForExistence(timeout: 5))
        annual.tap()
        XCTAssertTrue(base.label.contains("587"), base.label)
        XCTAssertFalse(base.label.contains("当前订阅"))
        let preview = XCTAttachment(screenshot: app.screenshot())
        preview.name = "Everly annual subscription cards"
        preview.lifetime = .keepAlways
        add(preview)

        let purchase = app.buttons["subscription.purchase"]
        if !purchase.isHittable { app.swipeUp() }
        XCTAssertTrue(purchase.isEnabled)
        purchase.tap()
        let becameCurrent = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", "当前订阅"),
            object: base
        )
        XCTAssertEqual(XCTWaiter.wait(for: [becameCurrent], timeout: 5), .completed)
        XCTAssertFalse(purchase.isEnabled)
    }

    private func signIn(_ app: XCUIApplication, account: String) {
        let field = app.textFields["login.account"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(account)
        // Move focus away so the login button is visible above the fold.
        app.staticTexts["登录 Everly"].tap()
        app.buttons["登录"].firstMatch.tap()
    }

    private func enterPassword(in field: XCUIElement, app: XCUIApplication) {
        field.tap()
        // Some runtimes offer a generated password when the field receives
        // focus. Dismiss the offer before typing the test password.
        let fill = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "填充强密码")).firstMatch
        if fill.waitForExistence(timeout: 1.5) {
            app.buttons["xmark"].tap()
            XCTAssertTrue(fill.waitForNonExistence(timeout: 2))
            field.tap()
        }
        field.typeText("sample123")
        let entered = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (field.value as? String)?.count == 9
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [entered], timeout: 3), .completed)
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
