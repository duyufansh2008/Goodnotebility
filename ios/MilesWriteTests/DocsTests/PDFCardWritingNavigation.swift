import PDFKit
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension DocsTests {
    @MainActor
    func testHandoutLocationAndContinuousPageArrowsKeepPenAndInkHistory() throws {
        try exercisePDFCardWritingNavigation(mode: "double", tool: .pen)
    }

    @MainActor
    func testFlipSpreadArrowsKeepMarkerAndSeparatePhysicalPageInk() throws {
        try exercisePDFCardWritingNavigation(mode: "flip", tool: .marker)
    }

    @MainActor
    private func exercisePDFCardWritingNavigation(mode: String, tool: Instrument) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "Lesson.mwpk")
        let store = BoardStore(url: url)
        let rect = CGRect(x: 0, y: 0, width: 360, height: 480)
        let bytes = UIGraphicsPDFRenderer(bounds: rect).pdfData { context in
            for index in 1...3 {
                context.beginPage()
                ("Physical leaf \(index)" as NSString).draw(at: CGPoint(x: 24, y: 24), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 20)
                ])
            }
        }
        var file = BoardBlock(kind: .pdf, title: "Handout.pdf", frame: rect, data: bytes, mode: mode,
                              pdfSizes: Array(repeating: rect.size, count: 3))
        file.updatePDFFrame()
        file.center(at: CGPoint(x: 4096, y: 4096))
        try store.save(Board(center: file.focusCenter, blocks: [file], paper: .plain), sharePDF: false)
        let board = CanvasController(store: store)
        board.view.frame = CGRect(x: 0, y: 0, width: 900, height: 700)
        board.view.layoutIfNeeded()
        if !board.ready { board.restore() }
        XCTAssertTrue(board.ready)
        board.tools.style = "单线"
        board.tools.pen = 5.5
        board.tools.penColor = "#2266aa"
        board.tools.marker = 21
        board.tools.markerColor = "#66aa22"
        board.instrument = tool
        let inkTool = try XCTUnwrap(board.canvas.tool as? PKInkingTool)
        let originalPreference = board.tools.lastTool

        func assertTool(_ canvas: CanvasController,
                        line: UInt = #line) throws {
            XCTAssertEqual(canvas.instrument, tool, line: line)
            XCTAssertEqual(canvas.tools.lastTool, originalPreference, line: line)
            let native = try XCTUnwrap(canvas.canvas.tool as? PKInkingTool, line: line)
            XCTAssertEqual(native.inkType, inkTool.inkType, line: line)
            XCTAssertEqual(native.color.inkHex, inkTool.color.inkHex, line: line)
            XCTAssertEqual(native.width, inkTool.width, accuracy: 0.001, line: line)
            XCTAssertEqual(canvas.tools.pen, 5.5, line: line)
            XCTAssertEqual(canvas.tools.marker, 21, line: line)
            XCTAssertEqual(canvas.tools.penColor, "#2266aa", line: line)
            XCTAssertEqual(canvas.tools.markerColor, "#66aa22", line: line)
            if #available(iOS 18, *) { XCTAssertTrue(canvas.canvas.isDrawingEnabled, line: line) }
            else { XCTAssertTrue(canvas.canvas.drawingGestureRecognizer.isEnabled, line: line) }
        }
        func current(_ canvas: CanvasController) throws -> BoardBlock {
            try XCTUnwrap(canvas.blocks.first { $0.id == file.id })
        }
        var archivedTypes: [Int: PKInkingTool.InkType] = [:]
        func addMark(on leaf: Int) throws {
            let active = try current(board)
            let target = try XCTUnwrap(PDFPageStrip(active).pages.first { $0.index == leaf }?.rect)
            let native = try XCTUnwrap(board.canvas.tool as? PKInkingTool)
            let points = (0..<4).map { index in
                PKStrokePoint(location: CGPoint(x: target.midX + CGFloat(index) * 4, y: target.midY),
                              timeOffset: Double(index) / 60, size: CGSize(width: 5, height: 5),
                              opacity: 1, force: 1, azimuth: 0, altitude: 1)
            }
            // Exercise the real canvas undo and persistence owner; the UI test
            // separately proves that native input can still make the next stroke.
            board.history.groupsByEvent = false
            board.history.beginUndoGrouping()
            board.appendInk(PKStroke(ink: PKInk(native.inkType, color: native.color),
                                     path: PKStrokePath(controlPoints: points, creationDate: Date())))
            board.history.endUndoGrouping()
            let live = board.drawing
            XCTAssertEqual(live.strokes.last?.ink.inkType, inkTool.inkType)
            // A device PencilKit archive can decode monoline as pen. Compare against
            // its own direct round trip before navigation or app persistence.
            let reference = try PKDrawing(data: live.dataRepresentation())
            archivedTypes[leaf] = try XCTUnwrap(reference.strokes.last).ink.inkType
        }

        // Exactly the command called by the File Panel's ordinary PDF row.
        XCTAssertTrue(board.locatePDFForWriting(try current(board)))
        XCTAssertEqual(board.selected, file.id)
        XCTAssertEqual(board.tools.selectedPDF, file.id)
        XCTAssertEqual(board.boardCenter.x, file.focusCenter.x, accuracy: 1)
        XCTAssertEqual(board.boardCenter.y, file.focusCenter.y, accuracy: 1)
        try assertTool(board)
        try addMark(on: 0)
        let firstHistory = board.history
        let firstInk = board.drawing
        let beforeNavigation = board.contentRevision
        let firstPage = try current(board)
        board.turnPDFCardPage(firstPage, step: 1)
        XCTAssertEqual(try current(board).page, 2)
        XCTAssertEqual(board.selected, file.id)
        try assertTool(board)
        if mode == "double" {
            XCTAssertTrue(board.history === firstHistory)
            let strokes = board.drawing.strokes
            XCTAssertEqual(strokes.count, firstInk.strokes.count)
            XCTAssertTrue(BoardStore.hasPrefix(strokes, firstInk))
            XCTAssertEqual(board.contentRevision, beforeNavigation)
        } else {
            XCTAssertFalse(board.history === firstHistory)
            XCTAssertTrue(board.drawing.strokes.isEmpty)
            XCTAssertNotNil(try current(board).pageInk?[0])
        }
        // A stale first-spread callback and another forward tap at the last
        // leaf cannot change either the active spread or the source.
        board.turnPDFCardPage(firstPage, step: 1)
        board.turnPDFCardPage(try current(board), step: 1)
        XCTAssertEqual(try current(board).page, 2)
        try assertTool(board)

        try addMark(on: 2)
        let count = mode == "double" ? 2 : 1
        XCTAssertEqual(board.drawing.strokes.count, count)
        board.undo()
        XCTAssertEqual(try current(board).page, 2)
        XCTAssertEqual(board.drawing.strokes.count, count - 1)
        board.redo()
        XCTAssertEqual(board.drawing.strokes.count, count)
        try assertTool(board)
        board.save()
        XCTAssertEqual(board.status, .saved)

        let cold = BoardStore(url: url)
        let persisted = try cold.load()
        var marked = try XCTUnwrap(persisted.blocks.first { $0.id == file.id })
        XCTAssertEqual(marked.data, bytes)
        XCTAssertEqual(marked.page, 2)
        XCTAssertEqual(marked.mode, mode)
        var detached = persisted.drawing
        try Documents.collectPageInk(&marked, drawing: &detached)
        XCTAssertTrue(detached.strokes.isEmpty)
        XCTAssertEqual(Set(try XCTUnwrap(marked.pageInk).keys), Set([0, 2]))
        for leaf in [0, 2] {
            let ink = try PKDrawing(data: XCTUnwrap(marked.pageInk?[leaf]))
            XCTAssertEqual(ink.strokes.count, 1)
            XCTAssertEqual(ink.strokes.first?.ink.inkType, try XCTUnwrap(archivedTypes[leaf]))
            XCTAssertEqual(ink.strokes.first?.ink.color.inkHex, inkTool.color.inkHex)
        }
        let source = try Documents.document(bytes)
        XCTAssertEqual(source.pageCount, 3)
        for leaf in 0..<3 {
            XCTAssertTrue(source.page(at: leaf)?.string?.contains("Physical leaf \(leaf + 1)") == true)
            XCTAssertTrue(source.page(at: leaf)?.annotations.isEmpty == true)
        }

        let reopened = CanvasController(store: cold)
        reopened.view.frame = board.view.frame
        reopened.view.layoutIfNeeded()
        if !reopened.ready { reopened.restore() }
        XCTAssertTrue(reopened.ready)
        XCTAssertEqual(try current(reopened).page, 2)
        XCTAssertEqual(reopened.drawing.strokes.count, count)
        try assertTool(reopened)
        XCTAssertTrue(reopened.locatePDFForWriting(try current(reopened)))
        reopened.turnPDFCardPage(try current(reopened), step: -1)
        XCTAssertEqual(try current(reopened).page, 0)
        XCTAssertEqual(reopened.drawing.strokes.count, count)
        try assertTool(reopened)

        // An explicit selection can still own navigation, and an explicit
        // layout edit or placement must still enter the object tool.
        reopened.instrument = .move
        reopened.selected = file.id
        reopened.turnPDFCardPage(try current(reopened), step: 1)
        XCTAssertEqual(reopened.instrument, .move)
        XCTAssertEqual(try current(reopened).page, 2)
        reopened.instrument = tool
        var layout = try current(reopened)
        layout.mode = "single"
        reopened.apply(layout, centerNew: false)
        XCTAssertEqual(reopened.instrument, .move)
        XCTAssertEqual(try current(reopened).mode, "single")
        reopened.instrument = tool
        let other = BoardBlock(kind: .text, frame: rect, text: "Separate object")
        reopened.apply(other)
        XCTAssertEqual(reopened.instrument, .move)
        XCTAssertEqual(reopened.selected, other.id)
        reopened.save()
    }
}
