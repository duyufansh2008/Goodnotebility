import PDFKit
import PencilKit
import SwiftUI

struct PageMarkup: View {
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
                        #if DEBUG && targetEnvironment(simulator)
                        .accessibilityValue(Text(verbatim: book.map {
                            ProcessInfo.processInfo.environment["MW_UI_SPREAD_B"] == $0.id.uuidString && dirty ? "edited" : ""
                        } ?? ""))
                        #endif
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
