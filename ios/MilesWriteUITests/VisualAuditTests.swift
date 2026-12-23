import XCTest

/// Read-only visual audit capture. This class never changes product state except
/// inside its own disposable simulator app container and never asserts a design.
final class VisualAuditTests: XCTestCase {
    @MainActor
    func testCaptureCoreScreens() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-AppleLanguages", "(zh-Hans)",
            "--reset-tutorial-offer"
        ]
        app.launchEnvironment["MILESWRITE_PREVIEWS"] = "1"
        app.launch()

        func shot(_ name: String) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        func button(_ id: String) -> XCUIElement {
            app.buttons[id].firstMatch
        }

        func tapIfExists(_ id: String, timeout: TimeInterval = 8) {
            let control = button(id)
            guard control.waitForExistence(timeout: timeout), control.isHittable else { return }
            control.tap()
        }

        func tapLabel(_ label: String, timeout: TimeInterval = 8) {
            let control = app.buttons[label].firstMatch
            guard control.waitForExistence(timeout: timeout), control.isHittable else { return }
            control.tap()
        }

        func renameCurrent(_ title: String) {
            let titleButton = button("note-title")
            guard titleButton.waitForExistence(timeout: 6), titleButton.isHittable else { return }
            titleButton.tap()
            let alert = app.alerts["重命名画板"].firstMatch
            guard alert.waitForExistence(timeout: 6) else { return }
            let field = alert.textFields.firstMatch
            guard field.waitForExistence(timeout: 4) else { return }
            field.tap()
            field.typeText(title)
            if alert.buttons["保存"].firstMatch.exists { alert.buttons["保存"].firstMatch.tap() }
        }

        func draw(_ start: CGVector, _ end: CGVector) {
            let surface = app.scrollViews["writing-surface"].firstMatch
            guard surface.waitForExistence(timeout: 4) else { return }
            surface.coordinate(withNormalizedOffset: start)
                .press(forDuration: 0.08, thenDragTo: surface.coordinate(withNormalizedOffset: end))
        }

        // 1. Fresh install: the shelf must explain local use before asking for
        // anything, and the tutorial remains a separate, skippable route.
        let create = button("library-create")
        _ = create.waitForExistence(timeout: 20)
        shot("01-first-launch-shelf")
        if button("tutorial-shelf-open").waitForExistence(timeout: 3) {
            button("tutorial-shelf-open").tap()
            _ = button("tutorial-close").waitForExistence(timeout: 8)
            shot("02-first-run-tutorial")
            tapIfExists("tutorial-close")
        }

        // 2. Public home and the direct "start writing" path.
        tapIfExists("library-intro", timeout: 6)
        if button("home-start").waitForExistence(timeout: 8) {
            shot("03-public-home")
            button("home-start").tap()
        }
        _ = button("tool-pencil").waitForExistence(timeout: 12)
        shot("04-first-canvas")

        // 3. Make one realistic page using the same finger path a student uses
        // when finger writing is enabled, then capture the tool palette.
        tapIfExists("tool-pencil")
        let finger = app.switches["finger-input"].firstMatch
        if !finger.waitForExistence(timeout: 3) {
            tapIfExists("tool-pencil")
            _ = finger.waitForExistence(timeout: 4)
        }
        if finger.exists, finger.value as? String == "0" {
            finger.coordinate(withNormalizedOffset: CGVector(dx: 0.81, dy: 0.5)).tap()
            _ = finger.waitForNonExistence(timeout: 5)
        } else if app.switches["finger-input"].exists {
            tapIfExists("tool-pencil")
        }
        renameCurrent("高等数学 · 极限与导数")
        draw(CGVector(dx: 0.31, dy: 0.38), CGVector(dx: 0.48, dy: 0.39))
        draw(CGVector(dx: 0.31, dy: 0.43), CGVector(dx: 0.53, dy: 0.43))
        draw(CGVector(dx: 0.31, dy: 0.49), CGVector(dx: 0.46, dy: 0.51))
        _ = app.scrollViews["writing-surface"].firstMatch.waitForExistence(timeout: 3)
        shot("05-canvas-with-ink")

        tapIfExists("tool-pencil")
        if app.switches["finger-input"].waitForExistence(timeout: 4) {
            shot("06-brush-palette")
        }
        tapIfExists("tool-pencil")

        // 4. File panel, page list and search empty states.
        tapIfExists("tool-file")
        if app.otherElements["file-panel"].waitForExistence(timeout: 4) ||
            app.descendants(matching: .any)["file-panel"].waitForExistence(timeout: 2) {
            shot("07-file-panel")
        }
        tapIfExists("tool-file")
        tapIfExists("note-pages")
        if app.navigationBars["页面"].waitForExistence(timeout: 5) {
            shot("08-page-list")
            tapIfExists("完成")
        }
        tapIfExists("go-home")
        _ = create.waitForExistence(timeout: 10)
        shot("09-shelf-one-notebook")
        tapIfExists("library-search")
        if app.searchFields.firstMatch.waitForExistence(timeout: 6) {
            shot("10-search-empty")
            tapIfExists("完成")
        }

        // 5. Question board empty state and settings pages.
        tapIfExists("library-questions")
        if button("questions-add").waitForExistence(timeout: 8) {
            shot("11-question-board")
            tapIfExists("questions-close")
        }
        tapIfExists("library-settings")
        if button("settings-close").waitForExistence(timeout: 8) {
            shot("12-settings-paper")
            tapIfExists("settings-page-pencil.tip")
            if app.scrollViews["settings-content-pencil.tip"].waitForExistence(timeout: 4) {
                shot("13-settings-writing")
            }
            tapIfExists("settings-page-magnifyingglass")
            if app.scrollViews["settings-content-magnifyingglass"].waitForExistence(timeout: 4) {
                shot("14-settings-search")
            }
            tapIfExists("settings-page-book.closed")
            if app.scrollViews["settings-content-book.closed"].waitForExistence(timeout: 4) {
                shot("15-settings-boards")
            }
            tapIfExists("settings-page-waveform")
            if app.scrollViews["settings-content-waveform"].waitForExistence(timeout: 4) {
                shot("16-settings-recording")
            }
            tapIfExists("settings-close")
        }

        // 6. Assistant entry and its default, closed-context state.
        let firstCard = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-board-")).firstMatch
        if firstCard.waitForExistence(timeout: 6), firstCard.isHittable { firstCard.tap() }
        _ = button("tool-pencil").waitForExistence(timeout: 8)
        tapIfExists("tool-search")
        if app.textViews["chat-input"].waitForExistence(timeout: 8) ||
            app.descendants(matching: .any)["chat-input"].waitForExistence(timeout: 2) {
            shot("17-assistant-panel")
            tapIfExists("chat-close")
        }

        // 7. Dark appearance and rotation. Read-only captures, then restore.
        tapIfExists("tool-settings")
        if button("settings-close").waitForExistence(timeout: 6) {
            tapIfExists("settings-page-circle.lefthalf.filled")
            if app.buttons["深色"].waitForExistence(timeout: 4) {
                app.buttons["深色"].tap()
                shot("18-settings-dark")
            }
            tapIfExists("settings-close")
        }
        _ = button("tool-pencil").waitForExistence(timeout: 6)
        shot("19-editor-dark-landscape")

        XCUIDevice.shared.orientation = .portrait
        _ = button("tool-pencil").waitForExistence(timeout: 3)
        shot("20-editor-dark-portrait")
        XCUIDevice.shared.orientation = .landscapeLeft
        _ = button("tool-pencil").waitForExistence(timeout: 3)
        shot("21-editor-dark-landscape-return")

        // 8. Restore light appearance and leave a short two-item shelf.
        tapIfExists("tool-settings")
        if button("settings-close").waitForExistence(timeout: 6) {
            tapIfExists("settings-page-circle.lefthalf.filled")
            if app.buttons["浅色"].waitForExistence(timeout: 4) {
                app.buttons["浅色"].tap()
            }
            tapIfExists("settings-close")
        }
        tapIfExists("go-home")
        _ = create.waitForExistence(timeout: 8)
        tapIfExists("library-create")
        _ = button("note-title").waitForExistence(timeout: 10)
        renameCurrent("英语阅读 · Unit 3")
        tapIfExists("go-home")
        _ = create.waitForExistence(timeout: 8)
        shot("22-shelf-two-notebooks")
    }
}
