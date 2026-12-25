import PDFKit
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension PencilTests {
    @MainActor
    func testLassoResizeReplacesOnlySelectedInkAndRoundTripsThroughHistoryAndDisk() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let marker = PKInk(.marker, color: .orange)
        var first = mark(CGPoint(x: 80, y: 80), marker, date: Date(timeIntervalSinceReferenceDate: 10), seed: 17)
        first.mask = UIBezierPath(rect: CGRect(x: 79, y: 75, width: 5, height: 10))
        var second = mark(CGPoint(x: 220, y: 180), marker, date: Date(timeIntervalSinceReferenceDate: 20), seed: 18)
        if #available(iOS 27.0, *) {
            first.renderGroupID = UUID()
            second.renderGroupID = first.renderGroupID
        }
        let store = BoardStore(url: url)
        try store.save(Board(drawing: PKDrawing(strokes: [first, second])))
        let c = makeBoard(url)
        c.instrument = .lasso
        let before = c.drawing
        guard before.strokes.count == 2 else { return XCTFail("Expected both marker strokes to reopen.") }
        XCTAssertNotNil(before.strokes.first?.mask)
        if #available(iOS 27.0, *) {
            let group = try XCTUnwrap(before.strokes[0].renderGroupID)
            XCTAssertEqual(before.strokes[1].renderGroupID, group)
        }
        let history = try XCTUnwrap(c.undoManager)
        history.removeAllActions()
        history.groupsByEvent = false
        lassoRectangle(c, CGRect(x: 70, y: 70, width: 30, height: 30))
        XCTAssertEqual(c.inkSelection?.strokes.map(\.randomSeed), [17])

        let scale = CGAffineTransform(translationX: 80, y: 80).scaledBy(x: 0.5, y: 0.5).translatedBy(x: -80, y: -80)
        var expected = before.strokes
        expected[0].transform = expected[0].transform.concatenating(scale)
        history.beginUndoGrouping()
        c.transformSelection(by: scale)
        history.endUndoGrouping()
        XCTAssertNil(c.inkSelection)
        let smaller = c.drawing
        XCTAssertEqual(smaller.strokes.count, 2)
        XCTAssertTrue(BoardStore.hasPrefix(smaller.strokes, PKDrawing(strokes: expected)))
        if #available(iOS 27.0, *) {
            XCTAssertNotEqual(smaller.strokes.first?.id, before.strokes.first?.id)
            XCTAssertEqual(smaller.strokes.last?.id, before.strokes.last?.id)
        }
        c.undo()
        XCTAssertFalse(history.canUndo)
        XCTAssertEqual(c.drawing.strokes.count, 2)
        XCTAssertTrue(BoardStore.hasPrefix(c.drawing.strokes, before))
        c.redo()
        XCTAssertEqual(c.drawing.strokes.count, 2)
        XCTAssertTrue(BoardStore.hasPrefix(c.drawing.strokes, smaller))
        c.save()
        XCTAssertEqual(c.status, .saved)
        let reopened = try store.load().drawing
        XCTAssertEqual(reopened.strokes.count, 2)
        XCTAssertTrue(BoardStore.hasPrefix(reopened.strokes, smaller))
    }

    @MainActor
    func testStraightLassoCrossesOnlyVisibleInkAndIgnoresTapAndErasedGap() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let c = makeBoard(url)
        c.instrument = .lasso
        let ink = PKInk(.pen, color: .black)
        let points = (0...4).map { index in
            PKStrokePoint(location: CGPoint(x: 10 + index * 25, y: 80), timeOffset: Double(index) * 0.01,
                          size: CGSize(width: 4, height: 4), opacity: 1, force: 0.7, azimuth: 0, altitude: 1)
        }
        let mask = UIBezierPath(rect: CGRect(x: 0, y: 70, width: 42, height: 20))
        mask.append(UIBezierPath(rect: CGRect(x: 78, y: 70, width: 42, height: 20)))
        let stroke = PKStroke(ink: ink, path: PKStrokePath(controlPoints: points, creationDate: Date()),
                              transform: .identity, mask: mask, randomSeed: 42)
        c.replaceInk(PKDrawing(strokes: [mark(CGPoint(x: 18, y: 58), ink), stroke]))
        let original = c.drawing
        XCTAssertEqual(try XCTUnwrap(original.strokes.last).visibleCenterline.count, 2)

        func sweep(_ points: [CGPoint]) {
            c.selectInk(points.map { InkSample(point: $0, time: 0, force: 0.5, altitude: 1, azimuth: 0, roll: 0) })
        }
        // The diagonal's bounding box also contains a second, untouched mark.
        sweep([CGPoint(x: 10, y: 100), CGPoint(x: 25, y: 85), CGPoint(x: 55, y: 55)])
        XCTAssertEqual(c.inkSelection?.strokes.map(\.randomSeed), [42])
        sweep([CGPoint(x: 60, y: 60), CGPoint(x: 60, y: 80), CGPoint(x: 60, y: 100)])
        XCTAssertNil(c.inkSelection)
        sweep([CGPoint(x: 92, y: 60), CGPoint(x: 92, y: 100)])
        XCTAssertEqual(c.inkSelection?.strokes.map(\.randomSeed), [42])
        sweep([CGPoint(x: 92, y: 80), CGPoint(x: 92, y: 80)])
        XCTAssertNil(c.inkSelection)
        sweep([CGPoint(x: 92, y: 79), CGPoint(x: 92, y: 80), CGPoint(x: 92, y: 81)])
        XCTAssertNil(c.inkSelection)
        sweep([CGPoint(x: 80, y: 80.1), CGPoint(x: 110, y: 80.1)])
        XCTAssertNil(c.inkSelection)
        lassoRectangle(c, CGRect(x: 10, y: 50, width: 20, height: 16))
        XCTAssertEqual(c.inkSelection?.strokes.map(\.randomSeed), [7])
        c.beginBoardZoom(at: CGPoint(x: 100, y: 100))
        XCTAssertTrue(c.zoomingBoard)
        sweep([CGPoint(x: 92, y: 60), CGPoint(x: 92, y: 100)])
        c.endBoardZoom()
        XCTAssertEqual(c.inkSelection?.strokes.map(\.randomSeed), [7])
        XCTAssertTrue(BoardStore.hasPrefix(c.drawing.strokes, original))
        XCTAssertEqual(c.drawing.strokes.count, original.strokes.count)
    }

    func testGridRejectsOffscreenInkAtOneHundredThousandStrokes() {
        var grid = InkGrid()
        for n in 0..<100_000 {
            grid.insert(CGRect(x: (n % 500) * 64 - 16000, y: (n / 500) * 64 - 6400, width: 50, height: 50))
        }
        let rect = CGRect(x: -384, y: -384, width: 768, height: 768)
        let visible = grid.visible(rect)
        XCTAssertEqual(visible.count, 144)
        XCTAssertEqual(visible.sorted(), visible)
        grid.insert(CGRect(x: -1e6, y: -1e6, width: 2e6, height: 2e6))
        XCTAssertEqual(grid.visible(rect).last, 100000)
        grid.pop()
        XCTAssertEqual(grid.visible(rect), visible)
    }

    @MainActor
    func testEqualDateAndSeedCannotDeleteAnotherStroke() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let c = makeBoard(url)
        let now = Date()
        let a = mark(CGPoint(x: 10, y: 10), PKInk(.pen, color: .black), date: now)
        let b = mark(CGPoint(x: 190, y: 190), PKInk(.pen, color: .black), date: now)
        c.replaceInk(PKDrawing(strokes: [a, b]))
        c.undoManager?.removeAllActions()
        c.selectInk([CGPoint.zero, CGPoint(x: 40, y: 0), CGPoint(x: 40, y: 40), CGPoint(x: 0, y: 40)].map {
            InkSample(point: $0, time: 0, force: 0.5, altitude: 1, azimuth: 0, roll: 0)
        })
        XCTAssertEqual(c.inkSelection?.strokes.count, 1)
        c.transformSelection(by: nil)
        XCTAssertEqual(c.drawing.strokes.count, 1)
        XCTAssertGreaterThan(c.drawing.bounds.minX, 100)
        c.undo()
        XCTAssertEqual(c.drawing.strokes.count, 2)
        c.redo()
        XCTAssertEqual(c.drawing.strokes.count, 1)
        c.instrument = .eraser
        c.tools.byStroke = true
        XCTAssertTrue(c.canvas.tool is PKEraserTool)
        c.save()
        XCTAssertEqual(try BoardStore(url: url).load().drawing.strokes.count, 1)
    }

    @MainActor
    func testIndexedLassoTracksWorldOriginNativeMovesAndOriginalColors() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let c = makeBoard(url)
        XCTAssertNotEqual(c.inkOrigin, .zero)
        c.paper = .dark
        let ink = PKInk(.pen, color: .black)
        let source = (0..<260).map { n in
            mark(CGPoint(x: 1000 + n * 30, y: 200), n == 0 ? PKInk(.pen, color: .red) : ink,
                 date: Date(timeIntervalSinceReferenceDate: Double(n)), seed: UInt32(n))
        }
        let selectedSeed: UInt32 = 123
        let slot = Int(selectedSeed)
        var initial = source
        initial[slot].transform = CGAffineTransform(translationX: -1070 - CGFloat(slot * 30), y: -300)
        c.replaceInk(PKDrawing(strokes: initial))
        c.go(to: CGPoint(x: 100, y: 0), animated: false)
        let polygon = [CGPoint(x: -80, y: -110), CGPoint(x: -50, y: -110),
                       CGPoint(x: -50, y: -90), CGPoint(x: -80, y: -90)].map {
            InkSample(point: $0, time: 0, force: 1, altitude: 1, azimuth: 0, roll: 0)
        }
        c.selectInk(polygon)
        let found = try XCTUnwrap(c.inkSelection?.strokes.first)
        XCTAssertEqual(found.randomSeed, selectedSeed)
        XCTAssertEqual(found.ink.color.inkHex, "#000000")
        XCTAssertLessThan(found.renderBounds.maxX, 0)
        let original = c.drawing.strokes
        let display = c.canvas.drawing.strokes
        XCTAssertTrue(c.visible.intersects(found.renderBounds), "Capture the selected ink, not an empty viewport.")
        XCTAssertEqual(original[slot].ink.color.inkHex, "#000000")
        XCTAssertEqual(display[slot].ink.color.inkHex.lowercased(), "#ffffff")
        XCTAssertEqual(display.first?.ink.color.inkHex.lowercased(), "#ff0000")
        _ = c.snapshot()

        // The canonical getter creates a new PKDrawing wrapper each time.
        // Compare the ordered native stroke content in both coordinate spaces.
        func assertSameInk(_ before: [PKStroke], _ after: [PKStroke]) {
            XCTAssertEqual(before.count, after.count)
            for (old, new) in zip(before, after) {
                XCTAssertEqual(new.randomSeed, old.randomSeed)
                XCTAssertEqual(new.ink.inkType, old.ink.inkType)
                XCTAssertEqual(new.ink.color.inkHex, old.ink.color.inkHex)
                XCTAssertEqual(new.ink.color.cgColor.alpha, old.ink.color.cgColor.alpha, accuracy: 0.0001)
                XCTAssertEqual(new.transform, old.transform)
                XCTAssertEqual(new.renderBounds, old.renderBounds)
                XCTAssertEqual(new.maskedPathRanges, old.maskedPathRanges)
                XCTAssertEqual(new.path.creationDate, old.path.creationDate)
                XCTAssertEqual(new.path.map(\.location), old.path.map(\.location))
                XCTAssertEqual(new.path.map(\.timeOffset), old.path.map(\.timeOffset))
                XCTAssertEqual(new.path.map(\.size), old.path.map(\.size))
            }
        }
        assertSameInk(original, c.drawing.strokes)
        assertSameInk(display, c.canvas.drawing.strokes)

        // The number of strokes and their dates stay unchanged; only the
        // native placement changes. Don't rely on a save/delegate callback.
        var live = c.canvas.drawing
        var moved = live.strokes[slot]
        moved.transform = moved.transform.concatenating(CGAffineTransform(translationX: 500, y: 0))
        live.strokes[slot] = moved
        c.canvas.drawing = live
        c.selectInk(polygon)
        XCTAssertNil(c.inkSelection)
    }

    // Timestamp/seed collisions intentionally span disjoint regions. Only
    // writer-certified native slots are identities; dates just resolve the
    // legacy persisted group relation.
    func testEditedPackedIndexMatchesNativeSlotOrderAndGroupExpansion() {
        let ink = PKInk(.pen, color: .black)
        let sharedDate = Date(timeIntervalSinceReferenceDate: 1)
        // Spatial traversal and native slot order intentionally differ.
        // Each position is shared by two strokes with distinct slots.
        let original = (0..<300).map { i in
            mark(CGPoint(x: (i * 137 % 150) * 40, y: 0), ink,
                 date: (i == 5 || i == 295) ? sharedDate : Date(timeIntervalSinceReferenceDate: Double(i + 10)))
        }
        let groups = [original[5].groupKey: "group"]
        var live = PKDrawing(strokes: original)
        let index = CanvasInkSpatialIndex(live, groups: groups)
        let removed = IndexSet([2, 4, 61, 130])
        var next = PKDrawing(strokes: original.enumerated().compactMap { removed.contains($0.offset) ? nil : $0.element })
        XCTAssertTrue(index.advance(from: live, to: next, edit: .remove(removed), groups: groups))
        live = next
        var copy = live.strokes
        copy[3].transform = CGAffineTransform(translationX: 500, y: 900)
        next = PKDrawing(strokes: copy)
        XCTAssertTrue(index.advance(from: live, to: next, edit: .replace(IndexSet(integer: 3)), groups: groups))
        live = next
        copy.append(mark(CGPoint(x: 18, y: 900), ink, date: sharedDate))
        next = PKDrawing(strokes: copy)
        XCTAssertTrue(index.advance(from: live, to: next, edit: .append(1), groups: groups))
        for rect in [original[5].renderBounds, copy[3].renderBounds,
                     CGRect(x: 0, y: -3, width: 200, height: 10),
                     CGRect(x: -20, y: 800, width: 650, height: 250),
                     CGRect(x: -100, y: -100, width: 10000, height: 1200)] {
            XCTAssertEqual(index.candidates(in: rect), copy.indices.filter { copy[$0].renderBounds.intersects(rect) })
        }
        var expanded = IndexSet()
        index.addMembers(of: ["group"], to: &expanded)
        XCTAssertEqual(expanded, IndexSet(copy.indices.filter { copy[$0].groupKey == original[5].groupKey }))
        // Same native count is not evidence that an external replacement was ours.
        var unrelated = next
        unrelated.strokes[0] = mark(CGPoint(x: -100, y: 0), ink)
        XCTAssertFalse(index.advance(from: unrelated, to: next, edit: .replace(IndexSet(integer: 0)), groups: groups))
    }

    func testRejectedInkOverlayBudgetLeavesCurrentSnapshotUsable() {
        let ink = PKInk(.pen, color: .black)
        let source = (0..<300).map { mark(CGPoint(x: $0 * 20, y: 0), ink) }
        let live = PKDrawing(strokes: source)
        let index = CanvasInkSpatialIndex(live, groups: [:])
        var copy = source
        let warm = IndexSet(integersIn: 0..<127)
        for slot in warm { copy[slot].transform = CGAffineTransform(translationX: 0, y: 700) }
        let patch = PKDrawing(strokes: copy)
        XCTAssertTrue(index.advance(from: live, to: patch, edit: .replace(warm), groups: [:]))
        for slot in 127..<129 { copy[slot].transform = CGAffineTransform(translationX: 0, y: 700) }
        XCTAssertFalse(index.advance(from: patch, to: PKDrawing(strokes: copy),
                                     edit: .replace(IndexSet(integersIn: 127..<129)), groups: [:]))
        XCTAssertEqual(index.source, patch)
        for rect in [CGRect(x: 0, y: 690, width: 5000, height: 30),
                     CGRect(x: 2500, y: -10, width: 150, height: 30)] {
            XCTAssertEqual(index.candidates(in: rect), patch.strokes.indices.filter {
                patch.strokes[$0].renderBounds.intersects(rect)
            })
        }
    }

    @MainActor
    func testWarmLassoGroupFollowsMoveUndoRedoAndKeepsDrawOrder() {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let c = makeBoard(url)
        let ink = PKInk(.pen, color: .black)
        let original = (0..<300).map { slot in
            let point = slot == 4 ? CGPoint(x: 90, y: 160) :
                slot == 271 ? CGPoint(x: 890, y: 160) :
                CGPoint(x: 100 + slot * 13, y: 850)
            return mark(point, ink, date: Date(timeIntervalSinceReferenceDate: Double(slot + 1)),
                        seed: UInt32(slot))
        }
        c.replaceInk(PKDrawing(strokes: original))
        lassoRectangle(c, CGRect(x: 70, y: 145, width: 860, height: 30))
        XCTAssertEqual(c.inkSelection?.strokes.map(\.randomSeed), [4, 271])
        c.groupInk(true)
        c.undoManager?.removeAllActions()
        let old = CGRect(x: 75, y: 145, width: 35, height: 30)
        let moved = old.offsetBy(dx: 25, dy: 170)
        lassoRectangle(c, old)
        XCTAssertEqual(c.inkSelection?.strokes.map(\.randomSeed), [4, 271])
        c.transformSelection(by: CGAffineTransform(translationX: 25, y: 170))
        XCTAssertEqual(c.drawing.strokes.map(\.randomSeed), original.map(\.randomSeed))
        lassoRectangle(c, old)
        XCTAssertNil(c.inkSelection)
        lassoRectangle(c, moved)
        XCTAssertEqual(c.inkSelection?.strokes.map(\.randomSeed), [4, 271])
        c.undo()
        lassoRectangle(c, old)
        XCTAssertEqual(c.inkSelection?.strokes.map(\.randomSeed), [4, 271])
        c.redo()
        lassoRectangle(c, moved)
        XCTAssertEqual(c.inkSelection?.strokes.map(\.randomSeed), [4, 271])
    }

    @MainActor
    func testDragOriginalFollowsCommittedOrderAndLiveDraftAfterMutations() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "drag-slots.mwpk")
        let items = (0..<36).map { BoardBlock(id: "item-\($0)", kind: .text, text: "row \($0)") }
        _ = try BoardStore(url: url).save(Board(blocks: items))
        let board = makeBoard(url)
        let last = try XCTUnwrap(items.last)
        var draft = last
        draft.title = "live"
        board.showRecordingDraft(draft)
        XCTAssertEqual(board.dragOriginal(for: last.id), last)
        board.change(items[0].id, to: nil)
        XCTAssertEqual(board.dragOriginal(for: last.id), last) // its old slot shifted
        var replacement = last
        replacement.title = "edited"
        board.change(last.id, to: replacement)
        XCTAssertEqual(board.dragOriginal(for: last.id), replacement)
        board.change(last.id, to: nil)
        XCTAssertEqual(board.dragOriginal(for: last.id), draft)
        board.showRecordingDraft(nil)
        XCTAssertNil(board.dragOriginal(for: last.id))
        board.change(last.id, to: last)
        XCTAssertEqual(board.dragOriginal(for: last.id), last)
    }

    func testPackedSpatialIndexMatchesLinearScanIncludingOversizedBounds() {
        var boxes = [CGRect]()
        for n in 0..<10_000 {
            boxes.append(CGRect(x: (n % 100) * 75 - 4000, y: (n / 100) * 54 - 2000,
                                width: n % 149 + 1, height: n % 107 + 1))
        }
        boxes.append(CGRect(x: -1e6, y: -1e6, width: 2e6, height: 2e6))
        let index = CanvasSpatialIndex(boxes)
        for query in [CGRect(x: -1200, y: 86, width: 768, height: 1060),
                      CGRect(x: -38, y: -54, width: 1, height: 1),
                      CGRect(x: 95000, y: 9200, width: 5000, height: 5000),
                      CGRect(x: -1e5, y: -1e5, width: 2e5, height: 2e5)] {
            XCTAssertEqual(index.candidates(in: query), boxes.indices.filter { boxes[$0].intersects(query) })
        }
        XCTAssertTrue(CanvasSpatialIndex([]).candidates(in: .zero).isEmpty)
    }
}
