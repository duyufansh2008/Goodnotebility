import AVFoundation
import Combine
import CryptoKit
import Observation
import os
import XCTest
import PencilKit
import UIKit
import SQLite3
@testable import MilesWrite

final class BoardTests: XCTestCase {
    private var store: BoardStore!

    @MainActor
    func testOpeningWindowIsBoundedAndCannotReplaceTheCompleteNotebook() throws {
        var target = try XCTUnwrap(store)
        target.bookID = UUID()
        var pages = NotePages()
        pages.sheets = (0..<30).map { _ in NotePages.Sheet() }
        let objects = pages.sheets.indices.map { i in
            BoardBlock(kind: .text, frame: CGRect(x: 20, y: pages.frame(i).minY + 60, width: 180, height: 50),
                       text: "sheet-\(i)")
        }
        let book = Board(center: CGPoint(x: 384, y: pages.frame(12).midY), blocks: objects, pages: pages)
        let defaults = UserDefaults.standard, old = defaults.object(forKey: PagedOpening.flag)
        defer { if let old { defaults.set(old, forKey: PagedOpening.flag) }
                else { defaults.removeObject(forKey: PagedOpening.flag) } }
        defaults.set(true, forKey: PagedOpening.flag)
        let id = try target.save(book, sharePDF: false)
        let files = try target.journalFiles()
        let ticket = try XCTUnwrap(PagedOpening.ticket(store: target, files: files))
        let window = try PagedOpening.read(store: target, ticket: ticket, files: files)
        XCTAssertEqual(window.range, 11...13)
        let renderer = try XCTUnwrap(window.renderer())
        XCTAssertEqual(renderer.scene.blocks.map(\.id), [objects[11], objects[12], objects[13]].map(\.id))
        XCTAssertEqual(try target.load().blocks, objects)
        let portable = try BoardStore.encode(target.load())
        let dictionary = try XCTUnwrap(PropertyListSerialization.propertyList(from: portable, options: [], format: nil) as? [String: Any])
        XCTAssertNil(dictionary["openingPageWindow"])
        XCTAssertEqual(try BoardStore.readBackup(portable).blocks.map(\.id), objects.map(\.id))
        // A matching base plus a NEW viewport/ink suffix is a different revision.
        try target.saveSuffix([], zoom: 1, center: pages.frame(24).origin, base: id)
        XCTAssertNil(PagedOpening.ticket(store: target, files: try target.journalFiles()))
        XCTAssertThrowsError(try PagedOpening.read(store: target, ticket: ticket, files: files))
        XCTAssertEqual(try target.load().center, pages.frame(24).origin)
        XCTAssertNil(try PagedOpening.capture(Board()))
    }


    // A valid file receipt alone does not authorize a different owner, nor
    // can a partial/opening read be allowed to re-encode unrecognized fields.
    @MainActor
    func testOpeningReadPreservesOpaqueNonresidentDataAndRejectsOtherOwners() throws {
        var target = try XCTUnwrap(store)
        target.bookID = UUID()
        var pages = NotePages()
        pages.sheets = (0..<30).map { _ in .init() }
        let items = pages.sheets.indices.map { i in
            BoardBlock(kind: .text, frame: CGRect(x: 10, y: pages.frame(i).minY + 10, width: 100, height: 40),
                       text: String(i))
        }
        let defaults = UserDefaults.standard, old = defaults.object(forKey: PagedOpening.flag)
        defer {
            if let old { defaults.set(old, forKey: PagedOpening.flag) }
            else { defaults.removeObject(forKey: PagedOpening.flag) }
        }
        defaults.set(true, forKey: PagedOpening.flag)
        let id = try target.save(Board(center: CGPoint(x: 384, y: pages.frame(8).midY),
                                       blocks: items, pages: pages), sharePDF: false)
        let original = try Data(contentsOf: target.url)
        var root = try XCTUnwrap(PropertyListSerialization.propertyList(from: original, options: [], format: nil)
            as? [String: Any])
        var payloads = try XCTUnwrap(root["blocks"] as? [[String: Any]])
        let opaque = Data([0x69, 0xff, 0, 0x52])
        payloads[29]["futureBlockMetadata"] = opaque
        root["blocks"] = payloads
        root["futureNotebookMetadata"] = opaque
        let bytes = try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
        try bytes.write(to: target.url, options: .atomic)
        PagedOpening.remember(store: target, checkpoint: id, files: try target.journalFiles())
        let files = try target.journalFiles()
        let ticket = try XCTUnwrap(PagedOpening.ticket(store: target, files: files))
        let selected = try PagedOpening.read(store: target, ticket: ticket, files: files)
        XCTAssertEqual(selected.range, 7...9)
        XCTAssertEqual(try Data(contentsOf: target.url), bytes)

        // Simulate two logical owners referencing the same inode. The read
        // entry point must reject a replayed ticket, not just the hint lookup.
        var other = target
        other.bookID = UUID()
        XCTAssertEqual(try other.journalFiles(), files)
        XCTAssertThrowsError(try PagedOpening.read(store: other, ticket: ticket, files: files))
        XCTAssertEqual(try Data(contentsOf: target.url), bytes)

        let corruptProjection = Data([0x44, 0x45, 0x41, 0x44])
        root["openingPageWindow"] = corruptProjection
        let damaged = try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
        try damaged.write(to: target.url, options: .atomic)
        XCTAssertThrowsError(try PagedOpening.read(store: target, ticket: ticket, files: files))
        PagedOpening.remember(store: target, checkpoint: id, files: try target.journalFiles())
        let changed = try target.journalFiles()
        let current = try XCTUnwrap(PagedOpening.ticket(store: target, files: changed))
        XCTAssertThrowsError(try PagedOpening.read(store: target, ticket: current, files: changed))
        XCTAssertEqual(try target.load().blocks, items)  // canonical data remains readable
        XCTAssertEqual(try Data(contentsOf: target.url), damaged)
    }

    func testDryRunPagePartitionRetainsSourceOrderAndRejectsAmbiguousGeometry() throws {
        var pages = NotePages()
        pages.sheets = (0..<3).map { _ in .init() }
        func rect(_ page: Int) -> CGRect {
            CGRect(x: 15, y: pages.frame(page).midY, width: 44, height: 44)
        }
        let ink: [PagedOwnership.InkItem] = [
            .init(bounds: rect(1), key: "a"),
            .init(bounds: rect(0), key: "b"),
            .init(bounds: rect(1), key: "c"),
        ]
        let plan = try XCTUnwrap(PagedOwnership.plan(pages, ink: ink, groups: ["a": "inside", "c": "inside"],
                                                     blocks: [rect(2), rect(0)]))
        XCTAssertEqual(plan.sheets.map(\.id), pages.sheets.map(\.id))
        XCTAssertEqual(plan.sheets.map(\.ink), [[1], [0, 2], []])
        XCTAssertEqual(plan.sheets.map(\.blocks), [[1], [], [0]])
        let values = ["a", "b", "c"]
        let reverseReads = plan.sheets.reversed().map {
            PagedOwnership.Slice(ranks: $0.ink, items: $0.ink.map { values[$0] })
        }
        XCTAssertEqual(PagedOwnership.restoreOrder(reverseReads, count: values.count), values)
        XCTAssertNil(PagedOwnership.restoreOrder([.init(ranks: [0, 0], items: ["a", "b"])], count: 2))
        XCTAssertNil(PagedOwnership.restoreOrder([.init(ranks: [1], items: ["b"])], count: 2))
        XCTAssertNil(PagedOwnership.plan(pages, ink: ink, groups: ["a": "cross", "b": "cross"], blocks: []))
        XCTAssertNil(PagedOwnership.plan(pages, ink: ink, groups: ["missing": "unknown"], blocks: []))
        XCTAssertNil(PagedOwnership.plan(pages, ink: ink, groups: [:], blocks: [rect(3)])) // reserve
        let border = CGRect(x: 20, y: pages.frame(0).maxY - 1, width: 120, height: 32)
        XCTAssertNil(PagedOwnership.plan(pages, ink: ink, groups: [:], blocks: [border]))
        XCTAssertNil(PagedOwnership.plan(pages, ink: [.init(bounds: border, key: "cross")], groups: [:], blocks: []))
    }

    #if DEBUG
    @MainActor
    func testPagedHandoffRejectsSameNoteFromAnotherScratchAndStaleHead() async throws {
        let fm = FileManager.default
        let roots = (0..<2).map { _ in fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true) }
        for root in roots { try fm.createDirectory(at: root, withIntermediateDirectories: false) }
        defer { for root in roots { try? fm.removeItem(at: root) } }
        let book = UUID(), pages = NotePages()
        let seed = try BoardStore.encode(Board(pages: pages))
        let first = try PagedRevisionStage(scratch: roots[0], book: book, workspace: "local")
        let separate = try PagedRevisionStage(scratch: roots[1], book: book, workspace: "local")
        let one = try await first.stage(complete: seed, over: nil).receipt
        let two = try await separate.stage(complete: seed, over: nil).receipt
        XCTAssertNotEqual(one, two)
        let newerCopy = try await separate.restore(two, over: two)
        XCTAssertFalse(newerCopy.isLaterInSameStage(than: one))
        do {
            _ = try await first.completeHandoff(expecting: two, page: pages.sheets[0].id)
            XCTFail("Equal bytes and revision numbers do not grant stage authority")
        } catch NotebookChunkLab.Failure.changed { }
        let updated = try await first.restore(one, over: one)
        XCTAssertTrue(updated.isLaterInSameStage(than: one))
        do {
            _ = try await first.completeHandoff(expecting: one, page: pages.sheets[0].id)
            XCTFail("Do not return a historical revision as a current editor handoff")
        } catch NotebookChunkLab.Failure.changed { }
        let verified = try await first.completeHandoff(expecting: updated, page: pages.sheets[0].id)
        XCTAssertEqual(verified.archive.revision, updated)
        XCTAssertEqual(verified.active.id, pages.sheets[0].id)
    }

    @MainActor
    func testPagedRecoveryUsesIndependentAnchorAndCurrentWholeArchive() async throws {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: scratch) }
        let book = UUID(), scope = "synthetic"
        var pages = NotePages()
        pages.sheets = (0..<8).map { _ in .init() }
        var board = Board(blocks: [1, 6].map { index in
            .init(kind: .text, frame: CGRect(x: 16, y: pages.frame(index).minY + 36, width: 96, height: 28),
                  text: "sheet-\(index)")
        }, pages: pages)
        let seed = try BoardStore.encode(board)
        let writer = try PagedRevisionStage(scratch: scratch, book: book, workspace: scope)
        let first = try await writer.stage(complete: seed, over: nil)
        board.blocks[0].text = "later"
        let next = try await writer.stage(complete: BoardStore.encode(board), over: first.receipt)
        let reopened = try PagedRevisionStage(scratch: scratch, book: book, workspace: scope)
        let window = try await reopened.window(revision: next.receipt, active: pages.sheets[5].id)
        XCTAssertEqual(window.sheets.map(\.index), [4,5,6])
        let recovered = try await reopened.recover(anchoredTo: seed)
        XCTAssertEqual(recovered.revision, next.receipt)
        XCTAssertEqual(try BoardStore.readBackup(recovered.bytes).blocks, board.blocks)
        let historical = try await reopened.completeArchive(at: first.receipt)
        XCTAssertEqual(try BoardStore.readBackup(historical.bytes).blocks[0].text, "sheet-1")
        let current = try await reopened.currentArchive(expecting: next.receipt)
        XCTAssertEqual(current.revision, next.receipt)
        do { _ = try await reopened.currentArchive(expecting: first.receipt); XCTFail("stale head") }
        catch NotebookChunkLab.Failure.changed { }
        do { _ = try await reopened.recover(anchoredTo: Data([0])); XCTFail("wrong independent anchor") }
        catch NotebookChunkLab.Failure.changed { }
        let other = try PagedRevisionStage(scratch: scratch, book: book, workspace: "other")
        let before = try fm.contentsOfDirectory(atPath: scratch.path).sorted()
        do { _ = try await other.recover(anchoredTo: seed); XCTFail("cannot recover another scope") }
        catch { }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: scratch.path).sorted(), before)
    }

    @MainActor
    func testPagedStageColdWindowPinnedExportsAndMonotonicUndo() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let bookID = UUID()
        let a = try PagedRevisionStage(scratch: scratch, book: bookID, workspace: "local")
        let b = try PagedRevisionStage(scratch: scratch, book: bookID, workspace: "local")
        var pages = NotePages()
        pages.sheets = (0..<8).map { _ in .init() }
        var board = Board(blocks: [6, 1, 3, 1].enumerated().map { slot, i in
            .init(kind: .text, frame: CGRect(x: 20, y: pages.frame(i).minY + 50, width: 100, height: 40),
                  text: "slot-\(slot)")
        }, pages: pages)
        let first = try await a.stage(complete: BoardStore.encode(board), over: nil)
        let region = try await b.window(revision: first.receipt, active: pages.sheets[1].id)
        XCTAssertEqual(region.sheets.map(\.id), Array(pages.sheets.prefix(3)).map(\.id))
        XCTAssertEqual(region.sheets[1].blocks.map(\.text), ["slot-1", "slot-3"])
        XCTAssertFalse(region.sheets.flatMap(\.blocks).contains(where: { $0.text == "slot-0" }))

        board.blocks[1].text = "edited"
        board.blocks[2].text = "joint edit on another sheet"
        let next = try await b.stage(complete: BoardStore.encode(board), over: first.receipt)
        let edited = try await a.portable(next.receipt)
        XCTAssertEqual(try BoardStore.readBackup(edited).blocks, board.blocks)
        let prior = try await a.portable(first.receipt)
        XCTAssertEqual(try BoardStore.readBackup(prior).blocks.map(\.text), (0..<4).map { "slot-\($0)" })

        let undone = try await b.restore(first.receipt, over: next.receipt)
        XCTAssertNotEqual(undone, first.receipt)
        do {
            _ = try await a.restore(next.receipt, over: first.receipt)
            XCTFail("An old writer must fail even when undo restored the identical root")
        } catch NotebookChunkLab.Failure.changed { }
        let redone = try await a.restore(next.receipt, over: undone)
        let finalExport = try await b.portable(redone)
        XCTAssertEqual(try BoardStore.readBackup(finalExport).blocks, board.blocks)
        let other = try PagedRevisionStage(scratch: scratch, book: bookID, workspace: "different")
        _ = try await other.stage(complete: BoardStore.encode(board), over: nil)
        do {
            _ = try await other.portable(first.receipt)
            XCTFail("A stage for another workspace must not admit this receipt")
        } catch NotebookChunkLab.Failure.changed { }
    }

    @MainActor
    func testPagedStageAtomicInkAppendKeepsInterleavedRanksAndRejectsWrongSheet() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let stage = try PagedRevisionStage(scratch: scratch, book: UUID(), workspace: "local")
        var pages = NotePages()
        pages.sheets = (0..<5).map { _ in .init() }
        let initial = try await stage.stage(complete: BoardStore.encode(Board(pages: pages)), over: nil)
        func stroke(_ x: Int, _ sheet: Int) -> PKStroke {
            let points = (0..<5).map { j in
                PKStrokePoint(location: CGPoint(x: CGFloat(x+j), y: pages.frame(sheet).minY + 80),
                              timeOffset: Double(j)/120, size: .init(width: 3, height: 3),
                              opacity: 1, force: 0.6, azimuth: 0, altitude: .pi/2)
            }
            return PKStroke(ink: PKInk(.pen, color: .blue),
                            path: PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: Double(x))),
                            transform: .identity, mask: nil, randomSeed: UInt32(x))
        }
        let values = [stroke(20, 4), stroke(30, 1), stroke(40, 4)]
        let edits = zip([4, 1, 4], values).map { i, item in
            PagedRevisionStage.InkAppend(sheet: pages.sheets[i].id, stroke: item)
        }
        let committed = try await stage.appendInk(edits, over: initial.receipt)
        XCTAssertEqual(committed.newPageBlobs, 2)
        let bytes = try await stage.portable(committed.receipt)
        let full = try BoardStore.readBackup(bytes)
        XCTAssertEqual(full.drawing.strokes.map { Int($0.path[0].location.x) }, [20, 30, 40])
        do {
            _ = try await stage.appendInk([.init(sheet: pages.sheets[1].id, stroke: values[0])], over: committed.receipt)
            XCTFail("A stroke from another sheet must not be committed")
        } catch NotebookChunkLab.Failure.unsupported { }
        let reverted = try await stage.restore(initial.receipt, over: committed.receipt)
        let empty = try await stage.portable(reverted)
        XCTAssertTrue(try BoardStore.readBackup(empty).drawing.strokes.isEmpty)
    }

    @MainActor
    func testPagedNativeSurfaceRejectsEraseAndLateEventsWithoutDiscardingInk() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let stage = try PagedRevisionStage(scratch: scratch, book: UUID(), workspace: "local")
        var pages = NotePages()
        pages.sheets = (0..<3).map { _ in .init() }
        func ink(_ x: Int) -> PKStroke {
            let points = (0..<8).map { i in
                PKStrokePoint(location: CGPoint(x: CGFloat(x+i), y: 120), timeOffset: Double(i)/120,
                              size: CGSize(width: 3, height: 3), opacity: 1, force: 0.6, azimuth: 0, altitude: .pi/2)
            }
            return PKStroke(ink: PKInk(.pen, color: .blue), path: PKStrokePath(controlPoints: points,
                            creationDate: Date(timeIntervalSince1970: Double(x))), mask: nil, randomSeed: UInt32(x))
        }
        let id = pages.sheets[0].id
        let first = try await stage.stage(complete: BoardStore.encode(Board(pages: pages)), over: nil)
        let initial = try await stage.window(revision: first.receipt, active: id)
        let native = PKCanvasView(frame: CGRect(x: 0, y: 0, width: 768, height: 1086))
        native.drawing = try XCTUnwrap(initial.sheets.first(where: { $0.id == id })).drawing
        let gate = try XCTUnwrap(PagedNativeInkGate.bind(native, to: initial))
        let a = ink(30), b = ink(50)
        native.drawing = PKDrawing(strokes: [a, b])
        guard case .append(let edits) = gate.classify(native, current: first.receipt, active: id) else {
            return XCTFail("A verified append from the bound sheet should be staged")
        }
        let committed = try await stage.appendInk(edits, over: first.receipt)
        let saved = try await stage.window(revision: committed.receipt, active: id)
        native.drawing = try XCTUnwrap(saved.sheets.first(where: { $0.id == id })).drawing
        let now = try XCTUnwrap(PagedNativeInkGate.bind(native, to: saved))
        // Synthesize post-eraser native output. This is not a hardware gesture test.
        native.drawing = PKDrawing(strokes: [b])
        guard case .needsCompleteEditor = now.classify(native, current: committed.receipt, active: id),
              case .needsCompleteEditor = gate.classify(native, current: committed.receipt, active: id),
              case .needsCompleteEditor = now.classify(native, current: committed.receipt, active: pages.sheets[2].id),
              case .needsCompleteEditor = now.classify(PKCanvasView(), current: committed.receipt, active: id)
        else { return XCTFail("Reject destructive, wrong-surface, wrong-page and obsolete changes") }
        XCTAssertEqual(native.drawing.strokes.count, 1) // never silently reverse the student's edit
        let bytes = try await stage.portable(committed.receipt)
        XCTAssertEqual(try BoardStore.readBackup(bytes).drawing.strokes.count, 2) // never overwrite the saved version
    }

    private func requireSupportedPagedFixture(_ bytes: Data, file: StaticString = #filePath, line: UInt = #line) throws {
        switch try BoardStore.portablePagePreflight(bytes) {
        case .success: return
        case .failure(let rejection):
            // These two tests create their archives above; never record raw
            // archive data, text, UUIDs, or PKDrawing payloads in XCTest logs.
            let read = try BoardStore.readBackup(bytes)
            let normalized = try BoardStore.encode(read)
            func plist(_ value: Data) throws -> [String: Any] {
                try XCTUnwrap(PropertyListSerialization.propertyList(from: value, options: [], format: nil)
                    as? [String: Any])
            }
            let raw = try plist(bytes), roundTrip = try plist(normalized)
            let before = raw["strokes"] as? Data, after = roundTrip["strokes"] as? Data
            let updated = Set(raw.keys).union(roundTrip.keys).sorted().filter { key in
                guard key != "strokes" else { return false }
                return !NSDictionary(dictionary: ["d": raw[key] ?? NSNull()])
                    .isEqual(NSDictionary(dictionary: ["d": roundTrip[key] ?? NSNull()]))
            }
            let again = read.drawing.dataRepresentation()
            let firstDiff = zip(before ?? Data(), after ?? Data()).enumerated().first(where: { $0.element.0 != $0.element.1 })?.offset
            let possible = read.pages.map { pages in
                read.drawing.strokes.enumerated().compactMap { offset, stroke in
                    pages.ownedSheetIndex(for: stroke.renderBounds) == nil ? offset : nil
                }
            } ?? []
            XCTFail("Synthetic v4 paging refused: \(rejection.rawValue); version \(raw["version"] as? Int ?? -1); "
                + "sheets \(read.pages?.sheets.count ?? 0); "
                + "strokes \(read.drawing.strokes.count); unowned strokes \(possible); "
                + "metadata keys changed \(updated); native bytes \(before?.count ?? -1) / \(after?.count ?? -1); "
                + "first difference \(firstDiff ?? -1); repeat encoder same bytes \(after == again)",
                file: file, line: line)
            throw rejection
        }
    }

    private struct SyntheticStagedHandoff {
        let receipt: PagedRevisionStage.Receipt
        // Non-nil only after the strict path independently rejected the original
        // and the stable test artifact after full reconstruction.
        let rejectedWritableFixture: Data?
    }

    @MainActor
    private func stageSyntheticHandoff(_ original: Data, in stage: PagedRevisionStage,
                                       file: StaticString = #filePath, line: UInt = #line)
        async throws -> SyntheticStagedHandoff {
        var fixture = original, originalWasOpaque = false
        switch try BoardStore.portablePagePreflight(original) {
        case .success: break
        case .failure(.opaqueInkRoundTrip):
            originalWasOpaque = true
            // This is a separate test artifact. A customer's opaque archive
            // cannot be silently normalized, and strict admission must reject it.
            do {
                _ = try await stage.stage(complete: original, over: nil)
                XCTFail("Strict stage accepted the nonstable original native bytes", file: file, line: line)
                throw NotebookChunkLab.Failure.invalid
            } catch NotebookChunkLab.Failure.unsupported { }
            let sourceBoard = try BoardStore.readBackup(original)
            func metadata(_ value: Data) throws -> NSDictionary {
                var root = try XCTUnwrap(PropertyListSerialization.propertyList(from: value, options: [], format: nil)
                    as? [String: Any])
                root.removeValue(forKey: "strokes")
                return NSDictionary(dictionary: root)
            }
            let sourceMetadata = try metadata(original)
            for _ in 0..<3 {
                fixture = try BoardStore.encode(BoardStore.readBackup(fixture))
                let normalizedBoard = try BoardStore.readBackup(fixture)
                let normalizedInk = normalizedBoard.drawing.strokes
                guard try sourceMetadata.isEqual(metadata(fixture)),
                      normalizedInk.count == sourceBoard.drawing.strokes.count,
                      BoardStore.hasPrefix(normalizedInk, sourceBoard.drawing)
                else {
                    XCTFail("Synthetic normalization changed recognized drawing fields or metadata", file: file, line: line)
                    throw NotebookChunkLab.Failure.invalid
                }
                if case .success = try BoardStore.portablePagePreflight(fixture) { break }
            }
        case .failure(let rejection): throw rejection
        }
        try requireSupportedPagedFixture(fixture, file: file, line: line)
        do {
            let writable = try await stage.stage(complete: fixture, over: nil)
            return SyntheticStagedHandoff(receipt: writable.receipt, rejectedWritableFixture: nil)
        } catch NotebookChunkLab.Failure.invalid where originalWasOpaque {
            print("PR119-COMPAT: strict writable assembly rejected; checking only exact read-only fallback and complete-editor handoff")
            let retained = try await stage.retainReadOnlyArchive(complete: original)
            return SyntheticStagedHandoff(receipt: retained.receipt, rejectedWritableFixture: fixture)
        } catch {
            XCTFail("Unexpected strict staging error on a synthetic fixture: \(error)", file: file, line: line)
            throw error
        }
    }

    @MainActor
    func testCompleteHandoffRejectsColdPayloadChangedAtTheSameReceipt() async throws {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: scratch) }
        var pages = NotePages()
        pages.sheets = (0..<7).map { _ in .init() }
        let active = pages.sheets[0].id
        let cold = BoardBlock(kind: .text, frame: CGRect(x: 20, y: pages.frame(6).minY + 36, width: 180, height: 48),
                              text: "still required when not visible")
        let seed = try BoardStore.encode(Board(blocks: [cold], pages: pages))
        let stage = try PagedRevisionStage(scratch: scratch, book: UUID(), workspace: "synthetic")
        let staged = try await stageSyntheticHandoff(seed, in: stage)
        let initialHandoff = try await stage.completeHandoff(expecting: staged.receipt, page: active)
        if staged.rejectedWritableFixture != nil { XCTAssertEqual(initialHandoff.archive.bytes, seed) }
        let initialWindow = try await stage.window(revision: staged.receipt, active: active)
        XCTAssertEqual(initialWindow.sheets.map(\.index), [0, 1])
        XCTAssertEqual(initialWindow.allowsStagedWrites, staged.rejectedWritableFixture == nil)
        let folders = try fm.contentsOfDirectory(at: scratch, includingPropertiesForKeys: nil)
        let file = try XCTUnwrap(folders.first).appendingPathComponent("chunks.sqlite")
        func corruptOnlyCold() throws {
            var handle: OpaquePointer?
            XCTAssertEqual(sqlite3_open_v2(file.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW, nil), SQLITE_OK)
            let db = try XCTUnwrap(handle)
            defer { sqlite3_close(db) }
            let raw: Data = try {
                var stmt: OpaquePointer?
                XCTAssertEqual(sqlite3_prepare_v2(db, """
                    SELECT payload FROM chunk WHERE key=(SELECT manifest FROM revision ORDER BY serial DESC LIMIT 1)
                    """, -1, &stmt, nil), SQLITE_OK)
                let query = try XCTUnwrap(stmt)
                defer { sqlite3_finalize(query) }
                XCTAssertEqual(sqlite3_step(query), SQLITE_ROW)
                let bytes = try XCTUnwrap(sqlite3_column_blob(query, 0))
                return Data(bytes: bytes, count: Int(sqlite3_column_bytes(query, 0)))
            }()
            let root = try XCTUnwrap(PropertyListSerialization.propertyList(from: raw, options: [], format: nil)
                as? [String: Any])
            let rows = try XCTUnwrap(root["pages"] as? [[String: Any]])
            let coldRow = try XCTUnwrap(rows.last)
            let id = try XCTUnwrap(coldRow["content"] as? String)
            var stmt: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(db, "UPDATE chunk SET payload = zeroblob(length(payload)) WHERE key=?",
                                             -1, &stmt, nil), SQLITE_OK)
            let update = try XCTUnwrap(stmt)
            defer { sqlite3_finalize(update) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            XCTAssertEqual(sqlite3_bind_text(update, 1, id, -1, transient), SQLITE_OK)
            XCTAssertEqual(sqlite3_step(update), SQLITE_DONE)
            XCTAssertEqual(sqlite3_changes(db), 1)
        }
        try corruptOnlyCold()
        if staged.rejectedWritableFixture != nil {
            do {
                _ = try await stage.window(revision: staged.receipt, active: active)
                XCTFail("Read-only fallback must authenticate the cold content even on a new window request")
            } catch NotebookChunkLab.Failure.database { }
        }
        do {
            _ = try await stage.completeHandoff(expecting: staged.receipt, page: active)
            XCTFail("A healthy active window or an earlier successful read cannot stand in for a cold hash")
        } catch NotebookChunkLab.Failure.database { }
    }

    @MainActor
    func testVerifiedCompleteHandoffUsesExistingNativePageCommandAndUndoOnACopy() async throws {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: scratch) }
        var pages = NotePages()
        pages.sheets = (0..<7).map { _ in .init() }
        let active = pages.sheets[1].id
        let cold = BoardBlock(kind: .text,
                              frame: CGRect(x: 24, y: pages.frame(6).minY + 84, width: 150, height: 64),
                              text: "keep the cold sheet")
        func stroke(x: Int, page: Int) -> PKStroke {
            let y = pages.frame(page).minY + 80
            let inputs = (0..<8).map { i in
                PKStrokePoint(location: CGPoint(x: CGFloat(x+i), y: y), timeOffset: Double(i)/120,
                              size: CGSize(width: 3, height: 3), opacity: 1, force: 0.6, azimuth: 0, altitude: .pi/2)
            }
            return PKStroke(ink: PKInk(.pen, color: .blue), path: PKStrokePath(controlPoints: inputs,
                            creationDate: Date(timeIntervalSince1970: Double(x))), mask: nil, randomSeed: UInt32(x))
        }
        let initial = Board(drawing: PKDrawing(strokes: [stroke(x: 30, page: 6), stroke(x: 60, page: 1)]),
                            center: CGPoint(x: 384, y: pages.frame(1).midY), blocks: [cold], pages: pages)
        let original = try BoardStore.encode(initial)
        let canonical = scratch.appendingPathComponent("Original.mwpk")
        try original.write(to: canonical, options: .atomic)
        let stage = try PagedRevisionStage(scratch: scratch, book: UUID(), workspace: "synthetic")
        let staged = try await stageSyntheticHandoff(original, in: stage)
        let handoff = try await stage.completeHandoff(expecting: staged.receipt, page: active)
        XCTAssertEqual(handoff.active.drawing.strokes.count, 1)
        XCTAssertTrue(handoff.active.blocks.isEmpty)
        if let rejected = staged.rejectedWritableFixture {
            XCTAssertEqual(handoff.archive.bytes, original)
            let window = try await stage.window(revision: staged.receipt, active: active)
            XCTAssertFalse(window.allowsStagedWrites)
            let native = PKCanvasView()
            native.drawing = handoff.active.drawing
            XCTAssertNil(PagedNativeInkGate.bind(native, to: window))
            let history = PagedUndoCoordinator(stage: stage, revision: staged.receipt)
            let ticket = try history.prepare(page: active)
            XCTAssertThrowsError(try history.activate(ticket, window: window))
            let existingStroke = try XCTUnwrap(handoff.active.drawing.strokes.first)
            do {
                _ = try await stage.appendInk([.init(sheet: active, stroke: existingStroke)], over: staged.receipt)
                XCTFail("A read-only receipt cannot authorize append even on a valid page")
            } catch NotebookChunkLab.Failure.unsupported { }
            do {
                _ = try await stage.restore(staged.receipt, over: staged.receipt)
                XCTFail("Read-only receipt cannot authorize staged undo or redo")
            } catch NotebookChunkLab.Failure.unsupported { }
            do {
                _ = try await stage.stage(complete: rejected, over: staged.receipt)
                XCTFail("Valid preflight must not promote an existing read-only root")
            } catch NotebookChunkLab.Failure.unsupported { }
        }
        // A closed, test-only boundary: the normal CanvasController receives
        // the proven COMPLETE bytes on an isolated copy, not the active sheet.
        let copy = BoardStore(url: scratch.appendingPathComponent("NativeEditorCopy.mwpk"))
        try handoff.archive.bytes.write(to: copy.url, options: .atomic)
        let locked = CanvasController(store: copy, openingOwnerGeneration: { nil })
        locked.view.frame = CGRect(x: 0, y: 0, width: 800, height: 640)
        locked.view.setNeedsLayout()
        locked.view.layoutIfNeeded()
        locked.restore()
        XCTAssertFalse(locked.ready)
        locked.save()
        XCTAssertEqual(try Data(contentsOf: copy.url), handoff.archive.bytes)

        let editor = CanvasController(store: copy, openingOwnerGeneration: { 1 })
        editor.view.frame = CGRect(x: 0, y: 0, width: 800, height: 640)
        editor.view.setNeedsLayout()
        editor.view.layoutIfNeeded()
        if !editor.ready { editor.restore() }
        XCTAssertTrue(editor.ready)
        XCTAssertEqual(editor.blocks, [cold])
        let history = try XCTUnwrap(editor.undoManager)
        history.groupsByEvent = false
        let lastSheet = try XCTUnwrap(pages.sheets.last)
        let reordered = [lastSheet] + Array(pages.sheets.dropLast())
        history.beginUndoGrouping()
        // The exact app command used by page controls, not the staging undo model.
        editor.editPages(reordered, focus: 0)
        history.endUndoGrouping()
        XCTAssertTrue(history.canUndo)
        XCTAssertEqual(editor.pages?.sheets.map(\.id), reordered.map(\.id))
        XCTAssertEqual(editor.blocks.first?.frame.minY, 84)
        editor.undo()
        XCTAssertEqual(editor.pages, pages)
        XCTAssertEqual(editor.blocks, [cold])
        XCTAssertTrue(history.canRedo)
        editor.redo()
        editor.save()
        XCTAssertEqual(editor.status, .saved)
        let persisted = try copy.load()
        XCTAssertEqual(persisted.pages?.sheets.map(\.id), reordered.map(\.id))
        XCTAssertEqual(persisted.blocks.first?.frame.minY, 84)
        let ranks = persisted.drawing.strokes.compactMap { s in s.path.first.map { $0.location.applying(s.transform) } }
        XCTAssertEqual(ranks.map { Int($0.x) }, [30, 60])
        let savedPages = try XCTUnwrap(persisted.pages)
        XCTAssertEqual(ranks.map { savedPages.index($0.y) }, [0, 2])
        XCTAssertEqual(try Data(contentsOf: canonical), original)
        let stageOriginal = try await stage.currentArchive(expecting: staged.receipt)
        XCTAssertEqual(try BoardStore.readBackup(stageOriginal.bytes).pages, pages)
    }

    @MainActor
    func testPagedTrialCanvasHandoffKeepsColdContentAcrossCommitUndoAndReopen() async throws {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: scratch) }
        let book = UUID(), scope = "probe"
        var pages = NotePages()
        pages.sheets = (0..<9).map { _ in .init() }
        let active = pages.sheets[2].id
        let cold = BoardBlock(kind: .text,
                              frame: CGRect(x: 24, y: pages.frame(8).minY + 10, width: 180, height: 40),
                              text: "cold anchor")
        let seed = try BoardStore.encode(Board(blocks: [cold], pages: pages))
        let authority = scratch.appendingPathComponent("Original.mwpk")
        try seed.write(to: authority, options: .atomic)
        let stage = try PagedRevisionStage(scratch: scratch, book: book, workspace: scope)
        let first = try await stage.stage(complete: seed, over: nil)
        let history = PagedUndoCoordinator(stage: stage, revision: first.receipt)
        let requested = try history.prepare(page: active)
        let prepared = try await stage.window(revision: requested.revision, active: active)
        let lease = try history.activate(requested, window: prepared)
        XCTAssertFalse(prepared.sheets.flatMap(\.blocks).contains { $0.id == cold.id })

        let probe = PagedCanvasGestureGate(frame: CGRect(x: 0, y: 0, width: 768, height: 1086))
        probe.tool = PKInkingTool(.pen, color: .blue, width: 3)
        probe.drawing = try XCTUnwrap(prepared.sheets.first { $0.id == active }).drawing
        let pinned = PagedCanvasGestureGate.Scope(revision: prepared.revision, page: active)
        let admitted = probe.arm(prepared, current: { pinned })
        if probe.drawingGestureRecognizer.view !== probe {
            XCTAssertFalse(admitted, "Do not attach to an SDK-managed child recognizer")
            throw XCTSkip("This OS did not put the native recognizer on the trial canvas")
        }
        XCTAssertTrue(admitted)
        let y = pages.frame(2).minY + 80
        XCTAssertTrue(probe.admitContact(at: CGPoint(x: 30 * probe.zoomScale, y: y * probe.zoomScale)))
        probe.requestCompleteEditor()
        probe.nativeContactEnded(probe)
        guard case .waitingForNativeInk = probe.pending() else { return XCTFail("End alone is not saved ink") }
        let points = (0..<8).map { i in
            PKStrokePoint(location: CGPoint(x: CGFloat(30+i), y: y), timeOffset: Double(i)/120,
                          size: CGSize(width: 3, height: 3), opacity: 1, force: 0.6, azimuth: 0, altitude: .pi/2)
        }
        let stroke = PKStroke(ink: PKInk(.pen, color: .blue), path: PKStrokePath(controlPoints: points,
                             creationDate: Date(timeIntervalSince1970: 25)), mask: nil, randomSeed: 73)
        probe.drawing = PKDrawing(strokes: [stroke])
        guard case .inspect(let seal, let changes) = probe.prepareHandoff() else {
            return XCTFail("Settled ink must be a candidate")
        }
        let justBeforeCommit = probe.drawing.dataRepresentation()
        let committed = try await history.append(changes, using: lease)
        let verified = try await stage.completeHandoff(expecting: committed, page: active)
        // A valid receipt plus an exact cold-aware readback is necessary, not just didEnd.
        XCTAssertTrue(probe.confirmsHandoff(seal, committed: committed, verified: verified))
        XCTAssertFalse(probe.confirmsHandoff(seal, committed: first.receipt, verified: verified))
        XCTAssertEqual(probe.drawing.dataRepresentation(), justBeforeCommit)
        // Simulate a late native mutation at the handoff boundary. It must be
        // retained by the probe; the earlier commit cannot authorize unload.
        probe.drawing = PKDrawing(strokes: [stroke, stroke])
        let changedOnScreen = probe.drawing.dataRepresentation()
        XCTAssertFalse(probe.confirmsHandoff(seal, committed: committed, verified: verified))
        XCTAssertEqual(probe.drawing.dataRepresentation(), changedOnScreen)

        let otherTicket = try history.prepare(page: pages.sheets[7].id)
        let otherWindow = try await stage.window(revision: otherTicket.revision, active: pages.sheets[7].id)
        let elsewhere = try history.activate(otherTicket, window: otherWindow)
        let previous = try await history.undo(using: elsewhere)
        let undone = try await stage.currentArchive(expecting: previous)
        XCTAssertEqual(try BoardStore.readBackup(undone.bytes).blocks, [cold])
        XCTAssertTrue(try BoardStore.readBackup(undone.bytes).drawing.strokes.isEmpty)

        let again = try history.prepare(page: pages.sheets[7].id)
        let refreshed = try await stage.window(revision: again.revision, active: pages.sheets[7].id)
        let redoLease = try history.activate(again, window: refreshed)
        let redone = try await history.redo(using: redoLease)
        XCTAssertNotEqual(redone, committed) // same content, new revision identity
        let reopened = try PagedRevisionStage(scratch: scratch, book: book, workspace: scope)
        let recovered = try await reopened.recover(anchoredTo: Data(contentsOf: authority))
        XCTAssertEqual(recovered.revision, redone)
        let output = try BoardStore.readBackup(recovered.bytes)
        XCTAssertEqual(output.blocks, [cold])
        XCTAssertEqual(output.drawing.strokes.count, 1)
        XCTAssertEqual(try Data(contentsOf: authority), seed)
    }

    #endif

    func testOpeningSnapshotSeparatesRevisionChangeFromStableCorruptOrMissingData() throws {
        var revision = 1
        let snapshot = try PagedOpening.stableSnapshot(observe: { revision }, read: { "whole snapshot" })
        XCTAssertEqual(snapshot.0, "whole snapshot")
        XCTAssertEqual(snapshot.1, 1)

        XCTAssertThrowsError(try PagedOpening.stableSnapshot(observe: { revision }, read: {
            revision += 1
            return "too old to install"
        })) { XCTAssertTrue($0 is BoardStore.SaveConflict) }

        let corrupt = CocoaError(.fileReadCorruptFile), missing = CocoaError(.fileReadNoSuchFile)
        for error in [corrupt, missing] {
            XCTAssertThrowsError(try PagedOpening.stableSnapshot(observe: { revision }, read: { () throws -> String in
                throw error
            })) { XCTAssertEqual(($0 as? CocoaError)?.code, error.code) }
        }
        // If both happen, check the NEW snapshot, never the superseded one.
        // A real corruption error on the replacement will still be reported.
        XCTAssertThrowsError(try PagedOpening.stableSnapshot(observe: { revision }, read: { () throws -> String in
            revision += 1
            throw corrupt
        })) { XCTAssertTrue($0 is BoardStore.SaveConflict) }

        var budget = PagedOpening.CompleteReadBudget()
        XCTAssertFalse(budget.retry(after: corrupt))
        XCTAssertFalse(budget.retry(after: missing))
        XCTAssertFalse(budget.retry(after: CancellationError()))
        XCTAssertTrue(budget.retry(after: BoardStore.SaveConflict()))
        XCTAssertTrue(budget.retry(after: BoardStore.SaveConflict()))
        XCTAssertFalse(budget.retry(after: BoardStore.SaveConflict()))
    }

    func testOpeningWindowDoesNotPaintPartialViewportOrTreatReservedSheetAsWritable() {
        var pages = NotePages()
        pages.sheets = (0..<6).map { _ in .init() }
        let y = pages.frame(2).minY
        let inside = CGRect(x: 10, y: y + 30, width: 400, height: 500)
        XCTAssertEqual(pages.ownedSheetIndex(for: inside), 2)
        XCTAssertEqual(pages.coveredOpeningSheets(in: inside, resident: 1...3), [2])
        let wide = pages.frame(1).union(pages.frame(4))
        XCTAssertNil(pages.coveredOpeningSheets(in: wide, resident: 1...3))
        XCTAssertNil(pages.coveredOpeningSheets(in: wide, resident: 3...5))
        XCTAssertEqual(pages.coveredOpeningSheets(in: wide, resident: 1...4), [1, 2, 3, 4])
        let gutter = CGRect(x: 20, y: pages.frame(2).maxY + 2, width: 20, height: 4)
        XCTAssertNil(pages.ownedSheetIndex(for: gutter))
        XCTAssertNil(pages.coveredOpeningSheets(in: gutter, resident: 1...3))
        XCTAssertNil(pages.ownedSheetIndex(for: pages.frame(6).insetBy(dx: 40, dy: 40)))
        XCTAssertNil(pages.ownedSheetIndex(for: inside.offsetBy(dx: -11, dy: 0)))
    }

    @MainActor
    func testSharedV5AndColdPDFContinueThroughUntouchedCompleteEditorPath() throws {
        var target = try XCTUnwrap(store)
        target.bookID = UUID()
        let fm = FileManager.default
        try fm.createDirectory(at: target.assetFolder, withIntermediateDirectories: true)
        var pages = NotePages()
        pages.sheets = (0..<30).map { _ in .init() }
        let paper = CGRect(x: 0, y: 0, width: 200, height: 300)
        let data = UIGraphicsPDFRenderer(bounds: paper).pdfData { context in
            context.beginPage()
            ("cold PDF" as NSString).draw(at: CGPoint(x: 20, y: 20), withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
        }
        let id = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let asset = target.assetFolder.appendingPathComponent(id)
        try data.write(to: asset, options: .atomic)
        let rect = paper.offsetBy(dx: 20, dy: pages.frame(29).minY + 40)
        let pdf = BoardBlock(kind: .pdf, frame: rect, data: data)
        let v4 = try BoardStore.encode(Board(center: CGPoint(x: 384, y: 500), blocks: [pdf], pages: pages))
        var v5 = try XCTUnwrap(PropertyListSerialization.propertyList(from: v4, options: [], format: nil)
            as? [String: Any])
        var blocks = try XCTUnwrap(v5["blocks"] as? [[String: Any]])
        blocks[0].removeValue(forKey: "data")
        v5["blocks"] = blocks
        v5["version"] = 5
        v5["assets"] = [pdf.id: id]
        let root = try PropertyListSerialization.data(fromPropertyList: v5, format: .binary, options: 0)
        try root.write(to: target.url, options: .atomic)

        XCTAssertNil(try BoardStore.inspectPortablePageOwnership(root))
        XCTAssertNil(try BoardStore.inspectPortablePageOwnership(v4))
        let loaded = try target.load()
        XCTAssertTrue(loaded.hasSharedAssets)
        XCTAssertEqual(loaded.pages, pages)
        XCTAssertEqual(loaded.blocks.first?.id, pdf.id)
        XCTAssertEqual(loaded.blocks.first?.data, data)
        XCTAssertEqual(try BoardStore.readBackup(BoardStore.encode(loaded)).blocks.first?.data, data)
        XCTAssertEqual(try Data(contentsOf: target.url), root)
        XCTAssertEqual(try Data(contentsOf: asset), data)
    }

    func testDryRunPortablePagePartitionDoesNotAdmitLossyOrPrivateData() throws {
        var pages = NotePages()
        pages.sheets = (0..<3).map { _ in .init() }
        let content = Board(blocks: [.init(kind: .text, frame: .init(x: 20, y: 80, width: 150, height: 44),
                                           text: "keep")], pages: pages)
        let portable = try BoardStore.encode(content)
        let model = try XCTUnwrap(BoardStore.inspectPortablePageOwnership(portable))
        XCTAssertEqual(model.sheets[0].blocks, [0])
        let raw = try XCTUnwrap(PropertyListSerialization.propertyList(from: portable, options: [], format: nil)
            as? [String: Any])
        func encode(_ root: [String: Any]) throws -> Data {
            try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
        }
        var changed = raw
        changed["futureNotebookField"] = Data([0xff, 0x00])
        XCTAssertNil(try BoardStore.inspectPortablePageOwnership(encode(changed)))
        changed = raw
        var blocks = try XCTUnwrap(changed["blocks"] as? [[String: Any]])
        blocks[0]["futureBlockField"] = "don't strip me"
        changed["blocks"] = blocks
        XCTAssertNil(try BoardStore.inspectPortablePageOwnership(encode(changed)))
        changed = raw
        changed["baseline"] = UUID().uuidString
        XCTAssertNil(try BoardStore.inspectPortablePageOwnership(encode(changed)))
        XCTAssertNil(try BoardStore.inspectPortablePageOwnership(BoardStore.encode(Board())))
    }

    func testInstalledSpeechPackChecksAllBytesAndRechecksTheNamedFile() throws {
        let fm = FileManager.default, root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let pack = root.appending(path: XASRModelFile.directory)
        try fm.createDirectory(at: pack, withIntermediateDirectories: true)
        let asset = XASRModelFile(name: "encoder.int8.onnx", support: root)
        let target = pack.appending(path: asset.name)
        // Independent, precomputed SHA-256 for repeated 0xad at a buffer boundary.
        let cases = [(262_143, "b35b23d1e87799e2565f27ba40f60cc3558aea55343823ae5c11214c39d146e6"),
                     (262_144, "53a503d93dcde338b2aa4bdac848b04e7a04b7d7c2c24f891ac637fbd5529236"),
                     (262_145, "4a14bec2b97cf038d521950d3f1701997555d5f291602ae733f1f6c228015a16")]
        for (size, digest) in cases {
            let data = Data(repeating: 0xad, count: size)
            try data.write(to: target, options: .atomic)
            let version = try XCTUnwrap(asset.verified(bytes: size, digest: digest))
            XCTAssertTrue(asset.stillNames(version))
            XCTAssertNil(try asset.verified(bytes: size + 1, digest: digest))
            try data.write(to: target, options: .atomic)
            XCTAssertFalse(asset.stillNames(version)) // Same contents, new inode.
            var damaged = data
            damaged[size - 1] ^= 1
            try damaged.write(to: target)
            XCTAssertNil(try asset.verified(bytes: size, digest: digest))
        }
        let (size, digest) = cases[0]
        let other = root.appending(path: "other.onnx")
        try Data(repeating: 0xad, count: size).write(to: other)
        try fm.removeItem(at: target)
        try fm.createSymbolicLink(at: target, withDestinationURL: other)
        XCTAssertNil(try asset.verified(bytes: size, digest: digest))
        try fm.removeItem(at: target)
        try fm.moveItem(at: other, to: target)
        let moved = root.appending(path: "moved-pack")
        try fm.moveItem(at: pack, to: moved)
        try fm.createSymbolicLink(at: pack, withDestinationURL: moved)
        XCTAssertNil(try asset.verified(bytes: size, digest: digest))
    }

    func testSilenceScanKeepsFirstAudiblePeakAtEveryBlockBoundary() {
        func scalar(_ peaks: [UInt8], _ start: Int) -> Int {
            var index = start
            while index < peaks.count && peaks[index] < 13 { index += 1 }
            return index
        }
        // Changes the alignment of the first full block as well as the size of its tail.
        for count in [0, 1, 15, 16, 17, 31, 32, 33, 48, 65] {
            var peaks = [UInt8](repeating: 12, count: count)
            for position in 0...count {
                // The end sentinel leaves the entire recording silent.
                if position < count { peaks[position] = position.isMultiple(of: 2) ? 13 : 255 }
                for start in 0...(count + 1) {
                    XCTAssertEqual(Recording.firstAudiblePeak(in: peaks, from: start), scalar(peaks, start),
                                   "count=\(count), position=\(position), start=\(start)")
                }
                if position < count { peaks[position] = 12 }
            }
        }
        var peaks = [UInt8](repeating: 0, count: 1_000_000)
        peaks[peaks.count - 1] = 13
        XCTAssertEqual(Recording.firstAudiblePeak(in: peaks, from: 3), 999_999)
        peaks[32] = 13
        XCTAssertEqual(Recording.firstAudiblePeak(in: peaks, from: 3), 32)
    }

    func testOldRecordingCallbacksCannotFinishAReplacementOrReviveAfterCancellation() {
        var slot = RecordingWorkSlot()
        let original = slot.begin()
        let replacement = slot.begin()
        XCTAssertFalse(slot.owns(original))
        XCTAssertFalse(slot.finish(original))
        XCTAssertTrue(slot.owns(replacement))
        slot.invalidate()
        XCTAssertFalse(slot.finish(replacement))
        let completed = slot.begin()
        XCTAssertTrue(slot.finish(completed))
        XCTAssertFalse(slot.owns(completed))
    }

    func testRecordingConverterScratchKeepsOnlyExactCapacityAndNeverSharesSpeechSamples() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
        let scratch = RecordingOutputScratch(format: format)
        let first = try XCTUnwrap(scratch.prepare(capacity: 1664))
        first.frameLength = 2
        let firstSamples = try XCTUnwrap(first.floatChannelData)[0]
        firstSamples[0] = 0.25; firstSamples[1] = -0.5
        let spoken = Array(UnsafeBufferPointer(start: firstSamples, count: Int(first.frameLength)))

        let next = try XCTUnwrap(scratch.prepare(capacity: 1664))
        XCTAssertTrue(first === next)
        XCTAssertEqual(next.frameLength, 0)
        next.frameLength = 1
        let nextSamples = try XCTUnwrap(next.floatChannelData)[0]
        nextSamples[0] = 0.75
        XCTAssertEqual(spoken, [0.25, -0.5])

        let small = try XCTUnwrap(scratch.prepare(capacity: 512))
        XCTAssertFalse(small === next)
        XCTAssertEqual(small.frameCapacity, 512)
        let overLimit = RecordingOutputScratch.retainedFrameLimit + 1
        let large = try XCTUnwrap(scratch.prepare(capacity: overLimit))
        let anotherLarge = try XCTUnwrap(scratch.prepare(capacity: overLimit))
        XCTAssertFalse(large === anotherLarge)
        XCTAssertEqual(large.frameCapacity, overLimit)
        XCTAssertTrue(try XCTUnwrap(scratch.prepare(capacity: 512)) === small)
        scratch.reset()
        XCTAssertFalse(try XCTUnwrap(scratch.prepare(capacity: 512)) === small)
    }

    func testCaptureLimitIsAppliedBeforeWritingTheLastBuffer() {
        let old = 82800.03
        let frames = AudioCapture.frameBudget(existing: old)
        XCTAssertLessThanOrEqual(old + Double(frames) / AudioCapture.rate, 86400)
        XCTAssertGreaterThan(old + Double(frames + 1) / AudioCapture.rate, 86400)
        XCTAssertEqual(AudioCapture.frameBudget(existing: 86400), 0)
        XCTAssertEqual(AudioCapture.frameBudget(existing: 0), 43200 * 16000)
    }

    @MainActor
    func testRecordingArchiveIsPortableAndCloudSafe() throws {
        let audio = Data([0, 0, 0, 24]) + Data("ftypM4A ".utf8) + Data(repeating: 0x10, count: 32000)
        var note = Recording()
        note.clips = [.init(duration: 12, audio: audio)]
        note.marks = [2.5]
        note.ink = ["a": 3]
        note.transcript = [.init(time: 2, text: "original", edited: "corrected")]
        let scene = Board(blocks: [BoardBlock(kind: .recording, recording: note)])
        try store.save(scene)
        XCTAssertEqual(try store.load().blocks.first?.recording, note)
        let local = try Data(contentsOf: store.url)
        XCTAssertNil(local.range(of: audio))
        XCTAssertThrowsError(try BoardStore.decode(local))
        let portable = try BoardStore.encode(scene)
        XCTAssertEqual(try BoardStore.decode(portable).blocks.first?.recording?.clips.first?.audio, audio)
        XCTAssertThrowsError(try WebBoard.export(scene, visible: .zero))
        XCTAssertTrue(try BoardSearchIndex.entries(scene).contains { $0.localRecording == true && $0.text == "corrected" })
        note.marks = [13]
        XCTAssertFalse(note.valid)
    }

    func testSavingRepairsCorruptRecordingBlobWithSameSize() throws {
        let valid = Data([0, 0, 0, 24]) + Data("ftypM4A ".utf8) + Data(repeating: 123, count: 2_048)
        let clip = Recording.Clip(duration: 2, audio: valid)
        let scene = Board(blocks: [.init(kind: .recording, recording: Recording(clips: [clip]))])
        try store.save(scene)
        let blob = store.url.appendingPathExtension("audio").appending(path: clip.digest + ".m4a")
        try Data(repeating: 9, count: valid.count).write(to: blob, options: .atomic)
        XCTAssertThrowsError(try store.load())
        try store.save(scene)
        XCTAssertEqual(try Data(contentsOf: blob), valid)
        XCTAssertEqual(try store.load().blocks.first?.recording?.clips.first?.audio, valid)
    }

    @MainActor
    func testMissingLibraryIndexDoesNotMaskOrphanedNotebooks() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        try library.current.store.save(Board())
        try library.create(Board(zoom: 2), title: "Keep this notebook")
        let previous = library.current
        let index = root.appending(path: "Library.json")
        let backup = try Data(contentsOf: index)
        let notebook = try Data(contentsOf: previous.store.url)
        try FileManager.default.removeItem(at: index)

        let reopened = Library(root: root)
        XCTAssertTrue(reopened.books.isEmpty)
        XCTAssertNotNil(reopened.problem)
        XCTAssertFalse(FileManager.default.fileExists(atPath: index.path))
        XCTAssertEqual(try Data(contentsOf: previous.store.url), notebook)

        try backup.write(to: index)
        try reopened.activate(subject: "")
        XCTAssertEqual(reopened.current.id, previous.id)
        XCTAssertEqual(try reopened.current.store.load().zoom, 2)
    }

    @MainActor
    func testIndexlessRescueListsOnlyCanonicalLocalHistoryAndKeepsIdenticalNamesDistinct() async throws {
        let fm = FileManager.default, root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        let first = UUID(), second = UUID()
        let file = "123_manual_" + UUID().uuidString + ".mwpk"
        let history = root.appending(path: "History")
        let one = history.appending(path: first.uuidString), two = history.appending(path: second.uuidString)
        for dir in [one, two] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        let bytes1 = try BoardStore.encode(Board(zoom: 1.5)), bytes2 = try BoardStore.encode(Board(zoom: 2))
        try bytes1.write(to: one.appending(path: file))
        try bytes2.write(to: two.appending(path: file))
        try bytes1.write(to: root.appending(path: UUID().uuidString + ".mwpk"))
        try bytes1.write(to: one.appending(path: "999_tmp_" + UUID().uuidString + ".mwpk"))
        try fm.createSymbolicLink(at: history.appending(path: UUID().uuidString), withDestinationURL: two)
        try fm.createSymbolicLink(at: one.appending(path: "456_auto_" + UUID().uuidString + ".mwpk"),
                                  withDestinationURL: two.appending(path: file))

        // A real account can have history too; a guest rescue must not see it.
        try library.activate(subject: "other")
        try library.snapshotHistory(reason: "manual", scene: Board(zoom: 3))
        let index = root.appending(path: "Library.json")
        try fm.removeItem(at: index)
        let reopened = Library(root: root)
        let entries = try await reopened.recoveryEntries(for: "")
        XCTAssertEqual(Set(entries.map(\.book)), [first, second])
        XCTAssertEqual(Set(entries.map(\.id)).count, 2)
        let entry = try XCTUnwrap(entries.first { $0.book == second })
        let recovered = try await reopened.recoveryCopy(entry, for: "")
        XCTAssertEqual(recovered, bytes2)
        XCTAssertFalse(fm.fileExists(atPath: index.path))
        XCTAssertEqual(try Data(contentsOf: one.appending(path: file)), bytes1)
        XCTAssertEqual(try Data(contentsOf: two.appending(path: file)), bytes2)
        try reopened.activate(subject: "other")
        do { _ = try await reopened.recoveryCopy(entry, for: ""); XCTFail("Stale guest ticket") }
        catch { XCTAssertEqual((error as NSError).code, CocoaError.Code.fileReadNoPermission.rawValue) }
    }

    @MainActor
    func testCorruptAccountShelfRequiresItsOwnScopeAndAnIndependentlyReadableCopy() async throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        try library.activate(subject: "owner")
        let book = library.current
        try library.snapshotHistory(reason: "manual", scene: Board(zoom: 2, inkGroups: ["test": "group"]))
        let folder = book.directory.appending(path: "History").appending(path: book.id.uuidString)
        let bad = folder.appending(path: "1_auto_" + UUID().uuidString + ".mwpk")
        let corrupt = Data([0x42])
        try corrupt.write(to: bad)
        let index = book.directory.appending(path: "Library.json")
        try library.activate(subject: "")
        try corrupt.write(to: index)
        XCTAssertThrowsError(try library.activate(subject: "owner"))
        let owner = Library.key("owner")
        XCTAssertEqual(library.failedWorkspace, owner)
        do { _ = try await library.recoveryEntries(for: ""); XCTFail("Wrong workspace") }
        catch { XCTAssertEqual((error as NSError).code, CocoaError.Code.fileReadNoPermission.rawValue) }
        let entries = try await library.recoveryEntries(for: owner)
        XCTAssertEqual(entries.count, 2)
        let broken = try XCTUnwrap(entries.first { $0.date.timeIntervalSince1970 < 1 })
        do { _ = try await library.recoveryCopy(broken, for: owner); XCTFail("Unreadable backup") }
        catch { /* Kept for later; never exported or repaired in place. */ }
        let good = try XCTUnwrap(entries.first { $0.id != broken.id })
        let cancel = Task { @MainActor in try await library.recoveryCopy(good, for: owner) }
        cancel.cancel()
        do { _ = try await cancel.value; XCTFail("Cancelled selection") } catch is CancellationError { }
        let copy = try await library.recoveryCopy(good, for: owner)
        XCTAssertEqual(try BoardStore.readBackup(copy).inkGroups, ["test": "group"])
        XCTAssertEqual(try Data(contentsOf: index), corrupt)
        XCTAssertEqual(try Data(contentsOf: bad), corrupt)
        XCTAssertEqual(library.workspace, "")
        XCTAssertFalse(library.books.contains(book))
    }

    @MainActor
    func testNotabilityImportsEditableInkAndKeepsPreviousRevision() throws {
        // Same two-point curve as the web import test, wrapped in a .note ZIP.
        let data = try XCTUnwrap(Data(base64Encoded: "UEsDBBQAAAAAACZejV08LxatpQAAAKUAAAAWAAAAR2VvbWV0cnkvU2Vzc2lvbi5wbGlzdGJwbGlzdDAw0QECWCRvYmplY3RzoQPUBAUGBwgJCgtcY3VydmVzY29sb3JzXxAPY3VydmVzbnVtcG9pbnRzXGN1cnZlc3BvaW50c1tjdXJ2ZXN3aWR0aEQyHhT/RAIAAABPEBAAAEBBAACIQQAA4EEAAAxCRAAAQEAICxQWHyw+S1dcYXQAAAAAAAABAQAAAAAAAAAMAAAAAAAAAAAAAAAAAAAAeVBLAQIUAxQAAAAAACZejV08LxatpQAAAKUAAAAWAAAAAAAAAAAAAACAAQAAAABHZW9tZXRyeS9TZXNzaW9uLnBsaXN0UEsFBgAAAAABAAEARAAAANkAAAAAAA=="))
        let board = try Notability.board(data, name: "Geometry.NOTE")
        XCTAssertEqual(board.drawing.strokes.count, 1)
        XCTAssertEqual(board.drawing.strokes.first?.path.count, 2)
        XCTAssertThrowsError(try Notability.board(Data("broken".utf8), name: "Broken.note"))
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        let first = library.current.id
        try library.importNote(board, title: "Geometry", source: "note:1")
        try library.importNote(board, title: "Geometry", source: "note:1")
        XCTAssertEqual(library.books.count, 2)
        XCTAssertEqual(library.current.id, first)
        let reopened = Library(root: root)
        try reopened.importNote(board, title: "Geometry", source: "note:1")
        try reopened.importNote(board, title: "Geometry", source: "note:2")
        XCTAssertEqual(reopened.books.count, 3)
        XCTAssertEqual(reopened.books.compactMap(\.notabilitySource).sorted(), ["note:1", "note:2"])
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 220, height: 320)).pdfData { $0.beginPage() }
        let document = try Notability.board(pdf, name: "Lecture.pdf")
        XCTAssertEqual(document.blocks.first?.data, pdf)
        XCTAssertEqual(document.blocks.first?.pdfSizes?.count, 1)
    }

    @MainActor
    func testAutomaticLocalTitleRespectsManualTitlesAndWorkspace() throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        try library.create(Board(), title: "")
        let bookID = library.current.id
        let block = BoardBlock(kind: .text, title: "文字", text: " 几何方法\n第二行")
        try library.nameIfNeeded([block], id: UUID())
        XCTAssertTrue(library.current.waitingForName == true)
        try library.nameIfNeeded([block], id: bookID)
        XCTAssertEqual(library.current.name, "几何方法")
        try library.rename("手动名称")
        try library.nameIfNeeded([block], id: bookID)
        XCTAssertEqual(library.current.name, "手动名称")
    }

    override func setUp() {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        store = BoardStore(url: directory.appending(path: "test.mwpk"))
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent())
    }

    private func sample() -> PKDrawing {
        let points = (0..<12).map { index in
            PKStrokePoint(location: CGPoint(x: 4080 + index, y: 4100),
                          timeOffset: Double(index) / 120, size: CGSize(width: 3, height: 3),
                          opacity: 1, force: 0.6, azimuth: 0, altitude: .pi / 2)
        }
        let path = PKStrokePath(controlPoints: points, creationDate: Date())
        return PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .black), path: path)])
    }

    private func shelfBook() -> Notebook {
        Notebook(id: UUID(), name: "Synthetic", filename: store.url.lastPathComponent,
                 directory: store.url.deletingLastPathComponent())
    }

    func testShelfUsesFirstNotebookPageInsteadOfSavedScroll() async throws {
        let book = shelfBook()
        let worker = ShelfThumbnailWorker()
        var note = Board.notebook()
        note.pages?.sheets.append(.init())
        let y = NotePages.pitch + 60
        note.center = CGPoint(x: 120, y: y)
        let text = BoardBlock(kind: .text, frame: CGRect(x: 8, y: y, width: 200, height: 80), text: "Second page")
        note.blocks = [text]
        try store.save(note)
        let noCover = try await worker.image(for: book, dark: false)
        XCTAssertNil(noCover)
        note.blocks[0].frame.origin.y = 60
        try store.save(note)
        let newCover = try await worker.image(for: book, dark: false)
        let cover = try XCTUnwrap(newCover)
        XCTAssertLessThan(cover.size.width, cover.size.height)
        XCTAssertLessThanOrEqual(cover.size.height, 336)
    }

    func testShelfCarriesOnlyCertifiedBlankFirstPageAcrossLaterPageInk() async throws {
        let book = shelfBook(), worker = ShelfThumbnailWorker()
        var board = Board.notebook()
        var pages = try XCTUnwrap(board.pages)
        pages.sheets.append(contentsOf: (1..<20).map { _ in NotePages.Sheet() })
        board.pages = pages
        let base = try store.save(board), initial = try store.journalFiles()
        var witness: CGRect?
        let first = try ShelfCheckpoint.image(store, version: BoardFileVersion(book), dark: false) { witness = $0 }
        XCTAssertNil(first)
        XCTAssertEqual(witness, pages.frame(0))
        let old = try await worker.image(for: book, dark: false)
        XCTAssertNil(old)

        let session = UUID()
        func stroke(on index: Int) -> PKStroke {
            var ink = sample().strokes[0]
            let center = ink.renderBounds
            ink.transform = CGAffineTransform(translationX: pages.frame(index).midX - center.midX,
                                              y: pages.frame(index).midY - center.midY)
            return ink
        }
        func append(_ all: [PKStroke], new: PKStroke, previous: BoardStore.JournalFiles,
                    sequence: Int) throws -> NotebookChangeSet {
            try store.saveSuffix(all, zoom: 1, center: .zero, base: base, expected: previous)
            let next = try store.journalFiles()
            let region = try XCTUnwrap(NotebookChangeSet.Region.make([new.renderBounds], pages: pages))
            return .init(notebookID: book.id, url: store.url, session: session, sequence: sequence,
                         previousCheckpoint: base, contentRevision: sequence, commit:
                         .init(before: previous, after: next, checkpoint: base, scope: .appendedInk(region), center: .zero))
        }
        let last = stroke(on: 19), front = stroke(on: 0)
        let far = try append([last], new: last, previous: initial, sequence: 1)
        NotebookChangeSet.Ledger.shared.publish([far], at: store.url)
        let stillBlank = try await worker.image(for: book, dark: false)
        XCTAssertNil(stillBlank)
        let near = try append([last, front], new: front, previous: try XCTUnwrap(far.commit.after), sequence: 2)
        NotebookChangeSet.Ledger.shared.publish([far, near], at: store.url)
        let changed = try await worker.image(for: book, dark: false)
        XCTAssertNotNil(changed)
        var renamed = book
        renamed.name = "Different title"
        let same = try await worker.image(for: renamed, dark: false)
        XCTAssertTrue(try XCTUnwrap(changed) === XCTUnwrap(same))
    }

    func testShelfTracksJournalInkAndItsViewportWithoutOpeningAnEditor() async throws {
        let book = shelfBook(), worker = ShelfThumbnailWorker()
        let base = try store.save(Board(center: .zero))
        let empty = try await worker.image(for: book, dark: false)
        XCTAssertNil(empty)
        let center = CGPoint(x: 4086, y: 4100)
        try store.saveSuffix(sample().strokes, zoom: 2, center: center, base: base)
        let ink = try await worker.image(for: book, dark: false)
        XCTAssertNotNil(ink)
        try store.saveSuffix([], zoom: 1, center: .zero, base: UUID())
        let unrelated = try await worker.image(for: book, dark: false)
        XCTAssertNil(unrelated, "A suffix from another base must not provide the cover.")
    }

    func testShelfSkipsAudioAndRejectsLinkedCheckpoint() async throws {
        let book = shelfBook(), worker = ShelfThumbnailWorker()
        let tone = Data([0, 0, 0, 24]) + Data("ftypM4A ".utf8) + Data(repeating: 7, count: 2048)
        let recording = Recording(clips: [.init(duration: 1, audio: tone)])
        let area = CGRect(x: 4050, y: 4040, width: 260, height: 100)
        var board = Board(blocks: [BoardBlock(kind: .recording, frame: area, recording: recording)])
        try store.save(board)
        let hidden = try await worker.image(for: book, dark: false)
        XCTAssertNil(hidden)
        board.blocks += [BoardBlock(kind: .text, frame: area, text: "Saved note")]
        try store.save(board)
        try FileManager.default.removeItem(at: store.url.appendingPathExtension("audio"))
        let text = try await worker.image(for: book, dark: false)
        XCTAssertNotNil(text, "The preview must not even need the recording sidecar.")
        let link = store.url.deletingLastPathComponent().appending(path: "link.mwpk")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: store.url)
        var linked = book
        linked.filename = link.lastPathComponent
        do {
            _ = try await worker.image(for: linked, dark: false)
            XCTFail("A shelf preview must not follow a linked checkpoint.")
        } catch {}
    }

    func testShelfNeverExtractsCopyRestrictedPDF() async throws {
        let book = shelfBook(), worker = ShelfThumbnailWorker()
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 280)
        func pdf(_ copy: Bool) -> Data {
            let format = UIGraphicsPDFRendererFormat()
            if !copy { format.documentInfo = [kCGPDFContextOwnerPassword as String: "fixture",
                                                kCGPDFContextAllowsCopying as String: false] }
            return UIGraphicsPDFRenderer(bounds: bounds, format: format).pdfData { renderer in
                renderer.beginPage()
                ("Study" as NSString).draw(at: .zero, withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
            }
        }
        var note = Board.notebook()
        note.blocks = [BoardBlock(kind: .pdf, frame: bounds, data: pdf(false), pdfSizes: [bounds.size])]
        try store.save(note)
        let protected = try await worker.image(for: book, dark: false)
        XCTAssertNil(protected)
        var witness: CGRect?
        _ = try ShelfCheckpoint.image(store, version: BoardFileVersion(book), dark: false) { witness = $0 }
        XCTAssertNil(witness, "A restricted PDF is not a proven blank first page.")
        note.blocks[0].data = pdf(true)
        try store.save(note)
        let allowed = try await worker.image(for: book, dark: false)
        XCTAssertNotNil(allowed)
    }

    func testShelfAppearanceAndOversizedCheckpointNeverReuseOldImage() async throws {
        let book = shelfBook(), worker = ShelfThumbnailWorker()
        try store.save(Board(drawing: sample(), paper: .dots))
        let day = try await worker.image(for: book, dark: false)
        let night = try await worker.image(for: book, dark: true)
        XCTAssertNotEqual(try XCTUnwrap(day?.pngData()), try XCTUnwrap(night?.pngData()))
        let file = try FileHandle(forWritingTo: store.url)
        try file.truncate(atOffset: UInt64(ShelfCheckpoint.baseLimit + 1))
        try file.close()
        let tooLarge = try await worker.image(for: book, dark: true)
        XCTAssertNil(tooLarge)
    }

    @MainActor
    func testLegacyRecoveryPairStillRestoresAsACopy() throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        let book = library.current
        let checkpoint = try book.store.save(Board(drawing: sample()))
        try book.store.saveSuffix(sample().strokes, zoom: 2, center: .zero, base: checkpoint)
        let legacy = book.store.previousURL
        try FileManager.default.copyItem(at: book.store.url, to: legacy)
        try FileManager.default.copyItem(at: book.store.url.appendingPathExtension("ink"),
                                         to: legacy.appendingPathExtension("ink"))
        try library.recoverPrevious(book)
        XCTAssertNotEqual(book.id, library.current.id)
        XCTAssertEqual(try library.current.store.load().drawing.strokes.count, 2)
    }

    @MainActor
    func testUnpublishedRecoverySlotCannotReplaceCompletePriorRevision() throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        let book = library.current
        let original = try book.store.save(Board(drawing: sample()))
        try book.store.saveSuffix(sample().strokes, zoom: 2, center: .zero, base: original)
        try book.store.save(Board(zoom: 3))
        let marker = book.store.previousURL.appendingPathExtension("slot")
        let published = try XCTUnwrap(Data(contentsOf: marker).first)
        XCTAssertEqual(published & 2, 2) // The published recovery generation requires its ink journal.
        let inactive = book.store.previousURL.appendingPathExtension((published & 1) == 0 ? "1" : "0")
        // Process killed after staging a base but before linking its tail and swapping the pointer.
        try FileManager.default.linkItem(at: book.store.url, to: inactive)
        XCTAssertEqual(try book.store.load().zoom, 3)
        // Even a fully prepared predecessor and manifest must not supersede
        // the old recovery pair when the corresponding live write never commits.
        try Data([((published & 1) == 0 ? 1 : 0)]).write(to: marker.appendingPathExtension("stage"), options: .atomic)
        try library.recoverPrevious(book)
        let copy = try library.current.store.load()
        XCTAssertEqual(copy.zoom, 2)
        XCTAssertEqual(copy.drawing.strokes.count, 2)
        XCTAssertEqual(try book.store.load().zoom, 3)
    }

    @MainActor
    func testPublishedRecoveryWithMissingRequiredInkFailsClosed() throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        let book = library.current
        let id = try book.store.save(Board(drawing: sample()))
        try book.store.saveSuffix(sample().strokes, zoom: 2, center: .zero, base: id)
        try book.store.save(Board(zoom: 4))
        let bits = try XCTUnwrap(Data(contentsOf: book.store.previousURL.appendingPathExtension("slot")).first)
        let active = book.store.previousURL.appendingPathExtension(String(bits & 1))
        try FileManager.default.removeItem(at: active.appendingPathExtension("ink"))
        XCTAssertThrowsError(try library.recoverPrevious(book))
        XCTAssertEqual(library.current.id, book.id)
        XCTAssertEqual(try book.store.load().zoom, 4)
    }

    @MainActor
    func testLateDriveInstallCannotAcknowledgeOrOverwriteAChangedJournal() throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        try library.activate(subject: "revision-fixture")
        let book = library.current
        let (base, before) = try book.store.saveRevision(Board(drawing: sample()))
        let local = try book.store.saveSuffix(sample().strokes, zoom: 3, center: .zero, base: base, expected: before)
        let canvasBefore = library.canvasID
        XCTAssertThrowsError(try library.installSync(Board(zoom: 5), title: "Stale", expected: book,
                                                     reason: "merge", replacing: before)) {
            XCTAssertTrue($0 is BoardStore.SaveConflict)
        }
        XCTAssertEqual(library.canvasID, canvasBefore)
        XCTAssertEqual(library.current.name, book.name)
        XCTAssertEqual(try book.store.journalFiles(), local)
        XCTAssertEqual(try book.store.load().drawing.strokes.count, 2)
        XCTAssertTrue(try library.revisions().isEmpty)
    }

    func testLateSaveReceiptNeverAdoptsAnotherWritersCheckpoint() throws {
        let old = try store.saveRevision(Board(zoom: 2))
        let next = try store.saveRevision(Board(zoom: 3), expected: old.files)
        XCTAssertNotEqual(old.files, next.files)
        XCTAssertThrowsError(try store.saveRevision(Board(zoom: 4), expected: old.files)) {
            XCTAssertTrue($0 is BoardStore.SaveConflict)
        }
        XCTAssertEqual(try store.journalFiles(), next.files)
        XCTAssertEqual(try store.load().zoom, 3)
    }

    func testTwoWritersFromOneObservedRevisionHaveOnlyOneWinner() async throws {
        let destination = try XCTUnwrap(store)
        let observed = try destination.saveRevision(Board()).files
        let winners = try await withThrowingTaskGroup(of: CGFloat?.self) { group in
            for zoom in [CGFloat(2), CGFloat(3)] {
                group.addTask {
                    do {
                        _ = try destination.saveRevision(Board(zoom: zoom), expected: observed)
                        return zoom
                    } catch is BoardStore.SaveConflict { return nil }
                }
            }
            var accepted: [CGFloat] = []
            for try await result in group { if let result { accepted.append(result) } }
            return accepted
        }
        XCTAssertEqual(winners.count, 1)
        XCTAssertEqual(try destination.load().zoom, try XCTUnwrap(winners.first))
    }

    func testFirstOpenThenSaveAndReopen() throws {
        XCTAssertTrue(try store.load().drawing.strokes.isEmpty)
        try store.save(Board(drawing: sample(), zoom: 2, center: CGPoint(x: 2048, y: 2000)))
        let loaded = try store.load()
        XCTAssertEqual(loaded.drawing.strokes.count, 1)
        XCTAssertEqual(loaded.drawing.strokes.first?.path.count, 12)
        XCTAssertEqual(loaded.zoom, 2)
        XCTAssertEqual(loaded.offset(in: CGSize(width: 800, height: 600)), CGPoint(x: 3696, y: 3700))
        try store.save(Board())
        XCTAssertTrue(try store.load().drawing.strokes.isEmpty)
    }

    // Exercises the opt-in development store, not a migration or an autosave.
    func testChunkLabRetainsUnchangedInkAndLeavesBaseAndJournalUntouched() async throws {
        let root = store.url.deletingLastPathComponent()
        let id = UUID()
        let book = Notebook(id: id, name: "Trial", filename: id.uuidString + ".mwpk", directory: root)
        let cache = root.appending(path: "isolated-cache")
        let mark = try XCTUnwrap(sample().strokes.first)
        let base = try book.store.save(Board(drawing: PKDrawing(strokes: Array(repeating: mark, count: 128))),
                                       sharePDF: false)
        try book.store.saveSuffix([mark], zoom: 2, center: .zero, base: base)
        let checkpoint = try Data(contentsOf: book.store.url)
        let journalURL = book.store.url.appendingPathExtension("ink")
        let journal = try Data(contentsOf: journalURL)
        let first = try await NotebookChunkLab().capture(book: book, scope: "", root: cache)
        XCTAssertEqual(first.inkChunks, 3)
        let again = try await NotebookChunkLab().capture(book: book, scope: "", root: cache)
        XCTAssertGreaterThanOrEqual(again.reused, 3)
        XCTAssertEqual(try Data(contentsOf: book.store.url), checkpoint)
        XCTAssertEqual(try Data(contentsOf: journalURL), journal)
        XCTAssertEqual(try book.store.load().drawing.strokes.count, 129)
    }

    func testRevisionHistoryReopensSharesInkPrunesAndReturnsTheRequestedVersion() async throws {
        let root = store.url.deletingLastPathComponent()
        let id = UUID()
        let book = Notebook(id: id, name: "Synthetic", filename: id.uuidString + ".mwpk", directory: root)
        let cache = root.appending(path: "synthetic-history")
        let ink = try XCTUnwrap(sample().strokes.first)
        var captures: [NotebookChunkLab.Summary] = []
        for index in 1...4 {
            let board = Board(drawing: PKDrawing(strokes: Array(repeating: ink, count: 64 + index)), zoom: CGFloat(index))
            try book.store.save(board, sharePDF: false)
            let item = try await NotebookChunkLab().capture(book: book, scope: "", root: cache)
            captures.append(item)
            XCTAssertEqual(item.retained, min(index, 3))
            if index > 1 { XCTAssertGreaterThanOrEqual(item.reused, 1) }
        }
        let unchanged = try await NotebookChunkLab().capture(book: book, scope: "", root: cache)
        XCTAssertEqual(unchanged.written, 0)
        XCTAssertEqual(unchanged.revision, captures[3].revision)
        let versions = try await NotebookChunkLab().revisions(book: book, scope: "", root: cache)
        XCTAssertEqual(versions, captures.suffix(3).reversed().map(\.revision))
        for index in 1...3 {
            let data = try await NotebookChunkLab().portableRevision(captures[index].revision, book: book, scope: "", root: cache)
            let result = try BoardStore.readBackup(data)
            XCTAssertEqual(result.drawing.strokes.count, 65 + index)
            XCTAssertEqual(result.zoom, CGFloat(index + 1))
        }
        do {
            _ = try await NotebookChunkLab().portableRevision(captures[0].revision, book: book, scope: "", root: cache)
            XCTFail("A pruned revision must not return the newest notebook")
        } catch NotebookChunkLab.Failure.invalid {}
        XCTAssertEqual(try book.store.load().drawing.strokes.count, 68)
    }

    func testAttachmentLivesUntilLastRetainedManifestDropsIt() async throws {
        let root = store.url.deletingLastPathComponent()
        let id = UUID()
        let book = Notebook(id: id, name: "Resource GC", filename: id.uuidString + ".mwpk", directory: root)
        let cache = root.appending(path: "synthetic-resources")
        let bytes = Data([0x6d, 0x77, 0x70, 0x6b, 0xa2])
        let image = BoardBlock(kind: .image, data: bytes, thumbnail: bytes)
        var first: NotebookChunkLab.Revision?
        for index in 1...4 {
            let blocks = index == 1 ? [image] : []
            try book.store.save(Board(zoom: CGFloat(index), blocks: blocks), sharePDF: false)
            let item = try await NotebookChunkLab().capture(book: book, scope: "", root: cache)
            if index == 1 { first = item.revision }
            let parent = cache.appending(path: "MWRevisionShadow-v2")
            let dir = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil).first)
            // Exact payload, counted in the immutable store (not occurrence count in a manifest).
            func copies() throws -> Int {
                var db: OpaquePointer?
                var query: OpaquePointer?
                defer { if let query { sqlite3_finalize(query) }; if let db { sqlite3_close(db) } }
                guard sqlite3_open_v2(dir.appending(path: "chunks.sqlite").path, &db,
                                      SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK,
                      sqlite3_prepare_v2(db, "SELECT count(*) FROM chunk WHERE payload=X'6d77706ba2'", -1, &query, nil) == SQLITE_OK,
                      sqlite3_step(query) == SQLITE_ROW else { throw CocoaError(.fileReadCorruptFile) }
                return Int(sqlite3_column_int(query, 0))
            }
            XCTAssertEqual(try copies(), index < 4 ? 1 : 0)
            if index == 3 {
                let receipt = try XCTUnwrap(first)
                let data = try await NotebookChunkLab().portableRevision(receipt, book: book, scope: "", root: cache)
                XCTAssertEqual(try BoardStore.readBackup(data).blocks, [image])
            }
        }
    }

    func testFailedRevisionCollectionRollsBackPruneAndNeverTouchesSource() async throws {
        let root = store.url.deletingLastPathComponent()
        let id = UUID()
        let book = Notebook(id: id, name: "Fault injection", filename: id.uuidString + ".mwpk", directory: root)
        let cache = root.appending(path: "synthetic-failure")
        var saved: [NotebookChunkLab.Revision] = []
        for zoom in 1...3 {
            try book.store.save(Board(zoom: CGFloat(zoom)), sharePDF: false)
            let sample = try await NotebookChunkLab().capture(book: book, scope: "", root: cache)
            saved.append(sample.revision)
        }
        // Inject a synthetic failure *after* pruning the oldest revision, not
        // at admission. The candidate, its blobs and the prune must roll back.
        let parent = cache.appending(path: "MWRevisionShadow-v2")
        let dir = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil).first)
        let url = dir.appending(path: "chunks.sqlite")
        func interruptGC() throws {
            var db: OpaquePointer?
            defer { if let db { sqlite3_close(db) } }
            guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK,
                  sqlite3_exec(db, "CREATE TRIGGER synthetic BEFORE DELETE ON chunk BEGIN SELECT RAISE(ABORT,'synthetic'); END",
                               nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        }
        try interruptGC()
        try book.store.save(Board(zoom: 4), sharePDF: false)
        let canonical = try Data(contentsOf: book.store.url)
        do {
            _ = try await NotebookChunkLab().capture(book: book, scope: "", root: cache)
            XCTFail("Expected staged GC to fail")
        } catch NotebookChunkLab.Failure.database {}
        let retained = try await NotebookChunkLab().revisions(book: book, scope: "", root: cache)
        XCTAssertEqual(retained, Array(saved.reversed()))
        let oldest = try await NotebookChunkLab().portableRevision(saved[0], book: book, scope: "", root: cache)
        XCTAssertEqual(try BoardStore.readBackup(oldest).zoom, 1)
        XCTAssertEqual(try Data(contentsOf: book.store.url), canonical)
    }

    func testChunkLabRejectsWrongWorkspaceAndPrivateExternalAudio() async throws {
        let root = store.url.deletingLastPathComponent()
        let id = UUID()
        let book = Notebook(id: id, name: "Trial", filename: id.uuidString + ".mwpk", directory: root)
        let cache = root.appending(path: "isolated-cache")
        let bytes = Data([0, 0, 0, 24]) + Data("ftypM4A ".utf8) + Data(repeating: 77, count: 4096)
        let clip = Recording.Clip(duration: 1, audio: bytes)
        try book.store.save(Board(blocks: [.init(kind: .recording, recording: Recording(clips: [clip]))]), sharePDF: false)
        let original = try Data(contentsOf: book.store.url)
        for key in ["", String(repeating: "a", count: 64)] {
            do {
                _ = try await NotebookChunkLab().capture(book: book, scope: key, root: cache)
                XCTFail("External clips and mismatched workspace IDs must not be mirrored")
            } catch { /* expected: fail before opening the database */ }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
        XCTAssertEqual(try Data(contentsOf: book.store.url), original)
        XCTAssertEqual(try book.store.load().blocks.first?.recording?.clips.first?.audio, bytes)
    }

    func testClampAtBoardEdges() {
        let board = Board(zoom: 0.25, center: CGPoint(x: -500, y: 9000))
        XCTAssertEqual(board.offset(in: CGSize(width: 800, height: 600)), CGPoint(x: 0, y: 1448))
    }

    @MainActor
    private func openBoard() -> CanvasController {
        let controller = CanvasController(store: store)
        controller.view.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        return controller
    }

    @MainActor
    func testCanvasTypingCheckpointsOneBlockAndOneUndo() throws {
        let board = openBoard()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let prior = scene.windows.first(where: { $0.isKeyWindow })
        let window = UIWindow(windowScene: scene)
        window.rootViewController = board
        window.makeKeyAndVisible()
        defer { window.isHidden = true; prior?.makeKey() }
        window.layoutIfNeeded()
        let p = board.boardCenter
        board.instrument = .text
        func editor() throws -> UITextView {
            try XCTUnwrap(board.view.subviews.first { $0.accessibilityIdentifier == "canvas-editor" } as? UITextView)
        }
        func type(_ text: String, into input: UITextView) {
            input.text = text
            input.delegate?.textViewDidChange?(input)
        }
        board.beginCanvasText(at: p)
        board.finishCanvasText()
        XCTAssertTrue(board.blocks.isEmpty)
        board.beginCanvasText(at: p)
        let input = try editor()
        XCTAssertTrue(input.isFirstResponder)
        type("第一行", into: input)
        board.save() // a synchronous navigation/save checkpoint need not dismiss the keyboard
        let first = try XCTUnwrap(store.load().blocks.first)
        XCTAssertEqual(first.text, "第一行")
        type("第一行\nsecond", into: input)
        board.instrument = .pen
        board.save()
        let saved = try XCTUnwrap(store.load().blocks.first)
        XCTAssertEqual(saved.id, first.id)
        XCTAssertEqual(saved.text, "第一行\nsecond")
        XCTAssertFalse(board.typingOnCanvas)
        board.undo()
        XCTAssertTrue(board.blocks.isEmpty)
        board.redo()
        XCTAssertEqual(board.blocks.first, saved)
        board.beginCanvasText(saved, existing: true)
        type("temporary", into: try editor())
        board.save()
        board.finishCanvasText(cancel: true)
        board.save()
        XCTAssertEqual(try store.load().blocks.first, saved)
        board.undo() // Escape, even after a durable checkpoint, did not consume an undo slot.
        XCTAssertTrue(board.blocks.isEmpty)
        board.redo()
        XCTAssertEqual(board.blocks.first, saved)
    }

    @MainActor
    func testCanvasTypingPresentationOnlyUsesReadableInkAndSeparatesDockedKeyboard() {
        let dark = Paper.dark.background
        let light = Paper(pattern: .blank, tone: .white).background
        let savedInk = UIColor(inkHex: "#282828")
        XCTAssertTrue(CanvasController.canvasTypingInk(savedInk, on: dark).isEqual(UIColor.white))
        XCTAssertTrue(CanvasController.canvasTypingInk(.white, on: light).isEqual(UIColor.black))
        XCTAssertTrue(CanvasController.canvasTypingInk(savedInk, on: light).isEqual(savedInk))
        let viewport = CGRect(x: 0, y: 0, width: 800, height: 700)
        let dock = CGRect(x: 0, y: 500, width: 800, height: 200)
        XCTAssertEqual(CanvasController.canvasHorizontalCaretOffset(CGRect(x: -32, y: 200, width: 2, height: 24), in: viewport), -42)
        XCTAssertEqual(CanvasController.canvasHorizontalCaretOffset(CGRect(x: 820, y: 200, width: 2, height: 24), in: viewport), 32)
        XCTAssertEqual(CanvasController.canvasHorizontalCaretOffset(CGRect(x: 400, y: 200, width: 2, height: 24), in: viewport), 0)
        let offscreen = CGRect(x: 98, y: 850, width: 1, height: 24)
        XCTAssertEqual(CanvasController.canvasCaretOffset(offscreen, in: viewport, keyboard: dock, docked: true), 384)
        XCTAssertEqual(CanvasController.canvasCaretOffset(offscreen, in: viewport, keyboard: nil, docked: false), 184)
        let aboveViewport = CGRect(x: 210, y: -160, width: 2, height: 24)
        XCTAssertEqual(CanvasController.canvasCaretOffset(aboveViewport, in: viewport, keyboard: nil, docked: false), -170)
        XCTAssertEqual(CanvasController.canvasCaretOffset(aboveViewport, in: viewport, keyboard: dock, docked: true), -170)
        let floating = CGRect(x: 180, y: 400, width: 250, height: 160)
        XCTAssertEqual(CanvasController.canvasCaretOffset(CGRect(x: 20, y: 430, width: 2, height: 24), in: viewport,
                                                          keyboard: floating, docked: false), 0)
        XCTAssertEqual(CanvasController.canvasCaretOffset(CGRect(x: 210, y: 430, width: 2, height: 24), in: viewport,
                                                          keyboard: floating, docked: false), 64)
        XCTAssertEqual(CanvasController.canvasCaretOffset(CGRect(x: 210, y: 530, width: 2, height: 24), in: viewport,
                                                          keyboard: floating, docked: false), -40)
    }

    @MainActor
    func testCanvasTypingCanScrollOriginalMarkdownSourceWithoutChangingBlock() async throws {
        let raw = "[Open](https://example.com/" + String(repeating: "long-path/", count: 80) + ")"
        let block = BoardBlock(kind: .text, frame: CGRect(x: 4040, y: 3980, width: 120, height: 35), text: raw)
        try store.save(Board(blocks: [block]))
        let board = openBoard()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let prior = scene.windows.first(where: { $0.isKeyWindow })
        let window = UIWindow(windowScene: scene)
        window.rootViewController = board
        window.makeKeyAndVisible()
        defer { window.isHidden = true; prior?.makeKey() }
        window.layoutIfNeeded()
        board.beginCanvasText(block, existing: true)
        let input = try XCTUnwrap(board.view.subviews.first { $0.accessibilityIdentifier == "canvas-editor" } as? UITextView)
        XCTAssertEqual(input.text, raw)
        XCTAssertTrue(input.isEditable)
        XCTAssertTrue(input.isFirstResponder)
        XCTAssertTrue(input.isScrollEnabled)

        func selectCaret(at location: Int) async throws -> CGFloat {
            let selection = NSRange(location: location, length: 0)
            input.selectedRange = selection
            // Programmatic selection doesn't have to call the delegate on
            // every UIKit version. Deliver it and drain the queued app reveal.
            input.delegate?.textViewDidChangeSelection?(input)
            await withCheckedContinuation { (next: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { next.resume() }
            }
            XCTAssertEqual(input.selectedRange, selection)
            let range = try XCTUnwrap(input.selectedTextRange)
            let caret = input.caretRect(for: range.end)
            XCTAssertFalse(caret.isEmpty)
            XCTAssertTrue(input.bounds.insetBy(dx: -1, dy: -1).contains(CGPoint(x: caret.midX, y: caret.midY)))
            return input.contentOffset.y
        }
        let start = try await selectCaret(at: 0)
        let end = try await selectCaret(at: raw.utf16.count)
        XCTAssertGreaterThan(end, start, "The original source must scroll inside the editor, not only pan the canvas.")
        XCTAssertTrue(input.isFirstResponder)
        board.finishCanvasText()
        board.save()
        XCTAssertEqual(try store.load().blocks, [block])
        XCTAssertFalse(board.undoManager?.canUndo ?? true)
    }

    @MainActor
    func testCanvasTypingSettlesBeforeContextActionAndDoesNotReviveClearedText() throws {
        let board = openBoard()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let prior = scene.windows.first(where: { $0.isKeyWindow })
        let window = UIWindow(windowScene: scene)
        window.rootViewController = board
        window.makeKeyAndVisible()
        defer { window.isHidden = true; prior?.makeKey() }
        window.layoutIfNeeded()
        let initial = BoardBlock(kind: .text, title: "Heading", text: "old", color: "#282828")
        board.apply(initial)
        func edit(_ value: String) throws {
            let block = try XCTUnwrap(board.blocks.first)
            board.beginCanvasText(block, existing: true)
            let input = try XCTUnwrap(board.view.subviews.first { $0.accessibilityIdentifier == "canvas-editor" } as? UITextView)
            input.text = value
            input.delegate?.textViewDidChange?(input)
        }
        try edit("new before any checkpoint")
        let current = try XCTUnwrap(board.canvasBlockForAction(initial.id))
        XCTAssertEqual(current.text, "new before any checkpoint")
        XCTAssertEqual(current.color, initial.color)
        board.save()
        XCTAssertEqual(try store.load().blocks.first?.color, initial.color)
        try edit("")
        XCTAssertNil(board.canvasBlockForAction(initial.id))
        XCTAssertTrue(board.blocks.isEmpty)
    }

    @MainActor
    func testCanvasTypingReservePromotionRollsBackOnlyForItsOwnEmptyPage() throws {
        try store.save(Board.notebook())
        let board = openBoard()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let prior = scene.windows.first(where: { $0.isKeyWindow })
        let window = UIWindow(windowScene: scene)
        window.rootViewController = board
        window.makeKeyAndVisible()
        defer { window.isHidden = true; prior?.makeKey() }
        window.layoutIfNeeded()
        let original = try XCTUnwrap(board.pages)
        let virtual = original.frame(original.sheets.count)
        let p = CGPoint(x: virtual.midX, y: virtual.midY)
        board.instrument = .text
        func typeAndCheckpoint() throws {
            board.beginCanvasText(at: p)
            let input = try XCTUnwrap(board.view.subviews.first { $0.accessibilityIdentifier == "canvas-editor" } as? UITextView)
            input.text = "临时文字"
            input.delegate?.textViewDidChange?(input)
            board.save()
            XCTAssertEqual(try store.load().pages?.sheets.count, original.sheets.count + 1)
        }
        try typeAndCheckpoint()
        board.finishCanvasText(cancel: true)
        board.save()
        XCTAssertEqual(try store.load().pages, original)
        XCTAssertTrue(try store.load().blocks.isEmpty)

        try typeAndCheckpoint()
        let extra = BoardBlock(kind: .text, frame: CGRect(x: virtual.minX + 24, y: virtual.minY + 24,
                                                          width: 240, height: 40), text: "Different object")
        board.change(extra.id, to: extra)
        board.finishCanvasText(cancel: true)
        board.save()
        XCTAssertEqual(try store.load().pages?.sheets.count, original.sheets.count + 1)
        XCTAssertEqual(try store.load().blocks.map(\.id), [extra.id])
    }

    @MainActor
    func testPencilPanAndFingerOptIn() {
        let controller = openBoard()
        controller.setFingerDrawing(false)
        XCTAssertEqual(controller.canvas.drawingPolicy, .pencilOnly)
        XCTAssertEqual(controller.canvas.panGestureRecognizer.minimumNumberOfTouches, 1)
        controller.setFingerDrawing(true)
        XCTAssertEqual(controller.canvas.drawingPolicy, .anyInput)
        XCTAssertEqual(controller.canvas.panGestureRecognizer.minimumNumberOfTouches, 2)
    }

    @MainActor
    func testAutosaveAndRecovery() async throws {
        let controller = openBoard()
        controller.canvas.drawing = sample()
        controller.canvas.zoomScale = 2
        controller.canvas.contentOffset = CGPoint(x: 500, y: 650)
        controller.canvasViewDrawingDidChange(controller.canvas)
        let start = ContinuousClock.now
        while controller.status == .pending && start.duration(to: .now) < .seconds(15) {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(controller.status, .saved)
        let restored = openBoard()
        XCTAssertEqual(restored.canvas.drawing.strokes.count, 1)
        XCTAssertEqual(restored.canvas.zoomScale, 2, accuracy: 0.01)
        XCTAssertEqual(restored.canvas.contentOffset.x, 500, accuracy: 1)
        XCTAssertEqual(restored.canvas.contentOffset.y, 650, accuracy: 1)
    }

    @MainActor
    func testSaveBeforeSwitchWinsAgainstQueuedSnapshot() async throws {
        let c = openBoard()
        c.canvas.drawing = sample()
        c.canvasViewDrawingDidChange(c.canvas)
        try await Task.sleep(for: .milliseconds(470))
        c.canvas.drawing = PKDrawing()
        c.canvas.zoomScale = 1.5
        c.canvasViewDrawingDidChange(c.canvas)
        c.save()
        XCTAssertEqual(c.status, .saved)
        let file = try store.load()
        XCTAssertEqual(file.zoom, 1.5, accuracy: 0.01)
        XCTAssertTrue(file.drawing.strokes.isEmpty)
        try await Task.sleep(for: .milliseconds(550))
        XCTAssertTrue(try store.load().drawing.strokes.isEmpty)
    }

    @MainActor
    func testBrokenFileCannotBeOverwrittenByBackgroundSave() throws {
        try store.save(Board())
        let damaged = Data([1, 2, 3])
        try damaged.write(to: store.url)
        let controller = openBoard()
        XCTAssertEqual(controller.status, .unreadable)
        controller.save()
        XCTAssertEqual(try Data(contentsOf: store.url), damaged)
    }

    @MainActor
    func testHistoryKeepsEditsAndRedoAfterReplacingDrawing() throws {
        let controller = CanvasController(store: store)
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        controller.view.layoutIfNeeded()
        controller.restore()
        controller.replaceInk(sample())
        XCTAssertEqual(controller.canvas.drawing.strokes.count, 1)
        controller.undo()
        XCTAssertTrue(controller.canvas.drawing.strokes.isEmpty)
        controller.redo()
        XCTAssertEqual(controller.canvas.drawing.strokes.count, 1)
        controller.undo()
        controller.apply(BoardBlock(kind: .text, frame: CGRect(x: 0, y: 0, width: 180, height: 64), text: "test"))
        XCTAssertFalse(try XCTUnwrap(controller.undoManager).canRedo)
        controller.undo()
        XCTAssertTrue(controller.blocks.isEmpty)
        controller.redo()
        XCTAssertEqual(controller.blocks.first?.text, "test")
        controller.save()
    }
}

extension BoardTests {
    @MainActor
    func testOptionalInkGroupTable() throws {
        var board = Board(drawing: sample())
        let old = try BoardStore.encode(board)
        XCTAssertTrue(try BoardStore.decode(old).inkGroups.isEmpty)
        board.inkGroups = ["1000.005": UUID().uuidString]
        XCTAssertEqual(try BoardStore.decode(BoardStore.encode(board)).inkGroups, board.inkGroups)
    }

    @MainActor
    func testAccountWorkspacesKeepGuestAndRemoteCopiesSeparate() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        let guest = library.current
        XCTAssertEqual(guest.store.url, root.appending(path: "Notebook.mwpk"))
        try guest.store.save(Board(zoom: 2))
        let original = try Data(contentsOf: guest.store.url)
        try library.activate(subject: "account-a")
        XCTAssertNotEqual(library.current.store.url, guest.store.url)
        XCTAssertTrue(try library.current.store.load().drawing.strokes.isEmpty)
        try library.create(Board(zoom: 3), title: "private")
        let privateBoard = library.current
        let copy = try library.appendRemote(Board(zoom: 1.5), title: "remote")
        XCTAssertEqual(library.current, privateBoard)
        XCTAssertThrowsError(try library.open(guest))
        try library.activate(subject: "account-b")
        XCTAssertFalse(library.books.contains(copy))
        XCTAssertThrowsError(try library.open(privateBoard))
        XCTAssertThrowsError(try library.archive(privateBoard))
        XCTAssertEqual(library.books.count, 1)
        try library.activate(subject: "")
        XCTAssertEqual(guest, library.current)
        XCTAssertEqual(try Data(contentsOf: guest.store.url), original)
        let reopened = Library(root: root)
        try reopened.activate(subject: "account-a")
        XCTAssertEqual(reopened.current, privateBoard)
        XCTAssertEqual(try reopened.current.store.load().zoom, 3)
        XCTAssertEqual(reopened.books.last, copy)
        XCTAssertEqual(try copy.store.load().zoom, 1.5)
    }

    @MainActor
    func testCorruptWorkspaceDoesNotReplaceActiveLibrary() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        let guest = library.current
        try library.activate(subject: "account")
        let index = library.current.directory.appending(path: "Library.json")
        try library.activate(subject: "")
        let invalid = Data("invalid".utf8)
        try invalid.write(to: index)
        XCTAssertThrowsError(try library.activate(subject: "account"))
        XCTAssertEqual(library.workspace, "")
        XCTAssertEqual(library.current, guest)
        XCTAssertEqual(try Data(contentsOf: index), invalid)
    }

    @MainActor
    func testSessionLossStopsAtUnsavedNotebookAndRetries() throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        let guest = library.current
        try library.activate(subject: "account")
        let privateBoard = library.current
        let account = CloudAccount()
        var canSave = false
        account.configureSync(id: privateBoard.id, title: privateBoard.name, library: library,
                              save: { canSave }) { XCTFail("Must not export"); return Data() }
        XCTAssertTrue(account.workspaceLocked)
        XCTAssertFalse(account.backupEnabled)
        XCTAssertEqual(library.current, privateBoard)
        canSave = true
        account.retryWorkspace()
        XCTAssertFalse(account.workspaceLocked)
        XCTAssertEqual(library.current, guest)
        XCTAssertFalse(account.hasSource)
    }
}

extension BoardTests {
    @MainActor
    func testChooseGuestCopyWithoutChangingGuestOrActiveBoard() async throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        try library.create(Board(zoom: 2.5, inkGroups: ["1": "group"]), title: "选中的画板")
        let guest = library.current
        let source = try Data(contentsOf: guest.store.url)
        try library.create(Board(), title: "已归档")
        let archived = library.current
        try library.archive(archived)
        try library.create(Board(), title: "未选中")
        let untouched = library.current
        let index = root.appending(path: "Library.json")
        let initial = try Data(contentsOf: index)
        try library.activate(subject: "owner")
        let active = library.current
        let candidates = try library.guestCandidates()
        XCTAssertTrue(candidates.contains(guest))
        XCTAssertFalse(candidates.contains(archived))
        let added = try await library.copyGuests([guest.id], into: Library.key("owner")) { true }
        let copy = try XCTUnwrap(added.first)
        XCTAssertEqual(added.count, 1)
        XCTAssertEqual(library.current, active)
        XCTAssertNotEqual(copy.id, guest.id)
        XCTAssertNotEqual(copy.directory, guest.directory)
        XCTAssertEqual(copy.name, guest.name)
        XCTAssertEqual(try Data(contentsOf: copy.store.url), source)
        XCTAssertEqual(try copy.store.load().inkGroups, ["1": "group"])
        XCTAssertFalse(library.books.contains { $0.name == untouched.name })
        XCTAssertEqual(try Data(contentsOf: guest.store.url), source)
        XCTAssertEqual(try Data(contentsOf: index), initial)
        try library.activate(subject: "another-account")
        XCTAssertFalse(library.books.contains(copy))
    }

    @MainActor
    func testGuestCopyCancelledAfterStagingAndFailedBatchLeaveNoVisibleOrOrphanedCopies() async throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        try library.create(Board(), title: "second")
        let second = library.current
        try library.create(Board(), title: "first")
        let first = library.current
        let original = try Data(contentsOf: first.store.url)
        try library.activate(subject: "owner")
        let directory = library.current.directory
        let before = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        let owner = library.workspace
        var checks = 0
        do {
            try await library.copyGuests([first.id], into: owner) {
                checks += 1
                return checks < 3
            }
            XCTFail("A stale confirmation must cancel before indexing")
        } catch is CancellationError {}
        XCTAssertEqual(checks, 3)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted(), before)
        let damaged = Data([0, 1, 2, 3])
        try damaged.write(to: second.store.url)
        do {
            try await library.copyGuests([first.id, second.id], into: owner) { true }
            XCTFail("A corrupt file must reject the entire selection")
        } catch {}
        XCTAssertEqual(library.books.count, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted(), before)
        XCTAssertEqual(try Data(contentsOf: first.store.url), original)
        XCTAssertEqual(try Data(contentsOf: second.store.url), damaged)
        try library.activate(subject: "other")
        do {
            try await library.copyGuests([first.id], into: owner) { true }
            XCTFail("A different account must not accept a previous selection")
        } catch is CancellationError {}
        XCTAssertEqual(library.books.count, 1)
    }
}

extension BoardTests {
    @MainActor
    func testSyncHistoryKeepsNativeInkRecoverableAndScoped() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        try library.activate(subject: "fixture-a")
        let first = library.current
        let original = Board(drawing: sample(), zoom: 3, inkGroups: ["sample": "group"])
        try first.store.save(original)
        let oldCanvas = library.canvasID
        try library.installSync(Board(zoom: 2), title: "远端", expected: first, reason: "merge")
        XCTAssertNotEqual(library.canvasID, oldCanvas)
        XCTAssertEqual(library.current.id, first.id)
        XCTAssertEqual(library.current.name, "远端")
        XCTAssertEqual(try first.store.load().zoom, 2)
        let entry = try XCTUnwrap(library.revisions().first)
        let restore = try library.restore(entry)
        XCTAssertNotEqual(restore.id, first.id)
        XCTAssertEqual(try restore.store.load().drawing.strokes.count, 1)
        XCTAssertEqual(try restore.store.load().inkGroups, original.inkGroups)
        XCTAssertEqual(try restore.store.load().zoom, 3)
        XCTAssertEqual(library.current.id, first.id)
        XCTAssertThrowsError(try library.installSync(Board(), title: "过时", expected: first, reason: "merge"))
        try library.activate(subject: "fixture-b")
        XCTAssertTrue(try library.revisions().isEmpty)
        XCTAssertThrowsError(try library.restore(entry))
        XCTAssertEqual(try first.store.load().zoom, 2)
    }
}


extension BoardTests {
    @MainActor
    func testMissingPrimaryIsNotAnEmptyNotebookAndRecoveryPreservesPDFAndInk() throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        let book = library.current
        let page = CGRect(x: 0, y: 0, width: 240, height: 300)
        let pdf = UIGraphicsPDFRenderer(bounds: page).pdfData { $0.beginPage() }
        var file = BoardBlock(kind: .pdf, frame: page, data: pdf, pdfSizes: [page.size])
        let drawing = sample()
        var note = try XCTUnwrap(drawing.strokes.first)
        note.transform = CGAffineTransform(translationX: -4000, y: -4000)
        file.pageInk = [0: PKDrawing(strokes: [note]).dataRepresentation()]
        try book.store.save(Board(drawing: drawing, blocks: [file]))
        try book.store.save(Board())
        try FileManager.default.removeItem(at: book.store.url)

        XCTAssertThrowsError(try book.store.load()) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileReadCorruptFile)
        }
        try library.recoverPrevious(book)
        XCTAssertNotEqual(library.current.id, book.id)
        let restored = try library.current.store.load()
        XCTAssertEqual(restored.drawing.strokes.first?.path.count, 12)
        let document = try XCTUnwrap(restored.blocks.first)
        XCTAssertEqual(document.id, file.id)
        XCTAssertEqual(document.data, pdf)
        let pageInk = try PKDrawing(data: XCTUnwrap(document.pageInk?[0]))
        XCTAssertEqual(pageInk.strokes.first?.path.count, 12)
        XCTAssertEqual(pageInk.strokes.first?.transform, note.transform)
        XCTAssertFalse(FileManager.default.fileExists(atPath: book.store.url.path))
    }
}


extension BoardTests {
    @MainActor
    func testCategoriesPersistAndCannotCrossWorkspaces() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        let original = library.current
        try library.categorize(original, as: "  数学  ")
        let again = Library(root: root)
        XCTAssertEqual(again.categories, ["数学"])
        XCTAssertEqual(again.current.category, "数学")
        try again.categorize(again.current, as: nil)
        XCTAssertTrue(again.categories.isEmpty)
        try again.activate(subject: "other-workspace")
        XCTAssertThrowsError(try again.categorize(original, as: "English"))
    }
}

extension BoardTests {
    @MainActor
    func testRecordingClockRetainsExactSamplesWithoutNotifyingUnrelatedReaders() {
        let clock = RecordingClock()
        let displayed = OSAllocatedUnfairLock(initialState: 0)
        let precise = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking { _ = clock.displayed } onChange: { displayed.withLock { $0 += 1 } }
        withObservationTracking { _ = clock.precise } onChange: { precise.withLock { $0 += 1 } }

        clock.update(0.125, capturing: true)
        XCTAssertEqual(clock.precise, 0.125)
        XCTAssertEqual(clock.displayed, 0.125)
        XCTAssertEqual(displayed.withLock { $0 }, 0)
        clock.update(0.201, capturing: true)
        XCTAssertEqual(displayed.withLock { $0 }, 1)
        XCTAssertEqual(precise.withLock { $0 }, 0)

        withObservationTracking { _ = clock.displayed } onChange: { displayed.withLock { $0 += 1 } }
        clock.update(0.205, capturing: false)
        XCTAssertEqual(displayed.withLock { $0 }, 2)
        XCTAssertEqual(clock.displayed, 0.205)
    }

    @MainActor
    func testSeekingOnlyNotifiesTheSelectedCardsClockReaders() {
        let voice = RecordingSession()
        var audio = Recording()
        audio.clips = [.init(duration: 10, audio: Data())]
        let card = BoardBlock(kind: .recording, recording: audio)
        let other = BoardBlock(kind: .recording, recording: audio)
        voice.open(card)
        let active = OSAllocatedUnfairLock(initialState: 0)
        let idle = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = voice.itemID == card.id ? voice.displayElapsed : 0
        } onChange: { active.withLock { $0 += 1 } }
        withObservationTracking {
            _ = voice.itemID == other.id ? voice.displayElapsed : 0
        } onChange: { idle.withLock { $0 += 1 } }
        var broadcasts = 0
        let token = voice.objectWillChange.sink { _ in broadcasts += 1 }
        defer { token.cancel() }

        voice.open(card, at: 0.125)
        XCTAssertEqual(voice.elapsed, 0.125)
        XCTAssertEqual(voice.displayElapsed, 0.125)
        XCTAssertEqual(active.withLock { $0 }, 1)
        XCTAssertEqual(idle.withLock { $0 }, 0)
        XCTAssertEqual(broadcasts, 0)
    }

    @MainActor
    func testRecordingReviewPreservesPositionAndBlocksSwitchWhileTranscribing() {
        let voice = RecordingSession()
        var audio = Recording()
        audio.clips = [.init(duration: 10, audio: Data())]
        let first = BoardBlock(kind: .recording, recording: audio)
        let other = BoardBlock(kind: .recording, recording: audio)
        voice.open(first, at: 4.25)
        voice.busy = "transcribing"
        XCTAssertTrue(voice.selectForReview(first))
        XCTAssertFalse(voice.selectForReview(other))
        XCTAssertEqual(voice.itemID, first.id)
        XCTAssertEqual(voice.elapsed, 4.25)
        voice.busy = ""
        XCTAssertTrue(voice.selectForReview(other))
        XCTAssertEqual(voice.itemID, other.id)
        XCTAssertEqual(voice.elapsed, 0)
    }

    @MainActor
    func testShelfRenameDoesNotSwitchOrReviveAnotherBoard() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        let first = library.current
        try library.categorize(first, as: "音乐")
        try library.create(Board(), title: "Reading")
        let active = library.current
        try library.rename(first, to: "  乐理  ")
        XCTAssertEqual(library.current, active)
        let renamed = try XCTUnwrap(library.books.first { $0.id == first.id })
        XCTAssertEqual(renamed.name, "乐理")
        XCTAssertEqual(renamed.category, "音乐")
        XCTAssertEqual(renamed.waitingForName, false)
        try library.rename(renamed, to: "  \n ")
        let reloaded = Library(root: root)
        XCTAssertEqual(reloaded.current, active)
        XCTAssertEqual(reloaded.books.last, renamed)
        try library.archive(renamed)
        XCTAssertThrowsError(try library.rename(renamed, to: "Archived"))
        try library.activate(subject: "other-workspace")
        XCTAssertThrowsError(try library.rename(active, to: "Cross-workspace"))
    }
}

extension BoardTests {
    func testJournalReplaysOnceAndCannotFollowANewerCheckpoint() throws {
        let id = try store.save(Board(drawing: sample()))
        let before = try Data(contentsOf: store.url)
        let tail = store.url.appendingPathExtension("ink")
        try store.saveSuffix(sample().strokes, zoom: 2, center: .zero, base: id)
        XCTAssertEqual(try Data(contentsOf: store.url), before)
        XCTAssertEqual(try store.load().drawing.strokes.count, 2)
        let interrupted = try Data(contentsOf: tail)
        try store.save(store.load())
        try interrupted.write(to: tail)
        XCTAssertEqual(try store.load().drawing.strokes.count, 2)
        XCTAssertEqual(try store.load().zoom, 2)
        XCTAssertThrowsError(try store.save(Board(zoom: .nan)))
        XCTAssertEqual(try store.load().drawing.strokes.count, 2)
    }

    @MainActor
    func testAutomaticHistoryBoundAndIsolation() throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        let book = library.current
        try book.store.save(Board(drawing: sample()))
        try library.snapshotHistory(reason: "manual")
        for i in 0..<15 {
            try book.store.archiveAutosave(now: Date().addingTimeInterval(Double(i) * 301))
        }
        let history = try library.revisions()
        XCTAssertEqual(history.filter { $0.reason == "auto" }.count, 12)
        XCTAssertTrue(history.contains { $0.reason == "manual" })
        let entry = try XCTUnwrap(history.first)
        let copy = try library.restore(entry)
        XCTAssertEqual(try copy.store.load().drawing.strokes.count, 1)
        XCTAssertEqual(library.current.id, book.id)
        try library.activate(subject: "other")
        XCTAssertThrowsError(try library.restore(entry))
    }
}

extension BoardTests {
    func testInkLayoutAndMathPreserveInput() throws {
        let original = sample()
        var second = sample().strokes[0]
        second.transform = CGAffineTransform(translationX: 25, y: 60)
        let ink = PKDrawing(strokes: original.strokes + [second])
        let output = InkArrangement(ink, groups: [:]).arranged(.lines, factor: 1)
        XCTAssertEqual(output.strokes[0].renderBounds.minX, output.strokes[1].renderBounds.minX, accuracy: 0.01)
        XCTAssertEqual(output.strokes.map(\.groupKey), ink.strokes.map(\.groupKey))
        XCTAssertEqual(ink.strokes[1].transform.tx, 25)
        XCTAssertEqual(InkMath.latex("√(x−1)"), "\\sqrt{x-1}")
        XCTAssertEqual(InkMath.latex("a/b"), "\\frac{a}{b}")
        let points = InkMath.curve("f(x)=\\sqrt{x+1}")
        XCTAssertEqual(points.count, 241)
        XCTAssertEqual(points.dropFirst(120).first ?? nil, 1)
        XCTAssertTrue(InkMath.curve("x+alert(1)").isEmpty)
    }
}

extension BoardTests {
    func testOfflineLessonKeepsPrivateTextOutOfMarkup() throws {
        let text = "</script><img src=x onerror=alert(1)>"
        let cue = Recording.Cue(time: 0.25, text: text)
        let clip = Recording.Clip(duration: 1, audio: Data(repeating: 123, count: 200_000))
        let recording = Recording(clips: [clip], transcript: [cue])
        let board = Board(drawing: sample(), blocks: [.init(kind: .recording, title: text, recording: recording)])
        let file = store.url.appendingPathExtension("html")
        try ClassroomExport.write(board, name: text, to: file)
        let html = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(html.contains(text))
        XCTAssertTrue(html.contains(clip.audio.base64EncodedString()))
        XCTAssertTrue(html.contains("default-src 'none'"))
    }
}

extension BoardTests {
    @MainActor
    func testInterruptedRecordingIsNotDiscardedOrReused() throws {
        let folder = store.url.appendingPathExtension("voice")
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let audio = Data("incomplete".utf8)
        try audio.write(to: folder.appending(path: "00000.m4a"))
        XCTAssertTrue(try RecordingSession.retireDraft(folder, complete: 0))
        XCTAssertFalse(manager.fileExists(atPath: folder.path))
        let controller = CanvasController(store: store)
        let preserved = try XCTUnwrap(controller.voice.interruptedFiles.first)
        XCTAssertEqual(try Data(contentsOf: preserved), audio)
        let other = CanvasController(store: BoardStore(url: store.url.appendingPathExtension("other")))
        XCTAssertTrue(other.voice.interruptedFiles.isEmpty)
    }

    @MainActor
    func testCorruptJournalRecoversPreviousBaseAndSuffixWithoutOverwriting() throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        let book = library.current
        let base = try book.store.save(Board(drawing: sample()))
        try book.store.saveSuffix(sample().strokes, zoom: 3, center: .zero, base: base)
        let next = try book.store.save(Board(drawing: sample()))
        try book.store.saveSuffix([], zoom: 4, center: .zero, base: next)
        let current = try Data(contentsOf: book.store.url)
        let tail = book.store.url.appendingPathExtension("ink")
        let damaged = Data([1, 2])
        try damaged.write(to: tail, options: .atomic)
        XCTAssertThrowsError(try book.store.load())
        try library.recoverPrevious(book)
        XCTAssertNotEqual(library.current.id, book.id)
        let restored = try library.current.store.load()
        XCTAssertEqual(restored.zoom, 3)
        XCTAssertEqual(restored.drawing.strokes.count, 2)
        XCTAssertEqual(try Data(contentsOf: book.store.url), current)
        XCTAssertEqual(try Data(contentsOf: tail), damaged)
        XCTAssertThrowsError(try library.recoverPrevious(book))
    }
}

extension BoardTests {
    func testGraphPowerBindsBeforeUnarySignWithoutChangingSpreadsheets() {
        let values = InkMath.curve("y=-x^2")
        XCTAssertEqual(values.count, 241)
        XCTAssertEqual(values.dropFirst(160).first ?? nil, -4)
        XCTAssertEqual(SheetFormula.curveValue("(-2)^2"), 4)
        XCTAssertEqual(SheetFormula.curveValue("2^-2"), 0.25)
        XCTAssertEqual(SheetFormula.curveValue("2^3^2"), 512)
        XCTAssertEqual(SheetFormula.arithmetic("-2^2"), 4)
    }

    func testSpacedAndTabularLayoutKeepSeparatedGroupMembersTogether() {
        let left = sample().strokes[0]
        var right = sample().strokes[0]
        right.transform = CGAffineTransform(translationX: 150, y: 0)
        let group = [left.groupKey: "one"].merging([right.groupKey: "one"]) { old, _ in old }
        let layout = InkArrangement(PKDrawing(strokes: [left, right]), groups: group)
        for mode in [InkArrangement.Mode.spacing, .table] {
            let result = layout.arranged(mode, factor: 2).strokes
            XCTAssertEqual(result[1].transform.tx - result[0].transform.tx, 150, accuracy: 0.01)
        }
    }

    @MainActor
    func testSystemNavigationWaitsForLoadButCanLeaveDamagedBoard() throws {
        try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0]).write(to: store.url)
        let c = CanvasController(store: store)
        XCTAssertFalse(c.isViewLoaded)
        XCTAssertTrue(c.canLeaveWithoutLoading)
        XCTAssertFalse(c.canLeaveAfterLoad)
        c.loadViewIfNeeded()
        XCTAssertFalse(c.canLeaveWithoutLoading)
        c.restore()
        XCTAssertFalse(c.ready)
        XCTAssertTrue(c.canLeaveAfterLoad)
        XCTAssertEqual(try Data(contentsOf: store.url), Data([0]))
    }

    @MainActor
    func testInactivitySavePersistsLatestEditAcrossTransition() async throws {
        try store.save(Board())
        let controller = CanvasController(store: store)
        controller.view.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        controller.view.layoutIfNeeded()
        if !controller.ready { controller.restore() }
        var block = BoardBlock(kind: .text, text: "before inactivity")
        controller.apply(block)
        controller.saveForInactivity()
        block.text = "latest after first save started"
        controller.apply(block, centerNew: false)
        controller.saveForInactivity()
        for _ in 0..<80 {
            if controller.status == .saved { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(controller.status, .saved)
        XCTAssertEqual(try store.load().blocks.map(\.text), [block.text])
    }

    @MainActor
    func testPendingAutosaveAndSynchronousSaveCannotAdoptAnExternalCheckpoint() throws {
        try store.save(Board())
        let controller = openBoard()
        if !controller.ready { controller.restore() }
        let local = BoardBlock(kind: .text, text: "uncommitted local edit")
        controller.apply(local)
        let external = BoardBlock(kind: .text, text: "external replacement")
        try store.save(Board(blocks: [external]))
        let externalFiles = try store.journalFiles()

        // Queue the stale autosave, then force a synchronous save before its
        // main-queue completion can run. Neither may adopt the external ticket.
        controller.saveForInactivity()
        controller.save()
        XCTAssertEqual(controller.status, .failed)
        XCTAssertEqual(try store.journalFiles(), externalFiles)
        XCTAssertEqual(try store.load().blocks.map(\.text), [external.text])
        XCTAssertEqual(controller.allBlocks.map(\.text), [local.text])
    }

    @MainActor
    func testAutosaveCheckpointsRestoredPageInkBeforeNewStrokes() async throws {
        let rect = CGRect(x: 0, y: 0, width: 240, height: 300)
        let pdf = UIGraphicsPDFRenderer(bounds: rect).pdfData { $0.beginPage() }
        var file = BoardBlock(kind: .pdf, frame: rect, data: pdf, pdfSizes: [rect.size])
        var note = sample().strokes[0]
        note.transform = CGAffineTransform(translationX: -4000, y: -4000)
        file.pageInk = [0: PKDrawing(strokes: [note]).dataRepresentation()]
        try store.save(Board(blocks: [file]))
        let c = CanvasController(store: store)
        c.view.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        c.view.layoutIfNeeded()
        if !c.ready { c.restore() }
        XCTAssertEqual(c.drawing.strokes.count, 1)
        let point = CGPoint(x: c.drawing.bounds.midX, y: c.drawing.bounds.midY)
        var model = InkModel(zoom: 1, size: 4, angle: 0, instrument: .pen)
        model.update([InkSample(point: point, time: 0, force: 0.5, altitude: .pi / 2, azimuth: 0, roll: 0)], ending: true)
        c.appendInk(try XCTUnwrap(model.stroke(color: .blue)))
        for _ in 0..<100 {
            if c.status == .saved { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(c.status, .saved)
        let loaded = try store.load()
        XCTAssertNil(loaded.blocks.first?.pageInk)
        XCTAssertEqual(loaded.drawing.strokes.count, 2)
        XCTAssertTrue(loaded.drawing.strokes.last?.hasMilesFootprint == true)
    }
}

extension BoardTests {
    func testNativeJournalRequiresUnchangedPrefix() throws {
        let old = sample()
        let addition = sample()
        var current = old
        current.strokes.append(contentsOf: addition.strokes)
        let suffix = try XCTUnwrap(BoardStore.verifiedAppend(current, after: old))
        XCTAssertEqual(suffix.count, 1)
        let base = try store.save(Board(drawing: old))
        try store.saveSuffix(suffix, zoom: 1, center: Board().center, base: base)
        XCTAssertEqual(try store.load().drawing.strokes.count, 2)
        current.strokes[0].transform = CGAffineTransform(translationX: 40, y: 0)
        XCTAssertNil(BoardStore.verifiedAppend(current, after: old))
        XCTAssertNil(BoardStore.verifiedAppend(old, after: current))
        XCTAssertNil(BoardStore.verifiedAppend(old, after: old))
    }

    @MainActor
    private func awaitAutosave(_ board: CanvasController) async throws {
        for _ in 0..<100 where board.status != .saved {
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertEqual(board.status, .saved)
    }

    @MainActor
    func testNativeAppendAndViewportAutosavesKeepCumulativeInk() async throws {
        let seed = sample()
        try store.save(Board(drawing: seed))
        let checkpoint = try Data(contentsOf: store.url)
        let board = openBoard()
        if !board.ready { board.restore() }

        for dx in [CGFloat(32), 64] {
            board.canvasViewDidBeginUsingTool(board.canvas)
            var live = board.canvas.drawing
            let nib = sample().transformed(using: CGAffineTransform(translationX: board.inkOrigin.x + dx,
                                                                    y: board.inkOrigin.y)).strokes[0]
            live.strokes.append(nib)
            board.canvas.drawing = live
            board.canvasViewDrawingDidChange(board.canvas)
            board.canvasViewDidEndUsingTool(board.canvas)
            try await awaitAutosave(board)
            XCTAssertEqual(try Data(contentsOf: store.url), checkpoint)
            let saved = try store.load()
            XCTAssertEqual(saved.drawing.strokes.count, dx == 32 ? 2 : 3)
            let stroke = try XCTUnwrap(saved.drawing.strokes.last)
            let first = try XCTUnwrap(stroke.path.first)
            XCTAssertEqual(first.location.applying(stroke.transform).x, 4080 + dx, accuracy: 0.01)
        }

        let revision = board.savedContentRevision
        board.setZoom(1.75)
        try await awaitAutosave(board)
        XCTAssertEqual(try Data(contentsOf: store.url), checkpoint)
        let afterPan = try store.load()
        XCTAssertEqual(afterPan.drawing.strokes.count, 3)
        XCTAssertEqual(afterPan.zoom, 1.75, accuracy: 0.01)
        XCTAssertEqual(board.savedContentRevision, revision)
    }

    @MainActor
    func testNativeAppendWithCorrectionInSavedTailWritesNewCheckpoint() async throws {
        try store.save(Board(drawing: sample()))
        let checkpoint = try Data(contentsOf: store.url)
        let board = openBoard()
        if !board.ready { board.restore() }

        board.canvasViewDidBeginUsingTool(board.canvas)
        var first = board.canvas.drawing
        first.strokes.append(sample().transformed(using: CGAffineTransform(
            translationX: board.inkOrigin.x, y: board.inkOrigin.y)).strokes[0])
        board.canvas.drawing = first
        board.canvasViewDrawingDidChange(board.canvas)
        board.canvasViewDidEndUsingTool(board.canvas)
        try await awaitAutosave(board)
        XCTAssertEqual(try Data(contentsOf: store.url), checkpoint)

        // Simulate a delayed correction on a previously journaled stroke
        // arriving in the same native transaction as an additional stroke.
        board.canvasViewDidBeginUsingTool(board.canvas)
        var corrected = board.canvas.drawing
        corrected.strokes[1].transform = corrected.strokes[1].transform.translatedBy(x: 25, y: 0)
        corrected.strokes.append(first.strokes[1])
        board.canvas.drawing = corrected
        board.canvasViewDrawingDidChange(board.canvas)
        board.canvasViewDidEndUsingTool(board.canvas)
        try await awaitAutosave(board)
        XCTAssertNotEqual(try Data(contentsOf: store.url), checkpoint)
        XCTAssertTrue(store.journalStamp.isEmpty)
        let loaded = try store.load()
        XCTAssertEqual(loaded.drawing.strokes.count, 3)
        let changed = loaded.drawing.strokes[1]
        XCTAssertEqual(try XCTUnwrap(changed.path.first).location.applying(changed.transform).x, 4105, accuracy: 0.01)
    }

    @MainActor
    func testViewportReusesExactCommittedInkAndRejectsStaleArchive() throws {
        let base = try store.save(Board())
        var brush = InkModel(zoom: 1, size: 4, angle: 0, instrument: .pen)
        brush.update([InkSample(point: .zero, time: 0, force: 0.5, altitude: .pi / 2, azimuth: 0, roll: 0)],
                     ending: true)
        let solid = try XCTUnwrap(brush.stroke(color: .blue))
        XCTAssertTrue(solid.hasMilesFootprint)
        let suffix = BoardStore.InkSuffix(sample().strokes + [solid])
        let first = try store.saveInkSuffix(suffix, zoom: 1, center: .zero, base: base,
                                            expected: store.journalFiles())
        let journal = store.url.appendingPathExtension("ink")
        func envelope() throws -> [String: Any] {
            let raw = try Data(contentsOf: journal)
            let header = Data(base.uuidString.utf8)
            XCTAssertTrue(raw.starts(with: header))
            let plist = try PropertyListSerialization.propertyList(from: Data(raw.dropFirst(header.count)),
                                                                    options: [], format: nil)
            return try XCTUnwrap(plist as? [String: Any])
        }
        let before = try envelope()
        let center = CGPoint(x: 75, y: 132)
        let moved = try store.saveInkSuffix(first.suffix, zoom: 2, center: center, base: base, expected: first.files)
        let after = try envelope()
        XCTAssertEqual(try XCTUnwrap(before["strokes"] as? Data), try XCTUnwrap(after["strokes"] as? Data))
        XCTAssertEqual(before["solidIndices"] as? [Int], [1])
        XCTAssertEqual(after["solidIndices"] as? [Int], [1])
        let board = try store.load()
        XCTAssertEqual(board.center, center)
        XCTAssertEqual(board.zoom, 2)
        XCTAssertEqual(board.drawing.strokes.count, suffix.strokes.count)
        // Neither the old receipt nor pairing an old ticket with a newer receipt may overwrite the new journal.
        for receipt in [first.files, moved.files] {
            XCTAssertThrowsError(try store.saveInkSuffix(first.suffix, zoom: 3, center: .zero, base: base,
                                                         expected: receipt)) { XCTAssertTrue($0 is BoardStore.SaveConflict) }
        }
        XCTAssertThrowsError(try store.saveInkSuffix(moved.suffix, zoom: 3, center: .zero, base: UUID(),
                                                     expected: moved.files))
        var otherBook = try XCTUnwrap(store)
        otherBook.bookID = UUID()
        XCTAssertThrowsError(try otherBook.saveInkSuffix(moved.suffix, zoom: 3, center: .zero, base: base,
                                                         expected: moved.files))
        XCTAssertEqual(try store.journalFiles(), moved.files)
    }

    func testJournalLimitIncludesExistingTailAndRejectsOldTicket() throws {
        let ink = sample()
        let base = try store.save(Board(drawing: ink))
        let oldTicket = try store.journalFiles()
        var larger = ink
        larger.strokes.append(contentsOf: ink.strokes)
        let last = try XCTUnwrap(ink.strokes.last)
        XCTAssertEqual(BoardStore.cumulativeSuffix(larger, after: ink,
                                                     keeping: Array(repeating: last, count: 127), origin: .zero)?.count, 128)
        XCTAssertNil(BoardStore.cumulativeSuffix(larger, after: ink,
                                                  keeping: Array(repeating: last, count: 128), origin: .zero))
        try store.saveSuffix(ink.strokes, zoom: 2, center: .zero, base: base, expected: oldTicket)
        XCTAssertThrowsError(try store.saveSuffix([], zoom: 3, center: .zero, base: base, expected: oldTicket))
        XCTAssertEqual(try store.load().drawing.strokes.count, 2)
        XCTAssertEqual(try store.load().zoom, 2)
        let previous = try store.journalFiles()
        _ = try store.save(Board(drawing: larger, zoom: 4))
        XCTAssertThrowsError(try store.saveSuffix([], zoom: 5, center: .zero, base: base, expected: previous))
        XCTAssertThrowsError(try store.save(Board(drawing: ink, zoom: 5), expected: previous)) {
            XCTAssertTrue($0 is BoardStore.SaveConflict)
        }
        XCTAssertEqual(try store.load().zoom, 4)
    }

    @MainActor
    func testReopenedJournalCompactsBeforeAnotherSave() async throws {
        let base = try store.save(Board(drawing: sample()))
        try store.saveSuffix(sample().strokes, zoom: 2, center: CGPoint(x: 4080, y: 4100), base: base)
        XCTAssertNil(try store.load().baseline)
        let reopened = openBoard()
        if !reopened.ready { reopened.restore() }
        reopened.setZoom(2.5)
        try await awaitAutosave(reopened)
        let saved = try store.load()
        XCTAssertEqual(saved.drawing.strokes.count, 2)
        XCTAssertEqual(saved.zoom, 2.5, accuracy: 0.01)
        XCTAssertTrue(store.journalStamp.isEmpty)
    }

    @MainActor
    func testViewportSaveDoesNotHidePendingContentOrTriggerIndexing() async throws {
        try store.save(Board())
        let board = openBoard()
        if !board.ready { board.restore() }
        for level in 1...20 { board.setZoom(1 + CGFloat(level) / 20) }
        board.save()
        XCTAssertEqual(board.savedContentRevision, 0)
        XCTAssertEqual(try store.load().zoom, 2, accuracy: 0.01)
        board.replaceInk(sample())
        board.setZoom(1.5)
        let start = ContinuousClock.now
        while board.status == .pending && start.duration(to: .now) < .seconds(8) {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(board.status, .saved)
        XCTAssertGreaterThan(board.savedContentRevision, 0)
        let saved = try store.load()
        XCTAssertEqual(saved.drawing.strokes.count, 1)
        XCTAssertEqual(saved.zoom, 1.5, accuracy: 0.01)
    }
}

extension BoardTests {
    func testQuickFormulaUsesFormalGraphExpression() throws {
        let curve = InkMath.curve("y=sin(x)")
        XCTAssertEqual(curve.count, 241)
        let graph = try XCTUnwrap(GraphFunction(GraphLayer(kind: .formula, text: "y=sin(x)"), MathGraph()))
        XCTAssertEqual(try XCTUnwrap(curve[140]), graph.eval(1), accuracy: 1e-9)
        XCTAssertNil(InkMath.curve("y=1/x")[120])
        XCTAssertNil(InkMath.curve("y=sqrt(x)")[100])
        XCTAssertTrue(InkMath.curve("x^2+y^2=4").isEmpty)
    }
}
