import SwiftUI
import PencilKit

extension WritingDesk {
    private func flowProof(_ session:LiveSession) -> String {
        guard let pages = board.pages else { return "none" }
        _ = session.receipts.count
        let drawing = board.drawing
        let onSheet = drawing.strokes.filter { pages.inkSheet($0) == board.currentPage }.count
        let graphs = board.blocks.filter { $0.diagram != nil }.count
        let proofs = ["page=\(board.currentPage+1)", "sheets=\(pages.sheets.count)",
            "ink=\(drawing.strokes.count)", "onSheet=\(onSheet)", "graphs=\(graphs)",
            "annotations=\(board.blocks.filter { $0.kind == .text }.count)"]
        return proofs.joined(separator:",")
    }

    @ViewBuilder var liveControls: some View {
        if let live, !account.workspaceLocked, !showingIntro {
            ZStack(alignment:.bottomTrailing) {
                if live.active {
                    LiveSurface(session:live, proof:flowProof(live), approve:{ approveLive(live) }, apply:{ liveApply(live,undo:$0) },
                                erase:{ liveErase(live) }, pin:{ livePin($0,in:live) })
                        .transition(.opacity)
                } else if (showLibrary || (!focusMode && (!tutorUI.visible || tutorUI.collapsed) && !board.tutorWriting.presented &&
                                           !board.palette && !board.typingOnCanvas && !board.voice.expanded)) &&
                            !showSettings && !showQuestions && !reading {
                    LiveLaunch(start:{ point, typing in startLive(at:point,typing:typing) })
                        .padding(.trailing,showLibrary ? 24:80)
                        .padding(.bottom,showLibrary ? 24:16)
                        .transition(.scale.combined(with:.opacity))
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
                    live.previous = []
                    live.history = []
                    live.showingHistory = false
                    live.retry = nil
                    live.proposals = []
                    live.memoOpen = false
                    live.accessKey = nil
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
            .task(id:live.turn?.id) {
                if let turn = live.turn, live.active { await performLive(turn,live) }
            }
        }
    }

    func startLive(at point:CGPoint,typing:Bool) {
        guard let live, !account.workspaceLocked, library.workspaceIsReadable, phase == .active else { return }
        board.tutorWriting.pause()
        if tutorUI.visible { collapseTutor() }
        if !showLibrary { board.finishCanvasText() }
        live.begin(at:point,voice:board.voice,scope:tutorCanvasScope,typing:typing)
    }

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
        guard session.scope == tutorCanvasScope, !showLibrary, !account.workspaceLocked else { return }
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
                try await liveWritePages([.init(say:memo.text,text:memo.text,equation:memo.equation,table:memo.table)],
                                         count:1,session:session,check:valid)
                session.memos.removeAll { $0.id == memo.id }
                session.caption = String(localized:"已写入新页",table:"Assistant")
                session.turn = nil
                session.resumeSoon()
                return
            }
            var command = LiveIntent.parse(turn.text)
            if showLibrary && command == .lesson {
                let s = LiveIntent.compact(turn.text)
                if s.contains("整理") && !s.contains("总结") { command = .organize }
                else if s.contains("打开") || s.contains("找一下") { command = .find(turn.text) }
            }
            if command != .remove { session.memoOpen = false }
            switch command {
            case .finish: session.end(); return
            case .shelf:
                guard showLibrary || saveCurrentBeforeNotebookDeparture() else { throw CocoaError(.fileWriteUnknown) }
                withAnimation(.smooth) { showLibrary = true }
            case .find(let query):
                session.candidates = LiveIntent.matches(query,library.books)
                session.candidateIndex = 0
                try openCandidate(session)
            case .another:
                session.candidateIndex += 1
                try openCandidate(session)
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
                guard showLibrary || saveCurrentBeforeNotebookDeparture() else { throw CocoaError(.fileWriteUnknown) }
                let id = UUID()
                session.plannedBook = id
                try library.create(notebook,title:title,id:id)
                showLibrary = false
                session.narrate(title + " · \(entries.count)")
            case .pinMemo:
                guard !showLibrary, let memo = session.memos.last else { throw TutorError("没有可写入的便签",table:"Assistant") }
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

    private func openCandidate(_ session:LiveSession) throws {
        guard session.candidates.indices.contains(session.candidateIndex),
              let item = library.books.first(where:{ !$0.archived && $0.id == session.candidates[session.candidateIndex] })
        else { throw TutorError("没有找到其他匹配的笔记",table:"Assistant") }
        guard showLibrary ? saveCurrent() : saveCurrentBeforeNotebookDeparture(to:item) else { throw CocoaError(.fileWriteUnknown) }
        if item.id != book.id {
            session.plannedBook = item.id
            try library.open(item)
        }
        withAnimation(.smooth(duration:0.32)) { showLibrary = false }
        session.narrate(item.name)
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
