import PDFKit
import PencilKit
import XCTest
import UniformTypeIdentifiers
@testable import MilesWrite

extension DocsTests {
    func testRotatedContinuousPDFIncludesLastWidePageInSpatialIndex() throws {
        var file = BoardBlock(kind: .pdf, frame: CGRect(x: -400, y: 0, width: 200, height: 280), rotation: .pi / 3)
        file.pdfSizes = [CGSize(width: 200, height: 280), CGSize(width: 900, height: 1500)]
        let last = try XCTUnwrap(PDFPageStrip(file).pages.last)
        let point = CGPoint(x: last.rect.maxX - 1, y: last.rect.maxY - 1).applying(file.worldToPDF.inverted())
        XCTAssertFalse(file.frame.contains(point))
        let window = CGRect(origin: point, size: CGSize(width: 1, height: 1))
        XCTAssertEqual(CanvasSpatialIndex([file.canvasBounds]).candidates(in: window), [0])
    }

    func testPDFTileRefinementsKeepTheNewestTierWithoutDroppingAnotherVisibleTile() throws {
        var first = PDFTileRefinementSlot<Int>()
        var second = PDFTileRefinementSlot<Int>()
        let low = try XCTUnwrap(first.offer(128))
        let other = try XCTUnwrap(second.offer(2048))
        for tier in [256, 512, 1024, 512] { XCTAssertNil(first.offer(tier)) }
        let last = try XCTUnwrap(first.finish(low.ticket))
        XCTAssertEqual(last.request, 512) // Latest, not first or highest.
        XCTAssertEqual(other.request, 2048)
        XCTAssertNil(first.finish(low.ticket)) // A duplicate completion is stale.
        XCTAssertNil(first.finish(last.ticket))
        XCTAssertNil(second.finish(other.ticket))
        XCTAssertNotNil(second.offer(128))
    }

    func testPDFTileRefinementResetDoesNotDrainReplacementGeneration() throws {
        var slot = PDFTileRefinementSlot<Int>()
        let old = try XCTUnwrap(slot.offer(128))
        XCTAssertNil(slot.offer(256))
        slot.clear() // Removed or superseded by a new source or ink.
        let current = try XCTUnwrap(slot.offer(128))
        XCTAssertNil(slot.offer(2048))
        XCTAssertNil(slot.finish(old.ticket))
        let last = try XCTUnwrap(slot.finish(current.ticket))
        XCTAssertEqual(last.request, 2048)
        XCTAssertNil(slot.finish(last.ticket))
        slot.clear()
        XCTAssertNotNil(slot.offer(512))
    }

    func testPDFRasterIdleBurstUsesOneWorkerAndKeepsTheLatestDeadline() throws {
        var idle = PDFRasterIdleWindow()
        let now = ContinuousClock.now
        let first = try XCTUnwrap(idle.touch(at: now))
        XCTAssertEqual(first.first, now + .seconds(20))
        for step in 1...100 {
            XCTAssertNil(idle.touch(at: now + .milliseconds(step)))
        }
        let deadline = now + .milliseconds(20_100)
        XCTAssertEqual(idle.wake(first.ticket, at: first.first), .wait(deadline))
        XCTAssertEqual(idle.wake(first.ticket, at: deadline), .release)
    }

    func testPDFRasterIdleTrimRejectsOldWakeEvenIfNewAccessHasTheSameTime() throws {
        var idle = PDFRasterIdleWindow()
        let now = ContinuousClock.now
        let old = try XCTUnwrap(idle.touch(at: now))
        idle.clear()
        XCTAssertEqual(idle.wake(old.ticket, at: old.first), .stale)
        let next = try XCTUnwrap(idle.touch(at: now))
        XCTAssertNotEqual(old.ticket, next.ticket)
        XCTAssertEqual(idle.wake(old.ticket, at: old.first), .stale)
        XCTAssertEqual(idle.wake(next.ticket, at: next.first), .release)
    }

    func testPDFPageRasterLRUIncludesInkScaleAndCost() throws {
        let small = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { $0.fill(CGRect(x: 0, y: 0, width: 32, height: 32)) }
        let cg = try XCTUnwrap(small.cgImage)
        let cost = cg.height * cg.bytesPerRow
        var cache = PDFRasterCache(limit: cost * 2)
        cache.insert(small, page: 0, edge: 256, ink: nil)
        cache.insert(small, page: 1, edge: 256, ink: nil)
        XCTAssertNil(cache.image(page: 0, edge: 512, ink: nil))
        XCTAssertNil(cache.image(page: 0, edge: 256, ink: Data([1])))
        XCTAssertNotNil(cache.image(page: 0, edge: 256, ink: nil))
        cache.insert(small, page: 2, edge: 256, ink: nil)
        XCTAssertNil(cache.image(page: 1, edge: 256, ink: nil))
        XCTAssertNotNil(cache.image(page: 0, edge: 256, ink: nil))
        XCTAssertEqual(cache.cost, cost * 2)
        let doc = PDFRasterCache.Source(block: "a", bytes: Data([1]))
        let other = PDFRasterCache.Source(block: "b", bytes: Data([1]))
        cache.insert(small, page: 1, edge: 256, ink: nil, document: doc)
        XCTAssertNil(cache.image(page: 1, edge: 256, ink: nil, document: other))
        XCTAssertNotNil(cache.image(page: 1, edge: 256, ink: nil, document: doc))
    }

    @MainActor
    func testVisiblePDFLevelBorrowsOnlyTheBestMatchingRaster() throws {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8))
        let first = renderer.image { _ in }
        let second = renderer.image { _ in }
        let doc = PDFRasterCache.Source(block: "a", bytes: Data([1]))
        let revised = PDFRasterCache.Source(block: "a", bytes: Data([2]))
        let other = PDFRasterCache.Source(block: "b", bytes: Data([1]))
        let ink = Data([42])
        var cache = PDFRasterCache()
        cache.insert(second, page: 4, edge: 512, ink: ink, document: doc)
        cache.insert(first, page: 4, edge: 128, ink: ink, document: doc)
        let before = cache.cost
        let fallback = try XCTUnwrap(cache.visibleLevel(page: 4, edge: 2048, ink: ink, document: doc))
        XCTAssertEqual(fallback.edge, 512)
        XCTAssertTrue(fallback.image === second)
        XCTAssertTrue(cache.visibleLevel(page: 4, edge: 512, ink: ink, document: doc)?.image === second)
        XCTAssertTrue(cache.visibleLevel(page: 4, edge: 256, ink: ink, document: doc)?.image === first)
        XCTAssertNil(cache.visibleLevel(page: 4, edge: 64, ink: ink, document: doc))
        XCTAssertNil(cache.visibleLevel(page: 3, edge: 2048, ink: ink, document: doc))
        XCTAssertNil(cache.visibleLevel(page: 4, edge: 2048, ink: nil, document: doc))
        XCTAssertNil(cache.visibleLevel(page: 4, edge: 2048, ink: ink, document: revised))
        XCTAssertNil(cache.visibleLevel(page: 4, edge: 2048, ink: ink, document: other))
        XCTAssertNil(cache.image(page: 4, edge: 2048, ink: ink, document: doc))
        XCTAssertEqual(cache.cost, before)
    }

    @MainActor
    func testPDFTileSurvivesParserEvictionAndRejectsReplacedSource() async throws {
        let rect = CGRect(x: 0, y: 0, width: 128, height: 128)
        func leaf(_ id: String, _ color: UIColor) -> BoardBlock {
            let data = UIGraphicsPDFRenderer(bounds: rect).pdfData { target in
                target.beginPage()
                target.cgContext.setFillColor(color.cgColor)
                target.cgContext.fill(rect)
            }
            var file = BoardBlock(kind: .pdf, frame: rect, data: data, mode: "single")
            file.id = id
            return file
        }
        let worker = DocumentRasterizer()
        let first = leaf("first", .red)
        let initialImage = await worker.image(first, preferredEdge: 128)
        let initial = try XCTUnwrap(initialImage)
        _ = await worker.image(leaf("second", .green), preferredEdge: 128)
        _ = await worker.image(leaf("third", .yellow), preferredEdge: 128)
        let revisit = await worker.image(first, preferredEdge: 128)
        XCTAssertTrue(revisit === initial)
        let replacement = await worker.image(leaf("first", .blue), preferredEdge: 128)
        XCTAssertNotNil(replacement)
        XCTAssertFalse(replacement === initial)
        XCTAssertNotEqual(replacement?.pngData(), initial.pngData())
        await worker.releasePDF()
        let afterRelease = await worker.image(first, preferredEdge: 128)
        XCTAssertFalse(afterRelease === initial)
    }
}
