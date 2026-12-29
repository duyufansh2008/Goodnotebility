import UIKit
import PencilKit

struct TutorWritingEdit {
    let target: CGRect
    var review: String?
    var ink = [PKStroke]()
    var blocks = [BoardBlock]()
    var bounds: CGRect {
        let strokes = ink.reduce(target) { $0.union($1.renderBounds) }
        return blocks.reduce(strokes) { $0.union($1.canvasBounds) }
    }
}

/// Placement uses the reviewed page image plus *current* objects and ink.
/// Every coordinate accepted from the model is relative to one frozen leaf.
@MainActor
struct TutorWritingLayout {
    let leaf: TutorWritingLeaf
    let paper: TutorWritingPage
    let scene: Board
    let style: TutorNotebookStyle
    private var occupied: [CGRect]
    private var below: CGRect?
    private let handwriting: [CGRect]
    private var serial = 0
    private let epoch = Date()
    private var page: CGRect { leaf.area }

    init(leaf: TutorWritingLeaf, paper: TutorWritingPage, scene: Board, style: TutorNotebookStyle) {
        self.leaf = leaf
        self.paper = paper
        self.scene = scene
        self.style = style
        let bounds = leaf.area
        let ink = scene.drawing.strokes.map(\.renderBounds).filter { $0.intersects(bounds) } + paper.pageInk
        handwriting = ink
        occupied = scene.blocks.filter {
            if leaf.source == nil && ($0.kind == .pdf || ($0.kind == .image && $0.diagram == nil && $0.mathArchive == nil)) {
                return false // The frozen viewport mask already includes this background.
            }
            return $0.id != leaf.source?.id && $0.canvasBounds.intersects(bounds)
        }.map(\.canvasBounds) + ink
    }

    private func clear(_ rect: CGRect) -> Bool {
        let check = rect.insetBy(dx:-2,dy:-2)
        guard page.contains(check), below?.contains(check) != false, !paper.mask.occupied(check,on:page),
              !occupied.contains(where:{ $0.intersects(check) }) else { return false }
        if let pages = scene.pages, !pages.frame(pages.index(rect.midY)).contains(check) { return false }
        return true
    }

    /// Prefer the offered space, then the same line and nearby margin. Keep
    /// the search bounded even on a very large infinite-canvas viewport.
    private mutating func place(_ size:CGSize, near target:CGRect, suggested:CGRect?) throws -> CGRect {
        guard size.width > 0, size.height > 0, size.width < page.width, size.height < page.height else {
            throw TutorError("题旁空间不足",table:"Assistant")
        }
        let right = page.maxX-size.width-6
        let left = page.minX+6
        let xs = [target.maxX+12,right,target.minX,target.minX-size.width-12,left,page.midX-size.width/2]
        var starts = [CGPoint]()
        if let s = suggested { starts += [s.origin, CGPoint(x:s.midX-size.width/2,y:s.midY-size.height/2)] }
        if below != nil {
            // Use the model's proposed blank if verified. Otherwise try below
            // the stem before searching the rest of this question's band.
            starts.append(CGPoint(x:target.minX,y:target.maxY+6))
        }
        let reach = min(0.24*page.height,max(110,size.height+40))
        for step in 0...14 {
            let delta = CGFloat(step)*reach/14
            let ys = [target.midY-size.height/2+delta,target.midY-size.height/2-delta,target.maxY+6+delta]
            for y in ys {
                for x in xs { starts.append(CGPoint(x:x,y:y)) }
            }
        }
        for start in starts {
            let box = CGRect(origin:start,size:size)
            if clear(box) {
                occupied.append(box)
                return box
            }
        }
        // A scan can have writing in both margins but whitespace between
        // columns. Sweep the nearby band, still checking every candidate against
        // the printed page, the live ink and the notebook sheet boundaries.
        let span = right - left
        if let below, span > 0 {
            let available = below.height - size.height - 6
            if available > 0 {
                for row in 0...32 {
                    let y = below.minY + 3 + available * CGFloat(row)/32
                    for column in 0...24 {
                        let x = left + span * CGFloat(column)/24
                        let box = CGRect(origin:CGPoint(x:x,y:y),size:size)
                        if clear(box) {
                            occupied.append(box)
                            return box
                        }
                    }
                }
            }
        } else if span > 0 {
            for row in 0...24 {
                let dy = CGFloat(row) * page.height * 0.24 / 24
                for y in [target.midY - size.height/2 + dy, target.midY - size.height/2 - dy] {
                    for column in 1..<24 {
                        let x = right - span * CGFloat(column) / 24
                        let box = CGRect(origin: CGPoint(x:x,y:y), size:size)
                        if clear(box) {
                            occupied.append(box)
                            return box
                        }
                    }
                }
            }
        }
        throw TutorError("题旁空间不足",table:"Assistant")
    }

    private mutating func strokes(_ lines:[[CGPoint]], using nib:TutorNib, markerOpacity:CGFloat = 1) throws -> [PKStroke] {
        var result = [PKStroke]()
        for line in lines {
            serial += 1
            guard serial <= 400 else { throw TutorError() }
            // Match StrokeAssist: the native marker supplies translucency.
            // The preview layer's alpha must not also attenuate its samples.
            let stroke = try nib.stroke(line,date:epoch.addingTimeInterval(Double(serial)/100000),markerOpacity:markerOpacity)
            guard page.contains(stroke.renderBounds) else { throw TutorError() }
            result.append(stroke)
        }
        return result
    }

    private mutating func mark(_ action:String, target:CGRect, edit:inout TutorWritingEdit, accent:String? = nil, design:LivePageDesign? = nil) throws {
        guard ["circle","check","highlight","underline"].contains(action),
              target.height < page.height*0.15, target.width < page.width*0.9 else { return }
        let alreadyMarked = handwriting.contains { $0.intersects(target.insetBy(dx:-2,dy:-2)) }
        if alreadyMarked && action != "circle" && action != "check" { return }
        if action == "circle" && alreadyMarked {
            // Only add a check beside a compact surrounding mark. A long
            // underline or a stroke across an answer isn't a confirmed choice.
            guard handwriting.contains(where: { box in
                box.contains(CGPoint(x:target.midX,y:target.midY)) &&
                box.width >= target.width && box.height >= target.height &&
                box.width <= target.width*5 && box.height <= target.height*3
            }) else { return }
        }
        let type: TutorStep.Action
        switch action {
        case "check": type = .path
        case "circle": type = alreadyMarked ? .path : .circle
        case "highlight": type = .highlight
        default: type = .underline
        }
        // A small option ring needs a uniform line in the saved drawing,
        // not the pressure taper of a fountain pen.
        let width = type == .circle ? max(2.1,min(3,page.width/325)) : max(1,min(2.6,page.width/440))
        let brush = design?.pen == .text ? "monoline" : design?.pen.rawValue
        let step = TutorStep(action:type,target:"new",brush:brush ?? (type == .circle ? "monoline":"auto"),
                             color:design?.markColor ?? "auto",
                             width:type == .highlight ? 0 : (design?.width ?? Double(width)))
        let nib = try TutorNib(step,height:target.height,accent:accent ?? style.accent)
        let lines: [[CGPoint]]
        if type == .path {
            let candidates = [target.maxX+8,target.minX-23,target.maxX+17,target.minX-31]
            guard let check = candidates.map({ CGRect(x:$0,y:target.midY-6,width:14,height:12) })
                .first(where: { clear($0) }) else { return }
            lines = [[CGPoint(x:check.minX,y:check.midY),CGPoint(x:check.midX-2,y:check.maxY),
                      CGPoint(x:check.maxX,y:check.minY)]]
        } else if type == .highlight {
            // Keep intermediate samples along the sweep so PencilKit can
            // rasterize a marker across the whole phrase after the preview.
            let steps = max(16,min(160,Int(ceil(target.width/4))))
            lines = [(0...steps).map { i in
                CGPoint(x:target.minX+target.width*CGFloat(i)/CGFloat(steps),y:target.midY)
            }]
        } else {
            let box = type == .circle ? target.insetBy(dx:-2,dy:-2) : target
            lines = try nib.lines(box,alphabet:style.alphabet)
        }
        let made = try strokes(lines,using:nib,markerOpacity:design?.opacity ?? 1)
        if made.contains(where:{ stroke in occupied.contains { $0.intersects(stroke.renderBounds) } }) { return }
        occupied += made.map(\.renderBounds)
        edit.ink += made
    }

    /// Reserve actual pencil strokes, never the spoken instructions. The
    /// ordinary text placement remains available for an unsupported glyph.
    private mutating func pencilAnswer(_ answer:String, under target:CGRect) -> [PKStroke]? {
        let height = min(28,max(21,page.width/32))
        let width = height*CGFloat(answer.count)*2/3
        let x = max(page.minX+6,target.midX-width/2)
        guard let nib = try? TutorNib(TutorStep(action:.handwriting,target:"new",brush:"pencil"),
                                      height:height,accent:style.accent) else { return nil }
        for offset in [6,10,15,20] {
            let box = CGRect(x:x,y:target.maxY+CGFloat(offset),width:width,height:height)
            guard clear(box), let lines = try? TutorNib.write(answer,in:box,alphabet:style.alphabet) else { continue }
            var candidate = self
            guard let made = try? candidate.strokes(lines,using:nib),
                  made.allSatisfy({ clear($0.renderBounds) }) else { continue }
            candidate.occupied += made.map(\.renderBounds)
            self = candidate
            return made
        }
        return nil
    }

    /// Supplemental marks are optional and cannot suppress a placed answer.
    /// A scan has no selectable text, so require a small, printed target in
    /// this question. When PDF text is available verify the letter as well.
    private mutating func annotate(_ item:TutorWritingAnswer, ink:TutorWritingIntent.Ink,
                                   answer:String, brief:Bool, edit:inout TutorWritingEdit) {
        guard let below else { return }
        let head = edit.target
        let band = CGRect(x:page.minX,y:head.minY-5,width:page.width,height:below.maxY-head.minY+5)
        func add(_ action:String, box:CGRect) {
            guard band.contains(box), page.contains(box), !box.intersects(head),
                  box.height <= page.height*0.05, paper.mask.occupied(box,on:page) else { return }
            var candidate = self
            var draft = edit
            do {
                try candidate.mark(action,target:box,edit:&draft)
                guard draft.ink.dropFirst(edit.ink.count).allSatisfy({ $0.renderBounds.maxY < below.maxY }) else { return }
                self = candidate
                edit = draft
            } catch { return }
        }
        let letter = answer.uppercased().trimmingCharacters(in:CharacterSet(charactersIn:".()、．（）"))
        if ink.circle, letter.count == 1, "ABCDEFGH".contains(letter),
           let box = item.rect(item.choiceBox,in:page), box.width <= page.width*0.065,
           box.minY >= head.maxY {
            // OCR often returns entire lines (e.g. "A. unchanged").
            // Only standalone options in this question can disambiguate
            // the supplied box. A conflicting letter must never be circled.
            var options = [(String,CGRect)]()
            for c in "ABCDEFGH" {
                let name = String(c)
                for key in [name,name+".","("+name+")"] {
                    for rect in paper.anchors[key] ?? [] where band.contains(rect) && rect.minY >= head.maxY {
                        options.append((name,rect))
                    }
                }
            }
            let nearby = options.filter { $0.1.intersects(box.insetBy(dx:-4,dy:-4)) }
            if nearby.count == 1, let match = nearby.first, match.0 == letter {
                add("circle",box:match.1)
            } else if options.isEmpty {
                add("circle",box:box)
            }
        }
        if ink.highlight, !brief, let box = item.rect(item.highlightBox,in:page),
           box.width <= page.width*0.42 {
            add("highlight",box:box)
        }
    }

    private enum Position { case nearby, underNumber, afterOptions, lowerRight }

    // The answer and explanation are two editable objects in one transaction.
    // Keep both inside this question even when the suggested blank is wrong.
    private mutating func lowerSpace(_ size: CGSize, target: CGRect, hint: CGRect?,
                                     position: Position) -> CGRect? {
        guard let below else { return nil }
        let left = position == .lowerRight ? page.midX : max(page.minX + 6, target.minX)
        let right = (position == .lowerRight ? page.maxX - 6 : page.midX) - size.width
        let top = below.minY + 4
        let bottom = min(below.maxY - 4, below.minY + page.height * 0.32) - size.height
        guard left <= right, top <= bottom else { return nil }
        let preferred = position == .lowerRight ? right : min(right, max(left, target.maxX + page.width * 0.06))
        var starts = [CGPoint]()
        if let hint {
            starts.append(CGPoint(x:hint.midX - size.width/2, y:hint.midY - size.height/2))
            starts.append(hint.origin)
        }
        // Scan upwards from the next question, preferring the option column
        // and the right margin respectively. Don't jump to the next page.
        for row in 0...24 {
            let y = bottom - (bottom-top) * CGFloat(row)/24
            starts.append(CGPoint(x:preferred,y:y))
            for col in 0...12 {
                let x = right - (right-left) * CGFloat(col)/12
                starts.append(CGPoint(x:x,y:y))
            }
        }
        for point in starts where (left...right).contains(point.x) && (top...bottom).contains(point.y) {
            let box = CGRect(origin:point,size:size)
            if clear(box) {
                occupied.append(box)
                return box
            }
        }
        return nil
    }

    private mutating func note(_ text:String, heading:Bool, target:CGRect, hint:CGRect?,
                               position:Position = .nearby) throws -> BoardBlock {
        var block = try Tutor.textBlock(text)
        let size = min(20,max(12,page.width/55)) * (heading ? 1.34 : 1)
        block.size = size
        block.color = style.accent
        let maxWidth = min(460,page.width-20)
        let preferred = min(maxWidth,max(105,hint?.width ?? page.width*0.36))
        for w in [preferred,min(218,maxWidth),min(158,maxWidth),maxWidth] where w > 30 {
            let rect = (text as NSString).boundingRect(with:CGSize(width:w-16,height:32768),
                options:[.usesLineFragmentOrigin,.usesFontLeading],attributes:[.font:UIFont.systemFont(ofSize:size)],context:nil)
            let footprint = CGSize(width:min(w,ceil(rect.width)+18),height:ceil(rect.height*1.18)+16)
            if position == .afterOptions || position == .lowerRight {
                if let box = lowerSpace(footprint,target:target,hint:hint,position:position) {
                    block.frame = box
                    return block
                }
                continue
            }
            if position == .underNumber {
                let x = max(page.minX+6, target.midX-footprint.width/2)
                for dy in [5, 9, 14, 20] {
                    let box = CGRect(origin:CGPoint(x:x,y:target.maxY+CGFloat(dy)),size:footprint)
                    if clear(box) {
                        occupied.append(box)
                        block.frame = box
                        return block
                    }
                }
                break
            }
            if let box = try? place(footprint,near:target,suggested:hint) {
                block.frame = box
                return block
            }
        }
        throw TutorError("题旁空间不足",table:"Assistant")
    }

    private mutating func visual(_ item:TutorWritingAnswer, target:CGRect, hint:CGRect?, edit:inout TutorWritingEdit) throws {
        guard let visual = item.visual, !["","heading","none"].contains(visual) else { return }
        let value = item.value ?? ""
        switch visual {
        case "formula":
            let width = min(420,max(80,CGFloat(value.count)*12+8))
            var proposal = self
            if let box = try? proposal.place(CGSize(width:width,height:26),near:target,suggested:hint),
               let lines = try? TutorNib.write(value,in:box,alphabet:style.alphabet) {
                let nib = try TutorNib(TutorStep(action:.handwriting,target:"new",brush:"pencil"),height:24,accent:style.accent)
                edit.ink += try proposal.strokes(lines,using:nib)
                self = proposal
            } else { edit.blocks.append(try note(value,heading:false,target:target,hint:hint)) }
        case "sheet":
            guard let rows = item.rows, rows.allSatisfy({ $0.allSatisfy { $0.count <= 100 } }) else { throw TutorError() }
            var block = try Tutor.output(["kind":"sheet","place":false,"title":item.id,"rows":rows],previous:nil)
            let cols = rows.map(\.count).max() ?? 1
            let size = CGSize(width:min(page.width-18,max(225,CGFloat(cols)*110)),
                              height:max(64,CGFloat(rows.count)*32))
            block.frame = try place(size,near:target,suggested:hint)
            edit.blocks.append(block)
        case "graph":
            let (graph,_) = try GraphProposal.read(value,base:MathGraph())
            let frame = try place(CGSize(width:320,height:215),near:target,suggested:hint)
            edit.blocks.append(try graph.block(BoardBlock(kind:.image,frame:frame)))
        case "flow","mindmap","timeline","chart":
            guard let action = TutorStep.Action(rawValue:visual) else { throw TutorError() }
            let step = TutorStep(action:action,target:"new",value:value)
            let diagram = try TutorDiagramLayout(step)
            let preferred = try? place(diagram.size,near:target,suggested:hint)
            let compact = CGSize(width:330,height:CGFloat(diagram.labels.count)*55)
            let box = try preferred ?? place(compact,near:target,suggested:hint)
            let result = try diagram.render(in:box)
            edit.blocks += result.blocks
            edit.ink += try strokes(result.lines,using:TutorNib(step,height:3,accent:style.accent))
        case "sketch":
            guard let paths = item.lines, !paths.isEmpty else { throw TutorError() }
            let box = try place(CGSize(width:230,height:164),near:target,suggested:hint)
            let lines = try paths.map { points -> [CGPoint] in
                guard (2...128).contains(points.count) else { throw TutorError() }
                return try points.map { pair in
                    guard pair.count == 2, pair.allSatisfy({ $0.isFinite && (0...1000).contains($0) }) else { throw TutorError() }
                    return CGPoint(x:box.minX+pair[0]*box.width/1000,y:box.minY+pair[1]*box.height/1000)
                }
            }
            let nib = try TutorNib(TutorStep(action:.path,target:"new"),height:2,accent:style.accent)
            edit.ink += try strokes(lines,using:nib)
        case "solid":
            guard let solid = item.solid else { throw TutorError() }
            var block = try TutorPlot.block(solid.projected())
            block.title = item.id
            block.frame = try place(CGSize(width:288,height:180),near:target,suggested:hint)
            edit.blocks.append(block)
        default: throw TutorError()
        }
    }

    mutating func prepare(_ item:TutorWritingAnswer, brief:Bool, hints:Bool,
                          placement:TutorWritingIntent.Placement = .automatic,
                          ink:TutorWritingIntent.Ink = .init()) throws -> TutorWritingEdit {
        let numbered = placement != .automatic
        let location = numbered ? paper.numberBox(item,leaf:leaf) : paper.target(item,leaf:leaf)
        guard let target = location else {
            throw TutorError("无法核对题目位置",table:"Assistant")
        }
        var edit = TutorWritingEdit(target:target)
        let hint = item.rect(item.space,in:page)
        if numbered {
            let end = paper.numbers.values.filter { $0.minY > target.maxY }.map(\.minY).min() ?? page.maxY
            below = CGRect(x:page.minX,y:target.maxY,width:page.width,height:max(0,end-target.maxY))
        } else if !hints { try mark(item.mark ?? "",target:target,edit:&edit) }
        defer { below = nil }
        let answer = hints ? "" : (item.answer ?? "").tutorTrim
        let reason = brief && !hints ? "" : (item.reason ?? "").tutorTrim
        let circled = item.mark == "circle" && !edit.ink.isEmpty && answer.count <= 2
        // A short answer has its own footprint under the printed number.
        // If occupied, keep the answer with the explanation and its ID.
        if placement == .belowNumber, !answer.isEmpty, answer.count <= 8, !answer.contains("\n") {
            if ink.pencil, let strokes = pencilAnswer(answer,under:target) {
                edit.ink += strokes
            } else if let block = try? note(answer,heading:false,target:target,hint:nil,position:.underNumber) {
                edit.blocks.append(block)
            }
        }
        let separate = placement == .belowWithRightNote
        if separate, !answer.isEmpty,
           let block = try? note(answer,heading:false,target:target,hint:item.rect(item.answerSpace,in:page),
                                 position:.afterOptions) {
            edit.blocks.append(block)
        }
        let answerPlaced = circled || !edit.blocks.isEmpty || (numbered && !edit.ink.isEmpty)
        let text = [answerPlaced ? "" : answer,reason].filter { !$0.isEmpty }.joined(separator:" · ")
        guard !text.isEmpty || answerPlaced || (!brief && !hints && item.visual != nil) else { throw TutorError() }
        var missing = [String]()
        if !brief && !hints {
            var candidate = self
            var draft = edit
            do {
                try candidate.visual(item,target:target,hint:hint,edit:&draft)
                self = candidate
                edit = draft
            } catch {
                missing.append(String(localized:"请核对图表或公式",table:"Assistant"))
            }
        }
        if !text.isEmpty {
            let label = item.id + "  " + text
            let position: Position = separate && !reason.isEmpty ? .lowerRight : .nearby
            if let block = try? note(label,heading:item.visual == "heading",target:target,hint:hint,position:position) {
                edit.blocks.append(block)
            } else {
                if !answerPlaced && !answer.isEmpty && !reason.isEmpty,
                   let compact = try? note(item.id+"  "+answer,heading:false,target:target,hint:hint) {
                    edit.blocks.append(compact)
                }
                if edit.ink.isEmpty && edit.blocks.isEmpty { throw TutorError("题旁空间不足",table:"Assistant") }
                missing.append(String(localized:"题旁空间不足",table:"Assistant")+"\n"+text)
            }
        }
        if numbered && !hints && (answerPlaced || !edit.blocks.isEmpty) {
            annotate(item,ink:ink,answer:answer,brief:brief,edit:&edit)
        }
        if !missing.isEmpty { edit.review = missing.joined(separator:"\n") }
        guard !edit.ink.isEmpty || !edit.blocks.isEmpty, !hints || !reason.isEmpty,
              edit.blocks.allSatisfy({ $0.valid && page.contains($0.canvasBounds) }),
              edit.ink.allSatisfy({ page.contains($0.renderBounds) }) else { throw TutorError() }
        return edit
    }

    mutating func memoBlock(_ memo: LiveSession.Memo, near target: CGRect) -> BoardBlock? {
        let document = scene.blocks.last { $0.kind == .pdf && !$0.continuousPDF && $0.frame.intersects(target) }
        let tag = LiveMemoTag(document:document?.id, page:document?.page,
                              equation:memo.equation.isEmpty ? nil : memo.equation, table:memo.table)
        let lines = [memo.text,memo.equation] + (memo.table ?? []).map { $0.joined(separator:" · ") }
        let content = lines.filter { !$0.isEmpty }.joined(separator:"\n")
        guard !content.isEmpty, content.utf16.count <= 16000, tag.valid else { return nil }
        let area = scene.pages.map { $0.frame($0.index(target.midY)).intersection(page) } ?? page
        guard area.width >= 44, area.height >= 44 else { return nil }
        var frame: CGRect?
        // Keep folded notes in a tidy margin rail. Never cover a printed
        // amount just because the space between two columns happens to fit.
        for size in [CGSize(width:208,height:64), CGSize(width:132,height:52), CGSize(width:44,height:44)] {
            let top = area.minY + 8, bottom = area.maxY - size.height - 8
            guard bottom >= top else { continue }
            let y = min(bottom,max(top,target.midY-size.height/2))
            for offset in [0, 1, -1, 2, -2, 3, -3, 4, -4, 5, -5, 6, -6, 7, -7, 8, -8, 9, -9, 10, -10] {
                for x in [area.maxX-size.width-8, area.minX+8] {
                    let box = CGRect(x:x,y:y+CGFloat(offset)*(size.height+8),width:size.width,height:size.height)
                    if area.contains(box), clear(box) { frame = box; break }
                }
                if frame != nil { break }
            }
            if frame != nil { break }
        }
        guard let frame else { return nil }
        return BoardBlock(id:memo.id.uuidString,kind:.text,title:"文字",frame:frame,text:content,size:15,liveMemo:tag)
    }

    /// Work in a copy until every glyph fits. Unsupported characters stay
    /// editable in the same area instead of producing partial handwriting.
    private mutating func writePlan(_ step:LiveStep,in box:CGRect,edit:inout TutorWritingEdit) throws {
        guard let plan = step.layout, clear(box), box.width >= 34, box.height >= 18,
              !step.text.isEmpty, step.text.utf16.count <= 1500 else { throw TutorError() }
        let content = plan.rule == nil ? box : box.insetBy(dx:5,dy:5)
        let font = plan.size ?? min(20,max(13,page.width/54))
        var added = [PKStroke]()
        if plan.pen != .text, step.text.count <= 180 {
            let lines = step.text.split(separator:"\n",omittingEmptySubsequences:false)
            let longest = lines.map(\.count).max() ?? 0
            let height = min(font,(content.width-6)*1.5/CGFloat(max(1,longest)),
                             (content.height-4)/(CGFloat(lines.count)*1.28-0.28))
            if height >= 13.5 {
                let pen = TutorStep(action:.handwriting,target:"new",brush:plan.pen.rawValue,
                                    color:step.inkColor,width:plan.width ?? 1.7)
                let nib = try TutorNib(pen,height:height,accent:style.accent)
                var paths = [[CGPoint]]()
                for (i,line) in lines.enumerated() where !line.isEmpty {
                    let rect = CGRect(x:content.minX+3,y:content.minY+2+CGFloat(i)*height*1.28,
                                      width:content.width-6,height:height)
                    let text = String(line).folding(options:.widthInsensitive,locale:nil)
                    guard let glyphs = try? TutorNib.write(text,in:rect,alphabet:style.alphabet) else {
                        paths.removeAll()
                        break
                    }
                    paths += glyphs
                }
                if !paths.isEmpty, paths.count <= 300,
                   let ink = try? strokes(paths,using:nib), ink.allSatisfy({ box.contains($0.renderBounds) }) {
                    added = ink
                }
            }
        }
        var label:BoardBlock?
        if added.isEmpty {
            var block = try Tutor.textBlock(step.text)
            for size in [font,max(12,font*0.88),CGFloat(12)] {
                let measured = (step.text as NSString).boundingRect(with:CGSize(width:content.width-18,height:32768),
                    options:[.usesLineFragmentOrigin,.usesFontLeading],attributes:[.font:UIFont.systemFont(ofSize:size)],context:nil)
                guard ceil(measured.height*1.12)+14 <= content.height, measured.width <= content.width-12 else { continue }
                block.frame = content
                block.size = size
                block.color = step.inkColor
                if block.valid { label = block; break }
            }
            guard label != nil else { throw TutorError() }
        }
        if let rule = plan.rule {
            let edge = box.insetBy(dx:2,dy:2)
            let origin = edge.origin
            let right = CGPoint(x:edge.maxX,y:edge.minY)
            let bottom = CGPoint(x:edge.minX,y:edge.maxY)
            let end = CGPoint(x:edge.maxX,y:edge.maxY)
            let line:[CGPoint]
            switch rule {
            case .top: line = [origin,right]
            case .left: line = [origin,bottom]
            case .bottom: line = [bottom,end]
            case .box: line = [origin,right,end,bottom,origin]
            }
            let pen = TutorStep(action:.line,target:"new",brush:plan.rulePen.rawValue,
                                color:plan.ruleColor ?? step.inkColor,width:plan.width ?? 1.3)
            let nib = try TutorNib(pen,height:box.height,accent:style.accent)
            if let frame = try? strokes([line],using:nib), frame.allSatisfy({ clear($0.renderBounds) }) {
                added.insert(contentsOf:frame,at:0)
            }
        }
        if let label { edit.blocks.append(label) }
        edit.ink += added
        occupied.append(box)
    }

    /// A free rectangle elsewhere in the exercise is not an answer slot.
    /// Check the entire strip between the quoted line and its note, including
    /// the gaps on either side. Never hunt between columns or below another row.
    private mutating func liveNote(_ step: LiveStep, at target: CGRect, limit: CGFloat) throws -> BoardBlock {
        let font = min(19,max(12,page.width/58))
        let width = min(390, page.width*0.44)
        guard width >= 92, step.text.count <= 155 else { throw TutorError() }
        let text = step.text as NSString
        let measured = text.boundingRect(with:CGSize(width:width-20,height:2048),
            options:[.usesLineFragmentOrigin,.usesFontLeading],attributes:[.font:UIFont.systemFont(ofSize:font)],context:nil)
        let size = CGSize(width:min(width,ceil(measured.width)+20),height:ceil(measured.height*1.18)+16)
        guard size.height <= font*4.4 else { throw TutorError() }
        let gutter = max(8,page.width*0.025)
        let x = max(page.minX+gutter,min(page.maxX-size.width-gutter,target.minX))
        let y = target.maxY+max(6,font*0.55)
        let candidate = CGRect(origin:CGPoint(x:x,y:y),size:size)
        guard candidate.maxY+4 < limit, clear(candidate) else { throw TutorError() }
        let strip = CGRect(x:page.minX+gutter,y:y-1,width:page.width-2*gutter,height:size.height+2)
        // Ledger rows with a wide empty central column are not blank lines.
        guard !paper.mask.occupied(strip,on:page) else { throw TutorError() }
        var block = try Tutor.textBlock(step.text)
        block.color = step.inkColor
        block.size = font
        block.frame = candidate
        guard block.valid else { throw TutorError() }
        occupied.append(candidate)
        return block
    }

    mutating func live(_ step:LiveStep, limit: CGFloat? = nil, allowEmphasis: Bool = true) -> (TutorWritingEdit, LiveSession.Memo?) {
        let item = TutorWritingAnswer(id:"Live",target:step.target ?? [])
        let hint = item.rect(step.target,in:page)
        let anchor = hint ?? CGRect(x:page.minX+page.width*0.08,y:page.minY+page.height*0.06,width:1,height:1)
        var edit = TutorWritingEdit(target:anchor)
        let printed = hint != nil && page.contains(anchor) && anchor.width < page.width*0.7 &&
            anchor.height < page.height*0.065 && paper.mask.occupied(anchor,on:page) &&
            !scene.blocks.contains { $0.kind == .recording && $0.canvasBounds.intersects(anchor) }
        if printed, allowEmphasis, scene.pages.map({ $0.frame($0.index(anchor.midY)).contains(anchor.insetBy(dx:-5,dy:-5)) }) ?? true {
            let automatic = step.layout == nil && step.mark.isEmpty && !step.quote.isEmpty && step.role != "correction"
            let action = automatic ? "highlight" : step.mark
            if action != "highlight" || (anchor.height < page.height*0.04 && anchor.width < page.width*0.48) {
                try? mark(action,target:anchor,edit:&edit,accent:step.inkColor,design:step.layout)
            }
        }
        let plot = step.figure()
        guard step.memo || !step.text.isEmpty || !step.equation.isEmpty || step.table?.isEmpty == false else {
            return (edit,nil)
        }
        if !step.memo, let plan = step.layout, step.equation.isEmpty, step.table?.isEmpty != false {
            for coordinates in plan.boxes {
                guard let rect = item.rect(coordinates,in:page) else { continue }
                var draft = self
                var output = edit
                if (try? draft.writePlan(step,in:rect,edit:&output)) != nil {
                    self = draft
                    return (output,nil)
                }
            }
        }
        let blank = hint == nil && !paper.mask.occupied(page,on:page) && occupied.isEmpty
        if !step.memo, printed || blank, step.equation.isEmpty, step.table?.isEmpty != false,
           !step.text.isEmpty, let block = try? liveNote(step,at:anchor,limit:limit ?? page.maxY) {
            edit.blocks = [block]
            return (edit,nil)
        }
        return (edit,.init(text:step.text.isEmpty ? step.say : step.text,plot:plot,equation:step.equation,table:step.table))
    }
}
