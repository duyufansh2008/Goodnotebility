import UniformTypeIdentifiers
import AVKit
import CryptoKit
import PDFKit
import PencilKit
import QuickLook
import SwiftUI

struct DocumentReader: View {
    @Binding var block: BoardBlock
    var book: Notebook?
    var initialSeconds: Double? = nil
    var drawing = PKDrawing()
    var reference: ((BoardBlock) -> Void)?
    var commitMarkup: ((BoardBlock, Data?) throws -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var source: URL?
    @State private var annotated: URL?
    @State private var player: AVPlayer?
    @State private var pdf: PDFDocument?
    @State private var chapters: [String] = []
    @State private var markupPage: BoardBlock?
    @State private var takingNote = false
    @State private var error: String?
    @State private var directory = PreviewFolder()
    @State private var revision = UUID()
    @State private var exporting = false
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
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if block.supportsMarkup && count > 0 && !showOriginal {
                        Button { beginMarkup(at: block.page) } label: { Label("批注", systemImage: "pencil.tip.crop.circle") }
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
                        Button { takingNote = true } label: {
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
                                } label: { Label("导出批注 PDF", systemImage: "doc.richtext") }.disabled(exporting)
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
            .sheet(isPresented: $takingNote) {
                NavigationStack {
                    TextEditor(text: Binding(
                        get: { block.notes[block.page] ?? "" },
                        set: { text in
                            var note = String(text.prefix(4000))
                            while note.utf16.count > 4000 { note.removeLast() }
                            block.notes[block.page] = note.isEmpty ? nil : note
                        }
                    ))
                    .padding().navigationTitle("第 \(block.page + 1) 页笔记")
                    .toolbar { Button("完成") { takingNote = false } }
                }.presentationDetents([.medium, .large])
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
        .onDisappear { player?.pause() }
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

    private var rail: some View {
        let bookmarked = block.bookmarks?.contains(block.page) == true
        return HStack(spacing: 12) {
            if let previousPage, (0..<count).contains(previousPage) {
                Button {
                    block.page = previousPage
                    self.previousPage = nil
                    pdfPosition.restore()
                } label: { Label("返回跳转前的位置", systemImage: "arrow.uturn.backward.circle.fill") }
            }
            Button { navigator = true } label: { Label("目录", systemImage: "list.bullet") }
            Button {
                var bookmarks = block.bookmarks ?? []
                if !bookmarks.insert(block.page).inserted { bookmarks.remove(block.page) }
                block.bookmarks = bookmarks.isEmpty ? nil : bookmarks
            } label: { Label("书签", systemImage: bookmarked ? "bookmark.fill" : "bookmark") }
            .accessibilityValue(Text("第 \(block.page + 1) 页"))
            .accessibilityAddTraits(bookmarked ? .isSelected : [])
            Button { block.page = max(0, visiblePages.lowerBound - (paired ? 2 : 1)) } label: { Label("上一页", systemImage: "chevron.left") }
                .disabled(visiblePages.lowerBound == 0)
            Slider(value: Binding(get: { Double(block.page) }, set: { block.page = Int($0) }),
                   in: 0...Double(count - 1), step: 1)
                .accessibilityLabel(Text("页码", tableName: "Documents"))
                .accessibilityValue(Text("第 \(block.page + 1) 页，共 \(count) 页"))
            Group {
                if visiblePages.count == 2 { Text("\(visiblePages.lowerBound + 1)–\(visiblePages.upperBound) / \(count)") }
                else { Text("\(block.page + 1) / \(count)") }
            }.monospacedDigit().font(.footnote)
                .accessibilityHidden(visiblePages.count == 1)
            Button { block.page = min(count - 1, visiblePages.upperBound) } label: { Label("下一页", systemImage: "chevron.right") }
                .disabled(visiblePages.upperBound >= count)
        }
        .labelStyle(.iconOnly).padding(.horizontal, 20).frame(height: 54)
        .frame(maxWidth: 640)
        .modifier(ReaderGlass())
        .padding()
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
                    let clip = AVPlayer(playerItem: AVPlayerItem(asset: asset))
                    if let time = initialSeconds, time.isFinite, time >= 0 {
                        await clip.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                    }
                    player = clip
                }
            default: break
            }
            block.page = max(0, min(block.page, count - 1))
            source = file
        } catch {
            guard !Task.isCancelled, block.id == openingID else { return }
            self.error = error.localizedDescription
        }
    }

    private func exportPDF() {
        guard !exporting else { return }
        exporting = true
        let snapshot = block
        Task {
            defer { exporting = false }
            do {
                // beginReading already anchored this PDF's desk ink to the source pages.
                let live = snapshot.kind == .pdf ? PKDrawing() : drawing
                let bytes = try await Task.detached(priority: .userInitiated) {
                    try Documents.annotatedPDF(snapshot, drawing: live)
                }.value
                let folder = directory.url.appending(path: "Export")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let output = folder.appending(path: "批注.pdf")
                try bytes.write(to: output, options: [.atomic, .completeFileProtection])
                annotated = output
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct ReaderGlass: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: Capsule())
        } else {
            content.background(.regularMaterial, in: Capsule())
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

/// A rendered excerpt, never the picked archive. A cancelled or dismissed view
/// releases ownership; Quick Look's data source retains it until UIKit is done.
private final class BackupPreviewFile: Sendable {
    let url: URL
    private let directory: URL

    init(png: Data) throws {
        let fm = FileManager.default
        directory = fm.temporaryDirectory.appendingPathComponent("mw-cover-" + UUID().uuidString, isDirectory: true)
        url = directory.appendingPathComponent("Preview.png")
        try fm.createDirectory(at: directory, withIntermediateDirectories: false,
                               attributes: [.protectionKey: FileProtectionType.complete])
        do { try png.write(to: url, options: [.withoutOverwriting, .completeFileProtection]) }
        catch { try? fm.removeItem(at: directory); throw error }
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

struct BackupPreviewPanel: View {
    private struct Selection: Identifiable {
        let id = UUID()
        let url: URL
    }
    let close: () -> Void
    @Environment(\.scenePhase) private var phase
    @State private var picking = false
    @State private var offeredPicker = false
    @State private var selected: Selection?
    @State private var output: BackupPreviewFile?
    @State private var failed = false

    private func label(_ key: String) -> String {
        NSLocalizedString(key, tableName: "FilePanel", comment: "")
    }

    var body: some View {
        NavigationStack {
            Group {
                if let output {
                    VStack(spacing: 6) {
                        QuickReader(url: output.url, previewOwner: output)
                            .id(output.url)
                        Text(label("仅显示笔迹、文字和小表格。分页笔记显示首页，白板显示保存时的视野。"))
                            .font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
                    }
                } else if failed || selected == nil {
                    ContentUnavailableView {
                        Label(label(failed ? "无法预览这个备份" : "选择笔记备份"), systemImage: "doc.viewfinder")
                    } description: {
                        Text(label(failed
                            ? "支持已下载、8 MB 以内的可编辑备份。空白、复杂笔记或含不可预览附件的页面不会生成预览。原文件没有改变。"
                            : "只读预览，不会导入、恢复或修改笔记。"))
                    } actions: {
                        Button(label("选择备份文件")) { picking = true }
                    }
                } else {
                    ProgressView(label("正在读取预览"))
                }
            }
            .navigationTitle(label("预览备份（不导入）"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(label("关闭预览"), action: close) }
            }
        }
        .task {
            if !offeredPicker { offeredPicker = true; picking = true }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [UTType(exportedAs: "bar.miles.write.board")]) { result in
            switch result {
            case .success(let url):
                output = nil
                failed = false
                selected = Selection(url: url)
            case .failure(let error):
                if (error as NSError).domain != NSCocoaErrorDomain ||
                    (error as NSError).code != NSUserCancelledError { failed = true }
            }
        }
        .task(id: selected?.id) {
            guard let selection = selected else { return }
            do {
                let item = try await NotebookBackup.background {
                    let png = try NotebookBackup.withGrant(selection.url) { try ShelfCheckpoint.portableCover(selection.url) }
                    try Task.checkCancellation()
                    return try BackupPreviewFile(png: png)
                }
                try Task.checkCancellation()
                guard selection.id == selected?.id else { return }
                output = item
            } catch {
                if !Task.isCancelled, selection.id == selected?.id { failed = true }
            }
        }
        .onChange(of: phase) { _, phase in
            if phase == .background { selected = nil; output = nil; close() }
        }
    }
}

private struct QuickReader: UIViewControllerRepresentable {
    let url: URL
    var previewOwner: BackupPreviewFile? = nil
    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        let previewOwner: BackupPreviewFile?
        init(_ url: URL, owner: BackupPreviewFile?) { self.url = url; self.previewOwner = owner }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
    }
    func makeCoordinator() -> Coordinator { Coordinator(url, owner: previewOwner) }
    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: QLPreviewController, context: Context) {}
}

@MainActor
private final class ReaderPosition {
    weak var view: PDFView?
    private var destination: PDFDestination?
    private var scale: CGFloat = 0
    func capture() {
        destination = view?.currentDestination
        scale = view?.scaleFactor ?? 0
    }
    func restore() {
        defer { destination = nil }
        guard let view, let destination, let page = destination.page,
              page.document === view.document, scale > 0 else { return }
        view.scaleFactor = scale
        view.go(to: destination)
    }
}

private struct ReaderMark: Equatable {
    let page: Int
    let bounds: CGRect
}

private struct PDFReader: UIViewRepresentable {
    let document: PDFDocument
    @Binding var page: Int
    let mode: String
    let ink: [Int: Data]
    let position: ReaderPosition
    let mark: ReaderMark?

    @MainActor
    final class Coordinator: NSObject, PDFPageOverlayViewProvider {
        let selection: Binding<Int>
        nonisolated let ink: [Int: Data]
        private weak var observedView: PDFView?
        var updating = false
        private var mark: ReaderMark?
        private var overlays: [Int: (image: WeakImage, size: CGSize)] = [:]
        private final class WeakImage {
            weak var view: UIImageView?
            init(_ view: UIImageView) { self.view = view }
        }

        func select(_ value: ReaderMark?) {
            guard value != mark else { return }
            mark = value
            overlays = overlays.filter { $0.value.image.view != nil }
            for (page, overlay) in overlays {
                if let view = overlay.image.view { highlight(view, at: page, size: overlay.size) }
            }
        }

        private func highlight(_ view: UIImageView, at index: Int, size: CGSize) {
            view.viewWithTag(4137)?.removeFromSuperview()
            guard let mark, mark.page == index, size.width > 0, size.height > 0 else { return }
            let rect = mark.bounds.insetBy(dx: -4, dy: -3).intersection(CGRect(origin: .zero, size: size))
            guard !rect.isNull, !rect.isEmpty else { return }
            let highlight = UIView(frame: rect.applying(.init(scaleX: view.bounds.width / size.width, y: view.bounds.height / size.height)))
            highlight.tag = 4137
            highlight.backgroundColor = UIColor.systemYellow.withAlphaComponent(0.32)
            highlight.layer.cornerRadius = 4
            highlight.autoresizingMask = [.flexibleTopMargin, .flexibleBottomMargin, .flexibleLeftMargin,
                                          .flexibleRightMargin, .flexibleWidth, .flexibleHeight]
            view.addSubview(highlight)
        }

        @objc func turn(_ gesture: UISwipeGestureRecognizer) {
            guard let view = gesture.view as? PDFView, let document = view.document,
                  view.scaleFactor <= view.scaleFactorForSizeToFit * 1.05 else { return }
            let index = selection.wrappedValue
            let target = index - index % 2 + (gesture.direction == .left ? 2 : -2)
            guard (0..<document.pageCount).contains(target) else { return }
            selection.wrappedValue = target
        }

        init(_ page: Binding<Int>, _ ink: [Int: Data]) {
            selection = page
            self.ink = ink
        }
        // PDFView asks for an overlay synchronously during UIKit layout. Its
        // Objective-C protocol is not actor-annotated. If called off-main there
        // is no safe synchronous UIView result; a valid layout call stays inline.
        nonisolated func pdfView(_ view: PDFView, overlayViewFor page: PDFPage) -> UIView? {
            guard Thread.isMainThread, let document = page.document else { return nil }
            let index = document.index(for: page)
            guard index != NSNotFound, let bytes = ink[index] else { return nil }
            let documentID = ObjectIdentifier(document)
            let size = Documents.pageSize(page)
            return MainActor.assumeIsolated {
                guard let current = view.document, ObjectIdentifier(current) == documentID else { return nil }
                return makeOverlay(bytes, at: index, size: size)
            }
        }

        private func makeOverlay(_ bytes: Data, at index: Int, size: CGSize) -> UIView? {
            guard let drawing = try? PKDrawing(data: bytes) else { return nil }
            let density = min(3, 2048 / max(1, size.width, size.height))
            let image = drawing.image(from: CGRect(origin: .zero, size: size), scale: density)
            let overlay = UIImageView(image: image)
            overlay.isUserInteractionEnabled = false
            overlays[index] = (WeakImage(overlay), size)
            highlight(overlay, at: index, size: size)
            return overlay
        }

        func observePages(in view: PDFView) {
            observedView = view
            NotificationCenter.default.addObserver(self, selector: #selector(changed(_:)),
                                                   name: .PDFViewPageChanged, object: view)
        }

        func stopObservingPages() {
            let view = observedView
            observedView = nil
            NotificationCenter.default.removeObserver(self, name: .PDFViewPageChanged, object: view)
        }

        @objc nonisolated func changed(_ notification: Notification) {
            guard let sender = notification.object as? PDFView else { return }
            let source = ObjectIdentifier(sender)
            // NotificationCenter runs selectors on the posting thread. Preserve
            // inline suppression for notifications posted by updateUIView.
            if Thread.isMainThread {
                MainActor.assumeIsolated { updateSelection(from: source) }
            } else {
                Task { @MainActor [weak self] in self?.updateSelection(from: source) }
            }
        }

        private func updateSelection(from source: ObjectIdentifier) {
            guard !updating, let view = observedView, ObjectIdentifier(view) == source,
                  let page = view.currentPage, let document = view.document else { return }
            let index = document.index(for: page)
            guard index != NSNotFound, selection.wrappedValue != index else { return }
            if view.displayMode == .twoUp, index / 2 == selection.wrappedValue / 2 { return }
            selection.wrappedValue = index
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($page, ink) }
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        position.view = view
        view.displayMode = mode == "double" ? .twoUpContinuous : mode == "flip" ? .twoUp : .singlePageContinuous
        view.displaysAsBook = false
        view.pageOverlayViewProvider = context.coordinator
        view.displayDirection = mode == "flip" ? .horizontal : .vertical
        view.autoScales = true
        if mode == "flip" {
            for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
                let swipe = UISwipeGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.turn(_:)))
                swipe.direction = direction
                swipe.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
                view.addGestureRecognizer(swipe)
            }
        }
        context.coordinator.observePages(in: view)
        return view
    }
    func updateUIView(_ view: PDFView, context: Context) {
        context.coordinator.updating = true
        defer { context.coordinator.updating = false }
        context.coordinator.select(mark)
        if view.document !== document { view.document = document }
        guard (0..<document.pageCount).contains(page) else { return }
        let start = mode == "flip" ? page - page % 2 : page
        if let target = document.page(at: start), target !== view.currentPage { view.go(to: target) }
    }
    static func dismantleUIView(_ view: PDFView, coordinator: Coordinator) {
        coordinator.stopObservingPages()
    }
}

/// A page-local recovery copy; never part of sync/export or the committed drawing.
actor DocumentMarkupDrafts {
    static let shared = DocumentMarkupDrafts()
    private static let limit = 32 * 1024 * 1024
    let directory: URL

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "ReaderMarkupDrafts")) {
        self.directory = directory
    }

    struct Payload: Codable, Equatable, Sendable {
        let base: Data
        let ink: Data?
        var commitID: UUID? = nil
    }

    func read(_ key: String, base: Data) throws -> Payload? {
        let url = directory.appending(path: key)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Self.limit + 1
        guard size <= Self.limit else { throw DocumentError.large }
        let entry = try PropertyListDecoder().decode(Payload.self, from: Data(contentsOf: url))
        return entry.base == base ? entry : nil
    }

    func write(_ payload: Payload, key: String) throws {
        try Task.checkCancellation()
        var folder = directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let bytes = try encoder.encode(payload)
        guard bytes.count <= Self.limit else { throw DocumentError.large }
        try bytes.write(to: folder.appending(path: key), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func remove(_ key: String, base: Data) throws {
        guard try read(key, base: base) != nil else { return }
        try FileManager.default.removeItem(at: directory.appending(path: key))
    }

    /// Retire only the exact draft consumed by a successful main checkpoint.
    func remove(_ key: String, matching payload: Payload) throws {
        guard try read(key, base: payload.base) == payload else { return }
        try FileManager.default.removeItem(at: directory.appending(path: key))
    }

    nonisolated static func digest(_ data: Data?) -> Data { Data(SHA256.hash(data: data ?? Data())) }

    nonisolated static func key(scope: String, document: String, page: Int, source: Data?) -> String {
        var bytes = Data("\(scope)|\(document)|\(page)|".utf8)
        bytes.append(digest(source))
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}

extension BoardBlock {
    mutating func setReaderMarkup(_ ink: Data?, at page: Int) {
        var map = markupInk ?? [:]
        map[page] = ink
        markupInk = map.isEmpty ? nil : map
    }
}

enum ReaderMarkupCommitError: LocalizedError {
    case stale
    case write(CanvasController.SaveFailure)

    var errorDescription: String? {
        switch self {
        case .stale, .write(.conflict):
            String(localized: "笔记或讲义已经变化。批注未写入原件。", table: "Documents")
        case .write(.other):
            String(localized: "批注还没保存。请点保存重试。", table: "Documents")
        case let .write(failure):
            failure.guidance
        }
    }
}

@MainActor
enum ReaderMarkupSave {
    enum Failure: Error {
        case draft(any Error)
        case notebook(any Error)
    }

    static func perform(_ ink: Data?, key: String?, base: Data, drafts: DocumentMarkupDrafts = .shared,
                        onlyDraft: Bool = false, commit: () throws -> Void) async throws {
        let payload = DocumentMarkupDrafts.Payload(base: base, ink: ink, commitID: UUID())
        if let key {
            do { try await drafts.write(payload, key: key) }
            catch is CancellationError { throw CancellationError() }
            catch { throw Failure.draft(error) }
        }
        try Task.checkCancellation()
        guard !onlyDraft else { return }
        do { try commit() }
        catch { throw Failure.notebook(error) }
        // The commit already succeeded. A failed cleanup must not tell the
        // student to redo the confirmed write or remove a different draft.
        if let key { try? await drafts.remove(key, matching: payload) }
    }

    static func confirm(_ ink: Data?, target: BoardBlock, displayed: BoardBlock,
                        commit: ((BoardBlock, Data?) throws -> Void)?) throws -> BoardBlock {
        guard displayed.id == target.id, displayed.page == target.page, displayed.kind == target.kind,
              displayed.data == target.data, displayed.text == target.text,
              displayed.markupInk?[target.page] == target.markupInk?[target.page]
        else { throw ReaderMarkupCommitError.stale }
        try commit?(target, ink)
        var updated = displayed
        updated.setReaderMarkup(ink, at: target.page)
        return updated
    }
}

private struct PageMarkup: View {
    let block: BoardBlock
    let pdf: PDFDocument?
    let book: Notebook?
    let finish: (Data?) throws -> Void
    @State private var canvas = PKCanvasView()
    @State private var tool = 0
    @State private var color: Color = .red
    @State private var preview: UIImage?
    @State private var size = CGSize.zero
    @State private var failed = false
    @State private var startingInk: Data?
    @State private var draftKey: String?
    @State private var base = Data()
    @State private var draftTask: Task<Void, Never>?
    @State private var dirty = false
    @State private var saving = false
    @State private var confirmDiscard = false
    @State private var draftError: String?
    @State private var commitError: String?
    @AppStorage("fingerDrawing") private var fingerDrawing = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    private var markupScale: CGFloat { min(1, 4096 / max(1, size.width, size.height)) }

    var body: some View {
        NavigationStack {
            Group {
                if let preview {
                    MarkupCanvas(view: canvas, image: preview, pageSize: size, scale: markupScale,
                                 tool: tool, color: UIColor(color), existing: startingInk,
                                 fingerDrawing: fingerDrawing, didEdit: queueDraft)
                        .allowsHitTesting(!saving)
                } else if failed {
                    ContentUnavailableView("无法预览此页", systemImage: "exclamationmark.triangle")
                } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            .navigationTitle("批注第 \(block.page + 1) 页").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        if dirty { confirmDiscard = true } else { dismiss() }
                    }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { saveMarkup() }.disabled(preview == nil || saving)
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button("撤销", systemImage: "arrow.uturn.backward") { canvas.undoManager?.undo() }
                    Button("重做", systemImage: "arrow.uturn.forward") { canvas.undoManager?.redo() }
                    Spacer()
                    ColorPicker("颜色", selection: $color, supportsOpacity: false).labelsHidden()
                    Picker("工具", selection: $tool) {
                        Image(systemName: "pencil").tag(0)
                        Image(systemName: "highlighter").tag(1)
                        Image(systemName: "eraser").tag(2)
                    }.pickerStyle(.segmented).frame(maxWidth: 190)
                }
            }
        }
        .interactiveDismissDisabled()
        .safeAreaInset(edge: .bottom) {
            if let commitError {
                VStack(alignment: .leading, spacing: 6) {
                    Label(commitError, systemImage: "exclamationmark.circle")
                        .font(.footnote)
                        .accessibilityIdentifier("reader-markup-save-error")
                    if draftKey != nil {
                        Button("保留草稿并返回") { saveMarkup(onlyDraft: true) }
                            .disabled(saving)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.regularMaterial)
            }
        }
        .confirmationDialog("丢弃未保存的批注？", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("丢弃批注", role: .destructive) { discardMarkup() }
            Button("继续编辑", role: .cancel) {}
        }
        .alert("无法处理批注草稿", isPresented: Binding(get: { draftError != nil }, set: { if !$0 { draftError = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(draftError ?? "") }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active && dirty && !saving { queueDraft(immediate: true) }
        }
        .task {
            var clean = block
            clean.mode = "single"
            clean.markupInk = nil
            guard let dimensions = try? Documents.markupSize(block, index: block.page, pdf: pdf),
                  let page = await DocumentRasterizer.shared.image(clean, preferredEdge: 2048) else { failed = true; return }
            startingInk = block.markupInk?[block.page]
            if let book {
                let scope = book.directory.standardizedFileURL.path + "|" + book.id.uuidString
                let source = block.data ?? Data(block.text.utf8)
                let documentID = clean.id, pageIndex = clean.page
                let oldInk = startingInk
                let (key, fingerprint) = await Task.detached(priority: .userInitiated) {
                    (DocumentMarkupDrafts.key(scope: scope, document: documentID, page: pageIndex, source: source),
                     DocumentMarkupDrafts.digest(oldInk))
                }.value
                draftKey = key
                base = fingerprint
                do {
                    if let recovered = try await DocumentMarkupDrafts.shared.read(key, base: base) {
                        if let bytes = recovered.ink { _ = try PKDrawing(data: bytes) }
                        startingInk = recovered.ink
                        dirty = true
                    }
                } catch { draftError = error.localizedDescription }
            }
            guard !Task.isCancelled else { return }
            size = dimensions
            preview = page
        }
    }

    private func inkOnPage() -> Data? {
        guard canvas.tag > 0, !canvas.drawing.strokes.isEmpty else { return nil }
        let scale = 1 / markupScale
        guard scale.isFinite, scale > 0 else { return nil }
        return canvas.drawing.transformed(using: CGAffineTransform(scaleX: scale, y: scale)).dataRepresentation()
    }

    private func queueDraft() { queueDraft(immediate: false) }

    private func queueDraft(immediate: Bool) {
        dirty = true
        guard !saving, let key = draftKey else { return }
        draftTask?.cancel()
        draftTask = Task {
            do {
                if !immediate { try await Task.sleep(for: .milliseconds(280)) }
                let payload = DocumentMarkupDrafts.Payload(base: base, ink: inkOnPage())
                try await DocumentMarkupDrafts.shared.write(payload, key: key)
            } catch is CancellationError {} catch { draftError = error.localizedDescription }
        }
    }

    private func saveMarkup(onlyDraft: Bool = false) {
        guard canvas.tag > 0, canvas.bounds.width > 0, !saving, !onlyDraft || draftKey != nil else { return }
        guard dirty else { dismiss(); return }
        saving = true
        draftTask?.cancel()
        let ink = inkOnPage()
        Task {
            defer { saving = false }
            do {
                try await ReaderMarkupSave.perform(ink, key: draftKey, base: base, onlyDraft: onlyDraft) {
                    try finish(ink)
                }
                dismiss()
            } catch ReaderMarkupSave.Failure.draft(let error) {
                draftError = error.localizedDescription
            } catch ReaderMarkupSave.Failure.notebook(let error) {
                commitError = error.localizedDescription
            } catch is CancellationError {} catch {
                draftError = error.localizedDescription
            }
        }
    }

    private func discardMarkup() {
        saving = true
        draftTask?.cancel()
        Task {
            defer { saving = false }
            do {
                if let key = draftKey { try await DocumentMarkupDrafts.shared.remove(key, base: base) }
                dismiss()
            } catch { draftError = error.localizedDescription }
        }
    }
}

/// Zoom the page container, not the drawing. Native undo can keep snapshots
/// in a single coordinate space across rotation, pinch, and Split View.
private final class MarkupScrollView: UIScrollView, UIScrollViewDelegate {
    let paper = UIView()
    private var viewport = CGSize.zero
    private var updatingFit = false

    init(canvas: PKCanvasView, image: UIImage, pageSize: CGSize) {
        super.init(frame: .zero)
        delegate = self
        contentInsetAdjustmentBehavior = .never
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        paper.frame = CGRect(origin: .zero, size: pageSize)
        paper.clipsToBounds = true
        contentSize = pageSize
        addSubview(paper)
        let preview = UIImageView(image: image)
        preview.contentMode = .scaleToFill
        preview.frame = paper.bounds
        paper.addSubview(preview)
        canvas.frame = paper.bounds
        paper.addSubview(canvas)
        let finger = NSNumber(value: UITouch.TouchType.direct.rawValue)
        pinchGestureRecognizer?.allowedTouchTypes = [finger]
        panGestureRecognizer.allowedTouchTypes = [finger]
    }

    required init?(coder: NSCoder) { fatalError("No storyboard") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !updatingFit, bounds.size != viewport, bounds.width > 0, bounds.height > 0 else { return }
        let oldMin = minimumZoomScale
        let ratio = viewport == .zero ? 1 : zoomScale / oldMin
        viewport = bounds.size
        let fit = min(bounds.width / paper.bounds.width, bounds.height / paper.bounds.height)
        guard fit.isFinite, fit > 0 else { return }
        updatingFit = true
        maximumZoomScale = max(maximumZoomScale, fit * 6)
        minimumZoomScale = fit
        setZoomScale(min(6, max(1, ratio)) * fit, animated: false)
        maximumZoomScale = fit * 6
        centerPaper()
        updatingFit = false
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { paper }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerPaper() }

    private func centerPaper() {
        let x = max(0, (bounds.width - paper.frame.width) / 2)
        let y = max(0, (bounds.height - paper.frame.height) / 2)
        let next = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
        if contentInset != next { contentInset = next }
    }
}

private struct MarkupCanvas: UIViewRepresentable {
    let view: PKCanvasView
    let image: UIImage
    let pageSize: CGSize
    let scale: CGFloat
    let tool: Int
    let color: UIColor
    let existing: Data?
    let fingerDrawing: Bool
    let didEdit: () -> Void

    func makeUIView(context: Context) -> MarkupScrollView {
        view.isOpaque = false
        view.backgroundColor = .clear
        view.isScrollEnabled = false
        view.contentInsetAdjustmentBehavior = .never
        let size = CGSize(width: pageSize.width * scale, height: pageSize.height * scale)
        let scroll = MarkupScrollView(canvas: view, image: image, pageSize: size)
        if let existing, let drawing = try? PKDrawing(data: existing) {
            view.drawing = drawing.transformed(using: CGAffineTransform(scaleX: scale, y: scale))
        }
        context.coordinator.lastDrawing = view.drawing
        view.delegate = context.coordinator
        view.tag = 1
        return scroll
    }

    func updateUIView(_ scroll: MarkupScrollView, context: Context) {
        context.coordinator.didEdit = didEdit
        let allowsFinger = fingerDrawing || UIDevice.current.userInterfaceIdiom == .phone
        let policy: PKCanvasViewDrawingPolicy = allowsFinger ? .anyInput : .pencilOnly
        if view.drawingPolicy != policy { view.drawingPolicy = policy }
        scroll.panGestureRecognizer.minimumNumberOfTouches = allowsFinger ? 2 : 1
        if tool == 2 {
            if !(view.tool is PKEraserTool) { view.tool = PKEraserTool(.vector) }
        } else {
            let type: PKInkingTool.InkType = tool == 1 ? .marker : .pen
            let width = max(0.5, (tool == 1 ? 15 : 2.8) * scale)
            let previous = view.tool as? PKInkingTool
            if previous?.inkType != type || previous?.color != color || previous?.width != width {
                view.tool = PKInkingTool(type, color: color, width: width)
            }
        }
    }

    @MainActor final class Coordinator: NSObject, PKCanvasViewDelegate {
        var lastDrawing = PKDrawing()
        var didEdit: (() -> Void)?

        func canvasViewDidBeginUsingTool(_ view: PKCanvasView) {
            LocalWorkScheduler.shared.nativeContact(view, active: true)
        }
        func canvasViewDidEndUsingTool(_ view: PKCanvasView) {
            LocalWorkScheduler.shared.nativeContact(view, active: false)
        }

        func canvasViewDrawingDidChange(_ view: PKCanvasView) {
            guard view.drawing != lastDrawing else { return }
            lastDrawing = view.drawing
            didEdit?()
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
}

/// Mounted for the selected video only. Navigation and drawing stay with the
/// canvas until the user explicitly starts playback over the poster.
struct BoardVideoPlayer: View {
    let block: BoardBlock
    @State private var player: AVPlayer?
    @State private var file: URL?
    @State private var loading = false
    @State private var failed = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if let player {
                DocumentVideo(player: player)
            } else if loading {
                ProgressView().controlSize(.large)
            } else {
                Button { failed = false; loading = true } label: {
                    Image(systemName: failed ? "arrow.clockwise.circle.fill" : "play.circle.fill")
                        .font(.system(size: 46)).symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.6))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(failed ? Text("重试") : Text("播放视频", tableName: "Documents"))
            }
        }
        .task(id: loading) {
            guard loading else { return }
            do {
                let url = try await Documents.videoFile(block)
                defer { if file != url { try? FileManager.default.removeItem(at: url) } }
                try Task.checkCancellation()
                let asset = AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
                guard try await asset.load(.isPlayable) else { throw DocumentError.unsupported }
                try Task.checkCancellation()
                let video = AVPlayer(playerItem: AVPlayerItem(asset: asset))
                file = url
                player = video
                if phase == .active { video.play() }
            } catch {
                if !Task.isCancelled { failed = true }
            }
            loading = false
        }
        .onChange(of: phase) { _, phase in if phase != .active { player?.pause() } }
        .onDisappear {
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            player = nil
            if let file { try? FileManager.default.removeItem(at: file) }
            file = nil
            loading = false
        }
    }
}

extension Documents {
    static func videoFile(_ block: BoardBlock) async throws -> URL {
        guard block.kind == .video, let data = block.data, data.count >= 12,
              data.count <= maxBytes else { throw DocumentError.invalid }
        let atom = String(decoding: data.dropFirst(4).prefix(4), as: UTF8.self)
        let ext: String
        if data.starts(with: [0x1a, 0x45, 0xdf, 0xa3]) { ext = "webm" }
        else if data.starts(with: Data("OggS".utf8)) { ext = "ogv" }
        else if ["ftyp", "moov", "mdat", "wide", "free"].contains(atom) {
            ext = block.videoType == "video/quicktime" ? "mov" : "mp4"
        } else { throw DocumentError.unsupported }
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + "." + ext)
        try Task.checkCancellation()
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        return file
    }
}

private struct DocumentVideo: View {
    let player: AVPlayer
    @State private var rate: Float = 1

    var body: some View {
        VideoPlayer(player: player)
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 14) {
                    Button { shift(-10) } label: { Image(systemName: "gobackward.10") }
                    Menu {
                        ForEach([0.5, 0.75, 1, 1.25, 1.5, 2], id: \.self) { value in
                            Button {
                                rate = Float(value)
                                player.defaultRate = rate
                                if player.rate != 0 { player.rate = rate }
                            } label: { Text(verbatim: value.formatted() + "×") }
                        }
                    } label: { Text(verbatim: rate.formatted() + "×").monospacedDigit() }
                    Button { shift(10) } label: { Image(systemName: "goforward.10") }
                }
                .padding(10).background(.ultraThinMaterial, in: Capsule()).padding(8)
            }
            .onAppear { rate = player.defaultRate }
    }

    private func shift(_ increment: Double) {
        let time = player.currentTime().seconds
        guard time.isFinite else { return }
        let duration = player.currentItem?.duration.seconds ?? .infinity
        let target = min(duration.isFinite ? duration : .infinity, max(0, time + increment))
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
    }
}

private struct DocumentNavigator: View {
    @Binding var block: BoardBlock
    let book: Notebook?
    let count: Int
    let chapters: [String]
    let snapshot: URL?
    let jump: (Int, CGRect?) -> Void
    @State private var markedBounds = [Int: CGRect]()
    @AppStorage("readerThumbnails") private var thumbnails = true
    @State private var readerText = NavigatorTextReader()
    @Environment(\.dismiss) private var dismiss
    @State private var filter = 0
    @State private var query = ""
    @State private var hits: [Int]?
    @State private var searching = false

    private var indices: [Int] {
        let pages = hits ?? Array(0..<count)
        if filter == 1 { return pages.filter { block.bookmarks?.contains($0) == true } }
        if filter == 2 { return pages.filter { block.notes[$0] != nil || block.markupInk?[$0] != nil } }
        if filter == 3 { return pages.filter { block.chapterNames?[$0] != nil } }
        return pages
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                Picker("目录", selection: $filter) {
                    Text("页码", tableName: "Documents").tag(0)
                    Text("书签").tag(1)
                    Text("批注").tag(2)
                    if block.chapterNames?.isEmpty == false { Text("章节", tableName: "Documents").tag(3) }
                }.pickerStyle(.segmented).padding(.horizontal)
                if searching { ProgressView() }
                if indices.isEmpty && !searching {
                    ContentUnavailableView("没有符合条件的页面", systemImage: "doc.text.magnifyingglass")
                } else {
                    ScrollViewReader { proxy in
                        Group {
                            if block.kind == .pdf && thumbnails {
                                ScrollView {
                                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 130, maximum: 210), spacing: 16)],
                                              spacing: 20) {
                                        ForEach(indices, id: \.self) { index in
                                            Button { select(index) } label: {
                                                ReaderThumbnail(block: block, index: index)
                                            }.buttonStyle(.plain).id(index)
                                        }
                                    }.padding()
                                }.background(Color(uiColor: .systemGroupedBackground))
                            } else {
                                List(indices, id: \.self) { index in
                                    Button { select(index) } label: { row(index) }.id(index)
                                }
                            }
                        }.onAppear { proxy.scrollTo(block.page, anchor: .center) }
                         .onChange(of: thumbnails) { _, _ in proxy.scrollTo(block.page, anchor: .center) }
                    }
                }
            }
            .navigationTitle("目录").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if block.kind == .pdf {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { thumbnails.toggle() } label: {
                            if thumbnails { Label("文字列表", systemImage: "list.bullet") }
                            else { Label("缩略图", systemImage: "square.grid.2x2") }
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .searchable(text: $query, prompt: "搜索")
            .task(id: query) { await search() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                // Drop only this navigator's derived state, not its onscreen PDFView or thumbnails.
                Task { await readerText.trim() }
            }
        }
    }

    private func select(_ index: Int) {
        jump(index, markedBounds[index])
        dismiss()
    }

    private func row(_ index: Int) -> some View {
        HStack {
            Text("第 \(index + 1) 页").monospacedDigit()
            if let title = block.chapterNames?[index] { Text(title).fontWeight(.medium).lineLimit(1) }
            else if let note = block.notes[index], !note.isEmpty { Text(note).foregroundStyle(.secondary).lineLimit(1) }
            else if chapters.indices.contains(index), !chapters[index].hasPrefix("\u{2}") {
                Text(String(chapters[index].prefix(90))).foregroundStyle(.secondary).lineLimit(1)
            } else if block.kind == .pdf {
                PageSummary(source: readerText, snapshot: snapshot, bytes: block.data, index: index)
            }
            Spacer()
            if block.markupInk?[index] != nil { Image(systemName: "pencil.tip") }
            if block.bookmarks?.contains(index) == true { Image(systemName: "bookmark.fill") }
            if markedBounds[index] != nil { Image(systemName: "pencil.tip").accessibilityLabel("手写批注") }
            if block.page == index { Image(systemName: "checkmark") }
        }
    }

    private func search() async {
        let term = query.tutorTrim
        markedBounds = [:]
        guard !term.isEmpty else { hits = nil; searching = false; return }
        searching = true
        do { try await Task.sleep(nanoseconds: 220_000_000) } catch { return }
        let source = block
        var marked = Set<Int>()
        if InkOptions.enabled, let book {
            let rows = try? await BoardSearchIndex.shared.search(book, query: BoardSearchIndex.fold(term), recognize: true,
                                                                limit: 2000, cachedOnly: true, source: .annotation, block: source.id)
            guard !Task.isCancelled else { return }
            for hit in rows ?? [] {
                guard let page = hit.page, let bounds = hit.bounds else { continue }
                if marked.insert(page).inserted { markedBounds[page] = bounds }
            }
        }
        let results = await readerText.matches(term, count: count, pdf: source.kind == .pdf,
                                               snapshot: snapshot, bytes: source.data, chapters: chapters,
                                               notes: source.notes, titles: source.chapterNames ?? [:], marked: marked)
        if !Task.isCancelled { hits = results; searching = false }
    }
}

// Text summaries and searches share one background parser while this navigator is open.
// PDFView keeps a separate PDFDocument on its own executor. No full-page text is retained here.
private actor NavigatorTextReader {
    private var document: PDFDocument?
    private var summaries = [Int: String]()
    private var searches = 0
    private var trimAfterSearch = false
    private var lastRead = ContinuousClock.now
    private var idleRelease: Task<Void, Never>?

    private func releaseWhenIdle() {
        guard document != nil, searches == 0 else { return }
        lastRead = .now
        let stamp = lastRead
        idleRelease?.cancel()
        idleRelease = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            await self?.releaseIfCurrent(stamp)
        }
    }

    private func releaseIfCurrent(_ stamp: ContinuousClock.Instant) {
        guard stamp == lastRead, searches == 0 else { return }
        document = nil
        idleRelease = nil
    }

    private func open(_ snapshot: URL?, _ bytes: Data?) -> PDFDocument? {
        if document == nil { document = try? Documents.readerPDF(snapshot: snapshot, fallback: bytes) }
        return document
    }

    func trim() {
        idleRelease?.cancel()
        idleRelease = nil
        summaries.removeAll()
        if searches == 0 { document = nil }
        else { trimAfterSearch = true }
    }

    func summary(_ index: Int, snapshot: URL?, bytes: Data?) -> String {
        if let value = summaries[index] { return value }
        guard !Task.isCancelled else { return "" }
        let value = autoreleasepool {
            String((open(snapshot, bytes)?.page(at: index)?.string ?? "").prefix(90))
        }
        summaries[index] = value
        releaseWhenIdle()
        return value
    }

    func matches(_ term: String, count: Int, pdf: Bool, snapshot: URL?, bytes: Data?, chapters: [String],
                 notes: [Int: String], titles: [Int: String], marked: Set<Int>) async -> [Int] {
        guard !Task.isCancelled else { return [] }
        searches += 1
        defer {
            searches -= 1
            if searches == 0 {
                if trimAfterSearch { trimAfterSearch = false; document = nil }
                else { releaseWhenIdle() }
            }
        }
        let reader = pdf ? open(snapshot, bytes) : nil
        var found = [Int]()
        for index in 0..<count {
            guard !Task.isCancelled else { return [] }
            let hit = autoreleasepool {
                let content = chapters.indices.contains(index) ? chapters[index] : reader?.page(at: index)?.string ?? ""
                return content.localizedStandardContains(term) || notes[index]?.localizedStandardContains(term) == true ||
                    titles[index]?.localizedStandardContains(term) == true || marked.contains(index)
            }
            if hit { found.append(index) }
            // Let visible text rows and newer queries run between short batches.
            if index % 4 == 3 { await Task.yield() }
        }
        return found
    }
}

private struct PageSummary: View {
    let source: NavigatorTextReader
    let snapshot: URL?
    let bytes: Data?
    let index: Int
    @State private var value = ""
    var body: some View {
        Text(value).foregroundStyle(.secondary).lineLimit(1)
            .task(id: index) {
                let text = await source.summary(index, snapshot: snapshot, bytes: bytes)
                if !Task.isCancelled { value = text }
            }
    }
}

private struct ReaderThumbnail: View {
    let block: BoardBlock
    let index: Int
    @State private var image: UIImage?
    @State private var failed = false
    private var current: Bool { index == block.page }
    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                Color.white
                if let image { Image(uiImage: image).resizable().scaledToFit() }
                else if failed { Image(systemName: "doc.badge.ellipsis").foregroundStyle(.gray) }
                else { ProgressView().tint(.gray) }
            }
            .aspectRatio(0.74, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(current ? Color.accentColor : .secondary.opacity(0.22), lineWidth: current ? 3 : 1))
            .shadow(color: .black.opacity(0.08), radius: 4, y: 2)
            HStack(spacing: 5) {
                Text("第 \(index + 1) 页").monospacedDigit().lineLimit(1)
                if block.pageInk?[index] != nil { Image(systemName: "pencil.tip").accessibilityLabel("批注") }
                if block.bookmarks?.contains(index) == true { Image(systemName: "bookmark.fill").accessibilityLabel("书签") }
            }.font(.subheadline).foregroundStyle(current ? Color.accentColor : Color.primary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(current ? .isSelected : [])
        .task(id: index) {
            guard image == nil else { return }
            do { try await Task.sleep(for: .milliseconds(55)) } catch { return }
            var leaf = block
            leaf.page = index
            leaf.mode = "single"
            let result = await DocumentRasterizer.shared.image(leaf, preferredEdge: 320)
            guard !Task.isCancelled else { return }
            failed = result == nil
            image = result
        }
        .onDisappear { image = nil }
    }
}

/// The scene restoration payload is a random ticket only. A reference cannot
/// re-open a private file on launch or write page changes back to the original.
@MainActor
struct ReferenceWindow: View {
    private struct Snapshot {
        let item: BoardBlock
        let book: UUID
        let workspace: String
        let generation: UInt64
    }
    private static var waiting: [UUID: Snapshot] = [:]
    static func offer(_ item: BoardBlock, book: UUID, workspace: String, generation: UInt64) -> UUID {
        let id = UUID()
        waiting[id] = Snapshot(item: item, book: book, workspace: workspace, generation: generation)
        Task {
            try? await Task.sleep(for: .seconds(20))
            waiting[id] = nil
        }
        return id
    }

    let ticket: UUID?
    @ObservedObject var library: Library
    @ObservedObject var account: CloudAccount
    @State private var snapshot: Snapshot?
    @State private var pdf: PDFDocument?
    @State private var page = 0
    @State private var position = ReaderPosition()
    @State private var loading = true
    @Environment(\.dismiss) private var dismiss

    private func authorized(_ value: Snapshot) -> Bool {
        !account.workspaceLocked && value.workspace == library.workspace &&
        value.generation == account.generation && library.books.contains { $0.id == value.book && !$0.archived }
    }
    private var valid: Bool { snapshot.map(authorized) == true }

    private func pageControls(count: Int) -> some View {
        let selection = Binding<Double>(get: { Double(page) }, set: { page = Int($0) })
        return HStack {
            Text("只读快照").foregroundStyle(.secondary)
            if count > 1 {
                Slider(value: selection, in: 0...Double(count - 1), step: 1)
                    .accessibilityLabel(Text("页码", tableName: "Documents"))
            }
            Text("\(page + 1) / \(count)").monospacedDigit()
        }.padding().background(.regularMaterial)
    }

    var body: some View {
        NavigationStack {
            Group {
                if valid, let snapshot, let pdf {
                    PDFReader(document: pdf, page: $page, mode: "single",
                              ink: snapshot.item.pageInk ?? [:], position: position, mark: nil)
                        .navigationTitle(snapshot.item.title)
                        .safeAreaInset(edge: .bottom) { pageControls(count: pdf.pageCount) }
                } else if loading { ProgressView() }
                else { ContentUnavailableView("请从画板重新打开参考资料", systemImage: "doc") }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("关闭") { dismiss() } }
        }
        .privacySensitive()
        .task(id: ticket) {
            defer { loading = false }
            guard let ticket, let value = Self.waiting.removeValue(forKey: ticket), authorized(value),
                  let document = try? Documents.document(value.item.data) else { return }
            page = min(max(value.item.page, 0), document.pageCount - 1)
            snapshot = value
            pdf = document
        }
        .onChange(of: valid) { _, allowed in
            if !allowed { snapshot = nil; pdf = nil; dismiss() }
        }
    }
}
