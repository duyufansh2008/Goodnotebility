import XCTest
import SwiftUI
@testable import MilesWrite

extension SettingsTests {
    func testLandscapeKeyboardLeavesOneUsableStripForEveryDockEdge() {
        let window = CGRect(x: 30, y: 48, width: 1376, height: 1032)
        let visible = CGRect(origin: window.origin, size: CGSize(width: 1376, height: 492))
        let cases: [(CGRect, CGFloat)] = [(window, 540), (visible, 0), (visible, 540)]
        for (region, bottom) in cases {
            let edges = EdgeInsets(top: 24, leading: 0, bottom: bottom, trailing: 0)
            let insets = DeskLayout.controlInsets(window: window, region: region, edges: edges)
            for edge in ToolbarEdge.allCases {
                let desk = DeskLayout(size: window.size, insets: insets, edge: edge, paged: true)
                XCTAssertEqual(desk.safe.minY, 24)
                XCTAssertEqual(desk.safe.maxY, 492)
                XCTAssertTrue(desk.safe.contains(desk.dock))
                // Drag handle, three pen tools, and end padding must all fit.
                XCTAssertGreaterThanOrEqual(edge.horizontal ? desk.dock.width : desk.dock.height, 52 + 3 * 44)
            }
        }
    }

    @MainActor
    func testPDFPurposeExplainsOnlyTheUnexportedReservePage() {
        var pages = NotePages()
        XCTAssertEqual(FilePanelLayout.notebookPDFPurpose(pages), "用于交作业或分享，不含末尾预留页")
        pages.sheets = (1..<NotePages.limit).map { _ in NotePages.Sheet() }
        XCTAssertEqual(pages.count, NotePages.limit)
        XCTAssertEqual(FilePanelLayout.notebookPDFPurpose(pages), "用于交作业或分享，不含末尾预留页")
        pages.sheets.append(NotePages.Sheet())
        XCTAssertEqual(pages.count, NotePages.limit)
        XCTAssertEqual(FilePanelLayout.notebookPDFPurpose(pages), "用于交作业或分享")
    }

    @MainActor
    func testShelfReturnUsesNotebookIdentityAndNeverCrossesWorkspaceOrLock() {
        let place = ShelfNavigation()
        let guest = ShelfNavigation.Scope(workspace: "local", generation: 1)
        let other = ShelfNavigation.Scope(workspace: "account", generation: 2)
        let first = UUID(), saved = UUID()
        let visible: Set<UUID> = [first, saved]
        place.select("Science", in: guest)
        place.scrolled(to: saved, first: first, visible: visible, filter: "Science", in: guest, epoch: place.epoch)
        place.scrolled(to: nil, first: first, visible: visible, filter: "Science", in: guest, epoch: place.epoch)
        XCTAssertEqual(place.filter(in: guest), "Science")
        XCTAssertEqual(place.anchor(in: guest, visible: visible), saved)
        XCTAssertNil(place.anchor(in: guest, visible: [first])) // archived/moved while closed
        XCTAssertNil(place.filter(in: other))
        XCTAssertNil(place.anchor(in: nil, visible: visible))
        let scienceEpoch = place.epoch
        place.select("", in: guest) // Unfiled is distinct from All.
        XCTAssertEqual(place.filter(in: guest), "")
        place.select("Science", in: guest)
        place.scrolled(to: saved, first: first, visible: visible, filter: "Science", in: guest, epoch: scienceEpoch)
        XCTAssertNil(place.anchor(in: guest, visible: visible)) // old layout after A → B → A
        place.select("", in: guest)
        place.scrolled(to: saved, first: first, visible: visible, filter: "Science", in: guest, epoch: place.epoch)
        XCTAssertNil(place.anchor(in: guest, visible: visible))
        place.scrolled(to: saved, first: first, visible: visible, filter: "", in: guest, epoch: place.epoch)
        place.scrolled(to: first, first: first, visible: visible, filter: "", in: guest, epoch: place.epoch)
        XCTAssertNil(place.anchor(in: guest, visible: visible)) // preserve header at top
        let staleEpoch = place.epoch
        place.transition(to: nil)
        place.transition(to: guest)
        place.scrolled(to: saved, first: first, visible: visible, filter: nil, in: guest, epoch: staleEpoch)
        XCTAssertNil(place.anchor(in: guest, visible: visible))
        XCTAssertNil(place.filter(in: guest))
        place.select("Science", in: guest)
        place.transition(to: other)
        XCTAssertNil(place.filter(in: guest))
        XCTAssertNil(place.filter(in: other))
    }

    @MainActor
    func testShelfInventoryMatchesBookOrderCountsAndFilterValidityAfterEdits() {
        let notes2 = Notebook(id: UUID(), name: "同名笔记", filename: "first.mwpk", category: "课2")
        let unfiled = Notebook(id: UUID(), name: "同名笔记", filename: "second.mwpk")
        let notes10 = Notebook(id: UUID(), name: "课件", filename: "third.mwpk", category: "课10")
        let archived = Notebook(id: UUID(), name: "旧笔记", filename: "archive.mwpk", archived: true, category: "已归档")
        let legacyEmpty = Notebook(id: UUID(), name: "旧格式未分类", filename: "legacy.mwpk", category: "")
        var renamed = notes2
        renamed.name = "新标题"
        renamed.category = "课10"
        var moved = unfiled
        moved.category = "课2"

        let versions: [[Notebook]] = [
            [notes2, unfiled, notes10, archived], [archived, renamed, moved, notes10],
            [notes10, archived], [archived, unfiled], [legacyEmpty, archived, unfiled], [],
        ]
        let selections: [String?] = [nil, "", "课2", "课10", "已归档", "不存在"]
        for books in versions {
            let active = books.filter { !$0.archived }
            let categories = Set(active.compactMap(\.category)).sorted {
                $0.localizedStandardCompare($1) == .orderedAscending
            }
            for selection in selections {
                let inventory = ShelfInventory(books, selected: selection)
                let visible = active.filter { selection == nil || selection == ($0.category ?? "") }
                XCTAssertEqual(inventory.categories, categories)
                XCTAssertEqual(inventory.counts, Dictionary(grouping: active, by: { $0.category ?? "" }).mapValues { $0.count })
                XCTAssertEqual(inventory.total, active.count)
                XCTAssertEqual(inventory.visible, visible)
                XCTAssertEqual(inventory.visibleIDs, Set(visible.map(\.id)))
                if let selection {
                    XCTAssertEqual(ShelfInventory.canSelect(selection, in: books), !categories.isEmpty && !visible.isEmpty)
                }
            }
        }
    }

    func testPDFSelectionAndViewportFit() {
        let pdf = BoardBlock(kind: .pdf, title: "First", frame: CGRect(x: 0, y: 0, width: 600, height: 800))
        let second = BoardBlock(kind: .pdf, title: "Second")
        let image = BoardBlock(kind: .image)
        let documents = [pdf, second, image]
        XCTAssertNil(FilePanelLayout.selected([image], preferred: image.id))
        XCTAssertEqual(FilePanelLayout.selected(documents, preferred: pdf.id)?.id, pdf.id)
        XCTAssertEqual(FilePanelLayout.selected(documents, preferred: image.id)?.id, second.id)
        let viewport = CGSize(width: 412, height: 464)
        let target = FilePanelLayout.destination(item: pdf, viewport: viewport)
        XCTAssertEqual(target.scale, 0.5, accuracy: 0.001)
        XCTAssertEqual(target.center, CGPoint(x: 300, y: 400))
        var rotated = pdf
        rotated.rotation = .pi / 2
        let turned = FilePanelLayout.destination(item: rotated, viewport: viewport)
        XCTAssertEqual(turned.scale, 0.375, accuracy: 0.001)
        XCTAssertEqual(turned.center, target.center)
    }

    func testTutorDockUsesOnlyWindowGeometry() {
        for edge in ToolbarEdge.allCases {
            for size in [CGSize(width:390,height:750),CGSize(width:1194,height:834),CGSize(width:1024,height:1366)] {
                let desk = DeskLayout(size:size,insets:EdgeInsets(),edge:edge)
                let normal = desk.tutorPanel(wide:false)
                let wide = desk.tutorPanel(wide:true)
                XCTAssertTrue(desk.work.contains(normal))
                XCTAssertTrue(desk.work.contains(wide))
                XCTAssertFalse(desk.dock.intersects(normal))
                if edge == .right { XCTAssertEqual(desk.dock.minX-normal.maxX,10,accuracy:0.001) }
                if size.width > 900 {
                    XCTAssertGreaterThan(normal.width,448)
                    XCTAssertGreaterThan(normal.height,500)
                    XCTAssertGreaterThan(wide.width,normal.width)
                }
            }
        }
    }

    func testDeskFitsSmallWindowsAndLandscapeSafeAreas() {
        let windows: [(CGSize, EdgeInsets)] = [
            (CGSize(width: 320, height: 568), EdgeInsets()),
            (CGSize(width: 375, height: 667), EdgeInsets(top: 20, leading: 0, bottom: 0, trailing: 0)),
            (CGSize(width: 844, height: 390), EdgeInsets(top: 0, leading: 47, bottom: 21, trailing: 47)),
            (CGSize(width: 320, height: 380), EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0)),
            (CGSize(width: 1024, height: 768), EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0))
        ]
        for (size, insets) in windows {
            let layout = DeskLayout(size: size, insets: insets)
            XCTAssertTrue(layout.safe.contains(layout.dock))
            XCTAssertGreaterThanOrEqual(layout.step, 44)
            XCTAssertLessThanOrEqual(layout.step, 48)
            XCTAssertEqual(layout.scrolls, layout.safe.height < 624)
            XCTAssertGreaterThanOrEqual(layout.dock.minX - 10 - layout.panelWidth, layout.safe.minX)
            XCTAssertLessThanOrEqual(layout.boardPickerWidth + 52, layout.workWidth)
            let focused = DeskLayout(size: size, insets: insets, focused: true)
            XCTAssertLessThanOrEqual(focused.navigation.width, layout.workWidth)
            XCTAssertGreaterThanOrEqual(layout.footerWidth, 44)
        }
    }

    func testNavigationRemainsInSafeCornerWithEveryToolbarEdge() {
        // Split view, portrait phone, notched landscape phone, and full-screen iPad.
        let windows: [(CGSize, EdgeInsets)] = [
            (.init(width: 320, height: 380), .init(top: 24, leading: 0, bottom: 20, trailing: 0)),
            (.init(width: 390, height: 844), .init(top: 47, leading: 0, bottom: 34, trailing: 0)),
            (.init(width: 844, height: 390), .init(top: 0, leading: 47, bottom: 21, trailing: 47)),
            (.init(width: 1024, height: 1366), .init(top: 24, leading: 0, bottom: 20, trailing: 0))
        ]
        for (size, insets) in windows {
            for (paged, focused) in [(true, false), (false, false), (true, true)] {
                let initial = DeskLayout(size: size, insets: insets, paged: paged, focused: focused)
                XCTAssertEqual(initial.navigation.origin, CGPoint(x: max(14, insets.leading), y: max(12, insets.top)))
                for edge in ToolbarEdge.allCases {
                    let moved = DeskLayout(size: size, insets: insets, edge: edge, paged: paged, focused: focused)
                    XCTAssertEqual(moved.navigation, initial.navigation)
                    XCTAssertEqual(moved.boardPickerWidth, initial.boardPickerWidth)
                    XCTAssertFalse(moved.dock.intersects(moved.navigation))
                    XCTAssertTrue(moved.safe.contains(moved.navigation))
                    XCTAssertTrue(moved.safe.contains(moved.dock))
                    XCTAssertFalse(moved.dock.intersects(moved.work))
                    if !edge.horizontal {
                        let width = min(228, moved.panelWidth)
                        let origin = moved.panelOrigin(width: width, slot: 0)
                        let palette = CGRect(origin: origin, size: .init(width: width, height: moved.work.maxY - origin.y))
                        XCTAssertFalse(palette.intersects(moved.navigation))
                    }
                }
            }
        }
    }

    func testPagedActionsAndStepperStayClearOfTheBookPickerAndDock() {
        // Include the transition to a full notebook title (394 pt window).
        for width: CGFloat in [320, 375, 393, 394, 399, 400, 407, 408, 430, 744, 1024] {
            for edge in ToolbarEdge.allCases {
                let layout = DeskLayout(size: CGSize(width: width, height: 380),
                                        insets: EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0),
                                        edge: edge, paged: true)
                for rect in [layout.pageActions, layout.pageStepper] {
                    XCTAssertTrue(layout.work.contains(rect), "\(width) \(edge) \(rect)")
                    XCTAssertFalse(rect.intersects(layout.navigation))
                    XCTAssertFalse(rect.intersects(layout.dock))
                }
                XCTAssertFalse(layout.pageActions.intersects(layout.pageStepper))
                XCTAssertEqual(layout.pageStepper.height, 44 + 50 + 44)
                XCTAssertEqual(layout.pageActions.width, 2 * 44 + 4 + 6 + 44)
                if width >= 394 { XCTAssertGreaterThanOrEqual(layout.boardPickerWidth, 82) }
            }
        }
    }

    func testLandscapeColorShortcutsNeverPushExistingToolsOutOfView() {
        for height: CGFloat in [623, 624, 681, 682, 711, 712, 744, 755, 756, 769, 770, 813, 814, 820, 1024] {
            let safe = CGRect(x: 14, y: 24, width: 1338, height: height)
            for edge in ToolbarEdge.allCases {
                let layout = DeskLayout(safe: safe, edge: edge, paged: true, focused: false)
                XCTAssertEqual(layout.boardPickerWidth, 252)
                XCTAssertFalse(layout.navigation.intersects(layout.dock))
                XCTAssertFalse(layout.pageActions.intersects(layout.navigation))
                XCTAssertFalse(layout.pageActions.intersects(layout.dock))
                XCTAssertTrue(safe.contains(layout.dock))
                // The left rail starts below the 48 pt picker and its 10 pt clearance.
                let laneHeight = edge == .left ? height - 58 : height
                XCTAssertEqual(layout.scrolls, !edge.horizontal && laneHeight < 624)
                let expected = edge.horizontal || laneHeight >= 756 ? 3 : (laneHeight >= 712 ? 2 : 0)
                XCTAssertEqual(layout.quickInkCount, expected)
                XCTAssertGreaterThanOrEqual(layout.step, 44)
                if !layout.scrolls {
                    let length = edge.horizontal ? layout.dock.width : layout.dock.height
                    XCTAssertEqual(length, 52 + layout.step * CGFloat(13 + expected), accuracy: 0.01)
                }
            }
        }
        for width: CGFloat in [798, 820, 960, 1024, 1194] {
            let layout = DeskLayout(safe: CGRect(x: 0, y: 0, width: width, height: 744),
                                    edge: .top, paged: true, focused: false)
            XCTAssertFalse(layout.scrolls, "Do not trade a visible tool for a longer title")
            XCTAssertGreaterThanOrEqual(layout.boardPickerWidth, 112)
            XCTAssertFalse(layout.dock.intersects(layout.navigation))
        }
    }

    func testToolbarEdgesPreserveSpaceForControlsAndFlyouts() {
        let windows: [(CGSize, EdgeInsets)] = [
            (CGSize(width: 320, height: 568), EdgeInsets()),
            (CGSize(width: 568, height: 320), EdgeInsets()),
            (CGSize(width: 844, height: 390), EdgeInsets(top: 0, leading: 47, bottom: 21, trailing: 47)),
            (CGSize(width: 320, height: 380), EdgeInsets(top: 20, leading: 0, bottom: 20, trailing: 0)),
            (CGSize(width: 1024, height: 1366), EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0))
        ]
        for (size, insets) in windows {
            for edge in ToolbarEdge.allCases {
                let layout = DeskLayout(size: size, insets: insets, edge: edge)
                let frame = layout.dock, work = layout.work
                XCTAssertTrue(layout.safe.contains(frame))
                XCTAssertTrue(layout.safe.contains(work))
                XCTAssertFalse(work.intersects(frame))
                XCTAssertEqual(layout.nearest(to: CGPoint(x: frame.midX, y: frame.midY)), edge)
                XCTAssertGreaterThanOrEqual(layout.step, 44)
                XCTAssertGreaterThanOrEqual(layout.footerCenter - layout.footerWidth / 2, work.minX + 100)
                XCTAssertLessThanOrEqual(layout.footerCenter + layout.footerWidth / 2, work.maxX)
                for slot in Instrument.allCases.indices {
                    let origin = layout.panelOrigin(width: layout.panelWidth, slot: slot)
                    XCTAssertGreaterThanOrEqual(origin.x, work.minX)
                    XCTAssertLessThanOrEqual(origin.x + layout.panelWidth, work.maxX)
                    XCTAssertTrue((work.minY...work.maxY).contains(origin.y))
                }
            }
        }
    }

    @MainActor
    func testRemovalUndoBelongsToOneSceneWorkspaceAndExactRemoval() throws {
        let scene = ShelfNavigation(), secondWindow = ShelfNavigation()
        let a = ShelfNavigation.Scope(workspace: "fixture", generation: 1)
        let b = ShelfNavigation.Scope(workspace: "fixture", generation: 2)
        let dir = URL(fileURLWithPath: "/synthetic-notebook-shelf")
        let old = Notebook(id: UUID(), name: "A", filename: "a.mwpk", archived: true, directory: dir)
        let newer = Notebook(id: UUID(), name: "B", filename: "b.mwpk", archived: true, directory: dir)
        let shelf = [old, newer]
        scene.transition(to: a); secondWindow.transition(to: a)
        scene.recordRemoval(old, in: a)
        let stale = try XCTUnwrap(scene.recentRemoval)
        scene.recordRemoval(newer, in: a)
        let current = try XCTUnwrap(scene.recentRemoval)
        XCTAssertNil(scene.archivedItem(for: stale, in: a, directory: dir, books: shelf))
        XCTAssertNil(secondWindow.archivedItem(for: current, in: a, directory: dir, books: shelf))
        XCTAssertNil(scene.archivedItem(for: current, in: b, directory: dir, books: shelf))
        XCTAssertNil(scene.archivedItem(for: current, in: a, directory: dir.appendingPathComponent("Other"), books: shelf))
        XCTAssertEqual(scene.archivedItem(for: current, in: a, directory: dir, books: shelf)?.id, newer.id)
        var unarchived = newer
        unarchived.archived = false
        scene.invalidateRemoval(ifMissingFrom: [old, unarchived])
        scene.invalidateRemoval(ifMissingFrom: shelf)
        XCTAssertNil(scene.archivedItem(for: current, in: a, directory: dir, books: shelf))
        scene.recordRemoval(old, in: a)
        let beforeLock = try XCTUnwrap(scene.recentRemoval)
        scene.transition(to: nil); scene.transition(to: a)
        XCTAssertNil(scene.archivedItem(for: beforeLock, in: a, directory: dir, books: shelf))
    }
}
