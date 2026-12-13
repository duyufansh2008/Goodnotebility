import SwiftUI
import UniformTypeIdentifiers
#if canImport(SwiftMath)
import SwiftMath
#endif

// Inline math shares a UILabel baseline with Markdown. The source is always retained for editing.
struct TutorRichText: UIViewRepresentable {
    let source: String
    var size: CGFloat = 17
    var color: UIColor = .label

    static let formulas = try! NSRegularExpression(
        pattern: #"\$\$([\s\S]+?)\$\$|\$([^$\n]+?)\$|\\\[([\s\S]+?)\\\]|\\\((.+?)\\\)"#)
    static let images: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UILabel, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
    }

    func updateUIView(_ view: UILabel, context: Context) {
        let resolved = color.resolvedColor(with: view.traitCollection)
        let key = "\(size)|\(resolved)|\(source)"
        if context.coordinator.key == key { return }
        context.coordinator.key = key
        let value = NSMutableAttributedString(string: "")
        let text = source as NSString
        func append(_ fragment: String) {
            guard !fragment.isEmpty else { return }
            let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            let content = (try? AttributedString(markdown: fragment, options: options)) ?? AttributedString(fragment)
            for run in content.runs {
                let intent = run.inlinePresentationIntent ?? []
                let regular = intent.contains(.code) ? UIFont.monospacedSystemFont(ofSize: size, weight: .regular) : UIFont.systemFont(ofSize: size)
                var traits = regular.fontDescriptor.symbolicTraits
                if intent.contains(.stronglyEmphasized) { traits.insert(.traitBold) }
                if intent.contains(.emphasized) { traits.insert(.traitItalic) }
                let font = regular.fontDescriptor.withSymbolicTraits(traits).map { UIFont(descriptor: $0, size: size) } ?? regular
                value.append(NSAttributedString(string: String(content[run.range].characters), attributes: [
                    .font: font, .foregroundColor: resolved, .strikethroughStyle: intent.contains(.strikethrough) ? 1 : 0
                ]))
            }
        }
        var offset = 0
        for match in Self.formulas.matches(in: source, range: NSRange(location: 0, length: text.length)).prefix(100) {
            append(text.substring(with: NSRange(location: offset, length: match.range.location - offset)))
            let index = (1...4).first { match.range(at: $0).location != NSNotFound } ?? 1
            let formula = text.substring(with: match.range(at: index)).tutorTrim
            let display = index == 1 || index == 3
            if let image = formulaImage(formula, display: display, color: resolved) {
                if display && value.length > 0 { append("\n") }
                let attachment = NSTextAttachment()
                attachment.image = image
                let scale = min(1, 420 / max(1, image.size.width))
                attachment.bounds = CGRect(x: 0, y: (size * 0.66 - image.size.height * scale) / 2,
                                           width: image.size.width * scale, height: image.size.height * scale)
                value.append(NSAttributedString(attachment: attachment))
                if display { append("\n") }
            } else { append(text.substring(with: match.range)) }
            offset = NSMaxRange(match.range)
        }
        append(text.substring(from: offset))
        view.attributedText = value
        view.accessibilityLabel = source
    }

    private func formulaImage(_ formula: String, display: Bool, color: UIColor) -> UIImage? {
        #if canImport(SwiftMath)
        guard !formula.isEmpty, formula.utf16.count <= 380, size <= 96,
              !formula.contains("\\rule"), !formula.contains("\\space"), !formula.contains("\\kern") else { return nil }
        let key = "\(formula)\(display)\(size)\(color)" as NSString
        if let rendered = Self.images.object(forKey: key) { return rendered }
        var equation = MathImage(latex: formula, fontSize: min(40, size), textColor: color, labelMode: display ? .display : .text)
        guard let image = equation.asImage().1 else { return nil }
        Self.images.setObject(image, forKey: key, cost: Int(image.size.height * image.size.width * 16))
        return image
        #else
        return nil
        #endif
    }

    final class Coordinator { var key = "" }
    func makeCoordinator() -> Coordinator { Coordinator() }
}

struct BlockContent: View {
    let block: BoardBlock

    var body: some View {
        if block.kind == .sheet {
            SwiftUI.Canvas { context, size in
                let count = max(1, block.rows.map(\.count).max() ?? 1)
                let w = size.width / CGFloat(count), h = size.height / CGFloat(max(1, block.rows.count))
                let font = max(4, min(h * 0.42, w * 0.13, 32))
                for (r, row) in block.rows.enumerated() {
                    for c in 0..<count {
                        let box = CGRect(x: CGFloat(c) * w, y: CGFloat(r) * h, width: w, height: h)
                        let bg: Color = r == 0 ? Color(red: 0.87, green: 0.93, blue: 1) : (r.isMultiple(of: 2) ? .white : Color(white: 0.98))
                        context.fill(Path(box), with: .color(bg))
                        context.stroke(Path(box), with: .color(.gray.opacity(0.36)), lineWidth: 0.55)
                        if row.indices.contains(c) {
                            let text = Text(verbatim: row[c]).font(.system(size: font, weight: r == 0 ? .semibold : .regular)).foregroundColor(.black)
                            context.draw(text, in: box.insetBy(dx: w * 0.055, dy: h * 0.18))
                        }
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(block.title)
            .accessibilityValue("\(block.rows.count) 行")
        } else {
            TutorRichText(source: block.text, size: block.size, color: block.color.tutorColor ?? .black)
                .padding(6).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

struct BlockEditor: View {
    @Binding var block: BoardBlock
    @State private var preview = false
    @State private var share: TutorShare?
    @State private var error: String?
    private var columns: Int { max(1, block.rows.map(\.count).max() ?? 1) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("标题", text: $block.title).font(.title3.bold()).textFieldStyle(.roundedBorder)
            if block.kind == .sheet {
                gridToolbar
                ScrollView([.horizontal, .vertical]) {
                    LazyVStack(spacing: 1) {
                        HStack(spacing: 1) {
                            Text("#").frame(width: 38)
                            ForEach(0..<columns, id: \.self) { c in
                                Text(String(UnicodeScalar(c + 65)!)).frame(width: 155)
                            }
                        }.font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(block.rows.indices, id: \.self) { r in
                            HStack(spacing: 1) {
                                Text("\(r + 1)").frame(width: 38).font(.caption.monospacedDigit())
                                ForEach(0..<columns, id: \.self) { c in
                                    TextField("", text: cell(r, c))
                                        .autocorrectionDisabled().padding(.horizontal, 7)
                                        .frame(width: 155, height: 42)
                                        .background(r == 0 ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.06))
                                        .accessibilityLabel("第 \(r + 1) 行，第 \(c + 1) 列")
                                }
                            }
                        }
                    }
                }
                .onAppear { if block.rows.isEmpty { block.rows = Array(repeating: ["", "", ""], count: 4) } }
                .sheet(item: $share) { file in TutorShareSheet(url: file.url) }
            } else {
                textToolbar
                if preview {
                    ScrollView { TutorRichText(source: block.text, size: block.size, color: block.color.tutorColor ?? .label) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    TextEditor(text: $block.text).font(.system(size: min(30, block.size)))
                        .onChange(of: block.text) { _, updated in
                            if updated.utf16.count > 16_000 { block.text = updated.tutorLimit(16_000) }
                        }
                }
                Text("用 **粗体**、*斜体*、$…$ 或 $$…$$ 排版").font(.footnote).foregroundStyle(.secondary)
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
        }
        .padding()
    }

    private func cell(_ row: Int, _ column: Int) -> Binding<String> {
        Binding {
            guard block.rows.indices.contains(row), block.rows[row].indices.contains(column) else { return "" }
            return block.rows[row][column]
        } set: { value in
            guard block.rows.indices.contains(row) else { return }
            while block.rows[row].count <= column { block.rows[row].append("") }
            block.rows[row][column] = value.tutorLimit(240)
        }
    }

    private func expandRows() {
        let count = columns
        for i in block.rows.indices {
            while block.rows[i].count < count { block.rows[i].append("") }
        }
    }

    private var gridToolbar: some View {
        HStack {
            Menu("行与列", systemImage: "tablecells") {
                Button("新增一行") { block.rows.append(Array(repeating: "", count: columns)) }.disabled(block.rows.count >= 60)
                Button("新增一列") {
                    expandRows()
                    for r in block.rows.indices { block.rows[r].append("") }
                }.disabled(columns >= 12)
                Button("移除末行", role: .destructive) { block.rows.removeLast() }.disabled(block.rows.count <= 1)
                Button("移除末列", role: .destructive) {
                    expandRows()
                    for r in block.rows.indices { block.rows[r].removeLast() }
                }.disabled(columns <= 1)
            }
            Spacer()
            Menu("导出", systemImage: "square.and.arrow.up") {
                Button("Excel (.xlsx)") { export(true) }
                Button("CSV") { export(false) }
            }
        }
    }

    private func export(_ excel: Bool) {
        do { share = TutorShare(url: try TutorWorkbook.write(block, excel: excel)) }
        catch { self.error = error.localizedDescription }
    }

    private var textToolbar: some View {
        HStack {
            ColorPicker("墨色", selection: Binding(get: { Color(uiColor: block.color.tutorColor ?? .black) }, set: { value in
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
                if UIColor(value).getRed(&r, green: &g, blue: &b, alpha: &a) {
                    let components = [r, g, b].map { Int((max(0, min(1, $0)) * 255).rounded()) }
                    block.color = String(format: "#%02x%02x%02x", components[0], components[1], components[2])
                }
            }), supportsOpacity: false).labelsHidden()
            Stepper("\(Int(block.size)) pt", value: $block.size, in: 8...96, step: 1)
            Spacer()
            Button(LocalizedStringKey(preview ? "编辑" : "预览")) { preview.toggle() }
        }
    }
}

struct TutorShare: Identifiable {
    let id = UUID()
    let url: URL
}

struct TutorShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: url) }
        return controller
    }
    func updateUIViewController(_ view: UIActivityViewController, context: Context) {}
}
