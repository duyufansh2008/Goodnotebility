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

// The reference scene is a read-only view of the saved book. Exercise that
// view's local page projection, without starting a network or cloud fixture.
extension NotebookMirrorTests {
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
