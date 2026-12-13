import PencilKit
import SwiftUI

enum Instrument: String, CaseIterable {
    case pen = "钢笔"
    case marker = "荧光笔"
    case eraser = "橡皮擦"
    case lasso = "套索"

    var symbol: String {
        switch self {
        case .pen: return "pencil.tip"
        case .marker: return "highlighter"
        case .eraser: return "eraser"
        case .lasso: return "lasso"
        }
    }

    var tool: PKTool {
        switch self {
        case .pen: return PKInkingTool(.pen, color: .black, width: 2.5)
        case .marker: return PKInkingTool(.marker, color: UIColor(red: 0.99, green: 0.84, blue: 0.20, alpha: 1), width: 18)
        case .eraser: return PKEraserTool(.bitmap)
        case .lasso: return PKLassoTool()
        }
    }
}

@MainActor
final class CanvasController: UIViewController, ObservableObject, PKCanvasViewDelegate {
    enum Status: String {
        case saved = "已保存到本机"
        case pending = "待保存"
        case failed = "保存失败，点按重试"
        case unreadable = "无法读取画板，原文件已保留"
    }

    let canvas = PKCanvasView()
    private let store: BoardStore
    private var ready = false
    private var pendingSave: Task<Void, Never>?
    @Published private(set) var status = Status.saved
    @Published private(set) var zoomPercent = 100
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published var instrument = Instrument.pen {
        didSet { canvas.tool = instrument.tool }
    }

    init(store: BoardStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("No storyboard") }

    override func loadView() {
        view = canvas
        canvas.backgroundColor = UIColor(red: 0.976, green: 0.977, blue: 0.969, alpha: 1)
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.contentSize = Board.size
        canvas.minimumZoomScale = Board.magnification.lowerBound
        canvas.maximumZoomScale = Board.magnification.upperBound
        canvas.bouncesZoom = false
        canvas.bounces = false
        canvas.showsHorizontalScrollIndicator = false
        canvas.showsVerticalScrollIndicator = false
        canvas.tool = instrument.tool
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !ready, status != .unreadable, !canvas.bounds.isEmpty else { return }
        restore()
    }

    func restore() {
        guard !ready else { return }
        do {
            let board = try store.load()
            ready = true
            canvas.drawing = board.drawing
            canvas.zoomScale = board.zoom
            canvas.contentOffset = board.offset(in: canvas.bounds.size)
            canvas.isUserInteractionEnabled = true
            zoomPercent = Int((board.zoom * 100).rounded())
            status = .saved
            canvas.delegate = self
        } catch {
            canvas.isUserInteractionEnabled = false
            status = .unreadable
        }
    }

    func setFingerDrawing(_ enabled: Bool) {
        let policy: PKCanvasViewDrawingPolicy = enabled ? .anyInput : .pencilOnly
        guard canvas.drawingPolicy != policy else { return }
        canvas.drawingPolicy = policy
        canvas.panGestureRecognizer.minimumNumberOfTouches = enabled ? 2 : 1
    }

    func setZoom(_ scale: CGFloat) {
        guard ready else { return }
        let center = boardCenter
        let size = CGSize(width: canvas.bounds.width / scale, height: canvas.bounds.height / scale)
        canvas.zoom(to: CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                               width: size.width, height: size.height), animated: true)
    }

    private var boardCenter: CGPoint {
        CGPoint(x: canvas.bounds.midX / canvas.zoomScale,
                y: canvas.bounds.midY / canvas.zoomScale)
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        changed()
        // PencilKit registers undo at the end of the current event.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.canUndo = self.canvas.undoManager?.canUndo ?? false
            self.canRedo = self.canvas.undoManager?.canRedo ?? false
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { changed() }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        let percent = Int((scrollView.zoomScale * 100).rounded())
        if percent != zoomPercent { zoomPercent = percent }
        changed()
    }

    private func changed() {
        guard ready else { return }
        if status == .saved { status = .pending }
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            self?.save()
        }
    }

    func save() {
        guard ready, status != .saved else { return }
        pendingSave?.cancel()
        pendingSave = nil
        do {
            try store.save(Board(drawing: canvas.drawing, zoom: canvas.zoomScale, center: boardCenter))
            status = .saved
        } catch {
            status = .failed
        }
    }
}
