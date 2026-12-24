import SwiftUI
import XCTest
@testable import MilesWrite

extension SettingsTests {
    func testLassoGripKeepsItsCornerAndMovesOnlyTheConflictingActionBar() {
        let desk = DeskLayout(size: CGSize(width: 1194, height: 834), insets: EdgeInsets(), paged: true)
        let work = desk.work
        let center = CGPoint(x: work.midX, y: work.midY)
        let ordinary = desk.lassoControls(corner: center, paged: true)
        XCTAssertEqual(ordinary.bar.midY, work.maxY - 86)
        let hit = CGPoint(x: ordinary.bar.midX, y: ordinary.bar.midY)
        let moved = desk.lassoControls(corner: hit, paged: true)
        XCTAssertEqual(moved.handle.midX, hit.x)
        XCTAssertEqual(moved.handle.midY, hit.y)
        XCTAssertLessThanOrEqual(moved.bar.maxY + 8, moved.handle.minY)
        XCTAssertEqual(moved.bar.width, ordinary.bar.width)
    }

    func testLassoGripAndActionsStayClearOfTheDockAndHistoryAtEveryEdge() {
        let windows = [CGSize(width: 1376, height: 1032), CGSize(width: 1024, height: 768),
                       CGSize(width: 768, height: 1024), CGSize(width: 320, height: 380),
                       CGSize(width: 568, height: 320)]
        for size in windows {
            for edge in ToolbarEdge.allCases {
                for paged in [true, false] {
                    let desk = DeskLayout(size: size, insets: EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0),
                                          edge: edge, paged: paged)
                    let work = desk.work
                    for x in [work.minX - 20, work.midX, work.maxX + 20] {
                        for y in [work.minY, work.midY, work.maxY - 86, work.maxY + 20] {
                            let context = "\(size) \(edge) paged=\(paged) corner=\(x),\(y)"
                            let (handle, bar) = desk.lassoControls(corner: CGPoint(x: x, y: y), paged: paged)
                            XCTAssertEqual(handle.size, CGSize(width: 44, height: 44), context)
                            XCTAssertGreaterThanOrEqual(bar.width, 44, context)
                            XCTAssertGreaterThanOrEqual(bar.height, 50, context)
                            XCTAssertFalse(handle.insetBy(dx: -7, dy: -7).intersects(bar), context)
                            for rect in [handle, bar] {
                                XCTAssertTrue(work.contains(rect), context)
                                XCTAssertFalse(desk.dock.intersects(rect), context)
                                XCTAssertFalse(desk.navigation.intersects(rect), context)
                                XCTAssertLessThanOrEqual(rect.maxY, work.maxY - 48, context)
                                if paged {
                                    let actionsY = work.minY + (work.width < 248 ? 52 : 0)
                                    XCTAssertGreaterThanOrEqual(rect.minY, actionsY + 48, context)
                                } else if desk.compactHistory {
                                    XCTAssertLessThanOrEqual(rect.maxY, work.maxY - 104, context)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
