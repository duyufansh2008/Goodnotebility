import Foundation

/// Only an allowlist of study concepts and explicit teaching preferences
/// may cross into another conversation. Never paste OCR or answer text there.
enum StudyConcept: String, CaseIterable {
    case signs = "正负号", fractions = "分数", equations = "方程", geometry = "几何", derivative = "导数"
    case integral = "积分", probability = "概率", vector = "向量", grammar = "语法", reading = "阅读理解"
    case force = "力学", chemistry = "化学方程式", function = "函数", vocabulary = "词汇"
    var terms: [String] {
        switch self {
        case .signs: ["负号","正负号","負號","negative sign","sign error"]
        case .fractions: ["分数","分數","通分","fraction"]
        case .equations: ["方程","equation"]
        case .geometry: ["几何","幾何","三角形","geometry","triangle"]
        case .derivative: ["求导","求導","导数","導數","derivative","differentiate"]
        case .integral: ["积分","積分","integral"]
        case .probability: ["概率","機率","probability"]
        case .vector: ["向量","vector"]
        case .grammar: ["语法","語法","grammar","时态","時態"]
        case .reading: ["阅读理解","閱讀理解","reading comprehension"]
        case .force: ["力学","力學","加速度","受力","acceleration","mechanics"]
        case .chemistry: ["化学方程","化學方程","chemical equation"]
        case .function: ["函数","函數","function"]
        case .vocabulary: ["单词","單詞","vocab"]
        }
    }
    static func find(_ text: String) -> Self? {
        allCases.first { concept in concept.terms.contains { text.localizedCaseInsensitiveContains($0) } }
    }
}

struct LearningPattern: Identifiable, Equatable {
    let topic: String
    var id: String { topic }
    var studied = 0, wrong = 0, corrected = 0
    var display: String {
        let label = NSLocalizedString(topic, comment: "")
        if wrong >= 2 { return String(localized: "\(label) · \(wrong) 道待订正") }
        if corrected > 0 && wrong == 0 { return String(localized: "\(label) · 已订正 \(corrected) 道") }
        return String(localized: "\(label) · 练习 \(studied) 道")
    }
    var summary: String {
        if wrong >= 2 { return "\(topic) · \(wrong) 道待订正" }
        if corrected > 0 && wrong == 0 { return "\(topic) · 已订正 \(corrected) 道" }
        return "\(topic) · 练习 \(studied) 道"
    }
}

extension TutorMemory {
    static let cues: [(String, [String])] = [
        ("先给提示，等我作答", ["先给提示","先給提示","不要直接给答案","先给思路","hints first","hint first"]),
        ("分步骤讲解", ["分步骤讲","分步讲","一步一步讲","逐步解釋","step by step"]),
        ("多举例子", ["多举例","多舉例","多给例子","more examples"]),
        ("保留英文术语", ["保留英文术语","保留英文術語","keep english terms"])
    ]
    mutating func learn(_ text: String) {
        guard enabled, automatic != false, !QuestionIntake.privateText(text),
              ["以后","以後","下次","我喜欢","我喜歡","我希望","请记住","請記住","i prefer","from now on","always "]
                .contains(where: { text.localizedCaseInsensitiveContains($0) }) else { return }
        var next = learned ?? []
        for (label, words) in Self.cues where words.contains(where: { text.localizedCaseInsensitiveContains($0) }) {
            if !next.contains(label), !(ignored ?? []).contains(label) { next.append(label) }
        }
        learned = next
    }
    func guidance(_ patterns: [LearningPattern], question: String) -> String {
        guard enabled, automatic != false else { return "" }
        var lines = preferences.tutorTrim.isEmpty ? (learned ?? []) : []
        if let topic = StudyConcept.find(question)?.rawValue,
           let pattern = patterns.first(where: { $0.topic == topic }), !(ignored ?? []).contains(topic) {
            lines.append(pattern.summary)
        }
        return lines.isEmpty ? "" : "学习记忆（本次要求优先）\n" + lines.joined(separator: "\n")
    }
}

extension TutorMistakeStore {
    func patterns(_ scope: String, provider: String, since: Date?, includeBoard: Bool = false) throws -> [LearningPattern] {
        try ledger(scope).patterns(provider, since: since, includeBoard: includeBoard)
    }
}
