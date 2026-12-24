import UIKit
import XCTest
@testable import MilesWrite

extension AssistantSessionTests {
    @MainActor
    private func sourceEditor(in directory: URL, owner: @escaping @MainActor () -> UInt64?) throws -> CanvasController {
        let store = BoardStore(url: directory.appending(path: "source.mwpk"))
        try store.save(Board(blocks: [BoardBlock(id: "a", kind: .text, text: "First"),
                                      BoardBlock(id: "b", kind: .text, text: "Second")]))
        let editor = CanvasController(store: store, openingOwnerGeneration: owner)
        editor.view.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        editor.view.setNeedsLayout()
        editor.view.layoutIfNeeded()
        if !editor.ready { editor.restore() }
        _ = try XCTUnwrap(editor.editorOwnerGeneration)
        editor.selected = "a"
        return editor
    }

    @MainActor
    private func sourcePlan(_ target: TutorSendPlan.Target, editor: CanvasController,
                            focus: UUID? = nil, pinned: Bool = false) -> TutorSendPlan {
        let identity = TutorSendPlan.Identity(workspace: "guest", book: UUID(), thread: UUID(), board: "board",
            scope: "fixture", generation: 7, revision: nil, permissionEpoch: nil, target: target)
        return TutorSendPlan(identity: identity, access: .init(target: target), input: TutorInput(text: "explain"),
            forced: false, canvas: true, privateContext: true, pendingEdit: false, selection: focus,
            selectedObject: editor.selected, hasAttachment: false, pinned: pinned, textOnly: false,
            includeBoard: !pinned, inspect: false, includeHistory: false, includeMemory: false, permitsPublicRoute: false)
    }

    @MainActor
    func testSelectionChangedDuringConsentCannotGrantMaterialsOrDispatchButFreshRequestCan() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appending(path: suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let editor = try sourceEditor(in: directory, owner: { 7 })
        let permissions = TutorPermissions(defaults: defaults)
        let profile = try TutorProfile(endpoint: "https://provider.invalid", key: UUID().uuidString,
                                       assistant: "model", naming: "title")
        let target = TutorSendPlan.Target.relay(profile.id, profile.base)
        let receiver = profile.base.absoluteString
        let fields: TutorDisclosure = [.question, .materials]
        try await permissions.authorize(.question, scope: "fixture", receiver: receiver, label: receiver,
                                        validate: {}, prompt: { _, _ in true })
        var prompts = 0, sends = 0
        enum Change { case duringPrompt, duringResponse, none }
        func ask(_ change: Change) async throws -> String {
            let plan = sourcePlan(target, editor: editor)
            XCTAssertTrue(plan.fields.contains(.board))
            let selected = try XCTUnwrap(plan.selectedObject)
            let body: TutorJSON = ["question": "explain", "board": ["items": [["kind": "text", "name": selected]]]]
            let disclosure = TutorDisclosure.content(body, naming: false)
            XCTAssertEqual(disclosure, fields)
            let verify = try await permissions.approve(disclosure, scope: plan.identity.scope,
                receiver: receiver, label: receiver, validate: {
                    try plan.checkSource(in: editor, focus: nil)
                }, prompt: { _, adding in
                    prompts += 1
                    XCTAssertEqual(adding, .materials)
                    if change == .duringPrompt { editor.selected = "b" }
                    return true
                })
            let response = try await TutorProvider.respond(profile, naming: false, body: body, verify: verify,
                transport: { _ in
                    sends += 1
                    if change == .duringResponse { editor.selected = "a" }
                    return Data(#"{"choices":[{"message":{"role":"assistant","content":"ok"}}]}"#.utf8)
                }, update: { _ in })
            try verify()
            return response.answer
        }
        let changed = String(localized: "发送范围已变化。请查看当前范围后再发送。", table: "Assistant")
        do {
            _ = try await ask(.duringPrompt)
            XCTFail("A superseded selection received permission")
        } catch let error as TutorError {
            XCTAssertEqual(error.errorDescription, changed)
        }
        XCTAssertEqual(prompts, 1)
        XCTAssertEqual(sends, 0)
        let stored = TutorPermissions(defaults: defaults)
        XCTAssertTrue(stored.permits(.question, scope: "fixture", receiver: receiver))
        XCTAssertFalse(stored.permits(.materials, scope: "fixture", receiver: receiver))
        XCTAssertEqual(editor.selected, "b")
        let answer = try await ask(.none)
        XCTAssertEqual(answer, "ok")
        XCTAssertEqual(prompts, 2)
        XCTAssertEqual(sends, 1)
        XCTAssertTrue(stored.permits(fields, scope: "fixture", receiver: receiver))
        do {
            _ = try await ask(.duringResponse)
            XCTFail("An answer for the previous selection was accepted")
        } catch let error as TutorError {
            XCTAssertEqual(error.errorDescription, changed)
        }
        XCTAssertEqual(prompts, 2)
        XCTAssertEqual(sends, 2)
        XCTAssertEqual(editor.selected, "a")
    }

    @MainActor
    func testPublicLookupRejectsSelectionAddedAfterReview() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let editor = try sourceEditor(in: directory, owner: { 7 })
        editor.selected = nil
        let identity = TutorSendPlan.Identity(workspace: "guest", book: UUID(), thread: UUID(), board: "board",
            scope: "fixture", generation: 7, revision: nil, permissionEpoch: nil, target: .managed)
        let permit = TutorPermissions.WebPermit(scope: identity.scope, receiver: TutorPermissions.managedWebReceiver,
                                               epoch: nil, recipientRevision: nil, originalAuthorized: true)
        let access = TutorSendPlan.Access(target: .managed, lookup: .managed, permit: permit)
        let plan = TutorSendPlan(identity: identity, access: access, input: TutorInput(text: "NASA"), forced: true,
            canvas: false, privateContext: false, pendingEdit: false, selection: nil, selectedObject: editor.selected,
            hasAttachment: false, pinned: false, textOnly: false, includeBoard: true, inspect: false,
            includeHistory: false, includeMemory: false, permitsPublicRoute: true)
        XCTAssertEqual(plan.lookup?.query, "NASA")
        try plan.checkSource(in: editor, focus: nil)
        editor.selected = "a"
        XCTAssertThrowsError(try plan.checkSource(in: editor, focus: nil))
    }

    @MainActor
    func testFixedPictureKeepsItsSourceButReplacedFocusOrEditorInvalidatesReply() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        @MainActor final class Owner { var generation: UInt64? = 7 }
        let owner = Owner()
        let editor = try sourceEditor(in: directory, owner: { owner.generation })
        let focus = UUID()
        let selection = sourcePlan(.managed, editor: editor, focus: focus)
        let pinned = sourcePlan(.managed, editor: editor, pinned: true)
        XCTAssertEqual(pinned.fields, [.picture])
        XCTAssertEqual(selection.fields, [.picture])
        editor.selected = "b"
        try pinned.checkSource(in: editor, focus: nil)
        try selection.checkSource(in: editor, focus: focus)
        XCTAssertThrowsError(try selection.checkSource(in: editor, focus: UUID()))
        owner.generation = 8
        XCTAssertThrowsError(try pinned.checkSource(in: editor, focus: nil))
        owner.generation = nil
        XCTAssertThrowsError(try selection.checkSource(in: editor, focus: focus))
    }
}
