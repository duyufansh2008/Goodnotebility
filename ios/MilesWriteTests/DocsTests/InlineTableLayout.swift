import UIKit
import XCTest
@testable import MilesWrite

extension DocsTests {
    @MainActor
    func testInlineTableStaysInsideTheKeyboardAndToolFreeRegion() {
        let viewport = CGRect(x: -160, y: 80, width: 1200, height: 780)
        let block = CGRect(x: 420, y: 690, width: 480, height: 210)
        let wide = CGRect(x: 80, y: 20, width: 1230, height: 505)
        let frame = InlineSheet.editorFrame(block: block, viewport: viewport, zoom: 1, work: wide)
        XCTAssertEqual(frame.width, 710)
        XCTAssertEqual(frame.height, 420)
        XCTAssertEqual(frame.maxY, wide.maxY)
        XCTAssertEqual(frame.midX, block.midX - viewport.minX)
        for work in [wide, CGRect(x: 14, y: 78, width: 292, height: 240),
                     CGRect(x: 80, y: 12, width: 226, height: 272),
                     CGRect(x: 14, y: 12, width: 700, height: 184)] {
            for zoom: CGFloat in [0.125, 1, 8] {
                for rect in [block, block.offsetBy(dx: -1400, dy: -1000)] {
                    let panel = InlineSheet.editorFrame(block: rect, viewport: viewport, zoom: zoom, work: work)
                    XCTAssertTrue(work.contains(panel))
                    XCTAssertGreaterThanOrEqual(panel.height, min(work.height, 160))
                    if work.height >= 268 {
                        XCTAssertGreaterThanOrEqual(panel.minY, work.minY + (work.width < 248 ? 108 : 56))
                    }
                }
            }
        }
    }
}
