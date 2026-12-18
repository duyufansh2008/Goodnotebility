#if DEBUG
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

final class PagedCanvasGestureGateTests: XCTestCase {
    @MainActor
    private final class LiveScope {
        var value: PagedCanvasGestureGate.Scope
        init(_ value: PagedCanvasGestureGate.Scope) { self.value = value }
    }

    @MainActor
    func testFractionalPaperPointDoesNotDoubleCountScrollAndRejectsGutter() throws {
        var pages = NotePages()
        pages.sheets = (0..<4).map { _ in .init() }
        let frame = pages.frame(2), zoom: CGFloat = 1.75
        let world = CGPoint(x: 212.125, y: frame.minY + 18.75)
        let inBounds = CGPoint(x: world.x * zoom, y: world.y * zoom)
        let local = try XCTUnwrap(PagedCanvasGestureGate.paperPoint(at: inBounds, zoom: zoom, frame: frame))
        XCTAssertEqual(local.x, 212.125, accuracy: 0.00001)
        XCTAssertEqual(local.y, 18.75, accuracy: 0.00001)
        XCTAssertNil(PagedCanvasGestureGate.paperPoint(at: CGPoint(x: 10, y: frame.minY - 1), zoom: 1, frame: frame))
        XCTAssertNil(PagedCanvasGestureGate.paperPoint(at: .zero, zoom: .nan, frame: frame))
        XCTAssertNil(PagedCanvasGestureGate.paperPoint(at: CGPoint(x: CGFloat.infinity, y: 40), zoom: 1, frame: frame))
    }

    @MainActor
    func testRealSurfacePinsFirstContactAndRejectsDestructiveToolBeforeDrawing() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let stage = try PagedRevisionStage(scratch: scratch, book: UUID(), workspace: "local")
        var pages = NotePages()
        pages.sheets = (0..<5).map { _ in .init() }
        let active = pages.sheets[3].id
        let staged = try await stage.stage(complete: BoardStore.encode(Board(pages: pages)), over: nil)
        let window = try await stage.window(revision: staged.receipt, active: active)
        let pin = PagedCanvasGestureGate.Scope(revision: staged.receipt, page: active)
        let live = LiveScope(pin)
        let frame = pages.frame(3), center = CGPoint(x: 50, y: frame.minY + 20)
        func fresh() throws -> PagedCanvasGestureGate {
            let surface = PagedCanvasGestureGate(frame: CGRect(x: 0, y: 0, width: 420, height: 680))
            surface.tool = PKInkingTool(.pen, color: .blue, width: 3)
            surface.drawing = try XCTUnwrap(window.sheets.first(where: { $0.id == active })).drawing
            let admitted = surface.arm(window, current: { live.value })
            if surface.drawingGestureRecognizer.view !== surface {
                XCTAssertFalse(admitted, "Never assume a private child view forwards gesture vetoes")
                throw XCTSkip("This OS does not attach the drawing recognizer to this surface")
            }
            XCTAssertTrue(admitted)
            return surface
        }
        for destructive in [PKEraserTool(.vector) as PKTool, PKLassoTool() as PKTool] {
            let editor = try fresh()
            let before = editor.drawing.dataRepresentation()
            editor.tool = destructive
            XCTAssertFalse(editor.admitContact(at: center))
            XCTAssertEqual(editor.drawing.dataRepresentation(), before)
            guard case .noChange = editor.pending() else { return XCTFail("No edit was admitted") }
        }
        let wrongPage = try fresh()
        XCTAssertFalse(wrongPage.admitContact(at: CGPoint(x: 10, y: pages.frame(2).midY)))

        let cancelled = try fresh()
        XCTAssertTrue(cancelled.admitContact(at: center))
        cancelled.nativeContactCancelled(PKCanvasView()) // unrelated callback cannot seal or classify cancellation
        cancelled.requestCompleteEditor()
        guard case .waitingForNativeInk = cancelled.prepareHandoff() else { return XCTFail("Wrong view must not cancel") }
        let beforeCancellation = cancelled.drawing.dataRepresentation()
        cancelled.nativeContactCancelled(cancelled)
        guard case .preserveSurface = cancelled.prepareHandoff() else {
            return XCTFail("Cancellation is a reconciliation path, not a cleared canvas or a save")
        }
        XCTAssertEqual(cancelled.drawing.dataRepresentation(), beforeCancellation)

        let canvas = try fresh()
        XCTAssertTrue(canvas.admitContact(at: center))
        canvas.requestCompleteEditor()
        guard case .waitingForNativeInk = canvas.pending() else { return XCTFail("Do not abandon an in-flight contact") }
        canvas.nativeContactEnded(PKCanvasView()) // ignore unrelated surface
        guard case .waitingForNativeInk = canvas.pending() else { return XCTFail("Wrong source must not settle ink") }
        canvas.nativeContactEnded(canvas)
        guard case .waitingForNativeInk = canvas.pending() else { return XCTFail("didEnd alone is not a committed stroke") }
        func ink(at y: CGFloat) -> PKStroke {
            let pts = (0..<8).map { i in
                PKStrokePoint(location: CGPoint(x: 50 + CGFloat(i), y: y), timeOffset: Double(i)/120,
                              size: CGSize(width: 3, height: 3), opacity: 1, force: 0.6, azimuth: 0, altitude: .pi/2)
            }
            return PKStroke(ink: PKInk(.pen, color: .blue),
                            path: PKStrokePath(controlPoints: pts, creationDate: Date(timeIntervalSince1970: 60)),
                            mask: nil, randomSeed: 42)
        }
        let stroke = ink(at: center.y)
        canvas.drawing = PKDrawing(strokes: [stroke])
        guard case .append(let edits) = canvas.pending() else { return XCTFail("Late native ink on the pinned page") }
        XCTAssertEqual(edits.map(\.sheet), [active])
        XCTAssertEqual(try XCTUnwrap(edits.first).stroke.renderBounds, stroke.renderBounds)
        XCTAssertFalse(canvas.admitContact(at: center)) // freeze applies to subsequent contacts

        canvas.drawing = PKDrawing(strokes: [ink(at: frame.maxY)])
        guard case .preserveSurface = canvas.pending() else { return XCTFail("Never clip or retag a cross-page stroke") }
        let retained = canvas.drawing.dataRepresentation()
        live.value = .init(revision: staged.receipt, page: pages.sheets[4].id)
        guard case .preserveSurface = canvas.pending() else { return XCTFail("Stale focus cannot authorize a save") }
        XCTAssertEqual(canvas.drawing.dataRepresentation(), retained)
        let original = try await stage.portable(staged.receipt)
        XCTAssertTrue(try BoardStore.readBackup(original).drawing.strokes.isEmpty)
    }
}
#endif
