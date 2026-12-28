import Foundation

/// Only fixed prompts shipped with the voice packages are accepted. A lesson
/// can supply text, never special tokens, an audio reference or a filename.
struct LiveVoiceTokenizer {
    private struct Profile: Decodable {
        let prefix, after, suffix: [Int32]
        let codes: [[Int32]]
    }
    private let profiles: [String:Profile]
    private let pieces: [String:[Int32]]
    private let jyut: [String:[Int32]]
    private let space = "\u{2581}"

    init(directory: URL, cantonese: Bool) throws {
        func data(_ name: String) throws -> Data {
            try Data(contentsOf:directory.appending(path:name), options:.mappedIfSafe)
        }
        let decoder = JSONDecoder()
        profiles = try decoder.decode([String:Profile].self,from:data("codec/voices.json"))
        pieces = try decoder.decode([String:[Int32]].self,from:data("codec/pieces.json"))
        jyut = cantonese ? try decoder.decode([String:[Int32]].self,from:data("yue/jyut.json")) : [:]
    }

    // Highest-scoring adjacent merge, leftmost on ties, for the pinned BPE vocabulary.
    private func tokenize(_ input: String) -> [Int32] {
        let words = input.precomposedStringWithCompatibilityMapping.split(whereSeparator:\.isWhitespace)
        guard !words.isEmpty else { return [] }
        var spans = (space + words.joined(separator:space)).unicodeScalars.map { String($0) }
        while spans.count > 1 {
            var best: Int?
            var score = Int32.min
            for i in 1..<spans.count {
                if let pair = pieces[spans[i-1] + spans[i]], pair.count == 2, pair[1] > score {
                    score = pair[1]
                    best = i
                }
            }
            guard let i = best else { break }
            let next = spans.remove(at:i)
            spans[i-1] += next
        }
        return spans.flatMap { span -> [Int32] in
            if let id = pieces[span]?.first { return [id] }
            return span.utf8.map { pieces[String(format:"<0x%02X>", $0)]?.first ?? 0 }
        }
    }

    private func spokenNumbers(_ source: String) -> String {
        let pattern = #"[0-9]+(?:,[0-9]{3})*(?:\.[0-9]+)?"#
        guard let regex = try? NSRegularExpression(pattern:pattern) else { return source }
        let formatter = NumberFormatter()
        formatter.numberStyle = .spellOut
        formatter.locale = Locale(identifier:"zh_HK")
        var result = source
        for match in regex.matches(in:source,range:NSRange(source.startIndex...,in:source)).reversed() {
            guard let range = Range(match.range,in:result) else { continue }
            let value = result[range].replacingOccurrences(of:",",with:"")
            let parts = value.split(separator:".")
            guard let first = parts.first, let whole = Int64(first), whole < 1_000_000_000_000,
                  var spelling = formatter.string(from:NSNumber(value:whole)) else { continue }
            if parts.count == 2 {
                let digits = Array("零一二三四五六七八九")
                spelling += "點" + String(parts[1].compactMap { $0.wholeNumberValue.map { digits[$0] } })
            }
            result.replaceSubrange(range,with:spelling)
        }
        return result
    }

    private func cantonese(_ input: String) -> [Int32]? {
        let text = spokenNumbers(input)
        let chars = Array(text)
        let traditional = Array(text.applyingTransform(StringTransform("Simplified-Traditional"),reverse:false) ?? text)
        func pronunciation(_ span: Range<Int>) -> [Int32]? {
            // Preserve native Cantonese spellings such as 吓 before trying a converted form.
            if let phones = jyut[String(chars[span])] { return phones }
            guard traditional.count == chars.count else { return nil }
            return jyut[String(traditional[span])]
        }
        var plain = ""
        var result = [Int32]()
        var i = 0
        while i < chars.count {
            if chars[i].unicodeScalars.contains(where:{ $0.properties.isIdeographic }) {
                if !plain.isEmpty { result += tokenize(plain); plain = "" }
                var count = min(6,chars.count-i)
                while count > 0, pronunciation(i..<(i+count)) == nil { count -= 1 }
                guard count > 0, let phones = pronunciation(i..<(i+count)) else { return nil }
                result += phones
                i += count
            } else {
                plain.append(chars[i])
                i += 1
            }
        }
        return result + tokenize(plain)
    }

    func rows(_ text: String, language: String) -> Data? {
        guard let profile = profiles[language], text.count <= 240 else { return nil }
        let simplified = StringTransform("Traditional-Simplified")
        let normalized = language == "zh" ? text.applyingTransform(simplified,reverse:false) ?? text : text
        let tokens = language == "yue" ? cantonese(normalized) : tokenize(normalized)
        guard let tokens, !tokens.isEmpty, tokens.count <= 360 else { return nil }
        var result = [Int32]()
        func append(_ ids: [Int32]) {
            for id in ids {
                result.append(id)
                result.append(contentsOf:repeatElement(1024,count:16))
            }
        }
        append(profile.prefix)
        for codes in profile.codes {
            guard codes.count == 16 else { return nil }
            result.append(8)
            result += codes
        }
        append(profile.after)
        append(tokens)
        append(profile.suffix)
        return result.withUnsafeBytes { Data($0) }
    }
}
