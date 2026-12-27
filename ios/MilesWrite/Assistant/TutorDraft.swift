import PencilKit
import PDFKit
import UIKit

/// Nothing in a response is executable. Resolve references against the reviewed
/// board, stage native objects, then compare with the live board at commit.
struct TutorPart {
    let step: TutorStep
    var ink = [PKStroke]()
    var objects = [BoardBlock]()
    var replaces: BoardBlock?
    var indices = [Int]()
    var region = CGRect.null
    var page: NotePages?
    var note = ""
    var changesOriginal: Bool {
        replaces != nil || !indices.isEmpty && ![.select,.copy].contains(step.action)
    }
    var bounds: CGRect {
        var box = region
        for stroke in ink { box = box.union(stroke.renderBounds) }
        for block in objects { box = box.union(block.canvasBounds) }
        return box
    }
}

struct TutorReceipt {
    let before: Board
    let after: Board
    let parts: [TutorPart]

    func restoring(_ current: Board) throws -> Board {
        var result = try TutorDraft.preserveLater(current, expected:after, replacing:before)
        // Later writing on a newly inserted page still owns that page.
        if current.drawing.strokes.count > after.drawing.strokes.count { result.pages = current.pages }
        result.center = current.center
        return result
    }
}

struct TutorDraft {
    var id: UUID
    let original: Board
    let parts: [TutorPart]
    var graph: BoardBlock? { parts.flatMap(\.objects).last { $0.mathArchive != nil } }

    static func preserveLater(_ current: Board, expected: Board, replacing: Board) throws -> Board {
        guard current.blocks == expected.blocks, current.pages == expected.pages,
              current.inkGroups == expected.inkGroups,
              BoardStore.hasPrefix(current.drawing.strokes,expected.drawing) else {
            throw TutorError("原稿已更改，请重新圈选或生成预览。", table: "Assistant")
        }
        var result = replacing
        let later = current.drawing.strokes.dropFirst(expected.drawing.strokes.count)
        if !later.isEmpty { result.drawing = PKDrawing(strokes: replacing.drawing.strokes + Array(later)) }
        return result
    }

    func result(_ current: Board, count: Int) throws -> Board {
        guard (1...parts.count).contains(count) else { throw TutorError() }
        var result = original
        var ink = original.drawing.strokes
        var removed = IndexSet()
        for part in parts.prefix(count) {
            if let pages = part.page { result.pages = pages }
            if let replaced = part.replaces {
                guard let index = result.blocks.firstIndex(of:replaced), let block = part.objects.first else { throw TutorError() }
                result.blocks[index] = block
            } else { result.blocks += part.objects }
            switch part.step.action {
            case .group,.ungroup:
                let group = UUID().uuidString
                for i in part.indices { result.inkGroups[ink[i].groupKey] = part.step.action == .group ? group : nil }
            case .select: break
            case .erase:
                for i in part.indices {
                    if part.step.box.isEmpty {
                        removed.insert(i)
                        result.inkGroups[ink[i].groupKey] = nil
                    } else {
                        let stroke = ink[i]
                        var inverse = stroke.transform.inverted()
                        let rect = CGPath(rect:part.region,transform:&inverse)
                        let mask = stroke.mask?.cgPath ?? CGPath(rect:stroke.renderBounds.insetBy(dx:-2,dy:-2),transform:&inverse)
                        let cut = mask.subtracting(rect)
                        if cut.isEmpty {
                            removed.insert(i)
                            result.inkGroups[stroke.groupKey] = nil
                        } else { ink[i].mask = UIBezierPath(cgPath:cut) }
                    }
                }
            default:
                if !part.indices.isEmpty && part.step.action != .copy {
                    guard part.indices.count == part.ink.count else { throw TutorError() }
                    for (i,stroke) in zip(part.indices,part.ink) { ink[i] = stroke }
                } else { ink += part.ink }
            }
        }
        for i in removed.reversed() { ink.remove(at:i) }
        guard result.blocks.count <= 10000 else { throw TutorError() }
        result.drawing = PKDrawing(strokes:ink)
        return try Self.preserveLater(current,expected:original,replacing:result)
    }
}

@MainActor
struct TutorPlanner {
    let base: Board
    let focus: TutorFocus?
    let catalog: TutorCatalog
    let capture: CGRect?
    let previous: TutorReceipt?
    let source: BoardBlock?
    let alphabet: [String:[[CGPoint]]]
    let accent: String
    private var scanned = [String:[String:[CGRect]]]()
    private var pages: NotePages?
    private var sheet: Int
    private var occupied: [CGRect]
    private var cursor: CGPoint
    private var illustration: CGRect?
    private var serial = 0
    private let epoch = Date()
    private var transformed = [Int:PKStroke]()
    private var erased = IndexSet()

    init(base: Board, focus: TutorFocus?, catalog: TutorCatalog, capture: CGRect?,
         previous: TutorReceipt?, source: BoardBlock?, alphabet: [String:[[CGPoint]]], accent: String) {
        self.base = base
        self.focus = focus
        self.catalog = catalog
        self.capture = capture
        self.previous = previous
        self.source = source
        self.alphabet = alphabet
        self.accent = accent
        pages = base.pages
        sheet = base.pages?.index(focus?.ink.bounds.midY ?? base.center.y) ?? 0
        // Only paged paper has a top-left corner. free(_:) applies the sheet
        // margins after choosing the page, in that page's world coordinates.
        cursor = CGPoint(x:base.center.x-250,y:focus.map { $0.ink.bounds.maxY+24 } ?? base.center.y-140)
        occupied = base.blocks.map(\.canvasBounds) + base.drawing.strokes.map(\.renderBounds)
    }

    private mutating func tick() throws -> Date {
        serial += 1
        guard serial <= 1800 else { throw TutorError("请减少一次板书的内容。", table: "Assistant") }
        return epoch.addingTimeInterval(-Double(2000-serial)/100000)
    }

    private mutating func appendSheet() throws {
        guard var next = pages, next.sheets.count < NotePages.limit else { throw TutorError("请在分页笔记中添加新页。", table: "Assistant") }
        illustration = nil
        sheet = next.sheets.count
        next.sheets.append(NotePages.Sheet(pattern:next.pattern(sheet)))
        cursor = next.frame(sheet).insetBy(dx:32,dy:32).origin
        pages = next
    }

    private mutating func free(_ size: CGSize) throws -> CGRect {
        guard size.height <= 1010, size.width <= 700 else { throw TutorError("请减少一次板书的内容。", table: "Assistant") }
        for pass in 0...2 {
            let paper = pages?.frame(sheet).insetBy(dx:24,dy:24)
            var box = CGRect(origin:cursor,size:size)
            if let paper {
                box.origin.x = min(max(paper.minX,box.minX),paper.maxX-size.width)
                box.origin.y = max(paper.minY,box.minY)
                if pass == 1 { box.origin.y = paper.minY }
            }
            for _ in 0..<96 {
                if let paper, !paper.contains(box) { break }
                if let obstacle = occupied.first(where:{ $0.intersects(box.insetBy(dx:-12,dy:-12)) }) {
                    box.origin.y = obstacle.maxY+18
                    continue
                }
                cursor.y = box.maxY+24
                if let p = pages, sheet == p.sheets.count { try appendSheet(); cursor.y = box.maxY+24 }
                return box
            }
            if pages == nil { cursor.x += size.width+32 }
            else if pass == 1 { try appendSheet() }
        }
        throw TutorError("请先留出一块空白区域。", table: "Assistant")
    }

    private func selection(_ target: String) throws -> PKDrawing {
        if target.hasPrefix("last:"), let index = Int(target.dropFirst(5)), let receipt = previous,
           receipt.parts.indices.contains(index-1), !receipt.parts[index-1].ink.isEmpty {
            return PKDrawing(strokes:receipt.parts[index-1].ink)
        }
        guard let focus, focus.ink.strokes.count <= 2500 else { throw TutorError("请先用套索圈选要处理的笔迹。", table: "Assistant") }
        if target == "selection" { return focus.ink }
        if target.hasPrefix("row:"), let number = Int(target.dropFirst(4)), focus.rows.indices.contains(number-1) {
            let row = InkArrangement(focus.ink,groups:[:]).rows[number-1]
            return PKDrawing(strokes:row.ids.sorted().map { focus.ink.strokes[$0] })
        }
        throw TutorError("请先用套索圈选要处理的笔迹。", table: "Assistant")
    }

    private func indices(for ink: PKDrawing) throws -> [Int] {
        let keys = Set(ink.strokes.map(\.groupKey))
        let all = base.drawing.strokes
        let ids = all.indices.filter { keys.contains(all[$0].groupKey) }
        guard ids.count == ink.strokes.count, keys.count == ids.count,
              BoardStore.hasPrefix(ids.map { all[$0] }, ink), !ids.contains(where:erased.contains)
        else { throw TutorError("原稿已更改，请重新圈选或生成预览。", table: "Assistant") }
        return ids
    }

    private mutating func edit(_ step: TutorStep) throws -> TutorPart {
        var part = TutorPart(step:step)
        let ids = try indices(for:selection(step.target))
        let old = PKDrawing(strokes:ids.map { transformed[$0] ?? base.drawing.strokes[$0] })
        let b = old.bounds
        guard !ids.isEmpty, !b.isEmpty, step.box.isEmpty || step.action == .erase else { throw TutorError() }
        part.indices = ids
        part.region = step.rect(in:b)
        let arrangement = InkArrangement(old,groups:base.inkGroups)
        switch step.action {
        case .select,.group,.ungroup: return part
        case .erase:
            for i in ids { erased.insert(i) }
            return part
        case .align: part.ink = arrangement.arranged(.lines,factor:1).strokes
        case .spacing: part.ink = arrangement.arranged(.spacing,factor:min(4,max(0.25,CGFloat(Double(step.value) ?? 1)))).strokes
        case .table: part.ink = arrangement.arranged(.table,factor:1).strokes
        case .straighten: part.ink = arrangement.arranged(.geometry,factor:1).strokes
        case .snap: part.ink = arrangement.arranged(.arrows,factor:1).strokes
        case .recolor:
            guard let tint = step.color.tutorColor else { throw TutorError() }
            part.ink = old.strokes.map { stroke in
                var s = stroke
                s.ink = PKInk(s.ink.inkType,color:tint)
                return s
            }
        default:
            let transform: CGAffineTransform
            if step.action == .move || step.action == .copy {
                let delta = step.value.isEmpty && step.action == .copy ? [20.0,20.0] :
                    try JSONDecoder().decode([Double].self,from:Data(step.value.utf8))
                guard delta.count == 2, delta.allSatisfy({ abs($0) <= 8192 }) else { throw TutorError() }
                transform = CGAffineTransform(translationX:delta[0],y:delta[1])
            } else {
                guard let n = Double(step.value), n.isFinite, abs(n) <= 360,
                      step.action == .rotate || step.action == .scale && (0.1...10).contains(n) else { throw TutorError() }
                let change = step.action == .rotate ? CGAffineTransform(rotationAngle:n * .pi/180) : CGAffineTransform(scaleX:n,y:n)
                transform = CGAffineTransform(translationX:-b.midX,y:-b.midY).concatenating(change)
                    .concatenating(CGAffineTransform(translationX:b.midX,y:b.midY))
            }
            for var s in old.strokes {
                s.transform = s.transform.concatenating(transform)
                if step.action == .copy {
                    let path = PKStrokePath(controlPoints:Array(s.path),creationDate:try tick())
                    s = PKStroke(ink:s.ink,path:path,transform:s.transform,mask:s.mask,randomSeed:s.randomSeed)
                }
                part.ink.append(s)
            }
        }
        if step.action != .copy {
            for (i,s) in zip(ids,part.ink) { transformed[i] = s }
        }
        return part
    }

    private func reference(_ step: TutorStep) throws -> BoardBlock {
        let numbers = step.target.split(separator:":").dropFirst().compactMap { Int($0) }
        guard let ref = numbers.first, catalog.items.indices.contains(ref-1) else { throw TutorError() }
        let item = catalog.items[ref-1]
        guard base.blocks.contains(item), catalog.references.contains(where: {
            $0.blockID == item.id && (numbers.count == 1 || $0.page == numbers[1]-1)
        }) else { throw TutorError("请先读取目标页，再进行标注。", table: "Assistant") }
        return item
    }

    mutating func readScans(for steps: [TutorStep]) async throws {
        for step in steps where step.valid && step.target.hasPrefix("pdf:") && !step.value.isEmpty && scanned[step.target] == nil {
            guard scanned.count < 2 else { break }
            let item = try reference(step)
            guard item.kind == .pdf, let data = item.data, let page = Int(step.target.split(separator:":").last ?? "") else { continue }
            scanned[step.target] = (try? await BoardSearchIndex.tutorLines(data,page:page-1)) ?? [:]
            try Task.checkCancellation()
        }
    }

    private func pdf(_ step: TutorStep) throws -> ([CGRect],CGAffineTransform) {
        let file = try reference(step)
        guard file.kind == .pdf, let number = Int(step.target.split(separator:":").last ?? ""), number > 0,
              let layout = Documents.tutorPDFLayout(page: number - 1, in: file),
              let page = layout.document.page(at: number - 1) else { throw TutorError("请先打开要标注的原页。", table: "Assistant") }
        defer { withExtendedLifetime(layout.document) {} }
        let map = layout.toWorld
        let rect = CGRect(origin:.zero,size:Documents.pageSize(page))
        guard rect.width > 0, rect.height > 0, rect.width <= 32768, rect.height <= 32768 else { throw TutorError() }
        let quoteActions: Set<TutorStep.Action> = [.highlight,.circle,.underline,.double,.dash,.wave,.rectangle]
        if !step.box.isEmpty && (!quoteActions.contains(step.action) || step.value.tutorTrim.isEmpty) {
            return ([step.rect(in:rect)],map)
        }
        guard quoteActions.contains(step.action) else { throw TutorError("请先读取目标页，再进行标注。", table: "Assistant") }
        let quote = step.value.tutorTrim
        if !quote.isEmpty, let matches = scanned[step.target]?[quote], matches.count == 1 {
            return (matches,map)
        }
        guard !quote.isEmpty, let text = page.string as NSString?, let ref = page.pageRef else { throw TutorError("找不到唯一原文，请圈选原文或指定区域。", table: "Assistant") }
        let match = text.range(of:quote)
        guard match.location != NSNotFound, match == text.range(of:quote,options:.backwards),
              let selected = page.selection(for:match) else { throw TutorError("找不到唯一原文，请圈选原文或指定区域。", table: "Assistant") }
        let screen = ref.getDrawingTransform(.cropBox,rect:rect,rotate:0,preserveAspectRatio:true)
            .concatenating(CGAffineTransform(a:1,b:0,c:0,d:-1,tx:0,ty:rect.height))
        let boxes = selected.selectionsByLine().map { $0.bounds(for:page).applying(screen).intersection(rect) }
        guard (1...40).contains(boxes.count), boxes.allSatisfy({ !$0.isEmpty }) else { throw TutorError() }
        return (boxes,map)
    }

    private mutating func anchor(_ step: TutorStep, size: CGSize) throws -> CGRect {
        let rect: CGRect
        switch step.target {
        case "new":
            if step.box.isEmpty { rect = try free(size) }
            else {
                if illustration == nil { illustration = try free(CGSize(width:640,height:440)) }
                guard let illustration else { throw TutorError() }
                rect = illustration
            }
        case "view":
            guard let capture, !step.box.isEmpty else { throw TutorError() }
            rect = capture
        default:
            if step.target.hasPrefix("pdf:") {
                // Text, sheets and diagrams also support boxes on a reviewed PDF.
                // Never fall through to an unrelated ink-selection request.
                guard !step.box.isEmpty else { throw TutorError("找不到唯一原文，请圈选原文或指定区域。", table: "Assistant") }
                let (boxes, map) = try pdf(step)
                guard let box = boxes.first, map.b == 0, map.c == 0 else { throw TutorError() }
                return box.applying(map)
            } else if step.target.hasPrefix("object:") { rect = try reference(step).canvasBounds }
            else if step.target.hasPrefix("last:"), let i = Int(step.target.dropFirst(5)), let previous,
                    previous.parts.indices.contains(i-1) { rect = previous.parts[i-1].bounds }
            else {
                let ink = try selection(step.target)
                let ids = try indices(for:ink)
                rect = PKDrawing(strokes:ids.map { transformed[$0] ?? base.drawing.strokes[$0] }).bounds
            }
        }
        let result = step.rect(in:rect)
        guard !result.isEmpty, result.width <= 12000, result.height <= 12000 else { throw TutorError() }
        return result
    }

    private mutating func make(_ step: TutorStep, seed: MathGraph, revise: Bool) throws -> TutorPart {
        var part = TutorPart(step:step)
        switch step.action {
        case .newPage:
            try appendSheet()
            part.region = pages!.frame(sheet).insetBy(dx:32,dy:32)
        case .move,.scale,.rotate,.copy,.group,.ungroup,.select,.align,.spacing,.table,.straighten,.snap,.recolor,.erase:
            return try edit(step)
        case .flow,.mindmap,.timeline,.chart:
            let layout = try TutorDiagramLayout(step)
            let rect = try anchor(step,size:layout.size)
            let diagram = try layout.render(in:rect)
            part.objects = diagram.blocks
            let nib = try TutorNib(step,height:3,accent:accent)
            for path in diagram.lines { part.ink.append(try nib.stroke(path,date:tick())) }
        case .text,.sheet,.graph,.flashcard:
            var block: BoardBlock
            switch step.action {
            case .graph:
                let (graph,note) = try GraphProposal.read(step.value,base:seed)
                part.note = note
                if revise, let source, source.mathGraph != nil, base.blocks.contains(source) {
                    part.replaces = source
                    part.objects = [try graph.block(source)]
                    return part
                }
                block = try graph.block(BoardBlock(kind:.image,frame:CGRect(x:0,y:0,width:510,height:340)))
            case .sheet:
                let rows = try JSONSerialization.jsonObject(with:Data(step.value.utf8))
                block = try Tutor.output(["place":false,"kind":"sheet","title":String(localized:"表格"),"rows":rows],previous:nil)
            case .flashcard:
                let lines = step.value.split(separator:"\n",maxSplits:1).map(String.init)
                guard lines.count == 2 else { throw TutorError() }
                let args = try JSONEncoder().encode(lines)
                let program = "root = Flashcard(" + String(decoding:args.dropFirst().dropLast(),as:UTF8.self) + ")"
                guard TutorExercise.parse(program) != nil else { throw TutorError() }
                block = try Tutor.textBlock(lines[0])
                block.exerciseCode = program
                block.frame.size = CGSize(width:400,height:300)
            default:
                block = try Tutor.textBlock(step.value)
                if step.color != "auto" { block.color = step.color }
            }
            block.frame = try anchor(step,size:block.frame.size)
            guard block.frame.width >= 32, block.frame.height >= 24 else { throw TutorError() }
            part.objects = [block]
        default:
            let nib = try TutorNib(step,height:24,accent:accent)
            let boxes: [CGRect], map: CGAffineTransform
            if step.target.hasPrefix("pdf:") {
                (boxes,map) = try pdf(step)
                if scanned[step.target]?[step.value.tutorTrim] != nil {
                    part.note = String(localized:"扫描页按本机识别结果定位，请核对标注。", table: "Assistant")
                }
            }
            else {
                let tall = [.rectangle,.triangle,.circle,.path,.brace].contains(step.action)
                boxes = [try anchor(step,size:CGSize(width:tall ? 260 : 420,height:tall ? 156 : 46))]
                map = .identity
            }
            for box in boxes {
                let pen = step.action == .highlight ? try TutorNib(step,height:box.height,accent:accent) : nib
                let lines: [[CGPoint]]
                do { lines = try pen.lines(box,alphabet:alphabet) }
                catch where step.action == .handwriting && step.target == "new" {
                    var text = try Tutor.textBlock(step.value)
                    text.frame = box
                    part.objects = [text]
                    part.note = String(localized:"该字符没有书写样本，已保留可编辑文字。", table: "Assistant")
                    break
                }
                for line in lines {
                    var stroke = try pen.stroke(line,date:tick())
                    stroke.transform = map
                    part.ink.append(stroke)
                }
            }
        }
        return part
    }

    mutating func build(id: UUID, steps: [TutorStep], seed: MathGraph, revise: Bool) throws -> TutorDraft {
        guard (1...24).contains(steps.count), steps.allSatisfy(\.valid) else { throw TutorError() }
        var parts = [TutorPart]()
        var graphs = 0
        var points = 0
        for step in steps {
            if step.action == .graph { graphs += 1 }
            guard graphs <= 4 else { throw TutorError("请减少一次板书的内容。", table: "Assistant") }
            var part = try make(step,seed:seed,revise:revise && steps.count == 1)
            points += part.ink.reduce(0) { $0 + $1.path.count }
            guard points <= 160000 else { throw TutorError("请减少一次板书的内容。", table: "Assistant") }
            let box = part.bounds
            guard part.objects.allSatisfy(\.valid), !box.isEmpty,
                  box.minX > -1e8, box.minY > -1e8, box.maxX < 1e8, box.maxY < 1e8 else {
                throw TutorError("请先留出一块空白区域。", table: "Assistant")
            }
            if let paper = pages {
                guard box.minX >= 0, box.minY >= 0 else { throw TutorError("请先留出一块空白区域。", table: "Assistant") }
                for b in part.objects.map(\.canvasBounds) + part.ink.map(\.renderBounds) {
                    let index = paper.index(b.midY)
                    guard paper.frame(index).contains(b) else { throw TutorError("请先留出一块空白区域。", table: "Assistant") }
                    if index == paper.sheets.count { try appendSheet() }
                }
            }
            part.page = pages
            if step.action != .newPage { occupied.append(box) }
            parts.append(part)
        }
        return TutorDraft(id:id,original:base,parts:parts)
    }
}
