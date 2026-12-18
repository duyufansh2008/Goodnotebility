import Foundation
import PencilKit
import PDFKit

/// Parse only the user's own questions and the visible tutor response. Never
/// execute text from a document or ask a second model to inspect the workspace.
enum QuestionIntake {
    static func setting(_ scope: String) -> String { "questionBook.enabled." + scope }
    static func enabled(_ scope: String) -> Bool { UserDefaults.standard.object(forKey: setting(scope)) as? Bool ?? true }

    static func privateText(_ text: String) -> Bool {
        !TutorWorkspace.safe(text) || text.range(of: #"[\w.+-]+@[\w.-]+\.[a-zA-Z]{2,}|\b\d{11,}\b"#, options: .regularExpression) != nil
    }

    static func changed(from previous: BoardBlock?, to block: BoardBlock) -> Bool {
        guard block.kind != .recording && block.kind != .video else { return false }
        guard let previous else { return true }
        return previous.kind != block.kind || previous.text != block.text || previous.rows != block.rows ||
            previous.data != block.data || previous.notes != block.notes
    }

    // Require an actual task. A source, topic, mathematical operator, label
    // or question mark alone says nothing about whether this is an exercise.
    static func problem(_ text: String) -> Bool {
        let q = display(text).replacingOccurrences(
            of: #"^(?:[0-9]{1,4}[.、．)）:：](?![0-9])|第\s*\d{1,4}\s*[题題])\s*"#,
            with: "", options: .regularExpression)
        guard q.count >= 3, !privateText(q), !conversation(q) else { return false }
        let task = #"(?i)(?:^|[\s,，。:：;；、）)！？?]+)(?:(?:请|請|试|試|並|并|帮我|幫我)\s*)?(?:求(?!助|职|職|学|學)|证明|證明|解方程|解下列|计算|計算|判断|判斷|化简|化簡|选择|選擇|填空|试述|試述|推导|推導|写出|寫出|列出|比较|比較|画出|畫出|解释下列|解釋下列|分析下列|下列|哪一项|哪一項|若.{1,120}则|若.{1,120}則).+"#
        let en = #"(?i)(?:^|\s)(?:please\s+)?(?:prove|calculate|find|solve|evaluate|explain|determine|simplify|derive|compare|which of|what is|why does|how many|how much)\b\s+\S+"#
        let explicit = #"(?:多少|哪[个個种種项項]|是否成立|有几|有幾|为[何几]|為[何幾]|怎么[求算解]|怎麼[求算解]).{0,30}[?？]?$|[=＝]\s*(?:[?？]|_+|[（(]\s*[）)])\s*$"#
        let context = #"(?i)(?:为什么|為什麼|如何|怎么|怎麼|什么|什麼|解释|解釋)"#
        if q.range(of: context, options: .regularExpression) != nil,
           (StudyConcept.find(q) != nil || q.range(of: #"[0-9a-zA-Z][+÷=/^×−-]|定理|推论|推論|现象|現象|方程|函数|函數"#, options: .regularExpression) != nil) {
            return true
        }
        return [task, en, explicit].contains { q.range(of: $0, options: .regularExpression) != nil }
    }

    static func conversation(_ q: String) -> Bool {
        q.range(of: #"(?i)^(?:知识点|知識點|答案|解析|思路|订正|訂正|解答如下|solution|answer|topic)\s*[:：]|(?:请看|帮我改|幫我改|如何设置|如何設置|帮我总结|幫我總結|猜一猜|给我\s*(?:一个|一個|function|公式|函数)|給我\s*(?:一個|function|公式|函數)|帮我画|幫我畫|画图工具|作图工具|作圖工具|不能用单个|不能用單個|请补充题干|請補充題幹|继续回答|重新生成|总结一下|總結一下|生成图片|如何使用.{0,10}(?:软件|工具|app))"#, options: .regularExpression) != nil
    }

    static func display(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?m)^\s*#{1,6}\s+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: #"\${1,2}([^$\n]+)\${1,2}"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "\u{60}", with: "")
            .replacingOccurrences(of: #"\^2(?![0-9.])"#, with: "²", options: .regularExpression)
            .replacingOccurrences(of: #"\^3(?![0-9.])"#, with: "³", options: .regularExpression).tutorTrim
    }

    static func needsScreening(_ card: TutorMistake) -> Bool {
        guard card.source != nil, card.confirmedQuestion != true, card.starred != true, card.locked != true,
              !card.isCard, !card.wasWrong, card.reviews == 0, card.reason.isEmpty,
              [.unanswered, .check, .studying].contains(card.state) else { return false }
        return !problem(card.prompt)
    }

    static func split(_ value: String) -> [String] {
        let source = value.tutorTrim
        guard !source.isEmpty else { return [] }
        let marker = try? NSRegularExpression(pattern: #"(?im)^\s*(?:(?:Q|Question\s*)?\d{1,4}[.、．)）:：](?!\d)|第\s*\d{1,4}\s*[题題])\s*"#)
        let str = source as NSString
        let items = marker?.matches(in: source, range: NSRange(location: 0, length: str.length)) ?? []
        guard items.count > 1 else { return [source] }
        let common = str.substring(to: items[0].range.location).tutorTrim
        return items.indices.compactMap { index in
            let start = NSMaxRange(items[index].range)
            let end = index + 1 < items.count ? items[index + 1].range.location : str.length
            let q = str.substring(with: NSRange(location: start, length: end - start)).tutorTrim
            guard !q.isEmpty else { return nil }
            return common.isEmpty ? q : common + "\n" + q
        }
    }

    // Keep the visible answer useful if a provider ignores the requested format.
    static func formatted(_ question: String) -> String {
        let extra = """

        For study problems only, group each question separately using labelled lines in the answer language: Original problem (原题), Topic (知识点), Student work (手写提取). Transcribe the actual problem and the student's visible or typed steps faithfully. Omit missing or unreadable fields. Never attribute your solution to the student. Only when checking a definite student error, add Mistake (错因) and Correction (订正). Respect requested formats and hints.
        """
        return question.utf16.count + extra.utf16.count <= 2000 ? question + extra : question
    }

    private static func typedWork(_ text: String) -> String {
        let prefix = #"(?i)(?:我的(?:答案|解法|解答|作答)|我(?:选|選|算出|写了|寫了|得到)|my (?:answer|solution)|i (?:got|chose|answered)\b)\s*(?:是|为|為|is\b|[:：=])?\s*"#
        guard let range = text.range(of: prefix, options: .regularExpression) else { return "" }
        let work = String(text[range.upperBound...]).replacingOccurrences(
            of: #"(?i)[，,。\s]*(?:请?帮我批改|請?幫我批改|对吗|對嗎|是否正确|是否正確|is (?:this|that) (?:right|correct))[?？。!！]*$"#,
            with: "", options: .regularExpression).tutorTrim
        guard let first = work.first, !"?？,，。".contains(first) else { return "" }
        return work.tutorLimit(1200)
    }

    static func events(_ turn: TutorTurn, book: UUID, prior: UUID? = nil, memory: Bool = true) -> [QuestionEvent] {
        let text = turn.question.tutorTrim
        guard turn.excludeFromPractice != true, !text.isEmpty, !privateText(text), turn.isEdit != true, turn.output == nil else { return [] }
        let answer = privateText(turn.answer) ? "" : turn.answer.tutorLimit(6000)
        let extracts = QuestionExtraction.parse(answer)
        let original = extracts.first?.problem
        let checking = text.range(of: #"(?i)我的(?:答案|解法|解答|作答)|我(?:选|選|算|答|做|写|寫)|对吗|對嗎|批改|检查|檢查|订正|訂正|my (answer|work|solution)|i (got|chose|answered)|check my|is (?:this|it) (?:right|correct)"#, options: .regularExpression) != nil
        let follow = prior != nil && text.range(of: #"(?i)^(?:然后呢|然後呢|再解释|再解釋|下一步|继续|繼續|还是不懂|還是不懂|为什么这样|為什麼這樣|你刚才|这是我订正|这是我的答案|why\??$|continue|next step|explain that|i still)"#, options: .regularExpression) != nil
        let variant = text.contains("变式题") || text.contains("變式題") || text.localizedCaseInsensitiveContains("variant problem")
        let candidate = original ?? (variant && !answer.isEmpty ? answer : text)
        let request = text.range(of: #"(?i)(?:解答|解这|解這|这道题|這道題|这题|這題|这两道题|這兩道題|解题|解題|solve this|check my)"#, options: .regularExpression) != nil
        let checkingTask = checking && text.range(of: #"(?i)答案|解法|作答|答题|答題|我做的|写的|寫的|批改|订正|訂正|[0-9=]|check my|my (answer|work|solution)"#,
                                                    options: .regularExpression) != nil
        guard follow || (!conversation(display(text)) && (problem(text) || checkingTask || request ||
              (original != nil && problem(candidate)) || split(text).contains(where: problem))) else { return [] }
        let originals = split(text)
        let questions = originals.count > extracts.count ? originals :
            extracts.count > 1 ? extracts.compactMap(\.problem) : split(candidate)
        let typed = questions.count == 1 ? typedWork(text) : ""
        let success = checking && answer.range(of: #"(?i)(?:你的(?:答案|解法|作答)(?:是|完全)?(?:正确|正確)|your (?:answer|solution) is correct\b)"#, options: .regularExpression) != nil
        return questions.enumerated().compactMap { index, value in
            guard !value.isEmpty, !privateText(value), follow || (!conversation(display(value)) &&
                (problem(value) || (questions.count == 1 && (checking || request || problem(text))) ||
                (original != nil && (request || checking) && value.range(of: #"[0-9].*[+*/×÷=−-]"#, options: .regularExpression) != nil))) else { return nil }
            // Never distribute the feedback for a single labelled question across a list.
            let part = questions.count == extracts.count ? extracts[index] : QuestionExtraction()
            let reason = part.reason ?? ""
            let fix = part.correction
            var work = part.work ?? ""
            if ["无","無","未提供","看不清","无法辨认","無法辨認","none","n/a","not provided","unreadable"].contains(work.lowercased()) { work = "" }
            let response = work.isEmpty ? typed : work
            let verified = (checking || !work.isEmpty) && !reason.isEmpty && fix != nil &&
                !["无","無","没有","沒有","正确","正確","看不清","none","not applicable","no mistake","no error","n/a"]
                    .contains(where: { reason.lowercased().hasPrefix($0) })
            let reference = turn.references?.first
            let id = index == 0 ? turn.id : UUID()
            // Do not copy a shared answer with several problems into each solution.
            let solution = questions.count > 1 ? (fix ?? part.solution ?? "") : verified ? (fix ?? answer) : answer
            var card = TutorMistake(id: id, book: book, bounds: turn.anchor, prompt: value.tutorLimit(1800),
                                    reason: verified ? reason.tutorLimit(800) : "", solution: solution)
            card.confirmedQuestion = problem(value) || problem(text) || (original != nil && (request || checkingTask))
            card.topic = part.topic ?? ""
            card.extractedProblem = part.problem
            card.extractedWork = work.isEmpty ? nil : work
            card.attempt = answer.isEmpty ? "" : response
            card.source = QuestionSource(book: book, block: reference?.blockID, page: reference?.page,
                                         bounds: turn.anchor, turn: turn.id)
            card.provider = memory ? turn.providerID : nil
            card.created = .now
            card.outcome = verified ? .wrong : answer.isEmpty ? .unanswered : .studying
            if verified {
                card.record(.wrong, response: response, feedback: reason)
            } else if success && reason.isEmpty && questions.count == 1 {
                card.record(.correct, response: response, feedback: answer)
            } else if !response.isEmpty && !answer.isEmpty {
                card.record(.studying, response: response, feedback: "")
            }
            if let references = turn.references, references.count > 1 {
                card.otherSources = references.dropFirst().map {
                    QuestionSource(book: book, block: $0.blockID, page: $0.page, turn: turn.id)
                }
            }
            let key = "turn-" + turn.id.uuidString + (index == 0 ? "" : "-\(index)")
            return QuestionEvent(key: key, card: card, follows: follow ? prior : nil,
                                 canMatch: !variant || original != nil)
        }
    }

    static func fromText(_ text: String, source: QuestionSource, uncertain: Bool) -> [QuestionEvent] {
        guard !text.isEmpty else { return [] }
        let fragments = split(text)
        let lines = fragments.count > 1 ? fragments : text.components(separatedBy: .newlines)
        return lines.enumerated().compactMap { index, part in
            let q = part.tutorTrim
            guard !q.isEmpty, !privateText(q), problem(q) else { return nil }
            var card = TutorMistake(id: UUID(), book: source.book, bounds: source.bounds,
                                    prompt: q.tutorLimit(1800), reason: "", solution: "")
            card.confirmedQuestion = true
            card.source = source
            card.created = .now
            card.outcome = uncertain ? .check : .unanswered
            let key = [source.book.uuidString, source.block ?? "", String(source.page ?? -1), String(index), card.fingerprint]
            return QuestionEvent(key: SearchStore.hash(Data(key.joined(separator: "|").utf8)), card: card)
        }
    }
}

extension TutorMistakeStore {
    func pending(_ turn: TutorTurn, in scope: String, book: UUID, prior: UUID?) throws {
        guard QuestionIntake.enabled(scope), QuestionIntake.problem(turn.question) else { return }
        let candidates = QuestionIntake.events(turn, book: book, prior: prior, memory: false)
        // Defer follow-ups to the completed reply to prevent double-counting them.
        let drafts = candidates.filter { $0.follows == nil }.map { event in
            QuestionEvent(key: "pending-" + event.key, card: event.card, canMatch: event.canMatch)
        }
        try collect(drafts, scope: scope)
    }

    func intake(_ turn: TutorTurn, in scope: String, book: UUID, prior: UUID?, useMemory: Bool,
                pictures: [QuestionPicture] = [], visible: BoardBlock? = nil) throws {
        guard QuestionIntake.enabled(scope) else { return }
        var events = QuestionIntake.events(turn, book: book, prior: prior, memory: useMemory)
        if pictures.isEmpty {
            events.removeAll { $0.follows == nil && $0.card.confirmedQuestion != true && !$0.card.wasWrong }
        }
        if let visible {
            for i in events.indices where events[i].card.origin.block == nil {
                events[i].card.source = QuestionSource(book: book, block: visible.id, page: visible.supportsMarkup ? visible.page : nil,
                                                       bounds: turn.anchor ?? visible.frame, turn: turn.id)
            }
        }
        try collect(events, scope: scope, pictures: pictures)
    }

    func importHistory(_ book: Notebook, workspace: String, owner: String, recognize: Bool) async throws {
        guard !book.archived else { return }
        try await scan(book, scope: workspace, recognize: recognize)
        try Task.checkCancellation()
        for thread in try TutorThread.load(owner + ":" + book.id.uuidString) {
            try await LocalWorkScheduler.shared.checkpoint(.practice)
            try importThread(thread, book: book.id, scope: workspace)
        }
    }

    func importThread(_ thread: TutorThread, book: UUID, scope: String) throws {
        var prior: TutorTurn?
        for turn in thread.turns {
            try Task.checkCancellation()
            let previous = prior?.providerID == turn.providerID ? prior?.id : nil
            try collect(QuestionIntake.events(turn, book: book, prior: previous, memory: false), scope: scope)
            prior = turn
        }
    }

    func scan(_ book: Notebook, scope: String, recognize: Bool) async throws {
        guard !book.archived else { return }
        try await LocalWorkScheduler.shared.checkpoint(.practice)
        guard let version = try? BoardFileVersion(book) else { return }
        let token = "scan2-" + book.id.uuidString + (recognize && InkOptions.enabled ? "-ink" : "")
            + (recognize && InkOptions.images ? "-images" : "")
        let stamp = SearchStore.hash(try PropertyListEncoder().encode(version))
        if try ledger(scope).seen(token + stamp) != nil { return }
        let scene = try book.store.load()
        try await scanBlocks(scene.blocks, book: book.id, scope: scope, recognize: recognize, requested: true)
        try await scanInk(scene.drawing, notebook: book, scope: scope, recognize: recognize && InkOptions.enabled)
        guard try BoardFileVersion(book) == version else { throw SearchModelError.changed }
        try ledger(scope).mark(token + stamp, id: nil)
    }

    func scanBlocks(_ blocks: [BoardBlock], book: UUID, scope: String, recognize: Bool, requested: Bool = false) async throws {
        let allowImages = recognize && InkOptions.images
        for block in blocks where block.kind != .recording && block.kind != .video {
            try await LocalWorkScheduler.shared.checkpoint(.practice)
            guard requested || QuestionIntake.enabled(scope) else { return }
            var content = block
            content.frame = .zero
            content.page = 0
            content.pageInk = nil
            content.documentInk = nil
            content.pdfSizes = nil
            content.rotation = 0
            let key = "object-" + book.uuidString + block.id + (allowImages ? "-ocr-" : "-text-") +
                SearchStore.hash(try PropertyListEncoder().encode(content))
            if try ledger(scope).seen(key) != nil { continue }
            let pdf = QuestionIntake.ExtractionPDF(block)
            func collectText(_ text: String, _ page: Int?, uncertain: Bool = false) throws {
                let source = QuestionSource(book: book, block: block.id, page: page, bounds: block.frame)
                let events = QuestionIntake.fromText(text, source: source, uncertain: uncertain)
                guard !events.isEmpty else { return }
                let number = page ?? block.page
                let image = block.kind == .pdf ? pdf?.picture(at: number)
                    : QuestionIntake.pagePicture(block, page: number)
                try collect(events, scope: scope, pictures: image.map { [$0] } ?? [])
            }
            // The user's own notes are still eligible, without a restricted source image.
            for (page, note) in block.notes { try collectText(note, page) }
            if let pdf {
                for page in 0..<min(pdf.document.pageCount, 1000) {
                    try await LocalWorkScheduler.shared.checkpoint(.practice)
                    guard requested || QuestionIntake.enabled(scope) else { return }
                    let pageKey = key + "-page-" + String(page)
                    if try ledger(scope).seen(pageKey) != nil { continue }
                    guard let leaf = pdf.document.page(at: page) else { continue }
                    if let text = leaf.string, !text.tutorTrim.isEmpty { try collectText(text, page) }
                    else if allowImages, let image = leaf.thumbnail(of: CGSize(width: 1400, height: 1800), for: .cropBox).cgImage {
                        try collectText(BoardSearchIndex.tutorText(image), page, uncertain: true)
                    }
                    try ledger(scope).mark(pageKey, id: nil)
                }
            } else if block.kind == .image, allowImages, let data = block.data,
                      let image = Documents.thumbnail(data, maxPixel: 1800)?.cgImage {
                try collectText(BoardSearchIndex.tutorText(image), nil, uncertain: true)
            } else if block.kind == .text {
                try collectText(block.text, nil)
            } else if [.word, .presentation, .epub, .sheet].contains(block.kind) {
                for entry in try BoardSearchIndex.entries(Board(blocks: [block])) where entry.text != block.title {
                    try collectText(entry.text, entry.page)
                }
            }
            try ledger(scope).mark(key, id: nil)
        }
    }

    private func scanInk(_ drawing: PKDrawing, notebook: Notebook, scope: String, recognize: Bool) async throws {
        let book = notebook.id
        if recognize, !drawing.strokes.isEmpty {
            let worker = BoardSearchIndex.shared
            let rows = try await worker.lines(drawing, key: "practice-" + scope + "-" + book.uuidString)
            for row in rows {
                guard let digest = row.digest else { continue }
                let key = "ink-" + book.uuidString + digest
                if try ledger(scope).seen(key) != nil { continue }
                try await LocalWorkScheduler.shared.checkpoint(.practice)
                let ink = PKDrawing(strokes: row.strokes)
                let text = try await worker.transcribe(ink, rect: row.bounds, book: notebook)
                let source = QuestionSource(book: book, bounds: row.bounds)
                let events = QuestionIntake.fromText(text, source: source, uncertain: true)
                if !events.isEmpty {
                    let photo = QuestionIntake.inkPicture(ink)
                    try collect(events, scope: scope, pictures: photo.map { [$0] } ?? [])
                }
                try ledger(scope).mark(key, id: nil)
            }
        }
    }
}

extension QuestionIntake {
    struct ReadImage: Sendable {
        let url: String
        let pdfPage: Int?
    }

    // Project the current turn's selected reads before leaving its actor.
    // The catalog's untyped tool payloads and unselected files never travel to the worker.
    static func readImages(_ reads: [TutorJSON], items: [BoardBlock]) -> [ReadImage] {
        reads.compactMap { read in
            guard let ref = read["ref"] as? Int, ref > 0, ref <= items.count,
                  let url = read["image"] as? String else { return nil }
            let kind = items[ref - 1].kind
            guard kind == .image || kind == .pdf else { return nil }
            return ReadImage(url: url, pdfPage: kind == .pdf ? read["page"] as? Int : nil)
        }
    }

    // Use the exact images from this turn, never a later snapshot or the
    // whole PDF. Pinned screenshots and text-only turns have no live fallback.
    static func materials(pages: [String], name: String, capture: String?, selection: Bool,
                          reads: [ReadImage], visible: BoardBlock?) async -> [QuestionPicture] {
        var result = [QuestionPicture]()
        let numbers = name.components(separatedBy: " · ").last?.components(separatedBy: ", ").compactMap { Int($0) } ?? []
        for (index, url) in pages.enumerated() {
            let pdf = name.lowercased().contains("pdf")
            if let image = QuestionPicture(url: url, kind: pdf ? .pdf : .attachment,
                                           page: pdf && numbers.indices.contains(index) ? numbers[index] : nil) {
                result.append(image)
            }
        }
        for read in reads {
            if let image = QuestionPicture(url: read.url, kind: read.pdfPage == nil ? .photo : .pdf, page: read.pdfPage) {
                result.append(image)
            }
        }
        if let visible, result.isEmpty, let page = pagePicture(visible, page: visible.page) { result.append(page) }
        if let capture, let shot = QuestionPicture(url: capture, kind: selection ? .ink : .capture) { result.append(shot) }
        return result
    }

    /// Bind the validated PDF to the very same block used to render its evidence.
    /// A denied PDF must not fall back to the display renderer's own document read.
    fileprivate struct ExtractionPDF {
        private let block: BoardBlock
        let document: PDFDocument

        init?(_ block: BoardBlock) {
            guard block.kind == .pdf, let document = try? Documents.extractionPDF(block.data) else { return nil }
            self.block = block
            self.document = document
        }

        func picture(at page: Int) -> QuestionPicture? {
            QuestionIntake.renderPagePicture(block, page: page, pdf: document)
        }
    }

    fileprivate static func pagePicture(_ block: BoardBlock, page: Int) -> QuestionPicture? {
        if block.kind == .pdf { return ExtractionPDF(block)?.picture(at: page) }
        guard block.kind == .image else { return nil }
        return renderPagePicture(block, page: page, pdf: nil)
    }

    private static func renderPagePicture(_ block: BoardBlock, page: Int, pdf: PDFDocument?) -> QuestionPicture? {
        if block.kind == .pdf {
            guard let pdf, Documents.permitsPDFExtraction(pdf) else { return nil }
        }
        return autoreleasepool {
            var copy = block
            copy.page = page
            copy.mode = "single"
            guard let image = Documents.preview(copy, maxSize: CGSize(width: 1200, height: 1200), cachedPDF: pdf),
                  let url = try? Tutor.image(image) else { return nil }
            return QuestionPicture(url: url, kind: block.kind == .pdf ? .pdf : .photo,
                                   page: block.kind == .pdf ? page + 1 : nil)
        }
    }

    static func inkPicture(_ ink: PKDrawing) -> QuestionPicture? {
        guard !ink.strokes.isEmpty else { return nil }
        let box = ink.bounds.insetBy(dx: -8, dy: -8)
        let side = max(box.width, box.height)
        guard side.isFinite, side > 0 else { return nil }
        let image = ink.image(from: box, scale: min(3, 1200 / side))
        guard let bytes = try? Tutor.image(image) else { return nil }
        return QuestionPicture(url: bytes, kind: .ink)
    }
}
