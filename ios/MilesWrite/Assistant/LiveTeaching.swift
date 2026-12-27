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
            let reply = try await OnDeviceTutor.askScoped(words,validate:check)
            try check()
            session.narrate(reply)
            return
        }
        let route = try TutorRoute(account:account)
        let epoch = TutorPermissions.shared.epoch(scope)
        let validate: TutorWeb.DispatchCheck = {
            try check()
            guard session.online, showLibrary == shelf, account.generation == generation,
                  TutorPermissions.shared.epoch(scope) == epoch else { throw CancellationError() }
        }
        if let answer = try await liveWeb(words,route:route,validate:validate) {
            try validate()
            session.narrate(answer)
            return
        }
        let summary = ["总结","整理成笔记","概括","summarize"].contains(where:prompt.contains)
        let source = !shelf && summary && !prompt.contains("这页") && !prompt.contains("当前页")
            ? board.blocks.first(where:{ $0.kind == .pdf && $0.frame.intersects(board.visible) }) : nil
        let leaves = try source.map { try TutorWritingLeaf.pdf($0,all:board.blocks) } ?? []
        let newPages = LiveIntent.requestedPages(words) ?? (summary && !leaves.isEmpty ? 3 : nil)
        let onMemo = prompt.contains("便签") || prompt.contains("便利贴") ||
            (newPages == nil && (prompt.contains("出一道") || prompt.contains("出题")))
        let policy = route.disclosureReceiver + "|" + route.providerID + "|" + library.canvasID
        let title = route.personal?.base.host ?? TutorRoute.managedRecipient
        let grant = policy + (shelf ? "|text" : "|view") +
            (leaves.isEmpty ? "" : "|pdf|" + leaves.map(\.id).joined(separator:","))
        if session.accessKey != grant {
            let content = shelf ? String(localized:"文字对话") :
                (leaves.isEmpty ? String(localized:"当前画面 · 对话 · 书写") : String(localized:"全部 \(leaves.count) 页 · 对话 · 书写"))
            session.permission = "\(title)  ·  \(content)"
            session.pendingKey = grant
            session.retry = LiveIntent.parse(words) == .page(-1,teach:true) || LiveIntent.parse(words) == .page(1,teach:true)
                ? String(localized:"讲解当前画面里的类似题") : words
            session.phase = .idle
            return
        }
        var evidence: TutorWritingPage?
        let viewport = board.visible
        let revision = board.contentRevision
        let leaf = TutorWritingLeaf(source:nil,page:board.currentPage,number:board.currentPage+1,area:viewport)
        let frozen: TutorWeb.DispatchCheck = {
            try validate()
            guard session.accessKey == grant, shelf || (board.acceptsTutorWriting && board.contentRevision == revision &&
                board.visible == viewport && TutorSources.permitsCanvasCapture(board.allBlocks,in:viewport)) else {
                throw TutorError("资料已改变，请重新提问")
            }
        }
        try frozen()
        session.transcript = ""
        session.caption = String(localized:"正在看这道题")
        if !shelf && leaves.isEmpty {
            guard let image = board.tutorSnapshot() else { throw TutorError() }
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
            let instruction = LiveStep.format + "\n" + plan +
                (leaves.isEmpty ? "" : " Summarize this slide \(index+1)/\(count) concisely, without repeating other slides.") +
                "\nStudent: " + words
            var body: TutorJSON = ["nativeTutor":2,"intent":"explain","canvasActions":false,
                "threadId":turn.id.uuidString.lowercased(),"protocol":"chatkit","question":instruction,
                "language":Tutor.language,"history":Array(session.previous.suffix(6)),
                "pages":page.map { [$0.image] } ?? [],"tutorMode":TutorIntent.Style.automatic.rawValue]
            if page != nil && route.personal != nil { body["liveLesson"] = true }
            if shelf {
                body["textOnly"] = true
                body["question"] = words
            }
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
        if shelf { session.narrate(spoken); return }
        try await session.waitForVoice()
        try frozen()
        if let newPages, board.pages != nil {
            let indices = try LivePages.insert(steps,count:newPages,board:board,session:session)
            let revision = board.contentRevision
            if let pages = board.pages {
                for (offset,index) in indices.enumerated() {
                    try validate()
                    guard revision == board.contentRevision else { throw CancellationError() }
                    try await liveFocusPage(index,pages:pages)
                    try validate()
                    let lines = steps.enumerated().filter {
                        ($0.element.page ?? (1 + $0.offset*newPages/steps.count)) == offset+1
                    }.map { $0.element.say }
                    session.narrate(lines.isEmpty ? String(localized:"第 \(index+1) 页") : lines.joined(separator:" "))
                    try await session.waitForVoice()
                    if !session.spoken { try await Task.sleep(for:.milliseconds(450)) }
                }
            }
            return
        }
        guard let evidence else { throw TutorError() }
        var expected = board.contentRevision
        let player = TutorWritingPlayback()
        session.playback = player
        defer { player.clear() }
        for var step in steps {
            try await session.waitForVoice()
            try validate()
            guard board.acceptsTutorWriting, board.contentRevision == expected else { throw CancellationError() }
            if onMemo || newPages != nil { step.memo = true }
            if step.text.isEmpty && step.equation.isEmpty && step.mark.isEmpty && !step.say.isEmpty &&
                (summary || prompt.contains("写下") || prompt.contains("讲一下")) { step.text = step.say }
            var layout = TutorWritingLayout(leaf:leaf,paper:evidence,scene:board.scene,style:TutorNotebookStyle())
            let (edit,memo) = layout.live(step)
            session.narrate(step.say)
            if let memo { session.memos.append(memo); session.memoOpen = true }
            if !edit.blocks.isEmpty || !edit.ink.isEmpty {
                let work = board.view.bounds.inset(by:UIEdgeInsets(top:40,left:40,bottom:166,right:64))
                try await player.play(edit,on:board,work:work,rate:1) {
                    try validate()
                    guard board.contentRevision == expected && board.acceptsTutorWriting else { throw CancellationError() }
                }
                while session.paused { try await Task.sleep(for:.milliseconds(60)) }
                try validate()
                try route.check(account)
                guard board.contentRevision == expected else { throw CancellationError() }
                let item = try board.appendWriting(edit,question:UUID().uuidString,leaf:leaf)
                session.receipts.append(item)
                player.clear()
                expected = board.contentRevision
                board.save()
                if board.status == .failed { throw CocoaError(.fileWriteUnknown) }
            } else if !session.spoken {
                try await Task.sleep(for:.milliseconds(min(3500,max(640,step.say.count*54))))
            }
        }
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
            let reply = try await TutorRelayWeb.answer(profile,question:query,forced:true,validate:checked)
            try checked()
            return reply.answer
        }
        let request = try TutorWeb.request(query:query,language:Tutor.language,authenticated:true)
        let result = try await TutorWeb.lookup(request,session:account.session,validate:checked)
        try checked()
        return try await TutorWeb.summarize(query:query,result:result,choice:.custom,account:account,validate:checked)
    }
}
