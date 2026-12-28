import SwiftUI
import PencilKit

extension WritingDesk {
    @MainActor func liveLesson(_ turn:LiveSession.Turn,_ session:LiveSession,
                               check:@escaping TutorWeb.DispatchCheck) async throws {
        try check()
        let words = turn.text
        let prompt = LiveIntent.compact(words)
        let shelf = showLibrary
        let generation = account.generation
        let scope = TutorVault.scope(subject:account.subject,personal:account.inAccountWorkspace)
        if !session.online || TutorModelChoice.read(scope) == .apple {
            session.readingLabel = String(localized:"本机模式 · 只读问题文字",table:"Assistant")
            session.previous = []
            session.accessKey = nil
            let reply = try await OnDeviceTutor.askScoped(words,live:.preference,validate:check)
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
        if let answer = try await liveWeb(words,route:route,validate:validate) {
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
        let onMemo = prompt.contains("便签") || prompt.contains("便利贴") ||
            (newPages == nil && (prompt.contains("出一道") || prompt.contains("留一道") || prompt.contains("出题")))
        let reading = LiveReading.plan(view:board.visible,pages:board.pages,current:board.currentPage,
                                       blocks:board.blocks,selected:board.selected,
                                       screenOnly:shelf || !leaves.isEmpty || session.screenOnly)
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
        let grant = session.prepareReading(source: policy + "|" + scopeID,
                                           revision: expanded ? board.contentRevision : nil)
        if session.accessKey != grant {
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
            session.permission = "\(title)  ·  \(name)\(content)"
            session.readingLabel = nil
            session.pendingKey = grant
            session.retry = LiveIntent.parse(words) == .page(-1,teach:true) || LiveIntent.parse(words) == .page(1,teach:true)
                ? String(localized:"讲解当前画面里的类似题",table:"Assistant") : words
            session.phase = .idle
            return
        }
        var evidence: TutorWritingPage?
        var referenceImage: CGImage?
        let viewport = board.visible
        let revision = board.contentRevision
        let leaf = TutorWritingLeaf(source:nil,page:board.currentPage,number:board.currentPage+1,area:reading.area)
        session.readingLabel = shelf ? nil : (source.map { TutorSources.displayName($0) } ?? reading.label)
        let frozen: TutorWeb.DispatchCheck = {
            try validate()
            guard session.accessKey == grant, shelf || (board.acceptsTutorWriting && board.contentRevision == revision &&
                board.visible == viewport && TutorSources.permitsCanvasCapture(board.allBlocks,in:reading.area)) else {
                throw TutorError("资料已改变，请重新提问",table:"Assistant")
            }
        }
        try frozen()
        session.transcript = ""
        session.caption = shelf ? "" : String(localized:"正在看这道题",table:"Assistant")
        if !shelf && leaves.isEmpty {
            let image = try reading.image(on:board)
            referenceImage = image.cgImage
            evidence = try await TutorWritingPage.prepare(leaf,screenshot:image,recognize:false)
        }
        try frozen()
        var steps = [LiveStep]()
        let count = max(1,leaves.count)
        let plan = newPages.map { "Organize the result into \($0) new pages. Cover different concepts on each page." } ?? ""
        for index in 0..<count {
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
            let instruction = LiveStep.format + "\n" + LiveNarration.preference.direction + "\n" + plan +
                (leaves.isEmpty ? "" : summary ? " Summarize this slide \(index+1)/\(count) concisely, without repeating other slides."
                    : " Answer from original page \(leaves[index].number). Do not invent missing information.") +
                "\nStudent: " + words
            var body: TutorJSON = ["nativeTutor":2,"intent":"explain","canvasActions":false,
                "threadId":turn.id.uuidString.lowercased(),"protocol":"chatkit","question":instruction,
                "language":LiveNarration.preference.promptLanguage ?? Tutor.language,"history":Array(session.previous.suffix(6)),
                "pages":page.map { [$0.image] } ?? [],"tutorMode":TutorIntent.Style.automatic.rawValue]
            if page != nil && route.personal != nil { body["liveLesson"] = true }
            if shelf {
                body["textOnly"] = true
                body["question"] = LiveNarration.preference.direction + "\nStudent: " + words
            }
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
                guard session.turn?.id == turn.id, !session.paused else { return }
                if shelf { session.caption = String(progress.suffix(250)) }
                else if let start = progress.range(of:#""say"\s*:\s*""#,options:.regularExpression) {
                    session.caption = String(progress[start.upperBound...].prefix(while:{ $0 != "\"" }).prefix(130))
                }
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
        let spoken = steps.map(\.say).joined(separator:"\n")
        session.previous = Array((session.previous + [["role":"user","content":words],
            ["role":"assistant","content":spoken.tutorLimit(6000)]]).suffix(6))
        if shelf || (!leaves.isEmpty && newPages == nil) { session.narrate(spoken); return }
        try await session.waitForVoice()
        try frozen()
        if let newPages {
            try await liveWritePages(steps,count:newPages,session:session,check:validate)
            return
        }
        guard let evidence else { throw TutorError() }
        if let referenceImage { steps = try await LiveAlignment.read(referenceImage,steps:steps) }
        else { steps = steps.map { LiveAlignment.align($0,with:[]) } }
        try frozen()
        steps = LiveAlignment.groupNotes(steps)
        let targets = steps.map { TutorWritingAnswer(id:"Live",target:[]).rect($0.target,in:leaf.area) }
        var accents = 0
        var expected = board.contentRevision
        let player = TutorWritingPlayback()
        session.playback = player
        defer { player.clear() }
        for var step in steps {
            try await session.waitForVoice()
            try validate()
            guard board.acceptsTutorWriting, board.contentRevision == expected else { throw CancellationError() }
            if onMemo { step.memo = true }
            if step.text.isEmpty && step.equation.isEmpty && step.mark.isEmpty && !step.say.isEmpty &&
                (summary || prompt.contains("写下") || prompt.contains("讲一下")) { step.text = step.say }
            var layout = TutorWritingLayout(leaf:leaf,paper:evidence,scene:board.scene,style:TutorNotebookStyle())
            let target = TutorWritingAnswer(id:"Live",target:[]).rect(step.target,in:leaf.area)
            let limit = target.flatMap { anchor in
                targets.compactMap { $0 }.filter { $0.minY > anchor.maxY }.map(\.minY).min()
            }
            let result = layout.live(step,limit:limit,allowEmphasis:accents < 3)
            if !result.0.ink.isEmpty { accents += 1 }
            var edit = result.0
            let memo = result.1
            if let memo, let block = layout.memoBlock(memo,near:edit.target) { edit.blocks.append(block) }
            session.narrate(step.say)
            if let memo { session.memos.append(memo); session.memoOpen = true }
            if !edit.blocks.isEmpty || !edit.ink.isEmpty {
                let side: CGFloat = memo != nil && board.view.bounds.width > 760 ? 408 : 64
                let work = board.view.bounds.inset(by:UIEdgeInsets(top:40,left:40,bottom:166,right:side))
                if !session.spoken { session.phase = .writing }
                try await player.play(edit,on:board,work:work,rate:1) {
                    try validate()
                    guard board.contentRevision == expected && board.acceptsTutorWriting else { throw CancellationError() }
                }
                while session.paused { try await Task.sleep(for:.milliseconds(60)) }
                try validate()
                try route.check(account)
                guard board.contentRevision == expected else { throw CancellationError() }
                let item = try board.appendWriting(edit,question:UUID().uuidString,leaf:leaf)
                session.remember(item,in:board.scene)
                if let memo, item.ids.contains(memo.id.uuidString) {
                    board.save()
                    if board.status == .saved, let i = session.memos.firstIndex(where:{ $0.id == memo.id }) {
                        session.memos[i].saved = true
                    }
                }
                player.clear()
                expected = board.contentRevision
                if board.status == .failed { throw CocoaError(.fileWriteUnknown) }
            } else if !session.spoken {
                try await Task.sleep(for:.milliseconds(min(3500,max(640,step.say.count*54))))
            }
        }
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
                revision = board.contentRevision
                player.clear()
            }
        }
        if board.status == .failed { throw CocoaError(.fileWriteUnknown) }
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
