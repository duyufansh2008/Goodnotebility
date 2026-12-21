import Darwin
import ImageIO
import PDFKit
import PencilKit
import XCTest
import UniformTypeIdentifiers
import ZIPFoundation
@testable import MilesWrite

extension DocsTests {
    func testDeskFilePickerKeepsOnlyFirstCallbackFromCurrentPicker() {
        let context = NotebookBackupTicket(book: UUID(), workspace: "guest", generation: 8)
        var current = DeskFileImportSelection(context: context, canvas: "editor-1")
        let expired = DeskFileImportSelection(context: context, canvas: "editor-1")
        let file = URL(fileURLWithPath: "/tmp/lesson.pdf")
        let id = current.id
        XCTAssertFalse(current.receive(file, id: expired.id))
        XCTAssertNil(current.url)
        XCTAssertTrue(current.receive(file, id: id))
        XCTAssertFalse(current.receive(nil, id: id))
        XCTAssertEqual(current.url, file)
        XCTAssertTrue(current.ownsDestination(context, canvas: "editor-1"))
        XCTAssertFalse(current.ownsDestination(context, canvas: "reloaded-editor"))
        XCTAssertFalse(current.ownsDestination(NotebookBackupTicket(book: context.book, workspace: "other", generation: 8),
                                               canvas: "editor-1"))
        XCTAssertFalse(current.ownsDestination(NotebookBackupTicket(book: UUID(), workspace: context.workspace, generation: 8),
                                               canvas: "editor-1"))

        var cancelled = DeskFileImportSelection(context: context, canvas: "editor-1")
        let cancelledID = cancelled.id
        XCTAssertTrue(cancelled.receive(nil, id: cancelledID))
        XCTAssertFalse(cancelled.receive(file, id: cancelledID))
        XCTAssertNil(cancelled.url)
    }

    func testCoordinatedSnapshotIsIndependentAndCleanupCannotRemoveSource() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("handout.pdf")
        let original = Data(repeating: 7, count: (1 << 20) + 5)
        try original.write(to: source)
        let snapshot = try XCTUnwrap(Documents.importCopy(source, limit: original.count))
        defer { snapshot.discard() }
        XCTAssertNotEqual(snapshot.file, source)
        XCTAssertEqual(snapshot.file.lastPathComponent, source.lastPathComponent)
        let newer = Data("new revision".utf8)
        try newer.write(to: source, options: .atomic)
        XCTAssertEqual(try Data(contentsOf: snapshot.file), original)
        snapshot.discard()
        XCTAssertFalse(fm.fileExists(atPath: snapshot.file.path))
        XCTAssertEqual(try Data(contentsOf: source), newer)
        XCTAssertNil(try Documents.importCopy(source, limit: original.count, ownedTemporaryCopy: true))
    }

    func testCoordinatedSnapshotRefusesOversizeAndDirectoryWithoutChangingEither() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("exam.mwpk")
        let bytes = Data([1, 2, 3])
        try bytes.write(to: source)
        XCTAssertThrowsError(try CoordinatedImportSnapshot.make(source, limit: 2, oversized: DocumentError.large)) {
            XCTAssertEqual($0 as? DocumentError, .large)
        }
        XCTAssertThrowsError(try CoordinatedImportSnapshot.make(root, limit: 32, oversized: DocumentError.large))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), ["exam.mwpk"])
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    func testTextImportSizeErrorsPreserveGlobalLimitAndInputFiles() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }

        let prefix = Data("Text fixture\n".utf8)
        let suffix = Data([0x0A])
        func state(_ file: FileHandle) throws -> stat {
            var information = stat()
            guard fstat(file.fileDescriptor, &information) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            return information
        }
        func verifyOriginal(_ url: URL, initial: stat, count: Int, _ label: String) throws {
            // URL.resourceValues may still cache the length from before truncate.
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let current = try state(file)
            XCTAssertEqual(current.st_dev, initial.st_dev, label)
            XCTAssertEqual(current.st_ino, initial.st_ino, label)
            XCTAssertEqual(current.st_size, off_t(count), label)
            XCTAssertEqual(try file.read(upToCount: prefix.count), prefix, label)
            try file.seek(toOffset: UInt64(count - suffix.count))
            XCTAssertEqual(try file.read(upToCount: suffix.count), suffix, label)
            XCTAssertTrue((try file.read(upToCount: 1) ?? Data()).isEmpty, label)
        }

        for ext in ["TXT", "md", "Csv", "tsv"] {
            let url = root.appendingPathComponent("attachment." + ext)
            try prefix.write(to: url)
            let original = try FileHandle(forReadingFrom: url)
            defer { try? original.close() }
            let identity = try state(original)
            for (count, expected) in [(Documents.maxTextBytes + 1, DocumentError.text),
                                      (Documents.maxBytes + 1, DocumentError.large)] {
                do {
                    let writer = try FileHandle(forWritingTo: url)
                    defer { try? writer.close() }
                    try writer.truncate(atOffset: UInt64(count))
                    try writer.seek(toOffset: UInt64(count - suffix.count))
                    try writer.write(contentsOf: suffix)
                }
                try verifyOriginal(url, initial: identity, count: count, "Before import: \(ext), \(count) bytes")
                for owned in [false, true] {
                    let label = "\(ext), \(count) bytes, ownedTemporaryCopy=\(owned)"
                    do {
                        _ = try await Documents.load(url, ownedTemporaryCopy: owned)
                        XCTFail("Oversized text was accepted: \(label)")
                    } catch { XCTAssertEqual(error as? DocumentError, expected, label) }
                    try verifyOriginal(url, initial: identity, count: count, "After reject: \(label)")
                }
            }
        }
    }

    func testTextImportKeepsExactByteBoundaryAndDecoders() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let boundary = root.appendingPathComponent("lesson.txt")
        try Data(repeating: 65, count: Documents.maxTextBytes).write(to: boundary)
        let boardText = try await Documents.load(boundary)
        XCTAssertEqual(boardText.text.utf8.count, Documents.maxTextBytes)
        let note = root.appendingPathComponent("lesson.MD")
        try Data([0xff, 0xfe, 0x2d, 0x4e]).write(to: note)
        let markdown = try await Documents.load(note, ownedTemporaryCopy: true)
        XCTAssertEqual(markdown.text, "中")
        for (ext, separator) in [("CSV", ","), ("TSV", "\t")] {
            let url = root.appendingPathComponent("table." + ext)
            try Data(("A" + separator + "中").utf8).write(to: url)
            let table = try await Documents.load(url)
            XCTAssertEqual(table.rows, [["A", "中"]])
        }
    }

    @MainActor
    func testFilesPDFRoutingRetainsPagesAndRequiresAnUnambiguousType() async throws {
        let rect = CGRect(x: 0, y: 0, width: 300, height: 400)
        let bytes = UIGraphicsPDFRenderer(bounds: rect).pdfData { context in
            context.beginPage()
            context.beginPage()
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let named = root.appendingPathComponent("讲义.PDF")
        try bytes.write(to: named)
        // Both the Files picker copy and an open-in-place URL use the direct loader.
        for owned in [false, true] {
            let ordinary = try await Documents.load(named, ownedTemporaryCopy: owned)
            XCTAssertEqual(ordinary.kind, .pdf)
            XCTAssertEqual(ordinary.pdfSizes, [rect.size, rect.size])
            XCTAssertEqual(ordinary.data, bytes)
        }

        let typed = try XCTUnwrap(Documents.importedPDF(named: "讲义", ext: "", providerDeclaresPDF: true, data: bytes))
        XCTAssertEqual(typed.title, "讲义")
        XCTAssertEqual(typed.kind, .pdf)
        XCTAssertEqual(typed.data, bytes)
        XCTAssertEqual(typed.pdfSizes, [rect.size, rect.size])
        XCTAssertNil(try Documents.importedPDF(named: "讲义", ext: "", providerDeclaresPDF: false, data: bytes))
        XCTAssertNil(try Documents.importedPDF(named: "讲义.png", ext: "png", providerDeclaresPDF: true, data: bytes))
        for invalid in [Data("not a PDF".utf8), Data("%PDF-1.7\n%%EOF".utf8)] {
            XCTAssertThrowsError(try Documents.importedPDF(named: "讲义", ext: "", providerDeclaresPDF: true, data: invalid))
        }
    }

    @MainActor
    func testInvalidFileFailsWithoutSaving() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = BoardStore(url: folder.appending(path: "original.mwpk"))
        let original = BoardBlock(kind: .text, text: "unchanged")
        let points = (0...3).map { index in
            PKStrokePoint(location: CGPoint(x: 4096 + index, y: 4096), timeOffset: Double(index) / 60,
                          size: CGSize(width: 3, height: 3), opacity: 1, force: 1, azimuth: 0, altitude: 1)
        }
        let stroke = PKStroke(ink: PKInk(.pen, color: .red), path: PKStrokePath(controlPoints: points, creationDate: Date()))
        try store.save(Board(drawing: PKDrawing(strokes: [stroke]), blocks: [original]))
        let files = try store.journalFiles()
        let contents = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        let board = CanvasController(store: store)
        board.view.frame = CGRect(x: 0, y: 0, width: 740, height: 560)
        board.view.layoutIfNeeded()
        if !board.ready { board.restore() }
        XCTAssertTrue(board.ready)
        for ext in ["pdf", "xlsx", "png", "epub", "pptx", "docx", "unknown"] {
            let url = folder.appending(path: "test." + ext)
            let bytes = Data("bad".utf8)
            try bytes.write(to: url)
            do {
                let item = try await Documents.loadForPlacement(url)
                _ = board.placeStagedBlock(item.block, centerNew: true)
                XCTFail("Invalid " + ext + " file accepted")
            } catch let error as DocumentError {
                let expected: DocumentError = ext == "pdf" ? .pdf : (ext == "unknown" ? .unsupported : .invalid)
                XCTAssertEqual(error, expected, ext)
            } catch is Archive.ArchiveError {
                XCTAssertTrue(["xlsx", "epub", "pptx", "docx"].contains(ext), ext)
            }
            XCTAssertEqual(try Data(contentsOf: url), bytes)
            XCTAssertEqual(board.blocks, [original])
            XCTAssertEqual(try store.journalFiles(), files)
            XCTAssertFalse(board.undoManager?.canUndo == true)
            XCTAssertEqual(board.drawing.strokes.count, 1)
            try FileManager.default.removeItem(at: url)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), contents)
        }
        let pdf = folder.appending(path: "test.pdf")
        let bytes = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 200, height: 300))
            .pdfData { context in context.beginPage(); context.beginPage() }
        try bytes.write(to: pdf)
        let context = NotebookBackupTicket(book: UUID(), workspace: "guest", generation: 1)
        var selection = DeskFileImportSelection(context: context, canvas: "original")
        let picker = selection.id
        XCTAssertTrue(selection.receive(pdf, id: picker))
        let item = try await Documents.loadForPlacement(pdf)
        XCTAssertFalse(selection.receive(pdf, id: picker))
        XCTAssertFalse(selection.ownsDestination(context, canvas: "reopened"))
        XCTAssertTrue(selection.ownsDestination(context, canvas: "original"))
        XCTAssertEqual(Documents.pageCount(item.block), 2)
        XCTAssertTrue(board.placeStagedBlock(item.block, centerNew: true))
        XCTAssertEqual(board.blocks.map(\.id), [original.id, item.block.id])
        board.undo()
        board.save()
        let reopened = try store.load()
        XCTAssertEqual(reopened.blocks, [original])
        XCTAssertEqual(reopened.drawing.strokes.count, 1)
        XCTAssertEqual(reopened.drawing.strokes.first?.path.count, points.count)
        XCTAssertEqual(try Data(contentsOf: pdf), bytes)
    }

    func testBoardVideoUsesProtectedLocalMovieAndRejectsPlaylists() async throws {
        let bytes = Data([0,0,0,24]) + Data("ftypisom".utf8)
        let block = BoardBlock(kind: .video, title: "../external/movie", data: bytes, videoType: "video/quicktime")
        let file = try await Documents.videoFile(block)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(file.pathExtension, "mov")
        XCTAssertEqual(file.deletingLastPathComponent().standardizedFileURL.path, URL.temporaryDirectory.standardizedFileURL.path)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        var playlist = block
        playlist.data = Data("#EXTM3U\nhttps://invalid.test/movie".utf8)
        do {
            _ = try await Documents.videoFile(playlist)
            XCTFail("playlist accepted")
        } catch { XCTAssertTrue(error is DocumentError) }
    }

    @MainActor
    func testDroppedHandoutOwnsBytesAndIgnoresProviderExtension() throws {
        let source = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".mwpk")
        defer { try? FileManager.default.removeItem(at: source) }
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 60, height: 90))
            .pdfData { $0.beginPage() }
        try pdf.write(to: source, options: .withoutOverwriting)
        let received = try DroppedAttachment.receive(source, as: .pdf)
        XCTAssertThrowsError(try DroppedAttachment.receive(source, as: .image))
        try FileManager.default.removeItem(at: source)
        let block = received.block(named: "../Lesson.mwpk")
        XCTAssertEqual(block.kind, .pdf)
        XCTAssertEqual(block.title, "Lesson.pdf")
        XCTAssertEqual(block.data, pdf)
        XCTAssertEqual(block.pdfSizes?.count, 1)
    }

    @MainActor
    func testInspectedImageSourceMatchesFreshFirstFrameThumbnail() throws {
        // A 3×2 TIFF rotated by its orientation tag, and a transparent two-frame GIF.
        let fixtures = [
            "SUkqAAgAAAALAAABBAABAAAAAwAAAAEBBAABAAAAAgAAAAIBAwADAAAAkgAAAAMBAwABAAAAAQAAAAYBAwABAAAAAgAAABEBBAABAAAAmAAAABIBAwABAAAABgAAABUBAwABAAAAAwAAABYBBAABAAAAAgAAABcBBAABAAAAEgAAABwBAwABAAAAAQAAAAAAAAAIAAgACAD/AAAA/wAAAP/IAQAFCg8CAwQ=",
            "R0lGODlhAwACAIEAAP8AAAD/AAAAAAAAACH5BAkUAAIALAAAAAADAAIAAAgIAAEEEDAQQEAAIfkECRQAAgAsAAAAAAMAAgCB/wAAAP8AAAAAAAAACAgAAwgAMDBAQAA7"
        ]
        for fixture in fixtures {
            let data = try XCTUnwrap(Data(base64Encoded: fixture))
            let source = try XCTUnwrap(Documents.imageSource(for: data))
            XCTAssertNotNil(CGImageSourceGetType(source))
            let metadataOptions = [kCGImageSourceShouldCache: false] as CFDictionary
            XCTAssertNotNil(CGImageSourceCopyPropertiesAtIndex(source, 0, metadataOptions))
            // The old import used a fresh source after inspecting the type/properties.
            let independent = try XCTUnwrap(CGImageSourceCreateWithData(
                data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary))
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 1800,
                kCGImageSourceShouldCacheImmediately: true
            ]
            let expected = try XCTUnwrap(CGImageSourceCreateThumbnailAtIndex(independent, 0, options as CFDictionary))
            let actual = try XCTUnwrap(Documents.thumbnail(from: source, maxPixel: 1800))
            XCTAssertEqual(try XCTUnwrap(actual.pngData()), try XCTUnwrap(UIImage(cgImage: expected).pngData()))

            let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: url) }
            try data.write(to: url, options: .withoutOverwriting)
            let imported = try DroppedAttachment.receive(url, as: .image)
            XCTAssertEqual(imported.data, data)
            guard case let .image(size, _) = imported.contents else { return XCTFail("Expected image attachment") }
            XCTAssertEqual(size, UIImage(cgImage: expected).size)
        }
    }

    func testDroppedAttachmentRejectsLinksArchivesAndLargeFiles() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "not-a-pdf.pdf")
        try Data([0x50, 0x4b, 3, 4]).write(to: file)
        let link = root.appending(path: "alias")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertThrowsError(try DroppedAttachment.receive(link, as: .pdf))
        XCTAssertThrowsError(try DroppedAttachment.receive(file, as: .pdf))
        XCTAssertThrowsError(try DroppedAttachment.receive(root, as: .image))
        let writer = try FileHandle(forWritingTo: file)
        try writer.truncate(atOffset: UInt64(Documents.maxBytes) + 1)
        try writer.close()
        XCTAssertThrowsError(try DroppedAttachment.receive(file, as: .image)) { error in
            XCTAssertEqual(error as? DocumentError, .large)
        }
    }
}
