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

    @MainActor
    func testCustomTutorDistinguishesACompletedEmptyReplyWithoutResending() async throws {
        let profile = try TutorProfile(endpoint: "https://provider.invalid/v1", key: "synthetic-reply-key",
                                       assistant: "fixture", naming: "fixture")
        let body: TutorJSON = ["question": "Synthetic response fixture", "language": "en",
                               "nativeTutor": 2, "intent": "plan"]
        var requests = 0
        var updates = [String]()

        @MainActor
        func receive(_ bytes: Data, verify: @escaping @MainActor () throws -> Void = {}) async throws -> TutorStream {
            try await TutorProvider.respond(profile, naming: false, body: body, verify: verify,
                                            transport: { request in
                requests += 1
                XCTAssertEqual(request.url?.host, "provider.invalid")
                return bytes
            }, update: { updates.append($0) })
        }

        func json(_ message: TutorJSON, finish: String = "stop") throws -> Data {
            try JSONSerialization.data(withJSONObject: ["choices": [["finish_reason": finish, "message": message]]])
        }

        do {
            _ = try await receive(Data()) { throw CancellationError() }
            XCTFail("A refused pre-send check cannot be an empty provider reply.")
        } catch is CancellationError {}
        XCTAssertEqual(requests, 0)

        let emptyExamples = [
            try json([:]),
            try json(["content": NSNull()]),
            try json(["content": "  \n ", "tool_calls": [TutorJSON]()])
        ]
        for bytes in emptyExamples {
            let before = requests
            do {
                _ = try await receive(bytes)
                XCTFail("A completed empty reply must remain a failure.")
            } catch {
                XCTAssertEqual(error.localizedDescription, TutorError("回答为空，请重试", table: "Assistant").localizedDescription)
            }
            XCTAssertEqual(requests, before + 1, "Do not dispatch a second request after a completed response.")
        }
        XCTAssertTrue(updates.isEmpty)

        let beforeText = requests
        let plain = try await receive(json(["content": "  A normal scripted answer.  "]))
        XCTAssertEqual(plain.answer, "  A normal scripted answer.  ")
        XCTAssertNil(plain.proposal)
        XCTAssertEqual(updates, [plain.answer])
        XCTAssertEqual(requests, beforeText + 1)

        let args = #"{"answer":"Check this preview.","operations":[{"action":"text","target":"new","brush":"auto","color":"auto","width":0,"box":[],"value":"fixture"}]}"#
        let beforeProposal = requests
        let planned = try await receive(json([
            "content": NSNull(),
            "tool_calls": [["function": ["name": "canvas_plan", "arguments": args]]]
        ], finish: "tool_calls"))
        XCTAssertEqual(planned.proposal?["kind"] as? String, "canvas_plan")
        XCTAssertEqual(planned.proposal?["place"] as? Bool, false)
        XCTAssertEqual(requests, beforeProposal + 1)

        let beforeInvalid = requests
        do {
            _ = try await receive(json(["content": NSNull(), "tool_calls": [["function": ["name": "canvas_plan", "arguments": "{"]]]],
                                       finish: "tool_calls"))
            XCTFail("Do not treat an invalid tool request as an empty model reply.")
        } catch {
            XCTAssertEqual(error.localizedDescription, TutorError("助教返回的工具请求不完整或不兼容，请重试。", table: "Assistant").localizedDescription)
        }
        XCTAssertEqual(requests, beforeInvalid + 1)

        let unsupported: [TutorJSON] = [
            ["content": ["not": "plain text"]],
            ["content": NSNull(), "refusal": "not a response"],
            ["content": NSNull(), "function_call": ["name": "canvas_plan"]]
        ]
        for message in unsupported {
            let before = requests
            do {
                _ = try await receive(json(message))
                XCTFail("Do not classify an unsupported provider response as an empty reply.")
            } catch {
                XCTAssertEqual(error.localizedDescription, TutorError().localizedDescription)
            }
            XCTAssertEqual(requests, before + 1)
        }
        // The streaming accumulator cannot currently distinguish these unsupported
        // fields from silence after normalization. None opts into the direct JSON diagnosis.
        let normalizedControls: [String?] = [
            nil,
            #"data: {"choices":[{"delta":{"refusal":"example"},"finish_reason":"stop"}]}"#,
            #"data: {"choices":[{"delta":{"function_call":{"name":"canvas_plan","arguments":"{}"}},"finish_reason":"stop"}]}"#,
            #"data: {"choices":[{"delta":{"content":[{"type":"text","text":"example"}]},"finish_reason":"stop"}]}"#
        ]
        for frame in normalizedControls {
            var stream = TutorCompletion()
            if let frame { _ = try stream.feed(Data(frame.utf8)) }
            _ = try stream.feed(Data("data: [DONE]".utf8))
            let before = requests
            do {
                _ = try await receive(stream.finish())
                XCTFail("Do not diagnose normalized SSE as an explicit blank JSON reply.")
            } catch {
                XCTAssertEqual(error.localizedDescription, TutorError().localizedDescription)
            }
            XCTAssertEqual(requests, before + 1)
        }
        XCTAssertEqual(updates, [plain.answer], "Neither a rejected tool nor a preview becomes display text.")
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
