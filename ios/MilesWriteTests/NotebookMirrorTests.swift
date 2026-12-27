import XCTest
import PDFKit
import UIKit
@testable import MilesWrite

final class NotebookMirrorTests: XCTestCase {
    func testOnlyExactBaseOrFirstWriteMayPublish() {
        XCTAssertTrue(MirrorReceipt.allow(previous: nil, remote: nil))
        XCTAssertTrue(MirrorReceipt.allow(previous: "unchanged", remote: "unchanged"))
        XCTAssertFalse(MirrorReceipt.allow(previous: nil, remote: "created elsewhere"))
        XCTAssertFalse(MirrorReceipt.allow(previous: "local base", remote: "new server version"))
        XCTAssertFalse(MirrorReceipt.allow(previous: "deleted elsewhere", remote: nil))
    }
    func testPrivateZoneChangesForEitherIdentity() throws {
        let a = String(repeating: "a", count: 64), b = String(repeating: "b", count: 64)
        let alice = ICloudBackupOwner(id: "synthetic-one"), bob = ICloudBackupOwner(id: "synthetic-two")
        let aa = try MirrorScope(owner: alice, workspace: a)
        let ab = try MirrorScope(owner: alice, workspace: b)
        let ba = try MirrorScope(owner: bob, workspace: a)
        XCTAssertNotEqual(aa.fingerprint, ab.fingerprint)
        XCTAssertNotEqual(aa.fingerprint, ba.fingerprint)
        XCTAssertEqual(aa.zone.ownerName, alice.id)
        XCTAssertTrue(aa.zone.zoneName.hasPrefix("mirror-v1-"))
        XCTAssertThrowsError(try MirrorScope(owner: alice, workspace: ""))
        XCTAssertThrowsError(try MirrorScope(owner: alice, workspace: "../sibling"))
    }
}

extension NotebookMirrorTests {
    func testAcknowledgedWriteRepairsLostReceiptAndRejectsChangedPreview() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let book = Notebook(id: UUID(), name: "Mirror", filename: "note.mwpk", directory: root)
        try book.store.save(Board(blocks: [BoardBlock(kind: .text, text: "original")]))
        let stamp = try XCTUnwrap(ICloudBackupSnapshot.stamp(book))
        let snap = try ICloudBackupSnapshot.fromDisk(book, stamp: stamp)
        let remote = MirrorHead(id: book.id, name: snap.title, hash: snap.digest, bytes: snap.data.count,
                                tag: "new", date: Date())
        var receipts = [MirrorHead]()
        let repaired = try await MirrorReceipt.reconcile(remote, previous: "older", snapshot: snap,
            verify: {}, persist: { receipts.append($0) })
        XCTAssertTrue(repaired)
        XCTAssertEqual(receipts, [remote])
        do {
            _ = try await MirrorReceipt.reconcile(remote, previous: nil, snapshot: snap,
                verify: { throw MirrorFailure.unavailable }, persist: { receipts.append($0) })
            XCTFail("Stale identity")
        } catch MirrorFailure.unavailable {}
        let changed = MirrorHead(id: book.id, name: "changed", hash: snap.digest, bytes: snap.data.count,
                                 tag: "newer", date: Date())
        do {
            _ = try await MirrorReceipt.reconcile(changed, previous: "new", snapshot: snap,
                verify: {}, persist: { receipts.append($0) })
            XCTFail("Concurrent write")
        } catch MirrorFailure.conflict {}
        XCTAssertEqual(receipts, [remote])
        try MirrorReceipt.requireCurrent(remote, latest: remote)
        XCTAssertThrowsError(try MirrorReceipt.requireCurrent(remote, latest: changed))
        XCTAssertThrowsError(try MirrorReceipt.requireCurrent(remote, latest: nil))
        XCTAssertEqual(try ICloudBackupSnapshot.stamp(book), stamp)
    }
}

// The reference scene is a read-only view of the saved book. Exercise that
// view's local page projection, without starting a network or cloud fixture.
extension NotebookMirrorTests {
    @MainActor
    func testReferenceRendererReadsOnlyTheSelectedPageOfTheSavedCopy() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BoardStore(url: directory.appending(path: "guest.mwpk"))
        let pages = NotePages(sheets: [.init(), .init()])
        let blocks = ["First", "Second"].enumerated().map { index, text in
            BoardBlock(kind: .text, frame: CGRect(x: 30, y: pages.frame(index).minY + 50,
                                                 width: 180, height: 70), text: text)
        }
        try store.save(Board(blocks: blocks, pages: pages))
        let original = try store.load()
        let savedPages = try XCTUnwrap(original.pages)
        let renderer = NoteRenderer(original, pages: savedPages)
        for index in [0, 1, 0] {
            let visible = renderer.referenceBlocks(on: index)
            let result = try ReferencePageTranscript.load(visible, pages: savedPages, index: index)
            XCTAssertEqual(result.passages, [blocks[index].text])
        }
        XCTAssertEqual(try store.load().blocks.map(\.text), blocks.map(\.text))
    }

    func testReferenceReadingUsesOnlySavedBlocksOnThisSheet() throws {
        var pages = NotePages()
        pages.sheets.append(.init())
        let second = CGRect(x: 20, y: pages.frame(1).minY + 40, width: 180, height: 90)
        let local = BoardBlock(kind: .text, frame: second, text: "Second sheet")
        let previous = BoardBlock(kind: .text, text: "First sheet")
        let attachment = BoardBlock(kind: .image, title: "Image metadata", frame: second, text: "Hidden field")
        let boundary = BoardBlock(kind: .text, frame: second.offsetBy(dx: -80, dy: 0), text: "Clipped")
        let blocks = [previous, attachment, local, boundary]
        let result = try ReferencePageTranscript.load(blocks, pages: pages, index: 1)
        XCTAssertEqual(result.passages, ["Second sheet"])
        XCTAssertTrue(result.partial)
        XCTAssertEqual(try ReferencePageTranscript.load(blocks, pages: pages, index: 0).passages, ["First sheet"])
        XCTAssertTrue(try ReferencePageTranscript.load(blocks, pages: pages, index: 2).passages.isEmpty)
    }

    @MainActor
    func testReferenceReadingHonorsPDFCopyPolicyAndVisibleLeaf() throws {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 100)
        func pdf(_ format: UIGraphicsPDFRendererFormat) -> Data {
            UIGraphicsPDFRenderer(bounds: rect, format: format).pdfData { output in
                for label in ["Alpha", "Beta"] {
                    output.beginPage()
                    (label as NSString).draw(at: CGPoint(x: 12, y: 22),
                        withAttributes: [.font: UIFont.systemFont(ofSize: 15)])
                }
            }
        }
        let data = pdf(.init())
        let ordinary = BoardBlock(kind: .pdf, frame: rect.offsetBy(dx: 20, dy: 30), data: data,
                                  pdfSizes: [rect.size, rect.size])
        let scope = try ReferencePageTranscript.load([ordinary], pages: .init(), index: 0)
        XCTAssertEqual(scope.passages, ["Alpha"])
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextOwnerPassword as String: "synthetic-fixture-owner",
                               kCGPDFContextAllowsCopying as String: false]
        var protected = ordinary
        protected.data = pdf(format)
        XCTAssertFalse(try Documents.document(protected.data).allowsCopying)
        let denied = try ReferencePageTranscript.load([protected], pages: .init(), index: 0)
        XCTAssertTrue(denied.passages.isEmpty)
        XCTAssertTrue(denied.partial)
        XCTAssertEqual(ordinary.data, data)
    }

    func testReferenceReadingBoundsLongPages() throws {
        let block = BoardBlock(kind: .text, text: String(repeating: "a", count: 24_010))
        let result = try ReferencePageTranscript.load([block], pages: .init(), index: 0)
        XCTAssertEqual(result.passages.first?.utf8.count, 24_000)
        XCTAssertTrue(result.partial)
        let oneGrapheme = "x" + String(repeating: "\u{0301}", count: 30_000)
        let clustered = BoardBlock(kind: .text, text: oneGrapheme)
        let bounded = try ReferencePageTranscript.load([clustered], pages: .init(), index: 0)
        let excerpt = try XCTUnwrap(bounded.passages.first)
        XCTAssertLessThanOrEqual(excerpt.utf8.count, 24_000)
        XCTAssertFalse(excerpt.unicodeScalars.contains("\u{FFFD}"))
        XCTAssertTrue(bounded.partial)
        let emojiTail = String(repeating: "a", count: 23_999) + "🙂"
        let scalarCut = try ReferencePageTranscript.load([BoardBlock(kind: .text, text: emojiTail)], pages: .init(), index: 0)
        XCTAssertEqual(scalarCut.passages, [String(repeating: "a", count: 23_999)])
    }
}

extension NotebookMirrorTests {
    @MainActor
    func testReferenceCopiesOnlyOnePermittedDisplayedPassage() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BoardStore(url: directory.appending(path: "reference.mwpk"))
        let pages = NotePages(sheets: [.init(), .init()])
        let rect = CGRect(x: 0, y: 0, width: 200, height: 100)
        func pdf(_ title: String?, format: UIGraphicsPDFRendererFormat = .init()) -> Data {
            UIGraphicsPDFRenderer(bounds: rect, format: format).pdfData { output in
                output.beginPage()
                if let title {
                    (title as NSString).draw(at: CGPoint(x: 12, y: 22),
                                             withAttributes: [.font: UIFont.systemFont(ofSize: 15)])
                } else {
                    output.cgContext.fill(CGRect(x: 25, y: 25, width: 60, height: 40))
                }
            }
        }
        let restrictive = UIGraphicsPDFRendererFormat()
        restrictive.documentInfo = [kCGPDFContextOwnerPassword as String: "synthetic-fixture-owner",
                                     kCGPDFContextAllowsCopying as String: false]
        let denied = pdf("Protected passage", format: restrictive)
        let scan = pdf(nil)
        XCTAssertFalse(try Documents.document(denied).allowsCopying)
        XCTAssertEqual(try Documents.document(scan).page(at: 0)?.numberOfCharacters, 0)
        let top = pages.frame(1).minY
        let type = BoardBlock(kind: .text, frame: rect.offsetBy(dx: 20, dy: top + 20),
                              text: "Visible 離子 café")
        let earlier = BoardBlock(kind: .text, frame: rect.offsetBy(dx: 20, dy: 20), text: "Other sheet")
        let blocks: [BoardBlock] = [earlier, type, BoardBlock(kind: .pdf, frame: rect.offsetBy(dx: 20, dy: top + 135),
                                              data: pdf("Allowed PDF"), pdfSizes: [rect.size]),
                      BoardBlock(kind: .pdf, frame: rect.offsetBy(dx: 20, dy: top + 250),
                                 data: denied, pdfSizes: [rect.size]),
                      BoardBlock(kind: .pdf, frame: rect.offsetBy(dx: 20, dy: top + 365),
                                 data: scan, pdfSizes: [rect.size])]
        try store.save(Board(blocks: blocks, pages: pages), sharePDF: false)
        let before = try Data(contentsOf: store.url)
        let saved = try store.load()
        let savedPages = try XCTUnwrap(saved.pages)
        let renderer = NoteRenderer(saved, pages: savedPages)
        let visible = try ReferencePageTranscript.load(renderer.referenceBlocks(on: 1), pages: savedPages, index: 1)
        XCTAssertEqual(visible.passages, [type.text, "Allowed PDF"])
        XCTAssertTrue(visible.partial)

        let copy = ReferenceParagraphCopy()
        let page = copy.begin(page: 1)
        var writes: [String] = []
        func write(_ value: String) { writes.append(value) }
        XCTAssertTrue(copy.show(visible, for: page))
        XCTAssertTrue(writes.isEmpty, "Displaying the page must not copy.")
        XCTAssertTrue(copy.copy(0, displayed: type.text, for: page, currentPage: 1, windowActive: true, write: write))
        XCTAssertEqual(writes, [type.text])
        XCTAssertFalse(copy.copy(0, displayed: "Old same-page passage", for: page, currentPage: 1,
                                 windowActive: true, write: write))
        let equivalent = "Visible 離子 cafe\u{301}"
        XCTAssertEqual(equivalent, type.text)
        XCTAssertFalse(copy.copy(0, displayed: equivalent, for: page, currentPage: 1,
                                 windowActive: true, write: write))
        XCTAssertTrue(copy.copy(1, displayed: "Allowed PDF", for: page, currentPage: 1,
                                windowActive: true, write: write))
        XCTAssertFalse(copy.copy(2, displayed: "Protected passage", for: page, currentPage: 1,
                                 windowActive: true, write: write))
        XCTAssertFalse(copy.copy(-1, displayed: "Other sheet", for: page, currentPage: 1,
                                 windowActive: true, write: write))
        XCTAssertEqual(writes, [type.text, "Allowed PDF"])

        let rejectedIDs = Set(blocks.suffix(2).map(\.id))
        let rejected = try ReferencePageTranscript.load(renderer.referenceBlocks(on: 1).filter { rejectedIDs.contains($0.id) },
                                                        pages: savedPages, index: 1)
        XCTAssertTrue(rejected.passages.isEmpty)
        let withoutText = copy.begin(page: 1)
        XCTAssertTrue(copy.show(rejected, for: withoutText))
        XCTAssertFalse(copy.copy(0, displayed: "Protected passage", for: withoutText, currentPage: 1,
                                 windowActive: true, write: write))
        XCTAssertEqual(writes, [type.text, "Allowed PDF"])

        var long = type
        long.text = String(repeating: "a", count: 24_000) + "🙂"
        let limited = try ReferencePageTranscript.load([long], pages: savedPages, index: 1)
        let excerpt = try XCTUnwrap(limited.passages.first)
        XCTAssertTrue(limited.partial)
        XCTAssertEqual(excerpt.utf8.count, 24_000)
        let excerptTicket = copy.begin(page: 1)
        XCTAssertTrue(copy.show(limited, for: excerptTicket))
        XCTAssertFalse(copy.copy(0, displayed: long.text, for: excerptTicket, currentPage: 1,
                                 windowActive: true, write: write))
        XCTAssertTrue(copy.copy(0, displayed: excerpt, for: excerptTicket, currentPage: 1,
                                windowActive: true, write: write))
        XCTAssertEqual(writes, [type.text, "Allowed PDF", excerpt])
        XCTAssertEqual(try Data(contentsOf: store.url), before)
    }

    @MainActor
    func testReferenceCopyRejectsOldPageAndWindowTicketsUntilTheCurrentPassageIsShown() {
        let left = ReferenceParagraphCopy()
        let right = ReferenceParagraphCopy()
        let first = left.begin(page: 1)
        let other = right.begin(page: 1)
        var writes: [String] = []
        func write(_ value: String) { writes.append(value) }
        let one = ReferencePageTranscript(passages: ["First reference"])
        let two = ReferencePageTranscript(passages: ["Other window"])
        XCTAssertFalse(left.copy(0, displayed: "First reference", for: first, currentPage: 1, windowActive: true, write: write))
        XCTAssertTrue(left.show(one, for: first))
        XCTAssertTrue(right.show(two, for: other))
        XCTAssertFalse(right.copy(0, displayed: "First reference", for: first, currentPage: 1, windowActive: true, write: write))
        XCTAssertFalse(left.copy(0, displayed: "First reference", for: first, currentPage: nil, windowActive: true, write: write))
        XCTAssertFalse(left.copy(0, displayed: "First reference", for: first, currentPage: 0, windowActive: true, write: write))
        XCTAssertFalse(left.copy(0, displayed: "First reference", for: first, currentPage: 1, windowActive: false, write: write))
        left.revoke()
        XCTAssertFalse(left.copy(0, displayed: "First reference", for: first, currentPage: 1, windowActive: true, write: write))
        let reopened = left.begin(page: 1)
        XCTAssertNotEqual(reopened, first)
        XCTAssertFalse(left.show(one, for: first))
        XCTAssertFalse(left.copy(0, displayed: "New saved excerpt", for: reopened, currentPage: 1, windowActive: true, write: write))
        XCTAssertTrue(left.show(.init(passages: ["New saved excerpt"]), for: reopened))
        left.revoke(first)
        XCTAssertFalse(left.copy(0, displayed: "First reference", for: first, currentPage: 1, windowActive: true, write: write))
        XCTAssertFalse(left.copy(0, displayed: "First reference", for: reopened, currentPage: 1,
                                 windowActive: true, write: write))
        XCTAssertFalse(left.copy(0, displayed: "New saved excerpt", for: first, currentPage: 1,
                                 windowActive: true, write: write))
        XCTAssertTrue(left.copy(0, displayed: "New saved excerpt", for: reopened, currentPage: 1, windowActive: true, write: write))
        XCTAssertTrue(right.copy(0, displayed: "Other window", for: other, currentPage: 1, windowActive: true, write: write))
        XCTAssertEqual(writes, ["New saved excerpt", "Other window"])
    }
}
