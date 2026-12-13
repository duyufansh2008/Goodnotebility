import XCTest
import UIKit
import ZIPFoundation
@testable import MilesWrite

final class AssistantTests: XCTestCase {
    @MainActor
    func testPDFPreviewsLimitPagesAndDoNotIncludeNeighbor() throws {
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 160, height: 240))
        let data = renderer.pdfData { context in
            for color in [UIColor.blue, .red, .green] {
                context.beginPage()
                color.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 160, height: 240))
            }
        }
        var block = BoardBlock(kind: .pdf, data: data)
        block.mode = "double"
        block.page = 2
        let pages = try Tutor.previews(block)
        XCTAssertEqual(pages.count, 2)
        XCTAssertNotEqual(pages.first, pages.last)
        for value in pages {
            let bytes = try XCTUnwrap(Data(base64Encoded: String(value.dropFirst("data:image/jpeg;base64,".count))))
            let bitmap = try XCTUnwrap(UIImage(data: bytes))
            XCTAssertLessThan(bitmap.size.width, bitmap.size.height)
        }
    }

    func testNamingUsesBoardAndSkipsEmptySuggestions() throws {
        let response = #"{"board":"矩形面积","file":"示例","summary":"测试"}"#
        XCTAssertEqual(try Tutor.boardName(Data(response.utf8)), "矩形面积")
        XCTAssertThrowsError(try Tutor.boardName(Data(#"{"board":"","file":"文件名"}"#.utf8)))
    }

    func testChatKitAccumulatesAndDeduplicates() throws {
        var stream = TutorStream()
        let update = #"data: {"type":"thread.item.updated","item_id":"n","update":{"type":"assistant_message.content_part.text_delta","delta":"你好"}}"#
        let done = #"data: {"type":"thread.item.done","item":{"id":"n","type":"assistant_message","content":[{"text":"你好"}]}}"#
        XCTAssertNil(try stream.feed(update))
        XCTAssertEqual(try stream.feed(""), "你好")
        XCTAssertThrowsError(try stream.finish())
        _ = try stream.feed(done)
        try stream.finish()
        XCTAssertEqual(stream.answer, "你好")
    }

    func testNoRequestBeforeSendAndServerSchema() throws {
        let request = try Tutor.request("ask", ["language": "zh-Hans", "question": "你好"])
        XCTAssertEqual(request.url?.absoluteString, "https://miles.bar/write/api/ask")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Origin"), "https://miles.bar")
        XCTAssertThrowsError(try Tutor.request("ask", ["text": String(repeating: "A", count: 5_242_880)]))
    }

    @MainActor
    func testSafeEditAndStaleReference() throws {
        let value: TutorJSON = ["kind": "sheet", "title": "矩形面积", "rows": [["长", "宽"], [3, 4]], "place": true]
        let sheet = try Tutor.output(value, previous: nil)
        var catalog = TutorCatalog([sheet])
        let proposal: TutorJSON = ["ref": 1, "change": ["action": "cells", "cells": [["row": 2, "column": 2, "value": 5]]]]
        XCTAssertThrowsError(try catalog.edit(proposal, current: [sheet]))
        try catalog.inspect(["ref": 1, "page": 1], current: [sheet])
        let edit = try catalog.edit(proposal, current: [sheet])
        XCTAssertEqual(edit.result.rows[1][1], "5")
        XCTAssertEqual(sheet.rows[1][1], "4")
        XCTAssertThrowsError(try catalog.edit(proposal, current: [edit.result]))
        XCTAssertThrowsError(try Tutor.edit(sheet, change: ["action": "cells", "cells": [["row": 4, "column": 1, "value": 7]]]))
        XCTAssertThrowsError(try Tutor.cell(true))
    }

    func testWorkbookEscapesUntrustedCells() throws {
        let sheet = BoardBlock(kind: .sheet, title: "../../book", rows: [["=1+2", "a&b", "001", "7"]])
        XCTAssertTrue(TutorWorkbook.csv(sheet.rows).contains("'=1+2"))
        let url = try TutorWorkbook.write(sheet, excel: true)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let archive = try Archive(url: url, accessMode: .read)
        let entry = try XCTUnwrap(archive["xl/worksheets/sheet1.xml"])
        var data = Data()
        _ = try archive.extract(entry) { data.append($0) }
        let xml = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(xml.contains("a&amp;b"))
        XCTAssertTrue(xml.contains(">001</t>"))
        XCTAssertTrue(xml.contains(">=1+2</t>"))
        XCTAssertFalse(xml.contains("<f>"))
    }

    func testInteractiveSubset() throws {
        let input = """
        root = Col([Slider($side, 1, 12, 1, "边长"), Text("面积 = " + ($side * $side))])
        $side = 3
        """
        let exercise = try XCTUnwrap(TutorExercise.parse(input))
        XCTAssertEqual(exercise.controls.count, 2)
        XCTAssertEqual(exercise.values["$side"], 3)
        XCTAssertEqual(TutorExercise.calculate(3, "*", 3), 9)
        XCTAssertNil(TutorExercise.calculate(3, "/", 0))
        XCTAssertNil(TutorExercise.parse("root = Window(location)"))
        XCTAssertNil(TutorExercise.parse(#"Slider($n, 2, 1, 0, "高度")"#))
    }

    func testInteractiveChartTableAndChoices() throws {
        let input = """
        root = Col([SegmentedControl($style, ["bar","line"]), Chart($style,[{"x":"A","y":3}],"x",["y"]), Table(["A","B"],[[1,"text"],[2,3]])])
        $style = "line"
        """
        let model = try XCTUnwrap(TutorExercise.parse(input))
        XCTAssertEqual(model.controls.count, 3)
        XCTAssertEqual(model.initial["$style"], "line")
        XCTAssertEqual(model.controls.last, .table([["A", "B"], ["1", "text"], ["2", "3"]]))
    }

    func testHistoryIsBoundedAndIsolated() throws {
        var thread = TutorThread()
        for i in 1...5 {
            thread.turns.append(TutorTurn(question: String(i), answer: "答", sources: [], output: nil))
        }
        XCTAssertEqual(thread.history.count, 6)
        XCTAssertEqual(thread.history.first?["content"], "3")
        let boardID = UUID().uuidString
        defer { try? FileManager.default.removeItem(at: TutorThread.location(boardID)) }
        try TutorThread.persist([thread], boardID: boardID)
        XCTAssertEqual(try TutorThread.load(boardID).first?.id, thread.id)
        XCTAssertTrue(try TutorThread.load(boardID + "other").isEmpty)
    }
}

extension AssistantTests {
    func testHistorySearchExportAndLocalReferences() throws {
        let source = TutorReference(blockID: "private-local-identifier", page: 1, label: "课件 · 2")
        let sheet = BoardBlock(kind: .sheet, rows: [["面积", "9"]])
        let turn = TutorTurn(question: "如何计算？", answer: "边长的平方", sources: [source.label],
                             output: sheet, references: [source])
        var thread = TutorThread(turns: [turn])
        thread.customTitle = "../几何"
        XCTAssertTrue(thread.matches("几何"))
        XCTAssertTrue(thread.matches("平方"))
        XCTAssertTrue(thread.matches("课件"))
        XCTAssertFalse(thread.matches("private-local-identifier"))
        let url = try thread.export()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        XCTAssertEqual(url.pathExtension, "txt")
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("面积\t9"))
        XCTAssertFalse(text.contains(source.blockID))
        XCTAssertFalse(thread.history.description.contains(source.blockID))
        let encoded = try PropertyListEncoder().encode(thread)
        let copy = try PropertyListDecoder().decode(TutorThread.self, from: encoded)
        XCTAssertEqual(copy.turns.first?.references, [source])
    }

    @MainActor
    func testLargeCatalogFindsNamedDocumentAndGuardsReadSet() throws {
        let target = BoardBlock(id: "private-123", kind: .presentation, title: "几何.pptx", text: "第一章\u{c}第二章")
        let pick = BoardBlock(kind: .text, title: "选中", text: "已选中")
        let others = (0..<120).map { BoardBlock(kind: .image, title: "图片\($0)") }
        let blocks = [target, pick] + others
        var catalog = TutorCatalog(blocks, question: "打开几何", visible: pick.frame, selectedID: pick.id)
        XCTAssertEqual(catalog.items.count, 100)
        XCTAssertEqual(catalog.items.first, pick)
        XCTAssertEqual(catalog.items[1], target)
        try catalog.inspect(["ref": 2, "page": 2], current: blocks)
        XCTAssertEqual(catalog.reads.first?["text"] as? String, "第二章")
        XCTAssertEqual(catalog.references.first?.page, 1)
        XCTAssertFalse(catalog.json.description.contains(target.id))
        XCTAssertThrowsError(try catalog.inspect(["ref": 1, "page": 1], current: [pick] + others))
        XCTAssertThrowsError(try catalog.check(current: [pick]))
    }

    func testPreviousProposalCannotDuplicateEditAndTypedCellsKeepStrings() throws {
        let edit = TutorTurn(question: "请修改", answer: "修改预览", sources: [], output: nil, isEdit: true)
        XCTAssertThrowsError(try Tutor.output(["kind": "previous", "place": true], previous: edit))
        let proposal: TutorJSON = ["kind": "sheet", "title": "数据", "rows": [[45, "45"] as [Any]], "place": false]
        let output = try Tutor.output(proposal, previous: nil)
        XCTAssertEqual(output.numberCells, [0: 45])
        let change: TutorJSON = ["action": "cells", "cells": [["row": 1, "column": 1, "value": "45"] as TutorJSON]]
        let modified = try Tutor.edit(output, change: change)
        XCTAssertEqual(modified.result.numberCells, [:])
    }
}

extension AssistantTests {
    @MainActor
    func testVideoFrameRequiresExplicitOneShotPermissionAndLocalMovie() async throws {
        let item = BoardBlock(kind: .video, title: "clip.mov", data: Data("#EXTM3U\nhttps://invalid.test/media".utf8))
        var catalog = TutorCatalog([item])
        let proposal: TutorJSON = ["ref": 1, "page": 7]
        XCTAssertThrowsError(try catalog.inspect(["ref": 1, "page": 1], current: [item]))
        do {
            try await catalog.inspectRequested(proposal, current: [item], allowedVideo: nil)
            XCTFail("Unapproved video")
        } catch { XCTAssertTrue(error is TutorError) }
        do {
            try await catalog.inspectRequested(proposal, current: [item], allowedVideo: item)
            XCTFail("Playlist must be rejected before opening an asset")
        } catch { XCTAssertTrue(error is DocumentError) }
        XCTAssertTrue(catalog.reads.isEmpty)
        XCTAssertTrue(catalog.references.isEmpty)
    }
}

extension AssistantTests {
    func testSheetFormulasRecalculateAndRoundTripWithoutExecutingStrings() throws {
        var block = BoardBlock(kind: .sheet, rows: [["2", "", "004"], ["6", "", "=CMD('!')"]])
        SheetFormula.edit("=ROUND(AVERAGE(A1:$A$2)*1.25,2)", row: 0, column: 1, block: &block)
        SheetFormula.edit("=B1+SUM(A1:A2)*2^2", row: 1, column: 1, block: &block)
        XCTAssertTrue(block.needsNativeArchive)
        XCTAssertEqual(block.rows[0][1], "5")
        XCTAssertEqual(block.rows[1][1], "37")
        SheetFormula.edit("10", row: 1, column: 0, block: &block)
        XCTAssertEqual(block.rows[1][1], "55.5")
        let file = try TutorWorkbook.write(block, excel: true)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let archive = try DocumentPackage(Data(contentsOf: file))
        let xml = String(decoding: try archive.read("xl/worksheets/sheet1.xml"), as: UTF8.self)
        XCTAssertTrue(xml.contains("<f>B1+SUM(A1:A2)*2^2</f>"))
        XCTAssertFalse(xml.contains("<f>CMD"))
        let copy = try archive.workbook()
        XCTAssertEqual(copy.rows, block.rows)
        XCTAssertEqual(copy.formulaCells, block.formulaCells)
        let cell: TutorJSON = ["row": 1, "column": 2, "value": "20"]
        let edited = try Tutor.edit(copy, change: ["action": "cells", "cells": [cell]]).result
        XCTAssertNil(edited.formulaCells?[1])
        XCTAssertEqual(edited.rows[1][1], "68")
    }

    func testSheetFormulaRejectsExternalReferencesAndCycles() throws {
        var block = BoardBlock(kind: .sheet, rows: [["", "", ""]])
        for value in ["=WEBSERVICE(\"https://invalid.test\")", "=cmd|' !A0", "=['a']!A1", "=HYPERLINK(B1)", "=2/0", "=2^1024"] {
            SheetFormula.edit(value, row: 0, column: 0, block: &block)
            XCTAssertTrue(block.rows[0][0].hasPrefix("#"))
            XCTAssertNil(block.numberCells?[0])
        }
        SheetFormula.edit("=B1", row: 0, column: 0, block: &block)
        SheetFormula.edit("=A1", row: 0, column: 1, block: &block)
        XCTAssertEqual(block.rows[0][0], "#CYCLE!")
        SheetFormula.edit("=2+PRODUCT(2,3)", row: 0, column: 1, block: &block)
        XCTAssertEqual(block.rows[0][0], "8")
    }
}

extension AssistantTests {
    func testSelectionFormattingRespectsUTF16AndCanBeReversed() throws {
        let source = "🧮 \(String(repeating: "汉字", count: 2))"
        let selection = NSRange(location: 3, length: 4)
        let edit = try XCTUnwrap(RichSelection.bold.edit(in: source, selected: selection))
        let formatted = (source as NSString).replacingCharacters(in: edit.range, with: edit.text)
        XCTAssertEqual(formatted, "🧮 **汉字汉字**")
        let reverse = try XCTUnwrap(RichSelection.bold.edit(in: formatted, selected: edit.selection))
        XCTAssertEqual((formatted as NSString).replacingCharacters(in: reverse.range, with: reverse.text), source)
        let numbered = try XCTUnwrap(RichSelection.number.edit(in: "a\nb\n", selected: NSRange(location: 0, length: 4)))
        XCTAssertEqual(numbered.text, "1. a\n2. b\n")
        XCTAssertNil(RichSelection.math.edit(in: source, selected: NSRange(location: 1, length: 0)))
    }

    func testInteractiveArithmeticAndUnsupportedCalls() throws {
        let source = #"""
        root = Col([Title("运动"), Slider($a, 1, 12, 1, "速度"), Text("距离 = " + ($a * $b + 3) + " 米"), Badge("练习")])
        $a = 2
        $b = 4
        """#
        let ui = try XCTUnwrap(TutorExercise.parse(source))
        XCTAssertEqual(ui.controls.count, 4)
        guard case .expression(let label, let formula, let unit) = ui.controls[2] else { return XCTFail("missing live expression") }
        XCTAssertEqual(label, "距离 = ")
        XCTAssertEqual(unit, " 米")
        XCTAssertEqual(TutorExercise.evaluate(formula, values: ui.values), 11)
        XCTAssertNil(TutorExercise.evaluate("$a / 0", values: ui.values))
        XCTAssertNil(TutorExercise.evaluate("fetch(3)", values: ui.values))
        XCTAssertNil(TutorExercise.evaluate("$x+1", values: ui.values))
        XCTAssertNil(TutorExercise.evaluate(String(repeating: "(", count: 30) + "1" + String(repeating: ")", count: 30), values: [:]))
    }

    @MainActor
    func testCatalogIncludesOnlyRequestedOfficePageAndSourceValues() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16)).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }
        let page = DocumentPreviewPage(width: 320, height: 240, image: image, png: true)
        let item = BoardBlock(kind: .presentation, title: "课件.pptx",
                              text: "第一页\u{c}第二页", webPages: [page, page])
        var catalog = TutorCatalog([item])
        try catalog.inspect(["ref": 1, "page": 2], current: [item])
        XCTAssertEqual(catalog.reads.first?["text"] as? String, "第二页")
        XCTAssertTrue((catalog.reads.first?["image"] as? String)?.hasPrefix("data:image/jpeg;base64,") == true)
        XCTAssertEqual(catalog.references.first?.page, 1)
        XCTAssertThrowsError(try catalog.inspect(["ref": 1, "page": 2], current: [item]))
    }
}

extension AssistantTests {
    func testTutorMarkdownPreservesEscapedCellAndCodeFence() {
        let fence = String(repeating: "\u{60}", count: 3)
        let content = "说明\n|名称|值|\n|:---|---:|\n|A\\|B|$3$|\n\(fence)js\nalert(1)\n\(fence)"
        XCTAssertEqual(TutorMarkdown.parts(content), [
            .paragraph("说明"), .table([["名称", "值"], ["A|B", "$3$"]]), .code("alert(1)")
        ])
    }
}
