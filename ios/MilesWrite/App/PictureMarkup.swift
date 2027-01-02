import SwiftUI
import Observation
import PaperKit
import PencilKit

@available(iOS 26, *)
private struct PictureSurface: UIViewControllerRepresentable {
    let controller: PaperMarkupViewController
    func makeUIViewController(context: Context) -> PaperMarkupViewController { controller }
    func updateUIViewController(_ view: PaperMarkupViewController, context: Context) {}
}

/// Compare the opened value, not UndoManager's availability: a new image is
/// clean on load, and undoing back to the opened markup is clean again.
@available(iOS 26, *)
@MainActor @Observable
final class PictureMarkupDraft {
    let opening: PaperMarkup
    private var restoredOpening: PaperMarkup?

    init(opening: PaperMarkup) {
        self.opening = opening
    }

    func hasChanges(_ markup: PaperMarkup?) -> Bool {
        guard let markup else { return true }
        return markup != opening && markup != restoredOpening
    }

    // PaperKit may recreate the outer document identity when installing an
    // earlier value. Compare a temporary value with that identity aligned;
    // do not change the live document or ignore any of its editable contents.
    // On iOS 26 the identity is not publicly writable: require exact equality.
    static func matchesRestoredContent(_ actual: PaperMarkup, requested: PaperMarkup) -> Bool {
        if actual == requested { return true }
        if #available(iOS 27, *) {
            var comparable = actual
            comparable.id = requested.id
            return comparable == requested
        }
        return false
    }

    // Only an application-registered undo/redo restoring a snapshot that was
    // known clean when captured may provide a new, exact clean witness.
    fileprivate func acknowledgeOpeningRestoration(_ requested: PaperMarkup,
                                                    replacing prior: PaperMarkup,
                                                    actual: PaperMarkup?) {
        guard let actual, actual != prior,
              Self.matchesRestoredContent(requested, requested: opening),
              Self.matchesRestoredContent(actual, requested: requested),
              hasChanges(actual) else { return }
        restoredOpening = actual
    }
}

/// An independent, bounded markup document. The first save creates a copy;
/// subsequent saves replace only that copy via the board's regular undo stack.
@available(iOS 26, *)
struct PictureMarkup: View {
    let source: BoardBlock
    let save: (BoardBlock) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var controller: PaperMarkupViewController?
    @State private var draft: PictureMarkupDraft?
    @State private var confirmDiscard = false
    @State private var working = false
    @State private var issue: String?
    @State private var caption = ""
    @State private var addingText = false

    // PaperMarkupViewController.markup is observable on iOS 26 and later.
    // Reading the live value also covers native handwriting/selection edits,
    // and changes made by the native or our own registered undo commands.
    private var hasUnsavedChanges: Bool {
        draft?.hasChanges(controller?.markup) ?? false
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                if let controller {
                    PictureSurface(controller: controller)
                        .background(Color(uiColor: .secondarySystemBackground))
                        .onAppear {
                            DispatchQueue.main.async {
                                if let bounds = controller.markup?.bounds {
                                    controller.setContentVisibleFrame(bounds, animated: false)
                                }
                            }
                        }
                    tools(controller)
                } else if issue == nil { ProgressView() }
                if let issue { Text(issue).foregroundStyle(.secondary).font(.footnote) }
            }
            .disabled(working)
            .navigationTitle("图片批注").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { requestExit() }.disabled(working)
                        .accessibilityIdentifier("picture-markup-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(source.milesPaper == nil ? "保存副本" : "保存") {
                        working = true
                        Task { await commit() }
                    }.disabled(working || controller == nil)
                        .accessibilityIdentifier("picture-markup-save")
                }
            }
            .alert("添加文字", isPresented: $addingText) {
                TextField("文字", text: $caption)
                Button("取消", role: .cancel) {}
                Button("添加") { addLabel() }.disabled(caption.isEmpty)
            }
            .task { await open() }
        }
        // Prevent the system sheet gesture for a changed draft. Cancel remains
        // available with explicit Continue / Discard actions. Clean sheets can
        // still be dismissed with the usual gesture, without another prompt.
        .interactiveDismissDisabled(working || hasUnsavedChanges)
        .alert(Text("放弃未保存的图片批注？", tableName: "Canvas"), isPresented: $confirmDiscard) {
            Button(role: .destructive) { dismiss() } label: {
                Text("放弃图片批注", tableName: "Canvas")
            }
            Button(role: .cancel) {} label: {
                Text("继续编辑图片", tableName: "Canvas")
            }
        }
    }

    private func requestExit() {
        guard !working else { return }
        // Read the controller again at the action boundary, rather than trusting
        // a cached flag or a possibly delayed view refresh.
        if hasUnsavedChanges { confirmDiscard = true }
        else { dismiss() }
    }

    private func tools(_ editor: PaperMarkupViewController) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 20) {
                Button("选择", systemImage: "cursorarrow") { editor.directTouchMode = .selection }
                Button("笔", systemImage: "pencil") {
                    editor.directTouchMode = .drawing
                    editor.drawingTool = PKInkingTool(.pen, color: .systemRed, width: 4)
                }
                Button("荧光笔", systemImage: "highlighter") {
                    editor.directTouchMode = .drawing
                    editor.drawingTool = PKInkingTool(.marker, color: .systemYellow, width: 22)
                }
                Button("橡皮", systemImage: "eraser") {
                    editor.directTouchMode = .drawing
                    editor.drawingTool = PKEraserTool(.bitmap)
                }
                Button("添加文字", systemImage: "textformat") { caption = ""; addingText = true }
                Button("矩形", systemImage: "rectangle") { addShape(.rectangle) }
                    .accessibilityIdentifier("picture-markup-rectangle")
                Button("椭圆", systemImage: "oval") { addShape(.ellipse) }
                Button("撤销", systemImage: "arrow.uturn.backward") { editor.undoManager?.undo() }
                    .accessibilityIdentifier("picture-markup-undo")
                Button("重做", systemImage: "arrow.uturn.forward") { editor.undoManager?.redo() }
            }.labelStyle(.iconOnly).font(.title3).buttonStyle(.bordered).padding(.horizontal)
        }.padding(.bottom, 8)
            .accessibilityIdentifier("picture-markup-tools")
    }

    private func insertion(_ bounds: CGRect) -> CGRect {
        CGRect(x: bounds.midX - bounds.width * 0.25, y: bounds.midY - bounds.height * 0.1,
               width: bounds.width * 0.5, height: bounds.height * 0.2)
    }

    private func addLabel() {
        guard var page = controller?.markup else { return }
        let rect = insertion(page.bounds)
        let label = NSAttributedString(string: String(caption.prefix(256)), attributes: [
            .foregroundColor: UIColor.systemRed, .font: UIFont.boldSystemFont(ofSize: min(48, max(12, rect.height / 3)))
        ])
        page.insertNewTextbox(attributedText: label, frame: rect, rotation: 0)
        replace(page)
    }

    private func addShape(_ shape: ShapeConfiguration.Shape) {
        guard var page = controller?.markup else { return }
        let style = ShapeConfiguration(type: shape, fillColor: nil, strokeColor: UIColor.systemRed.cgColor, lineWidth: 4)
        let rect = insertion(page.bounds)
        page.insertNewShape(configuration: style, frame: rect, rotation: 0)
        replace(page)
    }

    private func replace(_ page: PaperMarkup) {
        guard let controller else { return }
        if let draft {
            Self.install(page, in: controller, tracking: draft, history: controller.undoManager)
        } else {
            Self.install(page, in: controller)
        }
    }

    private static func install(_ page: PaperMarkup, in controller: PaperMarkupViewController) {
        guard let previous = controller.markup else { return }
        install(page, replacing: previous, in: controller, tracking: nil,
                history: controller.undoManager, restoringOpening: false)
    }

    private func open() async {
        guard controller == nil else { return }
        do {
            let page: PaperMarkup
            if let raw = source.milesPaper {
                page = try PaperMarkup(dataRepresentation: raw)
            } else {
                guard let preview = await DocumentRasterizer.shared.image(source, preferredEdge: 2048),
                      let image = preview.cgImage, !Task.isCancelled else { throw DocumentError.invalid }
                let bounds = CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height))
                var document = PaperMarkup(bounds: bounds)
                document.insertNewImage(image, frame: bounds, rotation: 0)
                page = document
            }
            guard page.bounds.origin == .zero, (1...2048).contains(page.bounds.width),
                  (1...2048).contains(page.bounds.height) else { throw DocumentError.invalid }
            let editor = PaperMarkupViewController(markup: page, supportedFeatureSet: .latest)
            editor.isEditable = true
            editor.directTouchMode = .selection
            editor.drawingTool = PKInkingTool(.pen, color: .systemRed, width: 4)
            editor.loadViewIfNeeded()
            guard let opening = editor.markup else { throw DocumentError.invalid }
            draft = PictureMarkupDraft(opening: opening)
            controller = editor
        } catch { issue = error.localizedDescription }
    }

    static func install(_ page: PaperMarkup, in controller: PaperMarkupViewController,
                        tracking draft: PictureMarkupDraft?, history: UndoManager?) {
        guard let previous = controller.markup else { return }
        install(page, replacing: previous, in: controller, tracking: draft,
                history: history, restoringOpening: false)
    }

    private static func install(_ page: PaperMarkup, replacing previous: PaperMarkup,
                                in controller: PaperMarkupViewController,
                                tracking draft: PictureMarkupDraft?, history: UndoManager?,
                                restoringOpening: Bool) {
        let previousWasOpening = draft?.hasChanges(previous) == false
        history?.registerUndo(withTarget: controller) { [weak draft, weak history] editor in
            guard let current = editor.markup else { return }
            Self.install(previous, replacing: current, in: editor, tracking: draft, history: history,
                         restoringOpening: previousWasOpening)
        }
        controller.markup = page
        controller.directTouchMode = .selection
        if restoringOpening {
            draft?.acknowledgeOpeningRestoration(page, replacing: previous, actual: controller.markup)
        }
    }

    private func commit() async {
        defer { working = false }
        guard let page = controller?.markup else { return }
        do {
            let raw = try await page.dataRepresentation()
            guard raw.count <= 16 * 1024 * 1024 else { throw TutorError(String(localized: "批注文件超过 16 MB，请减少批注后重试。", table: "Canvas")) }
            let bounds = page.bounds
            guard bounds.origin == .zero, (1...2048).contains(bounds.width), (1...2048).contains(bounds.height),
                  let context = CGContext(data: nil, width: Int(bounds.width), height: Int(bounds.height),
                                          bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw DocumentError.invalid }
            context.translateBy(x: 0, y: bounds.height)
            context.scaleBy(x: 1, y: -1)
            await page.draw(in: context, frame: bounds, options: .init(darkUserInterfaceStyle: false, layoutRightToLeft: false))
            guard let image = context.makeImage(), let png = UIImage(cgImage: image).pngData() else { throw DocumentError.invalid }
            var output = source
            if source.milesPaper == nil {
                output.id = UUID().uuidString
                output.frame.origin.x += output.frame.width + 24
            }
            output.data = png
            output.thumbnail = nil
            output.milesPaper = raw
            guard output.valid else { throw DocumentError.invalid }
            try save(output)
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}
