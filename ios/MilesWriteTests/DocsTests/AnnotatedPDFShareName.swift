import PDFKit
import PencilKit
import XCTest
@testable import MilesWrite

extension DocsTests {
    func testAnnotatedAttachmentNameUsesSafeSinglePDFExtension() {
        let cases = [
            ("第一单元试卷.pdf", "第一单元试卷.pdf"),
            ("课堂材料.PDF.pdf", "课堂材料.pdf"),
            ("作业.pdf. ", "作业.pdf"),
            ("老师/题目\\答案:甲", "老师-题目-答案-甲.pdf"),
            ("a\u{0}b", "a-b.pdf"),
            ("..", "PDF.pdf"),
            (" .pdf ", "PDF.pdf"),
            ("  ", "PDF.pdf"),
            ("../", "PDF.pdf"),
            (String(repeating: "试", count: 100) + ".PDF", String(repeating: "试", count: 50) + ".pdf"),
            (String(repeating: "A", count: 46) + ".pdf尾缀", String(repeating: "A", count: 46) + ".pdf")
        ]
        for (input, expected) in cases {
            let filename = DeskShareSession.annotatedPDFFileName(input)
            XCTAssertEqual(filename, expected)
            XCTAssertEqual((filename as NSString).pathExtension, "pdf")
            XCTAssertFalse(filename.hasPrefix("."))
            XCTAssertLessThanOrEqual(filename.utf8.count, 244)
        }
        let manyScalars = String(repeating: "👨‍👩‍👧‍👦", count: 50)
        let unicode = DeskShareSession.annotatedPDFFileName(manyScalars)
        XCTAssertGreaterThan(unicode.count, 4)
        XCTAssertLessThanOrEqual(unicode.utf8.count, 244)
        XCTAssertTrue(unicode.hasSuffix(".pdf"))
    }

    @MainActor
    func testSameTitleAttachmentSharesKeepBothExactSourcesAndProtectedSessions() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 240)
        func makePDF(_ title: String, x: CGFloat, words: String) -> BoardBlock {
            let source = UIGraphicsPDFRenderer(bounds: bounds).pdfData { output in
                output.beginPage()
                (words as NSString).draw(at: CGPoint(x: 10, y: 10),
                                          withAttributes: [.font: UIFont.systemFont(ofSize: 20)])
            }
            return BoardBlock(kind: .pdf, title: title, frame: bounds.offsetBy(dx: x, dy: 0),
                              data: source, pdfSizes: [bounds.size])
        }
        var first = makePDF("第一课.PDF", x: 0, words: "First lesson only")
        let second = makePDF("第一课.pdf", x: 400, words: "Second lesson only")
        let points = (0..<8).map { i in
            PKStrokePoint(location: CGPoint(x: CGFloat(45 + i * 14), y: 95), timeOffset: Double(i) / 60,
                          size: CGSize(width: 8, height: 8), opacity: 1, force: 1, azimuth: 0, altitude: 1)
        }
        let stroke = PKStroke(ink: PKInk(.pen, color: .red),
                              path: PKStrokePath(controlPoints: points, creationDate: Date()))
        let marked = PKDrawing(strokes: [stroke]).dataRepresentation()
        first.pageInk = [0: marked]
        let scene = Board(blocks: [first, second])
        // The normal File Panel chooses a PDF by ID; the selected-object route
        // can resolve a different object with the same displayed filename.
        let panelAttachment = try XCTUnwrap(FilePanelLayout.selected(scene.blocks, preferred: first.id))
        XCTAssertEqual(panelAttachment.id, first.id)
        let selectedScope = try NotebookPDFExport.scope(pages: nil, selected: second)
        guard case let .attachment(selection) = selectedScope else { return XCTFail("Expected selected attachment") }
        XCTAssertEqual(selection.id, second.id)
        let a = try DeskShareSession.prepareAnnotatedPDF(panelAttachment, in: scene, parent: root)
        let b = try DeskShareSession.prepareAnnotatedPDF(selection, in: scene, parent: root)
        XCTAssertEqual(a.url.lastPathComponent, "第一课.pdf")
        XCTAssertEqual(b.url.lastPathComponent, "第一课.pdf")
        XCTAssertNotEqual(a.ownedDirectory, b.ownedDirectory)
        XCTAssertEqual(a.url.deletingLastPathComponent(), try XCTUnwrap(a.ownedDirectory))
        XCTAssertEqual(b.url.deletingLastPathComponent(), try XCTUnwrap(b.ownedDirectory))
        XCTAssertNotEqual(a.id, b.id)
        let originalA = try XCTUnwrap(first.data)
        let originalB = try XCTUnwrap(second.data)
        let pdfA = try XCTUnwrap(PDFDocument(url: a.url))
        let pdfB = try XCTUnwrap(PDFDocument(url: b.url))
        XCTAssertEqual(pdfA.pageCount, 1)
        XCTAssertEqual(pdfB.pageCount, 1)
        let pageA = try XCTUnwrap(pdfA.page(at: 0))
        let pageB = try XCTUnwrap(pdfB.page(at: 0))
        XCTAssertTrue(pageA.string?.contains("First lesson only") == true)
        XCTAssertFalse(pageA.string?.contains("Second lesson only") == true)
        XCTAssertTrue(pageB.string?.contains("Second lesson only") == true)
        XCTAssertFalse(pageB.string?.contains("First lesson only") == true)
        XCTAssertTrue(pageA.annotations.contains { $0.type == "Ink" || $0.type == "Stamp" })
        XCTAssertTrue(pageB.annotations.isEmpty)
        XCTAssertEqual(try Data(contentsOf: b.url), originalB)
        XCTAssertEqual(try XCTUnwrap(PDFDocument(data: originalA)?.page(at: 0)).annotations.count, 0)
        XCTAssertEqual(scene.blocks.first?.data, originalA)
        XCTAssertEqual(scene.blocks.first?.pageInk?[0], marked)
        XCTAssertEqual(scene.blocks.last?.data, originalB)

        // Old native completion cannot remove the new identically named share.
        var active: DeskShareSession? = b
        XCTAssertFalse(DeskShareSession.finish(a, active: &active, nativeCompleted: true, temporaryRoot: root))
        XCTAssertFalse(fm.fileExists(atPath: a.url.path))
        XCTAssertEqual(active?.id, b.id)
        XCTAssertEqual(try Data(contentsOf: b.url), originalB)
        XCTAssertTrue(DeskShareSession.finish(b, active: &active, nativeCompleted: true, temporaryRoot: root))
        XCTAssertNil(active)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @MainActor
    func testAnnotatedAttachmentDirectoryProtectionOnCapableVolume() throws {
        try checkAnnotatedAttachmentProtection(directory: true)
    }

    @MainActor
    func testAnnotatedAttachmentFileProtectionOnCapableVolume() throws {
        try checkAnnotatedAttachmentProtection(directory: false)
    }

    @MainActor
    private func checkAnnotatedAttachmentProtection(directory: Bool) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }

        // Probe the volume independently of the production helper. This
        // only decides whether the OS can report the actual protection class.
        // Both tests must still execute the real export and verify its
        // requested native protection contract even when the simulator
        // cannot report the class.
        let probeDirectory = root.appending(path: "probe", directoryHint: .isDirectory)
        try fm.createDirectory(at: probeDirectory, withIntermediateDirectories: false,
                               attributes: [.protectionKey: FileProtectionType.completeUnlessOpen])
        let probeFile = probeDirectory.appending(path: "sample.pdf")
        try Data([1]).write(to: probeFile, options: [.atomic, .completeFileProtectionUnlessOpen])
        func protectionClass(_ value: Any?) throws -> String? {
            guard let value else { return nil }
            if let typed = value as? FileProtectionType { return typed.rawValue }
            return try XCTUnwrap(value as? String, "Unexpected protection-class attribute type")
        }
        let expectedClass = FileProtectionType.completeUnlessOpen.rawValue
        let probe = directory ? probeDirectory : probeFile
        let subject = directory ? "directory" : "file"
        let probeClass = try protectionClass(fm.attributesOfItem(atPath: probe.path)[.protectionKey])

        let bounds = CGRect(x: 0, y: 0, width: 320, height: 240)
        let source = UIGraphicsPDFRenderer(bounds: bounds).pdfData { $0.beginPage() }
        let item = BoardBlock(kind: .pdf, title: "Protected.pdf", frame: bounds, data: source, pdfSizes: [bounds.size])
        var requests = [DeskShareSession.ProtectionRequest]()
        let session = try DeskShareSession.prepareAnnotatedPDF(item, in: Board(blocks: [item]), parent: root,
                                                               observeProtection: { requests.append($0) })
        let actualDirectory = try XCTUnwrap(session.ownedDirectory)
        XCTAssertEqual(requests.count, 2)
        guard requests.count == 2,
              case let .directory(requestedRoot, intermediates, attributes) = requests[0],
              case let .file(requestedFile, options) = requests[1] else {
            return XCTFail("The actual directory creation and protected PDF write must both finish.")
        }
        XCTAssertEqual(requestedRoot, actualDirectory)
        XCTAssertEqual(requestedFile, session.url)
        XCTAssertFalse(intermediates)
        XCTAssertEqual(try protectionClass(attributes[.protectionKey]), expectedClass,
                       "Directory creation must request complete-unless-open protection")
        XCTAssertEqual(options, [.atomic, .completeFileProtectionUnlessOpen],
                       "The actual PDF write must request atomic complete-unless-open protection")

        // Always read the real result. Where the independent probe can
        // report the class, a missing product attribute is a hard failure.
        let target = directory ? actualDirectory : session.url
        let actualClass = try protectionClass(fm.attributesOfItem(atPath: target.path)[.protectionKey])
        #if targetEnvironment(simulator)
        if probeClass == expectedClass {
            XCTAssertEqual(actualClass, expectedClass, "Actual exported \(subject) must retain complete-unless-open protection")
        } else {
            if actualClass != expectedClass {
                XCTAssertEqual(actualClass, probeClass, "An exported \(subject) must not report a different protection class than the independent same-volume request")
            }
            print("Simulator independent \(subject) probe did not retain requested class: probe=\(String(describing: probeClass)), export=\(String(describing: actualClass)). Actual native protection request verified; physical data-protection enforcement still requires a supported device.")
        }
        #else
        XCTAssertEqual(probeClass, expectedClass, "A physical-device \(subject) must report complete-unless-open protection")
        XCTAssertEqual(actualClass, expectedClass, "Actual exported \(subject) must retain complete-unless-open protection")
        #endif
        XCTAssertEqual(try Data(contentsOf: session.url), source)
        XCTAssertEqual(try XCTUnwrap(PDFDocument(url: session.url)).pageCount, 1)
        var active: DeskShareSession? = session
        XCTAssertTrue(DeskShareSession.finish(session, active: &active, nativeCompleted: true, temporaryRoot: root))
        XCTAssertNil(active)
        XCTAssertFalse(fm.fileExists(atPath: actualDirectory.path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), ["probe"])
    }

    @MainActor
    func testInvalidAttachmentShareDoesNotLeaveAnOutgoingDirectory() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let invalid = BoardBlock(kind: .pdf, title: "Bad.pdf", data: Data([0x0]))
        XCTAssertThrowsError(try DeskShareSession.prepareAnnotatedPDF(invalid, in: Board(blocks: [invalid]), parent: root))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: root.path).isEmpty)
    }
}
