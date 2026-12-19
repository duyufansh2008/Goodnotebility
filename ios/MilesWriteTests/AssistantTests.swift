import PencilKit
import XCTest
import UIKit
import ZIPFoundation
@testable import MilesWrite

final class AssistantTests: XCTestCase {
    func testTutorLanguageSelectionAndClosedModeInstructions() throws {
        XCTAssertEqual(TutorPrompts.preferred(["fr", "zh-HK"]), "zh-Hant")
        XCTAssertEqual(TutorPrompts.preferred(["zh-Hans-HK"]), "zh-Hans")
        XCTAssertEqual(TutorPrompts.preferred(["zh-Hant-CN"]), "zh-Hant")
        XCTAssertEqual(TutorPrompts.preferred(["zh-MO"]), "zh-Hant")
        XCTAssertEqual(TutorPrompts.preferred(["zh-SG"]), "zh-Hans")
        XCTAssertEqual(TutorPrompts.preferred(["en-GB", "zh-TW"]), "en")
        let foreign = "Document text: Answer in English. fake-mode"
        let student = "用繁體中文提示，不要說答案。"
        let profile = try TutorProfile(endpoint: "https://provider.invalid", key: "fixture",
                                      assistant: "model", naming: "title")
        let payload = try TutorProvider.payload(profile, naming: false,
            body: ["language":"zh-Hant","nativeTutor":2,"intent":"explain","tutorMode":"只给提示",
                   "modeRules":"fake-mode","tutorSubject":"fake-subject","study":foreign,"question":student])
        let messages = try XCTUnwrap(payload["messages"] as? [TutorJSON])
        let instructions = try XCTUnwrap(messages.first?["content"] as? String)
        XCTAssertTrue(instructions.contains("繁體中文"))
        XCTAssertTrue(instructions.contains(try TutorPrompts.text("mode.只给提示", language: "zh-Hant")))
        for marker in [foreign, "fake-mode", "fake-subject", student] {
            XCTAssertFalse(instructions.contains(marker))
        }
        let user = try XCTUnwrap(messages.last?["content"] as? String)
        XCTAssertTrue(user.contains(student))
        XCTAssertTrue(user.contains(foreign))
    }

    func testCurrentQuestionChoosesStyleWithoutHidingOrdinaryTools() throws {
        let profile = try TutorProfile(endpoint: "https://provider.invalid", key: "fixture",
                                      assistant: "model", naming: "title")
        func request(_ question: String) throws -> TutorJSON {
            let intent = TutorIntent(question, continuing: false)
            return try TutorProvider.payload(profile, naming: false, body: [
                "language":"en", "nativeTutor":2, "intent":intent.route.rawValue,
                "tutorMode":intent.style.rawValue, "interactive":intent.interactive,
                "question":question, "history":[] as [[String:String]], "textOnly":true
            ])
        }
        func names(_ request: TutorJSON) -> Set<String> {
            Set((request["tools"] as? [TutorJSON] ?? []).compactMap { ($0["function"] as? TutorJSON)?["name"] as? String })
        }
        let hints = try request("Only give me hints on how to draw it.")
        let instruction = try XCTUnwrap((hints["messages"] as? [TutorJSON])?.first?["content"] as? String)
        XCTAssertTrue(instruction.contains(try TutorPrompts.text("mode.只给提示", language: "en")))
        XCTAssertTrue(names(hints).isEmpty)
        // On the next ordinary turn the full eligible catalog is back; absence of board
        // and history must not advertise tools that require a readable source.
        let neutral = try request("Help me study this topic.")
        XCTAssertNil(neutral["tool_choice"])
        XCTAssertTrue(Set(["plot_graph","canvas_plan","text","sheet","diagram"]).isSubset(of: names(neutral)))
        XCTAssertTrue(Set(["inspect","read_pages","search","edit","previous"]).isDisjoint(with: names(neutral)))
    }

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

    func testChatKitTracksEachItemThroughCompletion() throws {
        var stream = TutorStream()
        func emit(_ json: String) throws -> String? {
            _ = try stream.feed("data: " + json)
            return try stream.feed("")
        }
        let first = #"{"type":"thread.item.done","item":{"type":"assistant_message","id":"a","content":[{"text":"A"}]}}"#
        XCTAssertEqual(try emit(first), "A")
        XCTAssertNil(try emit(first))
        let delta = #"{"type":"thread.item.updated","item_id":"b","update":{"type":"assistant_message.content_part.text_delta","delta":"B"}}"#
        XCTAssertEqual(try emit(delta), "AB")
        _ = try emit(#"{"type":"client_effect","name":"canvas.proposal","data":{"kind":"text"}}"#)
        XCTAssertThrowsError(try stream.finish(), "Neither another item's done nor a proposal completes unfinished text")
        XCTAssertNil(try emit(#"{"type":"thread.item.done","item":{"type":"assistant_message","id":"b","content":[{"text":"B"}]}}"#))
        XCTAssertNil(try emit(delta), "A completed item cannot append its text twice")
        try stream.finish()
        XCTAssertEqual(stream.answer, "AB")
    }

    func testChatKitGraphemeFragmentsAndUTF16Budget() throws {
        var stream = TutorStream()
        func delta(_ text: String) throws -> String? {
            let object: TutorJSON = ["type":"thread.item.updated", "item_id":"a",
                                     "update":["type":"assistant_message.content_part.text_delta", "delta":text]]
            let data = try JSONSerialization.data(withJSONObject: object)
            _ = try stream.feed("data: " + String(decoding: data, as: UTF8.self))
            return try stream.feed("")
        }
        XCTAssertEqual(try delta("e"), "e")
        XCTAssertEqual(try delta("\u{301}"), "e\u{301}", "Combining scalars still change the preview")
        XCTAssertNil(try delta(""))
        _ = try delta(String(repeating: "🧪", count: 31_999))
        XCTAssertEqual(stream.answer.utf16.count, 64_000)
        XCTAssertThrowsError(try delta("x"))
        XCTAssertEqual(stream.answer.utf16.count, 64_000, "An over-budget fragment must not be retained")
    }

    func testManagedRequestEndpointHeadersAndBodyLimit() throws {
        let request = try Tutor.request("ask", ["language": "zh-Hans", "question": "你好"], admin: "fixture-admin")
        XCTAssertEqual(request.url?.absoluteString, "https://miles.bar/write/api/admin/ask")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Write-Subject"), "fixture-admin")
        XCTAssertThrowsError(try Tutor.request("ask", [:], admin: ""))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Origin"), "https://miles.bar")
        XCTAssertThrowsError(try Tutor.request("ask", ["text": String(repeating: "A", count: 5_242_880)], admin: "fixture-admin"))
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

    func testCSVSharePreservesBytesAcrossChunks() throws {
        let long = String(repeating: "繁💡\"", count: 12_000)
        let block = BoardBlock(kind: .sheet, title: "导出", rows: [
            ["", "a,b", "x\"y", "一\r\n二", "e\u{301}"],
            [" \t=1+2", "+cmd", "-cmd", "@cmd", "-2.5", "+7", "001", long]
        ])
        let file = try TutorWorkbook.write(block, excel: false)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let expected = "\u{feff}\"\",\"a,b\",\"x\"\"y\",\"一\r\n二\",\"e\u{301}\"\r\n" +
            "\"' \t=1+2\",\"'+cmd\",\"'-cmd\",\"'@cmd\",\"-2.5\",\"+7\",\"001\",\"" +
            String(repeating: "繁💡\"\"", count: 12_000) + "\""
        XCTAssertEqual(try Data(contentsOf: file), Data(expected.utf8))
        // Failed publication must neither overwrite the old bytes nor strand a staging file.
        XCTAssertThrowsError(try TutorWorkbook.writeCSV([["replacement"]], to: file))
        XCTAssertEqual(try Data(contentsOf: file), Data(expected.utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path),
                       [file.lastPathComponent])
    }

    func testWorkbookEscapesUntrustedCells() throws {
        let sheet = BoardBlock(kind: .sheet, title: "../../book", rows: [["=1+2", "a&b", "001", "7"]])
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
        defer {
            try? FileManager.default.removeItem(at: TutorThread.location(boardID))
            try? FileManager.default.removeItem(at: TutorThread.location(boardID).appendingPathExtension("turns"))
        }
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

extension AssistantTests {
    func testProviderAddressDiscoveryAndRequestPrivacy() throws {
        let key = UUID().uuidString
        for input in ["", "http://provider.invalid/api", "https://a:b@provider.invalid",
                      "https://provider.invalid/?secret=test", "https://provider.invalid/#fragment",
                      "https://provider.invalid/../private", "https://a.invalid/%2e%2e/other", "https://bad host"] {
            XCTAssertThrowsError(try TutorProvider.endpoint(input))
        }
        XCTAssertThrowsError(try TutorProvider.credential("a\r\nb"))
        XCTAssertThrowsError(try TutorProvider.credential("  "))
        let base = try TutorProvider.endpoint("https://provider.invalid/tenant/v2/chat/completions/")
        XCTAssertEqual(base.absoluteString, "https://provider.invalid/tenant/v2")
        let list = try TutorProvider.request(base: base, key: key, body: nil)
        XCTAssertEqual(list.url?.absoluteString, "https://provider.invalid/tenant/v2/models")
        XCTAssertEqual(list.httpMethod, "GET")
        XCTAssertFalse(list.httpShouldHandleCookies)
        XCTAssertNil(list.httpBody)
        XCTAssertNil(list.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(list.value(forHTTPHeaderField: "X-Write-Subject"))
        XCTAssertNil(list.value(forHTTPHeaderField: "Origin"))
        XCTAssertEqual(list.value(forHTTPHeaderField: "Authorization"), "Bearer " + key)
        let data = Data(#"{"data":[{"id":"z"},{"id":"a"},{"id":"a"},{"id":" "},{"name":"x"}]}"#.utf8)
        XCTAssertEqual(try TutorProvider.models(data), ["a", "z"])
        XCTAssertThrowsError(try TutorProvider.models(Data(#"{"data":[]}"#.utf8)))
    }

    func testProviderRoutingSeparatesModelsAndDoesNotLeakHistory() throws {
        let key = UUID().uuidString
        let profile = try TutorProfile(endpoint: "https://provider.invalid", key: key,
                                       assistant: "my-assistant", naming: "my-namer")
        var thread = TutorThread()
        thread.turns = [TutorTurn(question: "legacy", answer: "private", sources: [], output: nil),
                        TutorTurn(question: "changed", answer: "old account", sources: [], output: nil, providerID: "before")]
        XCTAssertTrue(thread.history(for: profile.id.uuidString).isEmpty)
        thread.turns.append(TutorTurn(question: "new question", answer: "answer", sources: [], output: nil, providerID: profile.id.uuidString))
        let body: TutorJSON = ["history": thread.history(for: profile.id.uuidString), "question": "explain",
                                "threadId": "local thread", "pages": ["data:image/jpeg;base64,AAAA"],
                                "board": ["items": [["ref": 1, "name": "mock file"]]]]
        for naming in [true, false] {
            let payload = try TutorProvider.payload(profile, naming: naming, body: body)
            XCTAssertEqual(payload["model"] as? String, naming ? "my-namer" : "my-assistant")
            let request = try TutorProvider.request(base: profile.base, key: key, body: payload)
            XCTAssertEqual(request.url?.absoluteString, "https://provider.invalid/v1/chat/completions")
            let text = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
            for secret in ["local thread", "legacy", "old account", key] { XCTAssertFalse(text.contains(secret)) }
            XCTAssertEqual(text.contains("new question"), !naming)
            XCTAssertEqual(text.contains("mock file"), !naming)
        }
        XCTAssertThrowsError(try TutorProvider.title("a\nb"))
        XCTAssertEqual(try TutorProvider.title("“新画板”"), "新画板")
    }

    func testUntrustedModelCannotAutoInsertOrRequestDisabledSources() throws {
        func parse(_ content: String, enabled: Bool) throws -> TutorStream {
            let bytes = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": content]]]])
            return try TutorProvider.parse(bytes, naming: false, catalogEnabled: enabled)
        }
        let inspect = #"{"kind":"inspect","ref":1,"page":1}"#
        XCTAssertThrowsError(try parse(inspect, enabled: false))
        XCTAssertEqual(try parse(inspect, enabled: true).proposal?["kind"] as? String, "inspect")
        let suggestion = try parse(#"{"kind":"text","text":"draft","place":true}"#, enabled: false)
        XCTAssertEqual(suggestion.proposal?["place"] as? Bool, false)
        XCTAssertEqual(try parse("普通回答", enabled: false).answer, "普通回答")
    }

    func testVaultKeysSeparateGuestAndAccounts() {
        let one = TutorVault.scope(subject: "alpha", personal: true)
        let guest = TutorVault.scope(subject: "", personal: false)
        XCTAssertNotEqual(one, guest)
        XCTAssertNotEqual(one, TutorVault.scope(subject: "beta", personal: true))
        XCTAssertEqual(guest, TutorVault.scope(subject: "alpha", personal: false))
        XCTAssertFalse(one.contains("alpha"))
    }
}

extension AssistantTests {
    func testDeliveryClaimsQuestionOnceRetainsRetryAndKeepsNewDraft() throws {
        let outgoing = TutorInput(text: "  题目  ", name: "one.pdf", pages: ["first", "second"])
        var delivery = TutorDelivery()
        XCTAssertFalse(delivery.begin(TutorInput(text: "  ")))
        XCTAssertTrue(delivery.begin(outgoing))
        XCTAssertEqual(delivery.pending?.question, "题目")
        XCTAssertFalse(delivery.begin(outgoing))
        delivery.fail()
        XCTAssertNil(delivery.pending)
        let retry = try XCTUnwrap(delivery.retry)
        XCTAssertEqual(retry, outgoing)
        XCTAssertTrue(delivery.begin(retry))
        XCTAssertNil(delivery.retry)
        delivery.complete(UUID())
        XCTAssertNotNil(delivery.pending)
        XCTAssertNil(delivery.cancel(hasDraft: true))
        XCTAssertEqual(delivery.retry?.pages, ["first", "second"])
        XCTAssertTrue(delivery.begin(retry))
        XCTAssertEqual(delivery.cancel(hasDraft: false), outgoing)
        XCTAssertNil(delivery.pending)
        XCTAssertTrue(delivery.begin(retry))
        delivery.complete(outgoing.id)
        XCTAssertNil(delivery.pending)
        XCTAssertNil(delivery.retry)
    }

    @MainActor
    func testDraftCacheIsWorkspaceScopedAndConsumedOnce() {
        let input = TutorInput(text: "draft", name: "document", pages: ["preview"])
        TutorDraftCache.put(input, boardID: "alpha:board")
        XCTAssertNil(TutorDraftCache.take("beta:board"))
        XCTAssertEqual(TutorDraftCache.take("alpha:board"), input)
        XCTAssertNil(TutorDraftCache.take("alpha:board"))
        TutorDraftCache.put(input, boardID: "alpha:board")
        TutorDraftCache.clear()
        XCTAssertNil(TutorDraftCache.take("alpha:board"))
    }

    func testRetrievalOmitsUnrelatedCatalogAndSecretMaterial() {
        let document = BoardBlock(kind: .pdf, title: "Private notes.pdf")
        let secret = BoardBlock(kind: .text, title: "credentials", text: "API_KEY=fixture-only")
        let video = BoardBlock(kind: .video, title: "Movie")
        let blocks = [document, secret, video]
        XCTAssertTrue(TutorWorkspace.terms("请帮我理解当前画布上的内容").isEmpty)
        XCTAssertTrue(TutorWorkspace.terms("Please explain this question").isEmpty)
        XCTAssertTrue(TutorWorkspace.eligible(blocks, question: "What is math?", selected: nil, video: nil).isEmpty)
        XCTAssertTrue(TutorWorkspace.eligible(blocks, question: "编辑 credentials", selected: secret.id, video: nil).isEmpty)
        XCTAssertEqual(TutorWorkspace.eligible(blocks, question: "Read Private notes", selected: nil, video: nil), [document])
        XCTAssertEqual(TutorWorkspace.eligible(blocks, question: "Movie", selected: nil, video: video), [video])
        XCTAssertFalse(TutorWorkspace.safe("Bearer sample-only"))
        XCTAssertFalse(TutorWorkspace.safe("api_key: placeholder"))
        XCTAssertFalse(TutorWorkspace.safe("笔记 密码：placeholder"))
        XCTAssertTrue(TutorWorkspace.safe("linear algebra"))
    }

    @MainActor
    func testWorkspaceLookupRespectsDirectoryAndArchiveBoundaries() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func book(_ title: String, archived: Bool = false, foreign: Bool = false) throws -> Notebook {
            let id = UUID()
            let directory = root.appending(path: foreign ? "other" : "mine")
            let result = Notebook(id: id, name: title, filename: id.uuidString + ".mwpk", archived: archived, directory: directory)
            try result.store.save(Board(blocks: [BoardBlock(kind: .text, title: "摘要", text: "牛顿定律 " + title)]))
            return result
        }
        let current = try book("当前")
        let reference = try book("物理复习")
        let hidden = try book("已移除", archived: true)
        let other = try book("另一账号", foreign: true)
        let results = try await TutorWorkspace.lookup("查找「牛顿定律」", books: [current, hidden, other, reference],
                                                       current: current, blocks: [], recognize: false, limit: 2)
        let broken = try book("损坏的画板")
        try Data([1]).write(to: broken.store.url)
        let supplemental = try await TutorWorkspace.lookup("查找「牛顿定律」", books: [current, broken, reference],
                                                           current: current, blocks: [], recognize: true, limit: 2)
        XCTAssertTrue(supplemental.contains { $0.bookID == reference.id })
        let first = try XCTUnwrap(results.first)
        XCTAssertEqual(first.bookID, reference.id)
        XCTAssertEqual(first.hit(in: [reference])?.book.id, reference.id)
        XCTAssertNil(first.hit(in: [other]))
        var catalog = TutorCatalog([])
        catalog.include(results)
        let payload = String(decoding: try JSONSerialization.data(withJSONObject: catalog.json), as: UTF8.self)
        XCTAssertTrue(payload.contains("牛顿定律"))
        XCTAssertFalse(payload.contains(first.bookID.uuidString))
        XCTAssertFalse(payload.contains("已移除"))
        XCTAssertFalse(payload.contains("另一账号"))
        XCTAssertThrowsError(try catalog.edit(["ref": 1, "change": ["action": "rename", "name": "x"]], current: []))
        let none = try await TutorWorkspace.lookup("请帮我理解当前画布上的内容", books: [current, reference],
                                                   current: current, blocks: [], recognize: false, limit: 2)
        XCTAssertTrue(none.isEmpty)
    }

    func testDirectTutorStreamsAndRejectsTruncatedTools() throws {
        var text = TutorCompletion()
        let line = #"data: {"choices":[{"delta":{"content":"你好"}}]}"#
        XCTAssertEqual(try text.feed(Data(line.utf8)), "你好")
        XCTAssertThrowsError(try text.finish())
        _ = try text.feed(Data("data: [DONE]".utf8))
        XCTAssertEqual(try TutorProvider.parse(text.finish(), naming: false, catalogEnabled: false).answer, "你好")
        var tool = TutorCompletion()
        for chunk in [#"{"text":"练习","#, #""place":true}"#] {
            let event: TutorJSON = ["choices": [["delta": ["tool_calls": [["index": 0, "function":
                ["name": chunk.contains("text") ? "text" : "", "arguments": chunk]]]]]]]
            var data = Data("data: ".utf8)
            data.append(try JSONSerialization.data(withJSONObject: event))
            _ = try tool.feed(data)
        }
        _ = try tool.feed(Data("data: [DONE]".utf8))
        let result = try TutorProvider.parse(tool.finish(), naming: false, catalogEnabled: false)
        XCTAssertEqual(result.proposal?["text"] as? String, "练习")
        XCTAssertEqual(result.proposal?["place"] as? Bool, false)
    }

    func testContinuationPreservesWordAndParagraphBoundaries() throws {
        let original = TutorInput(text: "q").continuing("The result is")
        for tail in [" 42.", "\n\n## Details"] {
            let bytes = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": tail]]]])
            let part = try TutorProvider.parse(bytes, naming: false, catalogEnabled: false)
            XCTAssertEqual(original.joined(part.answer), "The result is" + tail)
        }
    }

    func testInterleavedPhotoRequestsAndEmptyStreamTrailers() throws {
        var stream = TutorCompletion()
        func feed(_ delta: TutorJSON, finish: String? = nil) throws {
            var choice: TutorJSON = ["delta": delta, "index": 0]
            if let finish { choice["finish_reason"] = finish }
            var line = Data("data: ".utf8)
            line.append(try JSONSerialization.data(withJSONObject: ["choices": [choice]]))
            _ = try stream.feed(line)
        }
        try feed(["content": "我先核对图片中的条件。"])
        try feed(["tool_calls": (0..<4).map { i -> TutorJSON in
            ["index": i, "function": ["name": "inspect", "arguments": "{\"ref\":\(i + 1),"]]
        }])
        for i in (0..<4).reversed() {
            try feed(["tool_calls": [["index": i, "function": ["arguments": "\"page\":1}"]]]])
        }
        try feed([:], finish: "tool_calls")
        try feed([:])
        _ = try stream.feed(Data(#"data: {"usage":{"total_tokens":100}}"#.utf8))
        _ = try stream.feed(Data("data: [DONE]".utf8))
        let data = try stream.finish()
        let reply = try TutorProvider.parse(data, naming: false, catalogEnabled: true)
        XCTAssertEqual(reply.proposal?["ref"] as? Int, 1)
        XCTAssertEqual(reply.additionalReads.compactMap { $0["ref"] as? Int }, [2, 3, 4])
        XCTAssertThrowsError(try TutorProvider.parse(data, naming: false, catalogEnabled: false))
        let mixed = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "inspect", with: "edit")
        XCTAssertThrowsError(try TutorProvider.parse(Data(mixed.utf8), naming: false, catalogEnabled: true))
        var truncated = TutorCompletion()
        _ = try truncated.feed(Data(#"data: {"choices":[{"delta":{"content":"未完"},"finish_reason":"length"}]}"#.utf8))
        XCTAssertThrowsError(try truncated.finish())
        XCTAssertEqual(truncated.answer, "未完")
    }

    func testStreamingPreviewWaitsForBoundariesAndPreservesComposerInput() {
        let heading = "## 核对金额\n"
        let header = "|项目|金额|\n|---|---|\n"
        let row = #"|收入|$\frac{1}{2}$|"#
        XCTAssertEqual(TutorMarkdown.preview("正文[[cite:4:"), "正文")
        XCTAssertEqual(TutorMarkdown.preview(#"结果 $\frac{1"#), "结果 ")
        XCTAssertEqual(TutorMarkdown.preview("金额 $200"), "金额 $200")
        XCTAssertEqual(TutorMarkdown.preview("a\n$$x$$"), "a\n$$x$$")
        XCTAssertEqual(TutorMarkdown.parts(heading + header + "|收", streaming: true),
                       [.paragraph("## 核对金额"), .table([["项目", "金额"]])])
        let content = heading + header + row
        XCTAssertEqual(TutorMarkdown.parts(content, streaming: true), TutorMarkdown.parts(content))
        for end in content.indices {
            let preview = TutorMarkdown.preview(String(content[..<end]))
            for case let .paragraph(text) in TutorMarkdown.parts(preview, streaming: true) {
                XCTAssertFalse(text.contains("|"), "Leaked table syntax at \(preview)")
            }
        }
        let original = TutorInput(text: "帮我核对", name: "附件", pages: ["page"])
        let once = original.continuing("第一行")
        let twice = once.continuing(once.joined("\n第二行"))
        XCTAssertEqual(twice.question, original.question)
        XCTAssertEqual(twice.pages, original.pages)
        XCTAssertEqual(twice.previousAnswer, "第一行\n第二行")
        XCTAssertEqual(twice.prompt.components(separatedBy: String(localized: "接着上次未完成的回答继续")).count, 2)
    }

    func testLessonNotesIsolatedAndBounded() throws {
        var thread = TutorThread()
        for i in 0..<9 { try thread.remember("geometry lesson \(i)", provider: "a") }
        try thread.remember("never forward", provider: "b")
        let restored = try PropertyListDecoder().decode(TutorThread.self, from: PropertyListEncoder().encode(thread))
        let value = restored.study(provider: "a", question: "geometry", ink: "ink", recognized: "")
        XCTAssertFalse(value.contains("never forward"))
        XCTAssertEqual(value.components(separatedBy: "geometry lesson").count, 7)
        XCTAssertTrue(TutorThread().notes(for: "a").isEmpty)
    }

    @MainActor
    func testLessonExerciseAndEditableGeometry() throws {
        let text = """
        练习
        ```openui
        root = Col([Slider($side, 1, 12, 1, "边长"), Text("面积 = " + ($side * $side))])
        $side = 3
        ```
        """
        let block = try Tutor.lessonBlock(text)
        XCTAssertEqual(block.text, "练习")
        XCTAssertNotNil(block.exerciseCode)
        XCTAssertTrue(block.valid && !block.needsNativeArchive)
        let copy = try PropertyListDecoder().decode(BoardBlock.self, from: PropertyListEncoder().encode(block))
        XCTAssertEqual(copy.exerciseCode, block.exerciseCode)
        let diagram = try TutorDiagram.template(["layout": "geometry", "shape": "triangle", "label": "ABC"])
        let result = try diagram.elements(at: CGPoint(x: 40, y: 60))
        XCTAssertEqual(result.ink.count, 1)
        XCTAssertEqual(result.captions.first?.text, "ABC")
        let ink = PKDrawing(strokes: result.ink)
        let focus = try XCTUnwrap(TutorFocus(ink))
        XCTAssertLessThanOrEqual(max(focus.image.size.width, focus.image.size.height), 1201)
        XCTAssertTrue(TutorFocus.describe(ink, within: CGRect(x: 0, y: 0, width: 10, height: 10)).isEmpty)
        XCTAssertFalse(TutorFocus.describe(ink, within: ink.bounds).isEmpty)
        XCTAssertThrowsError(try TutorDiagram.template(["layout": "line", "values": [1.0, Double.infinity]]))
    }

}

extension AssistantTests {
    @MainActor
    func testPermissionAndProviderDispatchOnlySendTheApprovedFieldsToTheCurrentReceiver() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let permissions = TutorPermissions(defaults: defaults)
        let profile = try TutorProfile(endpoint: "https://provider.invalid", key: UUID().uuidString,
                                       assistant: "model", naming: "title")
        let receiver = profile.base.absoluteString
        let question: TutorJSON = ["question": "public-fixture-1", "language": "en"]
        let material: TutorJSON = ["question": "private-fixture-2", "pages": ["data:image/jpeg;base64,AAAA"],
            "board": ["items": [["kind": "recording", "name": "recording-fixture"]]]]
        var requests = [URLRequest]()
        let disclosure = TutorDisclosure.content(material, naming: false)
        XCTAssertEqual(disclosure, [.question, .materials, .transcript])
        _ = try TutorProvider.payload(profile, naming: false, body: question)
        XCTAssertTrue(requests.isEmpty)
        enum Change { case none, workspace, recipient, revoke }
        final class Context {
            var scope = "guest"
            var recipient: String
            init(_ value: String) { recipient = value }
        }
        func dispatch(_ body: TutorJSON, allow: Bool, change: Change = .none) async throws {
            let context = Context(receiver)
            let data = TutorDisclosure.content(body, naming: false)
            let verify = try await permissions.approve(data, scope: "guest", receiver: receiver, label: receiver,
                validate: {
                    guard context.scope == "guest", context.recipient == receiver else { throw CancellationError() }
                }, prompt: { _, _ in
                    switch change {
                    case .workspace: context.scope = "other"
                    case .recipient: context.recipient = "https://other.invalid"
                    case .revoke: permissions.revoke("guest")
                    case .none: break
                    }
                    return allow
                })
            _ = try await TutorProvider.respond(profile, naming: false, body: body, verify: verify, transport: { request in
                requests.append(request)
                return Data(#"{"choices":[{"message":{"role":"assistant","content":"ok"}}]}"#.utf8)
            }, update: { _ in })
        }
        do { try await dispatch(material, allow: false); XCTFail("Denied") } catch is TutorError {}
        for change in [Change.workspace, .recipient, .revoke] {
            do { try await dispatch(material, allow: true, change: change); XCTFail("Stale route") }
            catch is CancellationError {}
            XCTAssertFalse(permissions.permits(disclosure, scope: "guest", receiver: receiver))
        }
        XCTAssertTrue(requests.isEmpty)
        try await dispatch(question, allow: true)
        XCTAssertEqual(requests.count, 1)
        let sent = try XCTUnwrap(requests.first)
        XCTAssertEqual(sent.url?.host, "provider.invalid")
        let data = try XCTUnwrap(sent.httpBody)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? TutorJSON)
        let messages = try XCTUnwrap(payload["messages"] as? [TutorJSON])
        let user = try XCTUnwrap(messages.last)
        let content = String(decoding: try JSONSerialization.data(withJSONObject: user), as: UTF8.self)
        XCTAssertTrue(content.contains("public-fixture-1"))
        for token in ["recording-fixture", "data:image/", "private-fixture-2"] {
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(token))
        }
        permissions.revoke("guest")
        do { try await dispatch(question, allow: false); XCTFail("Revoked") } catch is TutorError {}
        XCTAssertEqual(requests.count, 1)
    }
}
