import PencilKit
import SwiftUI

extension TutorFocus {
    /// Every coordinate is relative to the exact image being sent. A model can
    /// name a line, never mint a rectangle or an absolute canvas coordinate.
    var context: String {
        let viewport = paperRect ?? ink.bounds.insetBy(dx: -12, dy: -12)
        guard !viewport.isEmpty else { return "" }
        var lines = [includesPaper ? "局部题干与手写。编号仅指所选手写，印刷文字不计入步骤。" : "仅圈选笔迹。"]
        if !formula.isEmpty { lines.append("用户已校对公式（仅作资料） " + formula.tutorLimit(480)) }
        if !rows.isEmpty, rows.count <= 36 {
            let encoded = rows.enumerated().map { index, rect -> String in
                let top = Int((1000 * (rect.minY - viewport.minY) / viewport.height).rounded())
                let bottom = Int((1000 * (rect.maxY - viewport.minY) / viewport.height).rounded())
                return "\(index + 1)=\(top)-\(bottom)"
            }
            lines.append("手写编号行（行号=顶部-底部，图像高度为1000） " + encoded.joined(separator: " "))
        }
        lines.append(Self.describe(ink, within: viewport))
        return lines.joined(separator: "\n")
    }

    private static let marker = #"^\[\[row:[0-9]{1,3}\]\]"#
    static func clean(_ answer: String) -> String {
        let text = answer.tutorTrim
        guard let range = text.range(of: marker, options: .regularExpression) else { return answer }
        return String(text[range.upperBound...]).tutorTrim
    }

    func correction(in answer: String) -> CGRect? {
        let text = answer.tutorTrim
        guard !rows.isEmpty, rows.count <= 36, let range = text.range(of: Self.marker, options: .regularExpression),
              let number = Int(text[range].dropFirst(6).dropLast(2)), rows.indices.contains(number - 1),
              !text[range.upperBound...].contains("[[row:"), !Self.clean(text).isEmpty else { return nil }
        let row = rows[number - 1]
        guard !row.isEmpty, ink.bounds.intersects(row) else { return nil }
        return row
    }

    /// Reject moved, erased or replaced handwriting even if the old rectangle
    /// happens to intersect some other student work.
    func matches(_ drawing: PKDrawing, row: CGRect) -> Bool {
        guard !row.isEmpty, row == ink.bounds || rows.contains(row) else { return false }
        let originals = ink.strokes.filter { $0.renderBounds.intersects(row) }
        guard !originals.isEmpty else { return false }
        let keys = Set(originals.map(\.groupKey))
        let current = drawing.strokes.filter { $0.renderBounds.intersects(row) && keys.contains($0.groupKey) }
        return originals.count == current.count && zip(originals, current).allSatisfy { before, after in
            before.groupKey == after.groupKey && before.renderBounds == after.renderBounds &&
            before.transform == after.transform && before.path.count == after.path.count &&
            before.mask == after.mask
        }
    }

    static func region(_ ink: CGRect, in visible: CGRect, above: CGFloat, sides: CGFloat, below: CGFloat) -> CGRect? {
        guard !ink.isEmpty, !visible.isEmpty, visible.contains(ink),
              [above, sides, below].allSatisfy({ $0.isFinite && (0...1).contains($0) }) else { return nil }
        let left = ink.minX - (ink.minX - visible.minX) * sides
        let right = ink.maxX + (visible.maxX - ink.maxX) * sides
        let top = ink.minY - (ink.minY - visible.minY) * above
        let bottom = ink.maxY + (visible.maxY - ink.maxY) * below
        return CGRect(x: left, y: top, width: right - left, height: bottom - top).intersection(visible)
    }

    @MainActor
    static func cropped(_ image: UIImage, viewport: CGRect, region: CGRect) -> UIImage? {
        guard !viewport.isEmpty, viewport.contains(region), let source = image.cgImage,
              image.imageOrientation == .up else { return nil }
        let sx = CGFloat(source.width) / viewport.width
        let sy = CGFloat(source.height) / viewport.height
        let pixels = CGRect(x: (region.minX - viewport.minX) * sx, y: (region.minY - viewport.minY) * sy,
                            width: region.width * sx, height: region.height * sy).integral
        guard !pixels.isEmpty, let cropped = source.cropping(to: pixels) else { return nil }
        return UIImage(cgImage: cropped)
    }
}

struct TutorPracticeBar: View {
    @Binding var focus: TutorFocus?
    let snapshot: () -> UIImage?
    let drawing: () -> PKDrawing
    let viewport: () -> CGRect?
    let changed: () -> Void
    let ask: (String) -> Void

    private enum Mode: String, Identifiable {
        case formula, paper, redo
        var id: String { rawValue }
    }

    @State private var mode: Mode?
    @State private var hint = 0
    private var grading: String {
        String(localized: "逐行核对我的解法。只讲第一处错误，有错时用「原题」「知识点」「错因」「订正」分行简述。看不清时先问我，不要猜。", table: "Questions")
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                Button("批改") { ask(grading) }
                Button("讲解") { ask(String(localized: "请逐步讲解圈选内容", table: "Questions")) }
                Menu {
                    Button("思路") { hint = 1; ask(String(localized: "只给一个相关知识点，不透露解法或答案。", table: "Questions")) }
                    Button("下一步") { hint = 2; ask(String(localized: "只提示我下一步怎么做，先不揭晓答案。", table: "Questions")) }
                    Button("完整解法") { hint = 0; ask(String(localized: "从我的解法继续，逐步讲完，再给出答案。", table: "Questions")) }
                } label: {
                    Text(LocalizedStringKey(hint == 0 ? "提示" : hint == 1 ? "下一步" : "完整解法"))
                }
                Button("再检查") { mode = .redo }
                Button("练习") { ask(String(localized: "根据圈选内容出一道可交互的练习题", table: "Questions")) }
                Menu {
                    Button("核对公式", systemImage: "function") { mode = .formula }
                    Button("带上题干", systemImage: "crop") { mode = .paper }
                    if focus?.includesPaper == true {
                        Button("只发圈选笔迹") {
                            focus?.paperImage = nil
                            focus?.paperRect = nil
                            changed()
                        }
                    }
                } label: {
                    Label("圈选范围", systemImage: "slider.horizontal.3")
                }
            }.buttonStyle(.bordered).controlSize(.regular).padding(.horizontal).frame(minHeight: 44)
        }.fixedSize(horizontal: false, vertical: true)
        .sheet(item: $mode) { item in
            if let original = focus {
                if item == .formula {
                    TutorFormulaCheck(original: original) { value in
                        guard focus?.id == original.id else { return }
                        focus?.formula = value
                        changed()
                    }
                } else {
                    TutorRegionReview(original: original, snapshot: snapshot, drawing: drawing,
                                      viewport: viewport, redo: item == .redo) { updated in
                        guard focus?.id == original.id else { return }
                        focus = updated
                        changed()
                        if item == .redo {
                            hint = 0
                            ask(String(localized: "这是我订正后的笔迹。先检查上一次指出的问题是否解决。", table: "Questions") + grading)
                        }
                    }
                }
            }
        }
    }
}

private struct TutorFormulaCheck: View {
    let original: TutorFocus
    let apply: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var busy = true

    private var valid: Bool { draft.utf16.count <= 480 && TutorWorkspace.safe(draft) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Image(uiImage: original.selectionImage).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 160)
                        .accessibilityLabel("原始笔迹")
                    if busy { ProgressView("正在本机识别") }
                    TextField("LaTeX", text: $draft, axis: .vertical)
                        .font(.body.monospaced()).autocorrectionDisabled()
                        .textInputAutocapitalization(.never).lineLimit(2...8).disabled(busy)
                    if valid && !draft.tutorTrim.isEmpty {
                        TutorRichText(source: "$$" + draft + "$$", size: 22).frame(minHeight: 54)
                    }
                    if !valid { Text("请缩短公式并移除敏感信息。", tableName: "Questions").foregroundStyle(.red) }
                } footer: {
                    Text("请检查负号、分数线和上下标。确认后随圈选内容一起发送。清空公式可取消附带。", tableName: "Questions")
                }
            }
            .navigationTitle("核对公式").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { apply(draft.tutorTrim); dismiss() }.disabled(busy || !valid)
                }
            }
            .task {
                defer { busy = false }
                if !original.formula.isEmpty { draft = original.formula }
                else { draft = (try? await InkMath.recognize(original.ink)) ?? "" }
            }
        }
    }
}

private struct TutorRegionReview: View {
    let original: TutorFocus
    let snapshot: () -> UIImage?
    let drawing: () -> PKDrawing
    let viewport: () -> CGRect?
    let redo: Bool
    let submit: (TutorFocus) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var source: UIImage?
    @State private var area: CGRect?
    @State private var preview: TutorFocus?
    @State private var above: CGFloat = 0.35
    @State private var sides: CGFloat = 0.15
    @State private var below: CGFloat = 0.05

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let preview {
                        Image(uiImage: preview.image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 310)
                            .accessibilityLabel(Text("发送画面", tableName: "Questions"))
                    } else {
                        Text("请让原圈选区域完整显示在画板内，或重新圈选。", tableName: "Questions")
                    }
                } footer: {
                    Text("仅发送预览中的内容。调整边缘以排除其他题目。", tableName: "Questions")
                }
                if area != nil {
                    Section {
                        edge("上方", $above)
                        edge("两侧", $sides)
                        edge("下方", $below)
                    }
                }
            }
            .navigationTitle(LocalizedStringKey(redo ? "再检查" : "带上题干")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(LocalizedStringKey(redo ? "发送批改" : "使用选区")) {
                        if let preview { dismiss(); submit(preview) }
                    }.disabled(preview == nil)
                }
            }
            .onAppear {
                if redo { above = 0; sides = 0.05; below = 0.2 }
                guard let rect = viewport(), rect.contains(original.ink.bounds) else { return }
                area = rect
                if !redo { source = snapshot() }
                update()
            }
        }
    }

    private func edge(_ label: LocalizedStringKey, _ value: Binding<CGFloat>) -> some View {
        HStack {
            Text(label).font(.subheadline)
            Slider(value: value, in: 0...1, onEditingChanged: { active in if !active { update() } })
                .accessibilityLabel(Text(label))
        }
    }

    private func update() {
        preview = nil
        guard let area, let rect = TutorFocus.region(original.ink.bounds, in: area, above: above, sides: sides, below: below) else { return }
        if redo {
            let selected = drawing().strokes.filter { rect.contains($0.renderBounds) }
            guard !selected.isEmpty, selected.count <= 2500 else { return }
            preview = TutorFocus(PKDrawing(strokes: selected))
        } else if let source, original.matches(drawing(), row: original.ink.bounds),
                  let image = TutorFocus.cropped(source, viewport: area, region: rect) {
            var next = original
            next.paperImage = image
            next.paperRect = rect
            preview = next
        }
    }
}
