import XCTest
@testable import MilesWrite

final class TutorStudioTests: XCTestCase {
    @MainActor
    func testHandoutSectionsBecomeIndependentEditableObjects() throws {
        let source = """
        # Distance
        ## Example
        y=2*x
        | Time | Length |
        | --- | --- |
        | 2 | 4 |
        ## Practice
        Find y when x=5.
        """
        let items = try TutorHandout.parts(source, output: nil, diagram: nil)
        XCTAssertEqual(items.map(\.kind), [.text, .text, .sheet, .text])
        XCTAssertEqual(items[2].numberCells?[13], 4)
        let area = CGRect(x: 100, y: 50, width: 340, height: 520)
        let placed = try TutorHandout.layout(items, near: area.origin, occupied: [area])
        XCTAssertTrue(placed.allSatisfy { !$0.frame.intersects(area) })
        XCTAssertEqual(Set(placed.map(\.id)).count, placed.count)
        XCTAssertThrowsError(try TutorHandout.layout(items, near: .zero, occupied: [CGRect(origin: .zero, size: Board.size)]))
        XCTAssertThrowsError(try TutorHandout.layout([items[0], items[0]], near: .zero, occupied: []))
    }

    func testGraphPreservesFunctionAndRegeneratesGeometry() throws {
        var plot = try XCTUnwrap(TutorPlot.detect(in: "## Compare\ny=x^2\ny=x"))
        let first = try plot.geometry()
        XCTAssertTrue(first.valid)
        XCTAssertTrue(first.labels.contains { $0.text.hasPrefix("≈") })
        XCTAssertEqual(try JSONDecoder().decode(TutorDiagram.self, from: JSONEncoder().encode(first)).plot, plot)
        plot.lower = -2
        plot.upper = 3
        plot.first = "y=2*x^2"
        let changed = try plot.geometry()
        XCTAssertNotEqual(first.lines, changed.lines)
        XCTAssertTrue(try TutorPlot(first: "y=2").geometry().valid)
        XCTAssertTrue(try TutorPlot(first: "y=x^2", second: "y=2").geometry().valid)
        XCTAssertEqual(InkMath.curve("f(x)=6/3"), Array(repeating: 2.0, count: 241))
        XCTAssertTrue(InkMath.curve("y=1/0").isEmpty)
        XCTAssertThrowsError(try TutorPlot(first: "y=alert(x)").geometry())
        plot.upper = plot.lower
        XCTAssertThrowsError(try plot.geometry())
    }

    func testNumberedHighlightsAndUnicodeLimits() async throws {
        let rows: [Recording.Cue] = [
            .init(time: 1.1, text: "original", edited: "edited"),
            .init(time: 51.25, text: "second"),
            .init(time: 90, text: String(repeating: "📖", count: 6001))
        ]
        let groups = try await RecordingHighlights.chapters(rows)
        XCTAssertTrue(groups.allSatisfy { $0.prompt.utf16.count <= 6000 && !$0.prompt.contains("�") })
        XCTAssertTrue(groups[0].prompt.contains("[1] edited"))
        XCTAssertEqual(try groups[0].resolve("[2] correct cue").first?.time, 51.25)
        XCTAssertThrowsError(try groups[0].resolve("[999] out of range"))
        let parts = try RecordingHighlights.combined(groups[0].resolve("[2] second\n[1] first\n[1] first"))
        XCTAssertEqual(parts.map(\.time), [1.1, 51.25])
        XCTAssertEqual(RecordingHighlights.excerpt("Only one sentence."), "Only one sentence.")
    }

    func testRecordingCheckpointsAreProviderAndAccountScoped() async {
        let cache = HighlightCache.shared
        let a = await cache.key(["a", "local", "1"], text: "chapter")
        let b = await cache.key(["b", "local", "1"], text: "chapter")
        let c = await cache.key(["a", "other", "1"], text: "chapter")
        let d = await cache.key(["a", "local", "1"], text: "edited")
        XCTAssertEqual(Set([a, b, c, d]).count, 4)
    }
}
