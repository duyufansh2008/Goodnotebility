import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension PencilTests {
    @MainActor
    func testRestoredPenThirdSlotMatchesNativeToolAndOpensItsOwnPalette() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var variants: [(String, DeskPenIdentity, PKInkingTool.InkType)] = [
            ("蜡笔", .crayon, .crayon), ("钢笔", .plain, .pen), ("legacy-style", .plain, .pen)
        ]
        if #available(iOS 26, *) {
            variants += [("芦苇笔", .reed, .reed), ("水彩", .watercolor, .watercolor)]
        } else {
            variants += [("芦苇笔", .plain, .pen), ("水彩", .plain, .pen)]
        }
        for (style, identity, inkType) in variants {
            let url = folder.appending(path: UUID().uuidString + ".mwpk")
            var settings = ToolSettings()
            settings.style = style
            settings.pen = 5
            settings.penColor = "#2266aa"
            let store = BoardStore(url: url)
            let baseline = PKDrawing(strokes: [
                mark(CGPoint(x: 4090, y: 4096), PKInk(inkType, color: .blue)),
                mark(CGPoint(x: 4100, y: 4116), PKInk(.pen, color: .black))
            ])
            try store.save(Board(drawing: baseline, paper: .plain, tools: settings), sharePDF: false)
            let original = try store.load().drawing
            XCTAssertEqual(original.strokes.count, 2)
            XCTAssertEqual(original.strokes.first?.ink.inkType, inkType)

            let board = makeBoard(url)
            XCTAssertTrue(board.ready)
            XCTAssertEqual(board.instrument, .pen)
            XCTAssertEqual(board.tools.style, style)
            let slot = DeskPenSlot.third(for: board.tools)
            XCTAssertTrue(slot.compatibility)
            XCTAssertEqual(slot.style, style)
            XCTAssertEqual(slot.identity, identity)
            XCTAssertEqual(board.tools.penInkType, inkType)
            XCTAssertEqual((board.canvas.tool as? PKInkingTool)?.inkType, inkType)

            // Exactly the action used by the existing third toolbar button.
            // The first tap on the already-selected legacy pen opens options.
            XCTAssertFalse(board.palette)
            board.activateDockPen(style: slot.style)
            XCTAssertTrue(board.palette)
            XCTAssertEqual(board.tools.style, style)
            XCTAssertEqual((board.canvas.tool as? PKInkingTool)?.inkType, inkType)
            board.tools.pen = 7
            board.tools.penColor = "#39805b"
            let updated = try XCTUnwrap(board.canvas.tool as? PKInkingTool)
            XCTAssertEqual(updated.inkType, inkType)
            XCTAssertEqual(updated.color.inkHex, UIColor(inkHex: "#39805b").inkHex)
            let range = inkType.validWidthRange
            XCTAssertEqual(updated.width, min(range.upperBound, max(range.lowerBound, 7)), accuracy: 0.001)
            board.activateDockPen(style: slot.style)
            XCTAssertFalse(board.palette)
            XCTAssertEqual(board.tools.style, style)

            // Temporary switching to a different tool does not remove the
            // last pen from the existing third slot.
            board.instrument = .eraser
            XCTAssertEqual(DeskPenSlot.third(for: board.tools).identity, identity)
            board.activateDockPen(style: DeskPenSlot.third(for: board.tools).style)
            XCTAssertEqual(board.instrument, .pen)
            XCTAssertEqual(board.tools.style, style)
            XCTAssertFalse(board.palette)
            XCTAssertEqual((board.canvas.tool as? PKInkingTool)?.inkType, inkType)
            XCTAssertTrue(BoardStore.hasPrefix(board.drawing.strokes, original))
            board.save()
            XCTAssertEqual(board.status, .saved)

            let reopened = makeBoard(url)
            XCTAssertTrue(reopened.ready)
            XCTAssertEqual(reopened.tools.style, style)
            XCTAssertEqual(reopened.tools.pen, 7)
            XCTAssertEqual(reopened.tools.penColor, "#39805b")
            XCTAssertEqual(DeskPenSlot.third(for: reopened.tools).identity, identity)
            XCTAssertEqual((reopened.canvas.tool as? PKInkingTool)?.inkType, inkType)
            XCTAssertTrue(BoardStore.hasPrefix(reopened.drawing.strokes, original))

            // The palette exposes the explicit "Switch to Pencil" action
            // only for a restored compatibility pen. The existing parameter
            // update sets this same stored style and leaves color/width alone.
            reopened.activateDockPen(style: style)
            XCTAssertTrue(reopened.palette)
            XCTAssertTrue(DeskPenSlot.usesCompatibilityStyle(reopened.tools.style))
            reopened.tools.style = DeskPenSlot.pencilStyle
            XCTAssertFalse(DeskPenSlot.usesCompatibilityStyle(reopened.tools.style))
            XCTAssertEqual(DeskPenSlot.third(for: reopened.tools).identity, .pencil)
            XCTAssertEqual((reopened.canvas.tool as? PKInkingTool)?.inkType, .pencil)
            XCTAssertEqual(reopened.tools.pen, 7)
            XCTAssertEqual(reopened.tools.penColor, "#39805b")
            XCTAssertTrue(BoardStore.hasPrefix(reopened.drawing.strokes, original))
        }
    }

    @MainActor
    func testThreeOrdinaryDockPensKeepTheirExistingSelectionAndRepeatedTapActions() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let board = makeBoard(folder.appending(path: "Plain.mwpk"))
        let variants: [(String, DeskPenIdentity, PKInkingTool.InkType)] = [
            ("毛笔", .fountain, .fountainPen), ("单线", .monoline, .monoline), ("铅笔", .pencil, .pencil)
        ]
        for (style, identity, inkType) in variants {
            board.instrument = .marker
            board.activateDockPen(style: style)
            XCTAssertEqual(board.instrument, .pen)
            XCTAssertEqual(board.tools.style, style)
            XCTAssertEqual(DeskPenIdentity(board.tools.penInkType), identity)
            XCTAssertEqual((board.canvas.tool as? PKInkingTool)?.inkType, inkType)
            XCTAssertFalse(board.palette)
            XCTAssertFalse(DeskPenSlot.third(for: board.tools).compatibility)
            XCTAssertEqual(DeskPenSlot.third(for: board.tools).identity, .pencil)
            board.activateDockPen(style: style)
            XCTAssertTrue(board.palette)
            board.activateDockPen(style: style)
            XCTAssertFalse(board.palette)
        }
    }
}
