import CoreText
import Darwin
import ImageIO
import PDFKit
import PencilKit
import XCTest
import UniformTypeIdentifiers
import ZIPFoundation
@testable import MilesWrite

final class DocsTests: XCTestCase {
    func testDocumentErrorsUseTranslatedDescriptionsAndKeepSourceFallback() throws {
        for code in ["en", "zh-Hant"] {
            let url = try XCTUnwrap(Bundle.main.url(forResource: code, withExtension: "lproj"))
            let localized = try XCTUnwrap(Bundle(url: url))
            for error in DocumentError.allCases {
                let expected = localized.localizedString(forKey: error.rawValue, value: "MISSING", table: nil)
                XCTAssertNotEqual(expected, "MISSING", "\(code): \(error)")
                XCTAssertFalse(expected.isEmpty)
                XCTAssertEqual(error.message(in: localized), expected)
            }
        }
        for error in DocumentError.allCases {
            XCTAssertEqual(error.localizedDescription, Bundle.main.localizedString(
                forKey: error.rawValue, value: error.rawValue, table: nil))
        }
    }
}

extension DocsTests {
    func testClassroomOverviewDrawsEquationAttachment() throws {
        let formula = #"$$\frac{1}{2}$$"#
        let value = TutorTextRenderer(source: formula, size: 24, color: .black).attributedText()
        XCTAssertFalse(value.string.contains("$"))
        let attachment = try XCTUnwrap(value.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment)
        XCTAssertNotNil(attachment.image)
        let rect = CGRect(x: 0, y: 0, width: 300, height: 160)
        let page = UIGraphicsImageRenderer(size: rect.size)
        let blank = page.image { _ in }
        let equation = BoardBlock(kind: .text, frame: rect, text: formula, size: 24)
        let drawn = page.image { _ in ClassroomExport.drawText(equation, fallback: .black) }
        XCTAssertNotEqual(try XCTUnwrap(blank.pngData()), try XCTUnwrap(drawn.pngData()))
        XCTAssertEqual(equation.text, formula)
    }
}

extension DocsTests {
    func testClassroomTableDrawsLastRowAtBoardScale() {
        let frame = CGRect(x: 0, y: 0, width: 380, height: 180)
        var rows = Array(repeating: ["", ""], count: 20)
        rows[0] = ["Header"]
        let grid = BoardTableLayout(rows: rows, frame: frame)
        XCTAssertEqual(grid.columns, 2)
        XCTAssertEqual(grid.cell(19, 1).maxY, frame.maxY, accuracy: 0.01)
        XCTAssertLessThan(grid.fontSize, grid.height)
        func rendered(_ cells: [[String]]) -> Data? {
            let sheet = BoardBlock(kind: .sheet, frame: frame, rows: cells, size: 22)
            return UIGraphicsImageRenderer(size: frame.size).image { renderer in
                ClassroomExport.drawTable(sheet, in: renderer.cgContext)
            }.pngData()
        }
        let before = rendered(rows)
        rows[19][1] = "Final answer"
        XCTAssertNotEqual(before, rendered(rows))
    }
}

extension DocsTests {
    @MainActor
    func testRestoredTutorFormulasWithFontAlreadyRegistered() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("chat.plist")
        let answer = #"A $x_1^2$ and $$\frac{a}{b}$$"#
        let turn = TutorTurn(question: "Q", answer: answer, sources: [], output: nil)
        try TutorArchive.store([TutorThread(turns: [turn])], url: url)

        // Registration can also fail if another component already loaded this
        // font. Never unregister a font the test did not register itself.
        let file = try XCTUnwrap(TutorTextRenderer.mathFontURL(in: .main))
        let provider = try XCTUnwrap(CGDataProvider(filename: file.path))
        let font = try XCTUnwrap(CGFont(provider))
        let registered = CTFontManagerRegisterGraphicsFont(font, nil)
        defer { if registered { CTFontManagerUnregisterGraphicsFont(font, nil) } }
        for _ in 0..<2 {
            TutorTextRenderer.clearFormulaImages()
            let saved = try XCTUnwrap(TutorArchive.load(url).first?.turns.first?.answer)
            XCTAssertEqual(saved, answer)
            let value = TutorTextRenderer(source: saved, size: 17, color: .black).attributedText()
            var count = 0
            value.enumerateAttribute(.attachment, in: NSRange(location: 0, length: value.length)) { item, _, _ in
                if let attachment = item as? NSTextAttachment {
                    XCTAssertNotNil(attachment.image)
                    count += 1
                }
            }
            XCTAssertEqual(count, 2)
        }
    }

    func testUnavailableTutorMathPreservesLiteralSource() throws {
        let raw = #"\[\rule{2pt}{3pt} + x_1 + y_2\]"#
        let value = TutorTextRenderer(source: raw, size: 17, color: .black).attributedText()
        XCTAssertEqual(value.string, raw)
        // Xcode embeds SwiftMath resources in the .xctest bundle too.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".bundle")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = ["CFBundleIdentifier": "bar.miles.tests.empty", "CFBundlePackageType": "BNDL"]
        try PropertyListEncoder().encode(info).write(to: folder.appendingPathComponent("Info.plist"))
        let empty = try XCTUnwrap(Bundle(url: folder))
        XCTAssertNil(TutorTextRenderer.mathFontURL(in: empty))
    }
}
