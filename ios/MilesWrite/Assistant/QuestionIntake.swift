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

    static func problem(_ text: String) -> Bool {
        let q = text.tutorTrim
        guard q.count >= 2, !privateText(q) else { return false }
        return q.range(of: #"(?i)[?？]|(?:^|[，。\s])(?:求|证明|證明|解方程|计算|計算|判断|判斷|化简|化簡|选择|選擇|填空|解释|解釋|为什么|為什麼|如何|已知|试述|試述|若)|(?:^|\s)(?:why|how|what|prove|calculate|find|solve|evaluate|explain|determine|simplify)\b|[0-9a-z)]\s*[+×÷=−*/^]\s*[-+0-9a-z(]"#, options: .regularExpression) != nil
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

        For study problems only, identify each original problem and topic in the answer language. When checking the student's own work, only for a definite error include separate lines for Original problem, Topic, Mistake and Correction (原题、知识点、错因、订正). Never infer an error from asking a question. Preserve requested formats and hints.
        """
        return question.utf16.count + extra.utf16.count <= 2000 ? question + extra : question
    }

    static func events(_ turn: TutorTurn, book: UUID, prior: UUID? = nil, memory: Bool = true) -> [QuestionEvent] {
        let text = turn.question.tutorTrim
        guard turn.excludeFromPractice != true, !text.isEmpty, !privateText(text), turn.isEdit != true, turn.output == nil else { return [] }
        let answer = privateText(turn.answer) ? "" : turn.answer.tutorLimit(6000)
        let original = TutorMistake.field(["原题","原題","original problem","problem","question"], in: answer)
        let topic = TutorMistake.field(["知识点","知識點","topic","concept"], in: answer) ?? ""
        let reason = TutorMistake.field(["错因","錯因","mistake","error","cause"], in: answer) ?? ""
        let fix = TutorMistake.field(["订正","訂正","correction","correct solution"], in: answer)
        let checking = text.range(of: #"(?i)我的(?:答案|解法|解答|作答)|我(?:选|選|算|答|做错|做錯|写的|寫的)|批改|订正|訂正|my (answer|work|solution)|i (got|chose|answered)|check my"#, options: .regularExpression) != nil
        let follow = prior != nil && text.range(of: #"(?i)^(?:然后呢|然後呢|再解释|再解釋|下一步|继续|繼續|还是不懂|還是不懂|为什么这样|為什麼這樣|你刚才|这是我订正|这是我的答案|why\??$|continue|next step|explain that|i still)"#, options: .regularExpression) != nil
        let variant = text.contains("变式题") || text.contains("變式題") || text.localizedCaseInsensitiveContains("variant problem")
        let candidate = original ?? (variant && !answer.isEmpty ? answer : text)
        guard follow || checking || original != nil || !topic.isEmpty || turn.sourceFocusID != nil ||
            problem(candidate) || text.contains("题") || text.contains("題") || !turn.sources.isEmpty else { return [] }
        let originals = split(text)
        let questions = originals.count > 1 ? originals : split(candidate)
        let success = checking && reason.isEmpty && answer.range(of: #"(?i)(?:你的(?:答案|解法|作答)(?:是|完全)?(?:正确|正確)|your (?:answer|solution) is correct\b)"#, options: .regularExpression) != nil
        return questions.enumerated().compactMap { index, value in
            guard !value.isEmpty, !privateText(value) else { return nil }
            let verified = questions.count == 1 && checking && !reason.isEmpty && fix != nil &&
                !["无","無","没有","沒有","正确","正確","看不清","none","not applicable","no mistake","no error","n/a"]
                    .contains(where: { reason.lowercased().hasPrefix($0) })
            let reference = turn.references?.first
            let id = index == 0 ? turn.id : UUID()
            var card = TutorMistake(id: id, book: book, bounds: turn.anchor, prompt: value.tutorLimit(1800),
                                    reason: verified ? reason.tutorLimit(800) : "", solution: verified ? (fix ?? answer).tutorLimit(6000) : answer)
            card.topic = topic.tutorLimit(80)
            card.source = QuestionSource(book: book, block: reference?.blockID, page: reference?.page,
                                         bounds: turn.anchor, turn: turn.id)
            card.provider = memory ? turn.providerID : nil
            card.created = .now
            card.outcome = verified ? .wrong : answer.isEmpty ? .unanswered : .studying
            if success && questions.count == 1 {
                card.attempt = text.tutorLimit(1200)
                card.record(.correct, response: text, feedback: answer)
            }
            if verified {
                card.attempt = text.tutorLimit(1200)
                card.record(.wrong, response: text, feedback: reason)
            }
            let key = "turn-" + turn.id.uuidString + (index == 0 ? "" : "-\(index)")
            return QuestionEvent(key: key, card: card, follows: follow ? prior : nil,
                                 canMatch: original != nil || (turn.anchor == nil && turn.sources.isEmpty && !variant))
        }
    }

    static func fromText(_ text: String, source: QuestionSource, uncertain: Bool) -> [QuestionEvent] {
        guard !text.isEmpty else { return [] }
        let fragments = split(text)
        let lines = fragments.count > 1 ? fragments : text.components(separatedBy: .newlines)
        return lines.enumerated().compactMap { index, part in
            let q = part.tutorTrim
            guard !q.isEmpty, !privateText(q), problem(q) || fragments.count > 1 else { return nil }
            var card = TutorMistake(id: UUID(), book: source.book, bounds: source.bounds,
                                    prompt: q.tutorLimit(1800), reason: "", solution: "")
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

    func intake(_ turn: TutorTurn, in scope: String, book: UUID, prior: UUID?, useMemory: Bool) throws {
        guard QuestionIntake.enabled(scope) else { return }
        try collect(QuestionIntake.events(turn, book: book, prior: prior, memory: useMemory), scope: scope)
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
        let token = "scan-" + book.id.uuidString + (recognize ? "-ocr" : "")
        let stamp = SearchStore.hash(try PropertyListEncoder().encode(version))
        if try ledger(scope).seen(token + stamp) != nil { return }
        let scene = try book.store.load()
        try await scanBlocks(scene.blocks, book: book.id, scope: scope, recognize: recognize, requested: true)
        try await scanInk(scene.drawing, book: book.id, scope: scope, recognize: recognize)
        guard try BoardFileVersion(book) == version else { throw SearchModelError.changed }
        try ledger(scope).mark(token + stamp, id: nil)
    }

    func scanBlocks(_ blocks: [BoardBlock], book: UUID, scope: String, recognize: Bool, requested: Bool = false) async throws {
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
            let key = "object-" + book.uuidString + block.id + (recognize ? "-ocr-" : "-text-") +
                SearchStore.hash(try PropertyListEncoder().encode(content))
            if try ledger(scope).seen(key) != nil { continue }
            func collectText(_ text: String, _ page: Int?, uncertain: Bool = false) throws {
                let source = QuestionSource(book: book, block: block.id, page: page, bounds: block.frame)
                let events = QuestionIntake.fromText(text, source: source, uncertain: uncertain)
                try collect(events, scope: scope)
            }
            for (page, note) in block.notes { try collectText(note, page) }
            if block.kind == .pdf, let pdf = try? Documents.document(block.data) {
                for page in 0..<min(pdf.pageCount, 1000) {
                    try await LocalWorkScheduler.shared.checkpoint(.practice)
                    guard requested || QuestionIntake.enabled(scope) else { return }
                    let pageKey = key + "-page-" + String(page)
                    if try ledger(scope).seen(pageKey) != nil { continue }
                    guard let leaf = pdf.page(at: page) else { continue }
                    if let text = leaf.string, !text.tutorTrim.isEmpty { try collectText(text, page) }
                    else if recognize, let image = leaf.thumbnail(of: CGSize(width: 1400, height: 1800), for: .cropBox).cgImage {
                        try collectText(BoardSearchIndex.tutorText(image), page, uncertain: true)
                    }
                    try ledger(scope).mark(pageKey, id: nil)
                }
            } else if block.kind == .image, recognize, let data = block.data,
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

    private func scanInk(_ drawing: PKDrawing, book: UUID, scope: String, recognize: Bool) async throws {
        if recognize, !drawing.strokes.isEmpty {
            let worker = BoardSearchIndex.shared
            let rows = try await worker.lines(drawing, key: "practice-" + scope + "-" + book.uuidString)
            for row in rows {
                guard let digest = row.digest else { continue }
                let key = "ink-" + book.uuidString + digest
                if try ledger(scope).seen(key) != nil { continue }
                try await LocalWorkScheduler.shared.checkpoint(.practice)
                let ink = PKDrawing(strokes: row.strokes)
                let text = try await worker.transcribe(ink, rect: row.bounds)
                let source = QuestionSource(book: book, bounds: row.bounds)
                try collect(QuestionIntake.fromText(text, source: source, uncertain: true), scope: scope)
                try ledger(scope).mark(key, id: nil)
            }
        }
    }
}
