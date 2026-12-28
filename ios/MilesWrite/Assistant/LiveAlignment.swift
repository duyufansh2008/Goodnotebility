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
        let phrases = Set(steps.map(\.quote).filter { !$0.isEmpty })
        guard !phrases.isEmpty else { return steps.map { align($0,with:[]) } }
        let job = Task.detached(priority: .userInitiated) { () -> [Line] in
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["en-US", "zh-Hant", "zh-Hans"]
            request.usesLanguageCorrection = false
            guard !Task.isCancelled else { return [] }
            do { try VNImageRequestHandler(cgImage:image,options:[:]).perform([request]) }
            catch { return [] }
            var matches = [Line]()
            for line in (request.results ?? []).prefix(260) {
                guard !Task.isCancelled, let top = line.topCandidates(1).first else { continue }
                let text = top.string
                for phrase in phrases.prefix(64) {
                    guard let range = text.range(of:phrase,options:[.caseInsensitive,.widthInsensitive]),
                          text[range.upperBound...].range(of:phrase,options:.caseInsensitive) == nil,
                          let box = try? top.boundingBox(for:range) else { continue }
                    let r = box.boundingBox
                    matches.append(Line(text:phrase,rect:CGRect(x:r.minX*1000,y:(1-r.maxY)*1000,
                                                                 width:r.width*1000,height:r.height*1000)))
                }
            }
            return matches
        }
        let lines = await withTaskCancellationHandler(operation:{ await job.value },onCancel:{ job.cancel() })
        try Task.checkCancellation()
        return steps.map { align($0, with: lines) }
    }

    /// A sequence of unanchored calculations belongs in one readable note.
    /// Keep narration and every distinct diagram/table intact.
    static func groupNotes(_ steps: [LiveStep]) -> [LiveStep] {
        var result: [LiveStep] = []
        func plain(_ step: LiveStep) -> Bool {
            step.target == nil && step.table == nil && step.equation.isEmpty && !step.text.isEmpty
        }
        for step in steps {
            if let last = result.last, plain(last), plain(step),
               last.text.utf16.count + step.text.utf16.count < 1200,
               last.say.count + step.say.count < 480 {
                var joined = result.removeLast()
                joined.memo = true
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
