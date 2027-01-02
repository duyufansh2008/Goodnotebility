import AVKit
import PDFKit
import PencilKit
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum ReaderLiveReturnLabel {
    static func showsLongTitle(width:CGFloat,regular:Bool,accessibilitySize:Bool) -> Bool {
        regular && !accessibilitySize && width >= 900
    }
}

private struct ReaderLiveReturnWidth: PreferenceKey {
    static let defaultValue:CGFloat = 0
    static func reduce(value:inout CGFloat,nextValue:()->CGFloat) { value = max(value,nextValue()) }
}

struct DocumentReader: View {
    @Binding var block: BoardBlock
    var book: Notebook?
    var initialSeconds: Double? = nil
    var drawing = PKDrawing()
    var reference: ((BoardBlock) -> Void)?
    var commitMarkup: ((BoardBlock, Data?) throws -> Void)?
    // Only the WritingDesk's own reader returns to its canvas. This is a
    // navigation cue, not a Live request or permission to use the reader.
    var returnsToCanvasForLive = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var returnWidth:CGFloat = 0
    @State private var source: URL?
    @State private var annotated: URL?
    @State private var player: AVPlayer?
    @State private var pdf: PDFDocument?
    @State private var chapters: [String] = []
    @State private var markupPage: BoardBlock?
    @State private var takingNote: EPUBPageNoteDraft?
    @State private var error: String?
    @State private var directory = PreviewFolder()
    @State private var revision = UUID()
    @State private var exportTask: Task<Void, Never>?
    @State private var confirmPreviewExport = false

    @State private var showOriginal = false
    @State private var navigator = false
    @State private var previousPage: Int?
    @State private var pdfPosition = ReaderPosition()
    @State private var mark: ReaderMark?
    @AppStorage("readerFontSize") private var readerFontSize = 19.0
    private var count: Int { pdf?.pageCount ?? block.webPages?.count ?? chapters.count }
    private var paired: Bool { Documents.paired(block.mode) }
    private var visiblePages: Range<Int> { Documents.spreadRange(block.page, count: count, mode: block.mode) }
    private var fixedPage: Bool {
        paired || block.webPages != nil || block.markupInk?[block.page] != nil || block.text.isEmpty
    }

    var body: some View {
        NavigationStack {
            Group {
                if let pdf {
                    PDFReader(document: pdf, page: $block.page, mode: block.mode, ink: block.pageInk ?? [:], position: pdfPosition, mark: mark)
                        .id(block.mode + revision.uuidString)
                } else if let player {
                    DocumentVideo(player: player)
                } else if !showOriginal && block.supportsMarkup && fixedPage && count > 0 {
                    DocumentView(block: block).padding(.horizontal, 12)
                } else if !showOriginal && chapters.indices.contains(block.page) {
                    let content = chapters[block.page]
                    if content.hasPrefix("\u{2}") {
                        DocumentView(block: block)
                    } else {
                        ScrollView {
                            Text(content).textSelection(.enabled)
                                .font(.system(size: readerFontSize, design: .serif)).lineSpacing(8)
                                .frame(maxWidth: 660, alignment: .leading).padding(24)
                        }
                        .frame(maxWidth: .infinity)
                    }
                } else if let source, QLPreviewController.canPreview(source as NSURL) {
                    QuickReader(url: source)
                } else if block.kind == .text || block.kind == .sheet {
                    ScrollView([.vertical, .horizontal]) {
                        Text(block.kind == .text ? block.text : block.rows.map { $0.joined(separator: "\t") }.joined(separator: "\n"))
                            .textSelection(.enabled).padding()
                    }
                } else if source != nil {
                    ContentUnavailableView("此设备无法预览", systemImage: "doc.badge.ellipsis",
                                           description: Text("可从右上角分享原文件。", tableName: "Documents"))
                } else {
                    ProgressView()
                }
            }
            .navigationTitle(block.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
                if returnsToCanvasForLive {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { dismiss() } label: {
                            if ReaderLiveReturnLabel.showsLongTitle(width:returnWidth,
                                regular:widthClass == .regular,accessibilitySize:typeSize.isAccessibilitySize) {
                                Text("返回画板后手动开启 Live",tableName:"Documents")
                                    .frame(minHeight:44)
                            } else {
                                Text("返回画板",tableName:"Documents")
                                    .frame(minHeight:44)
                            }
                        }.accessibilityIdentifier("reader-return-for-live")
                            .accessibilityLabel(Text("返回画板后手动开启 Live",tableName:"Documents"))
                            .accessibilityHint(Text("只返回画板。需要时再手动开启 Live。",tableName:"Documents"))
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if block.supportsMarkup && count > 0 && !showOriginal {
                        if !showsSpreadActions { currentPageMarkup }
                        Menu {
                            if block.kind == .pdf, let reference {
                                Button("在参考窗口打开", systemImage: "rectangle.on.rectangle") {
                                    reference(block)
                                }
                            }
                            Picker("阅读方式", selection: $block.mode) {
                                Text("单页").tag("single")
                                Text("双页").tag("double")
                                Text("翻页").tag("flip")
                            }
                            if block.kind == .epub && !fixedPage {
                                Button("A−", systemImage: "textformat.size.smaller") { readerFontSize = max(12, readerFontSize - 2) }
                                Button("A+", systemImage: "textformat.size.larger") { readerFontSize = min(36, readerFontSize + 2) }
                            }
                            if paired {
                                ForEach(Array(visiblePages), id: \.self) { index in
                                    Button("批注第 \(index + 1) 页") { beginMarkup(at: index) }
                                }
                            }
                        } label: { Label("阅读方式", systemImage: "book") }
                    }
                    if block.kind == .epub {
                        Button { takingNote = EPUBPageNoteDraft(block) } label: {
                            Label("本页笔记", systemImage: block.notes[block.page] == nil ? "note.text.badge.plus" : "note.text")
                        }
                    }
                    if let source, (block.kind == .word || block.kind == .presentation),
                       count > 0, QLPreviewController.canPreview(source as NSURL) {
                        Button { showOriginal.toggle() } label: {
                            Label(showOriginal ? "分页阅读" : "原文件", systemImage: showOriginal ? "book.pages" : "doc.richtext")
                        }
                    }
                    if source != nil || (block.supportsMarkup && count > 0) {
                        Menu {
                            if let source {
                                ShareLink(item: source) {
                                    Label(LocalizedStringKey(block.kind == .pdf && count == 1 ? "分享此页 PDF" : "分享原文件"),
                                          systemImage: "square.and.arrow.up")
                                }
                            }
                            if block.supportsMarkup && count > 0 {
                                Button {
                                    if block.kind == .pdf { exportPDF() }
                                    else { confirmPreviewExport = true }
                                } label: { Label("导出批注 PDF", systemImage: "doc.richtext") }.disabled(exportTask != nil)
                            }
                        } label: { Label("分享", systemImage: "square.and.arrow.up") }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if count > 1 && !showOriginal { rail }
            }
            .sheet(isPresented: $navigator) {
                DocumentNavigator(block: $block, book: book, count: count, chapters: chapters, snapshot: source) { index, bounds in
                    mark = bounds.map { ReaderMark(page: index, bounds: $0) }
                    if index != block.page {
                        previousPage = block.page
                        pdfPosition.capture()
                        block.page = index
                    }
                }
                .id(block.id)
            }
            .task(id: mark) {
                guard mark != nil else { return }
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                mark = nil
            }
            .sheet(item: $takingNote) { initial in
                EPUBPageNoteEditor(block: $block, initial: initial)
                    .presentationDetents([.medium, .large])
            }
            .fullScreenCover(item: $markupPage) { target in
                PageMarkup(block: target, pdf: pdf, book: book) { bytes in
                    guard book == nil || commitMarkup != nil else { throw ReaderMarkupCommitError.stale }
                    block = try ReaderMarkupSave.confirm(bytes, target: target, displayed: block, commit: commitMarkup)
                    revision = UUID()
                }
            }
            .sheet(isPresented: Binding(get: { annotated != nil }, set: { if !$0 { annotated = nil } })) {
                if let annotated { ActivitySheet(url: annotated) }
            }
            .alert("无法处理文件", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好") { if source == nil { dismiss() } }
            } message: { Text(error ?? "") }
            .alert("导出分页预览和手写批注？", isPresented: $confirmPreviewExport) {
                Button("取消", role: .cancel) {}
                Button("导出") { exportPDF() }
            } message: {
                Text("PDF 使用当前分页预览，排版和内容可能与原件不同。原文件和可编辑笔迹保留在画板中。", tableName: "Documents")
            }
            .task { await open() }
        }
        .background {
            if returnsToCanvasForLive {
                GeometryReader { geometry in
                    Color.clear.preference(key:ReaderLiveReturnWidth.self,value:geometry.size.width)
                }.allowsHitTesting(false)
            }
        }
        .onPreferenceChange(ReaderLiveReturnWidth.self) { returnWidth = $0 }
        .onDisappear {
            player?.pause()
            exportTask?.cancel()
        }
    }

    private var showsSpreadActions: Bool {
        // Keep markup beside the page controls even when the final spread
        // contains only one page. A one-page file has no navigation rail.
        block.kind == .pdf && paired && count > 1 && widthClass == .regular && !typeSize.isAccessibilitySize
    }

    private var spreadActions: some View {
        HStack(spacing: 12) {
            ForEach(visiblePages, id: \.self) { index in
                Button { beginMarkup(at: index) } label: {
                    Label("第 \(index + 1) 页", systemImage: "pencil.tip.crop.circle")
                        .labelStyle(.titleAndIcon).font(.subheadline.weight(.medium)).monospacedDigit()
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(Text("批注第 \(index + 1) 页"))
                .accessibilityIdentifier("reader-markup-\(index + 1)")
                .help(Text("批注第 \(index + 1) 页"))
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var currentPageMarkup: some View {
        Button { beginMarkup(at: block.page) } label: {
            railLabel(showsSpreadActions ? "批注第 \(block.page + 1) 页" : "批注", "pencil.tip.crop.circle")
        }
        .accessibilityLabel(Text("批注"))
        .accessibilityValue(Text("第 \(block.page + 1) 页"))
        .help(Text("批注第 \(block.page + 1) 页"))
    }

    private func beginMarkup(at index: Int) {
        guard (0..<count).contains(index) else { return }
        if let data = block.markupInk?[index], (try? PKDrawing(data: data)) == nil {
            error = DocumentError.invalid.localizedDescription
            return
        }
        block.page = index
        markupPage = block
    }

    @ViewBuilder private var inlinePageControls: some View {
        navigationButtons
        previous
        pagePosition
        next
    }

    private var rail: some View {
        ViewThatFits(in: .horizontal) {
            // The navigation bar compresses paired buttons to 36 pt. Fit the
            // entire row together so markup never displaces the page controls.
            if showsSpreadActions {
                HStack(spacing: 6) {
                    inlinePageControls
                    Divider().frame(height: 24)
                    if visiblePages.count == 2 {
                        spreadActions
                    } else {
                        currentPageMarkup
                            .labelStyle(.titleAndIcon)
                            .font(.subheadline.weight(.medium)).monospacedDigit()
                    }
                }
                .frame(minHeight: 54)
            }
            HStack(spacing: 6) {
                inlinePageControls
                if showsSpreadActions { currentPageMarkup }
            }
            .frame(minHeight: 54)
            VStack(spacing: 2) {
                pagePosition
                HStack(spacing: 3) {
                    navigationButtons
                    Spacer(minLength: 0)
                    previous
                    next
                    if showsSpreadActions { currentPageMarkup }
                }
            }
            .padding(.vertical, 6)
        }
        .labelStyle(.iconOnly)
        .padding(.horizontal, 12)
        .frame(maxWidth: showsSpreadActions ? 820 : 640)
        .modifier(ReaderGlass())
        .padding(.horizontal, 12)
        .padding(.vertical)
    }

    private func railLabel(_ title: LocalizedStringKey, _ symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }

    @ViewBuilder private var navigationButtons: some View {
        let bookmarked = block.bookmarks?.contains(block.page) == true
        if let previousPage, (0..<count).contains(previousPage) {
            Button {
                block.page = previousPage
                self.previousPage = nil
                pdfPosition.restore()
            } label: { railLabel("返回跳转前的位置", "arrow.uturn.backward.circle.fill") }
        }
        Button { navigator = true } label: { railLabel("目录", "list.bullet") }
        Button {
            var bookmarks = block.bookmarks ?? []
            if !bookmarks.insert(block.page).inserted { bookmarks.remove(block.page) }
            block.bookmarks = bookmarks.isEmpty ? nil : bookmarks
        } label: { railLabel("书签", bookmarked ? "bookmark.fill" : "bookmark") }
        .accessibilityValue(Text("第 \(block.page + 1) 页"))
        .accessibilityAddTraits(bookmarked ? .isSelected : [])
    }

    private var previous: some View {
        Button { block.page = max(0, visiblePages.lowerBound - (paired ? 2 : 1)) } label: {
            railLabel("上一页", "chevron.left")
        }
        .disabled(visiblePages.lowerBound == 0)
        .accessibilityIdentifier("reader-page-previous")
    }

    private var next: some View {
        Button { block.page = min(count - 1, visiblePages.upperBound) } label: {
            railLabel("下一页", "chevron.right")
        }
        .disabled(visiblePages.upperBound >= count)
        .accessibilityIdentifier("reader-page-next")
    }

    private var pagePosition: some View {
        HStack(spacing: 8) {
            Slider(value: Binding(get: { Double(block.page) }, set: { block.page = Int($0) }),
                   in: 0...Double(count - 1), step: 1)
                .frame(minWidth: 100)
                .accessibilityLabel(Text("页码", tableName: "Documents"))
                .accessibilityValue(Text("第 \(block.page + 1) 页，共 \(count) 页"))
            let label = visiblePages.count == 2
                ? "\(visiblePages.lowerBound + 1)–\(visiblePages.upperBound) / \(count)"
                : "\(block.page + 1) / \(count)"
            PageNumberInput(count: count, current: block.page, label: label, pdf: block.kind == .pdf) { target in
                guard (0..<count).contains(target), target != block.page else { return }
                previousPage = block.page
                pdfPosition.capture()
                block.page = target
            }.font(.footnote)
        }
    }

    private func open() async {
        guard source == nil else { return }
        let openingID = block.id
        guard let bytes = block.data else {
            if block.webPages != nil { block.page = max(0, min(block.page, count - 1)) }
            else if ![BlockKind.text, .sheet].contains(block.kind) { error = DocumentError.invalid.localizedDescription }
            return
        }
        do {
            let folder = directory.url
            let name = (block.title as NSString).lastPathComponent
            guard !name.isEmpty, !name.contains("/"), ![".", ".."].contains(name) else { throw DocumentError.invalid }
            let extensionName = (name as NSString).pathExtension
            let stem = String((name as NSString).deletingPathExtension.prefix(60))
            let file = folder.appendingPathComponent(stem + "." + String(extensionName.prefix(8)))
            try await Task.detached {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try bytes.write(to: file, options: [.atomic, .completeFileProtection])
            }.value
            if Task.isCancelled { try? FileManager.default.removeItem(at: folder); return }
            guard block.id == openingID else { return }
            switch block.kind {
            case .pdf:
                pdf = try Documents.document(bytes)
            case .epub:
                if block.text.isEmpty || block.chapterNames == nil {
                    // The view owns this read. Leaving cancels the child and its ZIP
                    // and chapter checkpoints; a late result must never edit a new item.
                    async let parsing = DocumentPackage.readerChapters(bytes)
                    let book = try await parsing
                    guard !Task.isCancelled, block.id == openingID else { return }
                    if block.text.isEmpty { block.text = book.pages.joined(separator: "\u{c}") }
                    block.chapterNames = book.chapters
                }
                chapters = block.text.components(separatedBy: "\u{c}")
            case .word, .presentation:
                chapters = block.text.components(separatedBy: "\u{c}")
                if block.webPages == nil {
                    showOriginal = !paired && block.markupInk == nil && QLPreviewController.canPreview(file as NSURL)
                }
            case .video:
                let asset = AVURLAsset(url: file, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
                if try await asset.load(.isPlayable) {
                    guard !Task.isCancelled, block.id == openingID else { return }
                    let clip = AVPlayer(playerItem: AVPlayerItem(asset: asset))
                    if let time = initialSeconds, time.isFinite, time >= 0 {
                        await clip.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                    }
                    guard !Task.isCancelled, block.id == openingID else { return }
                    player = clip
                }
            default: break
            }
            guard !Task.isCancelled, block.id == openingID else { return }
            block.page = max(0, min(block.page, count - 1))
            source = file
        } catch {
            guard !Task.isCancelled, block.id == openingID else { return }
            self.error = error.localizedDescription
        }
    }

    private func exportPDF() {
        guard exportTask == nil else { return }
        let snapshot = block, issued = revision
        let folder = directory.url.appending(path: "Export")
        // beginReading already anchored PDF ink to the source pages.
        let live = snapshot.kind == .pdf ? PKDrawing() : drawing
        exportTask = Task {
            defer { exportTask = nil }
            do {
                try Task.checkCancellation()
                let worker = Task.detached(priority: .userInitiated) {
                    try Task.checkCancellation()
                    let bytes = try Documents.annotatedPDF(snapshot, drawing: live)
                    try Task.checkCancellation()
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let output = folder.appending(path: "批注.pdf")
                    try bytes.write(to: output, options: [.atomic, .completeFileProtection])
                    return output
                }
                let output = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
                guard !Task.isCancelled, block.id == snapshot.id, revision == issued else { return }
                annotated = output
            } catch {
                guard !Task.isCancelled, block.id == snapshot.id, revision == issued else { return }
                self.error = error.localizedDescription
            }
        }
    }
}

/// Keep the exact text being edited independently of the last whole, eligible
/// page note. An oversized insertion must never turn into a truncated replacement.
struct EPUBPageNoteDraft: Identifiable {
    static let limit = 4000 // Existing EPUB interchange limit in UTF-16 units.
    let id = UUID()
    let page: Int
    private let document: String
    private var accepted: String?
    private(set) var text: String
    private var invalidated = false

    init(_ block: BoardBlock) {
        page = block.page
        document = block.id
        let existing = block.notes[block.page]
        accepted = existing
        text = existing ?? ""
    }

    var length: Int { text.utf16.count }
    var exceedsLimit: Bool { length > Self.limit }
    // Swift String equality treats canonically equivalent spellings as equal.
    // The limit and the retained draft are measured over the exact UTF-16 units.
    var hasUnappliedText: Bool { !text.utf16.elementsEqual((accepted ?? "").utf16) }

    func belongs(to block: BoardBlock) -> Bool {
        guard !invalidated, block.kind == .epub, block.id == document, block.page == page else { return false }
        switch (block.notes[page], accepted) {
        case (nil, nil): return true
        case (let actual?, let expected?): return actual.utf16.elementsEqual(expected.utf16)
        default: return false
        }
    }

    /// The editor always retains the proposed text, including marked text and
    /// paste/undo replacements. Only an entire eligible value can enter pending.
    @discardableResult
    mutating func update(_ proposed: String, in block: inout BoardBlock) -> Bool {
        text = proposed
        guard belongs(to: block) else { invalidated = true; return false }
        guard !exceedsLimit else { return false }
        accepted = proposed.isEmpty ? nil : proposed
        block.notes[page] = accepted
        return true
    }
}

private struct EPUBPageNoteEditor: View {
    @Binding var block: BoardBlock
    @State private var draft: EPUBPageNoteDraft
    @State private var confirmDiscard = false
    @State private var copied = false
    @Environment(\.dismiss) private var dismiss

    init(block: Binding<BoardBlock>, initial: EPUBPageNoteDraft) {
        _block = block
        _draft = State(initialValue: initial)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 10) {
                TextEditor(text: Binding(
                    get: { draft.text },
                    set: { proposed in
                        copied = false
                        var candidate = block
                        if draft.update(proposed, in: &candidate) { block = candidate }
                    }
                ))
                .accessibilityIdentifier("epub-page-note-editor")
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("本页文字长度", tableName: "Documents")
                        Spacer()
                        Text(verbatim: "\(draft.length) / \(EPUBPageNoteDraft.limit)").monospacedDigit()
                    }.foregroundStyle(.secondary)
                    .accessibilityElement(children: .combine)

                    if !draft.belongs(to: block) {
                        Text("原页笔记已变化，这次文字无法写入。可复制后返回。", tableName: "Documents")
                            .foregroundStyle(.red)
                    } else if draft.exceedsLimit {
                        if draft.hasUnappliedText {
                            Text("这次修改超过本页长度上限，尚未写入笔记。请删减文字或复制全文。部分表情占用多个文字单位。", tableName: "Documents")
                                .foregroundStyle(.red)
                        } else {
                            Text("已有笔记超出本页长度上限，可以原样关闭；如需修改，请先删减文字。", tableName: "Documents")
                                .foregroundStyle(.secondary)
                        }
                    }

                    if draft.exceedsLimit || !draft.belongs(to: block) {
                        Button {
                            // Explicit user action, not an automatic export or
                            // cross-device transfer of the unsaved note.
                            UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: draft.text]], options: [.localOnly: true])
                            copied = true
                        } label: {
                            if copied { Label(String(localized: "已复制全文", table: "Documents"), systemImage: "checkmark") }
                            else { Label(String(localized: "复制全文", table: "Documents"), systemImage: "doc.on.doc") }
                        }.buttonStyle(.bordered).controlSize(.large)
                    }

                    if draft.hasUnappliedText {
                        Button(role: .destructive) { confirmDiscard = true } label: {
                            Text("放弃未写入的文字并关闭", tableName: "Documents")
                                .frame(minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                    }
                }.font(.footnote)
            }
            .padding()
            .navigationTitle("第 \(draft.page + 1) 页笔记")
            .toolbar {
                Button("完成") {
                    guard !draft.hasUnappliedText else { return }
                    dismiss()
                }.disabled(draft.hasUnappliedText)
            }
            .alert(String(localized: "放弃未写入的文字？", table: "Documents"), isPresented: $confirmDiscard) {
                Button("放弃", role: .destructive) { dismiss() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("尚未写入笔记的文字将被放弃，现有笔记不会因此改变。", tableName: "Documents")
            }
        }
        // Valid edits still close as before; an invalid full draft cannot be
        // silently lost by dismissing the sheet with the standard swipe.
        .interactiveDismissDisabled(draft.hasUnappliedText)
    }
}

private struct ReaderGlass: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 27, style: .continuous))
        } else {
            content.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 27, style: .continuous))
        }
    }
}

private final class PreviewFolder {
    let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
    deinit { try? FileManager.default.removeItem(at: url) }
}

private struct ActivitySheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
