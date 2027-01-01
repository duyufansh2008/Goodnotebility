import XCTest
import UIKit
@testable import MilesWrite

extension AssistantTests {
    @MainActor func testLiveUnsavedMemoRecoveryStopsWorkAndRetainsOnlyUnprotectedMemos() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:root) }
        let blocked = root.appending(path:"blocked")
        try Data([1]).write(to:blocked)
        let scope = TutorCanvasShortcutScope(generation:7,workspace:"fixture",book:UUID(),canvas:"fixture-editor")
        let page = LiveDraftPage(workspace:scope.workspace,book:scope.book,sheet:UUID(),document:nil,page:nil,root:blocked)
        let durablePage = LiveDraftPage(workspace:scope.workspace,book:scope.book,sheet:UUID(),document:nil,page:nil,root:root)
        let session = LiveSession()
        let voice = RecordingSession()
        session.begin(at:nil,voice:voice,scope:scope,typing:true)
        let pending = LiveSession.Memo(text:"Synthetic answer",plot:nil,equation:"y=x^2",table:[["4","16"]])
        let durable = LiveSession.Memo(text:"Saved device draft",plot:nil)
        session.stage(pending,on:page) // a regular file is not a directory
        session.stage(durable,on:durablePage)
        let markedOnPaper = LiveSession.Memo(text:"Already on paper",plot:nil,saved:true)
        session.memos.append(markedOnPaper)
        XCTAssertEqual(session.unprotectedMemos.map(\.id),[pending.id])
        XCTAssertNil(session.memos.first?.draftPage)
        XCTAssertEqual(session.memos.first?.originalPage,page)
        session.selectedMemo = pending.id
        session.submit("Old turn")
        session.history = ["Private conversation"]
        session.previous = [["role":"user","content":"Previously sent"]]
        session.accessKey = "old-ticket"
        session.pendingKey = "pending-ticket"
        session.permission = "test"
        session.suspendForBackground(ownedBy:scope)
        XCTAssertFalse(session.active)
        XCTAssertFalse(session.input.active)
        XCTAssertFalse(session.monitoring)
        XCTAssertNil(session.speech.current)
        XCTAssertNil(session.scope)
        XCTAssertNil(session.turn)
        XCTAssertNil(session.accessKey)
        XCTAssertNil(session.pendingKey)
        XCTAssertNil(session.permission)
        XCTAssertTrue(session.history.isEmpty)
        XCTAssertTrue(session.previous.isEmpty)
        XCTAssertTrue(session.memos.isEmpty)
        XCTAssertTrue(session.hasBackgroundMemoRecovery(for:scope))
        // Leaving for a second time before opening the offer cannot lose it.
        session.suspendForBackground(ownedBy:scope)
        XCTAssertTrue(session.recoverBackgroundMemos(ownedBy:scope,voice:voice))
        XCTAssertFalse(session.hasBackgroundMemoRecovery(for:scope))
        XCTAssertEqual(session.scope,scope)
        XCTAssertTrue(session.active)
        XCTAssertFalse(session.input.active)
        XCTAssertFalse(session.monitoring)
        XCTAssertFalse(session.wantsVoice)
        XCTAssertNil(session.turn)
        XCTAssertNil(session.accessKey)
        XCTAssertNil(session.permission)
        XCTAssertTrue(session.memoOpen)
        XCTAssertEqual(session.currentMemo?.id,pending.id)
        XCTAssertEqual(session.currentMemo?.text,pending.text)
        XCTAssertEqual(session.currentMemo?.originalPage,page)
        XCTAssertEqual(session.currentMemo?.equation,pending.equation)
        XCTAssertEqual(session.currentMemo?.table,pending.table)
        XCTAssertEqual(session.unprotectedMemos.map(\.id),[pending.id])
        XCTAssertFalse(session.hasWriting)
        XCTAssertFalse(session.recoverBackgroundMemos(ownedBy:scope,voice:voice))
        let bytes = try Data(contentsOf:blocked)
        XCTAssertEqual(bytes,Data([1]))
        let saved = try await durablePage.read()
        XCTAssertEqual(saved.map(\.id),[durable.id])
    }

    @MainActor func testLiveBackgroundMemoRecoveryRejectsOtherOwnersAndHardEnd() throws {
        let blocked = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        try Data([1]).write(to:blocked)
        defer { try? FileManager.default.removeItem(at:blocked) }
        let owner = TutorCanvasShortcutScope(generation:2,workspace:"fixture",book:UUID(),canvas:"editor-a")
        let page = LiveDraftPage(workspace:owner.workspace,book:owner.book,sheet:UUID(),document:nil,page:nil,root:blocked)
        let memo = LiveSession.Memo(text:"Only in this scene",plot:nil)
        let voice = RecordingSession()
        func suspended() -> LiveSession {
            let session = LiveSession()
            session.begin(at:nil,voice:voice,scope:owner,typing:true)
            session.stage(memo,on:page)
            XCTAssertEqual(session.unprotectedMemos.count,1)
            session.suspendForBackground(ownedBy:owner)
            XCTAssertTrue(session.hasBackgroundMemoRecovery(for:owner))
            return session
        }
        let others = [
            TutorCanvasShortcutScope(generation:3,workspace:owner.workspace,book:owner.book,canvas:owner.canvas),
            TutorCanvasShortcutScope(generation:owner.generation,workspace:"other",book:owner.book,canvas:owner.canvas),
            TutorCanvasShortcutScope(generation:owner.generation,workspace:owner.workspace,book:UUID(),canvas:owner.canvas),
            TutorCanvasShortcutScope(generation:owner.generation,workspace:owner.workspace,book:owner.book,canvas:"editor-b")
        ]
        for other in others {
            let session = suspended()
            XCTAssertFalse(session.hasBackgroundMemoRecovery(for:other))
            XCTAssertFalse(session.recoverBackgroundMemos(ownedBy:other,voice:voice))
            session.invalidateBackgroundMemoRecovery(unless:other)
            XCTAssertFalse(session.recoverBackgroundMemos(ownedBy:owner,voice:voice))
        }
        let unavailable = suspended()
        unavailable.suspendForBackground(ownedBy:nil)
        XCTAssertFalse(unavailable.recoverBackgroundMemos(ownedBy:owner,voice:voice))
        let ended = suspended()
        ended.end() // also used on protected-data loss, workspace/permission changes and scene removal
        XCTAssertFalse(ended.recoverBackgroundMemos(ownedBy:owner,voice:voice))
        let otherWindowSession = LiveSession()
        XCTAssertFalse(otherWindowSession.recoverBackgroundMemos(ownedBy:owner,voice:voice))
        let local = suspended()
        XCTAssertTrue(local.recoverBackgroundMemos(ownedBy:owner,voice:voice))
        try local.discard(memo)
        local.suspendForBackground(ownedBy:owner)
        XCTAssertFalse(local.hasBackgroundMemoRecovery(for:owner))
    }

    @MainActor func testLiveBackgroundRecoveryKeepsUncertainWriteIDsWithoutOldReceipts() throws {
        let blocked = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        try Data([1]).write(to:blocked)
        defer { try? FileManager.default.removeItem(at:blocked) }
        let owner = TutorCanvasShortcutScope(generation:1,workspace:"fixture",book:UUID(),canvas:"editor")
        let page = LiveDraftPage(workspace:owner.workspace,book:owner.book,sheet:UUID(),document:nil,page:nil,root:blocked)
        let voice = RecordingSession()
        let session = LiveSession()
        session.begin(at:nil,voice:voice,scope:owner,typing:true)
        let partial = LiveSession.Memo(text:"Created page then failed",plot:nil)
        let notConfirmed = LiveSession.Memo(text:"Wrote page but save unconfirmed",plot:nil)
        let clean = LiveSession.Memo(text:"No writing attempted",plot:nil)
        for memo in [partial,notConfirmed,clean] { session.stage(memo,on:page) }
        session.partialPins.insert(partial.id)
        let item = BoardBlock(kind:.text,frame:CGRect(x:10,y:10,width:90,height:50),text:"Synthetic")
        let receipt = try TutorWritingReceipt(question:"test",page:"test page",location:item.frame,blocks:[item],strokes:[])
        session.pinnedReceipts[notConfirmed.id] = [receipt]
        session.receipts.append(receipt)
        session.suspendForBackground(ownedBy:owner)
        XCTAssertTrue(session.recoverBackgroundMemos(ownedBy:owner,voice:voice))
        XCTAssertEqual(session.uncertainRecoveredMemoIDs,Set([partial.id,notConfirmed.id]))
        XCTAssertFalse(session.uncertainRecoveredMemoIDs.contains(clean.id))
        XCTAssertTrue(session.receipts.isEmpty)
        XCTAssertTrue(session.pinnedReceipts.isEmpty)
        XCTAssertTrue(session.partialPins.isEmpty)
        XCTAssertNil(session.accessKey)
        // A second interruption must not remove the anti-duplicate guard.
        session.suspendForBackground(ownedBy:owner)
        XCTAssertTrue(session.recoverBackgroundMemos(ownedBy:owner,voice:voice))
        XCTAssertEqual(session.uncertainRecoveredMemoIDs,Set([partial.id,notConfirmed.id]))
        try session.discard(partial)
        XCTAssertFalse(session.uncertainRecoveredMemoIDs.contains(partial.id))
        session.end()
        XCTAssertTrue(session.uncertainRecoveredMemoIDs.isEmpty)
    }
}
