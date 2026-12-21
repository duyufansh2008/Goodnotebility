import PencilKit
import XCTest
@testable import MilesWrite

private actor PDFCheckpointRecorder {
    private(set) var count = 0
    func record() { count += 1 }
}

extension SearchTests {
    func testWarmPDFTextIsBoundedExactAndLocalToOneSnapshot() {
        let first = BoardSearchIndex.IndexSnapshot(bookKey: "a", revision: "1", files: nil)
        let next = BoardSearchIndex.IndexSnapshot(bookKey: "a", revision: "2", files: nil)
        let maximum = String(repeating: "頁", count: 170) + "ab"
        first.rememberPDFText(maximum, block: 0, page: 3)
        first.rememberPDFText(maximum + "c", block: 1, page: 3)
        first.rememberPDFText("", block: 1, page: 4)
        XCTAssertEqual(first.pdfText(block: 0, page: 3), maximum)
        XCTAssertNil(first.pdfText(block: 1, page: 3))
        XCTAssertNil(first.pdfText(block: 1, page: 4))
        XCTAssertNil(next.pdfText(block: 0, page: 3))
        for page in 0..<128 { first.rememberPDFText("page", block: 2, page: page) }
        XCTAssertEqual(first.pdfText(block: 2, page: 126), "page")
        XCTAssertNil(first.pdfText(block: 2, page: 127))
    }

    @MainActor
    func testBackgroundPDFIndexYieldsWithoutChangingPageLocations() async throws {
        let rect = CGRect(x: 0, y: 0, width: 160, height: 200)
        let data = UIGraphicsPDFRenderer(bounds: rect).pdfData { pdf in
            for page in 0..<19 {
                pdf.beginPage()
                ("text \(page)" as NSString).draw(at: CGPoint(x: 10, y: 10),
                                                 withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
            }
        }
        let block = BoardBlock(kind: .pdf, title: "Fixture", frame: rect.offsetBy(dx: 40, dy: 60),
                               data: data, notes: [4: "page note"])
        let worker = BoardSearchIndex()
        let foreground = try BoardSearchIndex.entries(Board(blocks: [block]))
        let recorder = PDFCheckpointRecorder()
        let background = try await worker.backgroundPDFEntries(block, checkpoint: { @Sendable in await recorder.record() })
        XCTAssertEqual(background, foreground)
        XCTAssertEqual(background.last?.page, 18)
        let checks = await recorder.count
        XCTAssertGreaterThanOrEqual(checks, 2)
        do {
            _ = try await worker.backgroundPDFEntries(block, checkpoint: { @Sendable in throw CancellationError() })
            XCTFail("An interrupted slice must not return a partial index")
        } catch is CancellationError {}
    }

    func testRecordingIndexRetainsFractionalTimeAndTabWithoutPageNumbers() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var recording = Recording()
        recording.transcript = [.init(time: 7.75, text: "original", edited: "sample line")]
        recording.summary = [.init(time: 8.25, text: "sample point")]
        let card = BoardBlock(kind: .recording, title: "Lesson", recording: recording)
        let entries = try BoardSearchIndex.entries(Board(blocks: [card]))
        XCTAssertTrue(entries.allSatisfy { $0.localRecording == true && $0.page == nil })
        XCTAssertNil(entries.first?.recording)
        do {
            let cache = try SearchStore(folder: folder)
            try cache.commit("scope:book", revision: "1", center: .zero, keep: [], changes: ["card": entries])
        }
        let cache = try SearchStore(folder: folder)
        XCTAssertEqual(try cache.spotlightText("scope:book"), "")
        var cues: [BoardSearchIndex.Entry] = []
        try cache.candidates("scope:book", query: "sample", fuzzy: false) { rows in
            cues += rows.filter { $0.recording != nil }
            return true
        }
        XCTAssertEqual(cues.map(\.text), ["sample line", "sample point"])
        XCTAssertEqual(cues.compactMap(\.recording), [
            RecordingLocation(time: 7.75, summary: false), RecordingLocation(time: 8.25, summary: true)
        ])
        XCTAssertTrue(cues.allSatisfy { $0.page == nil && $0.block == card.id && $0.localRecording == true })
    }

    func testWarmIndexRespectsRecordingAndArchivePrivacy() async throws {
        XCTAssertTrue(BoardSearchIndex.inkTiles(PKDrawing()).isEmpty)
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var book = Notebook(id: UUID(), name: "Board", filename: "Notebook.mwpk", directory: folder)
        var audio = Recording()
        let data = Data([0, 0, 0, 24]) + Data("ftypM4A ".utf8) + Data(repeating: 0, count: 32)
        audio.clips = [.init(duration: 10, audio: data)]
        audio.transcript = [.init(time: 2.75, text: "private line")]
        audio.summary = [.init(time: 3.5, text: "private point")]
        let card = BoardBlock(kind: .recording, title: "private audio", recording: audio)
        try book.store.save(Board(blocks: [card]))
        let worker = BoardSearchIndex()
        let local = try await worker.search(book, query: "private", recognize: false, limit: 5)
        XCTAssertEqual(local.count, 3)
        XCTAssertEqual(local.compactMap { $0.recording?.time }, [2.75, 3.5])
        let filtered = try await worker.search(book, query: "private", recognize: false, limit: 5,
                                               includeRecordings: false)
        XCTAssertTrue(filtered.isEmpty)
        let cached = try await worker.search(book, query: "private", recognize: false, limit: 5, cachedOnly: true)
        XCTAssertEqual(cached.count, local.count, "The privacy assertion below must exercise a populated cache")
        book.archived = true
        // Check before prune: a cache populated while the book was visible is
        // precisely where a missing archive guard would expose private text.
        let archived = try await worker.search(book, query: "private", recognize: false, limit: 5, cachedOnly: true)
        XCTAssertTrue(archived.isEmpty)
        try await worker.prune([book], includeInk: false)
    }
}
