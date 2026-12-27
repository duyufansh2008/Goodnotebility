import UIKit
import PencilKit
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

extension AssistantSessionTests {
    @MainActor
    func testWritingOnFullSheetPDFCommitsAndRetractsOnReviewedPage() async throws {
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
        let route = try TutorRoute(account: account)

        var notebook = Board.notebook()
        var pages = NotePages()
        pages.sheets = (0..<4).map { _ in NotePages.Sheet() }
        notebook.pages = pages
        let bounds = pages.frame(0)
        let bytes = UIGraphicsPDFRenderer(bounds: bounds).pdfData { c in
            c.beginPage()
            UIColor.white.setFill()
            c.fill(bounds)
            UIColor.black.setFill()
            c.fill(CGRect(x: 75, y: 215, width: 20, height: 26))
        }
        notebook.blocks = (0..<4).map {
            BoardBlock(kind: .pdf, title: "Exam · \($0 + 1)", frame: pages.frame($0), data: bytes, pdfSizes: [bounds.size])
        }
        let store = BoardStore(url: directory.appending(path: "exam.mwpk"))
        try store.save(notebook)
        let editor = CanvasController(store: store, openingOwnerGeneration: { account.generation })
        editor.view.frame = CGRect(x: 0, y: 0, width: 768, height: 900)
        editor.view.setNeedsLayout()
        editor.view.layoutIfNeeded()
        if !editor.ready { editor.restore() }
        editor.go(to: CGPoint(x: bounds.midX, y: pages.frame(3).midY), animated: false)

        let identity = sourcePlan(.managed, editor: editor).identity
        func plan(_ text: String) throws -> TutorWritingPlan {
            let input = TutorInput(text: text)
            let policy = TutorSendPlan(identity: identity, access: .init(target: .managed), input: input,
                forced: false, canvas: false, privateContext: true, pendingEdit: false, selection: nil,
                selectedObject: editor.selected, hasAttachment: false, pinned: false, textOnly: false,
                includeBoard: true, inspect: true, includeHistory: true, includeMemory: false, permitsPublicRoute: false)
            let intent = try XCTUnwrap(TutorWritingIntent.offer(for: input, policy: policy, retry: nil, source: nil))
            return try TutorWritingPlan(input: input, intent: intent, policy: policy, route: route,
                                        editor: editor, canvas: library.canvasID, previous: nil)
        }
        let job = try plan("全部答案画上去，包含解析")
        XCTAssertTrue(job.allByDefault)
        XCTAssertEqual(job.ordered(all: true).map(\.number), [4,1,2,3])
        XCTAssertEqual(try plan("这页全部答案画上去，包含解析").pages.map(\.number), [4])
        XCTAssertEqual(try plan("第 2 页全部答案画上去，包含解析").pages.map(\.number), [2])
        let leaf = try XCTUnwrap(job.ordered(all: false).first)
        let paper = try await TutorWritingPage.prepare(leaf, screenshot: nil, recognize: false)
        let response = #"[{"id":14,"target":[100,200,20,20],"quote":"（a）","answer":"A","mark":"circle","reason":"简析"}]"#
        let item = try XCTUnwrap(TutorWritingAnswer.decode(response).first)
        XCTAssertEqual(item.id, "14")
        var layout = TutorWritingLayout(leaf: leaf, paper: paper, scene: editor.scene, style: TutorNotebookStyle())
        let edit = try layout.prepare(item, brief: job.intent.brief, hints: job.intent.hints)
        XCTAssertFalse(edit.ink.isEmpty)
        XCTAssertTrue(try XCTUnwrap(edit.blocks.first).text.contains("简析"))
        XCTAssertTrue(pages.frame(3).contains(edit.bounds))
        let receipt = try editor.appendWriting(edit, question: item.id, leaf: leaf)
        editor.save()
        XCTAssertTrue(try receipt.intact(in: store.load()))
        XCTAssertEqual(try editor.retractWriting([receipt]), [receipt])
        editor.save()
        let restored = try store.load()
        XCTAssertEqual(restored.blocks, notebook.blocks)
        XCTAssertTrue(restored.drawing.strokes.isEmpty)

        // Exercise the actual custom-provider message encoding and parsing.
        // The isolated transport returns page analysis, never a canvas tool.
        let dictated = "把整张卷子的所有题目都仔细研究一下，然后给我答案把答案写在每个题的题号下面。并且在每题下面的空白处写上呢这道题的解析详简略解析"
        let numbered = try plan(dictated)
        XCTAssertTrue(numbered.allByDefault)
        XCTAssertEqual(numbered.intent.placement, .belowNumber)
        XCTAssertFalse(numbered.intent.hints || numbered.intent.brief || numbered.intent.followUp)
        XCTAssertEqual(numbered.ordered(all: true).map(\.number), [4,1,2,3])
        let reviewed = try XCTUnwrap(numbered.ordered(all: false).first)
        let body = try TutorWritingSession.pageRequest(numbered, leaf: reviewed, image: paper.image, brief: false)
        XCTAssertEqual(body["pages"] as? [String], [paper.image])
        XCTAssertEqual(body["canvasActions"] as? Bool, false)
        XCTAssertNil(body["board"])
        XCTAssertNil(body["image"])
        XCTAssertEqual(body["history"] as? [[String:String]], [])
        let profile = try TutorProfile(endpoint: "https://provider.invalid", key: UUID().uuidString,
                                       assistant: "model", naming: "title")
        var sent = 0
        let reply = try await TutorProvider.respond(profile, naming: false, body: body, verify: {
            try numbered.policy.checkSource(in: editor, focus: nil)
        }, transport: { request in
            sent += 1
            let bytes = try XCTUnwrap(request.httpBody)
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? TutorJSON)
            XCTAssertNil(payload["tools"])
            let messages = try XCTUnwrap(payload["messages"] as? [TutorJSON])
            XCTAssertEqual(messages.count, 2)
            let content = try XCTUnwrap(messages.last?["content"] as? [TutorJSON])
            XCTAssertEqual(content.count, 2)
            let question = try XCTUnwrap(content.first?["text"] as? String)
            XCTAssertTrue(question.contains(dictated))
            XCTAssertTrue(question.contains("printed question NUMBER"))
            XCTAssertEqual((content.last?["image_url"] as? TutorJSON)?["url"] as? String, paper.image)
            let text = #"{"answers":[{"id":14,"target":[100,200,20,20],"quote":14,"mark":"none","answer":"A","reason":"核对收入","space":[240,320,320,80]}]}"#
            return try JSONSerialization.data(withJSONObject: ["choices":[["message":["content":text]]]])
        }, update: { _ in })
        XCTAssertEqual(sent, 1)
        XCTAssertNil(reply.proposal)
        let row = try XCTUnwrap(TutorWritingAnswer.decode(reply.answer).first)
        var numberedLayout = TutorWritingLayout(leaf: reviewed, paper: paper, scene: editor.scene, style: TutorNotebookStyle())
        let pair = try numberedLayout.prepare(row, brief: false, hints: false, placement: numbered.intent.placement)
        let short = try XCTUnwrap(pair.blocks.first)
        let detail = try XCTUnwrap(pair.blocks.last)
        XCTAssertEqual(short.text, "A")
        XCTAssertGreaterThan(short.frame.minY, pair.target.maxY)
        XCTAssertTrue(detail.text.contains("核对收入"))
        XCTAssertGreaterThan(detail.frame.minY, short.frame.maxY)
        XCTAssertTrue(pages.frame(3).contains(pair.bounds))
        let grouped = try editor.appendWriting(pair, question: row.id, leaf: reviewed)
        editor.save()
        XCTAssertTrue(try grouped.intact(in: store.load()))
        XCTAssertEqual(try editor.retractWriting([grouped]), [grouped])
        editor.save()
        XCTAssertEqual(try store.load().blocks, notebook.blocks)
    }
}

extension AssistantSessionTests {
    @MainActor
    func testDirectSendDictatedExamFromFourthScanPersistsSeparateAnswersAndRetractsAll() async throws {
        try await verifyDictatedExam(pencil:false)
    }

    @MainActor
    func testPencilExamDirectSendHighlightsCirclesPersistsAndRetractsMixedInk() async throws {
        try await verifyDictatedExam(pencil:true)
    }

    @MainActor
    private func verifyDictatedExam(pencil:Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        let library = Library(root:directory)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.protocolClasses = [TutorSourceLoginStub.self]
        let account = CloudAccount(configuration:configuration,stateDirectory:directory)
        defer {
            account.session.invalidateAndCancel()
            try? FileManager.default.removeItem(at:directory)
        }
        account.configureSync(id:library.current.id,title:"guest",library:library,save:{ true }) { Data() }
        try await account.admin("fixture","mock")
        let notebook = TutorExamFixture.notebook()
        let store = BoardStore(url:directory.appending(path:"practice.mwpk"))
        try store.save(notebook)
        let editor = CanvasController(store:store,openingOwnerGeneration:{ account.generation })
        editor.view.frame = CGRect(x:0,y:0,width:1194,height:834)
        editor.view.setNeedsLayout()
        editor.view.layoutIfNeeded()
        if !editor.ready { editor.restore() }
        editor.applyZoom(1.56,anchor:notebook.center,at:CGPoint(x:597,y:417))
        let input = TutorInput(text:pencil ? TutorExamFixture.pencilRequest : TutorExamFixture.question)
        let conversations = TutorConversations()
        let identity = TutorSendPlan.Identity(workspace:library.workspace,book:library.current.id,
            thread:conversations.current.id,board:UUID().uuidString,scope:"fixture",
            generation:account.generation,revision:nil,permissionEpoch:nil,target:.managed)
        let policy = TutorSendPlan(identity:identity,access:.init(target:.managed),input:input,
            forced:false,canvas:false,privateContext:false,pendingEdit:false,selection:nil,selectedObject:nil,
            hasAttachment:false,pinned:false,textOnly:false,includeBoard:true,inspect:false,includeHistory:true,
            includeMemory:true,permitsPublicRoute:false)
        let intent = try XCTUnwrap(TutorWritingIntent.offer(for:input,policy:policy,retry:nil,source:nil))
        let job = try TutorWritingPlan(input:input,intent:intent,policy:policy,route:TutorRoute(account:account),
            editor:editor,canvas:library.canvasID,previous:nil)
        XCTAssertEqual(intent.placement,pencil ? .belowNumber : .belowWithRightNote)
        XCTAssertTrue(job.allByDefault && intent.checkCoverage)
        XCTAssertFalse(intent.followUp || intent.hints || intent.brief)
        XCTAssertEqual(job.ordered(all:false).map(\.number),[4])
        XCTAssertEqual(editor.scene.blocks,notebook.blocks)
        // No dispatch during the chat-to-paper transition. A later view
        // appearance cannot override a pause, even on the same canvas.
        let session = TutorWritingSession()
        try session.begin(job,all:true,on:editor,account:account,library:library,conversations:conversations,
                          style:TutorNotebookStyle(),recognize:false,resume:false,local:false)
        XCTAssertEqual(session.state,.waitingForCanvas)
        session.canvasReady()
        XCTAssertTrue(session.running)
        session.pause()
        session.canvasReady()
        XCTAssertEqual(session.state,.paused)
        XCTAssertTrue(session.written.isEmpty)
        let relay = try TutorProfile(endpoint:"https://provider.invalid",key:UUID().uuidString,
                                     assistant:"model",naming:"title")
        var receipts = [TutorWritingReceipt]()
        var requests = [Int]()
        for leaf in job.ordered(all:job.allByDefault) {
            var page = try await TutorWritingPage.prepare(leaf,screenshot:nil,recognize:false)
            let body = try TutorWritingSession.pageRequest(job,leaf:leaf,image:page.image,brief:false)
            let reply = try await TutorProvider.respond(relay,naming:false,body:body,writingPage:true,verify:{
                try policy.checkSource(in:editor,focus:nil)
            },transport:{ request in
                requests.append(leaf.number)
                let payload = try XCTUnwrap(JSONSerialization.jsonObject(with:XCTUnwrap(request.httpBody)) as? TutorJSON)
                XCTAssertNil(payload["tools"])
                let messages = try XCTUnwrap(payload["messages"] as? [TutorJSON])
                XCTAssertEqual(messages.count,2)
                let system = try XCTUnwrap(messages.first?["content"] as? String)
                XCTAssertTrue(system.contains(TutorWritingAnswer.instructions))
                XCTAssertFalse(system.contains("Markdown"))
                let parts = try XCTUnwrap(messages.last?["content"] as? [TutorJSON])
                XCTAssertEqual(parts.count,2)
                let text = try XCTUnwrap(parts.first?["text"] as? String)
                XCTAssertTrue(text.contains(input.text))
                if pencil {
                    XCTAssertTrue(text.contains("choiceBox") && text.contains("highlightBox"))
                } else { XCTAssertTrue(text.contains("answerSpace")) }
                XCTAssertEqual((parts.last?["image_url"] as? TutorJSON)?["url"] as? String,page.image)
                let json = try JSONSerialization.data(withJSONObject:TutorExamFixture.rows(leaf.number))
                return try JSONSerialization.data(withJSONObject:["choices":[["message":["content":String(decoding:json,as:UTF8.self)]]]])
            },update:{ _ in })
            let answers = try TutorWritingAnswer.decode(reply.answer)
            for item in answers { page.numbers[item.id] = try XCTUnwrap(page.numberBox(item,leaf:leaf)) }
            for item in answers {
                var layout = TutorWritingLayout(leaf:leaf,paper:page,scene:editor.scene,style:TutorNotebookStyle())
                let edit = try layout.prepare(item,brief:false,hints:false,placement:intent.placement,ink:intent.ink)
                XCTAssertEqual(edit.blocks.count,pencil ? 1 : 2)
                XCTAssertNil(edit.review)
                let explanation = try XCTUnwrap(edit.blocks.last)
                XCTAssertTrue(explanation.text.contains("利息计入其他收入"))
                XCTAssertGreaterThan(explanation.frame.minY,edit.target.maxY)
                if pencil {
                    let letters = edit.ink.filter { $0.ink.inkType == .pencil }
                    if leaf.number <= 7 {
                        XCTAssertFalse(letters.isEmpty,item.id)
                        for stroke in letters {
                            XCTAssertGreaterThan(stroke.renderBounds.minY,edit.target.maxY)
                            XCTAssertEqual(stroke.renderBounds.midX,edit.target.midX,accuracy:12)
                            XCTAssertFalse(stroke.renderBounds.intersects(explanation.frame))
                        }
                    } else {
                        XCTAssertTrue(explanation.text.contains("Net profit increases"))
                    }
                    XCTAssertEqual(edit.ink.contains { $0.ink.inkType == .marker },item.highlightBox != nil,item.id)
                    XCTAssertEqual(edit.ink.contains { $0.ink.inkType == .monoline || $0.ink.inkType == .pen },item.choiceBox != nil,item.id)
                } else {
                    let choice = try XCTUnwrap(edit.blocks.first)
                    XCTAssertTrue(edit.ink.isEmpty)
                    XCTAssertEqual(choice.text,item.answer)
                    XCTAssertGreaterThan(choice.frame.minY,edit.target.minY+120)
                    XCTAssertGreaterThan(explanation.frame.minX,leaf.area.midX)
                    XCTAssertFalse(choice.frame.intersects(explanation.frame))
                }
                XCTAssertTrue(leaf.area.contains(edit.bounds))
                for block in edit.blocks { XCTAssertFalse(page.mask.occupied(block.frame,on:leaf.area)) }
                receipts.append(try editor.appendWriting(edit,question:item.id,leaf:leaf))
            }
        }
        XCTAssertEqual(requests,[4,5,6,7,8,9,10,11,1,2,3])
        XCTAssertEqual(receipts.count,34)
        XCTAssertEqual(Set(receipts.map(\.question)).count,34)
        editor.save()
        let saved = try store.load()
        XCTAssertEqual(saved.blocks.count,11+(pencil ? 34 : 68))
        if pencil {
            XCTAssertEqual(saved.drawing.strokes.filter { $0.ink.inkType == .marker }.count,33)
            XCTAssertEqual(saved.drawing.strokes.filter { $0.ink.inkType == .monoline || $0.ink.inkType == .pen }.count,28)
            XCTAssertGreaterThanOrEqual(saved.drawing.strokes.filter { $0.ink.inkType == .pencil }.count,30)
            let first = try XCTUnwrap(receipts.first)
            let strokes = saved.drawing.strokes.filter { first.keys.contains($0.groupKey) }
            try assertVisiblePaperInk(strokes)
        }
        XCTAssertTrue(receipts.allSatisfy { $0.intact(in:saved) })
        let last = try XCTUnwrap(receipts.popLast())
        XCTAssertEqual(try editor.retractWriting([last]),[last])
        XCTAssertEqual(editor.scene.blocks.count,11+(pencil ? 33 : 66))
        XCTAssertEqual(try editor.retractWriting(receipts).count,33)
        editor.save()
        let original = try store.load()
        XCTAssertEqual(original.blocks,notebook.blocks)
        XCTAssertEqual(original.drawing.strokes.count,notebook.drawing.strokes.count)
    }
}

extension AssistantSessionTests {
    // Stroke counts alone cannot detect a ring that fades away after playback.
    @MainActor private func assertVisiblePaperInk(_ strokes:[PKStroke]) throws {
        for marker in [false,true] {
            let stroke = try XCTUnwrap(strokes.first { stroke in
                let type = stroke.ink.inkType
                return marker ? type == .marker : (type == .monoline || type == .pen)
            })
            if marker {
                // PencilKit can normalize a marker sample when it archives it.
                // Compare against an independently archived full-opacity path.
                let controls = stroke.path.map {
                    PKStrokePoint(location:$0.location,timeOffset:$0.timeOffset,size:$0.size,opacity:1,
                                  force:$0.force,azimuth:$0.azimuth,altitude:$0.altitude)
                }
                let reference = PKStroke(ink:stroke.ink,path:PKStrokePath(controlPoints:controls,
                                             creationDate:stroke.path.creationDate))
                let archive = PKDrawing(strokes:[reference]).dataRepresentation()
                let expected = try XCTUnwrap(try PKDrawing(data:archive).strokes.first)
                XCTAssertEqual(stroke.path.map(\.opacity),expected.path.map(\.opacity))
                print("Persisted marker opacity and reference",stroke.path.first?.opacity ?? -1,expected.path.first?.opacity ?? -1)
            }
            let bounds = stroke.renderBounds.insetBy(dx:-3,dy:-3)
            let image = try XCTUnwrap(PKDrawing(strokes:[stroke]).image(from:bounds,scale:2).cgImage)
            let w = image.width, h = image.height
            var pixels = [UInt8](repeating:255,count:4*w*h)
            try pixels.withUnsafeMutableBytes { raw in
                let ctx = try XCTUnwrap(CGContext(data:raw.baseAddress,width:w,height:h,bitsPerComponent:8,
                    bytesPerRow:w*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
                ctx.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
            }
            var quadrants = [0,0,0,0]
            for i in 0..<(w*h) {
                let r = Int(pixels[4*i]), g = Int(pixels[4*i+1]), b = Int(pixels[4*i+2])
                if marker ? min(r,g)-b > 28 : r-max(g,b) > 55 {
                    quadrants[(i%w < w/2 ? 0:1)+(i/w < h/2 ? 0:2)] += 1
                }
            }
            XCTAssertTrue(quadrants.allSatisfy { $0 >= 24 },"marker=\(marker), visible pixels=\(quadrants)")
        }
    }
}
