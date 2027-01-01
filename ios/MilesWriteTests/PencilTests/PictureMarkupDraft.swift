import PaperKit
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension PencilTests {
    @MainActor
    func testPictureMarkupDraftComparesActualNativeMarkupAndOpeningSnapshot() async throws {
        guard #available(iOS 26, *) else { throw XCTSkip("PaperKit requires iOS 26.") }
        let bounds = CGRect(x: 0, y: 0, width: 160, height: 120)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: bounds, format: format).image { renderer in
            UIColor.white.setFill()
            renderer.fill(bounds)
        }
        var original = PaperMarkup(bounds: bounds)
        original.insertNewImage(try XCTUnwrap(image.cgImage), frame: bounds)
        let style = ShapeConfiguration(type: .rectangle, fillColor: nil, strokeColor: UIColor.systemRed.cgColor, lineWidth: 4)
        let frame = CGRect(x: 10, y: 10, width: 60, height: 24)

        func exercise(_ source: PaperMarkup) throws {
            let editor = PaperMarkupViewController(markup: source, supportedFeatureSet: .latest)
            editor.loadViewIfNeeded()
            let opening = try XCTUnwrap(editor.markup)
            let draft = PictureMarkupDraft(opening: opening)
            XCTAssertFalse(draft.hasChanges(editor.markup))
            editor.directTouchMode = .drawing
            editor.drawingTool = PKInkingTool(.pen, color: .red, width: 4)
            XCTAssertFalse(draft.hasChanges(editor.markup), "Changing a tool must not prompt to discard.")

            var withShape = opening
            withShape.insertNewShape(configuration: style, frame: frame)
            editor.markup = withShape
            XCTAssertTrue(draft.hasChanges(editor.markup))
            var withText = opening
            withText.insertNewTextbox(attributedText: NSAttributedString(string: "F = ma"), frame: frame)
            XCTAssertTrue(draft.hasChanges(withText))

            var withDrawing = opening
            withDrawing.append(contentsOf: PKDrawing(strokes: [mark(CGPoint(x: 30, y: 40), PKInk(.pen, color: .red))]))
            XCTAssertTrue(draft.hasChanges(withDrawing))
            var moved = opening
            moved.transformContent(CGAffineTransform(translationX: 12, y: 9))
            XCTAssertTrue(draft.hasChanges(moved))

            XCTAssertTrue(draft.hasChanges(nil), "An unexpectedly missing document is not a clean baseline.")
            editor.markup = opening
            XCTAssertFalse(draft.hasChanges(editor.markup), "Restoring the actual opening snapshot is clean.")
            XCTAssertEqual(source, opening, "Local changes must not mutate the source snapshot.")
        }

        try exercise(original)
        var annotated = original
        annotated.insertNewShape(configuration: style, frame: frame)
        let persisted = try await annotated.dataRepresentation()
        try exercise(PaperMarkup(dataRepresentation: persisted))
    }
}
