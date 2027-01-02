import XCTest
import CryptoKit

extension SettingsNavigationTests {
    @MainActor
    func testCustomModelTrialShowsPendingActivationAndCancelKeepsLocalProvider() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        // Fix the initial local choice in the argument domain without changing
        // the persistent provider preference or any real model credentials.
        let guestScope = SHA256.hash(data: Data("guest".utf8)).map { String(format: "%02x", $0) }.joined()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES", "-tutor.provider.v1." + guestScope, "apple"]
        app.launch()
        defer { app.terminate() }
        func tap(_ element: XCUIElement) {
            XCTAssertTrue(element.becomesHittable(within: 10))
            XCTAssertTrue(element.isEnabled)
            element.tap()
        }
        tap(app.buttons["library-create"].firstMatch)
        tap(app.buttons["tool-settings"].firstMatch)
        let board = app.buttons["settings-page-book.closed"].firstMatch
        let strip = app.scrollViews.containing(.button, identifier: "settings-page-pencil.tip").firstMatch
        for _ in 0..<4 where strip.exists && !board.isHittable { strip.swipeLeft() }
        tap(board)
        let row = app.buttons["settings-ai-models"].firstMatch
        let local = NSPredicate(format: "label CONTAINS %@", "Apple 本机模型")
        XCTAssertTrue(row.becomesHittable(within: 8))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: local, object: row)], timeout: 6), .completed)
        tap(row)
        let provider = app.descendants(matching: .any)["tutor-provider"].firstMatch
        tap(provider)
        let customButton = app.buttons.matching(NSPredicate(format: "label == %@", "自定义模型")).firstMatch
        if customButton.becomesHittable(within: 5) {
            tap(customButton)
        } else {
            tap(app.staticTexts["自定义模型"].firstMatch)
        }
        let pending = app.descendants(matching: .any)["tutor-provider-pending"].firstMatch
        XCTAssertTrue(pending.appears(within: 8))
        XCTAssertTrue(pending.label.contains("当前仍使用 Apple 本机模型"))
        let address = app.textFields["model-endpoint"].firstMatch
        tap(address)
        address.typeText("x")
        // A changed field is a draft until the profile actually saves.
        XCTAssertTrue(app.buttons["models-save"].firstMatch.appears(within: 6))
        XCTAssertFalse(app.buttons["models-save"].firstMatch.isEnabled)
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            let hide = keyboard.buttons["隐藏键盘"].firstMatch
            tap(hide)
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        }
        tap(app.buttons["models-cancel"].firstMatch)
        XCTAssertTrue(row.becomesHittable(within: 8))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: local, object: row)], timeout: 6), .completed)
        tap(row)
        XCTAssertTrue(provider.becomesHittable(within: 8))
        XCTAssertFalse(app.textFields["model-endpoint"].exists)
        XCTAssertFalse(pending.exists)
        tap(app.buttons["完成"].firstMatch)
        XCTAssertTrue(row.becomesHittable(within: 8))
    }

    /// A local, rejected-before-transport endpoint exercises the actual setup view without
    /// a keychain write, external provider, remote search, or sending any notebook content.
    @MainActor
    func testModelSetupRecoversFromUnavailableCatalogWithoutMarkingUnverifiedAbilitiesAsReady() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        XCTAssertTrue(create.appears(within: 15))
        create.tap()
        let settings = app.buttons["tool-settings"].firstMatch
        XCTAssertTrue(settings.becomesHittable(within: 10))
        settings.tap()
        let board = app.buttons["settings-page-book.closed"].firstMatch
        let strip = app.scrollViews.containing(.button, identifier: "settings-page-pencil.tip").firstMatch
        for _ in 0..<4 {
            if board.isHittable { break }
            if strip.exists { strip.swipeLeft() }
        }
        XCTAssertTrue(board.becomesHittable(within: 5))
        board.tap()
        let row = app.buttons["settings-ai-models"].firstMatch
        let unconfigured = NSPredicate(format: "label CONTAINS %@", "尚未设置自定义模型")
        XCTAssertTrue(row.appears(within: 6))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: unconfigured, object: row)], timeout: 6), .completed)
        row.tap()
        let address = app.textFields["model-endpoint"].firstMatch, key = app.secureTextFields["model-api-key"].firstMatch
        XCTAssertTrue(address.becomesHittable(within: 6))
        address.tap()
        address.typeText("http://setup.invalid/v1")
        key.tap()
        key.typeText("synthetic-key")
        // Changing the form while UIKit dismisses the keyboard can leave XCTest
        // waiting for an animation notification on every subsequent interaction.
        func finishEditing() {
            let keyboard = app.keyboards.firstMatch
            guard keyboard.exists else { return }
            let hide = keyboard.buttons["隐藏键盘"].firstMatch
            XCTAssertTrue(hide.becomesHittable(within: 5))
            hide.tap()
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        }
        finishEditing()
        func reveal(_ element: XCUIElement) {
            // Scroll inside the actual form; do not scroll the keyboard or use screen coordinates.
            let form = app.collectionViews.containing(.textField, identifier: "model-endpoint").firstMatch
            for _ in 0..<4 {
                if element.exists && element.isHittable { break }
                if form.exists { form.swipeUp() }
            }
            XCTAssertTrue(element.becomesHittable(within: 6))
        }
        let next = app.buttons["models-discover"].firstMatch
        reveal(next)
        next.tap()
        let manual = app.buttons["手动输入助教模型 ID"].firstMatch
        reveal(manual)
        manual.tap()
        let id = app.textFields["assistant-model-id"].firstMatch
        reveal(id)
        id.tap()
        id.typeText("manual-fixture")
        finishEditing()
        let verify = app.buttons["tutor-text-verify"].firstMatch
        reveal(verify)
        verify.tap()
        let status = app.descendants(matching: .any)["tutor-text-verification"].firstMatch
        XCTAssertTrue(status.appears(within: 6))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "未能验证普通文字回答"), object: status)], timeout: 6), .completed)
        XCTAssertFalse(app.buttons["models-save"].firstMatch.isEnabled)
        XCTAssertFalse(app.switches["tutor-relay-web"].exists)
        let webStatus = app.descendants(matching: .any)["tutor-search-draft-unverified"].firstMatch
        reveal(webStatus)
        let cancel = app.buttons["取消"].firstMatch
        XCTAssertTrue(cancel.isHittable)
        cancel.tap()
        XCTAssertTrue(row.becomesHittable(within: 6))
        XCTAssertTrue(unconfigured.evaluate(with: row))
    }

    @MainActor
    func testFormulaOverwriteCanBeDismissedThenExplicitlyAccepted() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES", "--fixture-formula"]
        app.launch()
        func tap(_ name: String) {
            let button = app.buttons[name].firstMatch
            XCTAssertTrue(button.becomesHittable(within: 12), name)
            button.tap()
        }
        tap("library-create")
        tap("tool-search")
        tap("应用修改")
        let replace = app.buttons["替换公式"].firstMatch
        XCTAssertTrue(replace.becomesHittable(within: 6))
        // Regular-width iPad shows a popover and can omit the cancel row.
        let cancel = app.buttons["取消"].firstMatch
        if cancel.exists && cancel.isHittable { cancel.tap() }
        else { app.coordinate(withNormalizedOffset: .init(dx: 0.08, dy: 0.12)).tap() }
        XCTAssertTrue(replace.waitForNonExistence(timeout: 6))
        tap("应用修改")
        tap("替换公式")
        XCTAssertTrue(app.buttons["应用修改"].waitForNonExistence(timeout: 6))
        tap("chat-close")
        tap("undo-action")
        XCTAssertTrue(app.buttons["undo-action"].firstMatch.becomesEnabled(within: 6),
                      "Undoing the replacement must leave the inserted sheet")
        tap("redo-action")
    }

    @MainActor
    func testOpenMinimizeReopenTutorFromToolbar() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        func button(_ id: String) -> XCUIElement {
            let control = app.buttons[id].firstMatch
            XCTAssertTrue(control.appears(within: 15), "Missing \(id)")
            return control
        }
        button("library-create").tap()
        for round in 0..<2 {
            button("tool-search").tap()
            let close = button("chat-close")
            XCTAssertTrue(close.isHittable)
            XCTAssertFalse(app.buttons["助教模式"].exists)
            if round == 0 {
                attachPreview(app, "Canvas assistant")
                button("chat-more").tap()
                XCTAssertTrue(button("新对话").isHittable)
                XCTAssertFalse(app.buttons["助教偏好"].exists)
                button("历史对话").tap()
                let history = app.navigationBars["历史对话"]
                XCTAssertTrue(history.appears(within: 6))
                button("完成").tap()
                XCTAssertTrue(history.waitForNonExistence(timeout: 6))
                XCTAssertFalse(app.buttons["chat-preferences"].exists)
                button("学习工具与偏好").tap()
                XCTAssertTrue(button("搜索画板").exists)
                let transcript = app.scrollViews["chat-transcript"].firstMatch
                let preferences = app.buttons["chat-preferences"].firstMatch
                for _ in 0..<5 {
                    if preferences.isHittable { break }
                    if transcript.exists { transcript.swipeUp() }
                }
                XCTAssertTrue(preferences.isHittable)
                preferences.tap()
                let sheet = app.navigationBars["助教偏好"]
                XCTAssertTrue(sheet.appears(within: 6))
                button("取消").tap()
                XCTAssertTrue(sheet.waitForNonExistence(timeout: 6))
                let shelf = app.buttons["学习工具与偏好"].firstMatch
                for _ in 0..<5 {
                    if shelf.isHittable { break }
                    if transcript.exists { transcript.swipeDown() }
                }
                XCTAssertTrue(shelf.isHittable)
                shelf.tap()
            }
            if round == 1 {
                XCTAssertTrue(app.descendants(matching: .any)["chat-scope-summary"].firstMatch.appears(within: 8))
                for manual in ["数学与经济学作图", "AI 整理草图", "AI 模型", "搜索画板", "chat-capture"] {
                    XCTAssertFalse(app.buttons[manual].firstMatch.exists, "Unexpected front-row control: \(manual)")
                }
                button("chat-more").tap()
                XCTAssertTrue(button("历史对话").isHittable)
                XCTAssertFalse(app.buttons["搜索画板"].exists)
                button("新对话").tap()
                button("chat-scope-summary").tap()
                XCTAssertTrue(app.images["chat-review-image"].firstMatch.appears(within: 8))
                button("chat-review-done").tap()
            }
            let minimize = button("chat-minimize")
            XCTAssertTrue(minimize.isHittable)
            minimize.tap()
            XCTAssertTrue(app.buttons["chat-minimize"].waitForNonExistence(timeout: 6))
            XCTAssertEqual(app.state, .runningForeground)
            button("tool-search").tap()
            XCTAssertTrue(button("chat-minimize").isHittable)
            XCTAssertTrue(app.descendants(matching: .any)["chat-scope-summary"].firstMatch.appears(within: 8))
            button("chat-close").tap()
            XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        }
        XCTAssertTrue(button("tool-pencil").isHittable)
    }

    @MainActor
    func testCollapsedTutorYieldsLocalInstrumentKeyOnlyWhenConversationIsIdle() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        func button(_ id: String) -> XCUIElement {
            let element = app.buttons[id].firstMatch
            XCTAssertTrue(element.becomesHittable(within: 8))
            return element
        }
        button("library-create").tap()
        let select = button("tool-select"), pencil = button("tool-pencil")
        let lasso = button("tool-lasso")
        XCTAssertEqual(select.label, "选择对象")
        XCTAssertEqual(lasso.label, "套索圈选笔迹")
        lasso.tap()
        XCTAssertTrue(lasso.wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertFalse(select.isSelected)
        select.tap()
        XCTAssertTrue(select.wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertFalse(lasso.isSelected)
        button("tool-search").tap()
        let collapse = button("chat-minimize")
        collapse.tap()
        XCTAssertTrue(collapse.waitForNonExistence(timeout: 6))
        app.typeKey("p", modifierFlags: [])
        XCTAssertTrue(pencil.wait(for: \.isSelected, toEqual: true, timeout: 5),
                      "An idle collapsed Tutor must leave the physical-tool shortcut available on this canvas.")
        button("tool-search").tap()
        let input = app.descendants(matching: .any)["chat-input"].firstMatch
        XCTAssertTrue(input.wait(for: \.isHittable, toEqual: true, timeout: 6))
        input.tap()
        input.typeText("unsent fixture")
        button("chat-minimize").tap()
        XCTAssertTrue(collapse.waitForNonExistence(timeout: 6))
        app.typeKey("v", modifierFlags: [])
        XCTAssertTrue(pencil.isSelected)
        button("tool-search").tap()
        XCTAssertTrue(input.waitForExistence(timeout: 6))
        XCTAssertEqual(input.value as? String, "unsent fixture")
        button("chat-close").tap()
    }

    // The normal composer, not a debug provider: the hosted simulator is a Guest
    // with no configured receiver. Only the two local receipts allow a Send tap.
    @MainActor
    func testGuestTutorKeepsEditedWebQuestionLocalWhenSearchIsUnavailable() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        let newNote = app.buttons["library-create"].firstMatch
        XCTAssertTrue(newNote.becomesHittable(within: 15))
        newNote.tap()
        let open = app.buttons["tool-search"].firstMatch
        XCTAssertTrue(open.becomesHittable(within: 15))
        open.tap()
        let input = app.descendants(matching: .any)["chat-input"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 15))
        let preview = app.staticTexts["chat-blocked-preview"].firstMatch
        let feedback = app.staticTexts["chat-send-feedback"].firstMatch
        let unavailable = "这次没有发送联网查询。可以直接普通提问；若要搜索，请在设置中开启并验证网页搜索。"
        input.tap()
        input.typeText("Search the web for study tips")
        XCTAssertTrue(preview.appears(within: 8))
        XCTAssertEqual(preview.label, unavailable)
        input.typeText(" for revision")
        XCTAssertEqual(input.value as? String, "Search the web for study tips for revision")
        XCTAssertEqual(preview.label, unavailable)
        XCTAssertFalse(feedback.exists)
        let send = app.buttons["chat-send"].firstMatch
        XCTAssertTrue(send.isHittable && send.isEnabled)
        send.tap()
        XCTAssertTrue(feedback.appears(within: 8))
        XCTAssertEqual(feedback.label, unavailable)
        XCTAssertFalse(app.descendants(matching: .any)["chat-outgoing"].firstMatch.exists)
        XCTAssertEqual(input.value as? String, "Search the web for study tips for revision")

        // A student can change their mind without closing the assistant or
        // granting search access. Do not send this second, ordinary question.
        input.tap()
        // Delete the exact synthetic draft; software-keyboard simulators may not deliver Command-A.
        let draft = "Search the web for study tips for revision"
        input.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: draft.count))
        input.typeText("Explain fractions")
        XCTAssertEqual(input.value as? String, "Explain fractions")
        XCTAssertTrue(preview.waitForNonExistence(timeout: 8))
        XCTAssertTrue(send.isEnabled)
    }
}
