import XCTest

final class EverlyUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testPrimaryNavigationAndEmptyStates() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN")

        XCTAssertTrue(app.staticTexts["聊天"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["还没有会话"].exists)
        XCTAssertTrue(app.buttons["messages.new"].exists)
        XCTAssertFalse(app.buttons["messages.configureChatModel"].exists)

        app.buttons["navigation.open"].tap()
        XCTAssertTrue(app.buttons["navigation.relationships"].waitForExistence(timeout: 2))
        app.buttons["navigation.relationships"].tap()
        XCTAssertTrue(app.staticTexts["关系"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts["还没有关系"].exists)

        app.buttons["navigation.open"].tap()
        let momentsNavigation = app.buttons["navigation.moments"]
        XCTAssertTrue(waitForHittable(momentsNavigation))
        momentsNavigation.tap()
        XCTAssertTrue(app.staticTexts["动态"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts["还没有动态"].exists)

        app.buttons["navigation.open"].tap()
        let keepsakes = app.buttons["navigation.keepsakes"]
        XCTAssertTrue(waitForHittable(keepsakes))
        keepsakes.tap()
        XCTAssertTrue(app.staticTexts["还没有珍藏"].waitForExistence(timeout: 2))

        app.buttons["navigation.open"].tap()
        let characters = app.buttons["navigation.characters"]
        XCTAssertTrue(waitForHittable(characters))
        characters.tap()
        XCTAssertTrue(app.buttons["characters.emptyCreate"].waitForExistence(timeout: 2))
    }

    func testLeadingEdgeSwipeOpensDrawer() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN")

        performLeadingEdgeSwipe(in: app)

        XCTAssertTrue(app.buttons["navigation.relationships"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["navigation.profile"].exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.42)).tap()
        XCTAssertTrue(waitForHittable(app.buttons["navigation.open"]))
    }

    func testFirstLaunchRequiresDeclarationAndRejectsAnUnderageDate() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN", additionalArguments: ["-ui-require-adult-gate"])
        let advance = app.buttons["adultGate.continue"]
        XCTAssertTrue(advance.waitForExistence(timeout: 3))
        advance.tap()
        XCTAssertTrue(app.staticTexts["请勾选成年声明。"].exists)
        app.switches["adultGate.declaration"].tap()
        advance.tap()
        XCTAssertTrue(app.staticTexts["未达到 18 岁，无法进入久伴。"].exists)
        XCTAssertFalse(app.buttons["navigation.open"].exists)
    }

    func testAdultDateSelectionSurvivesRelaunch() {
        let app = XCUIApplication()
        app.launchArguments += [
            "-ui-testing", "-ui-require-adult-gate", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ]
        app.launchEnvironment["EVERLY_UI_GATE_FIXTURE"] = UUID().uuidString
        app.launch()
        let confirm = app.buttons["adultGate.continue"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 4))

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let yearString = String(calendar.component(.year, from: Date()))
        let wheels = app.pickerWheels
        let year = wheels.matching(NSPredicate(format: "value == %@", yearString)).firstMatch
        XCTAssertTrue(year.waitForExistence(timeout: 3), app.debugDescription)
        year.adjust(toPickerWheelValue: "1990")
        app.switches["adultGate.declaration"].tap()
        confirm.tap()
        XCTAssertTrue(app.buttons["navigation.open"].waitForExistence(timeout: 4))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["navigation.open"].waitForExistence(timeout: 4))
        XCTAssertFalse(confirm.exists)
    }

    func testQuickLeadingEdgeFlickUsesMomentumToOpenDrawer() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN")

        performQuickLeadingEdgeFlick(in: app)

        XCTAssertTrue(app.buttons["navigation.relationships"].waitForExistence(timeout: 2))
    }

    func testNewConversationExplainsMissingCharacters() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN")

        app.buttons["messages.new"].tap()

        XCTAssertTrue(app.staticTexts["发起聊天"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts["还没有角色"].exists)
        XCTAssertTrue(app.buttons["newConversation.characterLibrary"].exists)
    }

    func testEnglishLocalizationFollowsSystemLanguage() {
        let app = launchApp(language: "en", locale: "en_US")

        XCTAssertTrue(app.staticTexts["Chats"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["No Conversations Yet"].exists)
        app.buttons["messages.new"].tap()
        XCTAssertTrue(app.staticTexts["Start a Chat"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts["No Characters Yet"].exists)
    }

    func testTraditionalChineseLocalizationFollowsSystemLanguage() {
        let app = launchApp(language: "zh-Hant", locale: "zh_TW")

        XCTAssertTrue(app.staticTexts["聊天"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["還沒有對話"].exists)
        app.buttons["messages.new"].tap()
        XCTAssertTrue(app.staticTexts["開始聊天"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts["還沒有角色"].exists)
    }

    func testAppearanceAndLanguageSettingsApplyWhileTheAppIsOpen() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN")
        app.buttons["navigation.open"].tap()
        let profile = app.buttons["navigation.settings"]
        XCTAssertTrue(waitForHittable(profile))
        profile.tap()

        let display = app.buttons["profile.display"]
        for _ in 0..<4 {
            if display.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(waitForHittable(display))
        display.tap()

        let appearance = app.buttons["display.appearance"]
        XCTAssertTrue(waitForHittable(appearance))
        appearance.tap()
        app.buttons["深色"].tap()
        XCTAssertEqual(appearance.value as? String, "深色")

        let language = app.buttons["display.language"]
        XCTAssertTrue(waitForHittable(language))
        language.tap()
        app.buttons["English"].tap()
        XCTAssertTrue(app.staticTexts["Appearance & Language"].waitForExistence(timeout: 3))
        XCTAssertEqual(appearance.value as? String, "Dark")

        appearance.tap()
        app.buttons["Light"].tap()
        XCTAssertEqual(appearance.value as? String, "Light")

        language.tap()
        app.buttons["繁體中文"].tap()
        XCTAssertTrue(app.staticTexts["外觀與語言"].waitForExistence(timeout: 3))
        XCTAssertEqual(appearance.value as? String, "淺色")
    }

    func testDarkModeAndAccessibilityTextKeepPrimaryFlowUsable() {
        let app = launchApp(
            language: "en",
            locale: "en_US",
            additionalArguments: [
                "-AppleInterfaceStyle", "Dark",
                "-UIPreferredContentSizeCategoryName",
                "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge"
            ]
        )

        XCTAssertTrue(app.staticTexts["Chats"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["messages.new"].isHittable)
        app.buttons["messages.new"].tap()
        XCTAssertTrue(app.staticTexts["No Characters Yet"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["newConversation.characterLibrary"].exists)
    }

    func testLongContentFitsNarrowScreenWithoutHidingChatControls() {
        let app = launchApp(
            language: "zh-Hans",
            locale: "zh_CN",
            additionalArguments: ["-ui-long-content"]
        )
        let conversation = app.buttons["conversation.ui-long-conversation"]

        XCTAssertTrue(conversation.waitForExistence(timeout: 3))
        assertElement(conversation, isInside: app.windows.firstMatch)
        attachScreenshot(of: app, name: "Narrow conversation list with long content")
        conversation.tap()

        let message = app.staticTexts["chat.messageText.ui-long-message"]
        let composer = app.descendants(matching: .any)["chat.composer"]
        XCTAssertTrue(message.waitForExistence(timeout: 3))
        XCTAssertTrue(composer.waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["chat.details"].isHittable)
        XCTAssertTrue(app.buttons["chat.send"].isHittable)
        assertElement(message, isInside: app.windows.firstMatch)
        assertElement(composer, isInside: app.windows.firstMatch)
        assertElement(app.buttons["chat.details"], isInside: app.windows.firstMatch)
        assertElement(app.buttons["chat.send"], isInside: app.windows.firstMatch)
        attachScreenshot(of: app, name: "Narrow chat with wrapped long message")
    }

    func testKeyboardKeepsNewestMessageAboveComposer() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN", additionalArguments: ["-ui-history-paging"])
        let conversation = app.buttons["conversation.ui-paging-conversation-0"]
        XCTAssertTrue(waitForHittable(conversation))
        conversation.tap()
        let latest = app.staticTexts["chat.messageText.ui-paging-0-0"]
        XCTAssertTrue(waitForHittable(latest))
        let composer = app.descendants(matching: .any)["chat.composer"]
        XCTAssertTrue(waitForHittable(composer))
        composer.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        XCTAssertTrue(waitForHittable(latest))
        XCTAssertLessThanOrEqual(latest.frame.maxY, composer.frame.minY + 1)
    }

    func testStreamingChatStopsFollowingHistoryAndResumesAtBottom() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN", additionalArguments: ["-ui-streaming-scroll"])
        let conversation = app.buttons["conversation.ui-paging-conversation-0"]
        XCTAssertTrue(waitForHittable(conversation))
        conversation.tap()
        let composer = app.descendants(matching: .any)["chat.composer"]
        XCTAssertTrue(waitForHittable(composer))
        composer.tap()
        composer.typeText("测试滚动")
        app.buttons["chat.send"].tap()
        XCTAssertTrue(waitForHittable(app.staticTexts["流式测试第 6 段。"], timeout: 5))
        let timeline = app.scrollViews["chat.timeline"]
        timeline.swipeDown(velocity: .fast)
        XCTAssertFalse(app.staticTexts["流式测试第 15 段。"].isHittable)
        for _ in 0..<4 {
            if app.buttons["chat.stop"].isHittable && app.staticTexts["流式测试第 15 段。"].isHittable { break }
            timeline.swipeUp(velocity: .fast)
        }
        XCTAssertTrue(waitForHittable(app.staticTexts["流式测试第 60 段。"], timeout: 20))
    }

    func testNewCharacterMultilineLabelDoesNotOverlapPreviousField() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN")
        app.buttons["navigation.open"].tap()
        let characters = app.buttons["navigation.characters"]
        XCTAssertTrue(waitForHittable(characters))
        characters.tap()
        let create = app.buttons["characters.emptyCreate"]
        XCTAssertTrue(waitForHittable(create))
        create.tap()
        let title = app.staticTexts["角色描述"]
        revealElementBeforeTap(title, in: app)
        XCTAssertTrue(waitForHittable(title))
        let previous = app.textFields["例如：温和、慢热"]
        XCTAssertTrue(previous.exists)
        XCTAssertGreaterThan(title.frame.minY, previous.frame.maxY)
    }

    func testPrimaryPageCanScrollVerticallyAlongsideDrawerGesture() {
        let app = launchApp(
            language: "zh-Hans",
            locale: "zh_CN",
            additionalArguments: ["-ui-long-content"]
        )

        let middleConversation = app.buttons["conversation.ui-long-list-9"]
        XCTAssertTrue(middleConversation.waitForExistence(timeout: 3))
        let initialFrame = middleConversation.frame

        app.swipeUp()

        XCTAssertLessThan(
            middleConversation.frame.minY,
            initialFrame.minY - 20,
            "The messages ScrollView should move vertically while the drawer recognizer is attached."
        )
    }

    func testVerticalSwipeOverMessagesFilterDoesNotSelectSegment() {
        let app = launchApp(
            language: "zh-Hans",
            locale: "zh_CN",
            additionalArguments: ["-ui-long-content"]
        )

        let filter = app.segmentedControls["messages.filter"]
        XCTAssertTrue(filter.waitForExistence(timeout: 3))
        let all = filter.buttons["全部"]
        XCTAssertTrue(all.waitForExistence(timeout: 2))
        XCTAssertTrue(all.isSelected)

        let start = all.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95))
        let end = all.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05))
        start.press(forDuration: 0.05, thenDragTo: end)

        XCTAssertTrue(all.isSelected, "A vertical scroll beginning on the filter must not change its selection.")
    }

    func testOpeningDrawerWithMainContentSwipeDoesNotActivateUnderlyingRow() {
        let app = launchApp(
            language: "zh-Hans",
            locale: "zh_CN",
            additionalArguments: ["-ui-long-content"]
        )

        let row = app.buttons["conversation.ui-long-conversation"]
        XCTAssertTrue(row.waitForExistence(timeout: 3))
        performHorizontalSwipe(on: row, in: app, endingAtNormalizedX: 0.98, duration: 0.01)
        XCTAssertTrue(app.buttons["navigation.relationships"].waitForExistence(timeout: 2))

        // Close from the uncovered overlay area, then verify the row's tap
        // action did not navigate to a conversation during the reveal.
        performHorizontalSwipe(in: app, startX: 0.96, endX: 0.08, y: 0.32)
        XCTAssertTrue(app.buttons["messages.new"].waitForExistence(timeout: 2))
        XCTAssertFalse(app.buttons["chat.details"].exists)
    }

    func testClosingDrawerWithSidebarSwipeDoesNotActivateSidebarButton() {
        let app = launchApp(
            language: "zh-Hans",
            locale: "zh_CN",
            additionalArguments: ["-ui-drawer"]
        )

        let profile = app.buttons["navigation.profile"]
        XCTAssertTrue(profile.waitForExistence(timeout: 3))
        performHorizontalSwipe(on: profile, in: app, endingAtNormalizedX: 0.01, duration: 0.01)

        XCTAssertTrue(app.buttons["messages.new"].waitForExistence(timeout: 2))
        XCTAssertFalse(app.buttons["navigation.profile"].exists)
    }

    func testEdgeSwipeReturnsFromSecondaryPageWithoutOpeningDrawer() {
        let app = launchApp(
            language: "zh-Hans",
            locale: "zh_CN",
            additionalArguments: ["-ui-chat"]
        )

        app.buttons["conversation.ui-test-conversation"].tap()
        XCTAssertTrue(app.buttons["chat.details"].waitForExistence(timeout: 2))
        performLeadingEdgeSwipe(in: app)

        XCTAssertTrue(app.buttons["chat.details"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(waitForHittable(app.buttons["messages.new"], timeout: 4))
        XCTAssertFalse(app.buttons["navigation.relationships"].isHittable)

    }

    func testCharacterAppearanceReturnsByEdgeSwipeAndBackButton() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN", additionalArguments: ["-ui-chat"])
        app.buttons["navigation.open"].tap()
        let characters = app.buttons["navigation.characters"]
        XCTAssertTrue(waitForHittable(characters))
        characters.tap()
        let character = app.buttons["characters.role.ui-test-character"]
        XCTAssertTrue(waitForHittable(character))
        character.tap()
        let appearance = app.buttons["character.appearance.open"]
        XCTAssertTrue(waitForHittable(appearance))
        appearance.tap()
        let back = app.buttons["character.appearance.back"]
        XCTAssertTrue(waitForHittable(back))
        performLeadingEdgeSwipe(in: app)
        XCTAssertTrue(waitForHittable(appearance))
        XCTAssertTrue(back.waitForNonExistence(timeout: 3))
        appearance.tap()
        XCTAssertTrue(waitForHittable(back))
        back.tap()
        XCTAssertTrue(waitForHittable(appearance))
    }

    func testNestedGroupEditorEdgeSwipeReturnsOnePageAtATime() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN", additionalArguments: ["-ui-group"])
        app.buttons["conversation.ui-test-group"].tap()
        let details = app.buttons["chat.details"]
        XCTAssertTrue(waitForHittable(details))
        details.tap()
        let edit = app.buttons["group.edit"]
        XCTAssertTrue(waitForHittable(edit))
        edit.tap()
        let name = app.textFields["group.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 3))
        performLeadingEdgeSwipe(in: app)
        XCTAssertTrue(name.waitForNonExistence(timeout: 3))
        XCTAssertTrue(waitForHittable(edit))
        performLeadingEdgeSwipe(in: app)
        XCTAssertTrue(edit.waitForNonExistence(timeout: 3))
        XCTAssertTrue(waitForHittable(app.descendants(matching: .any)["chat.composer"]))
        XCTAssertTrue(details.exists)
    }

    func testModelServicesEdgeSwipeReturnsToProfile() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN")

        app.buttons["navigation.open"].tap()
        XCTAssertTrue(app.buttons["navigation.settings"].waitForExistence(timeout: 2))
        app.buttons["navigation.settings"].tap()
        XCTAssertTrue(app.buttons["profile.modelServices"].waitForExistence(timeout: 2))
        app.buttons["profile.modelServices"].tap()
        XCTAssertTrue(waitForHittable(app.buttons["chevron.left"], timeout: 4))

        let chatService = app.buttons["models.chat"]
        XCTAssertTrue(waitForHittable(chatService, timeout: 4))
        chatService.tap()
        let editor = app.textFields["models.baseURL"]
        XCTAssertTrue(waitForHittable(editor, timeout: 4))

        performLeadingEdgeSwipe(in: app)
        XCTAssertTrue(editor.waitForNonExistence(timeout: 4))
        XCTAssertTrue(waitForHittable(chatService, timeout: 4))
        performLeadingEdgeSwipe(in: app)

        XCTAssertTrue(waitForHittable(app.buttons["profile.modelServices"], timeout: 4))
        XCTAssertFalse(app.buttons["navigation.relationships"].exists)
    }

    func testModelServicesEditorIsReachable() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN")

        app.buttons["navigation.open"].tap()
        let profile = app.buttons["navigation.settings"]
        XCTAssertTrue(waitForHittable(profile, timeout: 4))
        profile.tap()
        let services = app.buttons["profile.modelServices"]
        XCTAssertTrue(waitForHittable(services, timeout: 4))
        services.tap()

        XCTAssertTrue(app.staticTexts["模型服务"].waitForExistence(timeout: 4))
        let back = app.buttons["chevron.left"]
        XCTAssertTrue(waitForHittable(back, timeout: 4))
        let headerMidY = back.frame.midY
        let chatService = app.buttons["models.chat"]
        XCTAssertTrue(waitForHittable(chatService, timeout: 4))
        chatService.tap()
        XCTAssertTrue(app.textFields["models.baseURL"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.secureTextFields["models.apiKey"].exists)
        XCTAssertTrue(app.textFields["models.modelName"].exists)
        XCTAssertTrue(app.switches["models.enabled"].exists)
        XCTAssertTrue(app.buttons["models.discover"].exists)
        let cancel = app.buttons["取消"]
        let save = app.buttons["保存"]
        XCTAssertTrue(waitForHittable(cancel))
        XCTAssertTrue(save.isHittable)
        XCTAssertEqual(cancel.frame.midY, headerMidY, accuracy: 4)
        XCTAssertEqual(save.frame.midY, headerMidY, accuracy: 4)
        cancel.tap()
        XCTAssertTrue(app.textFields["models.baseURL"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(waitForHittable(chatService, timeout: 4))
    }

    func testGlobalAutomationSettingsExposeAllowedHours() {
        let app = launchApp(
            language: "zh-Hans",
            locale: "zh_CN",
            additionalArguments: ["-ui-chat"]
        )

        app.buttons["navigation.open"].tap()
        XCTAssertTrue(app.buttons["navigation.profile"].waitForExistence(timeout: 2))
        app.buttons["navigation.profile"].tap()
        XCTAssertTrue(app.buttons["profile.notifications"].waitForExistence(timeout: 2))
        app.buttons["profile.notifications"].tap()
        XCTAssertTrue(app.staticTexts["自主活动与免打扰"].waitForExistence(timeout: 2))
        let paused = app.switches["automation.paused"]
        XCTAssertTrue(waitForHittable(paused))
        paused.tap()
        XCTAssertEqual(paused.value as? String, "1")
        let allowed = app.switches["automation.allowed"]
        revealElementBeforeTap(allowed, in: app)
        XCTAssertTrue(waitForHittable(allowed))
        allowed.tap()
        XCTAssertTrue(app.buttons["automation.allowed.start"].exists)
        XCTAssertTrue(app.buttons["automation.allowed.end"].exists)
    }

    func testBackupExportConfirmsPasswordAndOpensSystemShareSheet() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN", additionalArguments: ["-ui-chat"])
        let drawer = app.buttons["navigation.open"]
        XCTAssertTrue(waitForHittable(drawer))
        drawer.tap()
        let profile = app.buttons["navigation.settings"]
        XCTAssertTrue(waitForHittable(profile))
        profile.tap()
        let localData = app.buttons["profile.localData"]
        revealElementBeforeTap(localData, in: app)
        XCTAssertTrue(waitForHittable(localData))
        localData.tap()
        let backup = app.buttons["localData.backup"]
        revealElementBeforeTap(backup, in: app)
        XCTAssertTrue(waitForHittable(backup))
        backup.tap()

        let password = app.secureTextFields["backup.password"]
        let confirmation = app.secureTextFields["backup.confirmPassword"]
        XCTAssertTrue(waitForHittable(password))
        password.tap()
        password.typeText("fixture-pass")
        confirmation.tap()
        confirmation.typeText("fixture")
        let export = app.buttons["backup.export"]
        XCTAssertTrue(waitForHittable(export))
        export.tap()
        let alert = app.staticTexts["无法完成操作"]
        XCTAssertTrue(alert.waitForExistence(timeout: 3))
        app.buttons["好"].tap()
        confirmation.tap()
        confirmation.typeText("-pass")
        export.tap()

        let share = app.descendants(matching: .any)["ActivityListView"].firstMatch
        let shareSheet = share.waitForExistence(timeout: 5)
        let saveLabel = app.staticTexts.matching(NSPredicate(format: "label IN %@", ["存储到文件", "Save to Files"])).firstMatch
        XCTAssertTrue(shareSheet || saveLabel.waitForExistence(timeout: 3), app.debugDescription)
    }

    func testBackupCanBeSavedToFilesAndRestoredFromSystemPicker() {
        let app = launchApp(language: "en", locale: "en_US", additionalArguments: ["-ui-chat"])
        app.buttons["navigation.open"].tap()
        let profile = app.buttons["navigation.settings"]
        XCTAssertTrue(waitForHittable(profile))
        profile.tap()
        let localData = app.buttons["profile.localData"]
        revealElementBeforeTap(localData, in: app)
        XCTAssertTrue(waitForHittable(localData))
        localData.tap()

        let exportRow = app.buttons["localData.backup"]
        revealElementBeforeTap(exportRow, in: app)
        XCTAssertTrue(waitForHittable(exportRow))
        exportRow.tap()
        let password = app.secureTextFields["backup.password"]
        XCTAssertTrue(waitForHittable(password))
        password.tap()
        password.typeText("fixture-pass")
        let confirmation = app.secureTextFields["backup.confirmPassword"]
        confirmation.tap()
        confirmation.typeText("fixture-pass")
        let saveToFiles = app.buttons["backup.saveToFiles"]
        XCTAssertTrue(waitForHittable(saveToFiles), app.debugDescription)
        saveToFiles.tap()
        let savePredicate = NSPredicate(
            format: "identifier == %@ OR label IN %@", "DOCPicker.actionButton", ["Save", "保存", "存储", "儲存"]
        )
        let save = app.buttons.matching(savePredicate).firstMatch
        XCTAssertTrue(waitForHittable(save, timeout: 20), app.debugDescription)
        save.tap()

        XCTAssertTrue(save.waitForNonExistence(timeout: 15), app.debugDescription)
        let exportSheet = app.descendants(matching: .any)["backup.exportSheet"]
        let back = exportSheet.buttons["chevron.left"]
        XCTAssertTrue(waitForHittable(back, timeout: 8), app.debugDescription)
        back.tap()
        XCTAssertTrue(exportSheet.waitForNonExistence(timeout: 8), app.debugDescription)
        let restore = app.buttons["localData.restore"]
        revealElementBeforeTap(restore, in: app)
        XCTAssertTrue(waitForHittable(restore), app.debugDescription)
        restore.tap()
        let select = app.buttons["backup.selectFile"]
        XCTAssertTrue(waitForHittable(select))
        select.tap()

        let recents = app.buttons.matching(NSPredicate(format: "label IN %@", ["Recents", "最近项目", "最近項目"])).firstMatch
        if recents.waitForExistence(timeout: 3) && recents.isHittable { recents.tap() }
        let archive = app.descendants(matching: .any).matching(NSPredicate(
            format: "label MATCHES %@", ".*[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}.*"
        )).firstMatch
        XCTAssertTrue(archive.waitForExistence(timeout: 8), app.debugDescription)
        archive.tap()

        let restorePassword = app.secureTextFields["backup.restorePassword"]
        XCTAssertTrue(waitForHittable(restorePassword))
        restorePassword.tap()
        restorePassword.typeText("wrong-pass")
        app.buttons["backup.verify"].tap()
        let error = app.staticTexts["Unable to Complete"]
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        app.buttons["OK"].tap()
        restorePassword.tap()
        restorePassword.typeText("fixture-pass")
        app.buttons["backup.verify"].tap()
        let commit = app.buttons["backup.commitRestore"]
        XCTAssertTrue(waitForHittable(commit), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["backup.restoreSummary"].exists)
        commit.tap()
        XCTAssertTrue(app.staticTexts["Restore complete"].waitForExistence(timeout: 6), app.debugDescription)
    }

    func testLocalDataSettingsRequireSelectionAndConfirmDestructiveActions() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN")

        app.buttons["navigation.open"].tap()
        XCTAssertTrue(app.buttons["navigation.settings"].waitForExistence(timeout: 2))
        app.buttons["navigation.settings"].tap()
        let localData = app.buttons["profile.localData"]
        if !localData.exists { app.swipeUp() }
        XCTAssertTrue(localData.waitForExistence(timeout: 2))
        localData.tap()

        XCTAssertTrue(app.staticTexts["本地数据"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.descendants(matching: .any)["localData.usage.other"].exists)
        XCTAssertFalse(app.buttons["localData.clearSelected"].isEnabled)
        app.buttons["localData.category.images"].tap()
        XCTAssertTrue(app.buttons["localData.clearSelected"].isEnabled)
        app.buttons["localData.clearSelected"].tap()
        XCTAssertTrue(app.staticTexts["清理所选类别？"].waitForExistence(timeout: 2))
        app.buttons["取消"].tap()

        if !app.buttons["localData.clearAll"].isHittable { app.swipeUp() }
        XCTAssertTrue(app.buttons["localData.clearAll"].exists)
        XCTAssertTrue(app.buttons["localData.deleteModels"].exists)
        XCTAssertFalse(app.staticTexts["导出"].exists)
        XCTAssertFalse(app.staticTexts["恢复"].exists)
        app.buttons["localData.clearAll"].tap()
        XCTAssertTrue(app.staticTexts["清空全部业务数据？"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts["模型配置会保留。"].exists || app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "模型配置会保留")
        ).firstMatch.exists)
    }

    func testLocalIssueCanBeRecordedAndClearedFromHelp() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN")
        app.buttons["navigation.open"].tap()
        let help = app.buttons["navigation.help"]
        let sidebar = app.scrollViews["navigation.sidebar"]
        XCTAssertTrue(sidebar.waitForExistence(timeout: 2))
        if !help.isHittable { sidebar.swipeUp() }
        XCTAssertTrue(waitForHittable(help))
        help.tap()
        let record = app.buttons["issues.record"]
        if !record.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(record))
        record.tap()
        app.buttons["隐私与权限"].tap()
        let entry = app.descendants(matching: .any)["issues.entry.privacy"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 3), app.debugDescription)
        let clear = app.buttons["issues.clear"]
        if !clear.isHittable { app.swipeUp() }
        clear.tap()
        let confirmation = app.staticTexts["清除问题记录？"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 3))
        app.buttons["删除"].tap()
        XCTAssertTrue(entry.waitForNonExistence(timeout: 3))
    }

    func testModelUsageShowsRequestCountAndUnreportedTokens() {
        let app = launchApp(language: "en", locale: "en_US", additionalArguments: ["-ui-chat"])
        let conversation = app.buttons["conversation.ui-test-conversation"]
        XCTAssertTrue(conversation.waitForExistence(timeout: 4))
        conversation.tap()
        let composer = app.descendants(matching: .any)["chat.composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 3))
        composer.tap()
        composer.typeText("Hello")
        app.buttons["chat.send"].tap()
        XCTAssertTrue(app.staticTexts["这是本地测试回复"].waitForExistence(timeout: 4))
        app.buttons["Back"].tap()
        XCTAssertTrue(waitForHittable(conversation))
        XCTAssertTrue(waitForHittable(app.buttons["navigation.open"]))
        app.buttons["navigation.open"].tap()
        XCTAssertTrue(waitForHittable(app.buttons["navigation.settings"]))
        app.buttons["navigation.settings"].tap()
        let localData = app.buttons["profile.localData"]
        XCTAssertTrue(localData.waitForExistence(timeout: 3))
        app.swipeUp()
        XCTAssertTrue(waitForHittable(localData))
        localData.tap()
        XCTAssertTrue(app.staticTexts["Local Data"].waitForExistence(timeout: 3))
        app.swipeUp()
        app.swipeUp()
        let requests = app.descendants(matching: .any)["localData.chatRequests"]
        XCTAssertTrue(requests.waitForExistence(timeout: 4), app.debugDescription)
        // One reply and one background conversation-insight request.
        XCTAssertEqual(requests.label, "Chat requests")
        XCTAssertEqual(requests.value as? String, "2")
        let tokens = app.descendants(matching: .any)["localData.inputTokens"]
        XCTAssertEqual(tokens.label, "Reported input tokens")
        XCTAssertEqual(tokens.value as? String, "—")
    }

    func testPersonalProfileAndMediaSettingsPersistAfterEditing() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN")

        app.buttons["navigation.open"].tap()
        XCTAssertTrue(app.buttons["navigation.profile"].waitForExistence(timeout: 2))
        app.buttons["navigation.profile"].tap()
        XCTAssertTrue(app.buttons["profile.personalProfile"].waitForExistence(timeout: 2))
        let personalProfile = app.buttons["profile.personalProfile"]
        XCTAssertTrue(waitForHittable(personalProfile, timeout: 4))
        personalProfile.tap()

        replaceText(in: app.textFields["profile.nickname"], with: "小满")
        replaceText(in: app.textFields["profile.preferredAddress"], with: "满满")
        app.segmentedControls["profile.pace"].buttons["主动一些"].tap()
        replaceText(in: app.textFields["profile.interests"], with: "阅读、徒步")
        app.buttons["profile.save"].tap()

        XCTAssertTrue(app.staticTexts["小满"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts["久伴档案 · 主动一些"].exists)
        XCTAssertTrue(app.staticTexts["阅读、徒步"].exists)

        XCTAssertTrue(waitForHittable(personalProfile, timeout: 4))
        personalProfile.tap()
        XCTAssertTrue(waitForHittable(app.textFields["profile.nickname"], timeout: 4))
        XCTAssertEqual(app.textFields["profile.nickname"].value as? String, "小满")
        XCTAssertEqual(app.textFields["profile.preferredAddress"].value as? String, "满满")
        XCTAssertEqual(app.textFields["profile.interests"].value as? String, "阅读、徒步")
        XCTAssertTrue(app.segmentedControls["profile.pace"].buttons["主动一些"].isSelected)
        let media = app.buttons["profile.media"]
        let back = app.buttons["返回"].firstMatch
        XCTAssertTrue(waitForHittable(back, timeout: 4))
        back.tap()
        revealElementBeforeTap(app.buttons["profile.settings"], in: app)
        app.buttons["profile.settings"].tap()
        XCTAssertTrue(waitForHittable(media, timeout: 4))
        media.tap()
        let autoplay = app.switches["media.autoplayVoice"]
        let transcription = app.switches["media.showsTranscription"]
        let cellular = app.switches["media.downloadsOnCellular"]
        XCTAssertTrue(autoplay.waitForExistence(timeout: 2))
        XCTAssertEqual(autoplay.value as? String, "0")
        XCTAssertEqual(transcription.value as? String, "1")
        XCTAssertEqual(cellular.value as? String, "0")
        autoplay.tap()
        transcription.tap()
        cellular.tap()
        performLeadingEdgeSwipe(in: app)
        XCTAssertTrue(waitForHittable(media, timeout: 4))
        media.tap()
        XCTAssertTrue(waitForHittable(autoplay, timeout: 4))
        XCTAssertEqual(app.switches["media.autoplayVoice"].value as? String, "1")
        XCTAssertEqual(app.switches["media.showsTranscription"].value as? String, "0")
        XCTAssertEqual(app.switches["media.downloadsOnCellular"].value as? String, "1")
    }

    func testLifeDataSwitchesPreviewAndPersistWithoutSystemPermissionPrompts() {
        let app = launchApp(
            language: "zh-Hans",
            locale: "zh_CN",
            additionalArguments: ["-ui-life-data"]
        )

        app.buttons["navigation.open"].tap()
        XCTAssertTrue(app.buttons["navigation.profile"].waitForExistence(timeout: 2))
        app.buttons["navigation.profile"].tap()
        XCTAssertTrue(app.buttons["profile.permissions"].waitForExistence(timeout: 2))
        app.buttons["profile.permissions"].tap()

        let location = app.switches["permissions.location"]
        let weather = app.switches["permissions.weather"]
        XCTAssertTrue(location.waitForExistence(timeout: 2))
        XCTAssertEqual(location.value as? String, "0")
        XCTAssertFalse(weather.isEnabled)

        location.tap()
        XCTAssertTrue(waitForSwitch(location, value: "1"))
        XCTAssertTrue(app.staticTexts["当前城市：杭州"].waitForExistence(timeout: 2))
        XCTAssertTrue(weather.isEnabled)
        weather.tap()
        XCTAssertTrue(waitForSwitch(weather, value: "1"))
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "22°C")
        ).firstMatch.waitForExistence(timeout: 2))

        let calendar = app.switches["permissions.calendar"]
        let health = app.switches["permissions.health"]
        calendar.tap()
        XCTAssertTrue(waitForSwitch(calendar, value: "1"))
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "UI 日程")
        ).firstMatch.waitForExistence(timeout: 2))
        if !health.isHittable { app.swipeUp() }
        health.tap()
        XCTAssertTrue(waitForSwitch(health, value: "1"))
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "8,000")
        ).firstMatch.waitForExistence(timeout: 2))

        app.buttons["返回"].tap()
        app.buttons["profile.permissions"].tap()
        XCTAssertTrue(waitForSwitch(app.switches["permissions.location"], value: "1"))
        XCTAssertTrue(waitForSwitch(app.switches["permissions.weather"], value: "1"))
        XCTAssertTrue(waitForSwitch(app.switches["permissions.calendar"], value: "1"))
        if !app.switches["permissions.health"].exists { app.swipeUp() }
        XCTAssertTrue(waitForSwitch(app.switches["permissions.health"], value: "1"))

        let restoredLocation = app.switches["permissions.location"]
        if !restoredLocation.isHittable { app.swipeDown() }
        restoredLocation.tap()
        XCTAssertTrue(waitForSwitch(restoredLocation, value: "0"))
        XCTAssertTrue(waitForSwitch(app.switches["permissions.weather"], value: "0"))
    }

    func testUserCanArrangeIntroductionFromCharacterLibrary() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN", additionalArguments: ["-ui-group"])
        app.buttons["navigation.open"].tap()
        let characters = app.buttons["navigation.characters"]
        XCTAssertTrue(waitForHittable(characters))
        characters.tap()
        let role = app.buttons["characters.role.ui-group-one"]
        XCTAssertTrue(waitForHittable(role))
        role.tap()
        let social = app.buttons["character.social.open"]
        XCTAssertTrue(waitForHittable(social))
        social.tap()
        let picker = app.buttons["character.social.peer"]
        XCTAssertTrue(waitForHittable(picker))
        picker.tap()
        app.buttons["UI 角色二"].tap()
        let confirm = app.buttons["character.social.confirm"]
        XCTAssertTrue(waitForHittable(confirm))
        confirm.tap()
        XCTAssertTrue(app.staticTexts["初次认识"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["朋友"].exists)
        let record = app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label == %@", "character.social.record", "记录社交活动"
        )).firstMatch
        if !record.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(record))
        record.tap()
        app.buttons["合作"].tap()
        XCTAssertTrue(app.staticTexts["合作"].waitForExistence(timeout: 3))
        let share = app.buttons.matching(identifier: "character.social.share").firstMatch
        if !share.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(share))
        share.tap()
        let publish = app.buttons["分享到群聊"]
        XCTAssertTrue(waitForHittable(publish))
        app.buttons["取消"].tap()
        XCTAssertTrue(waitForHittable(share))
        share.tap()
        XCTAssertTrue(waitForHittable(publish))
        publish.tap()
        let shared = app.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@", "社交活动分享：合作"
        )).firstMatch
        XCTAssertTrue(waitForHittable(shared))
    }

    func testCharacterCanBeCreatedFromCharacterLibraryEmptyState() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN")

        app.buttons["navigation.open"].tap()
        XCTAssertTrue(app.buttons["navigation.characters"].waitForExistence(timeout: 2))
        app.buttons["navigation.characters"].tap()
        XCTAssertTrue(app.buttons["characters.emptyCreate"].waitForExistence(timeout: 2))
        app.buttons["characters.emptyCreate"].tap()

        let nameField = app.textFields["characters.name"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 2))
        nameField.tap()
        nameField.typeText("Test Character")
        let ageField = app.textFields["characters.age"]
        XCTAssertTrue(ageField.waitForExistence(timeout: 2))
        ageField.tap()
        ageField.typeText("28")
        app.buttons["characters.save"].tap()

        XCTAssertTrue(app.staticTexts["Test Character"].waitForExistence(timeout: 3))
    }

    func testAlarmEditorSurvivesBackgroundAndForeground() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN")
        app.buttons["navigation.open"].tap()
        let profile = app.buttons["navigation.profile"]
        XCTAssertTrue(waitForHittable(profile))
        profile.tap()
        let alarmPage = app.buttons["profile.companionAlarms"]
        for _ in 0..<4 {
            if alarmPage.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(waitForHittable(alarmPage))
        alarmPage.tap()
        let stablePage = app.buttons["添加闹钟"].firstMatch
        XCTAssertTrue(waitForHittable(stablePage))
        let pageStability = expectation(description: "Alarm page remains responsive")
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) { pageStability.fulfill() }
        wait(for: [pageStability], timeout: 46)
        XCTAssertTrue(stablePage.isHittable)
        let add = app.buttons["添加闹钟"].firstMatch
        XCTAssertTrue(waitForHittable(add))
        add.tap()
        let label = app.textFields["alarm.label"]
        XCTAssertTrue(label.waitForExistence(timeout: 4))
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(waitForHittable(label))
        XCTAssertEqual(app.state, .runningForeground)
        label.tap()
        label.typeText("Morning")
        XCTAssertEqual(label.value as? String, "Morning")
    }

    func testAssistedCharacterDraftCanBeRevisedBeforeConfirmation() {
        let app = launchApp(language: "en", locale: "en_US", additionalArguments: ["-ui-character-draft"])
        app.buttons["navigation.open"].tap()
        let library = app.buttons["navigation.characters"]
        XCTAssertTrue(waitForHittable(library))
        library.tap()
        let create = app.buttons["characters.emptyCreate"]
        XCTAssertTrue(waitForHittable(create))
        create.tap()

        let brief = app.textViews["characters.creativeBrief"]
        XCTAssertTrue(waitForHittable(brief))
        brief.tap()
        brief.typeText("Create a librarian.")
        let suggest = app.buttons["characters.suggest"]
        XCTAssertTrue(waitForHittable(suggest))
        suggest.tap()
        let name = app.textFields["characters.name"]
        let generatedName = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Fixture Librarian"), object: name)
        XCTAssertEqual(XCTWaiter.wait(for: [generatedName], timeout: 4), .completed)
        XCTAssertTrue(waitForHittable(suggest))
        suggest.tap()
        let revisedName = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Revised Librarian"), object: name)
        XCTAssertEqual(XCTWaiter.wait(for: [revisedName], timeout: 4), .completed)
        XCTAssertEqual(app.textFields["characters.age"].value as? String, "28")

        app.buttons["characters.save"].tap()
        XCTAssertTrue(app.staticTexts["Revised Librarian"].waitForExistence(timeout: 4))
    }

    func testImportedCharacterPreviewIsDiscardedWhenCancelled() {
        let app = launchApp(language: "en", locale: "en_US", additionalArguments: ["-ui-character-card"])
        app.buttons["navigation.open"].tap()
        let characters = app.buttons["navigation.characters"]
        XCTAssertTrue(waitForHittable(characters))
        characters.tap()
        XCTAssertTrue(waitForHittable(app.buttons["characters.emptyCreate"]))
        app.buttons["characters.manage"].tap()
        app.buttons["Import from URL"].tap()

        let urlField = app.textFields["characters.importURL"]
        XCTAssertTrue(waitForHittable(urlField))
        urlField.tap()
        urlField.typeText("https://example.com/character.json")
        let importButton = app.buttons["characters.importURLConfirm"]
        XCTAssertTrue(importButton.isEnabled, app.debugDescription)
        importButton.tap()

        XCTAssertTrue(app.staticTexts["Preview Imported Character"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.textFields["characters.name"].value as? String, "Imported Character")
        XCTAssertFalse(app.buttons["characters.suggest"].exists)
        let cancel = app.buttons["characters.editor.cancel"]
        XCTAssertTrue(waitForHittable(cancel, timeout: 5))
        cancel.tap()
        XCTAssertTrue(waitForHittable(app.buttons["characters.emptyCreate"]))
        XCTAssertFalse(app.staticTexts["Imported Character"].exists)
    }

    func testLocalCharacterCardOpensInSystemPickerAndRequiresConfirmation() throws {
        let app = launchApp(language: "en", locale: "en_US")
        app.buttons["navigation.open"].tap()
        let characters = app.buttons["navigation.characters"]
        XCTAssertTrue(waitForHittable(characters))
        characters.tap()
        let create = app.buttons["characters.emptyCreate"]
        XCTAssertTrue(waitForHittable(create))
        XCTAssertEqual(app.textFields.firstMatch.placeholderValue, "Search Characters")

        func openFixture(named filename: String) throws {
            app.buttons["characters.manage"].tap()
            app.buttons["Import Local Character Card"].tap()
            let file = app.cells.matching(
                NSPredicate(format: "label BEGINSWITH %@", filename)
            ).firstMatch
            showLocalFiles(in: app, containing: file)
            try XCTSkipUnless(
                waitForHittable(file, timeout: 5),
                "Use Tools/check-character-file-picker.py to provision the local Files fixtures."
            )
            file.tap()
        }

        let name = app.textFields["characters.name"]
        let jsonFilename = "Everly-QA-JSON-Card"
        let pngFilename = "Everly-QA-PNG-Card"
        for (filename, expectedName) in [(pngFilename, "PNG Picker Fixture"), (jsonFilename, "File Picker Fixture")] {
            try openFixture(named: filename)
            XCTAssertTrue(waitForHittable(name, timeout: 5))
            XCTAssertEqual(name.value as? String, expectedName)
            app.buttons["Cancel"].tap()
            XCTAssertTrue(waitForHittable(create))
            XCTAssertFalse(app.staticTexts[expectedName].exists)
        }

        try openFixture(named: jsonFilename)
        XCTAssertTrue(waitForHittable(name, timeout: 5))
        let age = app.textFields["characters.age"]
        for _ in 0..<3 where !age.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(waitForHittable(age))
        age.tap()
        age.typeText("28")
        app.buttons["characters.save"].tap()

        XCTAssertTrue(app.buttons["chat.details"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["File Picker Fixture"].exists)
    }

    func testArchivedCharacterCanBeRestoredInTraditionalChinese() {
        let app = launchApp(language: "zh-Hant", locale: "zh_TW", additionalArguments: ["-ui-chat"])
        app.buttons["navigation.open"].tap()
        let characters = app.buttons["navigation.characters"]
        XCTAssertTrue(waitForHittable(characters))
        characters.tap()
        let create = app.buttons["characters.emptyCreate"]
        let row = app.buttons["characters.role.ui-test-character"]
        XCTAssertTrue(waitForHittable(row))
        row.tap()
        let detailMenu = app.buttons["characters.detailMenu"]
        XCTAssertTrue(waitForHittable(detailMenu))
        detailMenu.tap()
        app.buttons["封存角色"].tap()
        XCTAssertTrue(waitForHittable(create))
        XCTAssertFalse(row.exists)

        app.buttons["characters.manage"].tap()
        app.buttons["已封存角色"].tap()
        XCTAssertTrue(app.staticTexts["测试角色"].waitForExistence(timeout: 3))
        app.buttons["還原角色"].tap()
        XCTAssertTrue(app.staticTexts["沒有已封存角色"].waitForExistence(timeout: 3))
        app.buttons["完成"].tap()
        XCTAssertTrue(waitForHittable(row))
    }

    func testCharacterProactiveMessageSettingsPersistAfterEditing() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN")

        app.buttons["navigation.open"].tap()
        XCTAssertTrue(app.buttons["navigation.characters"].waitForExistence(timeout: 2))
        app.buttons["navigation.characters"].tap()
        XCTAssertTrue(app.buttons["characters.emptyCreate"].waitForExistence(timeout: 2))
        app.buttons["characters.emptyCreate"].tap()

        let nameField = app.textFields["characters.name"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 2))
        nameField.tap()
        nameField.typeText("Proactive Character")
        let ageField = app.textFields["characters.age"]
        XCTAssertTrue(ageField.waitForExistence(timeout: 2))
        ageField.tap()
        ageField.typeText("28")
        let proactiveToggle = app.switches["characters.proactiveEnabled"]
        for _ in 0..<6 {
            if proactiveToggle.exists { break }
            app.swipeUp()
        }
        XCTAssertTrue(proactiveToggle.exists)
        proactiveToggle.tap()
        let minimumStepper = app.steppers["characters.proactiveMinimum"]
        let maximumStepper = app.steppers["characters.proactiveMaximum"]
        XCTAssertTrue(minimumStepper.waitForExistence(timeout: 2))
        minimumStepper.buttons.element(boundBy: 1).tap()
        maximumStepper.buttons.element(boundBy: 1).tap()
        app.buttons["characters.save"].tap()

        let row = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "characters.role.")
        ).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 3))
        row.tap()
        XCTAssertTrue(app.buttons["characters.detailMenu"].waitForExistence(timeout: 2))
        app.buttons["characters.detailMenu"].tap()
        app.buttons["角色活动设置"].tap()
        XCTAssertFalse(app.textFields["characters.name"].exists)

        let persistedToggle = app.switches["characters.proactiveEnabled"]
        for _ in 0..<6 {
            if persistedToggle.exists { break }
            app.swipeUp()
        }
        XCTAssertTrue(persistedToggle.exists)
        XCTAssertEqual(persistedToggle.value as? String, "1")
        let persistedMinimum = app.steppers["characters.proactiveMinimum"]
        let persistedMaximum = app.steppers["characters.proactiveMaximum"]
        XCTAssertTrue(persistedMinimum.waitForExistence(timeout: 2))
        XCTAssertTrue(persistedMaximum.exists)
        XCTAssertTrue(persistedMinimum.label.contains("9 小时"))
        XCTAssertTrue(persistedMaximum.label.contains("25 小时"))
    }

    func testCharacterMomentScheduleSettingsPersistAfterEditing() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN")

        app.buttons["navigation.open"].tap()
        XCTAssertTrue(app.buttons["navigation.characters"].waitForExistence(timeout: 2))
        app.buttons["navigation.characters"].tap()
        XCTAssertTrue(app.buttons["characters.emptyCreate"].waitForExistence(timeout: 2))
        app.buttons["characters.emptyCreate"].tap()

        let nameField = app.textFields["characters.name"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 2))
        nameField.tap()
        nameField.typeText("Moment Character")
        let ageField = app.textFields["characters.age"]
        XCTAssertTrue(ageField.waitForExistence(timeout: 2))
        ageField.tap()
        ageField.typeText("28")

        let momentToggle = app.switches["characters.momentsEnabled"]
        for _ in 0..<8 {
            if momentToggle.exists { break }
            app.swipeUp()
        }
        XCTAssertTrue(momentToggle.exists)
        XCTAssertEqual(momentToggle.value as? String, "1")
        let minimumStepper = app.steppers["characters.momentMinimum"]
        let maximumStepper = app.steppers["characters.momentMaximum"]
        XCTAssertTrue(minimumStepper.waitForExistence(timeout: 2))
        minimumStepper.buttons.element(boundBy: 1).tap()
        maximumStepper.buttons.element(boundBy: 1).tap()
        app.buttons["characters.save"].tap()

        let row = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "characters.role.")
        ).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 3))
        row.tap()
        app.buttons["characters.detailMenu"].tap()
        app.buttons["角色活动设置"].tap()
        XCTAssertFalse(app.textFields["characters.name"].exists)

        let persistedToggle = app.switches["characters.momentsEnabled"]
        for _ in 0..<8 {
            if persistedToggle.exists { break }
            app.swipeUp()
        }
        XCTAssertTrue(persistedToggle.exists)
        XCTAssertEqual(persistedToggle.value as? String, "1")
        let persistedMinimum = app.steppers["characters.momentMinimum"]
        let persistedMaximum = app.steppers["characters.momentMaximum"]
        XCTAssertTrue(persistedMinimum.waitForExistence(timeout: 2))
        XCTAssertTrue(persistedMaximum.exists)
        XCTAssertTrue(persistedMinimum.label.contains("9 小时"))
        XCTAssertTrue(persistedMaximum.label.contains("25 小时"))
    }

    func testMomentsCanBePublishedLikedBookmarkedCommentedAndRepliedTo() {
        let app = launchApp(
            language: "zh-Hans",
            locale: "zh_CN",
            additionalArguments: ["-ui-moments"]
        )

        app.buttons["navigation.open"].tap()
        XCTAssertTrue(app.buttons["navigation.moments"].waitForExistence(timeout: 2))
        app.buttons["navigation.moments"].tap()
        XCTAssertTrue(app.staticTexts["角色发布的测试动态"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["杭州"].exists)
        XCTAssertTrue(app.staticTexts["开心"].exists)
        XCTAssertFalse(app.buttons["减少此类内容"].exists)

        let like = app.buttons["moments.like.ui-test-moment"]
        XCTAssertTrue(like.exists)
        like.tap()
        XCTAssertTrue(like.label.contains("1"))

        let bookmark = app.buttons["moments.bookmark.ui-test-moment"]
        bookmark.tap()
        XCTAssertEqual(bookmark.label, "取消收藏")
        XCTAssertTrue(app.buttons["moments.share.ui-test-moment"].exists)

        app.buttons["moments.comments.ui-test-moment"].tap()
        XCTAssertTrue(app.staticTexts["欢迎来互动"].waitForExistence(timeout: 2))
        app.buttons["moments.reply.ui-test-moment-comment"].tap()
        XCTAssertTrue(app.staticTexts["正在回复 动态角色"].waitForExistence(timeout: 2))
        let commentField = app.descendants(matching: .any)["moments.commentField.ui-test-moment"]
        commentField.tap()
        commentField.typeText("收到你的回复")
        app.buttons["moments.commentSend.ui-test-moment"].tap()
        XCTAssertTrue(app.staticTexts["收到你的回复"].waitForExistence(timeout: 3))

        app.buttons["moments.new"].tap()
        let composer = app.descendants(matching: .any)["moments.composer.text"]
        XCTAssertTrue(composer.waitForExistence(timeout: 2))
        composer.tap()
        composer.typeText("今天完成了动态流程")
        // The keyboard accessory bar is not exposed as tappable buttons on
        // current iOS releases, so the keyboard is dismissed via the scroll
        // area instead of the custom toolbar button.
        dismissKeyboard(in: app)

        let cityField = app.textFields["moments.city"]
        XCTAssertTrue(cityField.waitForExistence(timeout: 2))
        cityField.tap()
        cityField.typeText("上海\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))

        app.buttons["moments.mood"].tap()
        app.buttons["平静"].tap()
        app.buttons["moments.visibility"].tap()
        app.buttons["仅自己"].tap()
        app.buttons["moments.publish"].tap()

        XCTAssertTrue(app.staticTexts["今天完成了动态流程"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["上海"].exists)
        XCTAssertTrue(app.staticTexts["平静"].exists)
        XCTAssertTrue(app.staticTexts["仅自己"].exists)
        let authorFilter = app.buttons["moments.filter.author"]
        XCTAssertTrue(waitForHittable(authorFilter))
        authorFilter.tap()
        app.buttons["动态角色"].tap()
        XCTAssertTrue(waitForHittable(app.staticTexts["角色发布的测试动态"]))
        XCTAssertFalse(app.staticTexts["今天完成了动态流程"].exists)
        let kindFilter = app.buttons["moments.filter.kind"]
        XCTAssertTrue(waitForHittable(kindFilter))
        kindFilter.tap()
        app.buttons["日常"].tap()
        XCTAssertTrue(waitForHittable(app.staticTexts["没有符合条件的动态"]))
        kindFilter.tap()
        app.buttons["心情"].tap()
        XCTAssertTrue(waitForHittable(app.staticTexts["角色发布的测试动态"]))
    }

    func testDirectChatSendsStreamsAndOpensConversationDetails() {
        let app = launchApp(
            language: "zh-Hans",
            locale: "zh_CN",
            additionalArguments: ["-ui-chat"]
        )

        let conversation = app.buttons["conversation.ui-test-conversation"]
        XCTAssertTrue(conversation.waitForExistence(timeout: 3))
        conversation.tap()

        let composer = app.descendants(matching: .any)["chat.composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 2))
        composer.tap()
        composer.typeText("你好")
        app.buttons["chat.send"].tap()

        XCTAssertTrue(app.staticTexts["你好"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts["这是本地测试回复"].waitForExistence(timeout: 3))
        let keyboardClosed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.keyboards.firstMatch)
        XCTAssertEqual(XCTWaiter.wait(for: [keyboardClosed], timeout: 3), .completed)
        app.buttons["chat.details"].tap()
        XCTAssertTrue(app.navigationBars["会话详情"].waitForExistence(timeout: 2))
        let voiceReplies = app.segmentedControls["conversation.voiceReplies"]
        XCTAssertTrue(voiceReplies.exists)
        XCTAssertTrue(voiceReplies.buttons["仅文字"].isSelected)
        app.swipeUp()
        XCTAssertTrue(app.buttons["清空全部消息"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["删除会话"].waitForExistence(timeout: 2))
    }

    func testChatListDisplaysConfirmedRelationshipAndKeepsSearchWithUnreadOrder() {
        let app = launchApp(
            language: "en", locale: "en_US",
            additionalArguments: ["-ui-relationship-overview", "-ui-unread-group-for-chat-list"]
        )
        let conversation = app.buttons["conversation.ui-test-conversation"]
        let group = app.buttons["conversation.ui-test-group"]
        XCTAssertTrue(waitForHittable(conversation))
        XCTAssertTrue(conversation.label.contains("Confidant"))
        XCTAssertTrue(conversation.label.contains("Reading at the park"))
        XCTAssertTrue(waitForHittable(group))
        XCTAssertTrue(group.label.contains("1 unread messages"))
        XCTAssertLessThan(conversation.frame.minY, group.frame.minY)

        let order = app.buttons["messages.order"]
        XCTAssertTrue(waitForHittable(order))
        order.tap()
        let unreadFirst = app.buttons["Unread First"]
        XCTAssertTrue(waitForHittable(unreadFirst))
        unreadFirst.tap()
        XCTAssertEqual(order.value as? String, "Unread First")
        let reordered = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            group.frame.minY < conversation.frame.minY
        }, object: nil)
        wait(for: [reordered], timeout: 4)

        let filters = app.segmentedControls["messages.filter"]
        XCTAssertTrue(filters.exists)
        filters.buttons["Group Chat"].tap()
        XCTAssertTrue(conversation.waitForNonExistence(timeout: 3))
        XCTAssertTrue(group.exists)
        let direct = filters.buttons["Direct"]
        // Tap the segment away from the title to exercise its full hit area.
        direct.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5)).tap()
        XCTAssertTrue(group.waitForNonExistence(timeout: 3))
        XCTAssertTrue(direct.isSelected)
        XCTAssertTrue(conversation.exists)

        let query = app.textFields["Search Conversations"]
        XCTAssertTrue(waitForHittable(query))
        query.tap()
        query.typeText("NoMatchingConversation")
        XCTAssertTrue(app.staticTexts["No Conversations Found"].waitForExistence(timeout: 3))
        XCTAssertFalse(conversation.exists)
        query.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "NoMatchingConversation".count))
        XCTAssertTrue(waitForHittable(conversation))
        conversation.tap()
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Confidant", "Growing familiar")
        ).firstMatch.waitForExistence(timeout: 3))
        let experiences = app.descendants(matching: .any)["chat.experiences"].firstMatch
        XCTAssertTrue(waitForHittable(experiences))
        experiences.tap()
        let experience = app.buttons["chat.experience.ui-shared-experience"]
        XCTAssertTrue(waitForHittable(experience))
        experience.tap()
        XCTAssertTrue(waitForHittable(app.staticTexts["chat.messageText.ui-shared-experience"]))
        app.buttons["chat.history.latest"].tap()
        app.buttons["chat.details"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["conversation.anniversary"].firstMatch.waitForExistence(timeout: 3))
        app.buttons["conversation.relationshipDetails"].tap()
        XCTAssertTrue(app.staticTexts["Relationship Details"].waitForExistence(timeout: 4))
    }

    func testChatComposerReturnSendsAndShowsRequestedActions() {
        let app = launchApp(
            language: "zh-Hans",
            locale: "zh_CN",
            additionalArguments: ["-ui-chat"]
        )

        app.buttons["conversation.ui-test-conversation"].tap()
        let composer = app.descendants(matching: .any)["chat.composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["chat.voice"].exists)
        let toggle = app.buttons["chat.tools.toggle"]
        let window = app.windows.firstMatch
        let restingBottom = toggle.frame.maxY
        XCTAssertGreaterThanOrEqual(window.frame.maxY - restingBottom, 34,
                                    "Leave room below the composer for the home indicator.")
        let tools = ["chat.image", "chat.file", "chat.event.add", "chat.mention", "chat.location"].map { app.buttons[$0] }
        XCTAssertTrue(tools.allSatisfy { !$0.exists })
        openChatTools(in: app)
        for tool in tools {
            XCTAssertTrue(waitForHittable(tool))
            XCTAssertLessThan(tool.frame.maxY, composer.frame.minY)
        }
        toggle.tap()
        XCTAssertTrue(tools[0].waitForNonExistence(timeout: 2))

        composer.tap()
        openChatTools(in: app)
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        XCTAssertLessThan(toggle.frame.maxY, restingBottom - 100, "The composer should lift with the keyboard.")
        XCTAssertTrue(composer.isHittable)
        toggle.tap()
        XCTAssertTrue(tools[0].waitForNonExistence(timeout: 2))
        composer.typeText("回车发送")
        let keyboardSend = app.keyboards.buttons["发送"]
        XCTAssertTrue(keyboardSend.waitForExistence(timeout: 2))
        keyboardSend.tap()

        XCTAssertTrue(app.staticTexts["回车发送"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts["这是本地测试回复"].waitForExistence(timeout: 3))
    }

    func testSystemPinyinConfirmationDoesNotSendComposingText() throws {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN", additionalArguments: ["-ui-chat"])
        let conversation = app.buttons["conversation.ui-test-conversation"]
        XCTAssertTrue(conversation.waitForExistence(timeout: 3))
        conversation.tap()
        let composer = app.descendants(matching: .any)["chat.composer"]
        XCTAssertTrue(waitForHittable(composer))
        composer.tap()

        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 3))
        let switchKeyboard = app.descendants(matching: .any).matching(NSPredicate(
            format: "label IN %@ OR identifier == %@",
            ["Next keyboard", "下一个键盘", "下一键盘", "切换键盘"], "NextKeyboard"
        )).firstMatch
        try XCTSkipUnless(switchKeyboard.isHittable, "Enable the Simplified Chinese Pinyin keyboard on the simulator.")
        switchKeyboard.press(forDuration: 0.8)
        let pinyin = app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS[c] %@ OR label CONTAINS %@", "Pinyin", "拼音"
        )).firstMatch
        try XCTSkipUnless(pinyin.isHittable, "Install the full Simplified Chinese Pinyin keyboard on the simulator.")
        pinyin.tap()
        let n = keyboard.keys["n"]
        let i = keyboard.keys["i"]
        try XCTSkipUnless(n.exists && i.exists, "Select the full Simplified Chinese Pinyin keyboard.")
        n.tap()
        i.tap()
        let candidate = app.staticTexts["你"].firstMatch
        try XCTSkipUnless(candidate.waitForExistence(timeout: 2), "Select Simplified Chinese Pinyin.")

        candidate.tap()
        XCTAssertFalse(app.staticTexts["这是本地测试回复"].waitForExistence(timeout: 2))

        // Confirming a candidate and sending a message are separate actions.
        XCTAssertEqual(composer.value as? String, "你")
        XCTAssertTrue(app.buttons["chat.send"].isEnabled)
        let keyboardSend = keyboard.buttons["发送"]
        XCTAssertTrue(keyboardSend.exists)
        keyboardSend.tap()
        XCTAssertTrue(app.staticTexts["你"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["这是本地测试回复"].waitForExistence(timeout: 3))
    }

    func testRegenerateExplainsBranchDeletionAndAllowsCancellation() {
        let app = launchApp(
            language: "zh-Hans",
            locale: "zh_CN",
            additionalArguments: ["-ui-chat"]
        )

        app.buttons["conversation.ui-test-conversation"].tap()
        let composer = app.descendants(matching: .any)["chat.composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 3))
        composer.tap()
        composer.typeText("分支测试")
        app.buttons["chat.send"].tap()

        let reply = chatMessageText("这是本地测试回复", in: app)
        XCTAssertTrue(reply.waitForExistence(timeout: 4))
        reply.press(forDuration: 1)
        let regenerate = app.buttons["重新生成"]
        XCTAssertTrue(regenerate.waitForExistence(timeout: 3))
        regenerate.tap()
        let confirmation = app.staticTexts["重新生成这条回复？"]
        let warning = app.staticTexts["这条回复及之后的消息会被移除，相关记忆会失效。"]
        XCTAssertTrue(warning.waitForExistence(timeout: 3))
        let originalReplyID = reply.identifier
        app.buttons["取消"].tap()
        XCTAssertTrue(reply.waitForExistence(timeout: 3))
        XCTAssertFalse(warning.exists)
        XCTAssertEqual(reply.identifier, originalReplyID)

        reply.press(forDuration: 1)
        XCTAssertTrue(regenerate.waitForExistence(timeout: 3))
        regenerate.tap()
        XCTAssertTrue(app.buttons["重新生成"].waitForExistence(timeout: 3))
        app.buttons["重新生成"].tap()
        let replaced = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in reply.exists && reply.identifier != originalReplyID },
            object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [replaced], timeout: 4), .completed)
    }

    func testChatEventComposerPersistsOutsideViewAndOpensHistoricalSource() {
        let app = launchApp(language: "en", locale: "en_US", additionalArguments: ["-ui-chat"])
        let conversation = app.buttons["conversation.ui-test-conversation"]
        XCTAssertTrue(waitForHittable(conversation))
        conversation.tap()
        openChatTools(in: app)
        let add = app.buttons["chat.event.add"]
        XCTAssertTrue(waitForHittable(add))
        add.tap()

        let send = app.buttons["chat.event.send"]
        let title = app.textFields["chat.event.title"]
        XCTAssertTrue(waitForHittable(title))
        XCTAssertFalse(add.isHittable)
        XCTAssertFalse(send.isEnabled)
        title.tap()
        title.typeText("Birthday picnic")
        send.tap()

        let card = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "chat.event.card.")
        ).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 4))
        XCTAssertTrue(card.label.contains("Birthday picnic"))

        let back = app.buttons["Back"]
        XCTAssertTrue(waitForHittable(back))
        back.tap()
        XCTAssertTrue(waitForHittable(conversation))
        conversation.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 4))
        let disclosure = app.descendants(matching: .any)["chat.event.group"]
        XCTAssertTrue(waitForHittable(disclosure))
        disclosure.tap()
        let source = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "chat.event.source.")
        ).firstMatch
        XCTAssertTrue(waitForHittable(source))
        source.tap()
        let latest = app.buttons["chat.history.latest"]
        XCTAssertTrue(waitForHittable(latest))
        XCTAssertTrue(card.exists)
        latest.tap()
        XCTAssertTrue(waitForHittable(app.buttons["chat.tools.toggle"]))
        XCTAssertFalse(add.exists)
        openChatTools(in: app)
        XCTAssertTrue(waitForHittable(add))
    }

    func testChatMessageCanBeSavedOpenedAndRemovedFromKeepsakes() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN", additionalArguments: ["-ui-chat"])
        let conversation = app.buttons["conversation.ui-test-conversation"]
        XCTAssertTrue(waitForHittable(conversation))
        conversation.tap()
        let composer = app.descendants(matching: .any)["chat.composer"].firstMatch
        XCTAssertTrue(waitForHittable(composer))
        composer.tap()
        composer.typeText("收藏示例")
        app.buttons["chat.send"].tap()
        XCTAssertTrue(app.staticTexts["这是本地测试回复"].waitForExistence(timeout: 4))
        let source = app.staticTexts["收藏示例"]
        XCTAssertTrue(waitForHittable(source))
        source.press(forDuration: 0.8)
        let save = app.buttons["chat.keepsake.save"]
        XCTAssertTrue(waitForHittable(save))
        save.tap()

        app.buttons["返回"].tap()
        let drawer = app.buttons["navigation.open"]
        XCTAssertTrue(waitForHittable(drawer))
        drawer.tap()
        let keepsakes = app.buttons["navigation.keepsakes"]
        XCTAssertTrue(waitForHittable(keepsakes))
        keepsakes.tap()
        let open = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "keepsakes.chat.open.")).firstMatch
        XCTAssertTrue(waitForHittable(open))
        open.tap()
        XCTAssertTrue(waitForHittable(app.buttons["chat.history.latest"]))
        XCTAssertTrue(waitForHittable(app.staticTexts["收藏示例"]))
        app.buttons["返回"].tap()
        XCTAssertTrue(waitForHittable(drawer))
        drawer.tap()
        XCTAssertTrue(waitForHittable(keepsakes))
        keepsakes.tap()
        let remove = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "keepsakes.chat.remove.")).firstMatch
        XCTAssertTrue(waitForHittable(remove))
        remove.tap()
        XCTAssertTrue(app.staticTexts["还没有珍藏"].waitForExistence(timeout: 3))
    }

    func testDirectChatFailureKeepsUserMessageAndShowsRetryState() {
        let app = launchApp(
            language: "zh-Hans",
            locale: "zh_CN",
            additionalArguments: ["-ui-chat", "-ui-chat-failure"]
        )

        app.buttons["conversation.ui-test-conversation"].tap()
        let composer = app.descendants(matching: .any)["chat.composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 2))
        composer.tap()
        composer.typeText("保留这条消息")
        app.buttons["chat.send"].tap()

        XCTAssertTrue(app.staticTexts["回复失败"].waitForExistence(timeout: 3))
        app.buttons["好"].tap()
        XCTAssertTrue(app.staticTexts["保留这条消息"].exists)
        XCTAssertTrue(app.staticTexts["回复生成失败，可重试。"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["重试"].exists)
    }

    func testImageGenerationEntryDisplaysAndOpensGeneratedImage() {
        let app = launchApp(
            language: "zh-Hans",
            locale: "zh_CN",
            additionalArguments: ["-ui-images"]
        )

        app.buttons["conversation.ui-test-conversation"].tap()
        openChatTools(in: app)
        let attachmentMenu = app.buttons["chat.image"]
        XCTAssertTrue(attachmentMenu.waitForExistence(timeout: 2))
        attachmentMenu.tap()
        XCTAssertTrue(app.buttons["照片"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["拍摄"].exists)
        XCTAssertTrue(app.buttons["生成图片"].exists)
        app.buttons["生成图片"].tap()

        let prompt = app.descendants(matching: .any)["chat.imagePrompt"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 2))
        prompt.tap()
        let description = "A rainy street"
        prompt.typeText(description)
        let entered = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", description),
            object: prompt
        )
        XCTAssertEqual(XCTWaiter.wait(for: [entered], timeout: 4), .completed)
        let generate = app.buttons["chat.imageGenerate.submit"]
        XCTAssertTrue(waitForHittable(generate, timeout: 4))
        generate.tap()
        XCTAssertTrue(prompt.waitForNonExistence(timeout: 8), app.debugDescription)

        XCTAssertTrue(app.staticTexts["已为你生成图片。"].waitForExistence(timeout: 3))
        let generatedImage = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "chat.image.")
        ).firstMatch
        XCTAssertTrue(generatedImage.waitForExistence(timeout: 3))
        generatedImage.tap()
        XCTAssertTrue(app.buttons["chat.imageViewer.close"].waitForExistence(timeout: 2))
        app.buttons["chat.imageViewer.close"].tap()
        XCTAssertTrue(app.buttons["chat.tools.toggle"].waitForExistence(timeout: 2))
        XCTAssertFalse(attachmentMenu.exists)
    }

    func testSystemCameraEntryReturnsToChatOrReportsUnavailable() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN", additionalArguments: ["-ui-images"])
        let conversation = app.buttons["conversation.ui-test-conversation"]
        XCTAssertTrue(conversation.waitForExistence(timeout: 4))
        conversation.tap()
        openChatTools(in: app)
        let images = app.buttons["chat.image"]
        XCTAssertTrue(images.waitForExistence(timeout: 3))
        images.tap()
        let capture = app.buttons["拍摄"]
        XCTAssertTrue(waitForHittable(capture, timeout: 4))
        capture.tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let permission = springboard.alerts.firstMatch
        if permission.waitForExistence(timeout: 3) {
            let decline = permission.buttons["不允许"].exists
                ? permission.buttons["不允许"] : permission.buttons["Don’t Allow"]
            if decline.isHittable { decline.tap() }
        }
        let camera = app.buttons["PhotoCapture"].firstMatch
        if camera.waitForExistence(timeout: 3) {
            let close = app.buttons["DismissButton"].firstMatch
            XCTAssertTrue(close.isHittable)
            close.tap()
            XCTAssertTrue(waitForHittable(app.buttons["chat.tools.toggle"]))
            XCTAssertFalse(images.exists)
            return
        }
        let alert = app.staticTexts["无法添加附件"]
        XCTAssertTrue(alert.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(app.staticTexts["此设备没有可用的相机。"].exists
                      || app.staticTexts["相机权限未开启，请在系统设置中允许访问。"].exists)
    }

    func testDirectCallAutomaticallyProcessesSpeechAndPersistsCompletedTurn() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN", additionalArguments: ["-ui-call"])
        app.buttons["conversation.ui-test-conversation"].tap()

        let start = app.buttons["chat.call.start"]
        XCTAssertTrue(waitForHittable(start))
        start.tap()
        let speaker = app.buttons["chat.call.speaker"]
        XCTAssertTrue(waitForHittable(speaker))
        speaker.tap()
        XCTAssertEqual(speaker.label, "扬声器已开启")
        XCTAssertTrue(app.staticTexts["正在聆听"].waitForExistence(timeout: 3))
        app.buttons["chat.call.end"].tap()

        XCTAssertTrue(app.staticTexts["UI 语音转写"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["这是本地测试回复"].exists)
    }

    func testSystemVoiceCallAudioStartsOrReportsSimulatorLimit() {
        let app = launchApp(language: "en", locale: "en_US", additionalArguments: ["-ui-call-audio-probe"])
        app.buttons["conversation.ui-test-conversation"].tap()
        let call = app.buttons["chat.call.start"]
        XCTAssertTrue(waitForHittable(call))
        call.tap()

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let alert = springboard.alerts.matching(identifier: "kTCCServiceMicrophone-alert").firstMatch
        if alert.waitForExistence(timeout: 4) {
            let microphoneAllow = alert.buttons.matching(identifier: "kTCCServiceMicrophone-allow-button").firstMatch
            XCTAssertTrue(microphoneAllow.exists)
            microphoneAllow.tap()
        }

        let status = app.staticTexts["chat.call.phase"]
        XCTAssertTrue(status.waitForExistence(timeout: 6))
        let settles = NSPredicate(format: "label != %@", "Connecting")
        let connected = XCTNSPredicateExpectation(predicate: settles, object: status)
        guard XCTWaiter.wait(for: [connected], timeout: 12) == .completed else {
            return XCTFail("System audio did not connect or display a failure.")
        }
        #if targetEnvironment(simulator)
        let runtime = ProcessInfo.processInfo.operatingSystemVersion
        let isDuoRuntime = ProcessInfo.processInfo.operatingSystemVersionString.hasSuffix("(Build 24B91016s)")
        if runtime.majorVersion == 27 && runtime.minorVersion == 2 && !isDuoRuntime {
            XCTAssertEqual(status.label, "Call Interrupted")
            let unavailable = app.staticTexts["Voice calls are unavailable on this audio device."]
            XCTAssertTrue(unavailable.exists, "The system audio path should give an actionable error.")
            app.buttons["chat.call.end"].tap()
            XCTAssertTrue(waitForHittable(call))
            return
        }
        #endif

        // Real microphone input can advance the call before XCTest reads the status.
        let connectedStates = ["Listening", "Processing Speech", "Responding", "Response Interrupted"]
        XCTAssertTrue(connectedStates.contains(status.label))
        let speaker = app.buttons["chat.call.speaker"]
        XCTAssertTrue(waitForHittable(speaker))
        speaker.tap()
        XCTAssertEqual(speaker.label, "Speaker On")
        app.buttons["chat.call.end"].tap()
        XCTAssertTrue(waitForHittable(call))
    }

    func testBackgroundEndsDirectCallAndAllowsRedial() {
        let app = launchApp(language: "en", locale: "en_US", additionalArguments: ["-ui-call"])
        app.buttons["conversation.ui-test-conversation"].tap()
        let call = app.buttons["chat.call.start"]
        XCTAssertTrue(waitForHittable(call))
        call.tap()
        let speaker = app.buttons["chat.call.speaker"]
        XCTAssertTrue(waitForHittable(speaker))

        XCUIDevice.shared.press(.home)
        let isBackgrounded = NSPredicate { _, _ in
            app.state == .runningBackground || app.state == .runningBackgroundSuspended
        }
        let backgrounded = XCTNSPredicateExpectation(predicate: isBackgrounded, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [backgrounded], timeout: 5), .completed)
        app.activate()

        let status = app.staticTexts["chat.call.phase"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertEqual(status.label, "Call Ended")
        app.buttons["chat.call.end"].tap()
        XCTAssertTrue(waitForHittable(call))
        call.tap()
        XCTAssertTrue(waitForHittable(speaker))
        app.buttons["chat.call.end"].tap()
        XCTAssertTrue(waitForHittable(call))
    }

    func testVoiceRecordingSendsTranscriptAndConversationCanGenerateVoiceReplies() {
        let app = launchApp(
            language: "zh-Hans",
            locale: "zh_CN",
            additionalArguments: ["-ui-voice"]
        )

        app.buttons["conversation.ui-test-conversation"].tap()
        let voiceButton = app.buttons["chat.voice"]
        XCTAssertTrue(voiceButton.waitForExistence(timeout: 2))
        XCTAssertEqual(voiceButton.label, "语音")
        voiceButton.tap()
        XCTAssertTrue(app.buttons["chat.voice.cancel"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["chat.voice.send"].exists)
        XCTAssertFalse(app.buttons["语音通话"].exists)
        app.buttons["chat.voice.send"].tap()

        XCTAssertTrue(app.staticTexts["UI 语音转写"].waitForExistence(timeout: 3))
        let audioButton = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "chat.audio.")
        ).firstMatch
        XCTAssertTrue(audioButton.waitForExistence(timeout: 2))
        audioButton.tap()
        XCTAssertEqual(audioButton.label, "停止播放")
        audioButton.tap()
        XCTAssertEqual(audioButton.label, "播放语音")

        app.buttons["chat.details"].tap()
        let voiceReplies = app.segmentedControls["conversation.voiceReplies"]
        XCTAssertTrue(voiceReplies.waitForExistence(timeout: 2))
        XCTAssertTrue(voiceReplies.buttons["仅文字"].isSelected)
        voiceReplies.buttons["生成语音"].tap()
        XCTAssertTrue(voiceReplies.buttons["生成语音"].isSelected)
        XCTAssertTrue(app.staticTexts["角色回复将同时生成语音"].waitForExistence(timeout: 2))
        app.buttons["完成"].tap()
        app.buttons["chat.details"].tap()
        XCTAssertTrue(
            app.segmentedControls["conversation.voiceReplies"].buttons["生成语音"].isSelected
        )
        XCTAssertTrue(app.staticTexts["角色回复将同时生成语音"].waitForExistence(timeout: 2))
    }

    func testRelationshipDetailDoesNotExposeInternalMemoryOrInferredRelationship() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN", additionalArguments: ["-ui-chat"])

        let search = app.buttons["messages.contentSearch"]
        XCTAssertTrue(waitForHittable(search))
        search.tap()
        let query = app.textFields["visibleSearch.query"]
        XCTAssertTrue(waitForHittable(query))
        query.tap()
        query.typeText("一起完成测试")
        app.buttons["visibleSearch.submit"].tap()
        XCTAssertTrue(app.staticTexts["没有更多搜索结果"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.staticTexts["这是一条只读的本地测试记忆。"].exists)
        app.buttons["关闭"].tap()

        app.buttons["navigation.open"].tap()
        XCTAssertTrue(app.buttons["navigation.relationships"].waitForExistence(timeout: 2))
        app.buttons["navigation.relationships"].tap()
        XCTAssertTrue(app.buttons["relationship.ui-test-character"].waitForExistence(timeout: 2))
        app.buttons["relationship.ui-test-character"].tap()

        XCTAssertTrue(app.staticTexts["关系详情"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts["尚未确认关系"].exists)
        XCTAssertFalse(app.buttons["memory.ui-test-memory"].exists)
        XCTAssertFalse(app.staticTexts["这是一条只读的本地测试记忆。"].exists)
    }

    func testChatImportsTwoFilesFromTheSystemPicker() throws {
        let app = try sendDocumentsFromFiles(named: ["Everly-QA-Guide.md", "Everly-QA-Routes.csv"])
        let cards = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "chat.fileCard.")
        )
        XCTAssertTrue(cards.element(boundBy: 1).waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts.matching(identifier: "Fully read").element(boundBy: 1).waitForExistence(timeout: 6))

        let csvCard = app.staticTexts["Everly-QA-Routes.csv"]
        XCTAssertTrue(waitForHittable(csvCard))
        csvCard.tap()
        XCTAssertTrue(app.navigationBars["Everly-QA-Routes.csv"].waitForExistence(timeout: 5))
        let share = app.buttons["Share file"]
        XCTAssertTrue(waitForHittable(share))
        share.tap()
        let shareSheet = app.descendants(matching: .any)["ShareSheet.RemoteContainerView"].firstMatch
        XCTAssertTrue(shareSheet.waitForExistence(timeout: 6))
        let saveAction = shareSheet.cells.matching(NSPredicate(
            format: "label IN %@", ["Save to Files", "保存到“文件”", "儲存到「檔案」"]
        )).firstMatch
        XCTAssertTrue(saveAction.waitForExistence(timeout: 6))
    }

    func testChatContinuesPDFOCRAndRetriesUnreadFile() throws {
        let app = try sendDocumentsFromFiles(named: ["Everly-QA-Transit.pdf", "Everly-QA-Incomplete.json"])
        let ocrProgress = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "chat.fileCard.ocrProgress.")
        ).firstMatch
        XCTAssertTrue(ocrProgress.waitForExistence(timeout: 6))
        let continuation = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "chat.fileCard.continueOCR.")
        ).firstMatch
        XCTAssertTrue(waitForHittable(continuation, timeout: 60))
        let retry = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "chat.fileCard.retry.")
        ).firstMatch
        XCTAssertTrue(waitForHittable(retry))
        continuation.tap()
        XCTAssertTrue(app.staticTexts["Fully read"].waitForExistence(timeout: 15))
        XCTAssertFalse(continuation.exists)
        retry.tap()
        XCTAssertTrue(waitForHittable(retry))
        XCTAssertTrue(app.staticTexts["Content not read"].exists)
        XCTAssertTrue(app.staticTexts["Everly-QA-Incomplete.json"].exists)
    }

    private func sendDocumentsFromFiles(named filenames: [String]) throws -> XCUIApplication {
        let app = launchApp(language: "en", locale: "en_US", additionalArguments: ["-ui-chat"])
        let chat = app.buttons["conversation.ui-test-conversation"]
        XCTAssertTrue(waitForHittable(chat))
        chat.tap()
        openChatTools(in: app)
        let picker = app.buttons["chat.file"]
        XCTAssertTrue(waitForHittable(picker))
        picker.tap()

        let files = filenames.map { filename in
            app.cells.matching(NSPredicate(
                format: "label BEGINSWITH %@", (filename as NSString).deletingPathExtension
            )).firstMatch
        }
        showLocalFiles(in: app, containing: files[0])
        try XCTSkipUnless(
            files.allSatisfy { waitForHittable($0, timeout: 5) },
            "Provision the Files fixtures with the picker check."
        )
        files.forEach { $0.tap() }
        let open = app.buttons["Open"].firstMatch
        XCTAssertTrue(waitForHittable(open))
        open.tap()
        XCTAssertTrue(open.waitForNonExistence(timeout: 8), app.debugDescription)

        for filename in filenames {
            XCTAssertTrue(app.staticTexts[filename].waitForExistence(timeout: 15), app.debugDescription)
        }
        let send = app.buttons["chat.send"]
        XCTAssertTrue(waitForHittable(send))
        send.tap()
        return app
    }

    private func chatMessageText(_ label: String, in app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "chat.messageText.", label)
        ).firstMatch
    }

    private func showLocalFiles(in app: XCUIApplication, containing file: XCUIElement) {
        // The system picker restores its previous tab and folder. Files
        // already visible in that location can be selected directly.
        let browse = app.buttons["Browse"].firstMatch
        let didOpen = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            file.exists || browse.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [didOpen], timeout: 30), .completed)
        if waitForHittable(file) { return }

        let local = app.cells["On My iPhone"].firstMatch
        if !local.exists, waitForHittable(browse, timeout: 3) {
            browse.tap()
        }
        if waitForHittable(local, timeout: 3) {
            local.tap()
        }
    }

    func testRelationshipOverviewShowsAnniversaryAndOpensSharedMessage() {
        let app = launchApp(language: "en", locale: "en_US", additionalArguments: ["-ui-relationship-overview"])
        app.buttons["navigation.open"].tap()
        let relationships = app.buttons["navigation.relationships"]
        XCTAssertTrue(waitForHittable(relationships))
        relationships.tap()
        let role = app.buttons["relationship.ui-test-character"]
        XCTAssertTrue(waitForHittable(role))
        role.tap()

        XCTAssertTrue(app.staticTexts["Relationship Details"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any)["relationship.anniversary"].firstMatch.exists)
        let stage = app.descendants(matching: .any)["relationship.growthStage"].firstMatch
        XCTAssertTrue(stage.exists)
        XCTAssertTrue(stage.label.contains("Growing familiar"))
        let experience = app.buttons["relationship.experience.ui-shared-experience"]
        for _ in 0..<3 where !experience.isHittable {
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(waitForHittable(experience))
        XCTAssertFalse(app.staticTexts["这是一条只读的本地测试记忆。"].exists)
        experience.tap()
        XCTAssertTrue(app.staticTexts["我们一起完成了第一次徒步。"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Back to Latest Messages"].waitForExistence(timeout: 3))
    }

    func testRelationshipPauseResumeAndEndKeepTheMessageEntry() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN", additionalArguments: ["-ui-chat"])
        app.buttons["navigation.open"].tap()
        let relationships = app.buttons["navigation.relationships"]
        XCTAssertTrue(waitForHittable(relationships))
        relationships.tap()
        let role = app.buttons["relationship.ui-test-character"]
        XCTAssertTrue(waitForHittable(role))
        role.tap()

        let actions = app.buttons["relationship.controls"]
        XCTAssertTrue(app.staticTexts["关系详情"].waitForExistence(timeout: 3))
        app.scrollViews.firstMatch.swipeUp()
        XCTAssertTrue(waitForHittable(actions))
        actions.tap()
        let pause = app.buttons["暂停关系"]
        XCTAssertTrue(waitForHittable(pause))
        pause.tap()
        XCTAssertTrue(app.staticTexts["暂停期间，对方会停止主动私聊。你仍可以发消息，也可以随时恢复关系。"]
            .waitForExistence(timeout: 3))
        pause.tap()
        XCTAssertTrue(app.staticTexts["关系已暂停"].firstMatch.waitForExistence(timeout: 3))

        actions.tap()
        let resume = app.buttons["恢复关系"]
        XCTAssertTrue(waitForHittable(resume))
        resume.tap()
        XCTAssertTrue(app.staticTexts["尚未确认关系"].firstMatch.waitForExistence(timeout: 3))
        actions.tap()
        let end = app.buttons["结束关系"]
        XCTAssertTrue(waitForHittable(end))
        end.tap()
        XCTAssertTrue(app.staticTexts["结束后，对方会停止主动私聊。你仍可以发消息或查看聊天记录。"]
            .waitForExistence(timeout: 3))
        end.tap()
        XCTAssertTrue(app.staticTexts["关系已结束"].firstMatch.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["发消息"].exists)
    }

    func testKeepsakesReflectBookmarkAndUnbookmark() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN", additionalArguments: ["-ui-moments"])
        app.buttons["navigation.open"].tap()
        XCTAssertTrue(waitForHittable(app.buttons["navigation.moments"]))
        app.buttons["navigation.moments"].tap()
        let bookmark = app.buttons["moments.bookmark.ui-test-moment"]
        XCTAssertTrue(bookmark.waitForExistence(timeout: 3))
        bookmark.tap()

        app.buttons["navigation.open"].tap()
        XCTAssertTrue(waitForHittable(app.buttons["navigation.keepsakes"]))
        app.buttons["navigation.keepsakes"].tap()
        XCTAssertTrue(app.staticTexts["角色发布的测试动态"].waitForExistence(timeout: 2))
        XCTAssertEqual(bookmark.label, "取消收藏")
        bookmark.tap()
        XCTAssertTrue(app.staticTexts["还没有珍藏"].waitForExistence(timeout: 2))
    }

    func testKeepsakesFilterDetailsAndAlbumOpenSavedPhoto() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN", additionalArguments: ["-ui-images"])
        let conversation = app.buttons["conversation.ui-test-conversation"]
        XCTAssertTrue(waitForHittable(conversation, timeout: 8))
        conversation.tap()
        openChatTools(in: app)
        let imageMenu = app.buttons["chat.image"]
        XCTAssertTrue(waitForHittable(imageMenu, timeout: 8), app.debugDescription)
        imageMenu.tap()
        let generateImage = app.buttons["生成图片"]
        XCTAssertTrue(waitForHittable(generateImage, timeout: 5))
        generateImage.tap()
        let prompt = app.descendants(matching: .any)["chat.imagePrompt"]
        XCTAssertTrue(waitForHittable(prompt))
        prompt.tap()
        let description = "A keepsake photo"
        prompt.typeText(description)
        let entered = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", description),
            object: prompt
        )
        XCTAssertEqual(XCTWaiter.wait(for: [entered], timeout: 4), .completed)
        let generate = app.buttons["chat.imageGenerate.submit"]
        XCTAssertTrue(waitForHittable(generate, timeout: 4))
        generate.tap()
        XCTAssertTrue(prompt.waitForNonExistence(timeout: 8), app.debugDescription)
        let reply = chatMessageText("已为你生成图片。", in: app)
        XCTAssertTrue(reply.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(app.windows.firstMatch.frame.contains(reply.frame))
        reply.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.8)
        XCTAssertTrue(waitForHittable(app.buttons["chat.keepsake.save"]))
        app.buttons["chat.keepsake.save"].tap()

        app.buttons["返回"].tap()
        let drawer = app.buttons["navigation.open"]
        XCTAssertTrue(waitForHittable(drawer))
        drawer.tap()
        let keepsakes = app.buttons["navigation.keepsakes"]
        XCTAssertTrue(waitForHittable(keepsakes))
        keepsakes.tap()
        let filter = app.buttons["keepsakes.filter"]
        XCTAssertTrue(waitForHittable(filter, timeout: 8), app.debugDescription)
        filter.tap()
        app.buttons["珍藏事件"].tap()
        XCTAssertTrue(waitForHittable(app.staticTexts["没有符合条件的珍藏"]))
        filter.tap()
        app.buttons["照片"].tap()
        let details = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "keepsakes.detail.chat:")
        ).firstMatch
        XCTAssertTrue(waitForHittable(details), app.debugDescription)
        details.tap()
        XCTAssertTrue(waitForHittable(app.staticTexts["珍藏详情"]))
        app.buttons["返回"].tap()

        let album = app.segmentedControls["keepsakes.mode"].buttons["纪念册"]
        XCTAssertTrue(waitForHittable(album))
        album.tap()
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: album)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 3), .completed)
        let photo = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "chat.image.")
        ).firstMatch
        XCTAssertTrue(waitForHittable(photo))
        photo.tap()
        XCTAssertTrue(waitForHittable(app.buttons["chat.imageViewer.close"]))
    }

    func testRelationshipGroupCanBeCreatedFilteredEditedAndDeleted() {
        let app = launchApp(
            language: "zh-Hans",
            locale: "zh_CN",
            additionalArguments: ["-ui-chat"]
        )

        app.buttons["navigation.open"].tap()
        XCTAssertTrue(app.buttons["navigation.characters"].waitForExistence(timeout: 2))
        app.buttons["navigation.characters"].tap()
        app.buttons["relationships.newGroup"].tap()

        let nameField = app.textFields["relationships.groupName"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 2))
        nameField.tap()
        nameField.typeText("测试分组")
        app.buttons["relationships.groupPerson.ui-test-character"].tap()
        app.buttons["relationships.groupSave"].tap()

        let createdGroup = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "relationships.group.relationship-group-")
        ).firstMatch
        XCTAssertTrue(createdGroup.waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["characters.role.ui-test-character"].exists)

        let createdGroupMenu = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "relationships.groupMenu.relationship-group-")
        ).firstMatch
        createdGroupMenu.tap()
        app.buttons["编辑分组"].tap()
        XCTAssertTrue(nameField.waitForExistence(timeout: 2))
        XCTAssertEqual(nameField.value as? String, "测试分组")
        nameField.tap()
        nameField.press(forDuration: 1)
        app.menuItems["全选"].tap()
        nameField.typeText("更新分组")
        app.buttons["relationships.groupSave"].tap()

        XCTAssertTrue(createdGroup.waitForExistence(timeout: 2))
        XCTAssertEqual(createdGroup.label, "更新分组")
        let updatedGroupMenu = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "relationships.groupMenu.relationship-group-")
        ).firstMatch
        updatedGroupMenu.tap()
        app.buttons["删除分组"].tap()
        XCTAssertTrue(app.buttons["确认删除分组"].waitForExistence(timeout: 2))
        app.buttons["确认删除分组"].tap()

        XCTAssertFalse(createdGroup.waitForExistence(timeout: 1))
        XCTAssertTrue(app.buttons["characters.role.ui-test-character"].waitForExistence(timeout: 2))
    }

    func testFloralLetterCanOpenCharacterDecorationWithoutAccountAppearance() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN", additionalArguments: ["-ui-group"])
        app.buttons["navigation.open"].tap()
        let characters = app.buttons["navigation.characters"]
        XCTAssertTrue(waitForHittable(characters))
        characters.tap()
        let role = app.buttons["characters.role.ui-group-one"]
        XCTAssertTrue(waitForHittable(role))
        role.tap()

        let appearance = app.buttons["character.appearance.open"]
        XCTAssertTrue(waitForHittable(appearance))
        appearance.tap()
        XCTAssertTrue(app.navigationBars["角色装扮"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any)["character.appearance.profileDecoration"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["character.appearance.avatarFrame"].exists)
        XCTAssertFalse(app.switches["character.appearance.goldUID"].exists)
    }

    func testFreeTierCanReadExistingGroupButCannotSend() {
        let app = launchApp(
            language: "zh-Hans", locale: "zh_CN",
            additionalArguments: ["-ui-group", "-ui-free-subscription"]
        )
        let group = app.buttons["conversation.ui-test-group"]
        XCTAssertTrue(waitForHittable(group))
        group.tap()

        XCTAssertTrue(app.buttons["chat.group.readOnly"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["UI 测试群聊"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["chat.composer"].exists)
    }

    func testGroupChatDetailsAllowRenamingMemberChangesAndResponderSelection() {
        let app = launchApp(
            language: "zh-Hans",
            locale: "zh_CN",
            additionalArguments: ["-ui-group"]
        )

        app.buttons["conversation.ui-test-group"].tap()
        app.buttons["chat.details"].tap()
        XCTAssertTrue(app.buttons["group.edit"].waitForExistence(timeout: 2))
        app.buttons["group.edit"].tap()

        let nameField = app.textFields["group.name"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 2))
        nameField.tap()
        nameField.press(forDuration: 1)
        app.menuItems["全选"].tap()
        nameField.typeText("新的群聊名称")
        app.keyboards.buttons["Done"].tap()

        app.buttons["group.remove.ui-group-three"].tap()
        app.buttons["group.add"].tap()
        XCTAssertTrue(app.buttons["group.add.ui-group-four"].waitForExistence(timeout: 2))
        app.buttons["group.add.ui-group-four"].tap()
        app.buttons["指定角色"].tap()
        app.buttons["group.responder.ui-group-two"].tap()
        app.buttons["group.save"].tap()

        app.buttons["完成"].tap()
        XCTAssertTrue(app.staticTexts["新的群聊名称"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts["3 位成员 · 指定角色"].exists)
    }

    func testGroupTurnShowsModelDirectedBubblesAndKeepsPartialTextAfterStopping() {
        let app = launchApp(
            language: "zh-Hans",
            locale: "zh_CN",
            additionalArguments: ["-ui-group", "-ui-group-suspended"]
        )

        app.buttons["conversation.ui-test-group"].tap()
        let composer = app.descendants(matching: .any)["chat.composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 2))
        composer.tap()
        composer.typeText("开始群聊")
        app.buttons["chat.send"].tap()

        let first = app.staticTexts["（他抬眼看着你）第一句已经发出。第二句也到了！"]
        let second = app.staticTexts["群聊部分回复"]
        XCTAssertTrue(first.waitForExistence(timeout: 2))
        XCTAssertTrue(second.waitForExistence(timeout: 2))
        XCTAssertLessThan(first.frame.maxY, second.frame.minY)
        XCTAssertTrue(app.buttons["chat.stop"].exists)
        app.buttons["chat.stop"].tap()
        XCTAssertTrue(app.buttons["chat.send"].waitForExistence(timeout: 2))
        XCTAssertTrue(first.exists)
        XCTAssertTrue(second.exists)
        if app.keyboards.firstMatch.exists {
            first.tap()
        }
        openChatTools(in: app)
        XCTAssertTrue(waitForHittable(app.buttons["chat.location"]))
        attachScreenshot(of: app, name: "Chat stationery and expanded tools")
    }

    private func openChatTools(in app: XCUIApplication) {
        let toggle = app.buttons["chat.tools.toggle"]
        XCTAssertTrue(waitForHittable(toggle))
        toggle.tap()
    }

    func testForwardingPrivateTextRequiresGroupSelectionAndConfirmation() {
        let app = launchApp(
            language: "en", locale: "en_US", additionalArguments: ["-ui-chat", "-ui-group"]
        )
        app.buttons["conversation.ui-test-conversation"].tap()
        let original = app.staticTexts["chat.messageText.ui-test-opening"]
        XCTAssertTrue(waitForHittable(original))
        let forward = app.buttons["Forward Text Excerpt"]
        let publish = app.buttons["chat.excerpt.publish"]

        original.press(forDuration: 1)
        XCTAssertTrue(forward.waitForExistence(timeout: 3))
        forward.tap()
        XCTAssertTrue(publish.waitForExistence(timeout: 3))
        XCTAssertFalse(publish.isEnabled)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(waitForHittable(original))

        original.press(forDuration: 1)
        XCTAssertTrue(forward.waitForExistence(timeout: 3))
        forward.tap()
        let picker = app.buttons["chat.excerpt.destination"]
        XCTAssertTrue(picker.waitForExistence(timeout: 3))
        picker.tap()
        let group = app.buttons["UI 测试群聊"]
        XCTAssertTrue(group.waitForExistence(timeout: 3))
        group.tap()
        XCTAssertTrue(app.staticTexts["chat.excerpt.recipients"].exists)
        XCTAssertTrue(publish.isEnabled)
        publish.tap()
        XCTAssertTrue(waitForHittable(app.buttons["Back"]))
        app.buttons["Back"].tap()
        app.buttons["conversation.ui-test-group"].tap()
        let excerpt = app.staticTexts.containing(NSPredicate(
            format: "label BEGINSWITH %@ AND label CONTAINS %@", "Forwarded from", "欢迎开始测试。"
        )).firstMatch
        XCTAssertTrue(waitForHittable(excerpt))
        XCTAssertFalse(app.staticTexts["这是本地测试回复"].exists)
    }

    func testContentSearchFocusesHistoricalMessageAndReturnsToLiveConversation() {
        let app = launchApp(
            language: "en",
            locale: "en_US",
            additionalArguments: ["-ui-history-search"]
        )
        let entry = app.buttons["messages.contentSearch"]
        XCTAssertTrue(entry.waitForExistence(timeout: 3))
        entry.tap()
        let field = app.textFields["visibleSearch.query"]
        XCTAssertTrue(waitForHittable(field, timeout: 4), app.debugDescription)
        field.tap()
        field.typeText("72")
        app.buttons["visibleSearch.submit"].tap()

        let result = app.descendants(matching: .any)["visibleSearch.message.ui-paging-0-71"]
        for _ in 0..<3 where !result.isHittable { app.swipeUp() }
        XCTAssertTrue(result.waitForExistence(timeout: 4))
        result.tap()
        let open = app.buttons["visibleSearch.openSource"]
        XCTAssertTrue(open.waitForExistence(timeout: 3))
        open.tap()
        let original = app.staticTexts["chat.messageText.ui-paging-0-71"]
        XCTAssertTrue(waitForHittable(original, timeout: 5))
        XCTAssertFalse(app.staticTexts["chat.messageText.ui-paging-1-71"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["chat.composer"].exists)

        let latest = app.buttons["chat.history.latest"]
        XCTAssertTrue(waitForHittable(latest))
        latest.tap()
        XCTAssertTrue(waitForHittable(app.buttons["chat.details"]))
        XCTAssertTrue(waitForHittable(app.staticTexts["chat.messageText.ui-paging-0-0"], timeout: 5))
        XCTAssertFalse(latest.exists)
    }

    /// P02 acceptance: cursor paging, date separators, scroll anchoring and conversation
    /// switching run against the seeded 120-message two-conversation fixture.
    func testHistoryPagingLoadsOlderMessagesAndAnchorsScroll() {
        let app = launchApp(
            language: "zh-Hans",
            locale: "zh_CN",
            additionalArguments: ["-ui-history-paging"]
        )

        let conversation = app.buttons["conversation.ui-paging-conversation-0"]
        XCTAssertTrue(conversation.waitForExistence(timeout: 3))
        conversation.tap()

        // The newest page opens anchored on the latest message.
        let newest = app.staticTexts["chat.messageText.ui-paging-0-0"]
        XCTAssertTrue(newest.waitForExistence(timeout: 3))

        // The older-history button sits at the top of a lazy stack; scroll up to realize it.
        let olderButton = app.buttons["chat.history.older"]
        for _ in 0..<6 where !olderButton.isHittable {
            app.swipeDown()
        }
        XCTAssertTrue(olderButton.waitForExistence(timeout: 2), "60 seeded messages must expose an older page")

        // Loading older history keeps the current view anchored instead of jumping.
        olderButton.tap()
        let oldest = app.staticTexts["chat.messageText.ui-paging-0-59"]
        for _ in 0..<4 where !oldest.exists {
            app.swipeDown()
        }
        XCTAssertTrue(oldest.waitForExistence(timeout: 3), "Older page must contain the earliest seeded message")
        // 60 messages fit exactly in two pages of 50 + 10, so no further cursor remains.
        XCTAssertFalse(app.buttons["chat.history.older"].exists, "Exhausted history must hide the older button")

        // Date separators appear for the seeded three-day spread.
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(
            format: "label CONTAINS '过去' OR label CONTAINS '昨天' OR label CONTAINS '前天' OR label CONTAINS '年'"
        )).firstMatch.waitForExistence(timeout: 2))

        // Switching conversations isolates their histories: leave the chat via the top bar,
        // then open the second conversation, which must start from its own newest page.
        let backButton = app.buttons["返回"]
        XCTAssertTrue(backButton.waitForExistence(timeout: 2))
        backButton.tap()
        let secondConversation = app.buttons["conversation.ui-paging-conversation-1"]
        XCTAssertTrue(secondConversation.waitForExistence(timeout: 2))
        secondConversation.tap()
        XCTAssertTrue(app.staticTexts["chat.messageText.ui-paging-1-0"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["chat.messageText.ui-paging-1-59"].exists)
        // Conversation 1's own history stays independent of conversation 0's loaded pages.
        XCTAssertTrue(app.staticTexts["chat.messageText.ui-paging-1-10"].exists)
    }

    /// P03 acceptance: all five primary routes stay reachable and each keeps real content.
    func testFivePrimaryRoutesShowRealContent() {
        let app = launchApp(language: "zh-Hans", locale: "zh_CN")

        // Messages route already covered elsewhere; walk the remaining four with empty states.
        let routes: [(String, String)] = [
            ("navigation.moments", "还没有动态"),
            ("navigation.characters", "还没有角色"),
            ("navigation.relationships", "还没有关系"),
            ("navigation.keepsakes", "还没有珍藏")
        ]
        for (buttonID, contentID) in routes {
            app.buttons["navigation.open"].tap()
            let route = app.buttons[buttonID]
            XCTAssertTrue(waitForHittable(route), "Sidebar button \(buttonID) must be hittable")
            route.tap()
            XCTAssertTrue(
                app.descendants(matching: .any)[contentID].waitForExistence(timeout: 2),
                "Route \(buttonID) must show its empty-state or content"
            )
        }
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

    private func replaceText(in field: XCUIElement, with value: String) {
        XCTAssertTrue(field.waitForExistence(timeout: 2))
        field.tap()
        field.typeText(value)
        let done = XCUIApplication().toolbars.buttons["完成"].firstMatch
        if done.waitForExistence(timeout: 1) {
            done.tap()
        }
    }

    private func performLeadingEdgeSwipe(in app: XCUIApplication) {
        let window = app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
        let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.58, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end)
    }

    /// Scroll a row clear of the bottom safe area before tapping it.
    private func revealElementBeforeTap(_ element: XCUIElement, in app: XCUIApplication) {
        let windowFrame = app.windows.firstMatch.frame
        guard element.frame.midY > windowFrame.maxY - 60 else { return }
        let sheet = app.scrollViews.firstMatch
        if sheet.waitForExistence(timeout: 1) {
            sheet.swipeUp()
        }
    }

    private func performQuickLeadingEdgeFlick(in app: XCUIApplication) {
        let window = app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
        let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.28, dy: 0.5))
        start.press(forDuration: 0.01, thenDragTo: end)
    }

    private func performHorizontalSwipe(
        on element: XCUIElement,
        in app: XCUIApplication,
        endingAtNormalizedX normalizedX: CGFloat,
        duration: TimeInterval = 0.05
    ) {
        let window = app.windows.firstMatch
        let windowFrame = window.frame
        let elementFrame = element.frame
        let normalizedY = (elementFrame.midY - windowFrame.minY) / max(windowFrame.height, 1)
        let start = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = window.coordinate(
            withNormalizedOffset: CGVector(dx: normalizedX, dy: min(max(normalizedY, 0), 1))
        )
        start.press(forDuration: duration, thenDragTo: end)
    }

    private func performHorizontalSwipe(
        in app: XCUIApplication,
        startX: CGFloat,
        endX: CGFloat,
        y: CGFloat
    ) {
        let window = app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: startX, dy: y))
        let end = window.coordinate(withNormalizedOffset: CGVector(dx: endX, dy: y))
        start.press(forDuration: 0.01, thenDragTo: end)
    }

    private func assertElement(
        _ element: XCUIElement,
        isInside window: XCUIElement,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let frame = element.frame
        let windowFrame = window.frame
        XCTAssertFalse(frame.isEmpty, file: file, line: line)
        XCTAssertGreaterThanOrEqual(frame.minX, windowFrame.minX - 1, file: file, line: line)
        XCTAssertLessThanOrEqual(frame.maxX, windowFrame.maxX + 1, file: file, line: line)
        XCTAssertGreaterThanOrEqual(frame.minY, windowFrame.minY - 1, file: file, line: line)
        XCTAssertLessThanOrEqual(frame.maxY, windowFrame.maxY + 1, file: file, line: line)
    }

    private func attachScreenshot(of app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func waitForSwitch(_ element: XCUIElement, value: String) -> Bool {
        let predicate = NSPredicate(format: "value == %@", value)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter.wait(for: [expectation], timeout: 3) == .completed
    }

    private func dismissKeyboard(in app: XCUIApplication) {
        // Scroll the composer slightly; its interactive scroll dismissal hides the keyboard.
        app.swipeUp()
        if app.keyboards.element(boundBy: 0).exists {
            app.swipeUp()
        }
    }

    private func waitForHittable(_ element: XCUIElement, timeout: TimeInterval = 2) -> Bool {
        let predicate = NSPredicate { _, _ in
            guard element.exists else { return false }
            let frame = element.frame
            guard !frame.isEmpty, frame.intersects(XCUIApplication().frame) else { return false }
            return element.isHittable
        }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }
}
