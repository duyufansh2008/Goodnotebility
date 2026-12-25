import os
import PDFKit
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension BoardTests {
    @MainActor
    private func lecturePDF() throws -> BoardBlock {
        let box = CGRect(x: 0, y: 0, width: 320, height: 420)
        var data = UIGraphicsPDFRenderer(bounds: box).pdfData { context in
            for label in ["LectureOne", "LectureTwo"] {
                context.beginPage()
                (label as NSString).draw(at: CGPoint(x: 25, y: 30), withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
            }
        }
        // Cross the sharing threshold without a huge image. PDF comments before
        // startxref keep all original object offsets and the final EOF intact.
        let marker = try XCTUnwrap(data.range(of: Data("startxref".utf8), options: .backwards))
        let line = "%" + String(repeating: "x", count: 126) + "\n"
        data.insert(contentsOf: String(repeating: line, count: 8192).utf8, at: marker.lowerBound)
        let document = try Documents.document(data)
        XCTAssertEqual(document.pageCount, 2)
        XCTAssertTrue(document.page(at: 1)?.string?.contains("LectureTwo") == true)
        let markup = sample().transformed(using: CGAffineTransform(translationX: -4000, y: -4000))
        return BoardBlock(kind: .pdf, frame: box, data: data, pageInk: [1: markup.dataRepresentation()],
                          pdfSizes: [box.size, box.size])
    }

    @MainActor
    func testSharedPDFCheckpointBytesAndStandaloneRecoveryAcrossNotebooks() async throws {
        let fm = FileManager.default
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root.appending(path: "source"))
        let first = library.current
        let second = try library.appendRemote(Board(), title: "Peer")
        var one = first.store, two = second.store
        let samples = SaveSamples()
        one.saveMeter = samples.meter
        two.saveMeter = samples.meter
        let pdf = try lecturePDF()
        let bytes = try XCTUnwrap(pdf.data)
        let original = Board(drawing: sample(), blocks: [pdf])
        try await samples.capture("pdf-inline") { try one.save(original, sharePDF: false) }
        let inline = samples.meter.withLock { $0 }
        XCTAssertEqual(inline.sharedPDFWrittenBytes, 0)
        XCTAssertGreaterThan(inline.writtenBytes, bytes.count)
        XCTAssertEqual(try BoardStore.readBackup(Data(contentsOf: one.url)).blocks, [pdf])

        try await samples.capture("pdf-first-share") { try one.save(original, sharePDF: true) }
        let fresh = samples.meter.withLock { $0 }
        XCTAssertEqual(fresh.sharedPDFWrittenBytes, bytes.count)
        XCTAssertEqual(fresh.sharedPDFVerifiedReuses, 0)
        XCTAssertLessThan(fresh.writtenBytes, bytes.count)
        XCTAssertEqual(try one.loadPrevious().blocks, [pdf])
        XCTAssertFalse(try one.loadPrevious().hasSharedAssets)
        for n in 1...3 {
            try await samples.capture("pdf-reuse", n) { try one.save(original, sharePDF: true) }
            XCTAssertEqual(samples.meter.withLock { $0.sharedPDFWrittenBytes }, 0)
            XCTAssertEqual(samples.meter.withLock { $0.sharedPDFVerifiedReuses }, 1)
            XCTAssertTrue(try one.loadPrevious().hasSharedAssets)
        }
        let paged = Board(blocks: [pdf], pages: NotePages())
        try await samples.capture("pdf-share-between-books") { try two.save(paged, sharePDF: true) }
        XCTAssertEqual(samples.meter.withLock { $0.sharedPDFWrittenBytes }, 0)
        XCTAssertEqual(samples.meter.withLock { $0.sharedPDFVerifiedReuses }, 1)
        let assets = try fm.contentsOfDirectory(at: one.assetFolder, includingPropertiesForKeys: nil)
        XCTAssertEqual(assets.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(assets.first)), bytes)
        for local in [one, two] {
            XCTAssertTrue(try local.load().hasSharedAssets)
            XCTAssertThrowsError(try BoardStore.readBackup(Data(contentsOf: local.url)))
        }
        try samples.report(in: self)

        // Automatic history captures the old checkpoint. Manual history and
        // the student's export must include the newer, journaled reading state.
        let before = try one.journalFiles()
        let base = try XCTUnwrap(one.load().baseline)
        try one.archiveAutosave(expected: before)
        let center = CGPoint(x: 120, y: 620)
        let tail = BoardStore.InkSuffix(sample().strokes, readingPages: [pdf.id: 1])
        _ = try one.saveInkSuffix(tail, zoom: 2, center: center, base: base, expected: before)
        try library.snapshotHistory(reason: "manual")
        let history = try library.revisions()
        let automatic = try XCTUnwrap(history.first { $0.reason == "auto" })
        let manual = try XCTUnwrap(history.first { $0.reason == "manual" })

        let exports = root.appending(path: "portable")
        try fm.createDirectory(at: exports, withIntermediateDirectories: true)
        let boardURL = try NotebookBackup.write(NotebookBackup.archive(one.load()), to: exports, title: "Board")
        let pagedURL = try NotebookBackup.write(NotebookBackup.archive(two.load()), to: exports, title: "Paged")
        try library.archive(first)
        XCTAssertEqual(try two.load().blocks, [pdf])
        try library.open(first)
        let old = try library.restore(automatic).store.load()
        XCTAssertEqual(old.blocks, [pdf])
        XCTAssertEqual(old.drawing.strokes.count, 1)

        // Simulate losing the source pool only inside this test's workspace.
        try fm.moveItem(at: one.assetFolder, to: root.appending(path: "offline"))
        XCTAssertThrowsError(try one.load())
        XCTAssertThrowsError(try library.restore(automatic))
        let restored = try NotebookBackup.read(boardURL)
        let peer = try NotebookBackup.read(pagedURL)
        XCTAssertTrue(restored.isSelfContained)
        XCTAssertTrue(peer.isSelfContained)
        XCTAssertEqual(peer.pages, paged.pages)
        XCTAssertEqual(peer.blocks, [pdf])
        try store.save(restored, sharePDF: false)
        var lastPage = pdf
        lastPage.page = 1
        for recovered in [try store.load(), try library.restore(manual).store.load()] {
            XCTAssertEqual(recovered.blocks, [lastPage])
            let annotation = try PKDrawing(data: XCTUnwrap(recovered.blocks.first?.pageInk?[1]))
            XCTAssertEqual(annotation.strokes.count, 1)
            XCTAssertTrue(pdf.frame.contains(annotation.bounds))
            XCTAssertEqual(recovered.drawing.strokes.map { $0.path.count }, [12, 12])
            XCTAssertEqual(recovered.zoom, 2)
            XCTAssertEqual(recovered.center, center)
            let document = try Documents.document(recovered.blocks.first?.data)
            XCTAssertEqual(document.pageCount, 2)
            XCTAssertTrue(document.page(at: 1)?.string?.contains("LectureTwo") == true)
        }
    }

    @MainActor
    func testFailedCheckpointAfterPDFStagingKeepsOldVersionAndVerifiesRetry() async throws {
        var target = shelfBook().store
        let original = try target.save(Board(drawing: sample()), sharePDF: false)
        let before = try target.journalFiles()
        let pdf = try lecturePDF()
        let bytes = try XCTUnwrap(pdf.data)
        let scene = Board(blocks: [pdf])
        let samples = SaveSamples()
        target.saveMeter = samples.meter
        target.beforeWrite = { _ in throw CocoaError(.fileWriteOutOfSpace) }
        try await samples.capture("pdf-checkpoint-full") {
            XCTAssertThrowsError(try target.save(scene, sharePDF: true, expected: before)) { error in
                XCTAssertEqual((error as? CocoaError)?.code, .fileWriteOutOfSpace)
            }
        }
        let failed = samples.meter.withLock { $0 }
        XCTAssertEqual(failed.sharedPDFWrittenBytes, bytes.count)
        XCTAssertEqual(failed.checkpoints, 0)
        XCTAssertEqual(failed.writtenBytes, 0)
        XCTAssertEqual(try target.journalFiles(), before)
        XCTAssertEqual(try target.load().baseline, original)
        XCTAssertEqual(try target.load().drawing.strokes.count, 1)

        target.beforeWrite = nil
        try await samples.capture("pdf-checkpoint-retry") {
            try target.save(scene, sharePDF: true, expected: before)
        }
        let retry = samples.meter.withLock { $0 }
        XCTAssertEqual(retry.sharedPDFWrittenBytes, 0)
        XCTAssertEqual(retry.sharedPDFVerifiedReuses, 1)
        XCTAssertEqual(retry.checkpoints, 1)
        XCTAssertEqual(try target.loadPrevious().baseline, original)
        XCTAssertEqual(try target.load().blocks, [pdf])

        // A same-length replacement must not count as a hit. Save an inline
        // copy without overwriting a pool entry other revisions may depend on.
        let assets = try FileManager.default.contentsOfDirectory(at: target.assetFolder, includingPropertiesForKeys: nil)
        let file = try XCTUnwrap(assets.first)
        let damaged = Data(repeating: 0, count: bytes.count)
        try damaged.write(to: file, options: .atomic)
        XCTAssertThrowsError(try target.load())
        let expected = try target.journalFiles()
        try await samples.capture("pdf-invalid-share") {
            try target.save(scene, sharePDF: true, expected: expected)
        }
        let fallback = samples.meter.withLock { $0 }
        XCTAssertEqual(fallback.sharedPDFVerifiedReuses, 0)
        XCTAssertEqual(fallback.sharedPDFWrittenBytes, 0)
        XCTAssertGreaterThan(fallback.writtenBytes, bytes.count)
        XCTAssertEqual(try Data(contentsOf: file), damaged)
        XCTAssertEqual(try BoardStore.readBackup(Data(contentsOf: target.url)).blocks, [pdf])
        try samples.report(in: self)
    }
}
