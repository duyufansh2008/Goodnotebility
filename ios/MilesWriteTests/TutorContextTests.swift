import XCTest
@testable import MilesWrite

final class TutorContextTests: XCTestCase {
    func testCollapsedTutorIgnoresKeysOwnedByRecordingSettingsOrAnotherTextEditor() {
        XCTAssertTrue(TutorCanvasShortcutScope.mayHandleKey(activeWindow: true, presentedSurface: false, recordingSurface: false, competingInput: false))
        XCTAssertFalse(TutorCanvasShortcutScope.mayHandleKey(activeWindow: true, presentedSurface: false, recordingSurface: true, competingInput: false))
        XCTAssertFalse(TutorCanvasShortcutScope.mayHandleKey(activeWindow: true, presentedSurface: false, recordingSurface: false, competingInput: true))
        XCTAssertFalse(TutorCanvasShortcutScope.mayHandleKey(activeWindow: true, presentedSurface: true, recordingSurface: false, competingInput: false))
        XCTAssertFalse(TutorCanvasShortcutScope.mayHandleKey(activeWindow: false, presentedSurface: false, recordingSurface: false, competingInput: false))
    }

    func testCollapsedTutorNeverYieldsToolKeysToAnotherSessionOrABusyCanvas() {
        let book = UUID(), here = TutorCanvasShortcutScope(generation: 1, workspace: "guest", book: book, canvas: "a")
        XCTAssertTrue(TutorCanvasShortcutScope.permits(here, collapsedAt: here, idleAt: here, canvasSafe: true))
        XCTAssertFalse(TutorCanvasShortcutScope.permits(here, collapsedAt: nil, idleAt: here, canvasSafe: true))
        XCTAssertFalse(TutorCanvasShortcutScope.permits(here, collapsedAt: here, idleAt: nil, canvasSafe: true))
        XCTAssertFalse(TutorCanvasShortcutScope.permits(here, collapsedAt: here, idleAt: here, canvasSafe: false))
        for changed in [TutorCanvasShortcutScope(generation: 2, workspace: "guest", book: book, canvas: "a"),
                        .init(generation: 1, workspace: "other", book: book, canvas: "a"),
                        .init(generation: 1, workspace: "guest", book: UUID(), canvas: "a"),
                        .init(generation: 1, workspace: "guest", book: book, canvas: "b")] {
            XCTAssertFalse(TutorCanvasShortcutScope.permits(changed, collapsedAt: here, idleAt: here, canvasSafe: true))
            XCTAssertFalse(TutorCanvasShortcutScope.permits(changed, collapsedAt: here, idleAt: changed, canvasSafe: true))
        }
    }

    func testHistoryExportAcceptsOnlyTheShownConversationInTheOriginalUnlockedSession() {
        let book = UUID(), conversation = UUID()
        let scope = TutorHistoryTicket.Scope(generation: 1, workspace: "guest", book: book, board: "page")
        let ticket = TutorHistoryTicket(scope: scope, displayed: [conversation])
        XCTAssertTrue(ticket.permits(conversation, in: scope))
        XCTAssertFalse(ticket.permits(UUID(), in: scope))
        XCTAssertFalse(ticket.permits(conversation, in: nil))
        XCTAssertFalse(ticket.permits(conversation, in: .init(generation: 2, workspace: "guest", book: book, board: "page")))
        XCTAssertFalse(ticket.permits(conversation, in: .init(generation: 1, workspace: "other", book: book, board: "page")))
        XCTAssertFalse(ticket.permits(conversation, in: .init(generation: 1, workspace: "guest", book: UUID(), board: "page")))
        XCTAssertFalse(ticket.permits(conversation, in: .init(generation: 1, workspace: "guest", book: book, board: "other-page")))
    }

    func testAvailableToolsUseExactReadCountsAndIgnoreIneligibleItems() throws {
        func available(_ items: [TutorJSON], _ reads: [TutorJSON], adaptive: Bool = true) throws -> Set<String> {
            let board: TutorJSON = ["items": items, "reads": reads, "adaptive": adaptive, "canSearch": true]
            let definitions = try TutorCompletion.tools(for: ["board": board, "language": "en"])
            let names = definitions.compactMap { ($0["function"] as? TutorJSON)?["name"] as? String }
            return Set(names).intersection(["inspect", "edit", "search", "read_pages"])
        }
        let locked: TutorJSON = ["kind": "audio_locked", "ref": 1, "pages": 4]
        let excerpt: TutorJSON = ["kind": "excerpt", "ref": 1, "pages": 4]
        let recording: TutorJSON = ["kind": "recording", "ref": 2, "pages": 2]
        let text: TutorJSON = ["kind": "text_block", "ref": 3, "pages": 1]
        let duplicate: [TutorJSON] = [["ref": 2, "page": 1], ["ref": 2, "page": 1]]
        XCTAssertEqual(try available([], []), [])
        XCTAssertEqual(try available([locked, excerpt, ["ref": "1"]], [["ref": 1]]), [])
        XCTAssertEqual(try available([recording], duplicate), [])
        XCTAssertEqual(try available([recording], [["ref": 2], ["ref": 99]]), ["inspect", "search", "read_pages"])
        XCTAssertEqual(try available([text], [["ref": 99], ["ref": "3"]]), ["inspect", "search"])
        XCTAssertEqual(try available([["kind": "text_block", "ref": 3, "pages": Double.nan]], []), ["inspect", "search"])
        XCTAssertEqual(try available([locked, ["kind": "text_block", "ref": 1, "pages": 0]],
                                     [["ref": 1], ["ref": 1]]), ["edit"])
        // A readable kind in the skipped suffix still counts for the separate read_pages decision.
        XCTAssertEqual(try available([["kind": "text_block", "ref": 3, "pages": 4], recording],
                                     [["ref": 3]]), ["inspect", "edit", "search", "read_pages"])
        XCTAssertEqual(try available([text, recording], [["ref": 3]]), ["inspect", "edit", "search", "read_pages"])
        XCTAssertEqual(try available([text, recording], [["ref": 3], ["ref": 2]], adaptive: false), ["edit"])
        XCTAssertThrowsError(try available([text], duplicate + [["ref": 3]], adaptive: false))
    }

    func testPersonalMemoryAndLongThreadsAreSeparated() throws {
        let key = UUID().uuidString
        let memory = TutorMemory(background: "Physics", preferences: "Hints first")
        defer { try? FileManager.default.removeItem(at: TutorMemory.location(key)) }
        try memory.save(key)
        XCTAssertEqual(try TutorMemory.load(key), memory)
        XCTAssertEqual(try TutorMemory.load(key + "-guest").prompt, "")
        var thread = TutorThread()
        for q in ["mass = 5 kg", "actually mass = 6 kg", "next", "step", "continue"] {
            thread.turns.append(TutorTurn(question: q, answer: "yes", sources: [], output: nil, providerID: "x"))
        }
        XCTAssertTrue(thread.recall("mass", provider: "x").contains("6 kg"))
        XCTAssertEqual(thread.recall("mass", provider: "y"), "")
        try thread.remember("biology", provider: "x")
        XCTAssertEqual(thread.study(provider: "x", question: "algebra", ink: "", recognized: ""), "")
    }

    func testMigrateArchiveAndRemoveDeletedTurns() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "sample.plist")
        let turn = TutorTurn(question: "abc", answer: "def", sources: [], output: nil)
        let thread = TutorThread(turns: [turn])
        try PropertyListEncoder().encode([thread]).write(to: url)
        let old = try TutorArchive.load(url)
        try TutorArchive.store(old, url: url)
        XCTAssertEqual(try TutorArchive.load(url).first?.turns.first?.answer, "def")
        try TutorArchive.store([], url: url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: TutorArchive.file(url, turn.id).path))
    }

    @MainActor
    func testOverwriteRequiresSeparateConsent() throws {
        var sheet = BoardBlock(kind: .sheet, rows: [["1", "2"]])
        sheet.formulaCells = [1:"=A1*2"]
        let edit = try Tutor.edit(sheet, change: ["action": "cells", "cells": [["row":1,"column":2,"value":9]]])
        XCTAssertTrue(edit.overwritesFormula)
        XCTAssertEqual(edit.original.formulaCells?[1], "=A1*2")
        XCTAssertTrue(edit.summary.contains("=A1*2"))
        var pending: TutorEdit? = edit
        XCTAssertNil(try TutorEdit.consume(&pending, proposal: edit.id, confirmed: false, current: [sheet]))
        XCTAssertNil(try TutorEdit.consume(&pending, proposal: UUID(), confirmed: true, current: [sheet]))
        XCTAssertEqual(pending?.id, edit.id)
        var newer = sheet
        newer.rows[0][0] = "3"
        XCTAssertThrowsError(try TutorEdit.consume(&pending, proposal: edit.id, confirmed: true, current: [newer]))
        XCTAssertNil(pending)
        pending = edit
        let result = try XCTUnwrap(TutorEdit.consume(&pending, proposal: edit.id, confirmed: true, current: [sheet]))
        XCTAssertNil(result.formulaCells?[1])
        XCTAssertEqual(result.numberCells?[1], 9)
        XCTAssertNil(try TutorEdit.consume(&pending, proposal: edit.id, confirmed: true, current: [sheet]))
    }

    @MainActor
    func testConfirmedReplacementUndoesAndReopensWithOriginalFormula() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = BoardStore(url: root.appending(path: "sheet.mwpk"))
        var sheet = BoardBlock(kind: .sheet, rows: [["1", "2"]])
        sheet.numberCells = [0: 1, 1: 2]
        sheet.formulaCells = [1: "=A1*2"]
        try store.save(Board(blocks: [sheet]))
        let board = CanvasController(store: store)
        board.view.frame = CGRect(x: 0, y: 0, width: 740, height: 560)
        board.view.layoutIfNeeded()
        if !board.ready { board.restore() }
        let original = try XCTUnwrap(board.blocks.first)
        let edit = try Tutor.edit(original, change: ["action":"cells","cells":[["row":1,"column":2,"value":9]]])
        var pending: TutorEdit? = edit
        board.apply(try XCTUnwrap(TutorEdit.consume(&pending, proposal: edit.id, confirmed: true, current: board.blocks)))
        XCTAssertEqual(board.blocks.first?.numberCells?[1], 9)
        board.undo()
        board.save()
        XCTAssertEqual(board.status, .saved)
        let reopened = try XCTUnwrap(store.load().blocks.first)
        XCTAssertEqual(reopened.id, sheet.id)
        XCTAssertEqual(reopened.formulaCells?[1], "=A1*2")
        XCTAssertEqual(reopened.rows, sheet.rows)
        XCTAssertEqual(reopened.numberCells?[1], 2)
    }
}
