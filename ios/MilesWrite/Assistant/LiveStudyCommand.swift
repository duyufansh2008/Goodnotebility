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
              let action = text.firstMatch(of: /(?i)(?:然後|然后|再|順便|顺便|並|并|，|,|。| and | )*(?:找到第|搵到第|定位到第|跳到第|講解|讲解|講下|讲下|講第|讲第|[講讲](?=\s*[0-9]+\s*[(（])|分析第|解釋第|解释第|explain |teach |go to question |show question |第[一二三四五六七八九十0-9]+[題题])/)
        else { return nil }
        let title = String(text[..<action.range.lowerBound]).tutorTrim
        guard title.firstMatch(of: /(?i)打开|打開|開|搵|找|open\s+|find\s+/) != nil,
              !LiveIntent.searchKey(title).key.isEmpty || LiveIntent.wantsExam(title) else { return nil }
        var lesson = String(text[action.range.lowerBound...]).trimmingCharacters(in:.whitespacesAndNewlines.union(.punctuationCharacters))
        for lead in ["找到第","搵到第","定位到第","跳到第"] where lesson.hasPrefix(lead) {
            lesson = "第" + lesson.dropFirst(lead.count)
        }
        return (title,lesson)
    }

    static func narration(_ words:String) -> LiveNarration? {
        let key = LiveIntent.compact(words)
        if ["不要用","唔好用","不用","别用","dontuse","donotuse"].contains(where:key.contains) { return nil }
        if ["用粤语","用粵語","用廣東話","用广东话","incantonese"].contains(where:key.contains) { return .yue }
        if ["用普通话","用普通話","用国语","用國語","inmandarin"].contains(where:key.contains) { return .zh }
        if ["用英语","用英文","用英語","inenglish"].contains(where:key.contains) { return .en }
        return nil
    }

    struct Question: Equatable {
        let number:Int
        let part:String
        var label: String { String(number) + (part.isEmpty ? "" : "("+part+")") }
    }

    static func question(_ raw:String) -> Question? {
        var text = raw.folding(options:[.widthInsensitive,.caseInsensitive],locale:Locale(identifier:"en_US_POSIX")).lowercased()
        for (i,name) in ["one","two","three","four","five","six","seven","eight","nine","ten"].enumerated() {
            text = text.replacingOccurrences(of:"question "+name,with:"question "+String(i+1))
        }
        guard let match = text.firstMatch(of: /(?:第|question|q|[讲講](?=\s*[0-9]+\s*\())\s*([0-9一二两三四五六七八九十]{1,3})(?![0-9])\s*(?:題|题)?(?:\s*(?:part\s*)?\(?([a-h])(?![a-z]))?/),
              let n = LiveIntent.pageNumber(match.1), n <= 999 else { return nil }
        if match.output.0.hasPrefix("第"), !match.output.0.contains("題"), !match.output.0.contains("题") { return nil }
        return Question(number:n,part:match.2.map { String($0).uppercased() } ?? "")
    }
}
