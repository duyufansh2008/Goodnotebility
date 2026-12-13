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
