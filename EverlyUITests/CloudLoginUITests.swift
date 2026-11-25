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

    func testLoginAndRegistrationKeepHeaderAndCardAligned() {
        let app = launchLoginScreen()
        let account = app.textFields["login.account"]
        let signInTab = app.buttons["auth.tab.login"]
        let registerTab = app.buttons["auth.tab.register"]
        XCTAssertTrue(account.waitForExistence(timeout: 4))
        XCTAssertTrue(signInTab.isSelected)
        let headerTop = app.staticTexts["登录 Everly"].frame.minY
        let tabsTop = signInTab.frame.minY
        let firstFieldTop = account.frame.minY

        registerTab.tap()
        let email = app.textFields["register.email"]
        XCTAssertTrue(email.waitForExistence(timeout: 4))
        XCTAssertTrue(registerTab.isSelected)
        XCTAssertEqual(app.staticTexts["注册账号"].frame.minY, headerTop, accuracy: 1)
        XCTAssertEqual(signInTab.frame.minY, tabsTop, accuracy: 1)
        XCTAssertEqual(email.frame.minY, firstFieldTop, accuracy: 1)
        XCTAssertLessThan(email.frame.minY - registerTab.frame.maxY, 40)
        XCTAssertFalse(app.buttons["login.changeMethod"].exists)

        signInTab.tap()
        XCTAssertTrue(account.waitForExistence(timeout: 4))
        XCTAssertTrue(signInTab.isSelected)
        XCTAssertEqual(app.staticTexts["登录 Everly"].frame.minY, headerTop, accuracy: 1)
        XCTAssertEqual(account.frame.minY, firstFieldTop, accuracy: 1)
    }

    func testLoginMethodLinkSwitchesBetweenPasswordAndCode() {
        let app = launchLoginScreen()
        let account = app.textFields["login.account"]
        let changeMethod = app.buttons["login.changeMethod"]
        let signInTab = app.buttons["auth.tab.login"]
        XCTAssertTrue(account.waitForExistence(timeout: 4))
        let tabsTop = signInTab.frame.minY
        let firstFieldTop = account.frame.minY
        XCTAssertEqual(changeMethod.label, "改用验证码登录")

        changeMethod.tap()
        let email = app.textFields["login.code.email"]
        XCTAssertTrue(email.waitForExistence(timeout: 4))
        XCTAssertEqual(changeMethod.label, "改用密码登录")
        XCTAssertTrue(signInTab.isSelected)
        XCTAssertEqual(signInTab.frame.minY, tabsTop, accuracy: 1)
        XCTAssertEqual(email.frame.minY, firstFieldTop, accuracy: 1)

        email.tap()
        email.typeText("keyboard-regression@example.com")
        app.staticTexts["验证码登录"].tap()
        app.buttons["发送验证码"].tap()
        XCTAssertTrue(app.textFields["6 位验证码"].waitForExistence(timeout: 4))
        let cooldown = app.buttons.containing(NSPredicate(format: "label ENDSWITH %@", "秒后可重新发送")).firstMatch
        XCTAssertTrue(cooldown.exists)
        XCTAssertFalse(cooldown.isEnabled)

        changeMethod.tap()
        XCTAssertTrue(account.waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["忘记密码？"].exists)
        XCTAssertTrue(signInTab.isSelected)
    }

    func testRegisterFormShowsCodeFieldOnlyAfterRegistration() {
        let app = launchLoginScreen()

        let registerEntry = app.buttons["auth.tab.register"]
        XCTAssertTrue(registerEntry.waitForExistence(timeout: 4), app.debugDescription)
        registerEntry.tap()
        XCTAssertTrue(app.staticTexts["注册账号"].waitForExistence(timeout: 3))

        // Before registration the verification-code field must not exist.
        XCTAssertFalse(
            app.textFields["邮件中的 6 位验证码"].exists,
            "The code field should stay hidden until the register request succeeds"
        )
        XCTAssertTrue(app.buttons["register.submit"].waitForExistence(timeout: 2))
    }

    func testRegisterButtonShowsValidationThenSubmitsWhileKeyboardIsOpen() {
        let app = launchLoginScreen()
        let registerEntry = app.buttons["auth.tab.register"]
        XCTAssertTrue(registerEntry.waitForExistence(timeout: 4))
        registerEntry.tap()

        let submit = app.buttons["register.submit"]
        XCTAssertTrue(submit.waitForExistence(timeout: 4))
        XCTAssertTrue(submit.isEnabled)
        submit.tap()
        XCTAssertTrue(app.staticTexts["请输入有效的邮箱地址。"].waitForExistence(timeout: 3))

        let email = app.textFields["register.email"]
        email.tap()
        email.typeText("keyboard-regression@example.com")

        let password = app.secureTextFields["密码（至少 6 位）"]
        enterPassword(in: password, app: app)
        let confirm = app.secureTextFields["确认密码（再次输入密码）"]
        enterPassword(in: confirm, app: app)

        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.exists)
        let scroll = app.scrollViews.firstMatch
        if !submit.isHittable || submit.frame.maxY > keyboard.frame.minY + 1 {
            // XCTest can report the full scroll view frame while the keyboard is up.
            let visibleHeight = keyboard.frame.minY - scroll.frame.minY
            let start = scroll.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: scroll.frame.width * 0.5, dy: visibleHeight * 0.82))
            let end = start.withOffset(CGVector(dx: 0, dy: -visibleHeight * 0.47))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        XCTAssertTrue(submit.isHittable)
        XCTAssertLessThanOrEqual(submit.frame.maxY, keyboard.frame.minY + 1)
        submit.tap()
        XCTAssertTrue(app.textFields["邮件中的 6 位验证码"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["keyboard-regression@example.com"].exists)
        XCTAssertTrue(registerEntry.isSelected)
        XCTAssertTrue(app.buttons["auth.tab.login"].exists)
        XCTAssertFalse(password.exists)
    }

    /// Regression for the layout feedback loop that froze the app once the
    /// keyboard appeared on the register form, and for the half-applied
    /// avoidance that left content behind the keyboard: focusing each field
    /// in turn must keep the app responsive and the lowest field reachable.
    func testRegisterFormStaysResponsiveAndFullyAboveKeyboard() {
        let app = launchLoginScreen()

        let registerEntry = app.buttons["auth.tab.register"]
        XCTAssertTrue(registerEntry.waitForExistence(timeout: 4), app.debugDescription)
        registerEntry.tap()

        let email = app.textFields["register.email"]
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

        signIn(app, account: "keyboard-regression@example.com", english: true)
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
        signIn(app, account: "1000000", english: true)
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

    func testPeachCoinPurchaseAndProfileExchange() throws {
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
        drawer.tap()
        let profile = app.buttons["navigation.profile"]
        XCTAssertTrue(profile.waitForExistence(timeout: 5))
        profile.tap()
        XCTAssertTrue(app.buttons["profile.peachBalance"].waitForExistence(timeout: 5))
        let account = app.buttons["profile.cloudAccount"]
        let open = app.buttons["peach.exchange.open"]
        XCTAssertTrue(open.isHittable)
        open.tap()
        XCTAssertTrue(app.staticTexts["桃心币余额不足。"].waitForExistence(timeout: 5))
        app.buttons["去充值"].tap()
        let pack = app.buttons["peach-coins-6"]
        for _ in 0..<4 {
            if pack.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(pack.isHittable)
        pack.tap()
        let success = app.staticTexts["桃心币到账成功。"]
        XCTAssertTrue(success.waitForExistence(timeout: 5))
        app.buttons["返回"].firstMatch.tap()
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()
        let input = app.textFields["peach.exchange.input"]
        let slider = app.descendants(matching: .any)["peach.exchange.amount"].firstMatch
        let confirm = app.buttons["peach.exchange.confirm"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertEqual(input.value as? String, "1")
        app.buttons["peach.exchange.increase"].tap()
        XCTAssertEqual(slider.value as? String, "2")
        app.buttons["peach.exchange.decrease"].tap()
        XCTAssertEqual(input.value as? String, "1")
        input.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
        input.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertFalse(confirm.isEnabled, "Quantity after deletion: \(String(describing: input.value))")
        input.typeText("4")
        XCTAssertEqual(slider.value as? String, "4")
        XCTAssertEqual(app.staticTexts["peach.exchange.preview"].label, "用 4 枚桃心币兑换 40 积分")
        input.typeText("9")
        let capped = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "6"), object: input)
        XCTAssertEqual(XCTWaiter.wait(for: [capped], timeout: 3), .completed)
        XCTAssertFalse(app.buttons["peach.exchange.increase"].isEnabled)
        slider.coordinate(withNormalizedOffset: CGVector(dx: 0.44, dy: 0.5)).tap()
        let amount = try XCTUnwrap((slider.value as? String).flatMap(Int.init))
        XCTAssertTrue((2...5).contains(amount))
        XCTAssertEqual(input.value as? String, String(amount))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Profile exchange dialog"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["取消"].tap()
        open.tap()
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertEqual(input.value as? String, "1")
        app.buttons["peach.exchange.increase"].tap()
        confirm.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.buttons["profile.peachBalance"].value as? String, "4")
        XCTAssertEqual(app.buttons["积分"].value as? String, "220")
        account.tap()
        let balance = app.staticTexts["peach.balance"]
        XCTAssertTrue(balance.waitForExistence(timeout: 5))
        XCTAssertEqual(balance.label, "4")
        XCTAssertTrue(open.waitForNonExistence(timeout: 5))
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
        XCTAssertTrue(app.buttons["cloudAccount.appearance.avatarFrameLocked"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["cloudAccount.appearance.goldIdentityLocked"].exists)
        let store = app.buttons["cloudAccount.openStore"]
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
        app.buttons["返回"].firstMatch.tap()
        XCTAssertTrue(app.buttons["cloudAccount.openStore"].waitForExistence(timeout: 5))
    }

    func testGildedLetterCanCustomizeOwnAvatarFrameNicknameAndUID() {
        let app = XCUIApplication()
        app.launchArguments += [
            "-ui-testing", "-ui-require-login", "-ui-subscription-fixture", "-ui-credential-fixture",
            "-ui-gilded-letter", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"
        ]
        app.launchEnvironment["EVERLY_UI_GATE_FIXTURE"] = UUID().uuidString
        app.launch()
        signIn(app, account: "keyboard-regression@example.com")

        let drawer = app.buttons["navigation.open"].firstMatch
        XCTAssertTrue(drawer.waitForExistence(timeout: 5))
        drawer.tap()
        let profile = app.buttons["navigation.profile"]
        XCTAssertTrue(profile.waitForExistence(timeout: 5))
        profile.tap()
        let account = app.buttons["profile.cloudAccount"]
        XCTAssertTrue(account.waitForExistence(timeout: 5))
        account.tap()

        XCTAssertEqual(app.staticTexts["cloudAccount.uid"].label, "UID 1000000")
        let frame = app.buttons["cloudAccount.appearance.avatarFrame"].firstMatch
        XCTAssertTrue(frame.waitForExistence(timeout: 5))
        frame.tap()
        let ribbon = app.buttons["粉缎蝴蝶结"].firstMatch
        XCTAssertTrue(ribbon.waitForExistence(timeout: 5))
        ribbon.tap()
        XCTAssertTrue(frame.label.contains("粉缎蝴蝶结") || (frame.value as? String) == "粉缎蝴蝶结")

        let nickname = app.switches["cloudAccount.appearance.goldNickname"].firstMatch
        let uid = app.switches["cloudAccount.appearance.goldUID"].firstMatch
        if !uid.isHittable { app.swipeUp() }
        XCTAssertTrue(nickname.isHittable)
        XCTAssertTrue(uid.isHittable)
        let previousNickname = nickname.value as? String
        let previousUID = uid.value as? String
        nickname.tap()
        XCTAssertNotEqual(nickname.value as? String, previousNickname)
        XCTAssertEqual(uid.value as? String, previousUID)
        uid.tap()
        XCTAssertNotEqual(uid.value as? String, previousUID)
    }

    func testActivityAppearsOnColdLaunchAndCanBeSnoozed() {
        let app = XCUIApplication()
        app.launchArguments += [
            "-ui-testing", "-ui-require-login", "-ui-launch-activity", "-ui-credential-fixture",
            "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"
        ]
        app.launchEnvironment["EVERLY_UI_GATE_FIXTURE"] = UUID().uuidString
        app.launch()
        signIn(app, account: "keyboard-regression@example.com")

        let title = app.staticTexts["launchActivity.title"]
        let drawer = app.buttons["navigation.open"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        XCTAssertFalse(drawer.isHittable)
        captureLetterStage("Activity announcement", app: app)
        app.buttons["launchActivity.close"].tap()
        XCTAssertTrue(drawer.waitForExistence(timeout: 5))
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(drawer.isHittable)
        XCTAssertFalse(title.exists)

        app.terminate()
        app.launch()
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        app.buttons["launchActivity.snooze"].tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))
        app.terminate()
        app.launch()
        XCTAssertTrue(drawer.waitForExistence(timeout: 8))
        XCTAssertFalse(title.waitForExistence(timeout: 2))
    }

    func testOperationsMailRequiresClaimAndShowsClaimedState() {
        let app = XCUIApplication()
        app.launchArguments += [
            "-ui-testing", "-ui-require-login", "-ui-operations-mail", "-ui-credential-fixture",
            "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"
        ]
        app.launchEnvironment["EVERLY_UI_GATE_FIXTURE"] = UUID().uuidString
        app.launch()
        signIn(app, account: "keyboard-regression@example.com")

        let drawer = app.buttons["navigation.open"].firstMatch
        XCTAssertTrue(drawer.waitForExistence(timeout: 8))
        drawer.tap()
        let profile = app.buttons["navigation.profile"]
        let profileReady = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true && hittable == true && enabled == true"),
            object: profile
        )
        XCTAssertEqual(XCTWaiter.wait(for: [profileReady], timeout: 5), .completed)
        profile.tap()
        XCTAssertTrue(app.buttons["profile.cloudAccount"].waitForExistence(timeout: 5), app.debugDescription)
        let inbox = app.buttons["profile.announcements"]
        for _ in 0..<4 {
            if inbox.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(inbox.isHittable, app.debugDescription)
        inbox.tap()
        let mail = app.buttons["operationsMail.item.30000000-0000-0000-0000-000000000001"]
        XCTAssertTrue(mail.waitForExistence(timeout: 5))
        mail.tap()
        let claim = app.buttons["operationsMail.claim"]
        XCTAssertTrue(claim.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["+17 积分"].exists)
        XCTAssertTrue(app.staticTexts["+3 桃心币"].exists)
        claim.tap()
        XCTAssertTrue(app.descendants(matching: .any)["operationsMail.claimed"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(claim.exists)
    }

    func testDailyLetterBlocksUntilRetrySucceedsAndUpdatesBalance() {
        let app = XCUIApplication()
        app.launchArguments += [
            "-ui-testing", "-ui-require-login", "-ui-daily-letter", "-ui-credential-fixture",
            "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"
        ]
        app.launchEnvironment["EVERLY_UI_GATE_FIXTURE"] = UUID().uuidString
        app.launch()
        signIn(app, account: "keyboard-regression@example.com")

        let envelope = app.buttons["dailyLetter.open"]
        let claim = app.buttons["dailyLetter.claim"]
        XCTAssertTrue(envelope.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertFalse(claim.exists)
        XCTAssertFalse(app.staticTexts["今日来信"].exists)
        let drawer = app.buttons["navigation.open"].firstMatch
        XCTAssertFalse(drawer.isHittable)
        captureLetterStage("Sealed envelope", app: app)

        envelope.tap()
        XCTAssertTrue(claim.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(claim.label, "领取")
        XCTAssertEqual(app.staticTexts["dailyLetter.offer"].label, "今日可领 4 积分")
        XCTAssertFalse(envelope.exists)
        XCTAssertFalse(drawer.isHittable)
        captureLetterStage("Letter with claim button", app: app)
        claim.tap()
        let retryReady = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "重试"), object: claim)
        XCTAssertEqual(XCTWaiter.wait(for: [retryReady], timeout: 5), .completed)
        XCTAssertFalse(drawer.isHittable)
        claim.tap()
        let receipt = app.descendants(matching: .any)["dailyLetter.received"].firstMatch
        XCTAssertTrue(receipt.waitForExistence(timeout: 5))
        XCTAssertTrue(receipt.label.contains("+4"))
        XCTAssertTrue(receipt.waitForNonExistence(timeout: 5))
        XCTAssertTrue(drawer.isHittable)
        drawer.tap()
        let credits = app.descendants(matching: .any)["navigation.sidebarCredits"].firstMatch
        XCTAssertTrue(credits.waitForExistence(timeout: 5))
        XCTAssertTrue(credits.label.contains("204"), credits.label)

        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(credits.waitForExistence(timeout: 5))
        XCTAssertFalse(claim.exists)
        XCTAssertFalse(envelope.exists)
    }

    func testDailyLetterAppearsWhenBeijingMidnightPassesInForeground() {
        let app = XCUIApplication()
        app.launchArguments += [
            "-ui-testing", "-ui-require-login", "-ui-daily-letter-midnight", "-ui-credential-fixture",
            "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"
        ]
        app.launchEnvironment["EVERLY_UI_GATE_FIXTURE"] = UUID().uuidString
        app.launch()
        signIn(app, account: "keyboard-regression@example.com")

        let drawer = app.buttons["navigation.open"].firstMatch
        XCTAssertTrue(drawer.waitForExistence(timeout: 5))
        let envelope = app.buttons["dailyLetter.open"]
        XCTAssertFalse(envelope.exists)
        XCTAssertTrue(envelope.waitForExistence(timeout: 12))
        XCTAssertFalse(drawer.isHittable)
        XCTAssertFalse(app.buttons["dailyLetter.claim"].exists)
        envelope.tap()
        let offer = app.staticTexts["dailyLetter.offer"]
        XCTAssertTrue(offer.waitForExistence(timeout: 5))
        XCTAssertEqual(offer.label, "今日可领 7 积分")
    }

    private func captureLetterStage(_ name: String, app: XCUIApplication) {
        let preview = XCTAttachment(screenshot: app.screenshot())
        preview.name = name
        preview.lifetime = .keepAlways
        add(preview)
    }

    private func signIn(_ app: XCUIApplication, account: String, english: Bool = false) {
        let field = app.textFields["login.account"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(account)
        // Move focus away so the login button is visible above the fold.
        app.staticTexts[english ? "Sign in to Everly" : "登录 Everly"].tap()
        app.buttons["login.submit"].tap()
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
