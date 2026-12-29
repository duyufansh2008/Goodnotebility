import Foundation
import NoteOCR

enum LiveVoicePreview: Hashable { case lesson, original, system }

enum LiveNarration: String, CaseIterable, Sendable {
    case automatic, yue, en, zh
    static let key = "live.narration.language"
    static var preference: Self {
        Self(rawValue: UserDefaults.standard.string(forKey:key) ?? "") ?? .automatic
    }

    static let mandarinKey = "live.narration.mandarinVoice"
    static let inputKey = "live.dictation.language"
    static var inputLocale: Locale? {
        let override = Self(rawValue:UserDefaults.standard.string(forKey:inputKey) ?? "") ?? .automatic
        let language = override == .automatic ? preference : override
        return language == .automatic ? nil : Locale(identifier:language.locale)
    }

    var pack: LiveVoicePack { self == .yue ? .yue : .base }
    var locale: String {
        switch self {
        case .en: "en-US"
        case .yue: "zh-HK"
        default: "zh-CN"
        }
    }

    func resolved(_ text: String) -> Self {
        let han = text.unicodeScalars.contains { $0.properties.isIdeographic }
        // An external source or a system message can ignore the requested language.
        if self != .automatic && !(self == .en && han) { return self }
        if !han && text.contains(where:{ $0.isASCII && $0.isLetter }) { return .en }
        let language = Locale.preferredLanguages.first?.lowercased() ?? ""
        let hongKong = language.hasPrefix("yue") || (language.hasPrefix("zh") && language.contains("-hk"))
        if hongKong || text.contains(where:{ "嘅喺佢啲咗唔哋咩睇噉".contains($0) }) { return .yue }
        return !han && language.hasPrefix("en") ? .en : .zh
    }

    var promptLanguage: String? {
        switch self {
        case .automatic: nil
        case .yue: "zh-Hant"
        case .zh: "zh-Hans"
        case .en: "en"
        }
    }

    var direction: String {
        let language: String
        switch self {
        case .automatic: language = "the language the student is speaking, including colloquial Cantonese"
        case .yue: language = "conversational Hong Kong Cantonese with natural spoken particles and familiar English terms"
        case .en: language = "conversational English"
        case .zh: language = "natural conversational Mandarin. Address the student directly. Connect steps with short pauses, vary sentence length and avoid formal written transitions"
        }
        return """
        Speak in \(language). Sound like a tutor beside the student. Start with what to notice, then
        explain why it matters. Use short connected sentences, natural pauses and varied phrasing.
        Read mathematical expressions as words. Do not recite the table, labels or Markdown. Keep written
        answers in the exam language unless asked otherwise.
        """
    }

    // Spoken forms only. Keep the transcript, formulas and source amounts unchanged.
    static func spokenText(_ input:String,language:Self) -> String {
        let english = language == .en
        let negative = english ? "negative " : "負"
        let accounting = ["returns","sales","less","expense","profit","loss","balance","退货","退貨","退回","支出","利润","利潤","餘額","余额","$"]
        var text = input
        if accounting.contains(where:input.lowercased().contains) {
            // Never turn question labels such as (4) into negative amounts.
            text = text.replacing(/[（(](\$?[0-9]{1,3}(?:,[0-9]{3})+(?:\.[0-9]+)?)[)）]/) { negative + String($0.1) }
        }
        text = text.replacing(/(^|[=：:（(])\s*[-−]([0-9])/) { String($0.1) + negative + String($0.2) }
        text = text.replacing(/([0-9]) +- +([0-9])/) { String($0.1) + (english ? " minus " : " 減 ") + String($0.2) }
        text = text.replacingOccurrences(of:"−",with:english ? " minus " : " 減 ")
            .replacingOccurrences(of:"×",with:english ? " times " : " 乘以 ")
            .replacingOccurrences(of:"÷",with:english ? " divided by " : " 除以 ")
            .replacingOccurrences(of:"=",with:english ? " equals " : " 等於 ")
            .replacingOccurrences(of:"²",with:english ? " squared " : " 的平方 ")
        text = text.replacing(/(?i)\bp([1-9])\b/) { english ? "Paper \($0.1)" : "卷\($0.1)" }
        text = text.replacing(/([0-9]+)\(([A-Ha-h])\)/) {
            english ? "question \($0.1), part \($0.2)" : "第\($0.1)題 \($0.2)"
        }
        if !english {
            let digits = Array("零一二三四五六七八九")
            text = text.replacing(/(?:19|20)[0-9]{2}(?=年)/) { match in
                String(match.output.compactMap { $0.wholeNumberValue.map { digits[$0] } })
            }
        }
        return text
    }

    func clauses(_ input: String) -> [String] {
        let text = input.replacingOccurrences(of:"**",with:"").replacingOccurrences(of:"\u{60}",with:"")
        var result = [String]()
        var line = ""
        var units = 0
        func flush() {
            let part = line.trimmingCharacters(in:.whitespacesAndNewlines)
            if !part.isEmpty { result.append(part) }
            line = ""
            units = 0
        }
        for i in text.indices {
            let c = text[i]
            let next = text.index(after:i)
            let numeric = (c == "." || c == ",") && next < text.endIndex && text[next].isNumber
            line.append(c)
            units += c.isASCII ? 1 : 4
            if !numeric && ("。？！!?\n".contains(c) || (c == "." && (next == text.endIndex || text[next].isWhitespace)) ||
                (units > 55 && "，,；;：:".contains(c)) || (units > 108 && c.isWhitespace) || units >= 148) {
                flush()
            }
        }
        flush()
        return result
    }
}

/// Serialize all four graphs across windows. Unload on a language pack change,
/// deletion or a period of inactivity to leave memory for the canvas.
actor LiveVoiceEngine {
    static let shared = LiveVoiceEngine()
    private var pack: LiveVoicePack?
    private var model: NoteVoice?
    private var tokenizer: LiveVoiceTokenizer?
    private var expiry: Task<Void,Never>?

    private func clear() {
        pack = nil
        model = nil
        tokenizer = nil
    }

    func remove(_ value: LiveVoicePack) throws {
        if pack == value { clear() }
        try value.remove()
    }

    func render(_ text: String,language: LiveNarration) -> Data? {
        let value = language.pack
        guard !Task.isCancelled, value.installed, ProcessInfo.processInfo.thermalState != .critical else { return nil }
        expiry?.cancel()
        defer {
            expiry = Task { [weak self] in
                try? await Task.sleep(for:.seconds(45))
                if !Task.isCancelled { await self?.clear() }
            }
        }
        if value != pack {
            clear()
            let root = LiveVoicePack.root
            let yue = value == .yue
            guard let reader = try? LiveVoiceTokenizer(directory:root,cantonese:yue),
                  !Task.isCancelled, let voice = NoteVoice(directory:root.path,cantonese:yue) else { return nil }
            model = voice
            tokenizer = reader
            pack = value
        }
        guard !Task.isCancelled, let rows = tokenizer?.rows(text,language:language.rawValue) else { return nil }
        return model?.render(rows,cancelled:{ Task.isCancelled })
    }
}
