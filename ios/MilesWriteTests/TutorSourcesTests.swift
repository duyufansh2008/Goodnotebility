import UIKit
import XCTest
@testable import MilesWrite

final class TutorSourcesTests: XCTestCase {
    func testPDFScanReusesExactTextOrReadsTheWholeOriginalPage() {
        var plan = TutorPDFScanPlan()
        let exact = "  e\u{301} 中文　Ａ\n"
        let long = String(repeating: "页", count: 683) // 2,049 UTF-8 bytes
        plan.append(11, embedded: exact)
        plan.append(12, embedded: long)
        plan.append(13, embedded: nil)
        plan.append(14, embedded: "")
        var read = [Int]()
        let text = plan.pages.map { page in
            page.embeddedText { index in
                read.append(index)
                return index == 12 ? long : "later"
            }
        }
        XCTAssertEqual(text.map { Array($0.utf8) }, [exact, long, "later", ""].map { Array($0.utf8) })
        XCTAssertEqual(read, [12, 13])
        XCTAssertEqual(plan.pages.map(\.index), [11, 12, 13, 14])
    }

    func testPDFScanBudgetFallsBackWithoutBorrowingAnotherSearch() {
        var plan = TutorPDFScanPlan()
        let block = String(repeating: "é", count: 1024)
        for index in 0..<33 { plan.append(index, embedded: block) }
        var reread = [Int]()
        for page in plan.pages {
            XCTAssertEqual(page.embeddedText { index in reread.append(index); return block }, block)
        }
        XCTAssertEqual(reread, [32])
        var other = TutorPDFScanPlan()
        other.append(0, embedded: nil)
        XCTAssertEqual(other.pages[0].embeddedText { _ in "另一份资料" }, "另一份资料")
    }

    func testExplicitPagesAndAmbiguity() {
        XCTAssertEqual(TutorSources.requestedPages("有 200 页的 PDF，请解释第五页"), [5])
        XCTAssertEqual(TutorSources.requestedPages("第 37 和 42 页"), [37, 42])
        XCTAssertEqual(TutorSources.requestedPages("第一百零三頁與第二百頁"), [103, 200])
        XCTAssertEqual(TutorSources.requestedPages("Explain pages 11 and 12; also #18"), [11, 12, 18])
        XCTAssertEqual(TutorSources.requestedPages("PDF #5"), [5])
        XCTAssertEqual(TutorSources.requestedPages("比较第5、17、83、190页"), [5, 17, 83, 190])
        XCTAssertEqual(TutorSources.requestedPages("pages 5, 17 and 83"), [5, 17, 83])
        XCTAssertEqual(TutorSources.requestedPages("p. 4 and page 4"), [4])
        XCTAssertEqual(TutorSources.requestedPages("第5至8页和第十页"), [5, 6, 7, 8, 10])
        XCTAssertEqual(TutorSources.requestedPages("slides 8–6"), [8, 7, 6])
        XCTAssertTrue(TutorSources.requestedPages("第 5 题，面积为 200 平方米").isEmpty)
        let a = BoardBlock(kind: .pdf, title: "Physics.pdf")
        let b = BoardBlock(kind: .pdf, title: "Chemistry.pdf")
        XCTAssertNil(TutorSources.target(in: [a, b], question: "PDF 第5页", selected: nil))
        XCTAssertEqual(TutorSources.target(in: [a, b], question: "PDF 第5页", selected: b.id), b)
        XCTAssertEqual(TutorSources.target(in: [a, b], question: "Physics page 5", selected: b.id), a)
    }

    @MainActor
    func testDensePagesKeepDiagramsAndFailAtomicallyOnOverflow() throws {
        let data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 120, height: 120)).pdfData { renderer in
            for _ in 1...4 { renderer.beginPage() }
        }
        let pdf = BoardBlock(kind: .pdf, title: "notes.pdf", data: data)
        var catalog = TutorCatalog([pdf], adaptive: true)
        // Keep 6,000 bytes of prose. A single 6,000-character token is
        // rejected by the privacy filter before the page budget is tested.
        let dense = (String(repeating: "graph ", count: 1000), String(repeating: "A", count: 1_500_000))
        for page in 1...3 {
            try catalog.inspect(["ref": 1, "page": page], current: [pdf], prepared: dense)
        }
        XCTAssertThrowsError(try catalog.inspect(["ref": 1, "page": 4], current: [pdf], prepared: dense))
        XCTAssertEqual(catalog.reads.count, 3)
        XCTAssertEqual(catalog.reads.compactMap { $0["image"] as? String }.count, 3)
        try catalog.inspect(["ref": 1, "page": 4], current: [pdf], prepared: (nil, "smaller"))
        XCTAssertEqual(catalog.references.count, 4)
    }

    @MainActor
    func testTwoHundredPagesStayLocalUntilRead() async throws {
        let rect = CGRect(x: 0, y: 0, width: 320, height: 360)
        let data = UIGraphicsPDFRenderer(bounds: rect).pdfData { context in
            for number in 1...200 {
                context.beginPage()
                let line = number == 187 ? "Photosynthesis" : "Section \(number)"
                (line as NSString).draw(at: CGPoint(x: 20, y: 20), withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
            }
        }
        let file = BoardBlock(kind: .pdf, title: "Biology.pdf", data: data)
        let image = BoardBlock(kind: .image, title: "Leaf.png")
        let voice = BoardBlock(kind: .recording, title: "Lesson")
        let privateText = BoardBlock(kind: .text, title: "Private", text: "Unrelated notes")
        let blocks = [file, image, voice, privateText]
        let entries = TutorSources.catalog(blocks, question: "Which chapter explains plant nutrition?",
                                           selected: nil, video: nil)
        XCTAssertEqual(entries.count, 4)
        var catalog = TutorCatalog(entries, adaptive: true)
        let directory = try XCTUnwrap(catalog.json["items"] as? [TutorJSON])
        let pdf = try XCTUnwrap(directory.first { $0["kind"] as? String == "pdf" })
        XCTAssertEqual(pdf["pages"] as? Int, 200)
        XCTAssertTrue(directory.contains { $0["kind"] as? String == "audio_locked" })
        XCTAssertFalse(catalog.json.description.contains("Photosynthesis"))
        XCTAssertFalse(catalog.json.description.contains("Unrelated"))
        XCTAssertFalse(catalog.json.description.contains(file.id))
        let ref = try XCTUnwrap(pdf["ref"] as? Int)
        let search: TutorJSON = ["ref": ref, "query": "photosynthesis"]
        try await catalog.searchRequested(search, current: blocks)
        XCTAssertTrue(catalog.searchContext.contains("page=187"))
        XCTAssertFalse(catalog.searchContext.contains("Section 1"))
        XCTAssertTrue(catalog.reads.isEmpty)
        try await catalog.searchRequested(search, current: blocks)
        XCTAssertFalse(catalog.canSearch)
        try await catalog.inspectRequested(["ref": ref, "page": 187], current: blocks, allowedVideo: nil)
        XCTAssertTrue((catalog.reads.first?["text"] as? String)?.contains("Photosynthesis") == true)
        XCTAssertEqual(catalog.references.first?.page, 186)
        try await catalog.prefetch(question: "PDF 第五页", current: blocks)
        XCTAssertEqual(catalog.reads.count, 2)
        XCTAssertEqual(catalog.references.last?.page, 4)
        try await catalog.readPages(["ref": ref, "pages": [3, 8, 167]], current: blocks)
        XCTAssertEqual(catalog.reads.count, 5)
        XCTAssertEqual(catalog.references.map { $0.page }, [186, 4, 2, 7, 166])
        XCTAssertEqual(catalog.citedAnswer("A[[cite:\(ref):5]]B[[cite:\(ref):167]]C[[cite:\(ref):200]]"),
                       "A〔2〕B〔5〕C")
        XCTAssertThrowsError(try catalog.check(current: [image, voice]))
    }

    @MainActor
    func testReadBudgetPrecedenceAndUnavailablePage() async throws {
        let file = BoardBlock(kind: .presentation, title: "Lesson.pptx", text: "a\u{c}b\u{c}c")
        var catalog = TutorCatalog([file])
        catalog.limit = 1
        try await catalog.prefetch(question: "跳过第2页", current: [file])
        XCTAssertTrue(catalog.reads.isEmpty)
        do {
            try await catalog.prefetch(question: "第4页", current: [file])
            XCTFail("An invalid page must not be silently replaced by the first page")
        } catch { XCTAssertTrue(error is TutorError) }
        try await catalog.prefetch(question: "第2和3页", current: [file])
        catalog.include([TutorExcerpt(bookID: UUID(), blockID: nil, page: nil, point: .zero, label: "Other", text: "another result")])
        XCTAssertEqual(catalog.reads.count, 1)
        XCTAssertEqual(catalog.reads.first?["text"] as? String, "b")
        XCTAssertTrue(catalog.excerpts.isEmpty)
        XCTAssertFalse(catalog.canSearch)
    }

    @MainActor
    func testRecordingRequiresIndividualOptInAndReferencesExactTime() async throws {
        var note = Recording()
        note.transcript = [.init(time: 0, text: "opening"), .init(time: 42.75, text: "old line", edited: "Newton")]
        let file = BoardBlock(kind: .recording, title: "Physics", recording: note)
        var catalog = TutorCatalog([file])
        let read: TutorJSON = ["ref": 1, "page": 2]
        XCTAssertFalse(catalog.canSearch)
        do {
            try await catalog.inspectRequested(read, current: [file], allowedVideo: nil)
            XCTFail("Unapproved recording")
        } catch { XCTAssertTrue(error is TutorError) }
        catalog.allowedRecordings.insert(file.id)
        XCTAssertTrue(catalog.canSearch)
        try await catalog.searchRequested(["ref": 1, "query": "Newton"], current: [file])
        XCTAssertTrue(catalog.searchContext.contains("page=2"))
        try await catalog.inspectRequested(read, current: [file], allowedVideo: nil)
        let json = String(decoding: try JSONSerialization.data(withJSONObject: catalog.json), as: UTF8.self)
        XCTAssertTrue(json.contains("Newton"))
        XCTAssertFalse(json.contains("opening"))
        XCTAssertFalse(json.contains("old line"))
        XCTAssertFalse(json.contains("audio_locked"))
        XCTAssertEqual(catalog.references.last?.seconds, 42.75)
        XCTAssertThrowsError(try catalog.edit(["ref": 1, "change": ["action": "rename", "name": "Other"]], current: [file]))
        var changed = file
        changed.recording?.transcript[1].edited = "another edit"
        XCTAssertThrowsError(try catalog.check(current: [changed]))
    }
}

extension TutorSourcesTests {
    @MainActor
    func testFourPhotosKeepDistinctRefsAndProviderPayloads() async throws {
        let question = "我写的 Bank account 对吗？"
        let colors: [UIColor] = [.red, .green, .blue, .orange]
        let photos = colors.enumerated().map { index, color in
            let box = CGRect(x: 0, y: 0, width: 120, height: 80)
            let data = UIGraphicsImageRenderer(bounds: box).pngData { context in
                color.setFill()
                context.fill(box)
            }
            return BoardBlock(kind: .image, title: "照片.png", frame: box.offsetBy(dx: 0, dy: CGFloat(index * 100)), data: data)
        }
        let screen = CGRect(x: 0, y: 0, width: 120, height: 80)
        var catalog = TutorCatalog(photos, question: question, visible: screen, adaptive: true)
        XCTAssertTrue(catalog.reads.isEmpty)
        try await catalog.prefetch(question: question, current: photos)
        XCTAssertEqual(catalog.references.map(\.blockID), photos.map(\.id))
        XCTAssertEqual(Set(catalog.references.map(\.label)).count, 4)
        XCTAssertEqual(Set(catalog.reads.compactMap { $0["image"] as? String }).count, 4)
        var previous = TutorCitationHistory()
        XCTAssertEqual(try previous.merge(catalog), [1, 2, 3, 4])
        XCTAssertEqual(try previous.merge(catalog), [1, 2, 3, 4])
        XCTAssertThrowsError(try previous.validate(Array(photos.dropLast())))
        XCTAssertNoThrow(try previous.validate(photos))
        XCTAssertEqual(catalog.citedAnswer("[[cite:4:1]][[cite:1:1]]", labels: [4, 3, 2, 1]), "〔4〕〔1〕")
        XCTAssertEqual(catalog.citedAnswer("[[cite:4:1]][[cite:1:1]]"), "〔1〕〔4〕")
        let profile = try TutorProfile(endpoint: "https://provider.invalid", key: UUID().uuidString,
                                       assistant: "test", naming: "test")
        let body: TutorJSON = ["question": question, "image": "data:image/jpeg;base64,AAAA", "board": catalog.json]
        let payload = try TutorProvider.payload(profile, naming: false, body: body)
        let messages = try XCTUnwrap(payload["messages"] as? [TutorJSON])
        let content = try XCTUnwrap(messages.last?["content"] as? [TutorJSON])
        XCTAssertEqual(content.filter { $0["type"] as? String == "image_url" }.count, 5)
        var single = TutorCatalog(photos, question: "只看第二张照片", visible: screen, adaptive: true)
        try await single.prefetch(question: "只看第二张照片", current: photos)
        XCTAssertEqual(single.references.map(\.blockID), [photos[1].id])
        var byTool = TutorCatalog(photos, visible: screen, adaptive: true)
        let requests: [TutorJSON] = (1...4).map { ["kind": "inspect", "ref": $0, "page": 1] }
        let added = try await byTool.inspectBatch(requests, current: photos)
        XCTAssertTrue(added)
        XCTAssertEqual(byTool.references.count, 4)
        XCTAssertEqual(byTool.citedAnswer("[[cite:4:1]] [[cite:1:1]] [[cite:5:1]]"), "〔1〕 〔4〕 ")
        let repeated = try await byTool.inspectBatch(requests, current: photos)
        XCTAssertFalse(repeated)
        XCTAssertEqual(byTool.reads.count, 4)
        var followup = body
        followup["answerFromReads"] = true
        let final = try TutorProvider.payload(profile, naming: false, body: followup)
        XCTAssertNil(final["tools"])
        let messagesAfter = try XCTUnwrap(final["messages"] as? [TutorJSON])
        let supplied = try XCTUnwrap(messagesAfter.last?["content"] as? [TutorJSON])
        XCTAssertEqual(supplied.filter { $0["type"] as? String == "image_url" }.count, 5)
        var invalid = TutorCatalog(photos, visible: screen, adaptive: true)
        do {
            _ = try await invalid.inspectBatch(requests + [["kind": "inspect", "ref": 99, "page": 1]], current: photos)
            XCTFail("A bad source invalidates the whole batch")
        } catch { XCTAssertTrue(invalid.reads.isEmpty) }
        XCTAssertThrowsError(try byTool.check(current: Array(photos.dropFirst())))
    }
}
