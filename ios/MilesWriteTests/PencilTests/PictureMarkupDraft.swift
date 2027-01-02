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
            let history = UndoManager()
            history.groupsByEvent = false
            history.beginUndoGrouping()
            PictureMarkup.install(withShape, in: editor, tracking: draft, history: history)
            history.endUndoGrouping()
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
            XCTAssertTrue(history.canUndo)
            history.undo()
            XCTAssertTrue(PictureMarkupDraft.matchesRestoredContent(try XCTUnwrap(editor.markup), requested: opening))
            XCTAssertFalse(draft.hasChanges(editor.markup), "Restoring the actual opening snapshot is clean.")
            XCTAssertEqual(source, opening, "Local changes must not mutate the source snapshot.")
        }

        try exercise(original)
        var annotated = original
        annotated.insertNewShape(configuration: style, frame: frame)
        let persisted = try await annotated.dataRepresentation()
        try exercise(PaperMarkup(dataRepresentation: persisted))
    }

    @MainActor
    func testPictureMarkupOwnUndoRestoresOpeningAndPreservesOtherEdits() throws {
        guard #available(iOS 26, *) else { throw XCTSkip("PaperKit requires iOS 26.") }
        let bounds = CGRect(x: 0, y: 0, width: 160, height: 120)
        let image = UIGraphicsImageRenderer(bounds: bounds).image { renderer in
            UIColor.white.setFill()
            renderer.fill(bounds)
        }
        var original = PaperMarkup(bounds: bounds)
        original.insertNewImage(try XCTUnwrap(image.cgImage), frame: bounds, rotation: 0)
        // Start with existing editable content, not an empty document.
        original.insertNewTextbox(attributedText: NSAttributedString(string: "Original"),
                                  frame: CGRect(x: 5, y: 5, width: 100, height: 25), rotation: 0)
        let editor = PaperMarkupViewController(markup: original, supportedFeatureSet: .latest)
        editor.loadViewIfNeeded()
        let opening = try XCTUnwrap(editor.markup)
        let draft = PictureMarkupDraft(opening: opening)
        // Use the real Foundation undo callbacks and the same installer as the
        // image sheet, in an isolated history for this controller.
        let history = UndoManager()
        history.groupsByEvent = false
        func apply(_ page: PaperMarkup) {
            history.beginUndoGrouping()
            PictureMarkup.install(page, in: editor, tracking: draft, history: history)
            history.endUndoGrouping()
        }
        func undo() {
            XCTAssertTrue(history.canUndo)
            history.undo()
        }
        func redo() {
            XCTAssertTrue(history.canRedo)
            history.redo()
        }

        XCTAssertFalse(draft.hasChanges(editor.markup))
        let frame = CGRect(x: 30, y: 50, width: 60, height: 20)
        let style = ShapeConfiguration(type: .rectangle, fillColor: nil,
                                       strokeColor: UIColor.red.cgColor, lineWidth: 4)
        var shape = opening
        shape.insertNewShape(configuration: style, frame: frame, rotation: 0)
        apply(shape)
        XCTAssertTrue(draft.hasChanges(editor.markup))
        undo()
        XCTAssertFalse(draft.hasChanges(editor.markup))
        XCTAssertTrue(PictureMarkupDraft.matchesRestoredContent(try XCTUnwrap(editor.markup), requested: opening))
        redo()
        XCTAssertTrue(draft.hasChanges(editor.markup))

        // Undoing only the second edit must never present the first as clean.
        var another = try XCTUnwrap(editor.markup)
        another.insertNewTextbox(attributedText: NSAttributedString(string: "Second"), frame: frame, rotation: 0)
        apply(another)
        XCTAssertTrue(draft.hasChanges(editor.markup))
        undo()
        XCTAssertTrue(draft.hasChanges(editor.markup))
        undo()
        XCTAssertFalse(draft.hasChanges(editor.markup))
        XCTAssertTrue(PictureMarkupDraft.matchesRestoredContent(try XCTUnwrap(editor.markup), requested: opening))

        // New editable content can look identical to the underlying picture.
        // Never clear an unrelated change using visible-pixel equivalence.
        let white = ShapeConfiguration(type: .rectangle, fillColor: UIColor.white.cgColor,
                                       strokeColor: UIColor.white.cgColor, lineWidth: 1)
        var hidden = try XCTUnwrap(editor.markup)
        hidden.insertNewShape(configuration: white, frame: frame, rotation: 0)
        editor.markup = hidden
        XCTAssertTrue(draft.hasChanges(editor.markup))
        XCTAssertFalse(PictureMarkupDraft.matchesRestoredContent(try XCTUnwrap(editor.markup), requested: opening))
        XCTAssertTrue(draft.hasChanges(nil))
    }

    @MainActor
    func testPictureMarkupRestorationComparisonAlignsOnlyOuterDocumentIdentity() throws {
        guard #available(iOS 27, *) else { throw XCTSkip("Writable PaperKit document identity requires iOS 27.") }
        let bounds = CGRect(x: 0, y: 0, width: 160, height: 120)
        var opening = PaperMarkup(bounds: bounds)
        let frame = CGRect(x: 10, y: 10, width: 50, height: 20)
        let style = ShapeConfiguration(type: .rectangle, fillColor: nil,
                                       strokeColor: UIColor.red.cgColor, lineWidth: 4)
        opening.insertNewShape(configuration: style, frame: frame, rotation: 0)
        var rebound = opening
        let replacementID = PaperMarkup(bounds: bounds).id
        XCTAssertNotEqual(replacementID, opening.id)
        rebound.id = replacementID
        XCTAssertTrue(PictureMarkupDraft.matchesRestoredContent(rebound, requested: opening))
        XCTAssertEqual(rebound.id, replacementID, "Comparison must not change the live identity.")
        var changed = rebound
        changed.insertNewTextbox(attributedText: NSAttributedString(string: "Different content"),
                                 frame: frame, rotation: 0)
        XCTAssertFalse(PictureMarkupDraft.matchesRestoredContent(changed, requested: opening))
        changed = rebound
        changed.append(contentsOf: PKDrawing(strokes: [mark(CGPoint(x: 30, y: 40), PKInk(.pen, color: .red))]))
        XCTAssertFalse(PictureMarkupDraft.matchesRestoredContent(changed, requested: opening))
        changed = rebound
        changed.transformContent(CGAffineTransform(translationX: 12, y: 9))
        XCTAssertFalse(PictureMarkupDraft.matchesRestoredContent(changed, requested: opening))
    }
}
