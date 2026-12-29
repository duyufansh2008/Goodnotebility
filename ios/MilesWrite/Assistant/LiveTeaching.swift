import SwiftUI
import os
import PencilKit

extension WritingDesk {
    @MainActor func liveLesson(_ turn:LiveSession.Turn,_ session:LiveSession,
                               check:@escaping TutorWeb.DispatchCheck) async throws {
        try check()
        let continuing = ["继续","繼續","继续讲","繼續講","continue","goon","resume"].contains(LiveIntent.compact(turn.text))
        let pending = continuing ? session.checkpoints.last : nil
        let words = pending?.needsResponse == true ? (pending?.question ?? turn.text) : turn.text
        let prompt = LiveIntent.compact(words)
        let shelf = showLibrary
        if let language = LiveStudyCommand.narration(words) { session.voiceOverride = language }
        let mode = LiveTeachingMode(words)
        let generation = account.generation
        let scope = TutorVault.scope(subject:account.subject,personal:account.inAccountWorkspace)
        if !session.online || TutorModelChoice.read(scope) == .apple {
            guard pending == nil else { throw TutorError("资料已改变，请重新提问",table:"Assistant") }
            session.readingLabel = String(localized:"本机模式 · 只读问题文字",table:"Assistant")
            session.previous = []
            session.accessKey = nil
            let reply = try await OnDeviceTutor.askScoped(words,live:session.narration,validate:check)
            try check()
            session.narrate(reply)
            return
        }
        let route = try TutorRoute(account:account)
        let epoch = TutorPermissions.shared.epoch(scope)
        let validate: TutorWeb.DispatchCheck = {
            try check()
            try route.check(account)
            guard session.online, showLibrary == shelf, account.generation == generation,
                  TutorPermissions.shared.epoch(scope) == epoch else { throw CancellationError() }
        }
        if pending == nil, let answer = try await liveWeb(words,route:route,validate:validate) {
            try validate()
            session.narrate(answer)
            return
        }
        let summary = ["总结","整理成笔记","概括","summarize"].contains(where:prompt.contains)
        let sourcePages = LiveIntent.sourcePages(words)
        let needsFile = !session.screenOnly && !shelf && (summary || !sourcePages.isEmpty) &&
            !prompt.contains("这页") && !prompt.contains("当前页") && !prompt.contains("本页")
        let visibleFiles = needsFile ? board.blocks.filter { $0.kind == .pdf && $0.canvasBounds.intersects(board.visible) } : []
        let selectedFile = visibleFiles.first { $0.id == board.selected }
        guard selectedFile != nil || visibleFiles.count <= 1 else {
            throw TutorError("这里有多份讲义，请选中要读的那一份。",table:"Assistant")
        }
        let source = selectedFile ?? visibleFiles.first
        let allLeaves = try source.map { file -> [TutorWritingLeaf] in
            if TutorWritingLeaf.split(file) == nil && !file.continuousPDF {
                return (0..<Documents.pageCount(file)).map {
                    TutorWritingLeaf(source:file,page:$0,number:$0+1,area:file.frame)
                }
            }
            return try TutorWritingLeaf.pdf(file,all:board.blocks)
        } ?? []
        let leaves = sourcePages.isEmpty ? allLeaves : allLeaves.filter { sourcePages.contains($0.number) }
        if !session.screenOnly && !sourcePages.isEmpty && !shelf && Set(leaves.map(\.number)) != sourcePages &&
            !(source == nil && board.pages != nil && sourcePages == [board.currentPage+1]) {
            throw TutorError("未找到指定的原文页",table:"Assistant")
        }
        let newPages = LiveIntent.requestedPages(words) ?? (!summary || leaves.isEmpty ? nil : (sourcePages.isEmpty ? 3 : 1))
        let avoidMemo = ["不要便签","不用便签","别用便签","不要用便签","不要便利贴","不要用便利贴","不用便利贴","不用便箋","不要便箋","直接写在纸上","nostickynotes"].contains { prompt.contains($0) }
        let base = LiveReading.plan(view:board.visible,pages:board.pages,current:board.currentPage,
                                       blocks:board.blocks,selected:board.selected,
                                       screenOnly:shelf || !leaves.isEmpty || session.screenOnly)
        if session.includeNext && session.continuationQuestion != words { session.includeNext = false }
        let reading = try await liveDetail(base,words:words,session:session,check:validate)
        try validate()
        let policy = [route.disclosureReceiver,route.providerID,route.personal?.assistant ?? "managed",
                      library.canvasID,String(describing:epoch),String(generation)].joined(separator:"|")
        let title = route.personal?.base.host ?? TutorRoute.managedRecipient
        let expanded = !shelf && (reading.expanded || !leaves.isEmpty)
        let scopeID: String
        if shelf { scopeID = "text" }
        else if !leaves.isEmpty { scopeID = "pdf|" + leaves.map(\.id).joined(separator:",") }
        else if reading.expanded { scopeID = reading.key }
        else if let pages = board.pages, pages.sheets.indices.contains(board.currentPage) {
            scopeID = "screen|\(pages.sheets[board.currentPage].id)"
        } else { scopeID = "screen|\(board.currentPage)|\(reading.area)" }
        let lessonID = policy + "|" + scopeID
        let prior = try session.resumePlan(continuing:continuing,source:lessonID,area:reading.area,revision:board.contentRevision)
        let resume = prior?.needsResponse == true ? nil : prior
        let grant = session.prepareReading(source: lessonID,
                                           revision: expanded ? board.contentRevision : nil)
        if session.accessKey != grant && resume == nil {
            session.pendingExpansion = expanded
            session.pendingView = board.visible
            session.pendingRevision = board.contentRevision
            session.pendingPage = board.currentPage
            let content: String
            if shelf { content = String(localized:"文字对话",table:"Assistant") }
            else if leaves.isEmpty {
                let area = reading.expanded ? reading.label : String(localized:"每次提问时的当前画面",table:"Assistant")
                content = area + " · " + String(localized:"对话及纸面书写",table:"Assistant")
            }
            else if !sourcePages.isEmpty {
                let numbers = leaves.map { String($0.number) }.joined(separator:", ")
                content = String(localized:"原文第 \(numbers) 页 · 对话 · 书写",table:"Assistant")
            } else { content = String(localized:"全部 \(leaves.count) 页 · 对话 · 书写",table:"Assistant") }
            let name = source.map { TutorSources.displayName($0) + " · " } ?? ""
            session.permission = "\(title)\n\(name)\(content)"
            session.readingLabel = nil
            session.pendingKey = grant
            session.retry = LiveIntent.parse(words) == .page(-1,teach:true) || LiveIntent.parse(words) == .page(1,teach:true)
                ? String(localized:"讲解当前画面里的类似题",table:"Assistant") : turn.text
            session.phase = .idle
            return
        }
        var evidence: TutorWritingPage?
        let indexer = LivePageIndex()
        var scanning:Task<Void,Error>?
        defer { scanning?.cancel() }
        let viewport = board.visible
        let revision = board.contentRevision
        let leaf = TutorWritingLeaf(source:nil,page:board.currentPage,number:board.currentPage+1,area:reading.area)
        session.readingLabel = shelf ? nil : (source.map { TutorSources.displayName($0) } ?? reading.label)
        let frozen: TutorWeb.DispatchCheck = {
            try validate()
            let sameSheet = reading.sheet.map { board.currentPage == $0 && reading.area.intersects(board.visible) } ?? false
            guard session.accessKey == grant || resume != nil, shelf || (board.acceptsTutorWriting && board.contentRevision == revision &&
                (board.visible == viewport || sameSheet) && TutorSources.permitsCanvasCapture(board.allBlocks,in:reading.area)) else {
                throw TutorError("资料已改变，请重新提问",table:"Assistant")
            }
        }
        try frozen()
        session.transcript = ""
        session.caption = shelf ? "" : String(localized:"正在看这道题",table:"Assistant")
        if !shelf && leaves.isEmpty {
            let image = try reading.image(on:board)
            if let bitmap = image.cgImage {
                scanning = Task { try await indexer.load(bitmap) }
            }
            evidence = try await TutorWritingPage.prepare(leaf,screenshot:image,recognize:false)
        }
        try frozen()
        var steps = resume?.remaining ?? []
        var opening:LiveStep?
        let request = resume?.question ?? words
        let topic = session.detail.map { $0.base + "|" + $0.question.label } ?? turn.id.uuidString
        session.continuationQuestion = nil
        session.includeNext = false
        if resume == nil && leaves.isEmpty && !shelf && newPages == nil {
            if prior?.needsResponse == true { session.checkpoints.removeLast() }
            session.streaming = .init(source:lessonID,area:reading.area,question:words,revision:revision,
                                      remaining:[],needsResponse:true,deliveredObservation:prior?.deliveredObservation)
        }
        let count = max(1,leaves.count)
        let plan = newPages.map { "Organize the result into \($0) new pages. Cover different concepts on each page. Place editable text on the NEW portrait sheet (768×1086 pt) using layout.box in 0..1000, layout.size and layout.color. Reserve space for headings, examples and figures." } ?? ""
        for index in 0..<(resume == nil ? count : 0) {
            try frozen()
            let page: TutorWritingPage?
            if leaves.isEmpty { page = evidence }
            else {
                let input = leaves[index]
                guard input.matches(board.allBlocks) else { throw CancellationError() }
                session.caption = "\(index+1) / \(count)"
                page = try await TutorWritingPage.prepare(input,screenshot:nil,recognize:false)
            }
            try frozen()
            let skip = prior?.deliveredObservation == nil ? "" : " The opening observation was already delivered. Continue directly from it."
            let guidance = mode.direction + "\n" + session.narration.direction + "\n" + plan + skip +
                (leaves.isEmpty ? "" : summary ? " Summarize this slide \(index+1)/\(count) concisely, without repeating other slides."
                    : " Answer from original page \(leaves[index].number). Do not invent missing information.")
            let spaces = newPages == nil && mode != .hint ? page?.mask.liveSpaces() ?? "" : ""
            let hints = spaces.isEmpty ? "" : "\n可用留白参考，可自行划分或另选：" + spaces
            let instruction = shelf ? session.narration.direction + "\nStudent: " + words
                : try LiveStep.request(words,guidance:guidance,hints:hints,personal:route.personal != nil)
            var body: TutorJSON = ["nativeTutor":2,"intent":"explain","canvasActions":false,
                "threadId":turn.id.uuidString.lowercased(),"protocol":"chatkit","question":instruction,
                "language":session.narration.promptLanguage ?? Tutor.language,"history":Array(session.previous.suffix(6)),
                "pages":page.map { [$0.image] } ?? [],"tutorMode":TutorIntent.Style.automatic.rawValue]
            if page != nil {
                if route.personal != nil { body["liveLesson"] = true }
                else { body["omitCapture"] = true }
            }
            if shelf { body["textOnly"] = true }
            if route.personal == nil {
                while let first = session.managedCalls.first, session.managedCalls.count >= 5 {
                    let remaining = 61+first.timeIntervalSinceNow
                    if remaining <= 0 { session.managedCalls.removeFirst(); continue }
                    session.caption = String(localized:"正在等待下一页请求",table:"Assistant")
                    try await Task.sleep(for:.seconds(min(61,remaining)))
                    try frozen()
                }
                session.managedCalls.append(.now)
            }
            try await session.waitForVoice()
            try frozen()
            let response = try await Tutor.stream(account:account,route:route,body:body,
                writingPage:page != nil,webDispatch:frozen) { progress in
                guard session.turn?.id == turn.id, !session.paused, mode != .hint else { return }
                if shelf { session.caption = String(progress.suffix(250)); return }
                guard session.streaming != nil, opening == nil, let first = LiveStep.opening(progress),
                      first.say != prior?.deliveredObservation else { return }
                do { try frozen() } catch { return }
                BoardSignposts.work.emitEvent("Live observation ready")
                opening = first
                session.observation = first.say
                session.narrate(first.say)
            }
            try frozen()
            guard response.proposal == nil else { throw TutorError() }
            var rows = shelf ? [LiveStep(say:response.answer)] : try LiveStep.decode(response.answer)
            if count > 1, let newPages {
                for i in rows.indices { rows[i].page = 1+index*newPages/count }
            }
            steps += rows
        }
        try frozen()
        try route.check(account)
        guard !steps.isEmpty else { throw TutorError() }
        if resume == nil {
            steps = mode.prepare(steps,language:session.narration)
            if opening == nil { BoardSignposts.work.emitEvent("Live complete response ready") }
        }
        if let first = opening {
            guard first == steps.first else { throw TutorError() }
            try await session.waitForVoice()
            try frozen()
            session.finishStep(first.say,question:request)
            session.streaming?.deliveredObservation = first.say
            session.observation = nil
            steps.removeFirst()
        } else if let line = prior?.deliveredObservation, steps.first?.role == "observe", steps.first?.say == line {
            steps.removeFirst()
        }
        if shelf || (!leaves.isEmpty && newPages == nil) {
            for step in steps {
                try await session.waitForVoice()
                try frozen()
                session.narrate(step.say)
                try await session.waitForVoice()
                try frozen()
                session.finishStep(step.say,question:request)
            }
            return
        }
        if let newPages {
            try await liveWritePages(steps,count:newPages,session:session,check:validate)
            try await session.waitForVoice()
            try validate()
            session.finishStep(steps.map(\.say).joined(separator:"\n"),question:request)
            return
        }
        guard let evidence else { throw TutorError() }
        try await scanning?.value
        if resume == nil { steps = try await indexer.align(steps) }
        if let i = reading.sheet, board.pages?.sheets.indices.contains(i+1) == true,
           reading.area.height <= NotePages.size.height, await indexer.continues() {
            session.continuationQuestion = words
            session.continuationBase = base.key
            session.continuationRevision = revision
        }
        try frozen()
        session.streaming = nil
        session.observation = nil
        guard !steps.isEmpty else { return }
        if resume == nil {
            steps = LiveAlignment.groupNotes(steps,separateParts:true)
            for i in steps.indices where mode != .hint {
                if avoidMemo { steps[i].memo = false }
                if steps[i].text.isEmpty && steps[i].equation.isEmpty && steps[i].mark.isEmpty && !steps[i].say.isEmpty &&
                    (summary || prompt.contains("写下") || prompt.contains("讲一下")) { steps[i].text = steps[i].say }
            }
            session.checkpoints = Array(session.checkpoints.suffix(2))
            session.checkpoints.append(.init(source:lessonID,area:reading.area,question:request,revision:revision,remaining:steps))
        }
        let targets = steps.map { TutorWritingAnswer(id:"Live",target:[]).rect($0.target,in:leaf.area) }
        var accents = resume?.accents ?? 0
        var expected = board.contentRevision
        let position = session.checkpoints.count-1
        let origin = liveDraftPage
        func verifyPage() throws {
            try validate()
            guard board.acceptsTutorWriting, !board.canvas.isZooming,
                  board.contentRevision == expected, liveDraftPage == origin,
                  reading.area.intersects(board.visible) else { throw CancellationError() }
        }
        let player = TutorWritingPlayback()
        let notebook = TutorNotebookStyle.load((account.inAccountWorkspace ? account.subject : "") + ":" + book.id.uuidString)
        session.playback = player
        defer { player.clear() }
        for var step in steps {
            if let math = LiveCalculation.check(step.text), !math.matches {
                step.memo = true
                step.say = String(localized:"计算结果待核对",table:"Assistant")
                step.mark = "none"
            }
            try await session.waitForVoice()
            try validate()
            try verifyPage()
            guard session.checkpoints.indices.contains(position) else { throw CancellationError() }
            let alreadyWritten = session.checkpoints[position].written
            let alreadySpoken = session.checkpoints[position].spoken
            let receiptStart = session.receipts.count
            var layout = TutorWritingLayout(leaf:leaf,paper:evidence,scene:board.scene,style:notebook)
            let target = TutorWritingAnswer(id:"Live",target:[]).rect(step.target,in:leaf.area)
            let limit = target.flatMap { anchor in
                targets.compactMap { $0 }.filter { $0.minY > anchor.maxY }.map(\.minY).min()
            }
            let marked = target.map { rect in
                session.receipts.contains { record in
                    !record.keys.isEmpty && record.location.intersects(rect.insetBy(dx:-3,dy:-3)) &&
                        record.intact(in:board.scene)
                }
            } ?? false
            let result = alreadyWritten ? (TutorWritingEdit(target:target ?? .zero),nil as LiveSession.Memo?)
                : layout.live(step,limit:limit,allowEmphasis:accents < 3 && !marked)
            if result.0.ink.contains(where:{ $0.renderBounds.intersects(result.0.target) }) { accents += 1 }
            var edit = result.0
            var memo = result.1
            if !avoidMemo, let next = memo, edit.ink.isEmpty, try appendLiveFollowup(next,topic:topic,session:session) {
                memo = nil
                session.checkpoints[position].written = true
                expected = board.contentRevision
                session.detail?.revision = expected
                for i in session.checkpoints.indices { session.checkpoints[i].revision = expected }
                if session.continuationQuestion != nil { session.continuationRevision = expected }
            }
            if step.memo && !avoidMemo, let memo, let block = layout.memoBlock(memo,near:edit.target) { edit.blocks.append(block) }
            if let target, board.visible.intersects(target) {
                player.point(at:target,on:board)
                BoardSignposts.work.emitEvent("Live pointer shown")
            }
            if !alreadySpoken { session.narrate(step.say) }
            let draftPage = origin
            if !edit.blocks.isEmpty || !edit.ink.isEmpty {
                let side: CGFloat = memo != nil && board.view.bounds.width > 760 ? 408 : 64
                let work = board.view.bounds.inset(by:UIEdgeInsets(top:40,left:40,bottom:166,right:side))
                if !session.spoken { session.phase = .writing }
                try await player.play(edit,on:board,work:work,rate:1) {
                    try verifyPage()
                }
                while session.paused { try await Task.sleep(for:.milliseconds(60)) }
                try validate()
                try route.check(account)
                try verifyPage()
                let item = try board.appendWriting(edit,question:UUID().uuidString,leaf:leaf)
                session.remember(item,in:board.scene)
                if let memo { session.stage(memo,on:draftPage) }
                session.checkpoints[position].written = true
                session.trackStep(from:receiptStart,memo:memo?.id,topic:topic,page:draftPage)
                if let memo, item.ids.contains(memo.id.uuidString) {
                    board.save()
                    if board.status == .saved, let i = session.memos.firstIndex(where:{ $0.id == memo.id }) {
                        session.memos[i].saved = true
                        try session.memos[i].draftPage?.remove(memo.id)
                        session.memos[i].draftPage = nil
                    }
                }
                player.clear()
                expected = board.contentRevision
                if session.detail?.plan.key == reading.key { session.detail?.revision = expected }
                for i in session.checkpoints.indices { session.checkpoints[i].revision = expected }
                if session.continuationQuestion != nil { session.continuationRevision = expected }
                if board.status == .failed { throw CocoaError(.fileWriteUnknown) }
            } else {
                if let memo {
                    session.stage(memo,on:draftPage)
                    session.checkpoints[position].written = true
                    session.trackStep(from:receiptStart,memo:memo.id,topic:topic,page:draftPage)
                }
                if !session.spoken {
                    try await Task.sleep(for:.milliseconds(min(3500,max(640,step.say.count*54))))
                }
            }
            try await session.waitForVoice()
            try validate()
            guard session.checkpoints.indices.contains(position) else { throw CancellationError() }
            if !alreadySpoken { session.finishStep(step.say,question:request) }
            session.checkpoints[position].spoken = false
            session.checkpoints[position].remaining.removeFirst()
            session.checkpoints[position].written = false
            session.checkpoints[position].accents = accents
            player.clear()
        }
        session.checkpoints.remove(at:position)
        if mode == .hint || steps.last?.role == "hint" { session.leaveForPractice() }
    }

    func liveWritePages(_ steps:[LiveStep],count:Int,session:LiveSession,
                        check:@escaping TutorWeb.DispatchCheck) async throws {
        try check()
        let start = board.pages.map { min($0.sheets.count,board.currentPage+1) } ?? 0
        let groups = try LivePages.compose(steps,count:count,startingAt:start)
        guard !groups.isEmpty else { throw TutorError() }
        let player = TutorWritingPlayback()
        session.playback = player
        defer { player.clear() }
        var revision = board.contentRevision
        func ready() throws {
            try check()
            guard board.acceptsTutorWriting, board.contentRevision == revision else { throw CancellationError() }
        }
        for (offset,group) in groups.enumerated() {
            try await session.waitForVoice()
            try ready()
            let index = start+offset
            let area: CGRect
            if board.pages != nil {
                try LivePages.insert(at:index,board:board,session:session)
                if let id = session.turn?.pinID { session.partialPins.insert(id) }
                revision = board.contentRevision
                guard let pages = board.pages else { throw CancellationError() }
                area = pages.frame(index)
                try await liveFocusPage(index,pages:pages)
            } else {
                let origin = LivePages.extensionOrigin(board.scene,view:board.visible)
                area = CGRect(origin:origin,size:NotePages.size)
                try await LivePan.move(board,to:CGPoint(x:area.midX,y:area.midY),
                    scale:min(board.canvas.zoomScale,board.view.bounds.width/(area.width+64)),clock:player)
            }
            let leaf = TutorWritingLeaf(source:nil,page:index,number:index+1,area:area)
            for var block in group {
                try await session.waitForVoice()
                try ready()
                if board.pages == nil {
                    block.frame = block.frame.offsetBy(dx:area.minX,dy:area.minY-CGFloat(index)*NotePages.pitch)
                }
                guard area.contains(block.frame) else { throw TutorError() }
                if block.kind == .text { session.narrate(block.text) }
                let edit = TutorWritingEdit(target:block.frame,blocks:[block])
                let work = board.view.bounds.inset(by:UIEdgeInsets(top:36,left:30,bottom:186,right:42))
                if !session.spoken { session.phase = .writing }
                try await player.play(edit,on:board,work:work,rate:1,validity:ready)
                while session.paused { try await Task.sleep(for:.milliseconds(60)) }
                try ready()
                let record = try board.appendWriting(edit,question:UUID().uuidString,leaf:leaf)
                session.receipts.append(record)
                if let id = session.turn?.pinID { session.partialPins.insert(id) }
                revision = board.contentRevision
                player.clear()
            }
        }
        if board.status == .failed && session.turn?.pinID == nil { throw CocoaError(.fileWriteUnknown) }
    }

    /// Public queries never carry a screenshot or a previous message.
    private func liveWeb(_ raw:String,route:TutorRoute,validate:@escaping TutorWeb.DispatchCheck) async throws -> String? {
        let forced = TutorWeb.forcedQuery(raw,button:false)
        guard forced != nil || TutorPublicTopic.canonical(raw) != nil else { return nil }
        let receiver = route.personal.map { TutorPermissions.relayWebReceiver($0.base) } ?? TutorPermissions.managedWebReceiver
        guard let permit = TutorPermissions.shared.confirmedWeb(scope:route.scope,receiver:receiver),
              let query = TutorPublicTopic.query(forced ?? raw,forced:forced != nil,originalAuthorized:permit.originalAuthorized) else {
            if forced != nil { throw TutorError("请在 AI 模型设置中开启并验证网页搜索。",table:"Assistant") }
            return nil
        }
        let checked: TutorWeb.DispatchCheck = {
            try validate()
            try route.check(account)
            guard TutorPermissions.shared.confirmedWeb(scope:route.scope,receiver:receiver) == permit else { throw CancellationError() }
            if let profile = route.personal {
                guard try TutorVault.read(route.scope) == profile, TutorRelayWeb.ready(profile) else { throw CancellationError() }
            }
        }
        try checked()
        if let profile = route.personal {
            let reply = try await TutorRelayWeb.answer(profile,question:query,forced:true,live:.preference,validate:checked)
            try checked()
            return reply.answer
        }
        let request = try TutorWeb.request(query:query,language:Tutor.language,authenticated:true)
        let result = try await TutorWeb.lookup(request,session:account.session,validate:checked)
        try checked()
        return try await TutorWeb.summarize(query:query,result:result,choice:.custom,account:account,live:.preference,validate:checked)
    }
}
