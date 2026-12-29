import Foundation

/// Only parse navigation in the first clause. The title must not become a model prompt.
enum LiveStudyCommand {
    static func isKey(_ words:String) -> Bool {
        let key = LiveIntent.compact(words)
        return key.contains("答案") || key.contains("markscheme") || key.contains("markingscheme") ||
            key.contains("answerkey") || key.hasSuffix("ms")
    }

    static func split(_ raw: String) -> (book:String, lesson:String)? {
        let text = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.contains(where:{ "「」“”\"".contains($0) }),
              text.firstMatch(of: /(?i)打开|打開|開|搵|找|open\s+|find\s+/) != nil,
              let action = text.firstMatch(of: /(?i)(?:然後|然后|再|順便|顺便|並|并|，|,|。| and | )*(?:講解|讲解|講下|讲下|講第|讲第|分析第|解釋第|解释第|explain |teach |go to question |show question |第[一二三四五六七八九十0-9]+[題题])/)
        else { return nil }
        let title = String(text[..<action.range.lowerBound]).tutorTrim
        guard title.firstMatch(of: /(?i)打开|打開|開|搵|找|open\s+|find\s+/) != nil,
              !LiveIntent.searchKey(title).key.isEmpty || LiveIntent.wantsExam(title) else { return nil }
        let lesson = String(text[action.range.lowerBound...]).trimmingCharacters(in:.whitespacesAndNewlines.union(.punctuationCharacters))
        return (title,lesson)
    }

    struct Question: Equatable {
        let number:Int
        let part:String
        var label: String { String(number) + (part.isEmpty ? "" : "("+part+")") }
    }

    static func question(_ raw:String) -> Question? {
        let text = LiveIntent.compact(raw).replacingOccurrences(of:"part",with:"")
        guard let match = text.firstMatch(of: /(?:第|question|q)([0-9一二两三四五六七八九十]{1,3})(?:題|题)?([a-h])?/),
              let n = LiveIntent.pageNumber(match.1), n <= 999 else { return nil }
        if match.output.0.hasPrefix("第"), !match.output.0.contains("題"), !match.output.0.contains("题") { return nil }
        return Question(number:n,part:match.2.map { String($0).uppercased() } ?? "")
    }
}
