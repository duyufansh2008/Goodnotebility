import XCTest
@testable import MilesWrite

final class TutorStudioTests: XCTestCase {
    @MainActor
    func testRecordingCueSeekUsesDisplayOrderOnTiesAndRechecksReplacements() {
        let lookup = RecordingCueLookup()
        var rows = (0..<128).map { Recording.Cue(time: Double($0 / 2), text: String($0)) }
        func compare(_ rows: [Recording.Cue], file: StaticString = #filePath, line: UInt = #line) {
            for t: Double in [.nan, -.infinity, -1, 0, 0.5, 30, 63, 62, .infinity, 1, Double(30).nextDown, Double(30).nextUp] {
                XCTAssertEqual(lookup.row(in: rows, at: t)?.id, rows.last { $0.time <= t }?.id,
                               file: file, line: line)
            }
        }
        compare(rows)
        XCTAssertEqual(lookup.row(in: rows, at: 30)?.id, rows[61].id)
        rows[61].edited = "修订"
        XCTAssertEqual(lookup.row(in: rows, at: 30)?.display, "修订")
        rows.swapAt(1, 120)
        compare(rows)
        rows[127].time = .nan
        compare(rows)
        rows.append(.init(time: 3, text: "迟追加"))
        compare(rows)
        compare(Array(rows.prefix(20)))
        compare([])
        lookup.reset()
        compare(rows)
    }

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

    @MainActor
    func testBoundedReviewSourcesAndPagePlacement() throws {
        let sheet = CGRect(x: 0, y: 1104, width: 768, height: 1086)
        let box = CGRect(x: 25, y: 1125, width: 320, height: 88)
        let notes = (0..<30).map { index in
            BoardBlock(id: "note-\(index)", kind: .text, frame: box, text: "Supply: units offered for sale")
        }
        var executable = notes[0]; executable.id = "exercise"; executable.exerciseCode = "example"
        var offPage = notes[0]; offPage.id = "other"; offPage.frame.origin.y = 20
        var attachment = notes[0]; attachment.id = "file"; attachment.kind = .pdf
        let sourceBlocks = [executable, offPage, attachment] + notes
        let options = TutorStudySource.choices(in: sourceBlocks, visible: sheet, paper: sheet)
        XCTAssertEqual(options.map(\.id), Array(notes.prefix(24)).map(\.id))
        let session = TutorStudySession(generation: 1, workspace: "fixture", book: UUID(),
            surface: .init(canvas: "canvas", pageID: UUID(), paper: sheet), sources: options)
        let selection = Array(options.prefix(3))
        XCTAssertTrue(session.valid(selection, in: notes))
        XCTAssertFalse(session.valid(Array(options.prefix(4)), in: notes))
        XCTAssertFalse(session.valid([options[0], options[0]], in: notes))
        var changed = notes; changed[0].text = "Replaced"
        XCTAssertFalse(session.valid(selection, in: changed))
        changed = notes; changed[0].frame = offPage.frame
        XCTAssertFalse(session.valid(selection, in: changed))
        let card = TutorStudyCard(options[0], number: 1)
        XCTAssertTrue(card.citation.hasPrefix("[1]"))
        XCTAssertTrue(card.question.contains("Supply"))
        XCTAssertFalse(card.question.contains("offered"))
        let placed = try TutorHandout.layout([notes[0]], near: .zero, occupied: [box], within: sheet)
        XCTAssertTrue(sheet.contains(try XCTUnwrap(placed.first).frame))
        XCTAssertThrowsError(try TutorHandout.layout([notes[0]], near: .zero, occupied: [sheet], within: sheet))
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
        let parts = try await RecordingHighlights.combined(groups[0].resolve("[2] second\n[1] first\n[1] first"))
        XCTAssertEqual(parts.map(\.time), [1.1, 51.25])
        XCTAssertEqual(RecordingHighlights.excerpt("Only one sentence."), "Only one sentence.")
    }

    func testLocalHighlightsKeepCueIdentityAndRejectCancelledWork() async throws {
        let lines: [RecordingHighlights.Line] = [.init(time: 1, text: "Short"), .init(time: 9, text: "Important conclusion.")]
        let chapter = RecordingHighlights.Chapter(lines: lines)
        let local = try await chapter.local()
        XCTAssertEqual(local.map(\.time), [9])
        XCTAssertEqual(local.map(\.text), ["Important conclusion."])

        let first = Recording.Cue(time: 3, text: "original", edited: "Edited")
        let tied = Recording.Cue(time: 3, text: "Other")
        let duplicate = Recording.Cue(time: 6, text: " edited ")
        let combined = try await RecordingHighlights.combined([duplicate, first, tied])
        XCTAssertEqual(combined, [first, tied]) // Preserve stable ordering, original UUIDs and edited text.

        let cancelled = Task { () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            do { _ = try await chapter.local(); return false }
            catch is CancellationError {} catch { return false }
            do { _ = try await RecordingHighlights.combined([first]); return false }
            catch is CancellationError { return true } catch { return false }
        }
        let rejected = await cancelled.value
        XCTAssertTrue(rejected)
    }

    func testRecordingCheckpointsAreProviderAndAccountScoped() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let cache = HighlightCache(folder: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let scope = ["account-a", "provider-a", "zh-Hans", "recording-a", "0"]
        let miss = await cache.lookup(scope, text: "chapter", reuseReply: true)
        XCTAssertNil(miss.reply)
        await cache.save("[1] answer", at: miss.key)
        let hit = await cache.lookup(scope, text: "chapter", reuseReply: true)
        let refresh = await cache.lookup(scope, text: "chapter", reuseReply: false)
        XCTAssertEqual(hit.reply, "[1] answer")
        XCTAssertEqual(hit.key, miss.key)
        XCTAssertEqual(refresh.key, hit.key)
        XCTAssertNil(refresh.reply)

        for i in scope.indices {
            var different = scope
            different[i] += "-other"
            let other = await cache.lookup(different, text: "chapter", reuseReply: true)
            XCTAssertNotEqual(other.key, hit.key)
            XCTAssertNil(other.reply)
        }
        let edited = await cache.lookup(scope, text: "edited", reuseReply: true)
        XCTAssertNotEqual(edited.key, hit.key)
        XCTAssertNil(edited.reply)
    }
}
