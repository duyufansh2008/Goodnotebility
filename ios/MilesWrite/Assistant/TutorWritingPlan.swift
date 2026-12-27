import PDFKit
import PencilKit
import UIKit

/// Only an explicit user instruction or its validated retry can open this sheet. Citations can
/// disambiguate a source, never set the permission to use it.
struct TutorWritingIntent {
    enum Placement { case automatic, belowQuestion, belowNumber, belowWithRightNote }
    struct Ink: Equatable {
        var pencil = false
        var circle = false
        var highlight = false
    }
    let ink: Ink
    let placement: Placement
    let whole: Bool
    let currentPageOnly: Bool
    let checkCoverage: Bool
    let followUp: Bool
    let brief: Bool
    let hints: Bool

    init?(_ question: String, manual: Bool = false) {
        guard !question.tutorTrim.isEmpty else { return nil }
        let q = question.lowercased().folding(options: .widthInsensitive, locale: nil)
            .replacingOccurrences(of: "寫", with: "写").replacingOccurrences(of: "試", with: "试")
            .replacingOccurrences(of: "紙", with: "纸").replacingOccurrences(of: "畫", with: "画")
            .replacingOccurrences(of: "註", with: "注").replacingOccurrences(of: "題", with: "题")
            .replacingOccurrences(of: "標", with: "标").replacingOccurrences(of: "頁", with: "页")
            .replacingOccurrences(of: "這", with: "这").replacingOccurrences(of: "號", with: "号")
            .replacingOccurrences(of: "處", with: "处").replacingOccurrences(of: "個", with: "个")
            .replacingOccurrences(of: "後", with: "后").replacingOccurrences(of: "選項", with: "选项")
            .replacingOccurrences(of: "’", with: "'")
        let s = q.filter { !$0.isWhitespace }
        func any(_ list: [String]) -> Bool { list.contains { s.contains($0) } }
        func matches(_ pattern: String) -> Bool { q.range(of: pattern, options: .regularExpression) != nil }
        guard !any(["不要写","不写","不画","不填","不圈","别写","別写","不要画","不要动","不要動","不用写","不必写","先不",
                    "只解释","只解釋","只讲","只講","仅回答","只在聊天","不要批注","别批注"]),
              s.range(of: #"(?:不(?:要|用|必|准|需|想|需要)|別|别|禁止|無需|无需|勿|避免)[^，。！？,!?]*(写|批注|标|圈|画|填|改动|贴|貼|添加|放在)"#, options: .regularExpression) == nil,
              !matches(#"\b(do not|don't|never|only explain|just explain|without)\b"#)
        else { return nil }
        // The document, instruction and destination can be in different
        // clauses of dictated text. Require both an action and a location.
        func containsPattern(_ pattern: String) -> Bool {
            s.range(of: pattern, options: .regularExpression) != nil
        }
        let below = #"(?:后|后面|之后)?(?:正|左|右)?(?:下角|下方|下面|底下|下边|下邊|正下|下侧|下側|下的空白|下(?=写|填|标))"#
        let anchor = #"(?:题(?:目|号|干)?|小问|小問|选项|選項|答案栏|答案欄|横线|橫線)(?:的)?"#
        let underNumber = containsPattern(#"题号(?:的)?"# + below) ||
            matches(#"\b(?:below|under|beneath)\b.{0,24}\bquestion numbers?\b"#)
        let underQuestion = containsPattern(anchor + below) ||
            matches(#"\b(?:below|under|beneath)\b.{0,24}\b(?:questions?|problems?|exercises?)\b"#)
        let beside = containsPattern(anchor + #"(?:旁|边上|邊上|[左右](?:侧|側|边|邊)|后面|后方|留白|空白)"#)
        let blank = any(["空白处","空白位置","留白处","空白区域","空白區域","答题区","答题區","答题栏","答题欄","横线上","橫線上"])
        let action = containsPattern(#"(?:写|填(?!空题)|标(?!题)|圈|画(?!板|布|面)|批注|注释|注釋|放在|放到|贴|貼|添加|加上|注明)(?!着|著|的|了什么|了什麼)"#) ||
            matches(#"\b(?:write|fill|annotate|put|mark|add|print|draw)\b"#)
        let reportsExistingWork = containsPattern(#"(?:(?<![帮幫给給替为為请請])我(?:写|填|标|画)在[^，。！？,!?]{0,24}(?:对吗|正确吗|合理吗|的答案|的解析)|已写在|已经写|写好了|填好了|写的是|写的什么|写的什麼|写在[^，。！？,!?]{0,24}(?:对吗|合理吗|正确吗)|写了什么|写着什么|写得对吗|写对了吗)"#)
        // Speech recognition can insert words between the question, the
        // writing verb and the destination. Don't require a fixed word order.
        let exam = any(["题","选项","卷","pdf","试纸","答题卡"])
        let position = containsPattern(#"(?:[左右正]?(?:下方|下边|下角|下面)|右侧|左侧|题后|原处|对应位置|留白)"#)
        let directive = containsPattern(#"(?:写|填|标|放|圈|画|批注)(?:在|到|至|于|入|上|进|帶|带)|(?:把|将|將)[^，。！？,!?]*(?:答案|选项|解析|解答)[^，。！？,!?]*(?:写|填|放|标|圈)"#)
        // A question about operating the pen is not an instruction. But
        // "explain how to decide" can be the content of a separate note.
        let how = #"(?:怎么|怎麼|如何|\bhow\s+(?:to|do i|can i)\b)"#
        if matches(how) {
            let clauses = q.components(separatedBy:CharacterSet(charactersIn:"，,。.!！?？;；\n"))
            let instruction = clauses.contains { clause in
                let prefix = clause.range(of:how,options:.regularExpression).map { String(clause[..<$0.lowerBound]) } ?? clause
                return prefix.range(of:#"(?:写|填|标|圈|画|批注|放)(?:在|上|到|入|回|出|下|进)|(?:帮我|幫我|请|請|直接|给我|給我).*(?:写|填|圈|批注)|\b(?:write|annotate|mark|fill|draw|circle)\b"#,options:.regularExpression) != nil
            }
            guard instruction, !matches(how + #"\s*(?:操作|使用|设置|設置|用.{0,6}笔|用.{0,6}筆|写在|写到|画在|批注|把.{0,30}(?:写|填|圈|画)|write\b|draw\b|annotate\b)"#) else { return nil }
        }
        let pencil = any(["铅笔","鉛筆","pencil"])
        let highlight = any(["荧光","螢光","萤光","高亮","highlight"])
        let circle = any(["圈划","圈画","圈出","圈起","圈上","画圈","圈选","圈選","circle"])
        ink = Ink(pencil:pencil,circle:circle,highlight:highlight)
        let positioned = exam && directive && position
        let located = action && (underNumber || underQuestion || beside || blank || positioned)
        let rightNote = any(["右下","lowerright","bottomright"]) &&
            any(["解析","分析","解释","解釋","思路","理由","说明","說明","简析","簡析","explanation","reason"])
        let paperAnswers = exam && any(["答案","选项","解答","answers"]) &&
            (directive || (pencil && action) || (action && any(["逐题","每题","整卷","每道题","整份","整张"])))
        if underNumber { placement = .belowNumber }
        else if rightNote && (underQuestion || positioned) { placement = .belowWithRightNote }
        else if underQuestion || (positioned && containsPattern(below)) { placement = .belowQuestion }
        else if paperAnswers && pencil { placement = .belowNumber }
        else { placement = .automatic }

        let shortcut = any(["写到原题旁","writebesidethequestions"])
        let explicit = matches(#"(写|填|标|標|抄|放|贴|貼|批注|画|圈).{0,12}(卷|纸|原题|题旁|画板|画布|笔记上|筆記上|讲义|講義|pdf|頁上|页上)|(?:卷子?|试题|原题|纸面|画布|画板|笔记|筆記|pdf|讲义|講義).{0,15}(写上|写出|填上|标上|標上|圈出|圈上|批注|做笔记|做筆記|画出|写答案|做批注)|\b(write|annotate|mark|fill|draw|put|circle)\b.{0,40}\b(paper|worksheet|pdf|canvas|exam|page|sheet)\b"#)
        let notes = matches(#"(这页|讲义|講義|画板|画布|页边|页邊).{0,10}(整理成笔记|整理成筆記|做笔记|做筆記|写一行|写下|写出|画个|画图|画圖|画表格|画立体图)"#)
        // "上去" points to the paper even if the filename was mentioned in a
        // different turn. Never infer an instruction from a model response.
        let direction = #"(?:画|写|填|圈|标|批注|注释|注釋)(?:上去|进去|進去|上来|上來|到上面|在上面|到题旁|在旁边|在旁邊)"#
        let answers = #"(?:答案|选项|選項).{0,8}(?:圈出来|圈出來|圈起来|圈起來|标出来|标出來|填写到|填寫到)|(?:画|填|圈|标|写)上(?:全部|所有|正确|正確)?答案"#
        let onPaper = s.range(of: direction, options: .regularExpression) != nil ||
            s.range(of: answers, options: .regularExpression) != nil ||
            matches(#"\b(?:put|write|draw|mark|circle|fill in)\b.{0,32}\b(?:answers?|solutions?)\b.{0,12}\b(?:on it|on there|in place)\b"#)
        guard !any(["写在聊天","写到聊天","写在对话","发在聊天","发到聊天","只发文字","inchatonly"]) else { return nil }
        guard manual || !reportsExistingWork else { return nil }
        guard manual || located || paperAnswers || onPaper || notes || shortcut || explicit || any(["写上去","现场书写","現場書写","直接写上去","写到上面","逐题批注","圈出答案","写在旁边","写到原题旁","现场板书","livewriting"]) else { return nil }
        let refersBack = any(["刚才","剛才","上次","上一轮","上一輪","这些","這些","它们","它們","those","previous"])
        let shortRequest = !located && !manual && s.count <= 14 && !any(["全部","所有","整卷","解析","分析","解答","批改","整份","第","只给","只給","只写","提示"]) &&
            any(["画上去","圈上去","填上去","标上去","卷子上","卷上","写在","写到","写回","写上","写入","原题旁","putit","writethem","writeit"])
        followUp = shortcut || refersBack || shortRequest
        currentPageOnly = any(["这页","这一页","本页","当前页","當前页","thispage","currentpage"])
        let everyQuestion = any(["整个pdf","整本","全套","全篇","每小题","整张","整張","整份","整卷","整套","全卷","全部","所有","每题","每个题","每道题","每一","逐题","各题","全份","entire","whole","every","eachquestion","eachproblem","allpages","allanswers","alltheanswers"])
        whole = !currentPageOnly && everyQuestion
        checkCoverage = everyQuestion || followUp
        brief = any(["只圈","只写答案","只填","仅答案","只要答案","只标答案","answeronly","answersonly","circleonly"])
        hints = any(["只给提示","只給提示","仅提示","只提示","不给答案","不要答案","别给答案","別給答案","不要给答案","不要給答案","hints only","hintsonly","noanswers"]) ||
            TutorIntent(question, continuing: false).style == .hint
    }

    // An explicit button is available even if the wording is unfamiliar.
    // Empty composer text can only refer to the visible failed ordinary turn.
    static func manualInput(draft: TutorInput, retry: TutorInput?, policy: TutorSendPlan) -> TutorInput? {
        guard case .ordinary = policy.mode, policy.fields.contains(.picture), !policy.pinned,
              policy.selection == nil, draft.pages.isEmpty else { return nil }
        switch policy.identity.target {
        case .managed, .relay: break
        default: return nil
        }
        let input: TutorInput
        if draft.isEmpty {
            guard let retry, let frozen = retry.frozenPlan, frozen.identity == policy.identity,
                  frozen.fields.contains(.picture), frozen.selection == nil, !frozen.pinned else { return nil }
            input = retry
        } else { input = draft }
        guard !input.text.tutorTrim.isEmpty, input.pdfQuestion == nil, input.publicLookup == nil,
              input.pages.isEmpty else { return nil }
        return input
    }

    // Selecting another page invalidates an interrupted chat. Only the
    // explicit writing action can carry its text into a fresh consent.
    static func reviewText(_ input: TutorInput, retry: TutorInput?, policy: TutorSendPlan,
                           source: TutorInput.FirstQuestionSource?) -> TutorInput? {
        guard let retry, input == retry, input.id == retry.id, let frozen = retry.frozenPlan,
              case .ordinary = frozen.mode, frozen.identity == policy.identity, frozen.fields == policy.fields,
              retry.forbidsWebSearch, retry.name.isEmpty, !retry.permitsRetry(policy, source: source),
              manualInput(draft: TutorInput(text:""), retry:retry, policy:policy) != nil,
              Self(retry.text, manual:true)?.followUp == false else { return nil }
        if let prior = retry.firstQuestionSource {
            guard prior.canvas == source?.canvas, prior.revision == source?.revision else { return nil }
        }
        return TutorInput(text:retry.text).withoutWebSearch()
    }

    // A retry must still be the same failed turn, on the same permitted source.
    // Only its original question can initiate a new consent. The interrupted
    // model output is never interpreted as a writing command or sent as history.
    static func offer(for input: TutorInput, policy: TutorSendPlan, retry: TutorInput?,
                      source: TutorInput.FirstQuestionSource?, manual: Bool = false) throws -> Self? {
        guard case .ordinary = policy.mode, input.pdfQuestion == nil, input.publicLookup == nil,
              let intent = Self(input.text, manual: manual) else { return nil }
        if input.frozenPlan != nil {
            guard let retry, retry.id == input.id, retry.text == input.text,
                  retry.frozenPlan == input.frozenPlan, retry.permitsRetry(policy, source: source),
                  input.permitsRetry(policy, source: source) else {
                throw TutorError("发送范围已变化。请查看当前范围后再发送。", table: "Assistant")
            }
        } else if !input.previousAnswer.isEmpty { return nil }
        guard input.pages.isEmpty, !policy.pinned, policy.selection == nil,
              policy.fields.contains(.picture) else {
            throw TutorError("请回到当前画面，关闭仅文字、固定画面或圈选，并移除附件后再书写。", table: "Assistant")
        }
        return intent
    }
}

struct TutorWritingLeaf: Identifiable {
    let source: BoardBlock?
    let page: Int       // zero-based within source PDF
    let number: Int     // original page, including pages split at import
    let area: CGRect
    var id: String { (source?.id ?? "view") + "/" + String(page) }

    func matches(_ blocks: [BoardBlock]) -> Bool {
        guard let source else { return true }
        guard var current = blocks.first(where: { $0.id == source.id }) else { return false }
        // A continuous PDF records the reading position while scrolling.
        if current.continuousPDF { current.page = source.page }
        return current == source
    }

    var reference: TutorReference? {
        guard let source else { return nil }
        return TutorReference(blockID: source.id, page: page, label: TutorSources.displayName(source) + " · \(page + 1)")
    }

    /// Identify the exact "filename · page" leaves produced by NotePages.splitPDF.
    static func split(_ block: BoardBlock) -> (String, Int)? {
        guard block.kind == .pdf, block.pdfSizes?.count == 1,
              let sep = block.title.range(of: " · ", options: .backwards),
              let n = Int(block.title[sep.upperBound...]), n > 0 else { return nil }
        let name = String(block.title[..<sep.lowerBound])
        return name.isEmpty ? nil : (name, n)
    }

    static func pdf(_ document: BoardBlock, all: [BoardBlock]) throws -> [Self] {
        if let (title, _) = split(document) {
            let siblings = all.compactMap { item -> Self? in
                guard let (name, number) = split(item), name == title else { return nil }
                return Self(source: item, page: 0, number: number, area: item.frame)
            }
            guard Set(siblings.map(\.number)).count == siblings.count else {
                throw TutorError("有多份同名试卷，请选择当前页书写。", table: "Assistant")
            }
            return siblings.sorted { $0.number < $1.number }
        }
        if document.continuousPDF {
            return PDFPageStrip(document).pages.map {
                Self(source: document, page: $0.index, number: $0.index + 1, area: $0.rect)
            }
        }
        let count = Documents.pageCount(document)
        return Documents.spreadRange(document.page, count: count, mode: document.mode).compactMap { page in
            guard let layout = Documents.tutorPDFLayout(page: page, in: document),
                  let leaf = layout.document.page(at: page) else { return nil }
            let area = CGRect(origin: .zero, size: Documents.pageSize(leaf)).applying(layout.toWorld)
            return Self(source: document, page: page, number: page + 1, area: area)
        }
    }
}

struct TutorWritingPlan: Identifiable {
    let id = UUID()
    let input: TutorInput
    let intent: TutorWritingIntent
    let policy: TutorSendPlan
    let route: TutorRoute
    let title: String
    let pages: [TutorWritingLeaf]
    let history: [[String: String]]
    let choices: TutorWritingChoices?
    let previousID: UUID?
    let screenshot: UIImage?
    let revision: Int
    let canvas: String
    let viewport: CGRect
    let initialZoom: CGFloat
    let startPage: Int
    let allByDefault: Bool

    @MainActor
    init(input: TutorInput, intent: TutorWritingIntent, policy: TutorSendPlan, route: TutorRoute,
         editor: CanvasController, canvas: String, previous: TutorTurn?) throws {
        guard input.question.utf16.count <= 620 else { throw TutorError("请将书写要求缩短至 620 字以内。",table:"Assistant") }
        self.input = input
        self.intent = intent
        self.policy = policy
        self.route = route
        self.canvas = canvas
        viewport = editor.visible
        initialZoom = editor.canvas.zoomScale
        revision = editor.contentRevision
        let current = editor.visible
        let previous = policy.fields.contains(.history) && intent.followUp &&
            previous?.toolName != "live_writing" &&
            previous?.providerID == route.providerID && previous?.publicEvidence == nil ? previous : nil
        previousID = previous?.id
        choices = !intent.hints && intent.followUp ? previous.flatMap { TutorWritingChoices($0) } : nil
        let refs = Set(previous?.references?.map(\.blockID) ?? [])
        if let previous {
            history = [["role":"user", "content":previous.question.tutorLimit(2000)],
                       ["role":"assistant", "content":previous.answer.tutorLimit(6000)]]
        } else { history = [] }
        let requested = TutorSources.requestedPages(input.text)
        let all = editor.allBlocks
        let pdfs = all.filter { $0.kind == .pdf }
        let visible = pdfs.filter { $0.isVisible(in: current) }
        let center = visible.first { $0.frame.contains(editor.boardCenter) }
        let cited = pdfs.filter { refs.contains($0.id) }
        let selected = pdfs.first { $0.id == policy.selectedObject }
        let named = pdfs.filter { !$0.title.isEmpty && input.text.localizedStandardContains($0.title) }
        let citedSource = visible.first { refs.contains($0.id) } ?? cited.first
        let candidate = selected ?? named.first ?? citedSource ?? center ?? visible.first
        if let file = candidate, policy.fields.contains(.board) {
            guard file.rotation == 0, file.mode != "flip" else {
                throw TutorError("请先切换到未旋转的连续卷面。", table: "Assistant")
            }
            let leaves: [TutorWritingLeaf]
            do { leaves = try TutorWritingLeaf.pdf(file, all:all) }
            catch {
                guard selected?.id == file.id, !intent.whole, let (_,number) = TutorWritingLeaf.split(file),
                      requested.isEmpty || requested == [number] else { throw error }
                leaves = [.init(source:file,page:0,number:number,area:file.frame)]
            }
            let ids = Set(leaves.compactMap { $0.source?.id })
            guard (selected != nil || (cited.allSatisfy { ids.contains($0.id) } &&
                    (cited.isEmpty ? visible.allSatisfy { ids.contains($0.id) } || named.count == 1 : true))),
                  requested.allSatisfy({ n in leaves.contains { $0.number == n } }) else {
                throw TutorError("请先点选要书写的试卷，并核对页码。", table: "Assistant")
            }
            let chosen = leaves.filter { requested.isEmpty || requested.contains($0.number) }
            guard !chosen.isEmpty, chosen.allSatisfy({ $0.source?.rotation == 0 && !$0.area.isEmpty }) else { throw TutorError() }
            title = TutorWritingLeaf.split(file)?.0 ?? TutorSources.displayName(file)
            screenshot = nil
            let nearest = chosen.max { a, b in
                let l = a.area.intersection(current), r = b.area.intersection(current)
                return l.width * l.height < r.width * r.height
            }
            if intent.currentPageOnly && requested.isEmpty {
                guard let nearest, nearest.area.intersects(current) else {
                    throw TutorError("请先点选要书写的试卷，并核对页码。", table: "Assistant")
                }
                pages = [nearest]
            } else { pages = chosen }
            if let nearest, nearest.area.intersects(current) { startPage = nearest.number }
            else { startPage = chosen[0].number }
            allByDefault = intent.whole || !requested.isEmpty ||
                (intent.followUp && (cited.count > 1 || (previous?.references?.count ?? 0) > 1 ||
                    previous.map { $0.question.contains("整") || $0.question.contains("全卷") } == true))
        } else {
            if candidate != nil && intent.whole && !policy.fields.contains(.board) {
                throw TutorError("整卷书写需要允许查阅画板资料。也可以指定只写当前页。", table: "Assistant")
            }
            guard requested.isEmpty, policy.fields.contains(.picture),
                  TutorSources.permitsCanvasCapture(all, in: current), let image = editor.tutorSnapshot()
            else { throw TutorError("请先点选要书写的试卷，并核对页码。", table: "Assistant") }
            title = String(localized: "本次画面")
            pages = [.init(source: nil, page: 0, number: 1, area: current)]
            screenshot = image
            startPage = 1
            allByDefault = false
        }
    }

    func ordered(all: Bool) -> [TutorWritingLeaf] {
        guard let index = pages.firstIndex(where: { $0.number == startPage }) else { return [] }
        if !all { return [pages[index]] }
        return Array(pages[index...]) + Array(pages[..<index])
    }
}
