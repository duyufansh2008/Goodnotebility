import Foundation

/// Local hints narrow tool choice only on unambiguous requests. No attachment,
/// memory or previous assistant text participates in permission decisions.
struct TutorIntent {
    enum Route: String { case auto, explain, graph, plan }
    static let modes = ["自动","仅讲解","只给提示","引导思考","快速回答","深度讲解","数学作图","智能批注",
                        "逐步板书","批改","课堂学习","整理笔记","考试复习"]
    let route: Route
    let interactive: Bool
    let hintOnly: Bool
    let directive: String

    init(_ question: String, continuing: Bool, mode: String = "自动") {
        let q = question.lowercased().folding(options: .widthInsensitive, locale: nil)
            .replacingOccurrences(of: "画布", with: "纸面").replacingOccurrences(of: "畫布", with: "紙面")
            .replacingOccurrences(of: "画板", with: "纸面").replacingOccurrences(of: "畫板", with: "紙面")
            .replacingOccurrences(of: "’", with: "'")
        let s = q.filter { !$0.isWhitespace }
        func has(_ words: [String]) -> Bool { words.contains { s.contains($0) } }
        func matches(_ pattern: String) -> Bool { q.range(of: pattern, options: .regularExpression) != nil }
        let noAction = matches(#"(?:别|別|不(?:要|用|必|准|需|想|需要)?|无需|無需|禁止|避免)(?:再|给我|幫我|帮我|自动|自動|直接|去|动手|用.{1,8})?(?:画|畫|绘|繪|作图|作圖|拉直|标|標|圈|批注|批註|写|寫|改|删|刪|擦|动|動|操作|调用|調用)|只(?:要|需)?(?:讲|講|解释|解釋|回答|說明|说明|给提示|給提示|用文字)|\b(?:don't|do not|never|without|no)\s+(?:\w+\s+){0,2}(?:draw|plot|graph|mark|highlight|edit|write|erase|straighten|annotate)\w*|\b(?:just|only)\s+(?:explain|answer|describe)"#)
        let hint = mode == "只给提示" || has(["只提示","只给提示","别告诉我答案","不要给答案","先给思路","先給思路","只給提示","hintonly","onlyahint","justahint"])
        hintOnly = hint
        let mark = has(["圈出","圈起","圆圈","圓圈","画圈","畫圈","标出原文","標出原文","划线","劃線","下划线","底線","荧光","螢光","钢笔","鋼筆","铅笔","鉛筆","单线笔","單線筆","批注","批註","高亮","擦掉","擦除","套索","整理笔迹","整理筆跡","手写一","手寫一","highlight","underline","annotate","circlearound","circlethestep","erasethe","handwrite"])
        let visual = has(["思维导图","思維導圖","关系图","關係圖","流程图","流程圖","时间轴","時間軸","受力图","受力圖","电路图","電路圖","分子结构图","分子結構圖","统计图","統計圖","柱状图","柱狀圖","辅助线","輔助線","示意图","示意圖","mindmap","flowchart","timeline","freebodydiagram","barchart"])
        let verb = has(["画","畫","绘制","繪製","作图","作圖","生成","做一张","做一張","制作","製作","整理草图","整理草圖","拉直","校直","规整","規整","可视化","可視化","straighten","visualize","graphof"]) || matches(#"\b(draw|plot|graph|sketch|diagram|make|create|show|illustrate)\b"#)
        let math = has(["函数","函數","坐标","座標","供需","供给","供給","需求","抛物线","拋物線","经济学","經濟學","曲线","曲線","草图","草圖","直线","直線","椭圆","橢圓","图像","圖像","y=","f(x)","x=","sin(","cos(","圆","圓","线段","線段","三角形","折线","折線","画直","畫直","拉直","校直","supply","demand","function","parabola","sketch","curve","axes","equilibrium","circle","ellipse","triangle"]) || matches(#"\bline\b"#)
        let revise = continuing && has(["平移","右移","左移","上移","下移","改成","再加","加一条","加一條","增加","修改","虚线","虛線","交点","交點","斜率","阴影","陰影","切线","切線","改为","改為","shift","add","dashed","change","shade","intersect","tangent"])
        let how = has(["怎么画","怎麼畫","如何画","如何畫","怎么用","怎麼用","怎么设置","如何使用","howtodraw","howdoidraw","howdoihighlight","howtouse","whatisa","什么是","什麼是"])
        if noAction || hint || mode == "仅讲解" || mode == "引导思考" || how && !has(["并画","並畫","帮我画","幫我畫","anddraw"]) {
            route = .explain
        } else if mark || visual && verb || mode == "智能批注" || mode == "逐步板书" || mode == "整理笔记" ||
            has(["对齐","對齊","取消组合","取消組合","组合笔迹","移到","移动选","移动这","放大选","缩小选","复制选","删除选","画箭头","畫箭頭","波浪线","上一条批注","刚才的批注","请标记","标记重点","做成图表","做成表格","整理成表","画一个表","做成翻卡","做成卡片","帮我排版","复制这","拆散组合","移开这","改成红色","新建一页","新建一頁","alignthese","movethis","groupthese","eraseselection"]) {
            route = .plan
        } else if mode == "数学作图" || verb && math || revise || has(["作图","作圖","画图","畫圖","绘图","繪圖"]) || matches(#"\bplot\s+"#) ||
            (has(["整理"]) && has(["草图","草圖"])) {
            route = .graph
        } else if has(["帮我画","幫我畫","请画","請畫","给我画","給我畫","绘制","繪製","画一个","画一张","画一幅","画出","畫出","作一张图","drawa","sketchme"]) ||
                    matches(#"^(?:画|畫|draw\b|sketch\b)"#) {
            route = .plan
        } else { route = .auto }

        interactive = !hint && (mode == "考试复习" || has(["练习","練習","翻卡","互动","互動","交互","测验","測驗","quiz","flashcard","interactive","滑杆","滑桿"]))
        var rules = [String]()
        if hint { rules.append("Give only the next useful hint. Withhold the result and later steps, including in visuals and practice metadata.") }
        if mode != "自动" { rules.append("Preferred mode: " + mode) }
        switch mode {
        case "逐步板书": rules.append("Separate each step as one board operation ordered by prerequisite. Use short handwritten equations and brief text.")
        case "引导思考": rules.append("Ask a single guiding question, then wait. Do not disclose the answer.")
        case "快速回答": rules.append("Give the result concisely, with units.")
        case "深度讲解": rules.append("Explain from first principles, check an example and assumptions.")
        case "批改": rules.append("Locate the first certain mistake. Mark the exact visible row if known, leaving the work intact.")
        case "课堂学习": rules.append("Match transcript cues and course pages, distinguishing lecturer statements from inference.")
        case "考试复习": rules.append("Use available learning patterns to prioritize recall and varied practice. Hide answers.")
        case "整理笔记": rules.append("Arrange ideas hierarchically, aligned on paper with space for new writing.")
        default: break
        }
        if has(["经济","經濟","供给","供給","供需","需求","市场","市場","福利","supply","demand","economics"]) {
            rules.append("Economics: use Q horizontal, P vertical. Distinguish shifts and movements. Check equilibrium, tax incidence and surplus units.")
        } else if has(["物理","受力","电路","電路","速度","physics","force","circuit"]) {
            rules.append("Physics: set axes and units, label vectors, distinguish signs from magnitudes and check dimensions.")
        } else if has(["化学","化學","chemistry"]) {
            rules.append("Chemistry: check atom and charge balance, conditions and units.")
        } else if math || has(["方程","导数","導數","积分","積分","equation","derivative"]) {
            rules.append("Math: check domain, units, signs, boundary cases and extraneous roots. Prefer exact answers.")
        }
        directive = rules.joined(separator: "\n")
    }
}

/// A small typed grammar shared by streaming tools and plain JSON fallbacks.
struct TutorStep: Codable, Equatable {
    enum Action: String, Codable, CaseIterable {
        case highlight, circle, underline, double, wave, dash, line, arrow, brace, rectangle, triangle, path
        case handwriting, text, sheet, graph, flow, mindmap, timeline, chart, flashcard
        case move, scale, rotate, copy, erase, group, ungroup, align, spacing, table, straighten, snap
        case newPage = "new_page"
        case select, recolor
    }
    var action: Action
    var target: String
    var brush = "auto"
    var color = "auto"
    var width = 0.0
    var box: [Double] = []
    var value = ""

    var valid: Bool {
        guard ["auto","pencil","fountain","monoline","marker"].contains(brush),
              color == "auto" || color.range(of: #"^#[a-fA-F0-9]{6}$"#, options: .regularExpression) != nil && color.count == 7,
              width.isFinite, (0...48).contains(width), value.utf16.count <= (action == .graph ? 48000 : 16000), target.utf8.count <= 35,
              target.range(of: #"^(new|selection|view|(row|object|last):[1-9][0-9]{0,5}|pdf:[1-9][0-9]{0,5}:[1-9][0-9]{0,5})\z"#, options: .regularExpression) != nil
        else { return false }
        return box.isEmpty || box.count == 4 && box.allSatisfy { $0.isFinite && $0 >= 0 } &&
            box[2] > 0 && box[3] > 0 && box[0]+box[2] <= 1000 && box[1]+box[3] <= 1000
    }
    func rect(in anchor: CGRect) -> CGRect {
        guard valid, !anchor.isEmpty else { return .null }
        if box.isEmpty { return anchor }
        return CGRect(x: anchor.minX + anchor.width * box[0] / 1000, y: anchor.minY + anchor.height * box[1] / 1000,
                      width: anchor.width * box[2] / 1000, height: anchor.height * box[3] / 1000)
    }
}
