import XCTest
import PencilKit
@testable import MilesWrite

final class InteropTests: XCTestCase {
    @MainActor
    func testTransferConservesPositionsTextSheetsAndInk() throws {
        let ink = [CGPoint(x: 101, y: 202), CGPoint(x: 120, y: 210), CGPoint(x: 132, y: 201)]
        let controls = ink.enumerated().map { i, p in
            PKStrokePoint(location: p, timeOffset: Double(i) / 120, size: CGSize(width: 3, height: 3),
                          opacity: 1, force: 0.6, azimuth: 1, altitude: .pi / 2)
        }
        let stroke = PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: controls, creationDate: Date()))
        let blocks = [BoardBlock(kind: .text, title: "文字", text: "几何 $x$"),
                      BoardBlock(kind: .sheet, title: "数据", rows: [["A", "2"], ["B", "3"]])]
        let start = Board(drawing: PKDrawing(strokes: [stroke]), zoom: 2, blocks: blocks)
        let frame = CGRect(x: -100, y: 55, width: 300, height: 200)
        let data = try WebBoard.export(start, visible: frame)
        // A synthetic cross-platform fixture only. No user documents leave this process.
        if ProcessInfo.processInfo.environment["MILESWRITE_PREVIEWS"] == "1" {
            let fixture = URL.documentsDirectory.appending(path: "interop-fixture.mileswrite")
            try data.write(to: fixture, options: .atomic)
        }
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let view = try XCTUnwrap(json["view"] as? [String: Any])
        XCTAssertEqual(view["selectedPdf"] as? String, "", "Web readView requires the key even when there is no PDF")
        let copy = try WebBoard.read(data, viewport: CGSize(width: 600, height: 400))
        XCTAssertEqual(copy.drawing.strokes.count, 1)
        XCTAssertEqual(copy.blocks.first?.text, "几何 $x$")
        XCTAssertEqual(copy.blocks.last?.rows, blocks[1].rows)
        XCTAssertEqual(copy.zoom, 2)
        XCTAssertEqual(copy.center, CGPoint(x: 50, y: 155))
        XCTAssertEqual(try WebBoard.export(start, visible: frame), data)
        let local = try BoardStore.decode(BoardStore.encode(copy))
        XCTAssertEqual(local.blocks, copy.blocks)
        XCTAssertEqual(local.drawing.strokes.count, 1)
    }

    @MainActor
    func testToolStateSurvivesWebRoundTrip() throws {
        var board = Board()
        board.tools.lastTool = "text"
        board.tools.textSize = 36
        board.tools.textColor = "#265ebb"
        board.tools.selectedPDF = "pages_2"
        board.tools.penColor = "#282828"
        let file = try WebBoard.export(board, visible: .zero)
        let saved = try WebBoard.read(file, viewport: .zero)
        XCTAssertEqual(saved.tools.selectedPDF, "pages_2")
        XCTAssertEqual(saved.tools.penColor, "#282828")
        XCTAssertEqual(saved.tools.lastTool, "text")
        XCTAssertEqual(saved.tools.textSize, 36)
        XCTAssertEqual(saved.tools.textColor, "#265ebb")
        board.tools.selectedPDF = "invalid/file"
        XCTAssertThrowsError(try WebBoard.export(board, visible: .zero))
    }
}

extension InteropTests {
    @MainActor
    func testChunkedArchiveRoundTripAndMalformedInput() throws {
        typealias Object = [String: Any]
        let rect = CGRect(x: 0, y: 0, width: 32, height: 16)
        func page(_ color: UIColor) -> Object {
            let bytes = UIGraphicsImageRenderer(bounds: rect).pngData { renderer in
                color.setFill()
                renderer.fill(rect)
            }
            return ["image": "data:image/png;base64," + bytes.base64EncodedString(), "width": 320, "height": 160]
        }
        let images = [page(.red), page(.blue)]
        let deck: Object = ["id": "a", "tool": "document", "kind": "presentation",
                            "name": "演示.pptx", "x": -5, "y": 80, "pages": images]
        let sheet: Object = ["id": "b", "tool": "document", "kind": "sheet", "name": "销售",
                             "x": 5, "y": 80, "pages": [images[0]], "rows": [[12.5, "003"] as [Any]]]
        let root: Object = ["format": "miles-write", "version": 4, "strokes": [deck, sheet]]
        var board = try WebBoard.read(JSONSerialization.data(withJSONObject: root), viewport: .zero)
        XCTAssertEqual(Documents.pageCount(board.blocks[0]), 2)
        XCTAssertNil(board.blocks[0].data)
        XCTAssertNotEqual(board.blocks[0].webPages?.first?.image, board.blocks[0].webPages?.last?.image)
        board.blocks[0].page = 1
        XCTAssertNotNil(Documents.preview(board.blocks[0], maxSize: rect.size))
        let local = try BoardStore.decode(BoardStore.encode(board))
        XCTAssertEqual(local.blocks, board.blocks)
        let archive = try WebBoard.export(local, visible: rect, forceVersion5: true)
        let start = Data("MilesWrite/5\n".utf8)
        XCTAssertTrue(archive.starts(with: start))
        let offset = start.count + 8
        let size = try XCTUnwrap(Int(String(decoding: archive[start.count..<offset], as: UTF8.self)))
        let header = try XCTUnwrap(JSONSerialization.jsonObject(with: archive[offset..<(offset + size)]) as? Object)
        let lengths = try XCTUnwrap(header["sizes"] as? [Int])
        XCTAssertEqual(lengths.count, 2)
        XCTAssertEqual(offset + size + lengths.reduce(0, +), archive.count)
        let restored = try WebBoard.read(archive, viewport: rect.size)
        XCTAssertEqual(restored.blocks.map(\.id), ["a", "b"])
        XCTAssertEqual(restored.blocks[0].webPages, local.blocks[0].webPages)
        XCTAssertEqual(restored.blocks[1].numberCells, [0: 12.5])
        XCTAssertEqual(restored.blocks[1].rows, [["12.5", "003"]])
        var broken = archive
        broken[start.count] = 43
        // Keep an independently encoded fixture: encoder and decoder agreeing
        // with each other is not enough to prove interoperability.
        let chunk = Data(##"[{"id":"a","tool":"text","x":-13,"y":200,"text":"hello","width":210,"size":18,"color":"#101012"}]"##.utf8)
        let fixtureHeader = try JSONSerialization.data(withJSONObject: ["sizes": [chunk.count]])
        let fixture = start + Data(String(format: "%08d", fixtureHeader.count).utf8) + fixtureHeader + chunk
        XCTAssertEqual(try WebBoard.read(fixture, viewport: .zero).blocks.first?.text, "hello")
        for (reason, input) in [("bad header size", broken), ("truncated chunk", Data(archive.dropLast())),
                                ("trailing bytes", fixture + chunk)] {
            XCTAssertThrowsError(try WebBoard.read(input, viewport: .zero), reason)
        }
    }

    @MainActor
    func testAutomaticVersionFiveThresholdAcrossChunks() throws {
        let large = String(repeating: "A", count: 16000)
        let blocks = (0..<94).map { BoardBlock(id: "t\($0)", kind: .text, text: large) }
        let data = try WebBoard.export(Board(blocks: blocks), visible: .zero)
        XCTAssertTrue(data.starts(with: Data("MilesWrite/5\n".utf8)))
        let restored = try WebBoard.read(data, viewport: .zero)
        XCTAssertEqual(restored.blocks.map(\.id), blocks.map(\.id))
    }
}

extension InteropTests {
    @MainActor
    func testNativeOfficePagesAndResizedPDFExport() throws {
        let page = CGRect(x: 0, y: 0, width: 320, height: 480)
        let pdf = UIGraphicsPDFRenderer(bounds: page).pdfData { $0.beginPage() }
        let source = BoardBlock(kind: .pdf, frame: CGRect(x: 4, y: 14, width: 160, height: 240), data: pdf)
        let slides = BoardBlock(kind: .presentation, title: "课件.pptx", text: "开头\u{c}总结")
        let file = try WebBoard.export(Board(blocks: [source, slides]), visible: page)
        let result = try WebBoard.read(file, viewport: page.size)
        XCTAssertEqual(result.blocks[0].frame, source.frame)
        XCTAssertEqual(result.blocks[1].webPages?.count, 2)
    }
}

extension InteropTests {
    @MainActor
    func testPendingOpeningSessionNeverRetiresAReadyOrBlockedEditor() {
        var session = NotebookOpeningSession()
        let original = session.id
        XCTAssertFalse(session.retire(original, openingReadOnly: false, ready: false, permitted: true))
        XCTAssertFalse(session.retire(original, openingReadOnly: true, ready: true, permitted: true))
        XCTAssertFalse(session.retire(original, openingReadOnly: true, ready: false, permitted: false))
        XCTAssertEqual(session.id, original)
        XCTAssertTrue(session.retire(original, openingReadOnly: true, ready: false, permitted: true))
        XCTAssertFalse(session.owns(original))
        XCTAssertFalse(session.retire(original, openingReadOnly: true, ready: false, permitted: true))
    }

    @MainActor
    func testAbandonedOpeningCannotReadmitAfterAnotherNotebookSavesAndOriginalCanReopen() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = BoardStore(url: root.appending(path: "a.mwpk"), bookID: UUID())
        let b = BoardStore(url: root.appending(path: "b.mwpk"), bookID: UUID())
        let original = BoardBlock(kind: .text, text: "synthetic A")
        let checkpoint = try a.save(Board(blocks: [original]))
        var persisted = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: a.url), options: [], format: nil) as? [String: Any])
        persisted["opaque"] = Data(repeating: 0xAD, count: 8 * 1024 * 1024)
        let originalBytes = try PropertyListSerialization.data(fromPropertyList: persisted, format: .binary, options: 0)
        try originalBytes.write(to: a.url, options: .atomic)
        let points = [CGPoint(x: 90, y: 130), CGPoint(x: 105, y: 138)].enumerated().map { i, point in
            PKStrokePoint(location: point, timeOffset: Double(i) / 120, size: CGSize(width: 3, height: 3),
                          opacity: 1, force: 0.6, azimuth: 1, altitude: .pi / 2)
        }
        let stroke = PKStroke(ink: PKInk(.pen, color: .black),
                              path: PKStrokePath(controlPoints: points, creationDate: Date()))
        let originalFiles = try a.saveSuffix([stroke], zoom: 1, center: CGPoint(x: 384, y: 4100), base: checkpoint)
        XCTAssertFalse(originalFiles.fitsInlineBudget)
        _ = try b.save(Board(blocks: [BoardBlock(kind: .text, text: "synthetic B")]))

        @MainActor final class SessionBox { var value = NotebookOpeningSession() }
        let session = SessionBox()
        let oldToken = session.value.id
        let originalOwner: @MainActor () -> UInt64? = { session.value.owns(oldToken) ? 1 : nil }
        var originalPublications = 0
        let waiting = CanvasController(store: a, offerSavedWindow: { _, _ in originalPublications += 1 },
                                       openingOwnerGeneration: originalOwner)
        // Delay a check of the old admission capability until B actually saves;
        // the real UIKit controller also enters the asynchronous open path below.
        let (entered, markEntered) = AsyncStream<Void>.makeStream()
        var completeLateAdmission: CheckedContinuation<Void, Never>?
        let late = Task {
            await withCheckedContinuation { continuation in
                completeLateAdmission = continuation
                markEntered.yield(())
                markEntered.finish()
            }
            return originalOwner()
        }
        for await _ in entered { break }
        defer { completeLateAdmission?.resume() }
        waiting.view.frame = CGRect(x: 0, y: 0, width: 768, height: 1024)
        waiting.restore()
        XCTAssertTrue(waiting.openingReadOnly)
        XCTAssertTrue(session.value.retire(oldToken, openingReadOnly: waiting.openingReadOnly,
                                           ready: waiting.ready, permitted: true))
        waiting.cancelOpeningWindow()
        waiting.restore() // a delayed layout of the replaced desk
        XCTAssertFalse(waiting.openingReadOnly)

        let freshToken = session.value.id
        let replacement = CanvasController(store: b, openingOwnerGeneration: { session.value.owns(freshToken) ? 2 : nil })
        XCTAssertTrue(replacement.canLeaveWithoutLoading)
        replacement.view.frame = CGRect(x: 0, y: 0, width: 768, height: 1024)
        replacement.restore()
        XCTAssertTrue(replacement.ready)
        replacement.apply(BoardBlock(kind: .text, text: "B only edit"), centerNew: false)
        replacement.save()
        completeLateAdmission?.resume()
        completeLateAdmission = nil
        let staleGeneration = await late.value
        XCTAssertNil(staleGeneration)
        XCTAssertEqual(originalPublications, 0)
        XCTAssertFalse(waiting.ready)
        XCTAssertEqual(Set(try b.load().blocks.map(\.text)), Set(["synthetic B", "B only edit"]))
        XCTAssertEqual(try Data(contentsOf: a.url), originalBytes)
        XCTAssertEqual(try a.journalFiles(), originalFiles)

        let reopenedToken = session.value.id
        let deliberateReopen = CanvasController(store: a,
            openingOwnerGeneration: { session.value.owns(reopenedToken) ? 2 : nil })
        deliberateReopen.view.frame = CGRect(x: 0, y: 0, width: 768, height: 1024)
        deliberateReopen.restore()
        for _ in 0..<500 where deliberateReopen.openingReadOnly { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(deliberateReopen.ready)
        XCTAssertEqual(deliberateReopen.blocks.map(\.id), [original.id])
        XCTAssertEqual(deliberateReopen.canvas.drawing.strokes.count, 1)
        XCTAssertEqual(try Data(contentsOf: a.url), originalBytes)
    }
}
