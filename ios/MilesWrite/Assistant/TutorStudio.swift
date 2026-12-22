import SwiftUI
import PencilKit

/// Keep the answer readable without requiring a new model tool. Only structured
/// Markdown tables and supported exercises become special editable objects.
enum TutorHandout {
    private static func table(_ source: [String]) -> BoardBlock? {
        guard (3...61).contains(source.count), !source.contains(where: { $0.contains("\\|") }) else { return nil }
        let cells = source.map { line in
            line.dropFirst().dropLast().split(separator: "|", omittingEmptySubsequences: false).map { String($0).tutorTrim }
        }
        let count = cells[0].count
        guard (1...12).contains(count), cells.allSatisfy({ $0.count == count }),
              cells[1].allSatisfy({ $0.range(of: #"^:?-{3,}:?$"#, options: .regularExpression) != nil }) else { return nil }
        var rows = [[Any]]()
        for (index, row) in cells.enumerated() where index != 1 {
            rows.append(row.map { value -> Any in
                if index > 1, let number = Double(value), number.isFinite, value.utf8.count <= 15,
                   value.first != "0" || value == "0" || value.hasPrefix("0.") { return number }
                return value
            })
        }
        return try? Tutor.output(["kind": "sheet", "place": false, "title": String(localized: "讲义表格", table: "Assistant"), "rows": rows], previous: nil)
    }

    @MainActor static func parts(_ answer: String, output: BoardBlock?, diagram: TutorDiagram?) throws -> [BoardBlock] {
        guard answer.utf16.count <= 64_000 else { throw TutorError() }
        let split = TutorAnswer.split(answer)
        let exercise = split.code.flatMap { TutorExercise.parse($0) } != nil
        let text = exercise ? split.body : answer
        let lines = text.components(separatedBy: "\n")
        var result = [BoardBlock]()
        var buffer = [String]()
        var length = 0
        func flush() throws {
            let content = buffer.joined(separator: "\n").tutorTrim
            buffer.removeAll(keepingCapacity: true)
            length = 0
            guard !content.isEmpty else { return }
            var block = try Tutor.textBlock(content)
            if content.hasPrefix("# "), !content.contains("\n") {
                block.size = 28
                block.frame.size.height = max(block.frame.height * 1.4, 68)
            }
            result.append(block)
        }
        var i = 0
        var fence = false
        while i < lines.count {
            let line = lines[i], trimmed = line.tutorTrim
            guard result.count < 40 else { throw TutorError("讲义过长，请分段加入。", table: "Assistant") }
            if trimmed.hasPrefix(String(repeating: "\u{60}", count: 3)) { fence.toggle() }
            if !fence, trimmed.hasPrefix("|"), trimmed.hasSuffix("|") {
                var rows = [String]()
                while i < lines.count {
                    let row = lines[i].tutorTrim
                    guard row.hasPrefix("|"), row.hasSuffix("|") else { break }
                    rows.append(row)
                    i += 1
                }
                if let sheet = table(rows) {
                    try flush()
                    result.append(sheet)
                } else {
                    buffer += rows
                    length += rows.reduce(0) { $0 + $1.utf16.count + 1 }
                }
                continue
            }
            if (!fence && (trimmed.hasPrefix("# ") || trimmed.hasPrefix("## ") || trimmed.hasPrefix("### "))) ||
                length + line.utf16.count > 1800 { try flush() }
            buffer.append(line)
            length += line.utf16.count + 1
            if !fence && trimmed.hasPrefix("# ") { try flush() }
            i += 1
        }
        try flush()
        if exercise, let code = split.code {
            let marker = String(repeating: "\u{60}", count: 3)
            result.append(try Tutor.lessonBlock(marker + "openui\n" + code + "\n" + marker))
        }
        if var block = output, block.kind == .sheet || block.kind == .image {
            block.id = UUID().uuidString
            if let diagram { block.diagram = diagram }
            if block.valid { result.append(block) }
        }
        guard result.count <= 40 else { throw TutorError("讲义过长，请分段加入。", table: "Assistant") }
        return result
    }

    /// Try a full vertical column beside the selection, then the nearest clear column.
    /// No partial insert if there is no room, or any proposed object is stale or invalid.
    static func layout(_ parts: [BoardBlock], near origin: CGPoint, occupied: [CGRect], within paper: CGRect? = nil) throws -> [BoardBlock] {
        guard (1...40).contains(parts.count), parts.allSatisfy({ $0.valid && [.text, .sheet, .image].contains($0.kind) }),
              Set(parts.map(\.id)).count == parts.count else { throw TutorError() }
        let width = parts.map { $0.frame.width }.max() ?? 0
        let height = parts.reduce(CGFloat.zero) { $0 + $1.frame.height + 20 } - 20
        let canvas = (paper ?? CGRect(origin: .zero, size: Board.size)).insetBy(dx: 20, dy: 20)
        guard width <= canvas.width, height <= canvas.height else { throw TutorError("讲义过长，请分段加入。", table: "Assistant") }
        let x = min(max(canvas.minX, origin.x), canvas.maxX - width)
        let y = min(max(canvas.minY, origin.y), canvas.maxY - height)
        var columns = [x]
        var distance = width + 28
        while distance < canvas.width + width {
            columns += [min(x + distance, canvas.maxX - width), max(x - distance, canvas.minX)]
            distance += width + 28
        }
        let obstacles = occupied.filter { !$0.isEmpty }.map { $0.insetBy(dx: -14, dy: -14) }.sorted { $0.minY < $1.minY }
        var best: CGPoint?
        var nearest = CGFloat.infinity
        for column in Set(columns).sorted() {
            let originX = column
            var top = canvas.minY
            func consider(until bottom: CGFloat) {
                guard bottom - top >= height else { return }
                let originY = min(max(top, y), bottom - height)
                let delta = abs(x - originX) + abs(y - originY)
                if delta < nearest { best = CGPoint(x: originX, y: originY); nearest = delta }
            }
            for box in obstacles where box.maxX > column && box.minX < column + width && box.maxY > top {
                consider(until: min(canvas.maxY, box.minY))
                top = max(top, box.maxY)
                if top >= canvas.maxY { break }
            }
            consider(until: canvas.maxY)
            if nearest == 0 { break }
        }
        guard var position = best else { throw TutorError("没有足够的空白区域，请减少所选内容。", table: "Assistant") }
        return parts.map { source in
            var copy = source
            copy.frame.origin = position
            position.y += copy.frame.height + 20
            return copy
        }
    }
}

extension CanvasController {
    func addHandout(_ items: [BoardBlock], beside anchor: CGRect?, within paper: CGRect? = nil) throws {
        guard ready, !isFocused, items.allSatisfy({ item in !blocks.contains(where: { $0.id == item.id }) }) else {
            throw TutorError("请回到原画板再加入讲义。", table: "Assistant")
        }
        let near = anchor.map { CGPoint(x: $0.maxX + 28, y: $0.minY) }
            ?? CGPoint(x: visible.minX + 30, y: visible.minY + 30)
        var obstacles = blocks.map { block -> CGRect in
            let center = CGPoint(x: block.frame.midX, y: block.frame.midY)
            let transform = CGAffineTransform(translationX: center.x, y: center.y)
                .rotated(by: block.rotation).translatedBy(x: -center.x, y: -center.y)
            return block.frame.applying(transform)
        }
        let ink = drawing
        if !ink.bounds.isEmpty {
            // Cap the obstacle list on very large pages.
            if ink.strokes.count < 5000 { obstacles += ink.strokes.map(\.renderBounds) }
            else { obstacles.append(ink.bounds) }
        }
        let arranged = try TutorHandout.layout(items, near: near, occupied: obstacles, within: paper)
        try applyNotebookEdit(adding: arranged)
        if let top = arranged.first {
            go(to: CGPoint(x: top.frame.midX, y: top.frame.minY + visible.height * 0.36))
        }
    }
}

struct TutorStudio: View {
    let answer: String
    let output: BoardBlock?
    let diagram: TutorDiagram?
    let insert: ([BoardBlock]) throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var items = [BoardBlock]()
    @State private var excluded = Set<String>()
    @State private var editing: BoardBlock?
    @State private var plot: PlotRequest?
    @State private var issue = ""
    @State private var ready = false
    @State private var submitted = false

    private struct PlotRequest: Identifiable {
        let id = UUID()
        var target: String?
        var input: TutorPlot
    }

    private var selected: [BoardBlock] { items.filter { !excluded.contains($0.id) } }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(items) { item in row(item) }
                    if !ready { ProgressView() }
                } header: {
                    Text("选择讲义内容", tableName: "Assistant")
                } footer: {
                    Text("每项都能独立移动和编辑，整份讲义可一次撤销。", tableName: "Assistant")
                }
                Section {
                    Button("添加函数图", systemImage: "function") {
                        plot = PlotRequest(input: TutorPlot.detect(in: answer) ?? TutorPlot(first: ""))
                    }.disabled(!ready || items.count >= 40)
                }
                if !issue.isEmpty { Text(verbatim: issue).foregroundStyle(.red).font(.footnote) }
            }
            .navigationTitle("讲义与函数图").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("加入画板") {
                        guard ready && !submitted && !selected.isEmpty else { return }
                        do { try insert(selected); submitted = true; dismiss() }
                        catch { issue = error.localizedDescription }
                    }.disabled(selected.isEmpty || !ready || submitted)
                }
            }
            .task { await prepare() }
            .sheet(item: $plot) { request in
                TutorPlotEditor(plot: request.input) { fresh in
                    if let id = request.target, let index = items.firstIndex(where: { $0.id == id }) {
                        var updated = fresh
                        updated.id = id
                        items[index] = updated
                    } else { items.append(fresh) }
                    issue = ""
                }
            }
            .sheet(item: $editing) { original in
                HandoutEditor(block: original) { updated in
                    if let index = items.firstIndex(where: { $0.id == original.id }) { items[index] = updated }
                    issue = ""
                }
            }
        }
    }

    @MainActor private func prepare() async {
        guard !ready else { return }
        defer { ready = true }
        do {
            items = try TutorHandout.parts(answer, output: output, diagram: diagram)
            if items.count < 40, diagram?.plot == nil, let candidate = TutorPlot.detect(in: answer),
               let graph = try? await Task.detached(priority: .userInitiated, operation: { try candidate.geometry() }).value {
                try Task.checkCancellation()
                items.append(try TutorPlot.block(graph))
            }
        } catch { if !Task.isCancelled { issue = error.localizedDescription } }
    }

    private func row(_ item: BoardBlock) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button {
                    if !excluded.insert(item.id).inserted { excluded.remove(item.id) }
                } label: {
                    Image(systemName: excluded.contains(item.id) ? "circle" : "checkmark.circle.fill")
                        .font(.title3).frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel(item.title)
                .accessibilityValue(excluded.contains(item.id) ? String(localized: "未选择", table: "Assistant") : String(localized: "已选择", table: "Assistant"))
                Text(verbatim: item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Spacer()
                if let spec = item.diagram?.plot {
                    Button("编辑") { plot = PlotRequest(target: item.id, input: spec) }
                } else if item.kind == .sheet || item.kind == .text && item.exerciseCode == nil {
                    Button("编辑") { editing = item }
                }
            }.buttonStyle(.borderless)
            Group {
                if item.kind == .image, let data = item.data, let image = UIImage(data: data) {
                    Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 260)
                } else if item.kind == .sheet {
                    ScrollView(.horizontal) {
                        BlockContent(block: item).frame(width: item.frame.width, height: item.frame.height)
                    }
                } else if item.exerciseCode != nil {
                    BlockContent(block: item).frame(height: 300)
                } else { TutorAnswer(text: item.text) }
            }.opacity(excluded.contains(item.id) ? 0.45 : 1)
        }
    }
}

private struct HandoutEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var block: BoardBlock
    let save: (BoardBlock) -> Void
    var body: some View {
        NavigationStack {
            BlockEditor(block: $block).padding(.horizontal)
                .navigationTitle("编辑").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") {
                            if block.kind == .text, let text = try? Tutor.textBlock(block.text) {
                                block.frame.size.height = max(text.frame.height, text.frame.height * block.size / 20)
                            }
                            save(block)
                            dismiss()
                        }.disabled(!block.valid || (block.kind == .text && (block.text.tutorTrim.isEmpty || block.text.utf16.count > 16_000)))
                    }
                }
        }
    }
}
