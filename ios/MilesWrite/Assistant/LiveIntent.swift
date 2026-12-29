import Foundation

struct LiveCategory: Identifiable {
    let book: Notebook
    let label: String
    var id: UUID { book.id }
}

enum LiveIntent: Equatable {
    case find(String), another, organize, mistakes(today: Bool), shelf
    case page(Int, teach: Bool), pinMemo, remove, finish, lesson

    static func parse(_ raw: String, onShelf: Bool = false) -> Self {
        let value = compact(raw)
        if ["唔好開","唔使開","唔好打開","唔好搵","唔好翻","唔好整理","dontopen","donotopen","dontfind","dontturn","不要開","別開"].contains(where:value.contains) { return .lesson }
        func has(_ words: String...) -> Bool { words.contains { value.contains($0) } }
        if raw.contains("「") || raw.contains("“") || raw.contains("\"") || has("别帮我打开", "不要帮我打开", "不要帮我找", "怎么找", "如何打开") { return .lesson }
        if has("不用退出","不要翻","别翻","不要打开","不用打开","别打开","不用找","别找","不要找","不要删除","别擦","怎么打开","如何整理","怎么整理","不要整理","别整理","不用整理","别分类","不用分类","不要分类") { return .lesson }
        if LiveStudyCommand.split(raw) != nil { return .find(raw) }
        if has("退出live","结束live","结束对话","退出语音","先到这里","停止对话","endlive") { return .finish }
        if value.wholeMatch(of: /(?:好|好的|可以|那|现在|请|帮我|给我|麻烦|请你|把|把你|你|把刚才的|把刚刚的|本次|刚才的|这些)*(?:全部擦掉|全部撤回|擦掉全部|擦掉刚才的批注|撤回本次(?:书写|批注)?|清除批注|撤回全部|清空本次(?:书写|批注)?|undoall)(?:吧|了|一下)?/) != nil,
           !raw.contains("?"), !raw.contains("？"), !raw.contains("“"), !raw.contains("\"") { return .remove }
        if has("便签","便利贴","刚才那道","这道练习","刚出的题","刚刚那道"), has("写到","放到","移到","写入","放在","放进"),
           has("新页","新开","下一页","另外一页","新的一页"), !has("不要","别把","不用") { return .pinMemo }
        if has("返回书架","回到书架","打开书架","回书架","openlibrary") { return .shelf }
        if has("错题","錯題","mistakes"), has("整理","收集","归纳","汇总","总结","collect") {
            return .mistakes(today:has("今天","今日","today"))
        }
        if has("整理","分类","收拾","归类","organize","sort"), has("笔记","书架","文件夹","分类","notebooks","library"),
           !has("总结","内容","这页","这本","课件","一下笔记的","成笔记") { return .organize }
        if has("另一本","另外一份","换一本","另一个","另外一个","下一本","不是这个","换一个笔记","anotherone"),
           !has("题目","道题","画个") { return .another }
        if has("找","打开","打開","搵","搜","open","find","切换到"), !has("上一页","下一页","便签","新页","错题","新开一页","打开网页","搜索网页","搜一下网上","搜一下资料"),
           has("笔记","卷","pdf","本子","练习册","文件","notebook","课件") || value.range(of:#"(19|20)\d{2}"#,options:.regularExpression) != nil {
            return .find(raw)
        }
        let teach = has("讲","解释","类似","分析","解析","比较","做法","explain","相似","一样的题")
        if has("上一页","上页","前一页","前面一页","往前翻","previouspage") { return .page(-1,teach:teach) }
        if has("下一页","后面一页","往后翻","nextpage"), !has("新开","新建","插入","新加") { return .page(1,teach:teach) }
        if onShelf {
            if has("整理") && !has("总结") { return .organize }
            if has("開","搵","打开","找一下","试卷","卷子","考卷","真题","paper","exam") { return .find(raw) }
        }
        return .lesson
    }

    static func compact(_ text: String) -> String {
        text.folding(options:[.widthInsensitive,.caseInsensitive,.diacriticInsensitive],locale:Locale(identifier:"en_US_POSIX"))
            .lowercased().filter { $0.isLetter || $0.isNumber }
    }

    static func wantsExam(_ query: String) -> Bool {
        let value = compact(query)
        return value.firstMatch(of: /p[1-9](?:$|答案|試題|试题|ms|qp)/) != nil || ["卷", "真题", "考题", "考試", "考试", "exam", "paper", "mock"].contains(where: value.contains)
    }

    static func choice(_ answer: String) -> Int? {
        let value = compact(answer)
        guard let match = value.wholeMatch(of: /(?:就要|打开|选|就|要|帮我打开)?第?([1-9一二三四五六七八九])(?:个|份|张|本|号|个吧|份吧|张吧|本吧)?/),
              let number = pageNumber(match.1) else { return nil }
        return number-1
    }

    static func searchKey(_ query: String) -> (key: String, volume: Int?) {
        let numerals: [Character:Character] = ["零":"0","〇":"0","一":"1","二":"2","三":"3","四":"4","五":"5","六":"6","七":"7","八":"8","九":"9"]
        var key = compact(query)
        for (i,word) in ["one","two","three","four","five","six","seven","eight","nine"].enumerated() {
            key = key.replacingOccurrences(of:"paper"+word,with:"paper"+String(i+1))
        }
        key = key.replacingOccurrences(of:"打開",with:"打开").replacingOccurrences(of:"幫我",with:"帮我")
        if key.hasPrefix("開") || key.hasPrefix("搵") { key.removeFirst() }
        // Strip conversational lead-ins only at a search verb. Keep a title like “你的名字”.
        if let lead = key.firstMatch(of: /^(?:嗯|好|啊|哦|那|我说|麻烦|请|能不能|可以|你|再)*(?:帮我|给我|替我)?(?:找一下啊|找一下|搜一下|打开一下|打开|查找|找|搜)/) {
            key.removeSubrange(lead.range)
        }
        if let year = key.firstMatch(of: /[一二][九零〇][零〇一二三四五六七八九]{2}/) {
            let digits = String(year.output.map { numerals[$0] ?? $0 })
            key.replaceSubrange(year.range,with:digits)
        }
        var volume: Int?
        if let match = key.firstMatch(of: /(?:第([1-9一二三四五六七八九])卷|(?:卷|paper|p)([1-9一二三四五六七八九])(?![0-9]))/) {
            if let number = match.1 ?? match.2 { volume = pageNumber(number) }
            key.removeSubrange(match.range)
        }
        for filler in ["please","幫我","有一份","那一份","一个","一份","一张","一套","这份","这张","最近的","上次的","学科","考卷","真题","试题","试卷","試卷","paper","exam","帮我","给我","我记得","上次","麻烦","一下啊","帮忙","之前","我想","那张","那份","一下","有一份","有一本","有一道","有个","请","查找","找","打开","搜索","搜","切换到","那本","啊","呀","这个","那个","年的","的","吧","笔记本","笔记","卷子","试卷","卷","pdf","notebook","open","find"] {
            key = key.replacingOccurrences(of:filler,with:"")
        }
        if key.last == "年" { key.removeLast() }
        if let year = key.firstMatch(of: /(?:19|20)[0-9]{2}年/) {
            key.remove(at: key.index(before:year.range.upperBound))
        }
        return (key,volume)
    }

    static func matches(_ query: String, _ books: [Notebook]) -> [UUID] {
        let (key,volume) = searchKey(query)
        let exam = wantsExam(query)
        guard !key.isEmpty || exam else { return [] }
        let terms = key.split(whereSeparator:\.isNumber).map(String.init)
        let digits = key.split(whereSeparator:{ !$0.isNumber }).map(String.init)
        return books.enumerated().compactMap { index, book -> (UUID,Int,Int)? in
            guard !book.archived else { return nil }
            let name = compact(book.name + " " + (book.category ?? ""))
            let parsed = searchKey(book.name)
            if compact(query) == compact(book.name) { return (book.id,250,index) }
            if let volume, parsed.volume != volume { return nil }
            if digits.contains(where:{ !name.contains($0) && !parsed.key.contains($0) }) { return nil }
            if key.isEmpty { return wantsExam(book.name) ? (book.id, 1, index) : nil }
            var score = name.contains(key) ? 100 : 0
            for term in terms {
                if name.contains(term) { score += 60 }
                else if term.count > 2 && term.count <= 32 {
                    var remaining = name[...]
                    if term.allSatisfy({ c in
                        guard let i = remaining.firstIndex(of:c) else { return false }
                        remaining = remaining[remaining.index(after:i)...]
                        return true
                    }) { score += 35 }
                }
            }
            guard score > 0 || terms.isEmpty else { return nil }
            if exam && wantsExam(book.name) { score += 30 }
            return (book.id,score,index)
        }.sorted { $0.1 == $1.1 ? $0.2 < $1.2 : $0.1 > $1.1 }.map(\.0)
    }

    static func categories(_ books: [Notebook]) -> [LiveCategory] {
        let topics = [
            ("计算机",["计算机","电脑","编程","算法","python","swift","javascript","computer","coding","程序设计","数据库","信息技术"]),
            ("经济与会计",["会计","经济","金融","財務","财务","bafs","accounting","economics"]),
            ("数学",["函数","微积分","数学","math","代数","几何","统计"]),
            ("科学",["物理","化学","生物","physics","chemistry","biology"]),
            ("语言",["英语","语文","英文","english","中文","日语","雅思"]),
            ("工作",["会议","项目","工作","meeting","project","客户"]),
            ("生活",["日记","旅行","购物","食谱","日程","生活","journal"]),
            ("学习",["笔记","学习","练习","讲义","试卷","dse","课程","作业","复习","考试","课件","notes","lesson","exam"])
        ]
        return books.compactMap { book in
            guard !book.archived, book.category?.isEmpty != false else { return nil }
            let name = compact(book.name)
            guard let match = topics.first(where:{ $0.1.contains(where:{ name.contains($0) }) }) else { return nil }
            return LiveCategory(book:book,label:NSLocalizedString(match.0,tableName:"Assistant",comment:"Notebook category"))
        }
    }

    static func pageNumber(_ value:Substring) -> Int? {
        let digit = ["一":1,"二":2,"两":2,"三":3,"四":4,"五":5,"六":6,"七":7,"八":8,"九":9]
        if let n = Int(value) { return n > 0 ? n : nil }
        if let i = value.firstIndex(of:"十") {
            return (digit[String(value[..<i])] ?? 1)*10+(digit[String(value[value.index(after:i)...])] ?? 0)
        }
        return digit[String(value)]
    }

    /// A source page is not an instruction to create that many sheets.
    static func sourcePages(_ raw:String) -> Set<Int> {
        let q = raw.folding(options:.widthInsensitive,locale:Locale(identifier:"zh_CN"))
            .filter { !$0.isWhitespace }
            .replacingOccurrences(of:"-",with:"到").replacingOccurrences(of:"–",with:"到")
        var result = Set<Int>()
        for match in q.matches(of: /第[0-9一二两三四五六七八九十]{1,4}(?:页?[、,，和与及]第?[0-9一二两三四五六七八九十]{1,4})+页/) {
            for number in match.output.matches(of: /[0-9一二两三四五六七八九十]{1,4}/) {
                if let n = pageNumber(number.output) { result.insert(n) }
            }
        }
        for match in q.matches(of: /第?([0-9一二两三四五六七八九十]{1,4})页?(?:到|至)第?([0-9一二两三四五六七八九十]{1,4})页/) {
            if let a = pageNumber(match.1), let b = pageNumber(match.2) {
                result.formUnion(min(a,b)...max(a,b))
            }
        }
        for match in q.matches(of: /第([0-9一二两三四五六七八九十]{1,4})页/) {
            if let n = pageNumber(match.1) { result.insert(n) }
        }
        if let match = q.firstMatch(of: /前([0-9一二两三四五六七八九十]{1,4})页/), let n = pageNumber(match.1) {
            result.formUnion(1...n)
        }
        return result
    }

    static func requestedPages(_ raw: String) -> Int? {
        let q = compact(raw)
        if q.contains("不要新开") || q.contains("不要新建") { return nil }
        if let match = q.firstMatch(of: /(?:新开|新建|新增|加|插入|另起|开|整理成|总结成|写成|做成|分成|做|写|分)([0-9一二两三四五六七八九十]{1,4})页/) {
            return pageNumber(match.1)
        }
        if sourcePages(raw).isEmpty,
           let match = q.firstMatch(of: /([0-9一二两三四五六七八九十]{1,4})页(?:的)?(?:笔记|讲义|总结)/) {
            return pageNumber(match.1)
        }
        return ["新开","新建","新增","插入","另起","newpage"].contains(where:q.contains) &&
               (q.contains("页") || q.contains("newpage")) ? 1 : nil
    }
}
