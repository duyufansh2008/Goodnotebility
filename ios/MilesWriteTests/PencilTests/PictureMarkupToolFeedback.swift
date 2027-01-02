import PaperKit
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension PencilTests {
    @MainActor
    func testPictureMarkupFeedbackUsesTheControllerModesAndInsertionResult() throws {
        guard #available(iOS 26, *) else { throw XCTSkip("PaperKit requires iOS 26.") }
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 240)
        var base = PaperMarkup(bounds: bounds)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let picture = UIGraphicsImageRenderer(bounds: bounds, format: format).image { renderer in
            UIColor.white.setFill()
            renderer.fill(bounds)
        }
        base.insertNewImage(try XCTUnwrap(picture.cgImage), frame: bounds, rotation: 0)
        let editor = PaperMarkupViewController(markup: base, supportedFeatureSet: .latest)
        editor.loadViewIfNeeded()
        let original = try XCTUnwrap(editor.markup)
        let traits = UITraitCollection(userInterfaceStyle: .light)

        PictureMarkupTool.selection.apply(to: editor)
        XCTAssertEqual(editor.directTouchMode, .selection)
        XCTAssertEqual(PictureMarkupTool.current(in: editor), .selection)

        PictureMarkupTool.pen.apply(to: editor)
        XCTAssertEqual(editor.directTouchMode, .drawing)
        let pen = try XCTUnwrap(editor.drawingTool as? PKInkingTool)
        XCTAssertEqual(pen.inkType, .pen)
        XCTAssertEqual(pen.width, 4, accuracy: 0.001)
        let expectedPen = PKInkingTool(.pen, color: .systemRed, width: 4)
        XCTAssertEqual(pen.color.resolvedColor(with: traits).inkHex, expectedPen.color.resolvedColor(with: traits).inkHex)
        XCTAssertEqual(PictureMarkupTool.current(in: editor), .pen)

        PictureMarkupTool.marker.apply(to: editor)
        XCTAssertEqual(editor.directTouchMode, .drawing)
        let marker = try XCTUnwrap(editor.drawingTool as? PKInkingTool)
        XCTAssertEqual(marker.inkType, .marker)
        XCTAssertEqual(marker.width, 22, accuracy: 0.001)
        let expectedMarker = PKInkingTool(.marker, color: .systemYellow, width: 22)
        XCTAssertEqual(marker.color.resolvedColor(with: traits).inkHex, expectedMarker.color.resolvedColor(with: traits).inkHex)
        XCTAssertEqual(PictureMarkupTool.current(in: editor), .marker)

        PictureMarkupTool.eraser.apply(to: editor)
        XCTAssertEqual(editor.directTouchMode, .drawing)
        XCTAssertTrue(editor.drawingTool is PKEraserTool)
        XCTAssertEqual(PictureMarkupTool.current(in: editor), .eraser)
        XCTAssertEqual(editor.markup, original, "Selecting a tool must not edit the image.")

        // A controller change that did not come from our four buttons must
        // not keep displaying a stale selected state or falsely claim a pen.
        editor.drawingTool = PKInkingTool(.pencil, color: .black, width: 5)
        XCTAssertNil(PictureMarkupTool.current(in: editor))

        PictureMarkupTool.marker.apply(to: editor)
        var shape = original
        shape.insertNewShape(configuration: ShapeConfiguration(type: .rectangle, fillColor: nil,
            strokeColor: UIColor.systemRed.cgColor, lineWidth: 4),
            frame: CGRect(x: 10, y: 20, width: 60, height: 30), rotation: 0)
        // The same replacement path used for actual Rectangle, Ellipse,
        // Add Text and the registered undo commands.
        PictureMarkup.install(shape, in: editor)
        XCTAssertEqual(editor.directTouchMode, .selection)
        XCTAssertEqual(PictureMarkupTool.current(in: editor), .selection)
        XCTAssertEqual(editor.markup, shape)
        XCTAssertNotEqual(shape, original)

        PictureMarkupTool.pen.apply(to: editor)
        var text = shape
        text.insertNewTextbox(attributedText: NSAttributedString(string: "Synthetic note"),
                              frame: CGRect(x: 20, y: 60, width: 120, height: 40), rotation: 0)
        PictureMarkup.install(text, in: editor)
        XCTAssertEqual(PictureMarkupTool.current(in: editor), .selection)
        XCTAssertEqual(editor.markup, text)
    }
}
