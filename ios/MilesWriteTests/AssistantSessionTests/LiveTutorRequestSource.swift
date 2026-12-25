import UIKit
import XCTest
@testable import MilesWrite

// Even a recipient probe must be rejected before leaving the test session.
private final class TutorSourceLoginStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, url.path == "/write/api/admin-session", request.httpMethod == "POST",
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                             headerFields: ["Content-Type": "application/json"]) else {
            XCTFail("A stale request reached the recipient probe or model")
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let payload = Data(#"{"role":"admin","subject":"\#(UUID().uuidString)","drive":false}"#.utf8)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: payload)
        client?.urlProtocolDidFinishLoading(self)
    }
}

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
                            focus: UUID? = nil, pinned: Bool = false, includeBoard: Bool = true,
                            textOnly: Bool = false) -> TutorSendPlan {
        let identity = TutorSendPlan.Identity(workspace: "guest", book: UUID(), thread: UUID(), board: "board",
            scope: "fixture", generation: editor.editorOwnerGeneration ?? 0,
            revision: nil, permissionEpoch: nil, target: target)
        return TutorSendPlan(identity: identity, access: .init(target: target), input: TutorInput(text: "explain"),
            forced: false, canvas: true, privateContext: true, pendingEdit: false, selection: focus,
            selectedObject: editor.selected, hasAttachment: false, pinned: pinned, textOnly: textOnly,
            includeBoard: includeBoard, inspect: false, includeHistory: false, includeMemory: false, permitsPublicRoute: false)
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
    func testCatalogChangeDuringApprovalRejectsSameIDReplacementButAllowsUnrelatedAdditions() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appending(path: suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let editor = try sourceEditor(in: directory, owner: { 7 })
        let plan = sourcePlan(.managed, editor: editor)
        let source = try XCTUnwrap(TutorCatalog.Source(editor, plan: plan))
        try source.check()
        editor.replaceBlockList(source.items + [BoardBlock(id: "c", kind: .text, text: "Unrelated")])
        XCTAssertFalse(source.unchanged)
        try source.check()
        XCTAssertTrue(source.unchanged)
        XCTAssertEqual(source.items.map(\.id), ["a", "b"])
        let permissions = TutorPermissions(defaults: defaults)
        var prompts = 0
        do {
            _ = try await permissions.approve([.question, .materials], scope: "fixture", receiver: "fixture",
                label: "fixture", validate: {
                    try plan.checkSource(in: editor, focus: nil)
                    try source.check()
                }, prompt: { _, _ in
                    prompts += 1
                    var updated = editor.allBlocks
                    updated[0].text = "Replaced"
                    editor.replaceBlockList(updated)
                    return true
                })
            XCTFail("An obsolete catalog received a grant")
        } catch let error as TutorError {
            XCTAssertEqual(error.errorDescription, String(localized: "资料已改变，请重新提问"))
        }
        XCTAssertEqual(prompts, 1)
        XCTAssertEqual(editor.selected, "a")
        XCTAssertFalse(source.unchanged)
        XCTAssertFalse(permissions.permits(.materials, scope: "fixture", receiver: "fixture"))
        let reviewed = try XCTUnwrap(TutorCatalog.Source(editor, plan: plan))
        try reviewed.check()
        editor.replaceBlockList(source.items)
        XCTAssertFalse(reviewed.unchanged)
        XCTAssertThrowsError(try reviewed.check())
    }

    @MainActor
    func testStreamPassesStaleCatalogToManagedApprovalBeforeAnyProbe() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let library = Library(root: directory)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.protocolClasses = [TutorSourceLoginStub.self]
        let account = CloudAccount(configuration: configuration, stateDirectory: directory)
        defer {
            account.session.invalidateAndCancel()
            try? FileManager.default.removeItem(at: directory)
        }
        account.configureSync(id: library.current.id, title: "guest", library: library, save: { true }) { Data() }
        try await account.admin("fixture", "mock")
        guard account.isAdmin, account.inAccountWorkspace else { return XCTFail("Missing synthetic admin") }
        let route = try TutorRoute(account: account)
        XCTAssertNil(route.personal)
        let editor = try sourceEditor(in: directory.appending(path: "fixture"), owner: { account.generation })
        let plan = sourcePlan(.managed, editor: editor)
        let source = try XCTUnwrap(TutorCatalog.Source(editor, plan: plan))
        try source.check()
        var revised = source.items
        revised[0].text = "Changed before dispatch"
        editor.replaceBlockList(revised)
        let body: TutorJSON = ["question": "explain", "board": TutorCatalog(source.items).json]
        do {
            _ = try await Tutor.stream(account: account, route: route, body: body, webDispatch: {
                try plan.checkSource(in: editor, focus: nil)
                try source.check()
            }, update: { _ in XCTFail("Unexpected partial response") })
            XCTFail("An obsolete catalog reached the model")
        } catch let error as TutorError {
            XCTAssertEqual(error.errorDescription, String(localized: "资料已改变，请重新提问"))
        }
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
        let pinned = sourcePlan(.managed, editor: editor, pinned: true, includeBoard: false)
        let withBoard = sourcePlan(.managed, editor: editor, pinned: true)
        XCTAssertEqual(withBoard.fields, [.picture, .board])
        let catalog = try XCTUnwrap(TutorCatalog.Source(editor, plan: withBoard))
        try catalog.check()
        try withBoard.checkSource(in: editor, focus: nil)
        let text = sourcePlan(.managed, editor: editor, textOnly: true)
        XCTAssertEqual(pinned.fields, [.picture])
        XCTAssertEqual(selection.fields, [.picture])
        XCTAssertNil(TutorCatalog.Source(editor, plan: text))
        XCTAssertNil(TutorCatalog.Source(editor, plan: pinned))
        XCTAssertNil(TutorCatalog.Source(editor, plan: selection))
        editor.selected = "b"
        try text.checkSource(in: editor, focus: nil)
        try pinned.checkSource(in: editor, focus: nil)
        XCTAssertThrowsError(try withBoard.checkSource(in: editor, focus: nil))
        var updated = catalog.items
        updated[0].text = "Changed while the picture was pinned"
        editor.replaceBlockList(updated)
        XCTAssertThrowsError(try catalog.check())
        try selection.checkSource(in: editor, focus: focus)
        XCTAssertThrowsError(try selection.checkSource(in: editor, focus: UUID()))
        owner.generation = 8
        XCTAssertThrowsError(try pinned.checkSource(in: editor, focus: nil))
        owner.generation = nil
        XCTAssertThrowsError(try selection.checkSource(in: editor, focus: focus))
    }
}
