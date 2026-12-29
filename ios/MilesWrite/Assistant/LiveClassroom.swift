import UIKit
import Foundation

enum LiveTeachingMode {
    case normal, hint, check, solution
    init(_ text:String) {
        let key = LiveIntent.compact(text)
        if ["提示","唔好畀答案","唔好俾答案","不要答案","不要给答案","不要直接","先别","不要告诉","hint","donttellme","noanswer"].contains(where:key.contains) { self = .hint }
        else if ["检查","檢查","幫我睇呢步","checkmy","checkthis"].contains(where:key.contains) { self = .check }
        else if ["完整解答","完整讲解","直接给","完整講","fullsolution","showtheanswer"].contains(where:key.contains) { self = .solution }
        else { self = .normal }
    }
    var direction:String {
        switch self {
        case .normal: return "Teach one concept at a time. Begin with an observation, not a conclusion."
        case .hint: return "Give ONE short guiding question only. No final answer, computation, choices or worked solution. Use only say, quote, target, role hint."
        case .check: return "Check only the student's latest visible work. Identify the first verified mistake, or confirm this step. If unclear ask for clarification. Do not solve ahead."
        case .solution: return "Give the complete worked solution without waiting for a reply."
        }
    }

    func prepare(_ steps:[LiveStep],language:LiveNarration) -> [LiveStep] {
        guard self == .hint else { return steps }
        var hint = steps.first ?? LiveStep(say:"")
        let question = hint.say.tutorTrim
        let forbidden = ["答案","等于","等於","answer is","correct option","=","→"]
        if hint.role != "hint" || question.count > 160 || question.contains(where:\.isNumber) ||
            !["?","？"].contains(where:question.hasSuffix) || forbidden.contains(where:question.lowercased().contains) {
            switch language.resolved(question) {
            case .yue: hint.say = "你睇吓題目，邊兩個條件可以一齊用？"
            case .en: hint.say = "Which two clues could you use together here?"
            default: hint.say = "先看看题目，哪两个条件可以放在一起用？"
            }
        }
        return [LiveStep(say:hint.say,mark:"none",target:hint.target,quote:hint.quote,role:"hint")]
    }
}

extension LiveStep {
    /// Scan the wire prefix only up to the first *closed* JSON object. Escapes,
    /// nested arrays, chunk boundaries and braces inside strings are significant.
    static func opening(_ progress:String) -> LiveStep? {
        let json = progress.drop(while:\.isWhitespace)
        guard json.first == "[" else { return nil }
        let object = json.dropFirst().drop(while:\.isWhitespace)
        guard object.first == "{" else { return nil }
        var quoted = false, escaped = false, depth = 0
        for i in object.prefix(4096).indices {
            let c = object[i]
            if escaped { escaped = false; continue }
            if quoted && c == "\\" { escaped = true; continue }
            if c == "\"" { quoted.toggle(); continue }
            if quoted { continue }
            if c == "{" { depth += 1 }
            if c == "}" {
                depth -= 1
                if depth == 0 {
                    let raw = String(object[...i])
                    guard let row = try? JSONSerialization.jsonObject(with:Data(raw.utf8)) as? TutorJSON,
                          Set(row.keys) == Set(["say","role"]),
                          row["role"] as? String == "observe", let say = row["say"] as? String,
                          !say.tutorTrim.isEmpty, say.count <= 150, !say.contains(where:\.isNumber),
                          !["=","answer","答案","所以","therefore","結果","结果"].contains(where:say.lowercased().contains),
                          let first = try? decode("["+raw+"]").first else { return nil }
                    return first
                }
            }
        }
        return nil
    }
}

extension LiveSession {
    struct Detail {
        let base:String
        let question:LiveStudyCommand.Question
        let plan:LiveReading
        var revision:Int
    }

    struct Checkpoint {
        let source:String
        let area:CGRect
        let question:String
        var revision:Int
        var remaining:[LiveStep]
        var written = false
        var spoken = false
        var accents = 0
        // Only a complete, validated response can supply locally resumable steps.
        var needsResponse = false
        var deliveredObservation: String?
    }

    func resumePlan(continuing:Bool,source:String,area:CGRect,revision:Int) throws -> Checkpoint? {
        guard continuing, let prior = checkpoints.last else { return nil }
        guard prior.source == source, prior.area == area, prior.revision == revision else {
            checkpoints = []
            throw TutorError("资料已改变，请重新提问",table:"Assistant")
        }
        return prior
    }

    func finishStep(_ value:String,question:String) {
        guard !value.isEmpty else { return }
        if previous.count >= 2 && previous[previous.count-2]["content"] == question &&
            previous.last?["role"] == "assistant" {
            let text = (previous.last?["content"] ?? "") + "\n" + value
            previous[previous.count-1]["content"] = text.tutorLimit(6000)
        } else {
            previous = Array((previous + [["role":"user","content":question],
                                         ["role":"assistant","content":value.tutorLimit(6000)]]).suffix(6))
        }
    }

    func leaveForPractice() {
        interrupt()
        practice = true
        caption = String(localized:"轮到你试算，写好后点「检查这一步」",table:"Assistant")
    }

    func trackStep(from start:Int,memo:UUID? = nil,topic:String,page:LiveDraftPage) {
        let records = receipts.dropFirst(start).map(\.id)
        guard !records.isEmpty || memo != nil else { return }
        batches.append(.init(page:page,topic:topic,records:records,memo:memo))
    }

    struct Batch {
        let page:LiveDraftPage
        let topic:String
        let records:[String]
        let memo:UUID?
        var prior:Memo?
    }
}

extension WritingDesk {
    func retractStep(_ session:LiveSession,topic:Bool,inkOnly:Bool = false) throws {
        guard board.acceptsTutorWriting, !showLibrary, session.scope == tutorCanvasScope else { throw TutorError() }
        let inkIDs = Set(session.receipts.filter { !$0.keys.isEmpty }.map(\.id))
        guard let index = session.batches.lastIndex(where:{ !inkOnly || !$0.records.allSatisfy { !inkIDs.contains($0) } })
        else { throw TutorError("没有可撤回的步骤",table:"Assistant") }
        let group = session.batches[index]
        guard group.page == liveDraftPage else { throw TutorError("请回到原题所在页",table:"Assistant") }
        if topic, let detail = session.detail {
            guard group.topic == detail.base + "|" + detail.question.label,
                  board.visible.intersects(detail.plan.area) else { throw TutorError("请回到原题所在页",table:"Assistant") }
        }
        if !topic, !inkOnly, let old = group.prior, let id = group.records.first,
           let i = session.receipts.firstIndex(where:{ $0.id == id }) {
            guard session.receipts[i].intact(in:board.scene),
                  let block = board.blocks.first(where:{ $0.id == old.id.uuidString }) else {
                throw TutorError("已保留手动修改过的内容",table:"Assistant")
            }
            try replaceLiveMemo(old,block:block,index:i,session:session)
            session.batches.remove(at:index)
            session.checkpoints = []
            session.caption = String(localized:"已撤回所选步骤",table:"Assistant")
            return
        }
        let chosen = topic ? session.batches.filter { $0.page == group.page && $0.topic == group.topic } : [group]
        let ids = Set(chosen.flatMap(\.records)).filter { !inkOnly || inkIDs.contains($0) }
        let memoIDs = inkOnly ? Set<UUID>() : Set(chosen.compactMap(\.memo))
        let before = board.scene
        let (next,removed) = try session.removingWriting(from:before,only:ids)
        if removed > 0 {
            board.installPages(next,replacing:before)
            board.save()
            guard board.status == .saved else { throw CocoaError(.fileWriteUnknown) }
        }
        for memo in session.memos where memoIDs.contains(memo.id) { try session.discard(memo) }
        session.receipts.removeAll { ids.contains($0.id) }
        session.paperInk = session.paperInk.filter { !ids.contains($0.key) }
        session.batches = session.batches.compactMap { item in
            let records = item.records.filter { !ids.contains($0) }
            let memo = item.memo.flatMap { memoIDs.contains($0) ? nil : $0 }
            return records.isEmpty && memo == nil ? nil : .init(page:item.page,topic:item.topic,records:records,memo:memo,prior:item.prior)
        }
        session.checkpoints = []
        session.caption = removed < ids.count ? String(localized:"已保留手动修改过的内容",table:"Assistant")
                                             : String(localized:"已撤回所选步骤",table:"Assistant")
    }
}

extension WritingDesk {
    /// Append to a known, untouched memo for the same numbered question. Keep
    /// separate cards for distinct graphs and tables, and for all student edits.
    func appendLiveFollowup(_ incoming:LiveSession.Memo,topic:String,session:LiveSession) throws -> Bool {
        guard session.detail != nil, let batch = session.batches.last(where:{ $0.topic == topic && $0.memo != nil }),
              let old = session.memos.first(where:{ $0.id == batch.memo }), old.saved,
              old.originalPage == liveDraftPage, old.text != incoming.text,
              old.table == nil || incoming.table == nil, old.equation.isEmpty || incoming.equation.isEmpty,
              let index = session.receipts.firstIndex(where:{ $0.ids == [old.id.uuidString] && $0.keys.isEmpty }),
              session.receipts[index].intact(in:board.scene),
              let block = board.blocks.first(where:{ $0.id == old.id.uuidString && $0.liveMemo != nil })
        else { return false }
        let text = old.text + "\n\n" + incoming.text
        let next = LiveSession.Memo(id:old.id,text:text,plot:incoming.plot ?? old.plot,
            equation:old.equation.isEmpty ? incoming.equation : old.equation,table:incoming.table ?? old.table,
            saved:true,originalPage:old.originalPage)
        guard next.portable.utf16.count <= 16000 else { return false }
        try replaceLiveMemo(next,block:block,index:index,session:session)
        session.batches.append(.init(page:liveDraftPage,topic:topic,records:[session.receipts[index].id],memo:old.id,prior:old))
        return true
    }

    private func replaceLiveMemo(_ memo:LiveSession.Memo,block:BoardBlock,index:Int,session:LiveSession) throws {
        guard board.acceptsTutorWriting, let item = session.memos.firstIndex(where:{ $0.id == memo.id }) else {
            throw CancellationError()
        }
        var update = block
        update.text = memo.portable
        update.liveMemo?.table = memo.table
        update.liveMemo?.equation = memo.equation.isEmpty ? nil : memo.equation
        guard update.valid else { throw TutorError() }
        let old = session.receipts[index]
        let next = try TutorWritingReceipt(question:old.question,page:old.page,location:old.location,blocks:[update],strokes:[])
        board.apply(update,centerNew:false)
        guard next.intact(in:board.scene) else { throw TutorError() }
        session.receipts[index] = next
        session.memos[item] = memo
        session.selectedMemo = memo.id
        session.memoOpen = true
        board.save()
        guard board.status == .saved else {
            session.memos[item].saved = false
            if let page = memo.originalPage {
                try page.save(memo.entry)
                session.memos[item].draftPage = page
            }
            throw CocoaError(.fileWriteUnknown)
        }
    }
}

extension LiveSession.Memo {
    var portable:String {
        let fields = [text,equation] + (table ?? []).map { $0.joined(separator:" · ") }
        return fields.filter { !$0.isEmpty }.joined(separator:"\n")
    }
}
