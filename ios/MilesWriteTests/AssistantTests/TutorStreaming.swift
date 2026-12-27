import PencilKit
import XCTest
import UIKit
import ZIPFoundation
@testable import MilesWrite

extension AssistantTests {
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
}

extension AssistantTests {
    func testLongEventStreamAllowsFrameOverheadButCapsAnswerAndProbes() throws {
        let limit = 1_048_576
        XCTAssertEqual(TutorCompletion.wireLimit(events:false,limit:limit),limit)
        XCTAssertEqual(TutorCompletion.wireLimit(events:true,limit:65536),65536)
        let frame = Data(#"data: {"id":"provider-completion","object":"chat.completion.chunk","choices":[{"index":0,"delta":{"content":"简析"}}]}"#.utf8)
        var parser = TutorCompletion()
        for _ in 0..<10000 { _ = try parser.feed(frame,now:0) }
        let size = (frame.count+2)*10000
        XCTAssertGreaterThan(size,limit)
        XCTAssertLessThan(size,TutorCompletion.wireLimit(events:true,limit:limit))
        XCTAssertEqual(parser.answer.utf16.count,20000)
        let extra = "data: {\"choices\":[{\"delta\":{\"content\":\"" + String(repeating:"a",count:44001) + "\"}}]}"
        XCTAssertThrowsError(try parser.feed(Data(extra.utf8)))
    }
}
