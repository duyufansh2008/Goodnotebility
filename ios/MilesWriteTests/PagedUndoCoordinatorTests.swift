#if DEBUG
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

final class PagedUndoCoordinatorTests: XCTestCase {
    @MainActor
    private func visible(_ h: PagedUndoCoordinator, _ stage: PagedRevisionStage,
                         _ page: UUID) async throws -> PagedUndoCoordinator.Lease {
        let ticket = try h.prepare(page: page)
        let window = try await stage.window(revision: ticket.revision, active: page)
        return try h.activate(ticket, window: window)
    }

    @MainActor
    private func edit(_ pages: NotePages, _ page: Int, _ x: Int) -> PagedRevisionStage.InkAppend {
        let points = (0..<4).map { i in
            PKStrokePoint(location: CGPoint(x: CGFloat(x + i), y: pages.frame(page).minY + 100),
                          timeOffset: Double(i) / 120, size: CGSize(width: 3, height: 3),
                          opacity: 1, force: 0.6, azimuth: 0, altitude: .pi / 2)
        }
        let stroke = PKStroke(ink: PKInk(.pen, color: .blue),
                              path: PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: Double(x))),
                              transform: .identity, mask: nil, randomSeed: UInt32(x))
        return .init(sheet: pages.sheets[page].id, stroke: stroke)
    }

    @MainActor
    func testStaleWindowTicketReplayAndScopedLock() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        var pages = NotePages()
        pages.sheets = [.init(), .init()]
        let book = UUID(), page = pages.sheets[0].id
        let stage = try PagedRevisionStage(scratch: dir, book: book, workspace: "local")
        let other = try PagedRevisionStage(scratch: dir, book: book, workspace: "other")
        let bytes = try BoardStore.encode(Board(pages: pages))
        let start = try await stage.stage(complete: bytes, over: nil)
        let foreign = try await other.stage(complete: bytes, over: nil)
        let h = PagedUndoCoordinator(stage: stage, revision: start.receipt)
        let old = try h.prepare(page: page)
        let fresh = try h.prepare(page: page)
        let a = try await stage.window(revision: start.receipt, active: page)
        let b = try await other.window(revision: foreign.receipt, active: page)
        XCTAssertThrowsError(try h.activate(old, window: a))
        XCTAssertThrowsError(try h.activate(fresh, window: b))
        let current = try h.activate(fresh, window: a)
        XCTAssertThrowsError(try h.activate(fresh, window: a))
        do {
            _ = try await h.append([edit(pages, 1, 30)], using: current)
            XCTFail("Another page's stroke cannot be admitted")
        } catch PagedUndoCoordinator.Failure.stale {}
        XCTAssertFalse(h.canUndo)
        h.invalidate()
        XCTAssertThrowsError(try h.prepare(page: page))
        do {
            _ = try await h.append([edit(pages, 0, 31)], using: current)
            XCTFail("A lease from before locking must never write")
        } catch PagedUndoCoordinator.Failure.unavailable {}
    }

    @MainActor
    func testFailedCASPreservesBothDirectionsAndLastVisibleReceipt() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        var pages = NotePages()
        pages.sheets = [.init(), .init()]
        let stage = try PagedRevisionStage(scratch: dir, book: UUID(), workspace: "local")
        let start = try await stage.stage(complete: BoardStore.encode(Board(pages: pages)), over: nil)
        let h = PagedUndoCoordinator(stage: stage, revision: start.receipt)
        let a = pages.sheets[0].id, b = pages.sheets[1].id
        let l1 = try await visible(h, stage, a)
        _ = try await h.append([edit(pages, 0, 40)], using: l1)
        do {
            _ = try await h.append([edit(pages, 0, 40)], using: l1)
            XCTFail("Duplicate completion must not append or register a second group")
        } catch PagedUndoCoordinator.Failure.stale {}
        let l2 = try await visible(h, stage, b)
        _ = try await h.append([edit(pages, 1, 50)], using: l2)
        let l3 = try await visible(h, stage, a)
        let undone = try await h.undo(using: l3)
        let l4 = try await visible(h, stage, a)
        XCTAssertEqual(l4.revision, undone)
        XCTAssertEqual(h.undoPage, a)
        XCTAssertEqual(h.redoPage, b)
        let external = try await stage.appendInk([edit(pages, 1, 60)], over: undone)
        do {
            _ = try await h.redo(using: l4)
            XCTFail("Stale redo must not pop a native command")
        } catch NotebookChunkLab.Failure.changed {}
        do {
            _ = try await h.append([edit(pages, 0, 70)], using: l4)
            XCTFail("Uncommitted edit must not clear the redo branch")
        } catch NotebookChunkLab.Failure.changed {}
        XCTAssertEqual(h.undoPage, a)
        XCTAssertEqual(h.redoPage, b)
        let actual = try await stage.portable(external.receipt)
        XCTAssertEqual(try BoardStore.readBackup(actual).drawing.strokes.map { Int($0.path[0].location.x) }, [40, 60])
    }
}
#endif
