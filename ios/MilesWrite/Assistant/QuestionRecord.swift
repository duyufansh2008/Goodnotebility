import Foundation

/// A local copy of an image the student chose to use. Only its digest is
/// shared between cards. The image itself never goes into learning memory.
struct QuestionPicture: Identifiable, Equatable {
    enum Kind: String { case photo, pdf, ink, capture, attachment }
    let id: String
    let data: Data
    let kind: Kind
    var page: Int?

    init(data: Data, kind: Kind, page: Int? = nil) {
        self.id = SearchStore.hash(data)
        self.data = data
        self.kind = kind
        self.page = page
    }

    init?(url: String, kind: Kind, page: Int? = nil) {
        let prefix = "data:image/jpeg;base64,"
        guard url.hasPrefix(prefix), url.utf8.count <= 2_100_000,
              let bytes = Data(base64Encoded: String(url.dropFirst(prefix.count))),
              !bytes.isEmpty, bytes.count <= 1_500_000 else { return nil }
        self.init(data: bytes, kind: kind, page: page)
    }
}

extension TutorMistake {
    // Keep the old fingerprint for scan receipts. A separate comparison key
    // tolerates typography, without losing signs, powers, units or word breaks.
    var comparisonText: String {
        let text = prompt.precomposedStringWithCanonicalMapping
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "＝", with: "=")
            .replacingOccurrences(of: "＋", with: "+")
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return text.replacingOccurrences(of: #"(?<=\p{Han})\s+|\s+(?=\p{Han})"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s*([+=*/^×÷<>-])\s*"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"[?？。]+$"#, with: "", options: .regularExpression).tutorTrim
    }

    var matchKey: String { SearchStore.hash(Data(comparisonText.utf8)) }

    // "Is this right?" on two pages is not the same problem. For non-specific
    // prompts require identical evidence, even if they come from the same book.
    var needsEvidence: Bool {
        let text = comparisonText
        if text.isEmpty || prompt.utf16.count >= 1800 { return true }
        if text.range(of: #"(?i)^(?:(?:请|請)(?:你)?(?:帮我|幫我|解答|看看)|please (?:help|solve this|check)|我(?:的答案|做的|写的|算的)?(?:是|做得)?对|这|這|看图|看圖|如图|如圖|图中|圖中|帮我|幫我|请总结附件|原题照片|原題照片|original photo|problem photo|圈选笔迹|圈選筆跡|selected ink|check my|is (this|my)|what about this|please summarize the attachment)"#, options: .regularExpression) != nil { return true }
        return text.count < 5 && text.range(of: #"[0-9=+×÷*/^]"#, options: .regularExpression) == nil
    }

    mutating func absorb(_ incoming: TutorMistake, follow: Bool = false, historical: Bool = false) {
        if provider == nil, let value = incoming.provider {
            provider = value
            created = incoming.created ?? created
        }
        if topic.isEmpty { topic = incoming.topic }
        if subject?.isEmpty != false { subject = incoming.subject }
        if tag?.isEmpty != false { tag = incoming.tag }
        if incoming.isCard { isCard = true }
        if incoming.starred == true { starred = true }
        if incoming.confirmedQuestion == true { confirmedQuestion = true }
        if incoming.locked == true { locked = true }
        if incoming.wasWrong { previouslyWrong = true }
        if extractedProblem == nil { extractedProblem = incoming.extractedProblem }
        if let text = incoming.extractedWork, !historical || extractedWork == nil { extractedWork = text }
        for link in [incoming.origin] + (incoming.otherSources ?? []) where link != origin {
            if otherSources?.contains(link) != true { otherSources = (otherSources ?? []) + [link] }
        }

        var notes = followups ?? []
        func retain(_ text: String) {
            if !text.isEmpty && !notes.contains(text) { notes.append(text) }
        }
        if follow { retain(incoming.solution) }
        else if solution.isEmpty { solution = incoming.solution }
        else if solution != incoming.solution && !incoming.solution.isEmpty {
            if !historical && !incoming.reason.isEmpty {
                retain(solution)
                solution = incoming.solution
            } else { retain(incoming.solution) }
        }
        if reason.isEmpty { reason = incoming.reason }
        else if !incoming.reason.isEmpty && incoming.reason != reason {
            if historical { retain(incoming.reason) }
            else { retain(reason); reason = incoming.reason }
        }
        for text in incoming.followups ?? [] { retain(text) }
        if !notes.isEmpty { followups = notes }

        var history = attempts ?? []
        for card in [self, incoming] {
            let entries = card.attempts ?? []
            if !card.attempt.isEmpty && !entries.contains(where: { $0.response == card.attempt }) &&
                !history.contains(where: { $0.response == card.attempt }) {
                history.append(QuestionAttempt(date: card.created ?? card.due, result: card.state,
                                               response: card.attempt, feedback: card.reason))
            }
            if card.id == incoming.id {
                for entry in entries where !history.contains(entry) { history.append(entry) }
            }
        }
        if !history.isEmpty { attempts = history.sorted { $0.date < $1.date } }
        if !incoming.attempt.isEmpty && (attempt.isEmpty || !historical) { attempt = incoming.attempt }

        if historical {
            let moreComplete = [.check, .unanswered, .studying].contains(state) &&
                [.corrected, .correct, .mastered].contains(incoming.state)
            if incoming.reviews > reviews || (incoming.reviews == reviews && (state == .check || moreComplete)) {
                step = incoming.step
                due = incoming.due
                state = incoming.state
            } else if incoming.state == .wrong && reviews == 0 { state = .wrong }
            reviews += incoming.reviews
            misses += incoming.misses
        } else if incoming.state == .wrong {
            state = .wrong
            step = 0
            due = .now
        } else if incoming.state == .correct || incoming.state == .corrected || incoming.state == .mastered {
            state = state == .wrong && incoming.state == .correct ? .corrected : incoming.state
        }
        if state == .check && incoming.state == .unanswered { state = .unanswered }
        if [.unanswered, .check].contains(state) && (!solution.isEmpty || incoming.state == .studying) {
            state = .studying
        }
    }
}

/// Only labelled parts of the visible answer may be attributed to the student.
/// A heading can occupy a separate line and the work may span several lines.
struct QuestionExtraction {
    var problem: String?
    var work: String?
    var reason: String?
    var correction: String?
    var solution: String?
    var topic: String?

    private static let labels = [
        ["原题提取","原題提取","原题","原題","original problem","problem","question"],
        ["手写提取","手寫提取","我的解答","学生作答","學生作答","学生解答","學生解答","student work","student's work","student answer","handwriting","your work"],
        ["错因","錯因","错在哪里","錯在哪裡","mistake","error","cause"],
        ["订正","訂正","correction","correct solution"],
        ["知识点","知識點","topic","concept"],
        ["solution","explanation","answer","解答","解析","答案","解题过程","解題過程","讲解","講解"]
    ]

    static func parse(_ answer: String) -> [Self] {
        var records = [Self]()
        var record = Self()
        var field: Int?
        var lines = [String]()
        func finish() {
            defer { lines.removeAll() }
            let value = lines.joined(separator: "\n").tutorTrim
            guard let field, !value.isEmpty else { return }
            switch field {
            case 0: record.problem = value.tutorLimit(1800)
            case 1: record.work = value.tutorLimit(1200)
            case 2: record.reason = value.tutorLimit(800)
            case 3: record.correction = value.tutorLimit(6000)
            case 4: record.topic = value.tutorLimit(80)
            case 5:
                let prefix = record.solution.map { $0 + "\n" } ?? ""
                record.solution = (prefix + value).tutorLimit(6000)
            default: break
            }
        }
        let trim = CharacterSet(charactersIn: " \t*#:：「」『』【】")
        for raw in answer.split(separator: "\n") {
            let line = String(raw).tutorTrim
            let heading = String(line.drop(while: { " -*#「【".contains($0) }))
            let lower = heading.lowercased()
            var matched = false
            for (index, names) in labels.enumerated() {
                guard let name = names.first(where: { name in
                    guard lower.hasPrefix(name) else { return false }
                    guard let next = heading.dropFirst(name.count).first else { return true }
                    return "：:*」】".contains(next) || (next == " " && heading.count != line.count)
                }) else { continue }
                finish()
                if index == 0 && record.problem != nil { records.append(record); record = Self() }
                field = index
                let value = String(heading.dropFirst(name.count)).trimmingCharacters(in: trim)
                if !value.isEmpty { lines.append(value) }
                matched = true
                break
            }
            if !matched, field != nil {
                if line.hasPrefix("#") || line == "---" { finish(); field = nil }
                else { lines.append(line) }
            }
        }
        finish()
        records.append(record)
        return records
    }
}
