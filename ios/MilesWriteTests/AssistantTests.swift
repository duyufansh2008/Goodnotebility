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
