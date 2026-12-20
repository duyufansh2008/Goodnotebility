import PencilKit
import SQLite3
import UIKit
import XCTest
@testable import MilesWrite

final class TutorPracticeTests: XCTestCase {
    @MainActor
    func testLineCorrectionAndStaleWork() throws {
        let strokes = (0..<4).map { line -> PKStroke in
            let points = (0..<6).map { index in
                PKStrokePoint(location: CGPoint(x: 20 + index * 4, y: 30 + 44 * line), timeOffset: Double(index) / 120,
                              size: CGSize(width: 2, height: 2), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
            }
            let created = Date(timeIntervalSinceReferenceDate: 60 + Double(line))
            return PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: created))
        }
        let drawing = PKDrawing(strokes: strokes)
        let focus = try XCTUnwrap(TutorFocus(drawing))
        XCTAssertEqual(focus.rows.count, 4)
        XCTAssertNil(focus.correction(in: "[[row:0]] no error"))
        XCTAssertNil(focus.correction(in: "[[row:5]] unknown"))
        XCTAssertNil(focus.correction(in: "[[row:2]]\n[[row:3]] ambiguous"))
        XCTAssertNil(focus.correction(in: "Explanation [[row:2]]"))
        let answer = "[[row:3]]\nCheck the minus sign."
        let box = try XCTUnwrap(focus.correction(in: answer))
        XCTAssertEqual(box, strokes[2].renderBounds)
        XCTAssertEqual(TutorFocus.clean(answer), "Check the minus sign.")
        XCTAssertTrue(focus.matches(drawing, row: box))
        XCTAssertFalse(focus.matches(PKDrawing(strokes: [strokes[0], strokes[1], strokes[3]]), row: box))
    }

    @MainActor
    func testQuestionCropUsesViewportCoordinates() throws {
        let viewport = CGRect(x: 220, y: 330, width: 400, height: 300)
        let ink = CGRect(x: 300, y: 450, width: 100, height: 40)
        let crop = try XCTUnwrap(TutorFocus.region(ink, in: viewport, above: 0.5, sides: 0, below: 0))
        XCTAssertEqual(crop, CGRect(x: 300, y: 390, width: 100, height: 100))
        XCTAssertNil(TutorFocus.region(ink, in: viewport, above: 2, sides: 0, below: 0))
        XCTAssertNil(TutorFocus.region(ink, in: viewport.offsetBy(dx: 200, dy: 0), above: 0, sides: 0, below: 0))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let raw = UIGraphicsImageRenderer(size: viewport.size, format: format).image { _ in }
        let image = try XCTUnwrap(TutorFocus.cropped(raw, viewport: viewport, region: crop))
        XCTAssertEqual(image.size, CGSize(width: 200, height: 200))
    }

    func testLocalizedMistakeFieldsAndStudySchedule() {
        XCTAssertEqual(TutorMistake.field(["原题"], in: "**原题**  -2 + 3 = ?\n**错因** 忘记负号"), "-2 + 3 = ?")
        XCTAssertEqual(TutorMistake.field(["topic"], in: "Topic: Algebra"), "Algebra")
        XCTAssertEqual(TutorMistake.field(["錯因"], in: "「錯因」負號"), "負號")
        let now = Date()
        var card = TutorMistake(id: UUID(), book: UUID(), bounds: nil, prompt: "2+3=?", reason: "my error", solution: "hidden")
        card.grade(.correct, attempt: "5", now: now)
        XCTAssertEqual(card.due.timeIntervalSince(now), 86_400)
        card.grade(.correct, attempt: "5", now: now)
        XCTAssertEqual(card.due.timeIntervalSince(now), 3 * 86_400)
        card.grade(.again, attempt: "new attempt", now: now)
        XCTAssertEqual(card.due.timeIntervalSince(now), 600)
        XCTAssertEqual(card.step, 0)
        XCTAssertEqual(card.misses, 1)
        XCTAssertFalse(card.variant.contains("hidden"))
        XCTAssertFalse(card.variant.contains("my error"))
        XCTAssertFalse(card.variant.contains("new attempt"))
    }

    func testPracticeStorageScopesAndConcurrentEdits() async throws {
        let base = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let store = TutorMistakeStore(root: base)
        let original = TutorMistake(id: UUID(), book: UUID(), bounds: nil, prompt: "2+3", reason: "", solution: "5")
        try await store.change("one", previous: nil, new: original, image: Data([1, 2]))
        let other = try await store.read("two")
        XCTAssertTrue(other.isEmpty)
        let photo = try await store.picture("two", id: original.id)
        XCTAssertNil(photo)
        var revised = original
        revised.grade(.again, attempt: "4")
        try await store.change("one", previous: original, new: revised)
        do {
            try await store.change("one", previous: original, new: nil)
            XCTFail("Rejected stale revision expected")
        } catch is TutorError {}
        let deleted = try await store.change("one", previous: revised, new: nil)
        XCTAssertTrue(deleted.isEmpty)
        let removed = try await store.picture("one", id: original.id)
        XCTAssertNil(removed)
    }

    func testQuestionSignalsAndConsent() throws {
        let book = UUID()
        let prompt = "1. 计算 -2 + 4\n2. 计算 2 + 4"
        let answer = "原题：计算 -2 + 4\n知识点：负号\n错因：丢了负号\n订正：2"
        var turn = TutorTurn(question: prompt, answer: answer, sources: [], output: nil)
        let questions = QuestionIntake.events(turn, book: book)
        XCTAssertEqual(questions.count, 2)
        XCTAssertNotEqual(questions[0].card.fingerprint, questions[1].card.fingerprint)
        XCTAssertTrue(questions.allSatisfy { $0.card.state == .studying })
        turn.excludeFromPractice = true
        XCTAssertTrue(QuestionIntake.events(turn, book: book).isEmpty)
        let checked = TutorTurn(question: "我的答案是 6，帮我批改", answer: answer, sources: [], output: nil)
        XCTAssertEqual(QuestionIntake.events(checked, book: book).first?.card.state, .wrong)
        let privateTurn = TutorTurn(question: "如何联系 user@example.org？", answer: "", sources: [], output: nil)
        XCTAssertTrue(QuestionIntake.events(privateTurn, book: book).isEmpty)
        let ref = TutorReference(blockID: "file", page: 5, label: "PDF")
        let cited = TutorTurn(question: "求导数", answer: "原题：求导数", sources: [], output: nil, references: [ref])
        XCTAssertEqual(QuestionIntake.events(cited, book: book).first?.card.origin.page, 5)
        let unchanged = BoardBlock(kind: .text, text: "求导数")
        var moved = unchanged
        moved.frame.origin.x += 120
        XCTAssertFalse(QuestionIntake.changed(from: unchanged, to: moved))
        XCTAssertTrue(QuestionIntake.changed(from: nil, to: moved))
        moved.text += "？"
        XCTAssertTrue(QuestionIntake.changed(from: unchanged, to: moved))
    }

    func testQuestionReceiptsAndLearningMemory() async throws {
        let base = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let store = TutorMistakeStore(root: base)
        let scope = UUID().uuidString, book = UUID()
        let first = TutorTurn(question: "求导数 x^2", answer: "2x", sources: [], output: nil, providerID: "a")
        let follow = TutorTurn(question: "下一步呢？", answer: "代入", sources: [], output: nil, providerID: "a")
        let second = TutorTurn(question: "求导数 x^3", answer: "3x^2", sources: [], output: nil, providerID: "a")
        let pending = TutorTurn(id: first.id, question: first.question, answer: "", sources: [], output: nil)
        try await store.pending(pending, in: scope, book: book, prior: nil)
        let awaiting = try await store.read(scope)
        XCTAssertEqual(awaiting.first?.state, .unanswered)
        for _ in 0..<2 {
            try await store.pending(pending, in: scope, book: book, prior: nil)
            try await store.intake(first, in: scope, book: book, prior: nil, useMemory: true)
            try await store.intake(follow, in: scope, book: book, prior: first.id, useMemory: true)
            try await store.intake(second, in: scope, book: book, prior: nil, useMemory: true)
        }
        let cards = try await store.read(scope)
        XCTAssertEqual(cards.count, 2)
        let firstCard = try XCTUnwrap(cards.first { $0.id == first.id })
        XCTAssertEqual(firstCard.followups, ["代入"])
        let faces = try await store.previews(scope)
        XCTAssertEqual(faces.count, 2)
        XCTAssertTrue(faces.allSatisfy { $0.solution.isEmpty && $0.attempts == nil && $0.followups == nil })
        let summary = try await store.patterns(scope, provider: "a", since: nil)
        XCTAssertEqual(summary.first?.studied, 2)
        let other = try await store.patterns(scope, provider: "b", since: nil)
        XCTAssertTrue(other.isEmpty)
        var memory = TutorMemory()
        memory.learn("我希望以后先给提示")
        XCTAssertTrue(memory.guidance(summary, question: "求导数").contains("导数"))
        XCTAssertFalse(memory.guidance(summary, question: "求概率").contains("导数"))
        memory.enabled = false
        XCTAssertTrue(memory.guidance(summary, question: "求导数").isEmpty)
        try await store.change(scope, previous: firstCard, new: nil)
        try await store.importThread(TutorThread(turns: [first,follow,second]), book: book, scope: scope)
        let after = try await store.read(scope)
        XCTAssertEqual(after.map(\.id), [second.id])
        let cleared = try await store.patterns(scope, provider: "a", since: nil)
        XCTAssertTrue(cleared.isEmpty)
    }

    func testLegacyCardsAndPracticeGeometry() async throws {
        let base = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let store = TutorMistakeStore(root: base)
        let card = TutorMistake(id: UUID(), book: UUID(), bounds: nil, prompt: "求 3+2", reason: "漏项", solution: "5")
        let folder = store.folder("test")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try PropertyListEncoder().encode([card]).write(to: folder.appending(path: "Cards.plist"))
        let imported = try await store.read("test")
        XCTAssertEqual(imported, [card])
        var corrected = card
        corrected.grade(.correct, attempt: "5")
        XCTAssertTrue(QuestionFilter.past.includes(corrected, at: .now))
        XCTAssertFalse(QuestionFilter.wrong.includes(corrected, at: .now))
        var blocks = [BoardBlock]()
        QuestionLayout.place(imported, into: &blocks, drawing: PKDrawing())
        let layout = try XCTUnwrap(blocks.first)
        XCTAssertTrue(layout.valid)
        XCTAssertEqual(layout.id, card.faceID)
        let roundtrip = try BoardStore.encode(Board(blocks: blocks))
        XCTAssertFalse(roundtrip.isEmpty)
        try await store.change("test", previous: card, new: nil)
        let reopened = try await TutorMistakeStore(root: base).read("test")
        XCTAssertTrue(reopened.isEmpty)
    }
}

extension TutorPracticeTests {
    func testSameProblemReconcilesDraftPhotosAndStudentWork() async throws {
        let base = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let store = TutorMistakeStore(root: base)
        let scope = UUID().uuidString, book = UUID()
        let original = TutorMistake(id: UUID(), book: book, bounds: nil, prompt: "计算 -2 + 4？",
                                    reason: "", solution: "", outcome: .unanswered)
        try await store.change(scope, previous: nil, new: original)
        let page = QuestionPicture(data: Data([1, 2]), kind: .pdf, page: 6)
        let work = QuestionPicture(data: Data([3, 4]), kind: .capture)
        var turns = [TutorTurn]()
        for value in [5, 6] {
            let draft = TutorTurn(question: "我做的对吗？", answer: "", sources: [], output: nil)
            try await store.pending(draft, in: scope, book: book, prior: nil)
            let response = "**原题：** 计算 −2+4\n手写提取：\n-2+4\n=\(value)\n错因：丢了负号\n订正：2"
            let turn = TutorTurn(id: draft.id, question: draft.question, answer: response, sources: [], output: nil)
            turns.append(turn)
            for _ in 0..<2 {
                try await store.intake(turn, in: scope, book: book, prior: nil, useMemory: false, pictures: [page, work])
            }
        }
        let saved = try await store.read(scope)
        XCTAssertEqual(saved.map(\.id), [original.id])
        let result = try XCTUnwrap(saved.first)
        XCTAssertEqual(result.attempts?.map(\.response), ["-2+4\n=5", "-2+4\n=6"])
        XCTAssertEqual(result.reason, "丢了负号")
        XCTAssertEqual(result.state, .wrong)
        let pictures = try await store.pictures(scope, id: result.id)
        XCTAssertEqual(pictures, [page, work])
        let preview = try await store.picture(scope, id: result.id)
        XCTAssertEqual(preview, page.data)
        let faces = try await store.previews(scope)
        XCTAssertNil(faces.first?.extractedWork)
        let positive = TutorMistake(id: UUID(), book: book, bounds: nil, prompt: "计算 2+4", reason: "", solution: "6")
        try await store.change(scope, previous: nil, new: positive, photo: page)
        try await store.change(scope, previous: result, new: nil)
        try await store.importThread(TutorThread(turns: turns), book: book, scope: scope)
        let kept = try await store.read(scope)
        XCTAssertEqual(kept.map(\.id), [positive.id])
        let shared = try await store.pictures(scope, id: positive.id)
        XCTAssertEqual(shared, [page])
        let deleted = try await store.pictures(scope, id: result.id)
        XCTAssertTrue(deleted.isEmpty)
        let deletedPreview = try await store.picture(scope, id: result.id)
        XCTAssertNil(deletedPreview)
    }

    func testMultiProblemFeedbackAndTypedAnswersStaySeparate() {
        let book = UUID()
        let reply = "原题：计算 2+3\n手写提取：4\n错因：少加了 1\n订正：5\n原题：计算 8+10\n手写提取：18"
        let turn = TutorTurn(question: "我的答案对吗？", answer: reply, sources: ["PDF"], output: nil)
        let cards = QuestionIntake.events(turn, book: book).map(\.card)
        XCTAssertEqual(cards.map(\.reason), ["少加了 1", ""])
        XCTAssertEqual(cards.map(\.attempt), ["4", "18"])
        XCTAssertEqual(cards.map(\.solution), ["5", ""])
        let check = TutorTurn(question: "我的答案对吗？", answer: "原题：计算 1+3", sources: [], output: nil)
        XCTAssertEqual(QuestionIntake.events(check, book: book).first?.card.attempt, "")
        let typed = TutorTurn(question: "我的答案是 -6，帮我批改", answer: "原题：计算 1+3", sources: [], output: nil)
        XCTAssertEqual(QuestionIntake.events(typed, book: book).first?.card.attempt, "-6")
    }

    func testIndependentSolutionsWithoutStudentErrors() {
        let reply = "Original problem: 2 + 2\n**Solution:** 4\nOriginal problem: 3 + 4\nSolution:\n7"
        let turn = TutorTurn(question: "解答这两道题", answer: reply, sources: ["PDF"], output: nil)
        let cards = QuestionIntake.events(turn, book: UUID()).map(\.card)
        XCTAssertEqual(cards.map(\.solution), ["4", "7"])
        XCTAssertTrue(cards.allSatisfy { $0.reason.isEmpty && $0.attempt.isEmpty })
    }

    func testStudentWorkStopsBeforeTutorSolution() {
        for title in ["Solution:", "**Solution:**", "解析：", "答案："] {
            let result = QuestionExtraction.parse("Student work: x = 1\n" + title + "\nx = 2")
            XCTAssertEqual(result.first?.work, "x = 1")
        }
        for prompt in ["这题 x=2 对吗？", "请帮我解答这道题？"] {
            let turn = TutorTurn(question: prompt, answer: "请补充题干", sources: ["PDF"], output: nil)
            XCTAssertTrue(QuestionIntake.events(turn, book: UUID()).first?.card.needsEvidence == true)
        }
    }

    func testAmbiguousQuestionNeedsMatchingImage() async throws {
        let base = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let store = TutorMistakeStore(root: base)
        let scope = UUID().uuidString, book = UUID()
        for byte: UInt8 in [1, 2, 2] {
            let turn = TutorTurn(question: "我做的对吗？", answer: "请补充题干", sources: [], output: nil)
            try await store.intake(turn, in: scope, book: book, prior: nil, useMemory: false,
                                   pictures: [QuestionPicture(data: Data([byte]), kind: .photo)])
        }
        let cards = try await store.read(scope)
        XCTAssertEqual(cards.count, 2)
        XCTAssertTrue(cards.allSatisfy { $0.attempt.isEmpty && $0.reason.isEmpty })
    }

    @MainActor
    func testCenterFirstStrokeUsesTimeAndTransform() {
        func stroke(_ seconds: Double, _ x: CGFloat) -> PKStroke {
            let samples = [x, x + 1].map {
                PKStrokePoint(location: CGPoint(x: $0, y: 42), timeOffset: 0,
                              size: CGSize(width: 2, height: 2), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
            }
            let path = PKStrokePath(controlPoints: samples, creationDate: Date(timeIntervalSinceReferenceDate: seconds))
            return PKStroke(ink: PKInk(.pen, color: .black), path: path,
                            transform: CGAffineTransform(translationX: 10, y: 20))
        }
        XCTAssertNil(CanvasController.firstInkPoint([]))
        var erased = stroke(0, 10)
        erased.mask = UIBezierPath(rect: CGRect(x: 200, y: 200, width: 10, height: 10))
        XCTAssertEqual(CanvasController.firstInkPoint([erased, stroke(5, 100)]), CGPoint(x: 110, y: 62))
        let point = CanvasController.firstInkPoint([stroke(5, 100), stroke(1, 25)])
        XCTAssertEqual(point, CGPoint(x: 35, y: 62))
    }
}

extension TutorPracticeTests {
    func testLocalKnowledgeLinksCountEachQuestionOnce() {
        var a = TutorMistake(id: UUID(), book: UUID(), bounds: nil, prompt: "函数与导数", reason: "函数", solution: "")
        a.topic = "函数"
        var b = TutorMistake(id: UUID(), book: a.book, bounds: nil, prompt: "function", reason: "", solution: "")
        b.tag = "导数"
        let graph = QuestionLinks([a, b])
        XCTAssertEqual(graph.edges["函数"]?["导数"], 2)
        XCTAssertEqual(graph.members["函数"], [0, 1])
        XCTAssertNil(graph.edges["函数"]?["函数"])
    }
}

extension TutorPracticeTests {
    func testPracticeReadImagesOnlyCarryTheSelectedImageAndPDFReadsInOrder() {
        let items = [BoardBlock(kind: .image), BoardBlock(kind: .text), BoardBlock(kind: .pdf)]
        let reads: [TutorJSON] = [
            ["ref": 3, "image": "pdf-page", "page": 4, "text": "unneeded"],
            ["ref": 2, "image": "unselected"],
            ["ref": Int.min, "image": "invalid"],
            ["ref": 4, "image": "out-of-range"],
            ["ref": 3, "text": "text only"],
            ["ref": 1, "image": "photo", "page": 99],
            ["ref": 3, "image": "pdf-without-page"],
            ["ref": 1, "image": "photo"]
        ]
        let projected = QuestionIntake.readImages(reads, items: items)
        XCTAssertEqual(projected.map(\.url), ["pdf-page", "photo", "pdf-without-page", "photo"])
        XCTAssertEqual(projected.map(\.pdfPage), [4, nil, nil, nil])
    }

    func testQuestionTaskBadgesMatchTheVisibleFilterAtOneInstant() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let book = UUID()
        var unanswered = TutorMistake(id: UUID(), book: book, bounds: nil, prompt: "求 2+3", reason: "",
                                     solution: "5", outcome: .unanswered)
        unanswered.due = now
        var due = TutorMistake(id: UUID(), book: book, bounds: nil, prompt: "求 4−7", reason: "Sign error",
                               solution: "−3", outcome: .wrong)
        due.due = now.addingTimeInterval(-60)
        var future = TutorMistake(id: UUID(), book: book, bounds: nil, prompt: "求 3×4", reason: "",
                                  solution: "12", outcome: .correct)
        future.due = now.addingTimeInterval(60)
        future.starred = true
        var studying = TutorMistake(id: UUID(), book: book, bounds: nil, prompt: "求 10÷2", reason: "",
                                    solution: "5", outcome: .studying)
        studying.due = now.addingTimeInterval(60)
        var corrected = TutorMistake(id: UUID(), book: book, bounds: nil, prompt: "求 5+2", reason: "",
                                     solution: "7", outcome: .corrected)
        corrected.previouslyWrong = true
        corrected.due = now.addingTimeInterval(60)
        var mastered = TutorMistake(id: UUID(), book: book, bounds: nil, prompt: "求 7−6", reason: "",
                                    solution: "1", outcome: .mastered)
        mastered.due = now.addingTimeInterval(60)
        var check = TutorMistake(id: UUID(), book: book, bounds: nil, prompt: "求 9−2", reason: "",
                                 solution: "", outcome: .check)
        check.due = now
        var screened = TutorMistake(id: UUID(), book: book, bounds: nil, prompt: "x²+1", reason: "",
                                    solution: "", outcome: .check, source: QuestionSource(book: book))
        screened.due = now.addingTimeInterval(-60)
        let cards = [unanswered, screened, due, future, check, studying, corrected, mastered]
        let expected: [QuestionFilter: [UUID]] = [
            .all: [unanswered.id, due.id, future.id, check.id, studying.id, corrected.id, mastered.id],
            .wrong: [due.id], .check: [check.id], .unanswered: [unanswered.id], .learning: [studying.id],
            .corrected: [corrected.id], .correct: [future.id], .mastered: [mastered.id], .starred: [future.id],
            .due: [unanswered.id, due.id], .past: [due.id, corrected.id], .screened: [screened.id]
        ]

        let primary: [QuestionFilter] = [.all, .unanswered, .due, .screened]
        XCTAssertEqual(QuestionFilter.primaryFilters, primary)
        XCTAssertEqual(QuestionFilter.otherFilters,
                       QuestionFilter.allCases.filter { !primary.contains($0) })
        XCTAssertTrue(Set(QuestionFilter.primaryFilters).isDisjoint(with: Set(QuestionFilter.otherFilters)))
        XCTAssertEqual(QuestionFilter.otherFilters.count, 8)
        XCTAssertEqual(Set(QuestionFilter.primaryFilters + QuestionFilter.otherFilters), Set(QuestionFilter.allCases))
        let first = QuestionFilter.snapshot(cards, selected: .all, at: now)
        XCTAssertEqual(first.taskCounts, [.unanswered: 1, .due: 2, .screened: 1])
        for filter in QuestionFilter.allCases {
            let expectedIDs = try XCTUnwrap(expected[filter])
            let shown = QuestionFilter.snapshot(cards, selected: filter, at: now)
            XCTAssertEqual(shown.matches.map(\.id), expectedIDs)
            XCTAssertEqual(cards.filter { filter.includes($0, at: now) }.map(\.id), expectedIDs)
            XCTAssertEqual(shown.taskCounts, first.taskCounts)
            if let count = first.taskCounts[filter] { XCTAssertEqual(count, shown.matches.count) }
        }
        XCTAssertEqual(QuestionFilter.snapshot(cards, selected: .due, at: now).matches.map(\.id),
                       [unanswered.id, due.id]) // A card may be both unanswered and due.
        let earlier = QuestionFilter.snapshot(cards, selected: .due, at: now.addingTimeInterval(-1))
        XCTAssertEqual(earlier.matches.map(\.id), [due.id])
        XCTAssertEqual(earlier.taskCounts[.due], 1)
        XCTAssertEqual(QuestionFilter.snapshot(cards, selected: .screened, at: now).matches.map(\.id), [screened.id])
        XCTAssertEqual(QuestionFilter.snapshot([], selected: .all, at: now).taskCounts,
                       [.unanswered: 0, .due: 0, .screened: 0])
    }

    func testQuestionSaveReceiptLeavesNewerNavigationAlone() {
        let pending = QuestionSaveNavigation(revision: 1, sheetID: nil, selectedID: "A", filter: .screened, compactGrid: true)
        let unchanged = pending.afterSave(current: pending, adding: false, keepsCard: true)
        XCTAssertFalse(unchanged.closeSheet)
        XCTAssertEqual(unchanged.filter, .all)
        XCTAssertTrue(unchanged.canFocus)

        let newSearch = QuestionSaveNavigation(revision: 2, sheetID: "index", selectedID: "A", filter: .screened, compactGrid: true)
        let focusedOtherCard = QuestionSaveNavigation(revision: 1, sheetID: nil, selectedID: "B", filter: .screened, compactGrid: true)
        let newerFilter = QuestionSaveNavigation(revision: 2, sheetID: nil, selectedID: "A", filter: .due, compactGrid: true)
        let dismissedNewSearch = QuestionSaveNavigation(revision: 3, sheetID: nil, selectedID: "A", filter: .screened, compactGrid: true)
        for current in [newSearch, focusedOtherCard, newerFilter, dismissedNewSearch] {
            let result = pending.afterSave(current: current, adding: false, keepsCard: true)
            XCTAssertFalse(result.closeSheet)
            XCTAssertEqual(result.filter, current.filter)
            XCTAssertFalse(result.canFocus)
        }

        let originalEditor = QuestionSaveNavigation(revision: 3, sheetID: "edit-A", selectedID: "A", filter: .due, compactGrid: true)
        let reopenedEditor = QuestionSaveNavigation(revision: 5, sheetID: "edit-A", selectedID: "A", filter: .due, compactGrid: true)
        XCTAssertTrue(originalEditor.afterSave(current: originalEditor, adding: false, keepsCard: true).closeSheet)
        XCTAssertFalse(originalEditor.afterSave(current: reopenedEditor, adding: false, keepsCard: true).closeSheet)
    }

    func testKeepingScreenedQuestionRequiresThePreviewTheStudentChose() {
        let book = UUID()
        let source = QuestionSource(book: book, bounds: CGRect(x: 100, y: 950, width: 40, height: 25))
        let preview = TutorMistake(id: UUID(), book: book, bounds: nil, prompt: "x²+1", reason: "",
                                   solution: "", outcome: .check, source: source)
        XCTAssertTrue(QuestionFilter.canKeepScreenedQuestion(preview, current: preview))
        var changed = preview
        changed.prompt = "x²+2"
        XCTAssertFalse(QuestionFilter.canKeepScreenedQuestion(preview, current: changed))
        changed = preview
        changed.source?.bounds = CGRect(x: 100, y: 100, width: 40, height: 25)
        XCTAssertFalse(QuestionFilter.canKeepScreenedQuestion(preview, current: changed))
        changed = preview
        changed.confirmedQuestion = true
        XCTAssertFalse(QuestionFilter.canKeepScreenedQuestion(preview, current: changed))
    }

    func testScreeningSnapshotKeepsPendingOnRejectedConfirmationUntilCommit() async throws {
        let base = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let store = TutorMistakeStore(root: base)
        let scope = UUID().uuidString, book = UUID()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let source = QuestionSource(book: book, bounds: CGRect(x: 100, y: 950, width: 40, height: 25))
        var pending = TutorMistake(id: UUID(), book: book, bounds: nil, prompt: "x²+1", reason: "",
                                   solution: "", outcome: .check, source: source)
        pending.due = now
        let initial = try await store.change(scope, previous: nil, new: pending, previews: true)
        let originalDetail = try await store.detail(scope, id: pending.id)
        let original = try XCTUnwrap(originalDetail)
        let waiting = QuestionFilter.snapshot(initial, selected: .screened, at: now)
        XCTAssertEqual(waiting.matches.map(\.id), [pending.id])
        XCTAssertEqual(waiting.taskCounts[.screened], 1)

        // Represent a legitimate concurrent edit after the UI read the old card.
        var revised = original
        revised.tag = "Updated locally"
        try await store.change(scope, previous: original, new: revised)
        var staleConfirmation = original
        staleConfirmation.confirmedQuestion = true
        do {
            try await store.change(scope, previous: original, new: staleConfirmation, previews: true)
            XCTFail("The stale confirmation must not commit")
        } catch is TutorError {}
        let unchanged = try await store.previews(scope)
        let stillWaiting = QuestionFilter.snapshot(unchanged, selected: .screened, at: now)
        XCTAssertEqual(stillWaiting.matches.map(\.id), [pending.id])
        XCTAssertEqual(stillWaiting.taskCounts[.screened], 1)
        XCTAssertTrue(QuestionFilter.snapshot(unchanged, selected: .all, at: now).matches.isEmpty)

        let freshDetail = try await store.detail(scope, id: pending.id)
        let fresh = try XCTUnwrap(freshDetail)
        var kept = fresh
        kept.confirmedQuestion = true
        let committed = try await store.change(scope, previous: fresh, new: kept, previews: true)
        let accepted = QuestionFilter.snapshot(committed, selected: .all, at: now)
        XCTAssertEqual(accepted.matches.map(\.id), [pending.id])
        XCTAssertEqual(accepted.taskCounts[.screened], 0)

        let reopened = TutorMistakeStore(root: base)
        let reopenedDetail = try await reopened.detail(scope, id: pending.id)
        let reopenedCard = try XCTUnwrap(reopenedDetail)
        XCTAssertEqual(reopenedCard.confirmedQuestion, true)
        XCTAssertEqual(reopenedCard.origin, source)
        XCTAssertEqual(reopenedCard.tag, revised.tag)
        let other = try await reopened.previews("other-" + scope)
        XCTAssertTrue(other.isEmpty)
    }

    func testQuestionIntakeRequiresAnExerciseAndPreservesOldCards() {
        let book = UUID()
        let source = QuestionSource(book: book)
        for text in ["f(x)=3x²+2x+1", "下面的你猜一猜给我 function",
                     "**知识点：** 这条曲线不能用单个 $y=f(x)$ 表示", "(0.6+0.9*cos(t)-0.4*sin(t))"] {
            XCTAssertTrue(QuestionIntake.fromText(text, source: source, uncertain: true).isEmpty)
            let reply = TutorTurn(question: text, answer: "知识点：二次函数", sources: ["PDF"], output: nil)
            XCTAssertTrue(QuestionIntake.events(reply, book: book).isEmpty)
        }
        XCTAssertEqual(QuestionIntake.fromText("1. 求函数 f(x)=3x² 的导数", source: source, uncertain: true).count, 1)
        XCTAssertEqual(QuestionIntake.display("**$x^2+x^20$**"), "x²+x^20")
        var old = TutorMistake(id: UUID(), book: book, bounds: nil, prompt: "x²+1", reason: "", solution: "",
                               outcome: .check, source: source)
        XCTAssertTrue(QuestionFilter.screened.includes(old, at: .now))
        XCTAssertFalse(QuestionFilter.all.includes(old, at: .now))
        old.confirmedQuestion = true
        XCTAssertTrue(QuestionFilter.all.includes(old, at: .now))
    }
}

extension TutorPracticeTests {
    @MainActor
    func testUnratedReviewDraftReopensTypedTextAndInkPrivatelyAndOnlyOnThatCard() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TutorMistakeStore(root: root)
        let first = TutorMistake(id: UUID(), book: UUID(), bounds: nil, prompt: "3 × 5", reason: "", solution: "15")
        let second = TutorMistake(id: UUID(), book: first.book, bounds: nil, prompt: "4 × 7", reason: "", solution: "28")
        for scope in ["student", "another-student", ""] {
            try await store.change(scope, previous: nil, new: first)
        }
        try await store.change("student", previous: nil, new: second)
        let storedFirst = try await store.detail("student", id: first.id)
        let original = try XCTUnwrap(storedFirst)
        let (ticket, blank) = try await store.openReviewDraft("student", card: original)
        XCTAssertNil(blank)
        let points = (0..<4).map {
            PKStrokePoint(location: CGPoint(x: 30 + CGFloat($0) * 9, y: 66), timeOffset: Double($0) / 60,
                          size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: 1)
        }
        let stroke = PKStroke(ink: PKInk(.pen, color: .black),
                              path: PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: 300)))
        let ink = PKDrawing(strokes: [stroke]).dataRepresentation()
        let privateWork = QuestionReviewDraft(answer: "5 + 5 + 5", ink: ink)
        let oldWork = QuestionReviewDraft(answer: "first incomplete line", ink: nil)
        try await store.saveReviewDraft(privateWork, ticket: ticket, sequence: 2)
        try await store.saveReviewDraft(oldWork, ticket: ticket, sequence: 1)
        await store.closeReviewDraft(ticket)

        let reopened = TutorMistakeStore(root: root)
        let (resumed, recovered) = try await reopened.openReviewDraft("student", card: original)
        XCTAssertEqual(recovered, privateWork)
        XCTAssertEqual(try PKDrawing(data: XCTUnwrap(recovered?.ink)).strokes.count, 1)
        let otherCard = try await reopened.detail("student", id: second.id)
        let (_, other) = try await reopened.openReviewDraft("student", card: XCTUnwrap(otherCard))
        XCTAssertNil(other)
        for scope in ["another-student", ""] {
            let copy = try await reopened.detail(scope, id: first.id)
            let (_, hidden) = try await reopened.openReviewDraft(scope, card: XCTUnwrap(copy))
            XCTAssertNil(hidden)
        }
        let currentRecord = try await reopened.detail("student", id: first.id)
        XCTAssertEqual(currentRecord, original)
        let tiles = try await reopened.previews("student")
        XCTAssertTrue(tiles.allSatisfy { $0.attempt.isEmpty && $0.attempts == nil })
        XCTAssertFalse(original.variant.contains(privateWork.answer))
        XCTAssertEqual(original.reviews, 0)
        XCTAssertNil(original.attempts)
        let denied = QuestionReviewDraft(answer: "", ink: nil)
        try await reopened.saveReviewDraft(denied, ticket: resumed, sequence: 2)
        try await reopened.saveReviewDraft(privateWork, ticket: resumed, sequence: 1)
        await reopened.closeReviewDraft(resumed)
        let finalStore = TutorMistakeStore(root: root)
        let (_, cleared) = try await finalStore.openReviewDraft("student", card: original)
        XCTAssertNil(cleared, "Clearing and reopening must not revive a prior queued write")
    }

    @MainActor
    func testReviewInputDoesNotCheckpointAnActiveOrEndedButUncommittedPencilStroke() {
        let input = QuestionReviewInput()
        XCTAssertTrue(input.canCheckpoint)
        input.beganInk(strokeCount: 0)
        XCTAssertTrue(input.usingInk)
        XCTAssertFalse(input.canLeaveWithPreviousDraft)
        input.inkChanged(strokeCount: 1)
        XCTAssertFalse(input.canCheckpoint, "An early update while drawing is not a finished stroke")
        input.endedInk()
        XCTAssertFalse(input.usingInk)
        XCTAssertFalse(input.canCheckpoint, "Pen-up is not PencilKit's final drawing update")
        XCTAssertTrue(input.canLeaveWithPreviousDraft)
        input.inkChanged(strokeCount: 1)
        XCTAssertTrue(input.canCheckpoint, "A real update after pen-up allows the ordinary save")
        XCTAssertFalse(input.canLeaveWithPreviousDraft)
    }

    @MainActor
    func testReviewInputPreservesASafeExitWhenNoDrawingChangeArrivesAndIgnoresAnEarlierStroke() {
        let input = QuestionReviewInput()
        input.beganInk(strokeCount: 0)
        input.endedInk()
        XCTAssertFalse(input.canCheckpoint)
        XCTAssertTrue(input.canLeaveWithPreviousDraft, "A no-change gesture must not leave the student stuck")

        input.beganInk(strokeCount: 0)
        input.endedInk()
        input.inkChanged(strokeCount: 1)
        XCTAssertTrue(input.canCheckpoint, "A single real stroke after a no-op must be sufficient")

        input.beganInk(strokeCount: 1)
        input.inkChanged(strokeCount: 2)
        input.endedInk()
        input.beganInk(strokeCount: 2)
        input.inkChanged(strokeCount: 2)
        XCTAssertFalse(input.canCheckpoint)
        XCTAssertFalse(input.canLeaveWithPreviousDraft)
        input.endedInk()
        input.inkChanged(strokeCount: 2)
        XCTAssertFalse(input.canCheckpoint, "Updates that haven't added this stroke cannot confirm it")
        XCTAssertTrue(input.canLeaveWithPreviousDraft)
        input.inkChanged(strokeCount: 3)
        XCTAssertTrue(input.canCheckpoint)

        input.beganInk(strokeCount: 3)
        input.cancelledInk()
        input.endedInk()
        XCTAssertTrue(input.canCheckpoint, "Native cancellation must not leave a clean card unable to close")
    }

    @MainActor
    func testUnratedReviewDraftSurvivesRejectedGradeAndIsConsumedOnceEvenIfCatalogRefreshFails() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TutorMistakeStore(root: root)
        let item = TutorMistake(id: UUID(), book: UUID(), bounds: nil, prompt: "7 + 4", reason: "", solution: "11")
        let other = TutorMistake(id: UUID(), book: item.book, bounds: nil, prompt: "Find 3 squared", reason: "", solution: "9")
        let workspace = "student"
        try await store.change(workspace, previous: nil, new: item)
        try await store.change(workspace, previous: nil, new: other)
        let before = try await store.detail(workspace, id: item.id)
        let original = try XCTUnwrap(before)
        let (previousTicket, _) = try await store.openReviewDraft(workspace, card: original)
        let (ticket, _) = try await store.openReviewDraft(workspace, card: original)
        let draft = QuestionReviewDraft(answer: "seven plus four makes 11", ink: nil)
        do {
            try await store.saveReviewDraft(draft, ticket: previousTicket, sequence: 1)
            XCTFail("A replaced view's ticket must not write")
        } catch is TutorError {}
        try await store.saveReviewDraft(draft, ticket: ticket, sequence: 1)

        var rating = original
        rating.grade(.correct, attempt: draft.answer)
        var rejected = rating
        rejected.reason = String(repeating: "x", count: 801)
        do {
            try await store.change(workspace, previous: original, new: rejected, reviewDraft: ticket)
            XCTFail("A rejected write must not run the grade or consume the draft")
        } catch is TutorError {}
        let oldRecord = try await store.detail(workspace, id: original.id)
        XCTAssertEqual(oldRecord, original)
        let (retry, stored) = try await store.openReviewDraft(workspace, card: original)
        XCTAssertEqual(stored, draft)

        // Break an unrelated projection only. The actual card and the protected
        // draft remain valid, so database commit succeeds before list decoding fails.
        var handle: OpaquePointer?
        let database = store.folder(workspace).appending(path: "Questions.sqlite")
        XCTAssertEqual(sqlite3_open_v2(database.path, &handle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        let connection = try XCTUnwrap(handle)
        defer { sqlite3_close(connection) }
        XCTAssertEqual(sqlite3_exec(connection, "UPDATE faces SET payload=X'00' WHERE id='\(other.id.uuidString)'", nil, nil, nil), SQLITE_OK)
        do {
            try await store.change(workspace, previous: original, new: rating, previews: true, reviewDraft: retry)
            XCTFail("The broken list projection should report a committed rating")
        } catch let receipt as QuestionReviewRefreshFailure {
            XCTAssertEqual(receipt, .ratingRecorded)
        }
        let after = try await store.detail(workspace, id: item.id)
        let scored = try XCTUnwrap(after)
        XCTAssertEqual(scored.reviews, original.reviews + 1)
        XCTAssertEqual(scored.attempt, draft.answer)
        do {
            try await store.change(workspace, previous: original, new: rating, reviewDraft: retry)
            XCTFail("A state refresh error must not grade twice")
        } catch is TutorError {}
        do {
            try await store.saveReviewDraft(draft, ticket: retry, sequence: 2)
            XCTFail("A late write must not resurrect the submitted attempt")
        } catch is TutorError {}
        let (_, empty) = try await store.openReviewDraft(workspace, card: scored)
        XCTAssertNil(empty)
    }

    func testUnratedReviewDraftCannotReviveAcrossCardEditsOrDeletion() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TutorMistakeStore(root: root)
        let workspace = "student"
        let item = TutorMistake(id: UUID(), book: UUID(), bounds: nil, prompt: "x+2=5", reason: "", solution: "3")
        try await store.change(workspace, previous: nil, new: item)
        let start = try await store.detail(workspace, id: item.id)
        let original = try XCTUnwrap(start)
        let (ticket, _) = try await store.openReviewDraft(workspace, card: original)
        let old = QuestionReviewDraft(answer: "first pass", ink: nil)
        try await store.saveReviewDraft(old, ticket: ticket, sequence: 1)
        var corrected = original
        corrected.prompt = "x+2=7"
        try await store.change(workspace, previous: original, new: corrected)
        let changed = try await store.detail(workspace, id: item.id)
        try await store.change(workspace, previous: XCTUnwrap(changed), new: original)
        do {
            try await store.saveReviewDraft(old, ticket: ticket, sequence: 2)
            XCTFail("A pending write must not revive when the card text changes back")
        } catch is TutorError {}
        let (edited, none) = try await store.openReviewDraft(workspace, card: original)
        XCTAssertNil(none)
        try await store.saveReviewDraft(old, ticket: edited, sequence: 1)
        try await store.change(workspace, previous: original, new: nil)
        do {
            try await store.saveReviewDraft(old, ticket: edited, sequence: 2)
            XCTFail("A deleted card's draft cannot reappear")
        } catch is TutorError {}
        let excludedDraft = try await store.detail(workspace, id: item.id)
        XCTAssertNil(excludedDraft)
    }

    @MainActor
    func testReviewDraftRealSQLiteWriteFailureRetriesWithoutReplacingPreviousAndRevokedAccessCannotCommit() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TutorMistakeStore(root: root)
        let workspace = "student"
        let question = TutorMistake(id: UUID(), book: UUID(), bounds: nil, prompt: "5 × 7", reason: "", solution: "35")
        try await store.change(workspace, previous: nil, new: question)
        let active = try await store.detail(workspace, id: question.id)
        let original = try XCTUnwrap(active)
        let access = QuestionReviewAccess()
        let (ticket, _) = try await store.openReviewDraft(workspace, card: original, access: access)
        let previous = QuestionReviewDraft(answer: "five groups", ink: nil)
        let latest = QuestionReviewDraft(answer: "five groups of seven", ink: nil)
        try await store.saveReviewDraft(previous, ticket: ticket, sequence: 1)

        // An independent writer holds the synthetic database's real write lock.
        var handle: OpaquePointer?
        let file = store.folder(workspace).appending(path: "Questions.sqlite")
        let status = sqlite3_open_v2(file.path, &handle, SQLITE_OPEN_READWRITE, nil)
        XCTAssertEqual(status, SQLITE_OK)
        let connection = try XCTUnwrap(handle)
        defer { sqlite3_close(connection) }
        XCTAssertEqual(sqlite3_exec(connection, "BEGIN IMMEDIATE", nil, nil, nil), SQLITE_OK)
        do {
            try await store.saveReviewDraft(latest, ticket: ticket, sequence: 2)
            XCTFail("SQLite must reject the write rather than claim this edit was saved")
        } catch is TutorError {}
        XCTAssertEqual(sqlite3_exec(connection, "ROLLBACK", nil, nil, nil), SQLITE_OK)

        let afterFailure = TutorMistakeStore(root: root)
        let (_, preserved) = try await afterFailure.openReviewDraft(workspace, card: original)
        XCTAssertEqual(preserved, previous)
        try await store.saveReviewDraft(latest, ticket: ticket, sequence: 2)
        let (_, recovered) = try await afterFailure.openReviewDraft(workspace, card: original)
        XCTAssertEqual(recovered, latest)

        access.revoke()
        do {
            try await store.saveReviewDraft(previous, ticket: ticket, sequence: 3)
            XCTFail("A writer revoked before admission must not replace the private draft")
        } catch is TutorError {}
        var rated = original
        rated.grade(.correct, attempt: latest.answer)
        do {
            try await store.change(workspace, previous: original, new: rated, reviewDraft: ticket)
            XCTFail("A revoked review ticket cannot grade")
        } catch is TutorError {}
        let remaining = try await store.detail(workspace, id: question.id)
        XCTAssertEqual(remaining, original)
        let (_, stillLatest) = try await afterFailure.openReviewDraft(workspace, card: original)
        XCTAssertEqual(stillLatest, latest)
    }
}
