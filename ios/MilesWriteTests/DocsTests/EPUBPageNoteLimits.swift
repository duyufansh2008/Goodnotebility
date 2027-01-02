import UIKit
import XCTest
@testable import MilesWrite

extension DocsTests {
    func testEPUBPageNoteRetainsFullOversizedInputAndThePreviouslyAcceptedTail() throws {
        let old = String(repeating: "学", count: 3997) + "尾😀"
        XCTAssertEqual(old.utf16.count, 4000)
        var block = BoardBlock(kind: .epub, page: 1, notes: [0: "other page", 1: old])
        let before = block
        var draft = EPUBPageNoteDraft(block)

        // One middle insertion, an emoji paste, and an IME candidate are all
        // retained exactly in the editor but never replace the previous note.
        let inserted = String(old.prefix(1800)) + "中" + String(old.dropFirst(1800))
        for over in [inserted, "😀" + old, "ni" + old] {
            XCTAssertFalse(draft.update(over, in: &block))
            XCTAssertEqual(draft.text, over)
            XCTAssertTrue(draft.exceedsLimit)
            XCTAssertTrue(draft.hasUnappliedText)
            XCTAssertEqual(block, before)
        }

        // Undoing the invalid edit in the native editor restores the original
        // intact text, including the final surrogate pair, without another trim.
        XCTAssertTrue(draft.update(old, in: &block))
        XCTAssertFalse(draft.hasUnappliedText)
        XCTAssertEqual(block, before)

        // Once one character is removed, the temporary pinyin candidate is
        // still too long, but the committed Chinese character fits exactly.
        // These are binding-level changes, not a simulated system keyboard.
        let shorter = String(old.dropFirst())
        XCTAssertTrue(draft.update(shorter, in: &block))
        XCTAssertFalse(draft.update("zhong" + shorter, in: &block))
        XCTAssertEqual(block.notes[1], shorter)
        XCTAssertEqual(draft.text, "zhong" + shorter)
        // The final committed replacement must preserve the existing tail.
        let revised = "中" + shorter
        XCTAssertTrue(draft.update(revised, in: &block))
        XCTAssertEqual(block.notes[1], revised)
        XCTAssertTrue(try XCTUnwrap(block.notes[1]).hasSuffix("尾😀"))
        XCTAssertEqual(block.notes[0], before.notes[0])
        XCTAssertFalse(draft.hasUnappliedText)
        XCTAssertTrue(draft.update("", in: &block))
        XCTAssertNil(block.notes[1])
        XCTAssertEqual(block.notes[0], before.notes[0])
    }

    func testEPUBPageNoteCountsUTF16AndKeepsUnchangedOversizedLegacyText() {
        let prefix = String(repeating: "a", count: 3999)
        let composed = prefix + "\u{e9}"
        let decomposed = prefix + "e\u{301}"
        XCTAssertEqual(composed, decomposed) // Canonically equal, not the same UTF-16 bytes.
        var block = BoardBlock(kind: .epub, notes: [0: composed])
        var draft = EPUBPageNoteDraft(block)
        XCTAssertFalse(draft.update(decomposed, in: &block))
        XCTAssertTrue(draft.hasUnappliedText)
        XCTAssertEqual(draft.length, 4001)
        XCTAssertEqual(Array(draft.text.utf16), Array(decomposed.utf16))
        XCTAssertEqual(Array((block.notes[0] ?? "").utf16), Array(composed.utf16))

        // A preexisting native note outside the interchange limit must open
        // and close byte-for-byte unchanged until the user makes a legal edit.
        var legacy = BoardBlock(kind: .epub, notes: [0: decomposed])
        var legacyDraft = EPUBPageNoteDraft(legacy)
        XCTAssertTrue(legacyDraft.exceedsLimit)
        XCTAssertFalse(legacyDraft.hasUnappliedText)
        XCTAssertFalse(legacyDraft.update("x" + decomposed, in: &legacy))
        XCTAssertEqual(Array((legacy.notes[0] ?? "").utf16), Array(decomposed.utf16))
        XCTAssertTrue(legacyDraft.update(composed, in: &legacy))
        XCTAssertEqual(Array((legacy.notes[0] ?? "").utf16), Array(composed.utf16))
        XCTAssertFalse(legacyDraft.hasUnappliedText)
    }

    func testEPUBPageNoteDoesNotWriteAChangedPageDocumentOrSourceNote() {
        let original = BoardBlock(kind: .epub, page: 1, notes: [0: "other", 1: "old"])
        var moved = original
        moved.page = 0
        var replaced = original
        replaced.id = UUID().uuidString
        var samePageEdited = original
        samePageEdited.notes[1] = "new elsewhere"
        var wrongKind = original
        wrongKind.kind = .word

        for variant in [moved, replaced, samePageEdited, wrongKind] {
            var target = variant
            var draft = EPUBPageNoteDraft(original)
            XCTAssertFalse(draft.update("my input", in: &target))
            XCTAssertEqual(target, variant)
            XCTAssertEqual(draft.text, "my input", "Still available to copy")
            XCTAssertTrue(draft.hasUnappliedText)
            // An earlier note cannot acquire a new writable visit after the
            // target leaves this editor, even if it rotates back to old.
            target = original
            XCTAssertFalse(draft.update("late", in: &target))
            XCTAssertEqual(target, original)
        }
    }

    @MainActor
    func testEPUBPageNoteCloseUndoRedoAndReopenNeverPersistTheRejectedTailTruncation() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "book.mwpk")
        let store = BoardStore(url: url)
        let old = String(repeating: "字", count: 3997) + "尾😀"
        let item = BoardBlock(kind: .epub, title: "Fixture.epub",
                              frame: CGRect(x: 0, y: 0, width: 360, height: 480),
                              text: "one\u{c}two", page: 1, notes: [0: "page zero", 1: old])
        try store.save(Board(blocks: [item]))
        let canvas = CanvasController(store: store)
        canvas.view.frame = CGRect(x: 0, y: 0, width: 740, height: 560)
        canvas.view.layoutIfNeeded()
        if !canvas.ready { canvas.restore() }
        canvas.history.groupsByEvent = false
        let first = try XCTUnwrap(canvas.blocks.first(where: { $0.id == item.id }))
        var reader = try canvas.beginReading(first)
        var draft = EPUBPageNoteDraft(reader)
        XCTAssertFalse(draft.update("前" + old, in: &reader))
        XCTAssertTrue(draft.hasUnappliedText)
        XCTAssertEqual(reader.notes[1], old)
        // The sheet only permits this exit after deliberate discard. The
        // outer reader follows its existing accepted-note transaction.
        canvas.finishReading(reader)
        canvas.save()
        let unchanged = try XCTUnwrap(store.load().blocks.first)
        XCTAssertEqual(unchanged.notes, item.notes)
        XCTAssertFalse(canvas.history.canUndo)

        reader = try canvas.beginReading(XCTUnwrap(canvas.blocks.first(where: { $0.id == item.id })))
        draft = EPUBPageNoteDraft(reader)
        let revised = "新" + String(old.dropFirst())
        XCTAssertTrue(draft.update(revised, in: &reader))
        XCTAssertFalse(draft.hasUnappliedText)
        canvas.history.beginUndoGrouping()
        canvas.finishReading(reader)
        canvas.history.endUndoGrouping()
        canvas.save()
        let saved = try XCTUnwrap(store.load().blocks.first)
        XCTAssertEqual(saved.id, item.id)
        XCTAssertEqual(saved.page, 1)
        XCTAssertEqual(saved.notes, [0: "page zero", 1: revised])
        XCTAssertTrue(canvas.history.canUndo)

        canvas.undo()
        canvas.save()
        XCTAssertEqual(try store.load().blocks.first?.notes, item.notes)
        canvas.redo()
        canvas.save()
        let reopened = try XCTUnwrap(BoardStore(url: url).load().blocks.first)
        XCTAssertEqual(reopened.notes, [0: "page zero", 1: revised])
        XCTAssertEqual(reopened.text, item.text)
    }


    @MainActor
    func testEPUBPageNoteEquivalentUnicodeShorteningIsARealSavedEditAndStaleCloseCannotOverwriteIt() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "book.mwpk")
        let store = BoardStore(url: url)
        let prefix = String(repeating: "a", count: 3999)
        let old = prefix + "e\u{301}", shortened = prefix + "\u{e9}"
        XCTAssertEqual(old, shortened)
        XCTAssertEqual(old.utf16.count, 4001)
        XCTAssertEqual(shortened.utf16.count, 4000)
        let item = BoardBlock(kind: .epub, title: "Fixture.epub",
                              frame: CGRect(x: 0, y: 0, width: 360, height: 480),
                              text: "one\u{c}two", page: 1, notes: [0: "keep", 1: old])
        try store.save(Board(blocks: [item]))
        let canvas = CanvasController(store: store)
        canvas.view.frame = CGRect(x: 0, y: 0, width: 740, height: 560)
        canvas.view.layoutIfNeeded()
        if !canvas.ready { canvas.restore() }
        canvas.history.groupsByEvent = false
        let first = try XCTUnwrap(canvas.blocks.first(where: { $0.id == item.id }))
        XCTAssertEqual(Array((first.notes[1] ?? "").utf16), Array(old.utf16))
        var reader = try canvas.beginReading(first)
        var draft = EPUBPageNoteDraft(reader)
        XCTAssertTrue(draft.update(shortened, in: &reader))
        XCTAssertFalse(draft.hasUnappliedText)

        // Swift's canonical String equality must not suppress this real edit.
        canvas.history.beginUndoGrouping()
        canvas.finishReading(reader)
        canvas.history.endUndoGrouping()
        canvas.save()
        let saved = try XCTUnwrap(BoardStore(url: url).load().blocks.first)
        XCTAssertEqual(Array((saved.notes[1] ?? "").utf16), Array(shortened.utf16))
        XCTAssertEqual(saved.notes[0], "keep")
        XCTAssertTrue(canvas.history.canUndo)
        canvas.undo()
        canvas.save()
        let undone = try XCTUnwrap(BoardStore(url: url).load().blocks.first)
        XCTAssertEqual(Array((undone.notes[1] ?? "").utf16), Array(old.utf16))
        canvas.redo()
        canvas.save()
        let redone = try XCTUnwrap(BoardStore(url: url).load().blocks.first)
        XCTAssertEqual(Array((redone.notes[1] ?? "").utf16), Array(shortened.utf16))

        // Another writer may have changed the same note's exact units even
        // when the two string values compare equal. A late reader cannot
        // write its stale pending text over that newer source.
        let active = try XCTUnwrap(canvas.blocks.first(where: { $0.id == item.id }))
        var stale = try canvas.beginReading(active)
        var staleDraft = EPUBPageNoteDraft(stale)
        XCTAssertTrue(staleDraft.update("late stale note", in: &stale))
        var replacement = active
        replacement.notes[1] = old
        canvas.history.beginUndoGrouping()
        canvas.change(active.id, to: replacement, drawing: canvas.drawing)
        canvas.history.endUndoGrouping()
        canvas.finishReading(stale)
        canvas.save()
        let final = try XCTUnwrap(BoardStore(url: url).load().blocks.first)
        XCTAssertEqual(Array((final.notes[1] ?? "").utf16), Array(old.utf16))
        XCTAssertEqual(final.notes[0], "keep")
        XCTAssertEqual(final.text, item.text)
    }
}
