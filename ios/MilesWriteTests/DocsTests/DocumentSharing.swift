import PDFKit
import PencilKit
import XCTest
import UniformTypeIdentifiers
@testable import MilesWrite

extension DocsTests {
    @MainActor
    func testPagedExportWritesSamePageGeometryAndSearchableTextDirectlyToFile() throws {
        let original = CGRect(x: 0, y: 0, width: 200, height: 300)
        let source = UIGraphicsPDFRenderer(bounds: original).pdfData { target in
            target.beginPage()
            ("Searchable text" as NSString).draw(at: CGPoint(x: 10, y: 10),
                                                 withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
        }
        let pages = NotePages(sheets: [NotePages.Sheet(), NotePages.Sheet()])
        let file = BoardBlock(kind: .pdf, frame: original.offsetBy(dx: 40, dy: 50), data: source, pdfSizes: [original.size])
        let export = NoteRenderer(Board(blocks: [file], pages: pages), pages: pages)
        let direct = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: direct) }
        try export.writePDF(to: direct)
        let streamed = try XCTUnwrap(PDFDocument(url: direct))
        let buffered = try XCTUnwrap(PDFDocument(data: export.pdf()))
        XCTAssertEqual(streamed.pageCount, 2)
        XCTAssertEqual(streamed.pageCount, buffered.pageCount)
        for page in 0..<streamed.pageCount {
            XCTAssertEqual(streamed.page(at: page)?.bounds(for: .mediaBox), buffered.page(at: page)?.bounds(for: .mediaBox))
            XCTAssertEqual(streamed.page(at: page)?.string, buffered.page(at: page)?.string)
        }
        XCTAssertTrue(streamed.page(at: 0)?.string?.contains("Searchable text") == true)
    }

    @MainActor
    func testWholeNotebookPDFIncludesOnlyTheStoredInkOnItsAttachmentLeaf() throws {
        let natural = CGRect(x: 0, y: 0, width: 160, height: 200)
        let handout = UIGraphicsPDFRenderer(bounds: natural).pdfData { output in
            for text in ["LEFT", "RIGHT"] {
                output.beginPage()
                (text as NSString).draw(at: CGPoint(x: 10, y: 10),
                                        withAttributes: [.font: UIFont.systemFont(ofSize: 14)])
            }
        }
        let points = (0..<7).map { i in
            PKStrokePoint(location: CGPoint(x: 40 + 12 * i, y: 100), timeOffset: Double(i) / 60,
                          size: CGSize(width: 12, height: 12), opacity: 1, force: 1, azimuth: 0, altitude: 1)
        }
        let stroke = PKStroke(ink: PKInk(.pen, color: .red), path: PKStrokePath(controlPoints: points, creationDate: Date()))
        let leaf = CGSize(width: 240, height: 300)
        var file = BoardBlock(kind: .pdf, frame: CGRect(x: 80, y: 100, width: 492, height: 300),
                              data: handout, mode: "double", pdfSizes: [leaf, leaf])
        let pages = NotePages(sheets: [NotePages.Sheet(), NotePages.Sheet()])
        file.pageInk = [1: PKDrawing(strokes: [stroke]).dataRepresentation()]
        let export = NoteRenderer(Board(blocks: [file], pages: pages), pages: pages)
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try export.writePDF(to: url)
        let pdf = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertEqual(pdf.pageCount, 2)
        let first = try XCTUnwrap(pdf.page(at: 0))
        XCTAssertTrue(first.string?.contains("LEFT") == true)
        XCTAssertTrue(first.string?.contains("RIGHT") == true)

        // Render the actual shared bytes to a fixed RGBA buffer. Count saturated red,
        // independent of PDF metadata, glyph antialiasing, and image display scale.
        func redCounts(_ page: PDFPage) throws -> (left: Int, right: Int) {
            let w = 384, h = 543
            let cg = try XCTUnwrap(page.thumbnail(of: CGSize(width: w, height: h), for: .mediaBox).cgImage)
            var rgba = [UInt8](repeating: 0, count: w * h * 4)
            try rgba.withUnsafeMutableBytes { bytes in
                let g = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                                bytesPerRow: 4 * w, space: CGColorSpaceCreateDeviceRGB(),
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
                g.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            var left = 0, right = 0
            for p in 0..<(w * h) {
                let i = p * 4
                if rgba[i] > 180, rgba[i + 1] < 75, rgba[i + 2] < 75 {
                    if p % w < 163 { left += 1 } else { right += 1 }
                }
            }
            return (left, right)
        }

        let ink = try redCounts(first)
        XCTAssertEqual(ink.left, 0) // The facing leaf was never annotated.
        XCTAssertGreaterThan(ink.right, 10)
        let other = try redCounts(XCTUnwrap(pdf.page(at: 1)))
        XCTAssertEqual(other.left + other.right, 0) // No board-level duplicate on the next sheet.

        // A source PDF need not paint a background. The reference reader must
        // preserve white paper underneath an annotated leaf even on a dark sheet.
        let dark = NoteRenderer(Board(blocks: [file], paper: .dark, pages: pages), pages: pages)
        let reference = try XCTUnwrap(dark.referencePage(0).cgImage)
        let scale = CGFloat(reference.width) / NotePages.size.width
        func luminance(x: CGFloat, y: CGFloat) throws -> UInt8 {
            let region = CGRect(x: floor(x * scale), y: floor(y * scale), width: 1, height: 1)
            let sample = try XCTUnwrap(reference.cropping(to: region))
            var gray = [UInt8](repeating: 0, count: 1)
            try gray.withUnsafeMutableBytes { bytes in
                let ctx = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 1, height: 1,
                                                  bitsPerComponent: 8, bytesPerRow: 1, space: CGColorSpaceCreateDeviceGray(),
                                                  bitmapInfo: CGImageAlphaInfo.none.rawValue))
                ctx.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            return gray[0]
        }
        XCTAssertLessThan(try luminance(x: 30, y: 145), 100) // notebook paper
        XCTAssertGreaterThan(try luminance(x: 400, y: 145), 235) // inside marked right leaf

        file.pageInk = [1: Data([0])]
        let damaged = NoteRenderer(Board(blocks: [file], pages: pages), pages: pages)
        let badURL = url.deletingLastPathComponent().appending(path: UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: badURL) }
        XCTAssertThrowsError(try damaged.writePDF(to: badURL))
    }

    func testBusyExternalEditableBackupFeedbackRequiresACurrentLocalBackup() throws {
        let backup = URL(fileURLWithPath: "/synthetic/lesson.MWPK")
        let otherFile = URL(fileURLWithPath: "/synthetic/lesson.pdf")
        let remote = try XCTUnwrap(URL(string: "https://files.example.invalid/lesson.mwpk"))
        XCTAssertEqual(ExternalEditableBackupAdmission.evaluate(backup, ownsDestination: true, busy: true), .notifyBusy)
        XCTAssertEqual(ExternalEditableBackupAdmission.evaluate(backup, ownsDestination: false, busy: true), .ignore)
        XCTAssertEqual(ExternalEditableBackupAdmission.evaluate(backup, ownsDestination: false, busy: false), .ignore)
        XCTAssertEqual(ExternalEditableBackupAdmission.evaluate(remote, ownsDestination: true, busy: true), .ignore)
        XCTAssertEqual(ExternalEditableBackupAdmission.evaluate(otherFile, ownsDestination: true, busy: true), .ignore)
        // Only a subsequent external selection after the task ends is admitted.
        XCTAssertEqual(ExternalEditableBackupAdmission.evaluate(backup, ownsDestination: true, busy: false), .accept)
        XCTAssertEqual(ExternalEditableBackupAdmission.evaluate(otherFile, ownsDestination: true, busy: false), .accept)
    }

    func testBusyExternalBackupNoticePreservesAPriorSaveErrorWithoutRepeatingIt() {
        let firstError = "synthetic pending save error"
        let notice = "synthetic busy backup notice"
        XCTAssertEqual(ExternalEditableBackupAdmission.appendingNotice(notice, to: nil), notice)
        let combined = ExternalEditableBackupAdmission.appendingNotice(notice, to: firstError)
        XCTAssertEqual(combined, firstError + "\n\n" + notice)
        XCTAssertEqual(ExternalEditableBackupAdmission.appendingNotice(notice, to: combined), combined)
        XCTAssertEqual(ExternalEditableBackupAdmission.appendingNotice(notice, to: notice), notice)
    }

    @MainActor
    func testWholeNotebookPDFPreparationCanCancelAndRetryWithoutChangingTheSource() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        let pages = NotePages(sheets: [.init(), .init(), .init()])
        let natural = CGRect(x: 0, y: 0, width: 200, height: 280)

        func attachment(_ label: String, on index: Int) -> BoardBlock {
            let bytes = UIGraphicsPDFRenderer(bounds: natural).pdfData { output in
                output.beginPage()
                (label as NSString).draw(at: CGPoint(x: 10, y: 15), withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
            }
            return BoardBlock(kind: .pdf, frame: natural.offsetBy(dx: 120, dy: pages.frame(index).minY + 100),
                              data: bytes, pdfSizes: [natural.size])
        }

        func redStroke(y: CGFloat) -> PKStroke {
            let points = (0..<7).map { (i: Int) in
                PKStrokePoint(location: CGPoint(x: CGFloat(38 + 12 * i), y: y), timeOffset: Double(i) / 60,
                              size: CGSize(width: 12, height: 12), opacity: 1, force: 1, azimuth: 0, altitude: 1)
            }
            return PKStroke(ink: PKInk(.pen, color: .red), path: PKStrokePath(controlPoints: points, creationDate: Date()))
        }

        let first = attachment("FIRST HANDOUT", on: 0)
        var last = attachment("LAST HANDOUT", on: 2)
        last.pageInk = [0: PKDrawing(strokes: [redStroke(y: 135)]).dataRepresentation()]
        var scene = Board(blocks: [first, last], paper: .plain, pages: pages)
        let original = BoardStore(url: root.appending(path: "original.mwpk"))
        _ = try original.save(scene)
        let before = try Data(contentsOf: original.url)
        let cancelled = UUID()
        var cancelCounts = [Int]()
        do {
            _ = try await NotebookPDFExport.prepareNotebook(scene, pages: pages, job: cancelled, title: "Synthetic notes",
                                                            parent: root, check: {
                if cancelCounts.last == 1 { throw CancellationError() }
            }, completed: { cancelCounts.append($0) })
            XCTFail("A cancelled preparation must not return a PDF.")
        } catch is CancellationError {
            XCTAssertEqual(cancelCounts, [1])
        }
        XCTAssertFalse(manager.fileExists(atPath: root.appending(path: cancelled.uuidString).path))
        XCTAssertEqual(try Data(contentsOf: original.url), before)

        // Retry after a genuine drawing change, using a different job and the
        // existing PDF backend as the geometry/text/ink reference.
        scene.drawing = PKDrawing(strokes: [redStroke(y: 580)])
        var counts = [Int]()
        let output = try await NotebookPDFExport.prepareNotebook(scene, pages: pages, job: UUID(), title: "Synthetic notes",
                                                                  parent: root, check: {}, completed: { counts.append($0) })
        XCTAssertEqual(counts, [1, 2, 3])
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: output.directory.path), [output.url.lastPathComponent])
        let actual = try XCTUnwrap(PDFDocument(url: output.url))
        let previous = try XCTUnwrap(PDFDocument(data: NoteRenderer(scene, pages: pages).pdf()))
        XCTAssertEqual(actual.pageCount, 3)
        XCTAssertEqual(previous.pageCount, 3)

        func redPixels(_ page: PDFPage) throws -> (count: Int, center: CGPoint) {
            let width = 192, height = 272
            let image = try XCTUnwrap(page.thumbnail(of: CGSize(width: width, height: height), for: .mediaBox).cgImage)
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            try bytes.withUnsafeMutableBytes { buffer in
                let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: width, height: height,
                                                       bitsPerComponent: 8, bytesPerRow: width * 4,
                                                       space: CGColorSpaceCreateDeviceRGB(),
                                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                                                   CGBitmapInfo.byteOrder32Big.rawValue))
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            let offsets = stride(from: 0, to: bytes.count, by: 4).filter {
                bytes[$0] > 180 && bytes[$0 + 1] < 75 && bytes[$0 + 2] < 75
            }.map { $0 / 4 }
            guard !offsets.isEmpty else { return (0, .zero) }
            let columns = offsets.reduce(0) { $0 + $1 % width }
            let rows = offsets.reduce(0) { $0 + $1 / width }
            return (offsets.count, CGPoint(x: CGFloat(columns) / CGFloat(offsets.count),
                                           y: CGFloat(rows) / CGFloat(offsets.count)))
        }

        for index in 0..<3 {
            let current = try XCTUnwrap(actual.page(at: index))
            let baseline = try XCTUnwrap(previous.page(at: index))
            let box = current.bounds(for: .mediaBox), oldBox = baseline.bounds(for: .mediaBox)
            XCTAssertEqual(box.origin, oldBox.origin)
            XCTAssertEqual(box.width, oldBox.width, accuracy: 0.01)
            XCTAssertEqual(box.height, oldBox.height, accuracy: 0.01)
            XCTAssertEqual(current.string, baseline.string)
            let ink = try redPixels(current), referenceInk = try redPixels(baseline)
            if index == 1 { XCTAssertEqual(ink.count, 0) }
            else {
                XCTAssertGreaterThan(ink.count, 5)
                XCTAssertEqual(ink.center.x, referenceInk.center.x, accuracy: 2)
                XCTAssertEqual(ink.center.y, referenceInk.center.y, accuracy: 2)
            }
            XCTAssertEqual(Double(ink.count), Double(referenceInk.count),
                           accuracy: max(3, Double(referenceInk.count) * 0.12))
        }
        XCTAssertTrue(actual.page(at: 0)?.string?.contains("FIRST HANDOUT") == true)
        XCTAssertTrue(actual.page(at: 2)?.string?.contains("LAST HANDOUT") == true)
        XCTAssertEqual(try Data(contentsOf: original.url), before)

        // Simulate a checkpoint taken before PencilKit promoted the last
        // writing surface. Export directly without a page edit or a save.
        let interrupted = BoardStore(url: root.appending(path: "held.mwpk"))
        scene.drawing = PKDrawing(strokes: [redStroke(y: pages.frame(3).minY + 180)])
        try interrupted.save(scene)
        let files = try interrupted.journalFiles()
        let held = try interrupted.load()
        XCTAssertEqual(held.pages, pages)
        XCTAssertEqual(pages.pdfPageCount(drawing: held.drawing, blocks: held.blocks), 4)
        var progress = [Int]()
        let recovered = try await NotebookPDFExport.prepareNotebook(held, pages: pages, job: UUID(), title: "Held",
                                                                     parent: root, check: {}, completed: { progress.append($0) })
        XCTAssertEqual(progress, [1, 2, 3, 4])
        let document = try XCTUnwrap(PDFDocument(url: recovered.url))
        XCTAssertEqual(document.pageCount, 4)
        let recoveredPage = try XCTUnwrap(document.page(at: 3))
        XCTAssertGreaterThan(try redPixels(recoveredPage).count, 5)
        XCTAssertEqual(try redPixels(XCTUnwrap(document.page(at: 0))).count, 0)
        XCTAssertEqual(try interrupted.journalFiles(), files)
        XCTAssertEqual(try Data(contentsOf: original.url), before)
    }

    func testDeskShareDismissalIsSessionScopedAndOnlyRemovesItsOwnedTemporaryDirectory() throws {
        let fm = FileManager.default
        let workspace = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: workspace, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: workspace) }
        let allowed = workspace.appending(path: "outgoing", directoryHint: .isDirectory)
        let elsewhere = workspace.appending(path: "elsewhere", directoryHint: .isDirectory)
        try fm.createDirectory(at: allowed, withIntermediateDirectories: false)
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: false)
        let sample = Data("synthetic file".utf8)
        func file(in parent: URL, name: String) throws -> (URL, URL) {
            let dir = parent.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try fm.createDirectory(at: dir, withIntermediateDirectories: false)
            let url = dir.appending(path: name)
            try sample.write(to: url)
            return (dir, url)
        }

        // Completion clears the old Excel state even when its directory is
        // outside the explicit app-owned root, without deleting that folder.
        let (foreignDirectory, workbook) = try file(in: elsewhere, name: "sample.xlsx")
        let excel = DeskShareSession(url: workbook, ownedDirectory: foreignDirectory)
        var active: DeskShareSession? = excel
        XCTAssertTrue(DeskShareSession.finish(excel, active: &active, nativeCompleted: true, temporaryRoot: allowed))
        XCTAssertNil(active)
        XCTAssertEqual(try Data(contentsOf: workbook), sample)

        let (pendingDirectory, pendingURL) = try file(in: allowed, name: "pending.pdf")
        let pending = DeskShareSession(url: pendingURL, ownedDirectory: pendingDirectory)
        active = pending
        XCTAssertTrue(DeskShareSession.finish(pending, active: &active, nativeCompleted: false, temporaryRoot: allowed))
        XCTAssertNil(active)
        XCTAssertEqual(try Data(contentsOf: pendingURL), sample, "SwiftUI removal does not establish that an OS activity is done.")

        let (pdfDirectory, pdfURL) = try file(in: allowed, name: "same-title.pdf")
        let pdf = DeskShareSession(url: pdfURL, ownedDirectory: pdfDirectory)
        active = pdf
        XCTAssertFalse(DeskShareSession.finish(excel, active: &active, nativeCompleted: true, temporaryRoot: allowed))
        XCTAssertEqual(active?.id, pdf.id)
        XCTAssertEqual(try Data(contentsOf: pdfURL), sample)
        XCTAssertFalse(DeskShareSession.finish(pending, active: &active, nativeCompleted: true, temporaryRoot: allowed))
        XCTAssertFalse(fm.fileExists(atPath: pendingDirectory.path))
        XCTAssertEqual(active?.id, pdf.id)
        XCTAssertEqual(try Data(contentsOf: pdfURL), sample)
        // An old token cannot clear or unlink a newer session, even if it
        // carries the same path. Real producers reserve distinct UUID folders.
        let oldAtSamePath = DeskShareSession(url: pdfURL, ownedDirectory: pdfDirectory)
        XCTAssertFalse(DeskShareSession.finish(oldAtSamePath, active: &active, nativeCompleted: true, temporaryRoot: allowed))
        XCTAssertFalse(DeskShareSession.finish(oldAtSamePath, active: &active, nativeCompleted: false, temporaryRoot: allowed))
        XCTAssertEqual(active?.id, pdf.id)
        XCTAssertEqual(try Data(contentsOf: pdfURL), sample)
        XCTAssertTrue(DeskShareSession.finish(pdf, active: &active, nativeCompleted: true, temporaryRoot: allowed))
        XCTAssertNil(active)
        XCTAssertFalse(fm.fileExists(atPath: pdfDirectory.path))

        let (nextPDFDirectory, nextPDF) = try file(in: allowed, name: "same-title.pdf")
        let next = DeskShareSession(url: nextPDF, ownedDirectory: nextPDFDirectory)
        active = next
        XCTAssertFalse(DeskShareSession.finish(pdf, active: &active, nativeCompleted: true, temporaryRoot: allowed))
        XCTAssertEqual(active?.id, next.id)
        XCTAssertEqual(try Data(contentsOf: nextPDF), sample)
        XCTAssertTrue(DeskShareSession.finish(next, active: &active, nativeCompleted: true, temporaryRoot: allowed))
        XCTAssertFalse(fm.fileExists(atPath: nextPDFDirectory.path))

        // No matching file parent, even though both directories sit directly
        // under the allowed root. Neither unrelated sibling can be removed.
        let (backupDirectory, backup) = try file(in: allowed, name: "backup.mwpk")
        let (untouchedDirectory, untouched) = try file(in: allowed, name: "untouched.mwpk")
        let mismatched = DeskShareSession(url: backup, ownedDirectory: untouchedDirectory)
        active = mismatched
        XCTAssertTrue(DeskShareSession.finish(mismatched, active: &active, nativeCompleted: true, temporaryRoot: allowed))
        XCTAssertNil(active)
        XCTAssertEqual(try Data(contentsOf: backup), sample)
        XCTAssertEqual(try Data(contentsOf: untouched), sample)
        let ownedBackup = DeskShareSession(url: backup, ownedDirectory: backupDirectory)
        active = ownedBackup
        XCTAssertTrue(DeskShareSession.finish(ownedBackup, active: &active, nativeCompleted: true, temporaryRoot: allowed))
        XCTAssertNil(active)
        XCTAssertFalse(fm.fileExists(atPath: backupDirectory.path))
        XCTAssertEqual(try Data(contentsOf: untouched), sample)
    }
}
