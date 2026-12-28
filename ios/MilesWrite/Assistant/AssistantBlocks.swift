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
    var live = false

    func makeUIView(context: Context) -> UILabel {
        let label = LiveInkLabel()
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
        let rendered = TutorTextRenderer(source:source,size:size,color:resolved).attributedText()
        if let label = view as? LiveInkLabel { label.display(rendered,animate:live) }
        else { view.attributedText = rendered }
        view.accessibilityLabel = source
    }

    final class Coordinator { var key = "" }
    func makeCoordinator() -> Coordinator { Coordinator() }
}

/// Foundation guarantees concurrent NSCache lookups/inserts/removals, and
/// UIKit guarantees UIImage is immutable and thread-safe. Don't expose the
/// cache, its delegate or mutable configuration outside this adapter.
private final class TutorFormulaImageCache: @unchecked Sendable {
    private let storage: NSCache<NSString, UIImage>

    init() {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 12 * 1024 * 1024
        storage = cache
    }

    func image(for key: String) -> UIImage? { storage.object(forKey: key as NSString) }

    func insert(_ image: UIImage, for key: String, cost: Int) {
        storage.setObject(image, forKey: key as NSString, cost: cost)
    }

    func clear() { storage.removeAllObjects() }
}

// A render creates its own attributed string and attachments, so an offline
// export never shares a UILabel or a layout manager with the live board.
struct TutorTextRenderer {
    let source: String
    let size: CGFloat
    let color: UIColor

    static let formulas = try! NSRegularExpression(
        pattern: #"\$\$([\s\S]+?)\$\$|\$([^$\n]+?)\$|\\\[([\s\S]+?)\\\]|\\\((.+?)\\\)"#)
    private static let images = TutorFormulaImageCache()

    static func clearFormulaImages() { images.clear() }

    func attributedText() -> NSAttributedString {
        let resolved = color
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
            } else {
                // Markdown would consume escapes and underscores in the source.
                value.append(NSAttributedString(string: text.substring(with: match.range), attributes: [
                    .font: UIFont.systemFont(ofSize: size), .foregroundColor: resolved
                ]))
            }
            offset = NSMaxRange(match.range)
        }
        append(text.substring(from: offset))
        Self.styleParagraphs(value, size: size, color: resolved)
        return value
    }

    static func styleParagraphs(_ value: NSMutableAttributedString, size: CGFloat, color: UIColor) {
        let lines = NSString(string: value.string)
        var start = 0
        var paragraphs: [NSRange] = []
        while start < lines.length, paragraphs.count < 1500 {
            let line = lines.lineRange(for: NSRange(location: start, length: 0))
            paragraphs.append(line)
            start = NSMaxRange(line)
        }
        for line in paragraphs.reversed() {
            let text = lines.substring(with: line)
            let level = text.prefix(while: { $0 == "#" }).count
            if (1...6).contains(level), text.dropFirst(level).first == " " {
                let font = UIFont.boldSystemFont(ofSize: size * max(1.05, 1.55 - CGFloat(level) * 0.12))
                value.addAttribute(.font, value: font, range: line)
                value.deleteCharacters(in: NSRange(location: line.location, length: level + 1))
            } else if text.hasPrefix("> ") {
                value.addAttribute(.foregroundColor, value: color.withAlphaComponent(0.76), range: line)
                value.replaceCharacters(in: NSRange(location: line.location, length: 2), with: "▏ ")
            } else if text.hasPrefix("- ") || text.hasPrefix("* ") || text.hasPrefix("+ ") {
                value.replaceCharacters(in: NSRange(location: line.location, length: 2), with: "• ")
            }
        }
    }

    // SwiftMath's MTFont uses these exact bundle lookups and force-unwraps
    // the results. Validate once before entering the library, including for
    // offline exports and old transcripts restored on a background queue.
    static func mathFontURL(in app: Bundle) -> URL? {
        guard let packageURL = app.url(forResource: "SwiftMath_SwiftMath", withExtension: "bundle"),
              let package = Bundle(url: packageURL),
              let fontsURL = package.url(forResource: "mathFonts", withExtension: "bundle"),
              let fonts = Bundle(url: fontsURL),
              let file = fonts.url(forResource: "latinmodern-math", withExtension: "otf"),
              let provider = CGDataProvider(filename: file.path), CGFont(provider) != nil,
              let table = fonts.url(forResource: "latinmodern-math", withExtension: "plist"),
              let data = try? Data(contentsOf: table),
              let values = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              values["version"] as? String == "1.3",
              let constants = values["constants"] as? [String: Any], !constants.isEmpty else { return nil }
        return file
    }

    private static let hasMathFont = mathFontURL(in: .main) != nil

    private func formulaImage(_ formula: String, display: Bool, color: UIColor) -> UIImage? {
        #if canImport(SwiftMath)
        guard !formula.isEmpty, formula.utf16.count <= 380, size > 0, size <= 96, Self.hasMathFont,
              !formula.contains("\\rule"), !formula.contains("\\space"), !formula.contains("\\kern") else { return nil }
        let key = "\(formula)\(display)\(size)\(color)"
        if let rendered = Self.images.image(for: key) { return rendered }
        // MathImage registers a process-wide font, then calls fatalError on
        // registration failure. MTMathImage uses the same Latin Modern face
        // directly from its CGFont without changing the process registry.
        let equation = MTMathImage(latex: formula, fontSize: min(40, size), textColor: color,
                                   labelMode: display ? .display : .text)
        // Even an empty TeX group must produce a non-zero renderer size.
        equation.contentInsets = UIEdgeInsets(top: 0.5, left: 0.5, bottom: 0.5, right: 0.5)
        guard let image = equation.asImage().1 else { return nil }
        Self.images.insert(image, for: key, cost: Int(image.size.height * image.size.width * 16))
        return image
        #else
        return nil
        #endif
    }
}

/// Canvas and offline exports share the same grid, including ragged rows.
struct BoardTableLayout {
    let columns: Int
    let width: CGFloat
    let height: CGFloat
    let fontSize: CGFloat
    let origin: CGPoint

    init(rows: [[String]], frame: CGRect) {
        columns = max(1, rows.map(\.count).max() ?? 1)
        width = frame.width / CGFloat(columns)
        height = frame.height / CGFloat(max(1, rows.count))
        fontSize = max(4, min(height * 0.42, width * 0.13, 32))
        origin = frame.origin
    }

    func cell(_ row: Int, _ column: Int) -> CGRect {
        CGRect(x: origin.x + CGFloat(column) * width, y: origin.y + CGFloat(row) * height,
               width: width, height: height)
    }

    func content(_ box: CGRect) -> CGRect {
        box.insetBy(dx: width * 0.055, dy: height * 0.18)
    }

    static func background(_ row: Int) -> UIColor {
        row == 0 ? UIColor(red: 0.87, green: 0.93, blue: 1, alpha: 1)
            : UIColor(white: row.isMultiple(of: 2) ? 1 : 0.98, alpha: 1)
    }
}

struct BlockContent: View {
    let block: BoardBlock

    var body: some View {
        if let code = block.exerciseCode, let exercise = TutorExercise.parse(code) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    TutorRichText(source: block.text, size: block.size, color: block.color.tutorColor ?? .black)
                    TutorPlayground(exercise: exercise)
                }.padding(14)
            }.background(.background, in: RoundedRectangle(cornerRadius: 16))
        } else if block.kind == .sheet {
            SwiftUI.Canvas { context, size in
                let grid = BoardTableLayout(rows: block.rows, frame: CGRect(origin: .zero, size: size))
                for (r, row) in block.rows.enumerated() {
                    let bg = Color(uiColor: BoardTableLayout.background(r))
                    for c in 0..<grid.columns {
                        let box = grid.cell(r, c)
                        context.fill(Path(box), with: .color(bg))
                        context.stroke(Path(box), with: .color(.gray.opacity(0.36)), lineWidth: 0.55)
                        if row.indices.contains(c) {
                            let text = Text(verbatim: row[c]).font(.system(size: grid.fontSize, weight: r == 0 ? .semibold : .regular)).foregroundColor(.black)
                            context.draw(text, in: grid.content(box))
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
    var inlineTable = false
    @State private var preview = false
    @State private var share: TutorShare?
    @State private var error: String?
    @FocusState private var focusedCell: Int?
    private var columns: Int { max(1, block.rows.map(\.count).max() ?? 1) }

    var body: some View {
        VStack(alignment: .leading, spacing: inlineTable ? 6 : 12) {
            if !inlineTable {
                TextField("标题", text: $block.title).font(.title3.bold()).textFieldStyle(.roundedBorder)
            }
            if block.kind == .sheet {
                gridToolbar
                if let index = focusedCell {
                    let row = index / 12, column = index % 12
                    HStack {
                        Text(String(UnicodeScalar(column + 65)!) + String(row + 1)).font(.caption.monospacedDigit())
                        if let source = block.formulaCells?[index], block.rows.indices.contains(row),
                           block.rows[row].indices.contains(column) {
                            Text(source).lineLimit(1).truncationMode(.head)
                            Spacer()
                            Text(block.rows[row][column]).bold().monospacedDigit()
                        } else {
                            Text(verbatim: "=SUM(A1:A3)   =ROUND(B1*0.15,2)").foregroundStyle(.secondary)
                        }
                    }.font(.footnote.monospaced()).padding(.horizontal, 4)
                }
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
                                        .focused($focusedCell, equals: r * 12 + c)
                                        .textInputAutocapitalization(.never).autocorrectionDisabled().padding(.horizontal, 7)
                                        .frame(width: 155, height: inlineTable ? 44 : 42)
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
                    NativeRichEditor(text: $block.text, size: min(30, block.size), color: block.color.tutorColor ?? .label)
                        .frame(minHeight: 180)
                }
                Text("用 **粗体**、*斜体*、$…$ 或 $$…$$ 排版", tableName: "Assistant").font(.footnote).foregroundStyle(.secondary)
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
        }
        .padding(.horizontal)
        .padding(.vertical, inlineTable ? 6 : nil)
    }

    private func cell(_ row: Int, _ column: Int) -> Binding<String> {
        Binding {
            guard block.rows.indices.contains(row), block.rows[row].indices.contains(column) else { return "" }
            let index = row * 12 + column
            if focusedCell == index, let formula = block.formulaCells?[index] { return formula }
            return block.rows[row][column]
        } set: { value in
            SheetFormula.edit(value, row: row, column: column, block: &block)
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
                Button("新增一行") { block.rows.append(Array(repeating: "", count: columns)); SheetFormula.recalculate(&block) }.disabled(block.rows.count >= 60)
                Button("新增一列") {
                    expandRows()
                    for r in block.rows.indices { block.rows[r].append("") }
                    SheetFormula.recalculate(&block)
                }.disabled(columns >= 12)
                Button("移除末行", role: .destructive) { focusedCell = nil; block.rows.removeLast(); SheetFormula.recalculate(&block) }.disabled(block.rows.count <= 1)
                Button("移除末列", role: .destructive) {
                    expandRows()
                    focusedCell = nil
                    for r in block.rows.indices { block.rows[r].removeLast() }
                    SheetFormula.recalculate(&block)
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
    enum End: Equatable { case activityCompleted, hostRemoved }

    final class Coordinator {
        let onEnd: (@MainActor (End) -> Void)?
        init(_ onEnd: (@MainActor (End) -> Void)?) { self.onEnd = onEnd }
    }

    let url: URL
    var onEnd: (@MainActor (End) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(onEnd) }

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        let handleEnd = context.coordinator.onEnd
        controller.completionWithItemsHandler = { _, _, _, _ in
            if let handleEnd { Task { @MainActor in handleEnd(.activityCompleted) } }
            else { try? FileManager.default.removeItem(at: url) }
        }
        return controller
    }

    func updateUIViewController(_ view: UIActivityViewController, context: Context) {}

    static func dismantleUIViewController(_ view: UIActivityViewController, coordinator: Coordinator) {
        if let handleEnd = coordinator.onEnd { Task { @MainActor in handleEnd(.hostRemoved) } }
    }
}

enum RichSelection: Int, CaseIterable {
    case bold, italic, strike, code, math, displayMath, bullet, number, heading, quote

    var icon: String {
        switch self {
        case .bold: return "bold"
        case .italic: return "italic"
        case .strike: return "strikethrough"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .math: return "function"
        case .displayMath: return "sum"
        case .bullet: return "list.bullet"
        case .number: return "list.number"
        case .heading: return "textformat.size.larger"
        case .quote: return "text.quote"
        }
    }

    private var symbol: String {
        switch self {
        case .bold: return "**"
        case .italic: return "*"
        case .strike: return "~~"
        case .code: return String(UnicodeScalar(96)!)
        case .math: return "$"
        case .displayMath: return "$$"
        case .bullet: return "- "
        case .number: return "1. "
        case .heading: return "## "
        case .quote: return "> "
        }
    }

    struct Replacement {
        var range: NSRange
        var text: String
        var selection: NSRange
    }

    func edit(in source: String, selected: NSRange) -> Replacement? {
        let ns = source as NSString
        guard selected.location >= 0, selected.location <= ns.length, selected.length >= 0,
              selected.length <= ns.length - selected.location, Range(selected, in: source) != nil else { return nil }
        // A zero-length NSRange inside a UTF-16 surrogate pair can bridge to
        // a Swift range on some SDKs. Reject either endpoint inside a grapheme.
        for offset in [selected.location, NSMaxRange(selected)] where offset < ns.length {
            guard ns.rangeOfComposedCharacterSequence(at: offset).location == offset else { return nil }
        }
        let size = symbol.utf16.count
        if [.bullet, .number, .quote, .heading].contains(self) {
            let range = ns.lineRange(for: selected)
            let value = ns.substring(with: range)
            let lines = value.components(separatedBy: "\n")
            func prefix(_ index: Int) -> String { self == .number ? "\(index + 1). " : symbol }
            let remove = lines.enumerated().allSatisfy { i, line in line.isEmpty || line.hasPrefix(prefix(i)) } && !value.isEmpty
            let result = lines.enumerated().map { i, line -> String in
                if i == lines.count - 1 && value.hasSuffix("\n") && line.isEmpty { return line }
                return remove ? String(line.dropFirst(prefix(i).count)) : prefix(i) + line
            }.joined(separator: "\n")
            let selection = NSRange(location: range.location + (selected.length == 0 ? result.utf16.count : 0),
                                    length: selected.length == 0 ? 0 : result.utf16.count)
            return Replacement(range: range, text: result, selection: selection)
        }
        let value = ns.substring(with: selected)
        if selected.location >= size && NSMaxRange(selected) + size <= ns.length,
           ns.substring(with: NSRange(location: selected.location - size, length: size)) == symbol,
           ns.substring(with: NSRange(location: NSMaxRange(selected), length: size)) == symbol {
            let range = NSRange(location: selected.location - size, length: selected.length + 2 * size)
            return Replacement(range: range, text: value, selection: NSRange(location: range.location, length: selected.length))
        }
        return Replacement(range: selected, text: symbol + value + symbol,
                           selection: NSRange(location: selected.location + size, length: selected.length))
    }
}

/// Plain source is canonical so Web and Swift share a single editable representation.
/// The accessory toolbar mutates the selected UITextRange and participates in UIKit undo.
struct NativeRichEditor: UIViewRepresentable {
    @Binding var text: String
    let size: CGFloat
    let color: UIColor
    var autofocus = false

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.backgroundColor = .clear
        view.isScrollEnabled = true
        view.alwaysBounceVertical = true
        view.adjustsFontForContentSizeCategory = false
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.accessibilityIdentifier = "canvas-editor"
        view.accessibilityLabel = String(localized: "编辑画布文字", table: "Canvas")
        view.delegate = context.coordinator
        view.text = text
        context.coordinator.mount(view)
        if autofocus {
            Task { @MainActor [weak view] in
                for _ in 0..<8 {
                    guard let view else { return }
                    if view.window != nil { view.becomeFirstResponder(); return }
                    try? await Task.sleep(nanoseconds: 20_000_000)
                }
            }
        }
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.source = $text
        if view.markedTextRange == nil, view.text != text { view.text = text }
        context.coordinator.decorate(view, size: size, color: color)
    }

    @MainActor final class Coordinator: NSObject, UITextViewDelegate {
        var canvasChange: ((UITextView) -> Void)?
        var canvasEnd: (() -> Void)?
        var dismissCanvasEditor: (() -> Void)?
        var canvasSelection: (() -> Void)?
        var source: Binding<String>
        private weak var editor: UITextView?
        private var previous: String?
        private var size: CGFloat = 0
        private var ink = UIColor.label
        private static let format = try? NSRegularExpression(
            pattern: #"(?m)^(#{1,6} [^\n]+)|\*\*([^*\n]+)\*\*|\*([^*\n]+)\*|~~([^~\n]+)~~|\x60([^\x60\n]+)\x60|\2([^\$\n]+)\2"#
        )

        // Change only attributes. Replacing the backing string while a Chinese
        // input method is composing would break its marked text and undo stack.
        func decorate(_ view: UITextView, size: CGFloat, color: UIColor) {
            guard view.markedTextRange == nil, size > 0,
                  previous != view.text || self.size != size || !ink.isEqual(color) else { return }
            previous = view.text
            self.size = size
            ink = color
            let storage = view.textStorage
            let range = NSRange(location: 0, length: storage.length)
            let base: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: size), .foregroundColor: color]
            storage.beginEditing()
            storage.setAttributes(base, range: range)
            if let format = Self.format {
                for match in format.matches(in: storage.string, range: range).prefix(500) {
                    guard let group = (1..<match.numberOfRanges).first(where: { match.range(at: $0).location != NSNotFound })
                    else { continue }
                    let part = match.range(at: group)
                    storage.addAttribute(.foregroundColor, value: color.withAlphaComponent(0.5), range: match.range)
                    storage.addAttribute(.foregroundColor, value: color, range: part)
                    switch group {
                    case 1: storage.addAttribute(.font, value: UIFont.boldSystemFont(ofSize: size * 1.2), range: part)
                    case 2: storage.addAttribute(.font, value: UIFont.boldSystemFont(ofSize: size), range: part)
                    case 3: storage.addAttribute(.font, value: UIFont.italicSystemFont(ofSize: size), range: part)
                    case 4: storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: part)
                    case 5, 6:
                        storage.addAttribute(.font, value: UIFont.monospacedSystemFont(ofSize: size * 0.94, weight: .regular), range: part)
                        storage.addAttribute(.backgroundColor, value: UIColor.secondarySystemFill, range: part)
                    default: break
                    }
                }
            }
            storage.endEditing()
            view.typingAttributes = base
        }

        init(text: Binding<String>) { source = text }

        func mount(_ view: UITextView) {
            editor = view
            let accessory = UIInputView(frame: CGRect(x: 0, y: 0, width: 360, height: 46), inputViewStyle: .keyboard)
            let strip = UIScrollView(frame: accessory.bounds)
            strip.autoresizingMask = [.flexibleWidth]
            strip.showsHorizontalScrollIndicator = false
            accessory.addSubview(strip)
            let buttons = ["arrow.uturn.backward", "arrow.uturn.forward"] + RichSelection.allCases.map(\.icon) + ["keyboard.chevron.compact.down"]
            for (index, name) in buttons.enumerated() {
                let button = UIButton(type: .system)
                button.setImage(UIImage(systemName: name), for: .normal)
                button.frame = CGRect(x: CGFloat(index) * 44, y: 0, width: 44, height: 46)
                button.tag = index
                button.accessibilityIdentifier = "rich-" + name
                button.addTarget(self, action: #selector(performEdit(_:)), for: .touchUpInside)
                strip.addSubview(button)
            }
            strip.contentSize = CGSize(width: CGFloat(buttons.count) * 44, height: 46)
            view.inputAccessoryView = accessory
        }

        @objc private func performEdit(_ button: UIButton) {
            guard let view = editor, view.markedTextRange == nil else { return }
            if button.tag == 0 { view.undoManager?.undo(); return }
            if button.tag == 1 { view.undoManager?.redo(); return }
            guard let command = RichSelection(rawValue: button.tag - 2) else {
                if let dismissCanvasEditor { dismissCanvasEditor() }
                else { view.resignFirstResponder() }
                return
            }
            guard let change = command.edit(in: view.text, selected: view.selectedRange),
                  view.text.utf16.count - change.range.length + change.text.utf16.count <= 16_000,
                  let start = view.position(from: view.beginningOfDocument, offset: change.range.location),
                  let end = view.position(from: start, offset: change.range.length),
                  let range = view.textRange(from: start, to: end) else { return }
            view.replace(range, withText: change.text)
            view.selectedRange = change.selection
            textViewDidChange(view)
        }

        func textViewDidEndEditing(_ textView: UITextView) { canvasEnd?() }

        func textViewDidChangeSelection(_ textView: UITextView) { canvasSelection?() }

        func textViewDidChange(_ textView: UITextView) {
            guard textView.markedTextRange == nil else { return }
            if let canvasChange { canvasChange(textView); return }
            if textView.text.utf16.count > 16_000 { textView.text = textView.text.tutorLimit(16_000) }
            if textView.text != source.wrappedValue { source.wrappedValue = textView.text }
        }
    }
}
