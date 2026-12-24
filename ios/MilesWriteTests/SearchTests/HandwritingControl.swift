#if DEBUG && targetEnvironment(simulator)
import os
import PencilKit
import XCTest
@testable import MilesWrite

extension SearchTests {
    func testDisablingHandwritingDuringFirstLineStopsAutomaticWorkButAllowsManualSelection() async throws {
        let defaults = UserDefaults.standard
        let saved = ["localOCR", "imageOCR", "inkEngine", "lowPower"].map { ($0, defaults.object(forKey: $0)) }
        defer { for (key, value) in saved { defaults.set(value, forKey: key) } }
        defaults.set(false, forKey: "lowPower")
        defaults.set(false, forKey: "imageOCR")
        defaults.set("pencil", forKey: "inkEngine")
        defaults.set(true, forKey: "localOCR")

        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let book = Notebook(id: UUID(), name: "Board", filename: "test.mwpk", directory: folder)
        let drawing = PKDrawing(strokes: [stroke(100, 100), stroke(100, 260)])
        try book.store.save(Board(drawing: drawing, blocks: [BoardBlock(kind: .text, text: "typedword")]))
        let worker = BoardSearchIndex()
        let starts = OSAllocatedUnfairLock(initialState: [Bool]())
        try await worker.installTestReader(in: folder.appending(path: "index")) { automatic in
            let count = starts.withLock { events in
                events.append(automatic)
                return events.count
            }
            if count == 1 { UserDefaults.standard.set(false, forKey: "localOCR") }
            return .init(choices: [automatic ? "automaticword" : "selectedword"])
        }

        // Use the same warm path that a correction starts. No timing assumptions.
        await worker.warm(book)
        XCTAssertFalse(InkOptions.enabled)
        XCTAssertEqual(starts.withLock { $0 }, [true])
        let manual = try await worker.readings(drawing, rect: drawing.strokes[0].renderBounds, book: book)
        XCTAssertEqual(manual.first, "selectedword")
        let typed = try await worker.search(book, query: "typedword", recognize: false, limit: 5, cachedOnly: true)
        XCTAssertEqual(typed.count, 1)
        await worker.warm(book)
        XCTAssertEqual(starts.withLock { $0 }, [true, false])

        defaults.set(true, forKey: "localOCR")
        let committed = try await worker.cached(book, ink: true)
        XCTAssertFalse(committed)
        await worker.warm(book)
        XCTAssertEqual(starts.withLock { $0 }, [true, false, true, true])
        let recognized = try await worker.search(book, query: "automaticword", recognize: true, limit: 5, cachedOnly: true)
        XCTAssertEqual(recognized.count, 2)
        XCTAssertEqual(try book.store.load().drawing.strokes.count, 2)
    }
}
#endif
