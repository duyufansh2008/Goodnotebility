import PencilKit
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
}
