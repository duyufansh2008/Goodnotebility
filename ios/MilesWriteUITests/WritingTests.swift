import XCTest

final class WritingTests: XCTestCase {
    @MainActor
    func testLeadingControlsStayFixedWhileMovingToolbarAndChangingBrushes() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)"]
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 15))
        create.tap()
        let home = app.buttons["go-home"].firstMatch
        let picker = app.buttons["board-picker"].firstMatch
        let handle = app.descendants(matching: .any)["toolbar-handle"].firstMatch
        XCTAssertTrue(home.wait(for: \.isHittable, toEqual: true, timeout: 10))
        XCTAssertTrue(picker.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(handle.waitForExistence(timeout: 5))
        let initial = [home.frame, picker.frame]
        func checkCorner(file: StaticString = #filePath, line: UInt = #line) {
            for (button, expected) in zip([home, picker], initial) {
                let frame = button.frame
                XCTAssertEqual(frame.minX, expected.minX, accuracy: 1, file: file, line: line)
                XCTAssertEqual(frame.minY, expected.minY, accuracy: 1, file: file, line: line)
                XCTAssertEqual(frame.width, expected.width, accuracy: 1, file: file, line: line)
                XCTAssertEqual(frame.height, expected.height, accuracy: 1, file: file, line: line)
            }
        }

        // Exercise actual drag and snap, not just a stored dock preference.
        let edges: [(String, CGVector)] = [("顶部", .init(dx: 0.5, dy: 0.07)),
            ("左侧", .init(dx: 0.05, dy: 0.5)), ("底部", .init(dx: 0.5, dy: 0.93)),
            ("右侧", .init(dx: 0.95, dy: 0.5))]
        for (name, offset) in edges {
            if handle.value as? String != name {
                handle.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
                    .press(forDuration: 0.15, thenDragTo: app.coordinate(withNormalizedOffset: offset))
            }
            let moved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", name), object: handle)
            XCTAssertEqual(XCTWaiter.wait(for: [moved], timeout: 5), .completed)
            checkCorner()
            XCTAssertTrue(home.isHittable && picker.isHittable)
        }

        app.buttons["tool-fountain"].firstMatch.tap()
        let pencil = app.buttons["tool-pencil"].firstMatch
        pencil.tap()
        XCTAssertTrue(pencil.isSelected)
        checkCorner()
        pencil.tap()
        let palette = app.switches["finger-input"].firstMatch
        XCTAssertTrue(palette.waitForExistence(timeout: 5))
        checkCorner()
        pencil.tap()
        XCTAssertTrue(palette.waitForNonExistence(timeout: 5))
        checkCorner()
    }

    @MainActor
    func testFingerDrawUndoAndReopen() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        // The primary shelf action creates a paged notebook. The neighboring
        // menu creates the infinite board needed to exercise native ink at 13%.
        let more = app.buttons["library-create-more"].firstMatch
        XCTAssertTrue(more.wait(for: \.isHittable, toEqual: true, timeout: 15))
        more.tap()
        // Some UIKit menu presentations expose the action label, not its ID.
        let whiteboard = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
            "library-create-whiteboard", "新建无限白板")).firstMatch
        XCTAssertTrue(whiteboard.wait(for: \.isHittable, toEqual: true, timeout: 10), app.debugDescription)
        whiteboard.tap()
        let pencil = app.buttons["tool-pencil"].firstMatch
        XCTAssertTrue(pencil.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["note-page-count"].waitForNonExistence(timeout: 8))
        if !pencil.isSelected { pencil.tap() }
        pencil.tap()
        let finger = app.switches["finger-input"].firstMatch
        attachPreview(app, "Brush palette")
        XCTAssertTrue(finger.waitForExistence(timeout: 6), app.debugDescription)
        if (finger.value as? String) == "1" { pencil.tap() }
        else { finger.coordinate(withNormalizedOffset: CGVector(dx: 0.81, dy: 0.5)).tap() }
        XCTAssertTrue(finger.waitForNonExistence(timeout: 4), app.debugDescription)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.35))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.70, dy: 0.58))
        start.press(forDuration: 0.08, thenDragTo: end)
        let ink = app.descendants(matching: .any)["writing-surface"].firstMatch
        XCTAssertTrue(ink.waitForExistence(timeout: 4))
        XCTAssertEqual(ink.value as? String, "1")
        let undo = app.buttons["undo-action"].firstMatch
        XCTAssertTrue(undo.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        attachPreview(app, "Stroke")
        undo.tap()
        XCTAssertEqual(ink.value as? String, "0", app.debugDescription)
        let redo = app.buttons["redo-action"].firstMatch
        XCTAssertTrue(redo.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        redo.tap()
        XCTAssertTrue(undo.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: ink)], timeout: 6), .completed)
        let zoom = app.buttons["view-zoom"].firstMatch
        XCTAssertTrue(zoom.waitForExistence(timeout: 4))
        ink.pinch(withScale: 1.8, velocity: 1.3)
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", "100"), object: zoom)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 4), .completed)
        let magnification = Int(zoom.value as? String ?? "") ?? 0
        XCTAssertGreaterThan(magnification, 110)
        // Use real UIKit input at the reported 13%, in addition to tests
        // that inject PKStroke values to exercise delegate ordering.
        for _ in 0..<6 {
            if zoom.value as? String == "13" { break }
            ink.pinch(withScale: 0.3, velocity: -1.6)
        }
        XCTAssertEqual(zoom.value as? String, "13")
        let left = app.coordinate(withNormalizedOffset: CGVector(dx: 0.13, dy: 0.22))
        let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.43))
        left.press(forDuration: 0.1, thenDragTo: right)
        let two = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "2"), object: ink)
        XCTAssertEqual(XCTWaiter.wait(for: [two], timeout: 5), .completed)
        XCUIDevice.shared.press(.home)
        app.terminate()
        app.launch()
        let recent = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-board-")).firstMatch
        XCTAssertTrue(recent.waitForExistence(timeout: 12))
        recent.tap()
        XCTAssertTrue(ink.waitForExistence(timeout: 10))
        XCTAssertEqual(zoom.value as? String, "13")
        XCTAssertEqual(ink.value as? String, "2")
    }
}

extension WritingTests {
    @MainActor
    func testGraphToolEdgesAndInkDoNotDependOnLayerCount() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 15))
        create.tap()
        let graph = app.buttons["graph-tool"].firstMatch
        XCTAssertTrue(graph.waitForExistence(timeout: 12))
        graph.tap()
        let place = app.buttons["默认大小"].firstMatch
        XCTAssertTrue(place.waitForExistence(timeout: 6))
        place.tap()
        let ink = app.buttons["graph-ink"].firstMatch
        XCTAssertTrue(ink.waitForExistence(timeout: 6))
        XCTAssertEqual(ink.value as? String, "黑色")
        ink.tap()
        let purple = app.buttons["graph-ink-4"].firstMatch
        XCTAssertTrue(purple.waitForExistence(timeout: 5))
        purple.tap()
        XCTAssertTrue(purple.waitForNonExistence(timeout: 5))
        for name in ["直线", "抛物线", "擦除", "草图"] {
            let button = app.buttons[name].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 5))
            XCTAssertGreaterThanOrEqual(button.frame.width, 44)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
            button.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.22)).tap()
            XCTAssertTrue(button.isSelected)
        }
        for offset: CGFloat in [0.46, 0.54] {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.34, dy: offset))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: offset))
            start.press(forDuration: 0.12, thenDragTo: end)
            XCTAssertEqual(ink.value as? String, "紫色")
        }
        app.buttons["AI 整理草图"].firstMatch.tap()
        XCTAssertTrue(app.buttons["graph-sketch-apply"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["全部草图"].firstMatch.exists ||
                      app.buttons["整理范围"].firstMatch.value as? String == "全部草图")
    }

    @MainActor
    func testFormulaPadCanEraseWithoutClearingAndSwitchBackToWriting() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 15))
        create.tap()
        let graph = app.buttons["graph-tool"].firstMatch
        XCTAssertTrue(graph.waitForExistence(timeout: 12))
        graph.tap()
        let place = app.buttons["默认大小"].firstMatch
        XCTAssertTrue(place.waitForExistence(timeout: 6))
        place.tap()
        let formula = app.buttons["graph-formula"].firstMatch
        XCTAssertTrue(formula.waitForExistence(timeout: 6))
        formula.tap()
        let pad = app.descendants(matching: .any)["formula-ink"].firstMatch
        XCTAssertTrue(pad.waitForExistence(timeout: 8))
        func drag(_ start: CGVector, _ end: CGVector) {
            pad.coordinate(withNormalizedOffset: start).press(forDuration: 0.15,
                thenDragTo: pad.coordinate(withNormalizedOffset: end))
        }
        func inkCount(_ n: Int) {
            let value = NSPredicate(format: "value == %@", String(n))
            let check = XCTNSPredicateExpectation(predicate: value, object: pad)
            XCTAssertEqual(XCTWaiter.wait(for: [check], timeout: 5), .completed)
        }
        drag(.init(dx: 0.25, dy: 0.26), .init(dx: 0.25, dy: 0.74))
        drag(.init(dx: 0.62, dy: 0.26), .init(dx: 0.62, dy: 0.74))
        inkCount(2)
        app.buttons["橡皮"].firstMatch.tap()
        drag(.init(dx: 0.62, dy: 0.1), .init(dx: 0.62, dy: 0.9))
        inkCount(1)
        attachPreview(app, "Handwriting eraser")
        app.buttons["书写"].firstMatch.tap()
        drag(.init(dx: 0.52, dy: 0.5), .init(dx: 0.72, dy: 0.5))
        inkCount(2)
    }

    @MainActor
    func testSketchReviewSwitchesBetweenRecognitionAndTracingLocally() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 15))
        create.tap()
        let graph = app.buttons["graph-tool"].firstMatch
        XCTAssertTrue(graph.waitForExistence(timeout: 12))
        graph.tap()
        let sketch = app.buttons["草图"].firstMatch
        XCTAssertTrue(sketch.waitForExistence(timeout: 6))
        sketch.tap()
        let a = app.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.58))
        let b = app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.42))
        a.press(forDuration: 0.12, thenDragTo: b)
        let tidy = app.buttons["AI 整理草图"].firstMatch
        XCTAssertTrue(tidy.waitForExistence(timeout: 6))
        tidy.tap()
        let accept = app.buttons["graph-sketch-apply"].firstMatch
        XCTAssertTrue(accept.waitForExistence(timeout: 8))
        attachPreview(app, "Recognized sketch")
        let trace = app.buttons["沿稿描点"].firstMatch
        XCTAssertTrue(trace.waitForExistence(timeout: 5))
        trace.tap()
        XCTAssertTrue(app.buttons["24"].firstMatch.waitForExistence(timeout: 5))
        attachPreview(app, "Traced sketch")
        accept.tap()
        XCTAssertTrue(accept.waitForNonExistence(timeout: 6))
        app.buttons["graph-done"].firstMatch.tap()
        XCTAssertTrue(app.buttons["undo-action"].firstMatch.wait(for: \.isEnabled, toEqual: true, timeout: 6))
    }

    @MainActor
    func testGraphToolCreatesEditableBoardObject() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 15))
        create.tap()
        let graph = app.buttons["graph-tool"].firstMatch
        XCTAssertTrue(graph.waitForExistence(timeout: 12))
        graph.tap()
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.17, dy: 0.22))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.81, dy: 0.67))
        start.press(forDuration: 0.1, thenDragTo: end)
        let done = app.buttons["graph-done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 6))
        let line = app.buttons["直线"].firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 6))
        line.tap()
        let a = app.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.54))
        let b = app.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.32))
        a.press(forDuration: 0.1, thenDragTo: b)
        attachPreview(app, "Graphs")
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        func captureBoard(_ name: String) {
            attachPreview(app, name)
        }
        captureBoard("Graph on board")
        let surface = app.descendants(matching: .any)["writing-surface"].firstMatch
        XCTAssertTrue(surface.waitForExistence(timeout: 6))
        surface.pinch(withScale: 1.45, velocity: 1.5)
        captureBoard("Graph after zoom")
        let undo = app.buttons["undo-action"].firstMatch
        XCTAssertTrue(undo.wait(for: \.isEnabled, toEqual: true, timeout: 6))
        undo.tap()
        XCTAssertTrue(app.buttons["redo-action"].firstMatch.wait(for: \.isEnabled, toEqual: true, timeout: 6))
    }
}

extension WritingTests {
    /// Uses only the new notebook and a UUID-named archive on the simulator's local
    /// volume. Never substitute Recents, iCloud, a mock picker or another file.
    @MainActor
    func testTwoPageExportCanCancelAndRestoreAnIndependentLocalBackup() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_UDID"] != nil,
                          "Native Files fixtures are limited to a disposable simulator.")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(element.wait(for: \.isHittable, toEqual: true, timeout: 12), file: file, line: line)
            element.tap()
        }
        func button(_ key: String) -> XCUIElement { app.buttons[key].firstMatch }
        func element(_ labels: [String]) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@ OR identifier IN %@", labels, labels)).firstMatch
        }
        let shelf = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-board-"))
        let picker = button("board-picker")
        let ink = app.descendants(matching: .any)["writing-surface"].firstMatch
        func inkCount(_ count: Int, file: StaticString = #filePath, line: UInt = #line) {
            let value = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", String(count)), object: ink)
            XCTAssertEqual(XCTWaiter.wait(for: [value], timeout: 8), .completed, file: file, line: line)
        }
        func mark(_ height: CGFloat) {
            let from = app.coordinate(withNormalizedOffset: .init(dx: 0.38, dy: height))
            let to = app.coordinate(withNormalizedOffset: .init(dx: 0.55, dy: height + 0.07))
            from.press(forDuration: 0.10, thenDragTo: to)
        }
        func twoPageActions() {
            tap(button("tool-file"))
            let pdf = button("file-export-notebook-pdf"), backup = button("file-export-board")
            XCTAssertTrue(pdf.waitForExistence(timeout: 8))
            XCTAssertTrue(pdf.label.contains("2 页") && pdf.label.contains("用于交作业或分享"), pdf.label)
            XCTAssertTrue(backup.label.contains("用于恢复，不是 PDF"), backup.label)
        }
        let saveToFiles = element(["Save to Files", "存储到“文件”", "存储到「文件」", "儲存到「檔案」",
                                   "com.apple.DocumentManagerUICore.SaveToFiles"])
        func chooseLocalVolume() {
            XCTAssertTrue(WritingTests.confirmLocalFilesRoot(in: app),
                          "The system picker did not confirm the On My iPad provider root.")
        }

        func renameFixture(_ tag: String) throws -> String {
            tap(picker); tap(button("重命名"))
            let alert = app.alerts["重命名画板"].firstMatch, field = alert.textFields.firstMatch
            tap(field)
            // UIKit may select the prefilled text; read the actual title rather than guessing.
            field.typeText(tag)
            let title = try XCTUnwrap(field.value as? String)
            XCTAssertTrue(title.contains(tag) && title.count < 50)
            tap(alert.buttons["保存"])
            return title
        }
        func selectLocalFile(_ stem: String, _ ext: String) {
            chooseLocalVolume()
            let name = stem + "." + ext
            let row = app.cells.matching(NSPredicate(format: "label IN %@ OR label BEGINSWITH %@ OR label BEGINSWITH %@",
                [stem, name], name + ",", stem + ","))
            XCTAssertTrue(row.firstMatch.waitForExistence(timeout: 10))
            XCTAssertEqual(row.count, 1, "Only the unique, locally generated fixture may be opened.")
            tap(row.firstMatch)
            let open = app.buttons.matching(NSPredicate(format: "label IN %@", ["Open", "打开", "開啟"])).firstMatch
            if open.isHittable { tap(open) }
        }
        let nonce = String(UUID().uuidString.prefix(12)), backupTag = "F14B-" + nonce
        tap(button("library-create"))
        let title = try renameFixture("F14P-" + nonce)
        let pencil = button("tool-pencil")
        if !pencil.isSelected { tap(pencil) }
        tap(pencil)
        let finger = app.switches["finger-input"].firstMatch
        XCTAssertTrue(finger.waitForExistence(timeout: 6))
        if finger.value as? String == "1" { tap(pencil) }
        else { finger.coordinate(withNormalizedOffset: .init(dx: 0.81, dy: 0.5)).tap() }
        XCTAssertTrue(finger.waitForNonExistence(timeout: 5))
        func expectCurrentPage(_ page: Int) {
            let value = NSPredicate(format: "value BEGINSWITH %@", "第 \(page) 页")
            let expected = XCTNSPredicateExpectation(predicate: value, object: button("note-page-count"))
            XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 8), .completed)
        }
        expectCurrentPage(1); mark(0.39); inkCount(1)
        tap(button("tool-file")); tap(button("页面操作")); tap(button("在下方插入空白页"))
        expectCurrentPage(2); mark(0.50); inkCount(2)
        tap(button("go-home"))
        let original = shelf.matching(NSPredicate(format: "label == %@", title)).firstMatch
        XCTAssertTrue(original.waitForExistence(timeout: 8))
        let sourceID = original.identifier
        tap(original)

        twoPageActions()
        tap(button("file-export-notebook-pdf"))
        tap(saveToFiles); chooseLocalVolume()
        // Explicitly cancel the native destination; a presented sheet is not a saved PDF.
        tap(app.buttons.matching(NSPredicate(format: "label IN %@", ["取消", "Cancel"])).firstMatch)
        // UIKit can return to the share controller first; close it, never a suggested recipient.
        if saveToFiles.exists {
            tap(app.buttons.matching(NSPredicate(format: "label IN %@ OR identifier == %@",
                ["关闭", "關閉", "Close"], "Close")).firstMatch)
        }
        inkCount(2)
        // Save a real PDF locally, then ask the app to inspect those actual bytes via Files.
        // The two-page choice comes from PDFKit's parsed document, not the filename or export label.
        twoPageActions()
        tap(button("file-export-notebook-pdf")); tap(saveToFiles); chooseLocalVolume()
        let save = app.buttons.matching(NSPredicate(format: "label IN %@", ["存储", "儲存", "保存", "Save"])).firstMatch
        tap(save)
        addTeardownBlock {
            await WritingTests.removeLocalExportFixture(title: title, ext: "pdf", nonce: nonce)
        }
        tap(button("tool-file")); tap(button("file-import"))
        selectLocalFile(title, "pdf")
        XCTAssertTrue(button("把 2 页插入笔记").waitForExistence(timeout: 10))
        tap(button("取消")); inkCount(2)

        // A distinct name avoids ambiguity even when Files hides known extensions.
        let backupName = try renameFixture(backupTag)
        twoPageActions()
        tap(button("file-export-board")); tap(saveToFiles); chooseLocalVolume()
        tap(save)
        addTeardownBlock {
            await WritingTests.removeLocalExportFixture(title: backupName, ext: "mwpk", nonce: nonce)
        }
        tap(picker); tap(button("更多操作")); tap(button("从备份恢复为副本"))
        selectLocalFile(backupName, "mwpk")
        XCTAssertTrue(picker.wait(for: \.isHittable, toEqual: true, timeout: 12))
        inkCount(2)
        tap(button("go-home"))
        let notebooks = shelf.matching(NSPredicate(format: "label CONTAINS %@", backupTag))
        XCTAssertEqual(notebooks.count, 2)
        let source = shelf[sourceID]
        let copy = notebooks.matching(NSPredicate(format: "identifier != %@", sourceID)).firstMatch
        XCTAssertTrue(source.exists && copy.exists)
        tap(copy); inkCount(2)
        // The clone must remain editable and the original must not acquire the new stroke.
        if !pencil.isSelected { tap(pencil) }
        mark(0.45); inkCount(3)
        tap(button("go-home")); tap(source); inkCount(2)
        twoPageActions()
    }

    /// Provider identity and its matching top-level title are both required.
    /// A toolbar title, selected sidebar label or a same-named folder alone
    /// is not proof that the system is browsing the iPad's local volume.
    @MainActor
    private static func confirmLocalFilesRoot(in app: XCUIApplication) -> Bool {
        let titles = ["On My iPad", "我的iPad", "我的 iPad", "在我的 iPad 上", "在我的 iPad", "我的 iPad 上"]
        let prefix = "DOC.browsingRoot Source: com.apple.FileProvider.LocalStorage, Title: "
        let roots = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier IN %@", titles.map { prefix + $0 })
        )
        func showsLocalRoot(timeout: TimeInterval) -> Bool {
            let root = roots.firstMatch
            guard timeout == 0 ? root.exists : root.waitForExistence(timeout: timeout),
                  roots.count == 1 else { return false }
            let identifier = root.identifier
            guard let title = titles.first(where: { identifier == prefix + $0 }) else { return false }
            let titleMatch = NSPredicate(format: "label == %@", title)
            let namedBar = root.navigationBars.matching(titleMatch).firstMatch
            let childTitle = root.navigationBars.staticTexts.matching(titleMatch).firstMatch
            return namedBar.exists || childTitle.exists
        }
        if showsLocalRoot(timeout: 0) { return true }
        let location = app.cells.matching(
            NSPredicate(format: "identifier IN %@", titles.map { "DOC.sidebar.item." + $0 })
        ).firstMatch
        if !location.isHittable {
            let browse = app.buttons.matching(NSPredicate(format: "label IN %@", ["Browse", "浏览", "瀏覽"])).firstMatch
            if browse.isHittable { browse.tap() }
        }
        if location.wait(for: \.isHittable, toEqual: true, timeout: 6) { location.tap() }
        return showsLocalRoot(timeout: 8)
    }

    @MainActor
    private static func removeLocalExportFixture(title: String, ext: String, nonce: String) {
        // Never use Recents, trash contents, another provider, a reduced-uniqueness
        // prefix or a guessed coordinate. This test owns only its two outgoing files.
        guard title.contains(nonce), nonce.count == 12, ["pdf", "mwpk"].contains(ext) else {
            return XCTFail("Invalid fixture identity for local cleanup.")
        }
        let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")
        files.activate()
        guard confirmLocalFilesRoot(in: files) else { return XCTFail("No verified local volume for cleanup.") }
        let name = title + "." + ext
        let rows = files.cells.matching(NSPredicate(format: "label IN %@ OR label BEGINSWITH %@ OR label BEGINSWITH %@",
            [title, name], name + ",", title + ","))
        guard rows.firstMatch.waitForExistence(timeout: 6), rows.count == 1 else {
            return XCTFail("No uniquely verified fixture to clean up.")
        }
        rows.firstMatch.press(forDuration: 1)
        let remove = files.buttons.matching(NSPredicate(format: "label IN %@", ["Delete", "删除", "刪除"])).firstMatch
        guard remove.wait(for: \.isHittable, toEqual: true, timeout: 5) else { return XCTFail("Fixture delete unavailable.") }
        remove.tap()
        let confirmation = files.alerts.firstMatch
        if confirmation.exists {
            let prompt = confirmation.descendants(matching: .staticText).matching(NSPredicate(format: "label CONTAINS %@", nonce)).firstMatch
            let confirm = confirmation.buttons.matching(NSPredicate(format: "label IN %@", ["Delete", "删除", "刪除"])).firstMatch
            guard prompt.exists, confirm.isHittable else { return XCTFail("Ambiguous confirmation; no further action.") }
            confirm.tap()
        }
        XCTAssertTrue(rows.firstMatch.waitForNonExistence(timeout: 6))
    }
}
