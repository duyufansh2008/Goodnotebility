import XCTest
import SwiftUI
@testable import MilesWrite

extension SettingsTests {
    func testCompactQuickColorFitsOnlyACompleteSpareSlotOnEveryDockEdge() {
        let cases: [(CGFloat, Int)] = [(624, 0), (667, 0), (668, 1), (711, 1), (712, 2), (755, 2), (756, 3)]
        for (axis, expected) in cases {
            for edge in ToolbarEdge.allCases {
                // For the left rail allow the existing 48pt header and 10pt
                // clearance. A wide top dock gives its title 252pt plus the
                // 52pt home section and 10pt clearance before its lane.
                let width: CGFloat = edge == .top ? axis + 314 : (edge == .bottom ? axis : 1338)
                let height: CGFloat = edge == .left ? axis + 58 : (edge == .right ? axis : 900)
                let safe = CGRect(x: 14, y: 24, width: width, height: height)
                let layout = DeskLayout(safe: safe, edge: edge, paged: true, focused: false)
                XCTAssertEqual(layout.quickInkCount, expected, "\(edge) \(axis)")
                XCTAssertFalse(layout.scrolls)
                XCTAssertGreaterThanOrEqual(layout.step, 44)
                XCTAssertTrue(safe.contains(layout.dock))
                XCTAssertFalse(layout.navigation.intersects(layout.dock))
                XCTAssertFalse(layout.work.intersects(layout.dock))
                let length = edge.horizontal ? layout.dock.width : layout.dock.height
                XCTAssertEqual(length, 52 + layout.step * CGFloat(13 + expected), accuracy: 0.01)
                XCTAssertLessThanOrEqual(length, axis + 0.01)
            }
        }
    }

    func testCompactQuickColorSwapsExistingPairAndKeepsResumeColor() {
        for tool in [Instrument.pen, .marker, .text] {
            for pin in ["", "red", "purple", "black", "unknown"] {
                let colors = BrushSwatch.quick(tool: tool, pinned: pin)
                let first = colors[0], second = colors[1], third = colors[2]
                func target(_ color: String, active: Bool = true) -> BrushSwatch {
                    DeskQuickInk.compactChoice(tool: tool, pinned: pin, currentHex: color, toolActive: active)
                }
                XCTAssertEqual(target(first.hex(for: tool).uppercased()), second)
                XCTAssertEqual(target(second.hex(for: tool)), first)
                XCTAssertEqual(target(third.hex(for: tool)), first)
                XCTAssertEqual(target("#123456"), first)
                // From the eraser or selection tool the same quick color can
                // restore the pen without overriding its existing color.
                XCTAssertEqual(target(first.hex(for: tool), active: false), first)
                XCTAssertEqual(target(second.hex(for: tool), active: false), second)
                XCTAssertEqual(target(third.hex(for: tool), active: false), third)
                XCTAssertEqual(target("#123456", active: false), first)
            }
        }
        XCTAssertEqual(DeskQuickInk.compactChoice(tool: .pen, pinned: "red", currentHex: "#000000", toolActive: true), .red)
        XCTAssertEqual(DeskQuickInk.compactChoice(tool: .marker, pinned: "red", currentHex: BrushSwatch.yellow.hex(for: .marker), toolActive: true), .green)
    }
}
