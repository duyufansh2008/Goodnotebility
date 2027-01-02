import UIKit
import XCTest

extension WritingTests {
    @MainActor
    func testBothAttachmentShareEntriesUseTheAttachmentInsteadOfTheNotebookName() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let book = UUID().uuidString
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES"]
        app.launchEnvironment["MW_UI_OPENING_A"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = book
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launchEnvironment["MW_UI_SPREAD_B"] = book
        app.launchEnvironment["MW_UI_SPREAD_WINDOW"] = "continuous"
        let device = XCUIDevice.shared
        let original = device.orientation
        defer {
            app.terminate()
            device.orientation = original.isValidInterfaceOrientation ? original : .portrait
        }
        device.orientation = .landscapeLeft
        app.launch()

        func tap(_ button: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(button.becomesHittable(within: 10), file: file, line: line)
            XCTAssertTrue(button.isEnabled, file: file, line: line)
            button.tap()
        }
        let title = "运动学.pdf"
        let fileTool = app.buttons["tool-file"].firstMatch
        let files = app.descendants(matching: .any)["file-panel"].firstMatch
        let home = app.buttons["go-home"].firstMatch
        let share = app.descendants(matching: .any).matching(identifier: "activityCollectionView")
        let hosts = app.descendants(matching: .any).matching(identifier: "ShareSheet.RemoteContainerView")
        func verifyShareAndDismiss() {
            XCTAssertTrue(share.firstMatch.appears(within: 10))
            XCTAssertEqual(share.count, 1)
            let host = hosts.firstMatch
            XCTAssertTrue(host.appears(within: 6))
            XCTAssertEqual(hosts.count, 1)
            XCTAssertTrue(host.frame.intersects(share.firstMatch.frame))
            // Read the native activity preview, not the earlier menu label.
            // iPadOS exposes its title in LP.CaptionBar.TopCaption (an Other),
            // with the file extension represented by the type in BottomCaption.
            let titles = host.descendants(matching: .any).matching(identifier: "LP.CaptionBar.TopCaption")
            let file = titles.matching(NSPredicate(format: "label == %@ OR label == %@", title, "运动学")).firstMatch
            XCTAssertTrue(file.appears(within: 8), host.debugDescription)
            XCTAssertEqual(titles.count, 1)
            XCTAssertFalse(file.label.hasPrefix("Opening fixture B"))
            let types = host.descendants(matching: .any).matching(identifier: "LP.CaptionBar.BottomCaption")
            let pdf = types.matching(NSPredicate(format: "label CONTAINS %@", "PDF")).firstMatch
            XCTAssertTrue(pdf.appears(within: 8), host.debugDescription)
            XCTAssertEqual(types.count, 1)
            let close = host.buttons["header.closeButton"].firstMatch
            let deadline = ProcessInfo.processInfo.systemUptime + 10
            var previous = CGRect.null
            var ready = false
            while !ready {
                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                guard remaining > 0, close.wait(for: \.isHittable, toEqual: true, timeout: remaining) else { break }
                let frame = close.frame
                let center = CGPoint(x: frame.midX, y: frame.midY)
                ready = !frame.isEmpty && frame == previous && host.frame.contains(center) && close.isEnabled
                previous = frame
            }
            XCTAssertTrue(ready, "The native share close button must be stable and hittable.")
            close.tap()
            XCTAssertTrue(share.firstMatch.waitForNonExistence(timeout: 8))
            XCTAssertTrue(host.waitForNonExistence(timeout: 8))
            XCTAssertTrue(home.hasValue(book, within: 8))
        }
        tap(app.buttons["library-board-" + book].firstMatch)
        XCTAssertTrue(home.hasValue(book, within: 8))
        // Direct File Panel export; the other menu and current object are not needed.
        tap(fileTool)
        let direct = files.buttons["file-export-pdf"].firstMatch
        XCTAssertTrue(direct.becomesHittable(within: 8))
        XCTAssertTrue(direct.label.contains(title))
        tap(direct)
        verifyShareAndDismiss()

        // Locate the same attachment while writing, preserving the pen.
        // Move is now an explicit choice; still verify that the selected
        // attachment's independent More → Share path is available.
        let pen = app.buttons["tool-pencil"].firstMatch
        if !pen.isSelected { tap(pen) }
        XCTAssertTrue(pen.wait(for: \.isSelected, toEqual: true, timeout: 8))
        tap(fileTool)
        tap(files.buttons[title].firstMatch)
        XCTAssertTrue(files.disappearsAfterInteraction(within: 8))
        XCTAssertTrue(pen.wait(for: \.isSelected, toEqual: true, timeout: 8))
        let move = app.buttons["tool-select"].firstMatch
        XCTAssertFalse(move.isSelected)
        tap(move)
        XCTAssertTrue(move.wait(for: \.isSelected, toEqual: true, timeout: 8))
        // More is a submenu of the notebook title, not the File Panel.
        // The real selected attachment remains owned by this desk.
        tap(app.buttons["board-picker"].firstMatch)
        // Both the PDF selection footer and the open title menu expose this label.
        // The native title menu's real cell has the ellipsis.circle identifier.
        let more = app.collectionViews.cells.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@",
                                                                            "ellipsis.circle", "更多操作"))
        XCTAssertTrue(more.firstMatch.becomesHittable(within: 10))
        XCTAssertEqual(more.count, 1)
        tap(more.firstMatch)
        XCTAssertFalse(files.exists)
        let expectedLabel = "分享《\(title)》批注 PDF"
        let selectedQuery = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                                                            "file-export-selected-markup-pdf", expectedLabel))
        let selected = selectedQuery.firstMatch
        XCTAssertTrue(selected.becomesHittable(within: 8))
        XCTAssertEqual(selectedQuery.count, 1)
        XCTAssertTrue(selected.label.contains(title))
        tap(selected)
        verifyShareAndDismiss()
    }
}
