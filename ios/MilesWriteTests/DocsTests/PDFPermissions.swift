import PDFKit
import PencilKit
import XCTest
import UniformTypeIdentifiers
@testable import MilesWrite

extension DocsTests {
    @MainActor
    func testCopyRestrictedPDFRemainsReadableButIsNotStagedForTutor() async throws {
        let bounds = CGRect(x: 0, y: 0, width: 240, height: 320)
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextOwnerPassword as String: "synthetic-test-owner",
            kCGPDFContextAllowsCopying as String: false
        ]
        func render(_ options: UIGraphicsPDFRendererFormat) -> Data {
            UIGraphicsPDFRenderer(bounds: bounds, format: options).pdfData { context in
                context.beginPage()
                ("laboratory handout" as NSString).draw(at: CGPoint(x: 16, y: 40),
                                                       withAttributes: [.font: UIFont.systemFont(ofSize: 14)])
            }
        }
        let data = render(format)
        let item = BoardBlock(kind: .pdf, frame: bounds, data: data, pdfSizes: [bounds.size])
        let pdf = try Documents.document(data)
        XCTAssertFalse(pdf.allowsCopying, "The synthetic PDF must exercise the author restriction")
        XCTAssertNotNil(Documents.preview(item, maxSize: bounds.size))
        XCTAssertThrowsError(try NotePages.splitPDF(item)) { error in
            XCTAssertEqual(error as? DocumentError, .pdfPageInsertion)
        }
        XCTAssertFalse(try BoardSearchIndex.entries(Board(blocks: [item])).contains { $0.text.contains("laboratory") })
        XCTAssertFalse(TutorSources.permitsCanvasCapture([item], in: bounds))
        XCTAssertTrue(TutorSources.permitsCanvasCapture([item], in: bounds.offsetBy(dx: 800, dy: 0)))
        XCTAssertThrowsError(try Tutor.previews(item, pages: [1]))

        // Inspect the same JSON that would be passed to the assistant, without making a request.
        var catalog = TutorCatalog([item], adaptive: true)
        do {
            try await catalog.inspectRequested(["ref": 1, "page": 1], current: [item], allowedVideo: nil)
            XCTFail("Restricted PDF extraction should be rejected before staging text or an image")
        } catch let error as DocumentError {
            XCTAssertEqual(error, .pdfExtraction)
        }
        let reads = try XCTUnwrap(catalog.json["reads"] as? [TutorJSON])
        XCTAssertTrue(reads.isEmpty)

        let allowed = BoardBlock(kind: .pdf, frame: bounds, data: render(UIGraphicsPDFRendererFormat()), pdfSizes: [bounds.size])
        XCTAssertTrue(TutorSources.permitsCanvasCapture([allowed], in: bounds))
        let detail = try TutorSources.pageDetail(allowed, page: 1)
        XCTAssertTrue(detail.text?.contains("laboratory") == true)
        XCTAssertFalse(detail.image.isEmpty)
    }

    @MainActor
    func testMultipageImportOnlyOffersPageInsertionWhenPermitted() async throws {
        let bounds = CGRect(x: 0, y: 0, width: 240, height: 320)
        func render(_ format: UIGraphicsPDFRendererFormat) -> Data {
            UIGraphicsPDFRenderer(bounds: bounds, format: format).pdfData { page in
                for number in 1...2 {
                    page.beginPage()
                    ("Synthetic page \(number)" as NSString).draw(
                        at: CGPoint(x: 20, y: 40), withAttributes: [.font: UIFont.systemFont(ofSize: 14)]
                    )
                }
            }
        }
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextOwnerPassword as String: "synthetic-page-insertion-owner",
            kCGPDFContextAllowsCopying as String: false
        ]
        let bytes = render(format)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Protected.pdf")
        try bytes.write(to: url)

        let restricted = try await Documents.loadForPlacement(url, ownedTemporaryCopy: true)
        let dropped = try DroppedAttachment.receive(url, as: .pdf).importCandidate(named: "Protected")
        XCTAssertFalse(dropped.allowsPDFPageInsertion)
        XCTAssertEqual(dropped.block.data, bytes)
        XCTAssertEqual(Documents.pageCount(restricted.block), 2)
        XCTAssertFalse(restricted.allowsPDFPageInsertion)
        XCTAssertEqual(restricted.block.data, bytes)
        XCTAssertEqual(try Documents.document(restricted.block.data).pageCount, 2)
        XCTAssertNotNil(Documents.preview(restricted.block, maxSize: bounds.size))
        XCTAssertThrowsError(try NotePages.splitPDF(restricted.block)) { error in
            XCTAssertEqual(error as? DocumentError, .pdfPageInsertion)
        }

        let allowed = try Documents.pdfForPlacement(named: "Open.pdf", data: render(UIGraphicsPDFRendererFormat()))
        XCTAssertTrue(allowed.allowsPDFPageInsertion)
        XCTAssertThrowsError(try restricted.notebookFromPDF()) { error in
            XCTAssertEqual(error as? DocumentError, .pdfPageInsertion)
        }
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        let ticket = NotebookBackupTicket(book: UUID(), workspace: "math", generation: 1)
        let offer = IncomingNotebookPDF(url: url, context: ticket, onShelf: true, category: "数学")
        XCTAssertTrue(offer.matches(ticket, onShelf: true, category: "数学"))
        XCTAssertFalse(offer.matches(ticket, onShelf: false, category: "数学"))
        XCTAssertFalse(offer.matches(ticket, onShelf: true, category: nil))
        XCTAssertFalse(offer.matches(.init(book: ticket.book, workspace: "math", generation: 2),
                                     onShelf: true, category: "数学"))
        let notebook = try allowed.notebookFromPDF()
        let sheets = try XCTUnwrap(notebook.pages)
        XCTAssertEqual(sheets.sheets.count, 2)
        XCTAssertEqual(notebook.blocks.count, 2)
        XCTAssertNotEqual(sheets.sheets.first?.id, sheets.sheets.last?.id)
        for (index, block) in notebook.blocks.enumerated() {
            XCTAssertEqual(block.frame.midY, sheets.frame(index).midY, accuracy: 0.001)
            XCTAssertEqual(try Documents.document(block.data).pageCount, 1)
        }
        let single = try Documents.pdfForPlacement(named: "Page.pdf", data: XCTUnwrap(notebook.blocks.first?.data))
        XCTAssertEqual(try single.notebookFromPDF().blocks.first?.data, single.block.data)
        let pages = try NotePages.splitPDF(allowed.block)
        XCTAssertEqual(pages.count, 2)
        for (index, page) in pages.enumerated() {
            let pdf = try Documents.document(page.data)
            XCTAssertEqual(pdf.pageCount, 1)
            XCTAssertTrue(pdf.page(at: 0)?.string?.contains("Synthetic page \(index + 1)") == true)
        }
    }

    @MainActor
    func testAssemblyRestrictedPDFStillPermitsCopyingAndPreservesOriginal() throws {
        // Synthetic two-page PDF, generated with an empty user password and
        // PDF assembly denied (AES-128); the independent copy flag remains set.
        // No PDF library or external file is needed to create it at test time.
        let bytes = try XCTUnwrap(Data(base64Encoded: """
        JVBERi0xLjcKJcK1wrYKCjEgMCBvYmoKPDwvVHlwZS9DYXRhbG9nL1BhZ2VzIDIgMCBSPj4KZW5kb2JqCgoyIDAgb2Jq
        Cjw8L1R5cGUvUGFnZXMvQ291bnQgMi9LaWRzWzQgMCBSIDcgMCBSXT4+CmVuZG9iagoKMyAwIG9iago8PC9Gb250PDwv
        aGVsdiA1IDAgUj4+Pj4KZW5kb2JqCgo0IDAgb2JqCjw8L1R5cGUvUGFnZS9NZWRpYUJveFswIDAgMTAwIDE1MF0vUm90
        YXRlIDAvUmVzb3VyY2VzIDMgMCBSL1BhcmVudCAyIDAgUi9Db250ZW50c1s2IDAgUl0+PgplbmRvYmoKCjUgMCBvYmoK
        PDwvVHlwZS9Gb250L1N1YnR5cGUvVHlwZTEvQmFzZUZvbnQvSGVsdmV0aWNhL0VuY29kaW5nL1dpbkFuc2lFbmNvZGlu
        Zz4+CmVuZG9iagoKNiAwIG9iago8PC9MZW5ndGggOTYvRmlsdGVyL0ZsYXRlRGVjb2RlPj4Kc3RyZWFtCsOIjsyP9VSs
        k6zWidouzWLI2SCn7AxVdaCwX013d3wU3I32q3ljWFMSuV19RHerTNhkVR+x7J11atFXuZHfdJVK58eijPBc5B1Dszud
        Jt0v1vYYZfra659p4QKU1Zxy/AplbmRzdHJlYW0KZW5kb2JqCgo3IDAgb2JqCjw8L1R5cGUvUGFnZS9NZWRpYUJveFsw
        IDAgMTAwIDE1MF0vUm90YXRlIDAvUmVzb3VyY2VzIDMgMCBSL1BhcmVudCAyIDAgUi9Db250ZW50c1s4IDAgUl0+Pgpl
        bmRvYmoKCjggMCBvYmoKPDwvTGVuZ3RoIDk2L0ZpbHRlci9GbGF0ZURlY29kZT4+CnN0cmVhbQojy3YBaGIuigxEpTOg
        N8IS0RqNJ7SotDpSzcuGa3OzUFEIYMNAjCgk8W9QdJ+LleUDRDMOPNkmBYMs8U+Gz0Ry33zZOmFYqRzPqREGlaAO/cMp
        C4CoLLMbwgMb9ODTw/0KZW5kc3RyZWFtCmVuZG9iagoKeHJlZgowIDkKMDAwMDAwMDAwMCA2NTUzNSBmIAowMDAwMDAw
        MDE2IDAwMDAwIG4gCjAwMDAwMDAwNjIgMDAwMDAgbiAKMDAwMDAwMDEyMCAwMDAwMCBuIAowMDAwMDAwMTYxIDAwMDAw
        IG4gCjAwMDAwMDAyNjggMDAwMDAgbiAKMDAwMDAwMDM1NyAwMDAwMCBuIAowMDAwMDAwNTIxIDAwMDAwIG4gCjAwMDAw
        MDA2MjggMDAwMDAgbiAKCnRyYWlsZXIKPDwvU2l6ZSA5L1Jvb3QgMSAwIFIvSURbPDc2Mjg1MjM5NThDMzlBMzFDMzk2
        QzM4MjFDQzI5MEMzPjw4QkU5MTBCRERBQTFGMUE1NDJFNUEyN0NFQjExNTM0Nj5dL0VuY3J5cHQ8PC9GaWx0ZXIvU3Rh
        bmRhcmQvUiA0L1YgNC9MZW5ndGggMTI4L1AgLTEwMjgvRW5jcnlwdE1ldGFkYXRhIHRydWUvU3RtRi9TdGRDRi9TdHJG
        L1N0ZENGL0NGPDwvU3RkQ0Y8PC9BdXRoRXZlbnQvRG9jT3Blbi9DRk0vQUVTVjIvTGVuZ3RoIDE2Pj4+Pi9PPDQ4RjIx
        OTdBMkVBMUZFQzgzMTlCNTg2QTZENkIyMUMwOEU2ODY1RDc3MTBCQzA3QTQ4QUJEQTMxRUY4MUVDQUM+L1U8MkY3MjM3
        NzhERkVDMDg4NjM2MTNEMjk3RTkwQTRBNjMyOEJGNEU1RTRFNzU4QTQxNjQwMDRFNTZGRkZBMDEwOD4+Pj4+CnN0YXJ0
        eHJlZgo3OTIKJSVFT0YK
        """, options: .ignoreUnknownCharacters))
        let choice = try Documents.pdfForPlacement(named: "Assembly restricted.pdf", data: bytes)
        let document = try Documents.extractionPDF(choice.block.data)
        recordNativePDFPermissions(document, label: "copy allowed, assembly denied")
        XCTAssertTrue(document.isEncrypted)
        XCTAssertTrue(document.allowsCopying)
        XCTAssertEqual(document.pageCount, 2)
        XCTAssertTrue(document.page(at: 0)?.string?.contains("Page 1") == true)
        XCTAssertTrue(document.page(at: 1)?.string?.contains("Page 2") == true)
        XCTAssertEqual(choice.pdfPageInsertion, .keepEncryptedOriginal)
        XCTAssertFalse(choice.allowsPDFPageInsertion)
        XCTAssertEqual(choice.block.data, bytes)
        XCTAssertNotNil(Documents.preview(choice.block, maxSize: CGSize(width: 100, height: 150)))

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = BoardStore(url: folder.appendingPathComponent("retained-original.mwpk"))
        try store.save(Board(blocks: [choice.block]))
        let restored = try XCTUnwrap(store.load().blocks.first)
        XCTAssertEqual(restored.id, choice.block.id)
        let restoredBytes = try XCTUnwrap(restored.data)
        XCTAssertEqual(restoredBytes, bytes)
        let restoredPDF = try Documents.extractionPDF(restoredBytes)
        XCTAssertEqual(restoredPDF.pageCount, 2)
        XCTAssertTrue(restoredPDF.allowsCopying)
        XCTAssertFalse(try Documents.pdfForPlacement(named: restored.title, data: restoredBytes).allowsPDFPageInsertion)

        XCTAssertThrowsError(try NotePages.splitPDF(choice.block)) { error in
            XCTAssertEqual(error as? DocumentError, .pdfPageInsertion)
        }
    }

    @MainActor
    func testReadableEncryptedPDFKeepsOriginalAndLockedPDFIsRejected() throws {
        // Companion AES-128 fixture: copying and assembly are both allowed in the
        // original. Neither Apple permission API distinguishes it from the
        // assembly-restricted fixture. The app retains both encrypted originals.
        let bytes = try XCTUnwrap(Data(base64Encoded: """
        JVBERi0xLjcKJcK1wrYKCjEgMCBvYmoKPDwvVHlwZS9DYXRhbG9nL1BhZ2VzIDIgMCBSPj4KZW5kb2JqCgoyIDAgb2Jq
        Cjw8L1R5cGUvUGFnZXMvQ291bnQgMi9LaWRzWzQgMCBSIDcgMCBSXT4+CmVuZG9iagoKMyAwIG9iago8PC9Gb250PDwv
        aGVsdiA1IDAgUj4+Pj4KZW5kb2JqCgo0IDAgb2JqCjw8L1R5cGUvUGFnZS9NZWRpYUJveFswIDAgMTAwIDE1MF0vUm90
        YXRlIDAvUmVzb3VyY2VzIDMgMCBSL1BhcmVudCAyIDAgUi9Db250ZW50c1s2IDAgUl0+PgplbmRvYmoKCjUgMCBvYmoK
        PDwvVHlwZS9Gb250L1N1YnR5cGUvVHlwZTEvQmFzZUZvbnQvSGVsdmV0aWNhL0VuY29kaW5nL1dpbkFuc2lFbmNvZGlu
        Zz4+CmVuZG9iagoKNiAwIG9iago8PC9MZW5ndGggOTYvRmlsdGVyL0ZsYXRlRGVjb2RlPj4Kc3RyZWFtCnpznS+2kFM/
        KvfFTOEprFXanT4CeEVqqXMWbCjkSroUP3XWaKQeDg4nvPCW1aWyx4jOUN+RwZZAGBKtxhFzQ825fOO0Gy9/3t9kestd
        Cn+wD4EZEfmDbNVFUeQZ11gowgplbmRzdHJlYW0KZW5kb2JqCgo3IDAgb2JqCjw8L1R5cGUvUGFnZS9NZWRpYUJveFsw
        IDAgMTAwIDE1MF0vUm90YXRlIDAvUmVzb3VyY2VzIDMgMCBSL1BhcmVudCAyIDAgUi9Db250ZW50c1s4IDAgUl0+Pgpl
        bmRvYmoKCjggMCBvYmoKPDwvTGVuZ3RoIDk2L0ZpbHRlci9GbGF0ZURlY29kZT4+CnN0cmVhbQqadkUkT73t3WNPVLZn
        8mHFguWkt2RN4UndJS9M2zZgtwkFu8GcCM1XweI/dbbpytzCa4HMkyDhwPl4CyIIbGfBlZ8dMkhQiYqzl+jmtkTOVvhH
        crobNV3qCsOnKHPjF7sKZW5kc3RyZWFtCmVuZG9iagoKeHJlZgowIDkKMDAwMDAwMDAwMCA2NTUzNSBmIAowMDAwMDAw
        MDE2IDAwMDAwIG4gCjAwMDAwMDAwNjIgMDAwMDAgbiAKMDAwMDAwMDEyMCAwMDAwMCBuIAowMDAwMDAwMTYxIDAwMDAw
        IG4gCjAwMDAwMDAyNjggMDAwMDAgbiAKMDAwMDAwMDM1NyAwMDAwMCBuIAowMDAwMDAwNTIxIDAwMDAwIG4gCjAwMDAw
        MDA2MjggMDAwMDAgbiAKCnRyYWlsZXIKPDwvU2l6ZSA5L1Jvb3QgMSAwIFIvSURbPEMyQURDMjkzQzNBMTFDQzNCRkMz
        QjVDMkIwQzNBOUMzPihcMjAyXDAyNF9gQXwweFwwMzFwXDMyMVwxNzcyTHJ5KV0vRW5jcnlwdDw8L0ZpbHRlci9TdGFu
        ZGFyZC9SIDQvViA0L0xlbmd0aCAxMjgvUCAtNC9FbmNyeXB0TWV0YWRhdGEgdHJ1ZS9TdG1GL1N0ZENGL1N0ckYvU3Rk
        Q0YvQ0Y8PC9TdGRDRjw8L0F1dGhFdmVudC9Eb2NPcGVuL0NGTS9BRVNWMi9MZW5ndGggMTY+Pj4+L088NDhGMjE5N0Ey
        RUExRkVDODMxOUI1ODZBNkQ2QjIxQzA4RTY4NjVENzcxMEJDMDdBNDhBQkRBMzFFRjgxRUNBQz4vVTw2REIwN0YwNzU2
        MTRENzk0NDhGRUY4NDgyMDQ1NzgwMDI4QkY0RTVFNEU3NThBNDE2NDAwNEU1NkZGRkEwMTA4Pj4+Pj4Kc3RhcnR4cmVm
        Cjc5MgolJUVPRgo=
        """, options: .ignoreUnknownCharacters))
        let document = try Documents.extractionPDF(bytes)
        recordNativePDFPermissions(document, label: "copy and assembly allowed")
        XCTAssertTrue(document.isEncrypted)
        XCTAssertTrue(document.allowsCopying)
        let choice = try Documents.pdfForPlacement(named: "Assembly allowed.pdf", data: bytes)
        XCTAssertEqual(choice.pdfPageInsertion, .keepEncryptedOriginal)
        XCTAssertFalse(choice.allowsPDFPageInsertion)
        XCTAssertEqual(choice.block.data, bytes)
        XCTAssertEqual(document.pageCount, 2)
        for index in 0..<document.pageCount {
            XCTAssertTrue(document.page(at: index)?.string?.contains("Page \(index + 1)") == true)
        }
        XCTAssertNotNil(Documents.preview(choice.block, maxSize: CGSize(width: 100, height: 150)))
        XCTAssertThrowsError(try NotePages.splitPDF(choice.block)) { error in
            XCTAssertEqual(error as? DocumentError, .pdfPageInsertion)
        }

        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextUserPassword as String: "synthetic-open-password",
            kCGPDFContextOwnerPassword as String: "synthetic-owner-password"
        ]
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 150)
        let locked = UIGraphicsPDFRenderer(bounds: bounds, format: format).pdfData {
            $0.beginPage()
            $0.beginPage()
        }
        let lockedDocument = try XCTUnwrap(PDFDocument(data: locked))
        recordNativePDFPermissions(lockedDocument, label: "locked")
        XCTAssertTrue(lockedDocument.isLocked)
        XCTAssertThrowsError(try Documents.pdfForPlacement(named: "Locked.pdf", data: locked)) { error in
            XCTAssertEqual(error as? DocumentError, .pdf)
        }
    }

    private func recordNativePDFPermissions(_ document: PDFDocument, label: String) {
        let quartz = document.documentRef
        let permissionBits = quartz.map { String($0.accessPermissions.rawValue) } ?? "unavailable"
        print("PDF permission fixture [\(label)] encrypted=\(document.isEncrypted), locked=\(document.isLocked), "
              + "grant=\(document.permissionsStatus.rawValue), toolkitCopy=\(document.allowsCopying), "
              + "toolkitAssembly=\(document.allowsDocumentAssembly), coreBits=\(permissionBits)")
    }

    @MainActor
    func testMixedPDFWithEmbeddedFooterStillNeedsRecognition() throws {
        let bounds = CGRect(x: 0, y: 0, width: 280, height: 400)
        let text: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 14)]
        let scanned = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 80)).image { _ in
            ("embedded raster text" as NSString).draw(at: CGPoint(x: 8, y: 30), withAttributes: text)
        }
        let bytes = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            context.beginPage()
            scanned.draw(at: CGPoint(x: 30, y: 100))
            ("Page 1" as NSString).draw(at: CGPoint(x: 30, y: 370), withAttributes: text)
            context.beginPage()
            for y in stride(from: 24, through: 340, by: 21) {
                ("These are embedded document words" as NSString).draw(at: CGPoint(x: 20, y: y), withAttributes: text)
            }
            context.beginPage()
            scanned.draw(at: CGPoint(x: 30, y: 100))
        }
        let pdf = try Documents.extractionPDF(bytes)
        let mixed = try XCTUnwrap(pdf.page(at: 0))
        XCTAssertTrue(mixed.string?.contains("Page 1") == true)
        XCTAssertFalse(mixed.string?.contains("embedded raster text") == true)
        XCTAssertTrue(Documents.needsPDFPageOCR(mixed))
        XCTAssertFalse(Documents.needsPDFPageOCR(try XCTUnwrap(pdf.page(at: 1))))
        XCTAssertTrue(Documents.needsPDFPageOCR(try XCTUnwrap(pdf.page(at: 2))))
    }

    @MainActor
    func testMixedPDFOverlaysCheckBothAnchorsOnlyWhenTheirRulesDiffer() throws {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 160)
        let data = UIGraphicsPDFRenderer(bounds: rect).pdfData { $0.beginPage() }
        let path = PKStrokePath(controlPoints: (0..<11).map { i in
            PKStrokePoint(location: CGPoint(x: 20 + CGFloat(i) * 14, y: 64), timeOffset: Double(i) / 60,
                          size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: 1)
        }, creationDate: Date())
        let stroke = PKStroke(ink: PKInk(.pen, color: .blue), path: path)
        let drawing = PKDrawing(strokes: [stroke])
        let start = try XCTUnwrap(stroke.path.first).location
        let center = CGPoint(x: stroke.renderBounds.midX, y: stroke.renderBounds.midY)
        XCTAssertGreaterThan(abs(start.x - center.x), 30)
        for lowerUsesStart in [false, true] {
            var lower = BoardBlock(kind: .pdf, frame: rect, data: data, mode: "single",
                                   pdfSizes: lowerUsesStart ? [rect.size] : nil)
            let alternate = lowerUsesStart ? center : start
            let cover = CGRect(x: alternate.x - 8, y: alternate.y - 8, width: 16, height: 16)
            let upper = BoardBlock(kind: .pdf, frame: cover, data: data, mode: "single",
                                   pdfSizes: lowerUsesStart ? nil : [cover.size])
            var miss = upper
            miss.frame = cover.offsetBy(dx: 500, dy: 0)
            XCTAssertEqual(Documents.focusInk(lower, in: drawing, above: [miss]), IndexSet(integer: 0))
            var remaining = drawing
            XCTAssertTrue(Documents.focusInk(lower, in: remaining, above: [miss, upper]).isEmpty)
            XCTAssertFalse(try Documents.collectPageInk(&lower, drawing: &remaining, above: [miss, upper]))
            XCTAssertEqual(remaining.strokes.map(\.renderBounds), [stroke.renderBounds])
            XCTAssertEqual(try Documents.annotatedPDF(lower, drawing: drawing, above: [miss, upper]), data)
        }
    }

    @MainActor
    func testOverlappingPDFCannotExportOrCollectAnotherDocumentsInk() throws {
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 300)
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            context.beginPage()
            ("Searchable" as NSString).draw(at: CGPoint(x: 20, y: 20),
                                           withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
        }
        var lower = BoardBlock(kind: .pdf, frame: bounds, data: data, mode: "single", pdfSizes: [bounds.size])
        let upper = BoardBlock(kind: .pdf, frame: bounds.offsetBy(dx: 60, dy: 0), data: data,
                               mode: "single", pdfSizes: [bounds.size])
        let points = (0..<8).map { i in
            PKStrokePoint(location: CGPoint(x: 100 + CGFloat(i) * 2, y: 90), timeOffset: Double(i) / 60,
                          size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: 1)
        }
        let stroke = PKStroke(ink: PKInk(.pen, color: .blue), path: PKStrokePath(controlPoints: points, creationDate: Date()))
        var world = PKDrawing(strokes: [stroke])
        let anchor = try XCTUnwrap(Documents.questionPDFAnchor(world, in: [lower, upper]))
        XCTAssertEqual(anchor.block, upper.id)
        XCTAssertEqual(anchor.page, 0)
        let mapped = try XCTUnwrap(Documents.annotationBounds(anchor.bounds, page: anchor.page, in: upper))
        XCTAssertEqual(mapped.midX, world.bounds.midX, accuracy: 1)
        XCTAssertEqual(mapped.midY, world.bounds.midY, accuracy: 1)
        let above = Documents.blocksAbove(lower.id, in: [lower, upper])
        XCTAssertTrue(Documents.focusInk(lower, in: world, above: above).isEmpty)
        XCTAssertFalse(try Documents.collectPageInk(&lower, drawing: &world, above: above))
        XCTAssertEqual(world.strokes.map(\.renderBounds), [stroke.renderBounds])
        XCTAssertEqual(try Documents.annotatedPDF(lower, drawing: world, above: above), data)
        let exported = try Documents.document(Documents.annotatedPDF(upper, drawing: world))
        XCTAssertEqual(exported.page(at: 0)?.annotations.count, 1)
        XCTAssertTrue(exported.string?.contains("Searchable") == true)
    }
}
