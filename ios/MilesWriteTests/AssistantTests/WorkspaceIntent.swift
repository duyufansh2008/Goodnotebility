import XCTest
@testable import MilesWrite

extension AssistantTests {
    @MainActor
    func testGeneratedQuestionDisallowsOtherNotebooksEvenAfterCopyChangesAndRetry() {
        let owner = TutorSendPlan.Identity(workspace: "local", book: UUID(), thread: UUID(), board: "fixture",
                                           scope: "scope", generation: 1, revision: nil, permissionEpoch: nil,
                                           target: .managed)
        func plan(_ input: TutorInput, canvas: Bool) -> TutorSendPlan {
            .init(identity: owner, access: .init(target: owner.target), input: input, forced: false, canvas: canvas,
                  privateContext: false, pendingEdit: false, selection: nil, selectedObject: nil,
                  hasAttachment: !input.pages.isEmpty, pinned: false, textOnly: false, includeBoard: true,
                  inspect: true, includeHistory: true, includeMemory: true, permitsPublicRoute: false)
        }

        for label in ["分析眼前的课堂内容", "看看這一頁", "Walk me through this example"] {
            let input = TutorInput(text: label)
            let canvas = plan(input, canvas: true)
            XCTAssertEqual(canvas.fields, [.picture, .board, .history, .memory])
            XCTAssertEqual(plan(input.withoutWebSearch().frozenForRetry(canvas), canvas: false), canvas)
            XCTAssertTrue(plan(input, canvas: false).fields.contains(.workspace))
        }
        let document = TutorInput(text: "  ", pages: ["demo"])
        let attachment = plan(document, canvas: false)
        XCTAssertEqual(attachment.fields, [.picture, .board, .history, .memory, .attachments])
        XCTAssertEqual(plan(document.withoutWebSearch().frozenForRetry(attachment), canvas: false), attachment)
    }

    @MainActor
    func testBookMentionsStayWithinMatchingIDsAndKeepAmbiguousReferencesNarrow() {
        func book(_ name: String, waiting: Bool? = nil) -> Notebook {
            let id = UUID()
            return Notebook(id: id, name: name, filename: id.uuidString + ".mwpk", waitingForName: waiting)
        }
        let one = book("Board 1", waiting: true)
        let twelve = book("Board 12", waiting: true)
        let others = [book("画板"), book("畫板"), book("Board"), book("新建画板"), book("New board")]
        let all = others + [one, twelve]
        for query in ["我的画板", "我的畫板", "List boards", "New board"] {
            XCTAssertTrue(TutorWorkspace.bookScope(all, in: query).named.isEmpty)
        }
        let matching = TutorWorkspace.bookScope(all, in: "Review Board 12")
        XCTAssertEqual(matching.named, [twelve.id])
        XCTAssertEqual(matching.candidates.map(\.id), [twelve.id])
        let ambiguous = TutorWorkspace.bookScope([one, book("Private")], in: "Review Board 12")
        XCTAssertTrue(ambiguous.named.isEmpty)
        XCTAssertEqual(ambiguous.candidates.map(\.id), [one.id])

        var renamed = one
        renamed.name = "物理复习"
        renamed.waitingForName = false
        let sameTitle = book(renamed.name)
        let books = [renamed, sameTitle, twelve]
        XCTAssertEqual(TutorWorkspace.bookScope(books, in: "查找物理复习").named, [one.id, sameTitle.id])
        XCTAssertTrue(TutorWorkspace.bookScope(books, in: "Review Board 1").named.isEmpty)
        let pdf = book("Mechanics.pdf")
        let notes = book("Mechanics.docx")
        XCTAssertEqual(TutorWorkspace.bookScope([pdf, notes], in: "Read Mechanics.pdf").named, [pdf.id])
        XCTAssertEqual(TutorWorkspace.bookScope([pdf, notes], in: "Read Mechanics").named, [pdf.id, notes.id])
    }

    @MainActor
    func testTitleRankingUsesIndexedRoleAndLegacyRowsStillDecode() async throws {
        let book = Notebook(id: UUID(), name: "Languages", filename: "Notebook.mwpk")
        let block = BoardBlock(kind: .text, title: "Course", text: "Body")
        let rows = try BoardSearchIndex.entries(Board(blocks: [block]))
        let title = try XCTUnwrap(rows.first { $0.text == block.title })
        let content = try XCTUnwrap(rows.first { $0.text == block.text })
        XCTAssertEqual(title.isBlockTitle, true)
        XCTAssertNil(content.isBlockTitle)
        let encoded = try PropertyListEncoder().encode(title)
        let decoded = try PropertyListDecoder().decode(BoardSearchIndex.Entry.self, from: encoded)
        XCTAssertTrue(SearchHit.indexed(decoded, book: book, snippet: "Course", recognize: false).isBlockTitle)
        let legacy = BoardSearchIndex.Entry(text: "Body", label: searchText("名称"), point: .zero)
        let old = try PropertyListEncoder().encode(legacy)
        let restored = try PropertyListDecoder().decode(BoardSearchIndex.Entry.self, from: old)
        XCTAssertFalse(SearchHit.indexed(restored, book: book, snippet: "Body", recognize: false).isBlockTitle)

        // The slide deck can have exactly the text used to label block names.
        let slides = BoardBlock(kind: .presentation, title: searchText("名称"), text: "Course material")
        let hits = try await TutorWorkspace.lookup("Course", books: [book], current: book,
                                                   blocks: [block, slides], recognize: false, limit: 1)
        XCTAssertEqual(hits.map(\.blockID), [slides.id])
        XCTAssertEqual(hits.first?.text, "Course material")
    }
}
