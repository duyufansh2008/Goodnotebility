import Vision
import UIKit

/// The OCR candidates never leave this actor. Only normalized rectangles are returned.
actor LivePageIndex {
    private var candidates = [VNRecognizedText]()
    private var lines = [LiveAlignment.Line]()
    private func box(_ rect:CGRect) -> CGRect {
        CGRect(x:rect.minX*1000,y:(1-rect.maxY)*1000,width:rect.width*1000,height:rect.height*1000)
    }

    func load(_ image:CGImage) throws {
        try Task.checkCancellation()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US","zh-Hant","zh-Hans"]
        request.usesLanguageCorrection = false
        do { try VNImageRequestHandler(cgImage:image,options:[:]).perform([request]) }
        catch { return }
        try Task.checkCancellation()
        for observation in (request.results ?? []).prefix(360) {
            guard let best = observation.topCandidates(1).first, best.confidence >= 0.35 else { continue }
            candidates.append(best)
            lines.append(.init(text:best.string,rect:box(observation.boundingBox)))
        }
    }

    func region(_ question:LiveStudyCommand.Question) -> CGRect? {
        Self.region(question,lines:lines)
    }
    func continues() -> Bool {
        lines.contains { line in
            line.rect.midY > 660 && ["continued","下頁續","接下页","续下页","下页续","接下頁"].contains(where:line.text.lowercased().contains)
        }
    }
    static func region(_ question:LiveStudyCommand.Question,lines:[LiveAlignment.Line]) -> CGRect? {
        let sorted = lines.sorted { $0.rect.minY < $1.rect.minY }
        let numbers = sorted.compactMap { line -> (Int,CGRect,String)? in
            guard line.rect.minX < 360,
                  let match = line.text.firstMatch(of: /^\s*(?:[Qq](?:uestion)?\s*|第)?([1-9][0-9]{0,2})(?:[.、．:題题)](?![0-9])|\s*\()/),
                  let number = Int(match.1) else { return nil }
            return (number,line.rect,line.text)
        }
        let hits = numbers.filter { $0.0 == question.number }
        guard hits.count == 1, let hit = hits.first else { return nil }
        let bottom = numbers.first { $0.1.minY > hit.1.maxY && $0.1.minX <= hit.1.minX+45 }?.1.minY ?? 1000
        var top = hit.1.minY
        var end = bottom
        if !question.part.isEmpty {
            let parts = sorted.filter { line in
                line.rect.minY >= top-3 && line.rect.minY < bottom && line.rect.minX < 410 &&
                    line.text.range(of:#"^\s*(?:\d+[.．]?\s*)?[（(][A-H][)）]"#,options:.regularExpression) != nil
            }
            let selected = parts.filter { $0.text.contains("("+question.part+")") || $0.text.contains("（"+question.part+"）") }
            guard selected.count == 1, let part = selected.first else { return nil }
            top = part.rect.minY
            end = parts.first { $0.rect.minY > part.rect.maxY }?.rect.minY ?? bottom
        }
        guard end-top > 18 else { return nil }
        return CGRect(x:0,y:max(0,top-9),width:1000,height:end-max(0,top-9))
    }

    /// Only follow a table input when its printed name and amount agree on one line.
    func sources(_ inputs:[String]) -> [CGRect] {
        var result = [CGRect]()
        for input in inputs {
            guard let split = input.range(of:"  ",options:.backwards) else { return [] }
            let label = LiveIntent.compact(String(input[..<split.lowerBound])).replacingOccurrences(of:"less",with:"")
            guard let value = LiveCalculation.number(String(input[split.upperBound...])), !label.isEmpty else { return [] }
            let names = lines.filter { line in
                let fields = line.text.split(maxSplits:1,whereSeparator:\.isNumber)
                return LiveIntent.compact(line.text.prefix(while:{ !$0.isNumber }).description) == label && !fields.isEmpty
            }
            guard names.count == 1, let row = names.first else { return [] }
            if let digit = row.text.firstIndex(where:\.isNumber) {
                guard !row.text[..<digit].contains(where:{ "-−(".contains($0) }),
                      LiveCalculation.number(String(row.text[digit...])) == value else { return [] }
                result.append(row.rect)
                continue
            }
            let hits = lines.filter {
                abs($0.rect.midY-row.rect.midY) < max(4,row.rect.height*0.65) &&
                $0.rect.minX > row.rect.maxX && LiveCalculation.number($0.text) == value
            }
            guard hits.count == 1, let amount = hits.first else { return [] }
            result.append(row.rect.union(amount.rect))
        }
        return result
    }

    func align(_ steps:[LiveStep]) throws -> [LiveStep] {
        let phrases = Set(steps.map(\.quote).filter { !$0.isEmpty })
        var matches = [LiveAlignment.Line]()
        for top in candidates {
            try Task.checkCancellation()
            let text = top.string
            for phrase in phrases.prefix(64) {
                guard let range = text.range(of:phrase,options:[.caseInsensitive,.widthInsensitive]),
                      text[range.upperBound...].range(of:phrase,options:.caseInsensitive) == nil,
                      let bounds = try? top.boundingBox(for:range) else { continue }
                matches.append(.init(text:phrase,rect:box(bounds.boundingBox)))
            }
        }
        return steps.map { LiveAlignment.align($0,with:matches) }
    }
}

extension LiveReading {
    func detail(_ region:CGRect, label name:String) -> LiveReading {
        let rect = region.applying(CGAffineTransform(translationX:area.minX,y:area.minY)
            .scaledBy(x:area.width/1000,y:area.height/1000)).intersection(area)
        return LiveReading(area:rect,key:key+"|"+name+"|\(rect)",label:label+" · "+String(localized:"局部精读",table:"Assistant")+" "+name,sheet:sheet)
    }
}

extension WritingDesk {
    /// Read locally, then ask for the exact region. Never include adjoining sheets
    /// in a request just because a question number could not be found.
    @MainActor func liveDetail(_ reading:LiveReading,words:String,session:LiveSession,
                               check:@escaping TutorWeb.DispatchCheck) async throws -> LiveReading {
        if session.includeNext, session.continuationBase != reading.key || session.continuationRevision != board.contentRevision {
            session.includeNext = false
            session.continuationQuestion = nil
            throw TutorError("资料已改变，请重新提问",table:"Assistant")
        }
        guard reading.expanded else { session.detail = nil; return reading }
        let text = LiveIntent.compact(words)
        let revision = board.contentRevision
        let viewport = board.visible
        func stable() throws {
            try check()
            guard board.contentRevision == revision, viewport == board.visible,
                  board.acceptsTutorWriting else { throw CancellationError() }
        }
        if session.includeNext, let i = reading.sheet, let pages = board.pages, pages.sheets.indices.contains(i+1) {
            let next = pages.frame(i+1)
            let pair = reading.area.union(next)
            guard CanvasController.canCapture(pair) else { throw TutorError() }
            session.detail = nil
            return LiveReading(area:pair,key:reading.key+"|"+pages.sheets[i+1].id.uuidString,
                label:String(localized:"笔记纸第 \(i+1) 至 \(i+2) 页",table:"Assistant"),sheet:i)
        }
        if ["整页","整頁","wholepage","整张","整張"].contains(where:text.contains) { session.detail = nil; return reading }
        guard let question = LiveStudyCommand.question(words) else {
            if let selected = board.blocks.first(where:{ $0.id == board.selected }),
               [.text,.sheet,.image].contains(selected.kind), selected.liveMemo == nil, selected.exerciseCode == nil,
               reading.area.contains(selected.canvasBounds) {
                let rect = selected.canvasBounds.insetBy(dx:-16,dy:-16).intersection(reading.area)
                session.detail = nil
                return LiveReading(area:rect,key:reading.key+"|selected|\(selected.id)|\(rect)",
                    label:String(localized:"选中区域及边缘",table:"Assistant"),sheet:reading.sheet)
            }
            if let focus = session.detail, focus.base == reading.key, focus.revision == revision {
                return focus.plan
            }
            session.detail = nil
            return reading
        }
        if let focus = session.detail, focus.base == reading.key, focus.revision == revision,
           focus.question == question { return focus.plan }
        session.detail = nil
        session.caption = String(localized:"正在本机查找题号",table:"Assistant")
        var candidates = [reading]
        if let i = reading.sheet, let pages = board.pages {
            for delta in 1...12 {
                for other in [i+delta,i-delta] where pages.sheets.indices.contains(other) && candidates.count < 13 {
                    let frame = pages.frame(other)
                    if TutorSources.permitsCanvasCapture(board.allBlocks,in:frame) {
                        candidates.append(LiveReading(area:frame,key:"paper-\(pages.sheets[other].id)",
                            label:String(localized:"整张笔记纸 · 第 \(other+1) 页",table:"Assistant"),sheet:other))
                    }
                }
            }
        } else if let doc = liveDocument, doc.continuousPDF, doc.rotation == 0,
                  reading.key.hasPrefix("pdf-"), let leaves = try? TutorWritingLeaf.pdf(doc,all:[doc]) {
            for leaf in leaves.filter({ $0.area != reading.area }).sorted(by:{
                abs($0.area.midY-reading.area.midY) < abs($1.area.midY-reading.area.midY)
            }).prefix(12) {
                let plan = LiveReading.plan(view:leaf.area,pages:nil,current:0,blocks:board.blocks,selected:doc.id,screenOnly:false)
                if plan.expanded && plan.area == leaf.area { candidates.append(plan) }
            }
        }
        var found: (LiveReading,LiveReading)?
        for plan in candidates {
            try stable()
            guard let image = try plan.image(on:board).cgImage else { continue }
            let index = LivePageIndex()
            try await index.load(image)
            guard let rect = await index.region(question) else { continue }
            try stable()
            guard found == nil else {
                session.pickRegion = words
                throw TutorError("找到多个同号题目。请放大其中一题，点「讲当前画面」。",table:"Assistant")
            }
            found = (plan,plan.detail(rect,label:question.label))
        }
        try stable()
        if let (plan,result) = found {
            if let i = plan.sheet, let pages = board.pages, i != board.currentPage {
                try await liveFocusPage(i,pages:pages)
            } else if !board.visible.intersects(result.area) {
                try await LivePan.move(board,to:CGPoint(x:result.area.midX,y:result.area.midY),scale:board.canvas.zoomScale)
            }
            try check()
            guard board.contentRevision == revision, board.visible.intersects(result.area) else { throw CancellationError() }
            session.detail = .init(base:plan.key,question:question,plan:result,revision:revision)
            return result
        }
        session.pickRegion = words
        throw TutorError("没有确定题号。请放大题目，点「讲当前画面」。",table:"Assistant")
    }
}
