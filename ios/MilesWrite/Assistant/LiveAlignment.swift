import Foundation
import Vision

/// Resolve short quotes against the very image sent for this turn. OCR stays
/// on the device. An uncertain phrase is not a licence to guess a location.
enum LiveAlignment {
    struct Line: Sendable {
        let text: String
        let rect: CGRect
    }

    static func read(_ image: CGImage, steps: [LiveStep]) async throws -> [LiveStep] {
        let index = LivePageIndex()
        try await index.load(image)
        return try await index.align(steps)
    }

    /// A sequence of unanchored calculations belongs in one readable note.
    /// Keep narration and every distinct diagram/table intact.
    static func groupNotes(_ steps: [LiveStep],separateParts:Bool = false) -> [LiveStep] {
        var result: [LiveStep] = []
        func label(_ step:LiveStep) -> String? {
            step.text.firstMatch(of: /^\s*(?:[0-9]{1,3}[.、]|\([a-zA-Z0-9]+\))/).map { String($0.output) }
        }
        func plain(_ step: LiveStep) -> Bool {
            step.layout == nil && step.target == nil && step.table == nil && step.equation.isEmpty && !step.text.isEmpty
        }
        for step in steps {
            if let last = result.last, plain(last), plain(step), !separateParts || label(step) == nil || label(last) == label(step),
               last.text.utf16.count + step.text.utf16.count < 1200,
               last.say.count + step.say.count < 480 {
                var joined = result.removeLast()
                joined.memo = last.memo || step.memo || !separateParts
                joined.text += "\n\n" + step.text
                joined.say += "\n" + step.say
                result.append(joined)
            } else { result.append(step) }
        }
        return result
    }

    static func align(_ step: LiveStep, with lines: [Line]) -> LiveStep {
        var value = step
        value.target = nil
        guard !step.quote.isEmpty else { return value }
        let page = CGRect(x:0,y:0,width:1000,height:1000)
        let hint = TutorWritingAnswer(id:"Live",target:[]).rect(step.target,in:page)
        let matches = lines.filter { candidate in
            guard candidate.text == step.quote else { return false }
            if let hint { return hint.insetBy(dx:-32,dy:-22).intersects(candidate.rect) }
            return step.quote.count > 2
        }
        if matches.count == 1, let rect = matches.first?.rect, page.contains(rect) {
            value.target = [rect.minX,rect.minY,rect.width,rect.height].map { Double($0) }
        } else {
            value.target = nil
        }
        return value
    }
}
