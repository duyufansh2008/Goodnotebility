import PencilKit
import SwiftUI

/// A lasso capture is immutable. The same strokes drive the preview, OCR, and placement.
struct TutorFocus: Identifiable {
    let id = UUID()
    let ink: PKDrawing
    let selectionImage: UIImage
    let rows: [CGRect]
    var paperImage: UIImage?
    var paperRect: CGRect?
    var formula = ""
    var image: UIImage { paperImage ?? selectionImage }
    var includesPaper: Bool { paperImage != nil }

    @MainActor init?(_ drawing: PKDrawing) {
        let box = drawing.bounds.insetBy(dx: -12, dy: -12)
        guard !drawing.strokes.isEmpty, !box.isEmpty, box.width.isFinite, box.height.isFinite else { return nil }
        ink = drawing
        rows = drawing.strokes.count <= 2500 ? InkArrangement(drawing, groups: [:]).rows.map(\.box) : []
        let scale = min(4, 1200 / max(box.width, box.height))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let rect = CGRect(origin: .zero, size: CGSize(width: box.width * scale, height: box.height * scale))
        selectionImage = UIGraphicsImageRenderer(size: rect.size, format: format).image { renderer in
            UIColor.white.setFill()
            renderer.fill(rect)
            UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                drawing.image(from: box, scale: scale).draw(in: rect)
            }
        }
    }

    // Ordered extents only. No raw Pencil samples, pressure, timestamps or device identifiers.
    static func describe(_ ink: PKDrawing, within viewport: CGRect) -> String {
        guard !viewport.isEmpty, viewport.width.isFinite, viewport.height.isFinite else { return "" }
        var boxes = [String]()
        for stroke in ink.strokes.reversed() {
            let frame = stroke.renderBounds.intersection(viewport)
            guard !frame.isEmpty else { continue }
            let values = [(frame.minX - viewport.minX) / viewport.width, (frame.minY - viewport.minY) / viewport.height,
                          frame.width / viewport.width, frame.height / viewport.height]
            guard values.allSatisfy({ $0.isFinite && (0...1.01).contains($0) }) else { continue }
            boxes.append(values.map { String(Int(($0 * 1000).rounded())) }.joined(separator: ","))
            if boxes.count == 64 { break }
        }
        guard !boxes.isEmpty else { return "" }
        return "笔顺（由早到晚，左上角为原点，x,y,宽,高，千分比）\n" + boxes.reversed().joined(separator: " ")
    }
}

struct TutorNote: Codable, Identifiable, Equatable {
    let id: UUID
    let provider: String
    let text: String
}

extension TutorThread {
    func notes(for provider: String) -> [TutorNote] {
        (lessonNotes ?? []).filter { $0.provider == provider }
    }

    mutating func remember(_ text: String, provider: String) throws {
        let value = text.tutorTrim.tutorLimit(360)
        guard !value.isEmpty, TutorWorkspace.safe(value) else { throw TutorError("请先移除敏感信息") }
        var notes = lessonNotes ?? []
        guard !notes.contains(where: { $0.provider == provider && $0.text == value }) else { return }
        guard notes.count < 40 else { throw TutorError("请先清理旧的学习笔记") }
        notes.append(TutorNote(id: UUID(), provider: provider, text: value))
        lessonNotes = notes
    }

    func study(provider: String, question: String, ink: String, recognized: String) -> String {
        let terms = TutorWorkspace.terms(question)
        let ranked = notes(for: provider).reversed().map { note -> (Int, TutorNote) in
            let folded = BoardSearchIndex.fold(note.text)
            return (terms.filter { folded.contains($0) }.count, note)
        }.sorted { $0.0 > $1.0 }
        let memory = ranked.filter { $0.0 > 0 }.prefix(6).map { "学习笔记 · " + $0.1.text }
        return ([ink, recognized] + memory).filter { !$0.isEmpty }.joined(separator: "\n").tutorLimit(6000)
    }
}

struct TutorNotesView: View {
    let provider: String
    @State var thread: TutorThread
    @State var draft: String
    let save: (TutorThread) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var error = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("知识点、错因或讲解偏好", text: $draft, axis: .vertical).lineLimit(2...6)
                    Text("\(draft.utf16.count) / 360").font(.caption).foregroundStyle(.secondary)
                    if !error.isEmpty { Text(verbatim: error).foregroundStyle(.red) }
                } footer: {
                    Text("仅用于本画板的当前对话和模型配置。每次提问会附带最多六条相关笔记，左滑即可删除。")
                }
                Section("已记住") {
                    let notes = thread.notes(for: provider)
                    ForEach(notes) { note in Text(verbatim: note.text) }
                        .onDelete { offsets in
                            let ids = Set(offsets.map { notes[$0].id })
                            thread.lessonNotes?.removeAll { ids.contains($0.id) }
                        }
                }
            }
            .navigationTitle("学习笔记").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        do {
                            if !draft.tutorTrim.isEmpty { try thread.remember(draft, provider: provider) }
                            save(thread)
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }.disabled(draft.utf16.count > 360)
                }
            }
        }
    }
}

struct TutorReview: Identifiable {
    let id = UUID()
    let destination: String
    let excerpts: [TutorExcerpt]
    let items: [BoardBlock]
    let resume: CheckedContinuation<Set<String>?, Never>
    var memory: String = ""
    var attachments: Int = 0
}

struct TutorReviewView: View {
    let review: TutorReview
    let finish: (Set<String>?) -> Void
    @State private var excluded = Set<String>()
    @State private var allowedAudio = Set<String>()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(verbatim: review.destination)
                } header: { Text("本次发送到") } footer: {
                    Text("只发送勾选的目录和需要的资料。录音默认只显示名称，另行允许才能读取转写，音频始终留在本机。")
                    Text("本次还可读取 \(max(0, 2 - review.attachments)) 项资料")
                }
                if !review.memory.isEmpty {
                    Section("个人记忆与学习笔记") {
                        row("@context", title: String(localized: "附带以下内容"), detail: review.memory)
                    }
                }
                if !review.excerpts.isEmpty {
                    Section("检索摘录") {
                        ForEach(review.excerpts) { entry in
                            row(entry.id, title: entry.label, detail: entry.text)
                        }
                    }
                }
                if !review.items.isEmpty {
                    Section("允许模型按需查看") {
                        ForEach(review.items) { item in
                            row(item.id, title: item.title.isEmpty ? String(item.text.prefix(48)) : item.title,
                                detail: item.kind.rawValue + (item.supportsMarkup ? " · " + String(Documents.pageCount(item)) : ""))
                            if item.kind == .recording, !excluded.contains(item.id), item.recording?.transcript.isEmpty == false {
                                Toggle("允许查阅这段转写", isOn: Binding(get: { allowedAudio.contains(item.id) }, set: { enabled in
                                    if enabled { allowedAudio.insert(item.id) } else { allowedAudio.remove(item.id) }
                                }))
                            }
                        }
                    }
                }
            }
            .navigationTitle("核对资料").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { finish(nil) } }
                ToolbarItem(placement: .confirmationAction) { Button("发送") {
                        let locked = review.items.filter { $0.kind == .recording && !allowedAudio.contains($0.id) }
                        finish(excluded.union(locked.map { "@audio." + $0.id }))
                    } }
            }
        }
    }

    private func row(_ id: String, title: String, detail: String) -> some View {
        Button {
            if !excluded.insert(id).inserted { excluded.remove(id) }
        } label: {
            HStack(alignment: .top) {
                Image(systemName: excluded.contains(id) ? "circle" : "checkmark.circle.fill")
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: title).font(.headline)
                    Text(verbatim: detail).font(.callout).foregroundStyle(.secondary)
                }
            }.frame(minHeight: 44)
        }.accessibilityAddTraits(excluded.contains(id) ? [] : .isSelected)
    }
}

/// Managed replies already contain paths. Direct providers can only choose
/// data for the same three fixed layouts. Never accept arbitrary drawing code.
struct TutorDiagram: Codable, Equatable {
    struct Line: Codable, Equatable {
        var color: String
        var points: [[Double]]
    }
    struct Label: Codable, Equatable {
        var x: Double
        var y: Double
        var text: String
    }
    var lines: [Line] = []
    var labels: [Label] = []
    var plot: TutorPlot? = nil

    var valid: Bool {
        (plot?.valid ?? true) && (1...100).contains(lines.count) && labels.count <= 80 && lines.allSatisfy { line in
            line.color.tutorColor != nil && (2...160).contains(line.points.count) && line.points.allSatisfy {
                $0.count == 2 && (0...640).contains($0[0]) && (0...400).contains($0[1])
            }
        } && labels.allSatisfy {
            (0...640).contains($0.x) && (0...400).contains($0.y) && $0.text.utf16.count <= 100
        }
    }

    static func template(_ data: TutorJSON) throws -> TutorDiagram {
        var result = TutorDiagram()
        func line(_ points: [[Double]], _ color: String = "#2563eb") {
            result.lines.append(Line(color: color, points: points))
        }
        func label(_ value: Any?, _ x: Double, _ y: Double, _ limit: Int) throws {
            guard let text = value as? String, !text.tutorTrim.isEmpty, text.utf16.count <= limit,
                  text.rangeOfCharacter(from: .controlCharacters) == nil else { throw TutorError() }
            result.labels.append(Label(x: x, y: y, text: text))
        }
        switch data["layout"] as? String {
        case "geometry":
            switch data["shape"] as? String {
            case "triangle": line([[164,302],[320,87],[476,302],[164,302]])
            case "rectangle": line([[182,109],[458,109],[458,299],[182,299],[182,109]])
            case "circle":
                let points: [[Double]] = (0...64).map { i in
                    let angle = Double(i) * Double.pi / 32
                    return [320 + 112 * cos(angle), 200 + 112 * sin(angle)]
                }
                line(points)
            default: throw TutorError()
            }
            try label(data["label"], 172, 355, 64)
        case "line":
            guard let values = data["values"] as? [Double], (2...24).contains(values.count),
                  values.allSatisfy({ $0.isFinite && abs($0) <= 1e9 }),
                  let low = values.min(), let high = values.max() else { throw TutorError() }
            line([[56,318],[584,318]], "#334155")
            line([[56,318],[56,58]], "#334155")
            var points = [[Double]]()
            for (i, value) in values.enumerated() {
                let x = 56 + 528 * Double(i) / Double(values.count - 1)
                let y = low == high ? 195 : 306 - 222 * (value - low) / (high - low)
                points.append([x, y])
            }
            line(points)
            try label(data["xLabel"], 440, 350, 32)
            try label(data["yLabel"], 56, 34, 32)
            try label(String(format: "%.5g", high), 62, low == high ? 179 : 72, 32)
            if low != high { try label(String(format: "%.5g", low), 62, 290, 32) }
        case "flow":
            guard let steps = data["steps"] as? [String], (2...5).contains(steps.count) else { throw TutorError() }
            for (i, step) in steps.enumerated() {
                let y = Double(34 + 69 * i)
                line([[139,y],[501,y],[501,y+43],[139,y+43],[139,y]])
                try label(step, 157, y + 22, 40)
                if i < steps.count - 1 {
                    line([[320,y+43],[320,y+67],[314,y+60],[320,y+67],[326,y+60]], "#334155")
                }
            }
        default: throw TutorError()
        }
        return result
    }

    @MainActor func elements(at origin: CGPoint) throws -> (ink: [PKStroke], captions: [BoardBlock]) {
        guard (1...100).contains(lines.count), labels.count <= 80 else { throw TutorError() }
        let created = Date()
        let ink = try lines.enumerated().map { index, line -> PKStroke in
            guard let color = line.color.tutorColor, (2...160).contains(line.points.count) else { throw TutorError() }
            var samples = [PKStrokePoint]()
            for point in line.points {
                guard point.count == 2, (0...640).contains(point[0]), (0...400).contains(point[1]) else { throw TutorError() }
                let location = CGPoint(x: origin.x + point[0], y: origin.y + point[1])
                // Repeated knots keep PencilKit's cubic spline from rounding figure corners.
                for _ in 0..<3 {
                    samples.append(PKStrokePoint(location: location, timeOffset: Double(samples.count) / 120,
                                                 size: CGSize(width: 2, height: 2), opacity: 1,
                                                 force: 1, azimuth: 0, altitude: .pi / 2))
                }
            }
            return PKStroke(ink: PKInk(.pen, color: color), path: PKStrokePath(controlPoints: samples, creationDate: created.addingTimeInterval(Double(index) / 1000)))
        }
        let captions = try labels.map { label -> BoardBlock in
            guard (0...640).contains(label.x), (0...400).contains(label.y), label.text.utf16.count <= 100 else { throw TutorError() }
            var item = try Tutor.textBlock(label.text)
            item.size = 15
            let width = (label.text as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 15)]).width
            let x = max(3, min(637 - width, label.x)), y = max(0, min(380, label.y - 10))
            item.frame = CGRect(x: origin.x + x - 6, y: origin.y + y - 6,
                                width: min(640, max(44, width + 28)), height: width > 610 ? 72 : 36)
            guard item.valid else { throw TutorError() }
            return item
        }
        return (ink, captions)
    }
}

extension CanvasController {
    private func lessonFrame(_ size: CGSize, beside anchor: CGRect?) -> CGRect {
        let center = boardCenter
        let box = anchor ?? CGRect(origin: center, size: .zero)
        var target = CGRect(x: box.maxX + 28, y: box.minY, width: size.width, height: size.height)
        if anchor == nil { target.origin = CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2) }
        else if target.maxX > visible.maxX {
            target.origin = CGPoint(x: box.minX, y: box.maxY + 28)
        }
        if anchor != nil {
            for _ in 0..<12 {
                guard let obstacle = blocks.first(where: { $0.frame.intersects(target) && !$0.frame.contains(box) }) else { break }
                target.origin.y = obstacle.frame.maxY + 16
            }
        }
        return target
    }

    func addLesson(_ item: BoardBlock, beside anchor: CGRect?) {
        var block = item
        block.frame = lessonFrame(item.frame.size, beside: anchor)
        apply(block, centerNew: false)
        if !visible.intersects(block.frame) { go(to: CGPoint(x: block.frame.midX, y: block.frame.midY)) }
    }

    func annotateLesson(_ item: BoardBlock, around anchor: CGRect) throws {
        guard !anchor.isEmpty, anchor.width < 32768, anchor.height < 32768,
              drawing.strokes.contains(where: { $0.renderBounds.intersects(anchor) })
        else { throw TutorError("圈选内容已移走，请重新圈选") }
        let frame = anchor.insetBy(dx: -9, dy: -9)
        let points = (0...64).map { index -> PKStrokePoint in
            let angle = CGFloat(index) * .pi / 32
            let point = CGPoint(x: frame.midX + frame.width * 0.56 * cos(angle),
                                y: frame.midY + frame.height * 0.56 * sin(angle))
            return PKStrokePoint(location: point, timeOffset: Double(index) / 120,
                                 size: CGSize(width: 2.5, height: 2.5), opacity: 1,
                                 force: 1, azimuth: 0, altitude: .pi / 2)
        }
        let stroke = PKStroke(ink: PKInk(.pen, color: .systemRed),
                              path: PKStrokePath(controlPoints: points, creationDate: Date()))
        undoManager?.beginUndoGrouping()
        defer { undoManager?.endUndoGrouping() }
        replaceInk(PKDrawing(strokes: drawing.strokes + [stroke]))
        addLesson(item, beside: frame)
    }

    func splitDiagram(_ item: BoardBlock) throws {
        guard let diagram = item.diagram, item.valid, blocks.contains(item) else { throw TutorError() }
        let parts = try diagram.elements(at: .zero)
        let scale = item.frame.width / 640
        let transform = CGAffineTransform(translationX: item.frame.midX, y: item.frame.midY)
            .rotated(by: item.rotation).scaledBy(x: scale, y: item.frame.height / 400)
            .translatedBy(x: -320, y: -200)
        let ink = PKDrawing(strokes: parts.ink).transformed(using: transform)
        let labels = try parts.captions.map { label in
            var copy = label
            // BlockContent always insets a label by six points, even for a
            // tiny diagram. Transform the text origin, then restore that inset.
            let origin = CGPoint(x: label.frame.minX + 6, y: label.frame.minY + 6).applying(transform)
            copy.size = min(512, max(1, label.size * scale))
            let width = max(32, (label.frame.width - 12) * scale + 12)
            let text = TutorTextRenderer(source: copy.text, size: copy.size, color: .black).attributedText()
            let bounds = text.boundingRect(with: CGSize(width: width - 12, height: 32768),
                                           options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            let height = max((label.frame.height - 12) * scale, ceil(bounds.height) + 2) + 12
            copy.frame.size = CGSize(width: width, height: height)
            copy.rotation = item.rotation
            let delta = CGPoint(x: width / 2 - 6, y: height / 2 - 6)
                .applying(CGAffineTransform(rotationAngle: item.rotation))
            copy.center(at: CGPoint(x: origin.x + delta.x, y: origin.y + delta.y))
            guard copy.valid else { throw TutorError() }
            return copy
        }
        undoManager?.beginUndoGrouping()
        defer { undoManager?.endUndoGrouping() }
        change(item.id, to: nil, drawing: PKDrawing(strokes: drawing.strokes + ink.strokes))
        for label in labels { change(label.id, to: label) }
    }
}

extension TutorTurn {
    @MainActor func boardItem() throws -> BoardBlock {
        var item = try output ?? Tutor.lessonBlock(answer)
        item.id = UUID().uuidString
        if let diagram {
            item.diagram = diagram
            guard item.valid else { throw TutorError() }
        }
        return item
    }
}
