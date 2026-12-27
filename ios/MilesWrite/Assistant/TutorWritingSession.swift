import Observation
import PencilKit
import UIKit

@MainActor @Observable
final class TutorWritingSession {
    enum State { case idle, waitingForCanvas, running, paused, finished, stopped }
    struct Issue: Identifiable {
        let id = UUID()
        let label: String
        let detail: String
        let target: CGRect
    }
    private(set) var state = State.idle
    private(set) var caption = ""
    private(set) var error = ""
    private(set) var issues = [Issue]()
    var written: [TutorWritingReceipt] { progress?.written ?? [] }
    var count: Int { progress?.written.count ?? 0 }
    private(set) var pageNumber = 0
    private(set) var pageCount = 0
    private(set) var pageIndex = 0
    private(set) var question = ""
    var rate = 1.0
    var brief = false
    var work = CGRect.zero
    var running: Bool { state == .running }
    var presented: Bool { state != .idle }
    var canSkip: Bool { state == .paused && !question.isEmpty }
    var canShorten: Bool { plan?.intent.hints == false && plan?.intent.brief == false }
    var hasNextPage: Bool { pageIndex < pageCount }

    @ObservationIgnored private weak var board: CanvasController?
    @ObservationIgnored private weak var account: CloudAccount?
    @ObservationIgnored private weak var library: Library?
    @ObservationIgnored private weak var conversations: TutorConversations?
    @ObservationIgnored private var plan: TutorWritingPlan?
    @ObservationIgnored private var owner: TutorSendPlan.Identity?
    @ObservationIgnored private var canvas = ""
    @ObservationIgnored private var startView: (CGPoint,CGFloat)?
    @ObservationIgnored private var pages = [TutorWritingLeaf]()
    private var progress: TutorWritingProgress?
    @ObservationIgnored private var page: TutorWritingPage?
    @ObservationIgnored private var answers = [TutorWritingAnswer]()
    @ObservationIgnored private var cursor = 0
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var pendingSave: Int?
    @ObservationIgnored private var pendingReceipt: String?
    @ObservationIgnored private var managedCalls = [Date]()
    @ObservationIgnored private var localOnly = false
    @ObservationIgnored private var recognize = false
    @ObservationIgnored private var style = TutorNotebookStyle()
    #if DEBUG && targetEnvironment(simulator)
    @ObservationIgnored private var focusedIDs = Set<String>()
    #endif
    @ObservationIgnored private let playback = TutorWritingPlayback()
    @ObservationIgnored private var task: Task<Void,Never>?
    @ObservationIgnored private var generation = UUID()

    func begin(_ job:TutorWritingPlan, all:Bool, on board:CanvasController, account:CloudAccount,
               library:Library, conversations:TutorConversations, style:TutorNotebookStyle,
               recognize:Bool, resume:Bool, local:Bool) throws {
        guard !running, board.acceptsTutorWriting, board.contentRevision == job.revision,
              (job.screenshot == nil || board.visible == job.viewport), job.canvas == library.canvasID,
              conversations.current.id == job.policy.identity.thread else { throw TutorError("资料已改变，请重新提问") }
        try job.route.check(account)
        try job.policy.checkSource(in:board,focus:nil)
        let ordered = job.ordered(all:all)
        guard !ordered.isEmpty, ordered.allSatisfy({ $0.matches(board.allBlocks) }) else { throw TutorError() }
        close()
        self.board = board
        self.account = account
        self.library = library
        self.conversations = conversations
        owner = job.policy.identity
        canvas = job.canvas
        plan = job
        pages = ordered
        startView = (CGPoint(x:job.viewport.midX,y:job.viewport.midY),job.initialZoom)
        self.style = style
        self.recognize = recognize
        localOnly = local
        brief = job.intent.brief
        pageCount = pages.count
        var checkpoint = TutorWritingProgress(plan:job,pages:ordered,local:local)
        if resume, let prior = conversations.current.writingProgress, !prior.complete,
           prior.signature == checkpoint.signature {
            checkpoint = prior
            // A missing/modified contribution is never silently regenerated.
            let scene = board.scene
            let changed = prior.written.filter { !$0.intact(in:scene) }
            for old in changed {
                issues.append(.init(label:old.label,detail:String(localized:"批注已更改，请核对",table:"Assistant"),target:old.location))
            }
            checkpoint.forget(changed)
        }
        checkpoint.reportID = nil
        progress = checkpoint
        // SwiftUI can mount the controls before the chat panel has finished
        // collapsing. Do not start sending from behind that panel.
        state = .waitingForCanvas
    }

    func canvasReady() {
        guard state == .waitingForCanvas, let plan, let board else { return }
        guard board.contentRevision == plan.revision,
              plan.screenshot == nil || board.visible == plan.viewport else {
            pause()
            error = String(localized:"资料已改变，请重新提问")
            return
        }
        run()
    }

    private var ownsEditor: Bool {
        guard let board, let owner, let account, let library, !account.workspaceLocked else { return false }
        return account.generation == owner.generation && library.workspace == owner.workspace &&
            library.current.id == owner.book && library.canvasID == canvas &&
            conversations?.current.id == owner.thread && board.editorOwnerGeneration == owner.generation
    }

    private func verify(_ token:UUID) throws {
        try Task.checkCancellation()
        guard generation == token, running, ownsEditor, let board, let owner, let plan,
              board.viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive,
              board.acceptsTutorWriting, board.contentRevision == revision,
              board.selected == plan.policy.selectedObject,
              TutorModelChoice.revision(owner.scope) == owner.revision,
              TutorPermissions.shared.epoch(owner.scope) == owner.permissionEpoch
        else { throw TutorError("资料已改变，请重新提问") }
    }

    func pause() {
        guard running || state == .waitingForCanvas else { return }
        generation = UUID()
        task?.cancel()
        task = nil
        playback.clear()
        state = .paused
        caption = String(localized:"已暂停书写",table:"Assistant")
    }

    func run() {
        guard state == .waitingForCanvas || state == .paused else { return }
        guard plan != nil, ownsEditor, let board, board.acceptsTutorWriting else {
            pause()
            error = String(localized:"请结束当前编辑后继续",table:"Assistant")
            return
        }
        revision = board.contentRevision
        state = .running
        error = ""
        caption = String(localized:"正在核对卷面",table:"Assistant")
        let token = UUID()
        generation = token
        task = Task { [weak self] in
            guard let self else { return }
            do { try await self.execute(token) }
            catch {
                guard self.generation == token else { return }
                self.pause()
                self.error = error is CancellationError ? String(localized:"已暂停书写",table:"Assistant") : error.localizedDescription
            }
        }
    }

    static func pageRequest(_ job:TutorWritingPlan, leaf:TutorWritingLeaf, image:String, brief:Bool) throws -> TutorJSON {
        let prompt = TutorWritingAnswer.prompt(for:job,number:leaf.number,brief:brief)
        // Closed request body. Do not send surrounding board contents, memory,
        // other conversations, a general catalog or any implicit web tools.
        guard prompt.utf16.count <= 2000 else { throw TutorError("请将书写要求缩短至 620 字以内。",table:"Assistant") }
        return ["nativeTutor":2,"intent":"explain","canvasActions":false,
            "protocol":"chatkit","threadId":job.policy.identity.thread.uuidString.lowercased(),
            "question":prompt,"language":Tutor.language,"omitCapture":true,
            "tutorMode":job.intent.hints ? TutorIntent.Style.hint.rawValue : TutorIntent.Style.automatic.rawValue,
            "pages":[image],"history":job.history]
    }

    private func read(_ leaf:TutorWritingLeaf, job:TutorWritingPlan, token:UUID) async throws {
        guard let account, let board, leaf.matches(board.allBlocks) else { throw TutorError("资料已改变，请重新提问") }
        try verify(token)
        let evidence = try await TutorWritingPage.prepare(leaf,screenshot:job.screenshot,recognize:recognize)
        try verify(token)
        let reused = job.choices?.match(leaf,page:evidence) ?? []
        let complete = !reused.isEmpty && reused.count == evidence.numbers.count &&
            (brief || reused.allSatisfy { $0.reason?.isEmpty == false })
        if localOnly || complete {
            install(reused,evidence:evidence,leaf:leaf,checkCoverage:true)
            return
        }
        let body = try Self.pageRequest(job,leaf:leaf,image:evidence.image,brief:brief)
        if job.route.personal == nil {
            // Leave one slot for a direct question on the managed endpoint.
            while let oldest = managedCalls.first, managedCalls.count >= 5 {
                let remaining = 61 + oldest.timeIntervalSinceNow
                if remaining > 0 {
                    caption = String(localized:"正在等待下一页请求",table:"Assistant")
                    try await Task.sleep(for:.seconds(min(61,remaining)))
                    try verify(token)
                    continue
                }
                managedCalls.removeFirst()
            }
            managedCalls.append(Date())
            caption = String(localized:"正在核对卷面",table:"Assistant")
        }
        let result = try await Tutor.stream(account:account,route:job.route,body:body,writingPage:true,webDispatch:{ [weak self] in
            guard let self else { throw CancellationError() }
            try self.verify(token)
            guard leaf.matches(board.allBlocks) else { throw TutorError("资料已改变，请重新提问") }
        }) { _ in }
        try verify(token)
        guard result.proposal == nil, let items = try? TutorWritingAnswer.decode(result.answer) else {
            throw TutorError("此页未收到可定位的逐题解析。请重试或跳过此页。",table:"Assistant")
        }
        install(items,evidence:evidence,leaf:leaf,checkCoverage:job.intent.checkCoverage)
    }

    private func install(_ items:[TutorWritingAnswer], evidence:TutorWritingPage,
                         leaf:TutorWritingLeaf, checkCoverage:Bool) {
        let pageLabel = String(leaf.number)
        if checkCoverage {
            let found = Set(items.map { String($0.id.drop(while:{ !$0.isNumber }).prefix(while:\.isNumber)) })
            for (id,box) in evidence.numbers where !found.contains(id) {
                issues.append(.init(label:pageLabel+" · "+id,detail:String(localized:"未找到对应解答",table:"Assistant"),target:box))
            }
        }
        if items.isEmpty && (evidence.numbers.isEmpty || !checkCoverage) {
            issues.append(.init(label:pageLabel,detail:String(localized:"此页没有可确认的题目",table:"Assistant"),target:leaf.area))
        }
        let duplicates = Dictionary(grouping:items,by:\.id).filter { $0.value.count > 1 }
        answers = items.enumerated().map { index,item in
            var item = item
            if plan?.intent.hints == true {
                let hint = item.reason ?? ""
                let unsafe = hint.range(of:#"(?:答案|选项|選項|正确|正確|等于|等於|=|(?i:\b(answer|option|correct|[A-H])\b))"#,
                                        options:.regularExpression) != nil
                item = TutorWritingAnswer(id:plan?.intent.placement == .automatic ? String(index+1) : item.id,target:item.target,quote:item.quote,
                                          reason:unsafe ? nil:hint,uncertain:unsafe || item.uncertain == true)
            }
            if duplicates[item.id] != nil { item.uncertain = true }
            return item
        }
        var resolved = evidence
        if plan?.intent.placement != .automatic {
            // Include verified scan anchors in the per-question placement limits.
            for answer in answers where resolved.numbers[answer.id] == nil {
                resolved.numbers[answer.id] = evidence.numberBox(answer,leaf:leaf)
            }
        }
        page = resolved
        cursor = 0
    }

    private func execute(_ token:UUID) async throws {
        guard let job = plan, let board, let account else { throw CancellationError() }
        while pageIndex < pages.count {
            try verify(token)
            try await awaitSave(token)
            let leaf = pages[pageIndex]
            pageNumber = leaf.number
            if progress?.checked.contains(leaf.id) == true { nextPage(); continue }
            guard leaf.matches(board.allBlocks) else { throw TutorError("资料已改变，请重新提问") }
            if page == nil {
                caption = String(localized:"正在核对卷面",table:"Assistant")
                try await read(leaf,job:job,token:token)
            }
            guard let page else { throw TutorError() }
            while cursor < answers.count {
                try verify(token)
                let item = answers[cursor]
                if progress?.includes(leaf.id,item.id) == true { cursor += 1; continue }
                question = item.id.tutorLimit(40)
                let edit: TutorWritingEdit
                do {
                    var layout = TutorWritingLayout(leaf:leaf,paper:page,scene:board.scene,style:style)
                    edit = try layout.prepare(item,brief:brief,hints:job.intent.hints,placement:job.intent.placement,ink:job.intent.ink)
                } catch {
                    let detail = job.intent.hints ? "" : [item.answer,item.reason].compactMap { $0 }.joined(separator:" · ")
                    issues.append(.init(label:"\(leaf.number) · \(question)",detail:[error.localizedDescription,detail].joined(separator:"\n"),
                                        target:item.rect(item.target,in:leaf.area) ?? leaf.area))
                    cursor += 1
                    question = ""
                    continue
                }
                caption = String(localized:"正在书写",table:"Assistant") + " · " + question
                if UIAccessibility.isVoiceOverRunning {
                    UIAccessibility.post(notification:.announcement,argument:caption)
                }
                #if DEBUG && targetEnvironment(simulator)
                let beforeY = board.visible.midY
                if PaperUIRelay.book != nil {
                    guard rate == 1, edit.review == nil, edit.blocks.contains(where: { $0.text.contains("利息计入其他收入") }),
                          leaf.number > 7 || edit.ink.contains(where:{ $0.ink.inkType == .pencil }),
                          (item.choiceBox == nil) == !edit.ink.contains(where:{ $0.ink.inkType == .monoline || $0.ink.inkType == .pen }),
                          (item.highlightBox == nil) == !edit.ink.contains(where:{ $0.ink.inkType == .marker })
                    else { throw TutorError() }
                }
                #endif
                try await playback.play(edit,on:board,work:work,rate:rate) { try self.verify(token) }
                #if DEBUG && targetEnvironment(simulator)
                if PaperUIRelay.book != nil {
                    if abs(board.visible.midY-beforeY) > 50 { focusedIDs.insert(item.id) }
                    if item.id == "15" && focusedIDs.count < 3 { throw TutorError() }
                    if item.id == "10" && focusedIDs.count < 20 { throw TutorError() }
                }
                #endif
                try verify(token)
                try job.route.check(account)
                guard leaf.matches(board.allBlocks) else { throw TutorError("资料已改变，请重新提问") }
                let receipt = try board.appendWriting(edit,question:item.id,leaf:leaf)
                playback.clear()
                revision = board.contentRevision
                pendingSave = revision
                if let review = edit.review {
                    issues.append(.init(label:"\(leaf.number) · \(question)",detail:review,target:edit.target))
                }
                progress?.written.append(receipt)
                pendingReceipt = receipt.id
                cursor += 1
                question = ""
                // Reserve the completed question even if Stop arrives during
                // autosave. On reopen the receipt must still match the board.
                try saveProgress()
                try await awaitSave(token)
            }
            progress?.checked.insert(leaf.id)
            try saveProgress()
            nextPage()
        }
        try verify(token)
        progress?.complete = true
        try saveProgress()
        finish(stopped:false)
    }

    private func awaitSave(_ token:UUID) async throws {
        guard let revision = pendingSave, let board else { return }
        caption = String(localized:"正在保存批注",table:"Assistant")
        while board.savedContentRevision < revision {
            if board.status == .failed { throw TutorError("批注未保存，请重试",table:"Assistant") }
            try verify(token)
            try await Task.sleep(for:.milliseconds(80))
        }
        try verify(token)
        try saveProgress()
        pendingSave = nil
        pendingReceipt = nil
    }

    private func saveProgress() throws {
        guard ownsEditor, let conversations, let owner else { throw CloudFailure.identity }
        var thread = conversations.current
        thread.writingProgress = progress
        try conversations.updateNotes(thread,boardID:owner.board)
    }

    private func nextPage() {
        page = nil
        cursor = 0
        question = ""
        answers.removeAll()
        pageIndex += 1
    }

    func skip() {
        guard canSkip, pages.indices.contains(pageIndex), answers.indices.contains(cursor) else { return }
        let leaf = pages[pageIndex]
        progress?.omitted.insert(TutorWritingProgress.key(leaf.id,answers[cursor].id))
        issues.append(.init(label:"\(leaf.number) · \(question)",detail:String(localized:"已跳过此题",table:"Assistant"),target:leaf.area))
        cursor += 1
        question = ""
        run()
    }

    func skipPage() {
        guard state == .paused, pages.indices.contains(pageIndex) else { return }
        let leaf = pages[pageIndex]
        issues.append(.init(label:String(leaf.number),detail:String(localized:"已跳过此页",table:"Assistant"),target:leaf.area))
        progress?.checked.insert(leaf.id)
        nextPage()
        run()
    }

    func stop() {
        guard running || state == .waitingForCanvas || state == .paused else { return }
        pause()
        finish(stopped:true)
    }

    private func finish(stopped:Bool) {
        task = nil
        state = stopped ? .stopped : .finished
        caption = stopped ? String(localized:"已停止书写",table:"Assistant") : String(localized:"书写结束",table:"Assistant")
        if let plan, ownsEditor, let conversations {
            let pending = pendingSave != nil && (board?.savedContentRevision ?? -1) < (pendingSave ?? 0)
            let submitted = pending && written.contains { $0.id == pendingReceipt }
            let saved = max(0,count-(submitted ? 1:0))
            let report = caption + " · " + String(localized:"已保存题数",table:"Assistant") + " \(saved)" +
                (pending ? "\n"+String(localized:"批注未保存，请重试",table:"Assistant") : "") +
                (issues.isEmpty ? "" : "\n"+issues.map { $0.label+"  "+$0.detail }.joined(separator:"\n").tutorLimit(5000))
            let refs = pages.prefix(min(pageIndex + (cursor > 0 ? 1:0),pages.count)).compactMap(\.reference)
            let turn = TutorTurn(question:plan.input.question,answer:report,sources:refs.map(\.label),output:nil,
                                 references:refs,providerID:plan.route.providerID,excludeFromPractice:true,toolName:"live_writing")
            do {
                progress?.reportID = turn.id
                try saveProgress()
                try conversations.append(turn,boardID:plan.policy.identity.board)
            }
            catch { self.error = error.localizedDescription }
        }
        plan = nil
        pages = []
        answers = []
        page = nil
        question = ""
    }

    func retract(all:Bool) {
        pause()
        guard ownsEditor, let board, let records = progress?.written, !records.isEmpty else { return }
        do {
            let requested = all ? records : Array(records.suffix(1))
            let removed = try board.retractWriting(requested)
            progress?.forget(removed)
            error = removed.count == requested.count ? "" : String(localized:"已保留你修改过的批注",table:"Assistant")
            if !removed.isEmpty { pendingSave = board.contentRevision }
            try saveProgress()
        } catch { self.error = error.localizedDescription }
    }

    func reveal(_ record:TutorWritingReceipt) {
        pause()
        guard ownsEditor, let board, written.contains(record) else { return }
        do { try board.revealWriting(record) }
        catch { self.error = error.localizedDescription }
    }

    func locate(_ target:CGRect? = nil) {
        pause()
        guard ownsEditor, let board, board.acceptsTutorWriting else { return }
        if let target { board.go(to:CGPoint(x:target.midX,y:target.midY),animated:!UIAccessibility.isReduceMotionEnabled) }
        else if let startView {
            board.applyZoom(startView.1,anchor:startView.0,at:CGPoint(x:board.view.bounds.midX,y:board.view.bounds.midY))
        }
    }

    func close() {
        pause()
        // Leaving the desk is an interruption. Keep the last report reachable
        // from this conversation, but never write to a replacement owner.
        if state == .paused && ownsEditor { finish(stopped:true) }
        state = .idle
        progress = nil
        pendingSave = nil
        owner = nil
        board = nil
        account = nil
        library = nil
        conversations = nil
        startView = nil
        plan = nil
        issues = []
        pages = []
        answers = []
        page = nil
        cursor = 0
        pageIndex = 0
        pageCount = 0
        pageNumber = 0
        question = ""
        pendingReceipt = nil
        error = ""
    }
}
