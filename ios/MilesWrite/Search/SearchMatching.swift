import Foundation
import PencilKit

extension BoardSearchIndex {
    enum Source: String, CaseIterable {
        case all = "全部来源", ink = "手写", body = "正文", annotation = "批注", image = "图片", voice = "录音", formula = "图形公式"
        func accepts(_ row: Entry, ink: Bool) -> Bool {
            switch self {
            case .all: return true
            case .ink: return ink && row.bounds != nil
            case .image: return ink && row.bounds == nil
            case .annotation: return (ink && row.bounds != nil && row.block != nil) || row.label == searchText("笔记")
            case .voice: return row.localRecording == true
            case .formula: return row.graphFormula != nil
            case .body: return !ink && row.graphFormula == nil && row.localRecording != true && row.label != searchText("笔记")
            }
        }
    }

    // One substituted character, restricted to non-trivial OCR queries like search/index.ts.
    static func near(_ text: String, _ query: String) -> Bool {
        let pattern = Array(query.utf16)
        guard pattern.count >= 3 && pattern.count <= 128 else { return false }
        let source = Array(text.utf16)
        guard source.count >= pattern.count else { return false }
        for offset in 0...(source.count - pattern.count) {
            var mismatches = 0
            for index in pattern.indices where source[offset + index] != pattern[index] {
                mismatches += 1
                if mismatches > 1 { break }
            }
            if mismatches <= 1 { return true }
        }
        return false
    }

    static func fold(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive],
                                  locale: Locale(identifier: "zh_Hans"))
        let compact = String(folded.filter { !$0.isWhitespace })
        if compact.utf8.allSatisfy({ $0 < 128 }) { return compact }
        return compact.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? compact
    }

    static func excerpt(_ text: String, matching query: String) -> String? {
        guard !text.isEmpty, !query.isEmpty else { return nil }
        var start = text.startIndex
        while start < text.endIndex {
            if Task.isCancelled { return nil }
            let end = text.index(start, offsetBy: 1024, limitedBy: text.endIndex) ?? text.endIndex
            let part = String(text[start..<end]).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            let normalized = fold(part)
            if let range = normalized.range(of: query) {
                let offset = normalized.distance(from: normalized.startIndex, to: range.lowerBound)
                let chars = Array(part)
                var index = 0, seen = 0
                while index < chars.count && seen < offset {
                    if !chars[index].isWhitespace { seen += 1 }
                    index += 1
                }
                let begin = max(0, index - 24)
                return (begin > 0 || start != text.startIndex ? "…" : "") + String(chars.dropFirst(begin).prefix(128))
            }
            if end == text.endIndex { break }
            start = text.index(end, offsetBy: -128)
        }
        return nil
    }

    static func selection(_ drawing: PKDrawing, rect: CGRect) -> PKDrawing {
        let box = rect.standardized.insetBy(dx: -0.001, dy: -0.001)
        return PKDrawing(strokes: drawing.strokes.filter {
            let bounds = $0.renderBounds
            return box.contains(CGPoint(x: bounds.midX, y: bounds.midY))
        })
    }

    /// Refine a line hit only when opened. Keep the query path free of PencilKit calls.
    @available(iOS 27.0, *)
    static func refine(_ hit: SearchHit, query: String) async -> CGRect? {
        guard hit.block == nil, let rect = hit.bounds, (try? SearchModel.checkPower()) != nil,
              let board = try? hit.book.store.load() else { return nil }
        let ink = selection(board.drawing, rect: rect.insetBy(dx: -2, dy: -2))
        guard !ink.strokes.isEmpty, (try? await LocalWorkScheduler.shared.checkpoint(.recognition)) != nil else { return nil }
        let recognizer = InkOptions.reader(InkOptions.language(hit.book))
        let transform = InkOptions.recognitionTransform(ink)
        await recognizer.updateDrawing(transform.isIdentity ? ink : ink.transformed(using: transform))
        guard (try? SearchModel.checkPower()) != nil,
              let match = await recognizer.firstMatchBounds(for: query) else { return nil }
        let world = match.applying(transform.inverted())
        return !world.isEmpty && !world.isInfinite && world.intersects(rect) ? world : nil
    }
}

@available(iOS 27.0, *)
private extension PKStrokeRecognizer {
    /// SearchResult is local to the recognizer's executor; only geometry leaves it.
    func firstMatchBounds(for query: String) async -> CGRect? {
        await search(query).first?.bounds
    }
}
