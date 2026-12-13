import AVKit
import PDFKit
import PencilKit
import QuickLook
import SwiftUI

struct DocumentReader: View {
    @Binding var block: BoardBlock
    var drawing = PKDrawing()
    @Environment(\.dismiss) private var dismiss
    @State private var source: URL?
    @State private var annotated: URL?
    @State private var player: AVPlayer?
    @State private var pdf: PDFDocument?
    @State private var chapters: [String] = []
    @State private var annotating = false
    @State private var takingNote = false
    @State private var error: String?
    @State private var directory = PreviewFolder()
    @State private var revision = UUID()
    @State private var exporting = false

    @State private var showOriginal = false
    private var count: Int { pdf?.pageCount ?? block.webPages?.count ?? chapters.count }

    var body: some View {
        NavigationStack {
            Group {
                if let pdf {
                    PDFReader(document: pdf, page: $block.page, mode: block.mode, ink: block.pageInk ?? [:])
                        .id(block.mode + revision.uuidString)
                } else if let player {
                    VideoPlayer(player: player)
                } else if !showOriginal && block.webPages != nil {
                    DocumentView(block: block)
                } else if !showOriginal && chapters.indices.contains(block.page) {
                    let content = chapters[block.page]
                    if content.hasPrefix("\u{2}") {
                        DocumentView(block: block)
                    } else {
                        ScrollView {
                            Text(content).textSelection(.enabled)
                                .font(.system(.title3, design: .serif)).lineSpacing(8)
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
                                           description: Text("可从右上角分享原文件。"))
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
                    if pdf != nil {
                        Button { annotating = true } label: { Label("批注", systemImage: "pencil.tip.crop.circle") }
                        Menu {
                            Picker("阅读方式", selection: $block.mode) {
                                Text("单页").tag("single")
                                Text("双页").tag("double")
                                Text("翻页").tag("flip")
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
                    if let source {
                        Menu {
                            ShareLink(item: source) { Label("分享原文件", systemImage: "square.and.arrow.up") }
                            if pdf != nil {
                                Button { exportPDF() } label: { Label("导出批注 PDF", systemImage: "doc.richtext") }.disabled(exporting)
                            }
                        } label: { Label("分享", systemImage: "square.and.arrow.up") }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if count > 1 && !showOriginal { rail }
            }
            .sheet(isPresented: $takingNote) {
                NavigationStack {
                    TextEditor(text: Binding(
                        get: { block.notes[block.page] ?? "" },
                        set: { block.notes[block.page] = $0.isEmpty ? nil : String($0.prefix(4000)) }
                    ))
                    .padding().navigationTitle("第 \(block.page + 1) 页笔记")
                    .toolbar { Button("完成") { takingNote = false } }
                }.presentationDetents([.medium, .large])
            }
            .fullScreenCover(isPresented: $annotating) {
                if let page = pdf?.page(at: block.page) {
                    PageMarkup(page: page, ink: block.pageInk?[block.page]) { bytes in
                        var map = block.pageInk ?? [:]
                        map[block.page] = bytes
                        block.pageInk = map
                        revision = UUID()
                    }
                }
            }
            .sheet(isPresented: Binding(get: { annotated != nil }, set: { if !$0 { annotated = nil } })) {
                if let annotated { ActivitySheet(url: annotated) }
            }
            .alert("无法处理文件", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好") { if source == nil { dismiss() } }
            } message: { Text(error ?? "") }
            .task { await open() }
        }
        .onDisappear { player?.pause() }
    }

    private var rail: some View {
        HStack(spacing: 16) {
            Button { block.page -= 1 } label: { Label("上一页", systemImage: "chevron.left") }
                .disabled(block.page <= 0)
            Slider(value: Binding(get: { Double(block.page) }, set: { block.page = Int($0) }),
                   in: 0...Double(count - 1), step: 1)
                .accessibilityLabel("页码")
            Text("\(block.page + 1) / \(count)").monospacedDigit().font(.footnote)
            Button { block.page += 1 } label: { Label("下一页", systemImage: "chevron.right") }
                .disabled(block.page >= count - 1)
        }
        .labelStyle(.iconOnly).padding(.horizontal, 20).frame(height: 54)
        .frame(maxWidth: 640)
        .modifier(ReaderGlass())
        .padding()
    }

    private func open() async {
        guard source == nil else { return }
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
            switch block.kind {
            case .pdf:
                pdf = try Documents.document(bytes)
            case .epub:
                if block.text.isEmpty {
                    block.text = try await Task.detached {
                        try DocumentPackage(bytes).book().pages.joined(separator: "\u{c}")
                    }.value
                }
                chapters = block.text.components(separatedBy: "\u{c}")
            case .word, .presentation:
                if block.webPages == nil && !block.text.isEmpty {
                    chapters = block.text.components(separatedBy: "\u{c}")
                    showOriginal = QLPreviewController.canPreview(file as NSURL)
                }
            case .video:
                let asset = AVURLAsset(url: file)
                if try await asset.load(.isPlayable) { player = AVPlayer(playerItem: AVPlayerItem(asset: asset)) }
            default: break
            }
            block.page = max(0, min(block.page, count - 1))
            source = file
        } catch { self.error = error.localizedDescription }
    }

    private func exportPDF() {
        guard !exporting else { return }
        exporting = true
        let snapshot = block
        Task {
            defer { exporting = false }
            do {
                let bytes = try await Task.detached(priority: .userInitiated) { [drawing] in
                    try Documents.annotatedPDF(snapshot, drawing: drawing)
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

private struct QuickReader: UIViewControllerRepresentable {
    let url: URL
    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(_ url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
    }
    func makeCoordinator() -> Coordinator { Coordinator(url) }
    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: QLPreviewController, context: Context) {}
}

private struct PDFReader: UIViewRepresentable {
    let document: PDFDocument
    @Binding var page: Int
    let mode: String
    let ink: [Int: Data]

    final class Coordinator: NSObject, PDFPageOverlayViewProvider {
        let selection: Binding<Int>
        let ink: [Int: Data]
        var updating = false
        init(_ page: Binding<Int>, _ ink: [Int: Data]) {
            selection = page
            self.ink = ink
        }
        func pdfView(_ view: PDFView, overlayViewFor page: PDFPage) -> UIView? {
            guard let document = view.document, let data = ink[document.index(for: page)],
                  let drawing = try? PKDrawing(data: data) else { return nil }
            let size = Documents.pageSize(page)
            let density = min(3, 2048 / max(1, size.width, size.height))
            let image = drawing.image(from: CGRect(origin: .zero, size: size), scale: density)
            let overlay = UIImageView(image: image)
            overlay.isUserInteractionEnabled = false
            return overlay
        }
        @objc func changed(_ notification: Notification) {
            guard !updating, let view = notification.object as? PDFView,
                  let page = view.currentPage, let document = view.document else { return }
            let index = document.index(for: page)
            guard index != NSNotFound, selection.wrappedValue != index else { return }
            selection.wrappedValue = index
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($page, ink) }
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = mode == "double" ? .twoUpContinuous : mode == "flip" ? .singlePage : .singlePageContinuous
        view.displaysAsBook = false
        view.pageOverlayViewProvider = context.coordinator
        view.displayDirection = mode == "flip" ? .horizontal : .vertical
        if mode == "flip" { view.usePageViewController(true) }
        view.autoScales = true
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.changed(_:)),
                                               name: .PDFViewPageChanged, object: view)
        return view
    }
    func updateUIView(_ view: PDFView, context: Context) {
        context.coordinator.updating = true
        defer { context.coordinator.updating = false }
        if view.document !== document { view.document = document }
        if let target = document.page(at: page), target !== view.currentPage { view.go(to: target) }
    }
    static func dismantleUIView(_ view: PDFView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
    }
}

private struct PageMarkup: View {
    let page: PDFPage
    let ink: Data?
    let save: (Data?) -> Void
    @State private var canvas = PKCanvasView()
    @State private var erasing = false
    @Environment(\.dismiss) private var dismiss
    private var size: CGSize { Documents.pageSize(page) }

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                let fitted = Documents.fit(size, in: proxy.size)
                ZStack {
                    Image(uiImage: page.thumbnail(of: CGSize(width: 2048, height: 2048), for: .cropBox))
                        .resizable().scaledToFit()
                    MarkupCanvas(canvas: canvas, ink: ink, scale: fitted.width / size.width, erasing: erasing)
                }
                .frame(width: fitted.width, height: fitted.height)
                .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
            }
            .navigationTitle("本页批注")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { canvas.undoManager?.undo() } label: { Label("撤销", systemImage: "arrow.uturn.backward") }
                    Button { erasing.toggle() } label: {
                        Label(erasing ? "钢笔" : "橡皮擦", systemImage: erasing ? "pencil.tip" : "eraser")
                    }
                    Button("保存") {
                        let factor = size.width / max(1, canvas.bounds.width)
                        let ink = canvas.drawing.transformed(using: CGAffineTransform(scaleX: factor, y: factor))
                        save(ink.strokes.isEmpty ? nil : ink.dataRepresentation())
                        dismiss()
                    }
                }
            }
        }
    }
}

private struct MarkupCanvas: UIViewRepresentable {
    let canvas: PKCanvasView
    let ink: Data?
    let scale: CGFloat
    let erasing: Bool
    final class Coordinator { var previous: CGFloat = 1 }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> PKCanvasView {
        canvas.isOpaque = false
        canvas.backgroundColor = .clear
        canvas.drawingPolicy = .anyInput
        canvas.isScrollEnabled = false
        if let ink, let drawing = try? PKDrawing(data: ink) { canvas.drawing = drawing }
        return canvas
    }
    func updateUIView(_ view: PKCanvasView, context: Context) {
        if scale > 0, context.coordinator.previous != scale {
            let ratio = scale / context.coordinator.previous
            view.drawing = view.drawing.transformed(using: CGAffineTransform(scaleX: ratio, y: ratio))
            context.coordinator.previous = scale
        }
        if erasing { view.tool = PKEraserTool(.bitmap) }
        else { view.tool = PKInkingTool(.pen, color: .systemRed, width: 2.4) }
    }
}
