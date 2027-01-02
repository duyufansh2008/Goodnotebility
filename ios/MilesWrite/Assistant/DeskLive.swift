import SwiftUI
import PencilKit
import UIKit

extension WritingDesk {
    #if DEBUG && targetEnvironment(simulator)
    private func stageLiveCaptionFixtureIfRequested(_ session: LiveSession) {
        // No external model, microphone, file, or personal notebook may
        // provide this deterministic UI-test answer.
        guard let fixture = OpeningUITestFixture.active, fixture.holdA,
              ProcessInfo.processInfo.environment["MW_UI_LIVE_CAPTION_B"] == fixture.b.uuidString,
              library.workspace.isEmpty, !account.inAccountWorkspace, !account.workspaceLocked,
              library.workspaceIsReadable, phase == .active, UIApplication.shared.applicationState == .active,
              UIApplication.shared.isProtectedDataAvailable, !showLibrary, book.id == fixture.b,
              fixture.matches(book.store, book: fixture.b), fixture.matches(board.store, book: fixture.b),
              ownsDeskWork(account.generation), board.ready, board.blocks.isEmpty, board.drawing.strokes.isEmpty,
              session.active, session.scope == tutorCanvasScope, session.keyboard, !session.wantsVoice,
              session.turn == nil, session.draft.isEmpty, !session.input.active,
              session.phase == .idle, session.caption.isEmpty else { return }
        let words = "FIRST-CAPTION-SENTINEL\n" +
            String(repeating: "Synthetic local classroom explanation.\n", count: 110) +
            "LAST-CAPTION-SENTINEL"
        // Publish through production narration without creating an outgoing
        // turn or sound. The existing held speech fixture gives the pause
        // control a verifiable playback identity without installed voices.
        session.spoken = false
        session.narrate(words)
        session.keyboard = false
        session.spoken = true
        session.phase = .speaking
        let held = UUID()
        session.speech.heldTurn = held
        session.speech.read(words, id: held)
    }
    #endif

    @ViewBuilder var liveControls: some View {
        if let live, !account.workspaceLocked, !showingIntro {
            ZStack(alignment:.bottomTrailing) {
                if live.active {
                    LiveSurface(board:board,session:live, approve:{ approveLive(live) }, apply:{ liveApply(live,undo:$0) },
                                erase:{ liveErase(live) }, pin:{ livePin($0,in:live) }, ownsCaption: { expected in
                        phase == .active && UIApplication.shared.applicationState == .active &&
                            !account.workspaceLocked && library.workspaceIsReadable &&
                            UIApplication.shared.isProtectedDataAvailable && tutorCanvasScope == expected &&
                            ownsDeskWork(expected.generation)
                    })
                        .transition(.opacity)
                } else if (showLibrary || (!focusMode && (!tutorUI.visible || tutorUI.collapsed) && !board.tutorWriting.presented &&
                                           !board.palette && !board.typingOnCanvas && !board.voice.expanded)) &&
                            !showSettings && !showQuestions && !reading {
                    if live.hasBackgroundMemoRecovery(for:tutorCanvasScope) {
                        Button { startLive(at:.zero,typing:true) } label: {
                            Label(String(localized:"找回未保存便签",table:"Assistant"),systemImage:"note.text")
                                .font(.subheadline.weight(.medium)).padding(.horizontal,12).frame(minHeight:44)
                                .background(.regularMaterial,in:Capsule())
                        }.accessibilityIdentifier("live-recover-unsaved")
                            .disabled(phase != .active || !UIApplication.shared.isProtectedDataAvailable || (!showLibrary && !board.ready))
                            .padding(.trailing,showLibrary ? 24:80).padding(.bottom,showLibrary ? 24:16)
                    } else {
                        if !showLibrary && board.ready && library.workspaceIsReadable && phase == .active {
                            let page = liveDraftPage
                            LiveDraftButton(page:page) { restoreLiveDrafts($0,page:$1,live:live) }
                                .id(page).padding(.bottom,76).padding(.trailing,80)
                        }
                        LiveLaunch(start:{ point, typing in startLive(at:point,typing:typing) })
                            .padding(.trailing,showLibrary ? 24:80)
                            .padding(.bottom,showLibrary ? 24:16)
                            .transition(.scale.combined(with:.opacity))
                    }
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.bottomTrailing)
            .animation(reduceMotion ? nil:.smooth(duration:0.25),value:live.active)
            .onChange(of:tutorCanvasScope,initial:true) { _,scope in
                if live.active { live.attach(to:scope,voice:board.voice) }
            }
            .onChange(of:showLibrary) { _,shown in
                guard live.active else { return }
                if live.plannedBook == nil {
                    live.interrupt()
                    if shown { live.destination = nil }
                    live.previous = []
                    live.checkpoints = []
                    live.detail = nil
                    live.continuationQuestion = nil
                    live.includeNext = false
                    live.practice = false
                    live.history = []
                    live.showingHistory = false
                    live.retry = nil
                    live.proposals = []
                    live.memoOpen = false
                    live.accessKey = nil
                    live.readingLabel = nil
                    live.transcript = ""
                    live.caption = ""
                    live.resumeSoon()
                }
            }
            .onChange(of:showSettings || showQuestions || reading || panel != nil || pickingPhoto || showingIntro) { _,hidden in
                if hidden && live.active { live.end() }
            }
            .onChange(of:tutorUI.visible && !tutorUI.collapsed) { _,visible in
                if visible && live.active { live.end() }
            }
            .onChange(of: board.ready && !showLibrary && live.pendingAttachment != nil, initial: true) { _, ready in
                if ready { revealLiveAttachment(live) }
            }
            .onChange(of:board.ready && !showLibrary && live.turn == nil && live.pendingAttachment == nil &&
                      live.scope == tutorCanvasScope && live.destination?.book == book.id,initial:true) { _,ready in
                guard ready, live.active, let plan = live.destination, library.current.id == plan.book else { return }
                live.destination = nil
                live.submit(plan.question)
            }
            .onChange(of:live.pinDraft) { _,id in if let id { retryLiveDraft(live,id:id) } }
            #if DEBUG && targetEnvironment(simulator)
            // Only an ordinary new keyboard session may publish this fixture.
            // The background memo recovery starts with keyboard=false.
            .onChange(of:live.active) { _, active in
                if active { stageLiveCaptionFixtureIfRequested(live) }
            }
            #endif
            .task(id:live.turn?.id) {
                if let turn = live.turn, live.active { await performLive(turn,live) }
            }
        }
    }

    func startLive(at point:CGPoint,typing:Bool) {
        guard let live, !account.workspaceLocked, library.workspaceIsReadable, phase == .active,
              UIApplication.shared.isProtectedDataAvailable else { return }
        let scope = tutorCanvasScope
        if live.hasBackgroundMemoRecovery(for:scope) {
            guard library.current.id == book.id, library.current.directory == book.directory,
                  ownsDeskWork(scope.generation) else { return }
            if showLibrary { showLibrary = false; return }
            guard board.ready else { return }
            board.tutorWriting.pause()
            if tutorUI.visible { collapseTutor() }
            board.finishCanvasText()
            live.recoverBackgroundMemos(ownedBy:scope,voice:board.voice)
            return
        }
        board.tutorWriting.pause()
        if tutorUI.visible { collapseTutor() }
        if !showLibrary { board.finishCanvasText() }
        #if DEBUG && targetEnvironment(simulator)
        if stageFailedLiveMemoFixture(live, scope:scope) { return }
        #endif
        live.begin(at:point,voice:board.voice,scope:tutorCanvasScope,typing:typing)
    }

    #if DEBUG && targetEnvironment(simulator)
    /// The disposable UI test's own notebook; fail the actual file create,
    /// not a mock save result. No model, microphone or private source is used.
    private func stageFailedLiveMemoFixture(_ live:LiveSession,scope:TutorCanvasShortcutScope) -> Bool {
        let env = ProcessInfo.processInfo.environment
        guard env["MW_UI_LIVE_UNSAVED_MEMO"] != nil else { return false }
        guard let fixture = OpeningUITestFixture.active, fixture.holdA,
              env["MW_UI_LIVE_UNSAVED_MEMO"] == fixture.b.uuidString,
              library.workspace.isEmpty, !account.inAccountWorkspace, !showLibrary, board.ready,
              book.id == fixture.b, fixture.matches(book.store,book:fixture.b),
              fixture.matches(board.store,book:fixture.b), openingOwner() != nil else { return true }
        let page = liveDraftPage
        let fm = FileManager.default
        guard !fm.fileExists(atPath:page.folder.path) else { return true }
        do {
            try fm.createDirectory(at:page.folder.deletingLastPathComponent(),withIntermediateDirectories:true)
            try Data([1]).write(to:page.folder,options:.withoutOverwriting)
        } catch { return true }
        defer { try? fm.removeItem(at:page.folder) }
        live.begin(at:.zero,voice:board.voice,scope:scope,typing:true)
        live.keyboard = false
        live.stage(.init(text:"Live recovery fixture: 42",plot:nil),on:page)
        return true
    }
    #endif

    /// Full-screen covers own touch delivery. Hand off to the same window,
    /// without taking a snapshot of a password form, reader or question sheet.
    var liveCoverButton: some View {
        LiveLaunch(start:{ point,typing in
            guard !account.workspaceLocked else { return }
            showSettings = false
            showQuestions = false
            reading = false
            startLive(at:point,typing:typing)
        }).padding(20)
    }

    private func approveLive(_ session:LiveSession) {
        guard session.active, session.scope == tutorCanvasScope,
              let words = session.retry, let pending = session.pendingKey else { return }
        if showLibrary || (session.pendingView == board.visible && session.pendingRevision == board.contentRevision &&
                           session.pendingPage == board.currentPage) {
            session.accessKey = pending
        } else { session.accessKey = nil }
        session.pendingKey = nil
        session.submit(words)
    }

    private func liveApply(_ session:LiveSession,undo:Bool) {
        guard session.scope == tutorCanvasScope, !account.workspaceLocked else { return }
        session.interrupt()
        do {
            let edits = undo ? session.applied : session.proposals
            let changed = try library.applyLiveCategories(edits,undo:undo)
            session.applied = undo ? [] : edits
            session.proposals = []
            let result = undo ? String(localized:"已撤回分类",table:"Assistant") : String(localized:"已整理笔记",table:"Assistant")
            session.narrate(result + " · \(changed)")
            session.resumeSoon()
        } catch { session.caption = error.localizedDescription; session.proposals = [] }
    }

    private func liveErase(_ session:LiveSession) {
        guard session.scope == tutorCanvasScope, !showLibrary, !account.workspaceLocked else { return }
        session.interrupt()
        do {
            try LivePages.remove(on:board,session:session)
            session.resumeSoon()
        } catch { session.caption = error.localizedDescription }
    }

    private func livePin(_ memo:LiveSession.Memo,in session:LiveSession) {
        guard session.scope == tutorCanvasScope, !showLibrary, !account.workspaceLocked,
              !session.uncertainRecoveredMemoIDs.contains(memo.id) else { return }
        session.interrupt()
        session.memoOpen = false
        session.submit(memo.text.isEmpty ? "Live" : memo.text,pin:memo.id)
    }

    private func performLive(_ turn:LiveSession.Turn,_ session:LiveSession) async {
        guard let owner = session.scope, owner == tutorCanvasScope else { session.end(); return }
        let valid: TutorWeb.DispatchCheck = {
            guard session.active, session.turn?.id == turn.id, session.scope == owner,
                  tutorCanvasScope == owner, ownsDeskWork(owner.generation),
                  !account.workspaceLocked, library.workspaceIsReadable,
                  UIApplication.shared.isProtectedDataAvailable,
                  UIApplication.shared.applicationState == .active else { throw CancellationError() }
        }
        do {
            try valid()
            if let id = turn.pinID {
                guard let memo = session.memos.first(where:{ $0.id == id }), !showLibrary else { throw TutorError() }
                guard !session.partialPins.contains(id), !session.uncertainRecoveredMemoIDs.contains(id) else {
                    throw TutorError("新页已有部分内容，请先核对本次书写。",table:"Assistant")
                }
                if let records = session.pinnedReceipts[id] {
                    guard !records.isEmpty, records.allSatisfy({ $0.intact(in:board.scene) }) else {
                        throw TutorError("批注已更改，请核对",table:"Assistant")
                    }
                } else {
                    let first = session.receipts.count
                    try await liveWritePages([.init(say:memo.text,text:memo.text,equation:memo.equation,table:memo.table)],
                                             count:1,session:session,check:valid)
                    try valid()
                    session.pinnedReceipts[id] = Array(session.receipts.dropFirst(first))
                    session.partialPins.remove(id)
                }
                board.save()
                guard board.status == .saved else { throw CocoaError(.fileWriteUnknown) }
                try session.discard(memo)
                session.pinnedReceipts[id] = nil
                session.caption = String(localized:"已写入新页",table:"Assistant")
                session.turn = nil
                session.resumeSoon()
                return
            }
            if try await resolveLiveChoice(turn.text, in:session, check:valid) {
                guard session.turn?.id == turn.id else { return }
                session.turn = nil
                if session.plannedBook == nil { session.resumeSoon() }
                return
            }
            let action = LiveIntent.compact(turn.text)
            if !showLibrary && !turn.text.contains(where:{ "？?「」“”".contains($0) }) {
                if ["我来算","我來算","让我试试","等我寫","等我計","letmetry","illtry"].contains(action) {
                    session.leaveForPractice()
                    return
                }
                let undo = ["撤回上一步","撤销上一步","撤回本题","撤回本題","刚才那条线撤掉","undolaststep","undothisquestion"]
                if undo.contains(action) {
                    try retractStep(session,topic:action.hasSuffix("本题") || action.hasSuffix("本題") || action.hasSuffix("question"),
                                    inkOnly:action.contains("线"))
                    session.turn = nil
                    session.resumeSoon()
                    return
                }
            }
            let command = LiveIntent.parse(turn.text,onShelf:showLibrary)
            if command != .remove { session.memoOpen = false }
            if command != .lesson { session.includeNext = false; session.continuationQuestion = nil }
            switch command {
            case .finish:
                if !session.unprotectedMemos.isEmpty { session.interrupt(); session.closeWarning = true }
                else { session.end() }
                return
            case .shelf:
                try checkLiveDeparture()
                guard showLibrary || saveCurrentBeforeNotebookDeparture() else { throw CocoaError(.fileWriteUnknown) }
                withAnimation(.smooth) { showLibrary = true }
            case .find(let query):
                try await findLiveBook(query, in:session, check:valid)
            case .another:
                try openLiveBook(session.candidateIndex + 1, in:session)
            case .organize:
                session.proposals = LiveIntent.categories(library.books)
                if session.proposals.isEmpty { session.narrate(String(localized:"没有可自动分类的笔记",table:"Assistant")) }
                else { session.phase = .idle }
            case .mistakes(let today):
                let cards = try await TutorMistakeStore.shared.read(owner.workspace)
                try valid()
                let entries = LiveMistakes.collect(cards,today:today,book:showLibrary || today ? nil : book.id)
                if entries.isEmpty { session.narrate(String(localized:"没有找到已记录的错题",table:"Assistant")); break }
                var notebook = Board.notebook()
                let groups = try LivePages.compose(entries,count:1,startingAt:0)
                notebook.pages = NotePages(sheets:groups.map { _ in .init() })
                notebook.blocks = groups.flatMap { $0 }
                let title = String(localized:"错题本",table:"Assistant") + " · " + Date.now.formatted(date:.abbreviated,time:.omitted)
                try checkLiveDeparture()
                guard showLibrary || saveCurrentBeforeNotebookDeparture() else { throw CocoaError(.fileWriteUnknown) }
                let id = UUID()
                session.plannedBook = id
                try library.create(notebook,title:title,id:id)
                showLibrary = false
                session.narrate(title + " · \(entries.count)")
            case .pinMemo:
                guard !showLibrary, let memo = session.currentMemo else { throw TutorError("没有可写入的便签",table:"Assistant") }
                livePin(memo,in:session)
                return
            case .remove:
                guard !showLibrary else { session.narrate(String(localized:"请先打开笔记",table:"Assistant")); break }
                liveErase(session)
                return
            case .page(let delta,let teach):
                guard !showLibrary else { throw TutorError("请先打开笔记",table:"Assistant") }
                let destination = try await livePage(delta)
                try valid()
                if teach {
                    try await liveLesson(turn,session,check:valid)
                } else { session.narrate(String(localized:"第 \(destination+1) 页",table:"Assistant")) }
            case .lesson:
                try await liveLesson(turn,session,check:valid)
            }
            guard session.turn?.id == turn.id else { return }
            session.turn = nil
            if session.permission == nil && session.proposals.isEmpty && session.plannedBook == nil { session.resumeSoon() }
        } catch {
            guard session.turn?.id == turn.id else { return }
            session.plannedBook = nil
            session.interrupt()
            session.retry = turn.pinID == nil ? turn.text : nil
            session.transcript = ""
            session.caption = error is CancellationError ? String(localized:"已暂停",table:"Assistant") : error.localizedDescription
        }
    }

    func checkLiveDeparture() throws {
        guard !board.voice.capturing, !board.voice.preparing else {
            throw TutorError("本次录音已保留。请先在工具栏结束录音，再重试切换笔记。", table: "Recording")
        }
    }

    var liveDocument: BoardBlock? {
        let view = board.visible
        func overlap(_ file:BoardBlock) -> CGFloat {
            let rect = file.frame.intersection(view)
            return rect.width*rect.height
        }
        return board.blocks.filter { $0.kind == .pdf && $0.frame.intersects(view) }
            .max { overlap($0) < overlap($1) }
    }

    private func livePage(_ delta:Int) async throws -> Int {
        guard board.acceptsTutorWriting else { throw TutorError() }
        if var file = liveDocument, !file.continuousPDF, Documents.pageCount(file) > 1 {
            let leaves = try TutorWritingLeaf.pdf(file,all:board.blocks)
            let index = leaves.first(where:{ $0.area.contains(board.boardCenter) })?.page ?? file.page
            let next = index+delta
            guard (0..<Documents.pageCount(file)).contains(next) else {
                throw TutorError("已经到达页边界",table:"Assistant")
            }
            let from = board.boardCenter
            if !leaves.contains(where:{ $0.page == next }) {
                file.page = next
                let tool = board.instrument
                let selection = board.selected
                if !reduceMotion {
                    let transition = CATransition()
                    transition.type = .push
                    transition.subtype = delta < 0 ? .fromLeft : .fromRight
                    transition.duration = 0.29
                    board.view.layer.add(transition,forKey:"live-sheet")
                }
                board.apply(file,centerNew:false)
                board.instrument = tool
                board.selected = selection
                guard let updated = board.blocks.first(where:{ $0.id == file.id }), updated.page == next else {
                    throw TutorError()
                }
                board.go(to:from,animated:false)
                file = updated
            }
            guard let target = try TutorWritingLeaf.pdf(file,all:board.blocks).first(where:{ $0.page == next }) else { throw TutorError() }
            try await LivePan.move(board,to:CGPoint(x:target.area.midX,y:target.area.midY),
                                   scale:board.canvas.zoomScale,clock:live?.playback)
            return next
        }
        if let pages = board.pages {
            let target = board.currentPage+delta
            guard pages.sheets.indices.contains(target) else { throw TutorError("已经到达页边界",table:"Assistant") }
            try await liveFocusPage(target,pages:pages)
            return target
        }
        if let file = liveDocument,
           let leaves = try? TutorWritingLeaf.pdf(file,all:board.blocks),
           let index = leaves.firstIndex(where:{ $0.area.contains(board.boardCenter) }), leaves.indices.contains(index+delta) {
            let next = leaves[index+delta]
            try await LivePan.move(board,to:CGPoint(x:next.area.midX,y:next.area.midY),scale:board.canvas.zoomScale,clock:live?.playback)
            return next.number-1
        }
        throw TutorError("已经到达页边界",table:"Assistant")
    }

    func liveFocusPage(_ index:Int,pages:NotePages) async throws {
        let rect = pages.frame(index)
        let scale = min(board.canvas.zoomScale, max(board.canvas.minimumZoomScale,
            min(board.canvas.bounds.width/(rect.width+48),board.canvas.bounds.height/(rect.height+48))))
        try await LivePan.move(board,to:CGPoint(x:rect.midX,y:rect.midY),scale:scale,clock:live?.playback)
        guard pages == board.pages, board.visible.intersects(rect) else { throw CancellationError() }
    }
}

enum LiveMistakes {
    static func collect(_ cards:[TutorMistake],today:Bool,book:UUID?,now:Date = .now) -> [LiveStep] {
        cards.compactMap { card in
            guard card.wasWrong, card.locked != true, book == nil || card.book == book else { return nil }
            if today {
                let dates = (card.attempts ?? []).filter { $0.result == .wrong }.map(\.date)
                guard (dates + [card.created].compactMap { $0 }).contains(where:{ Calendar.current.isDate($0,inSameDayAs:now) }) else { return nil }
            }
            let content = [card.topic,card.prompt,card.reason,card.solution].filter { !$0.isEmpty }.joined(separator:"\n")
            return content.isEmpty ? nil : LiveStep(say:card.prompt,text:content)
        }
    }
}
