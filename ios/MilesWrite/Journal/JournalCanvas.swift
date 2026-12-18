import PencilKit
import SwiftUI

struct JournalCanvas: UIViewRepresentable {
    @ObservedObject var model: JournalModel
    let fingerDrawing: Bool
    let reset: Int

    func makeUIView(context: Context) -> JournalPaper {
        JournalPaper(model: model)
    }

    func updateUIView(_ paper: JournalPaper, context: Context) {
        paper.display(fingerDrawing: fingerDrawing, reset: reset)
    }

    static func dismantleUIView(_ paper: JournalPaper, coordinator: ()) { paper.remember() }
}

/// A transparent PencilKit surface uses the same coordinate space as the
/// fixed-screen dotted paper and the text underneath. Only visible rows have
/// labels; the entire release history need not become one large bitmap.
@MainActor
final class JournalPaper: UIView, PKCanvasViewDelegate, UIGestureRecognizerDelegate {
    let model: JournalModel
    private let canvas = PKCanvasView()
    private let grid = JournalGrid()
    private let text = UIView()
    private let trace = PencilTrace()
    private let tap = UITapGestureRecognizer()
    private let margin: CGFloat = 2048
    private var labels = [String: UILabel]()
    private var scales = [String: CGFloat]()
    private var rendered = -1
    private var committedCount = 0
    private var usingTool = false
    private var pendingErase = [InkSample]()
    private var displayedEdition = ""
    private var reset = 0
    private var ready = false
    private var drawingTool = JournalTool.move
    private var entrance = true
    private var configured: String?
    private var viewKey: String { "Journal-view-" + model.edition }

    init(model: JournalModel) {
        self.model = model
        super.init(frame: .zero)
        clipsToBounds = true
        grid.backgroundColor = UIColor(inkHex: "#f6f7f9")
        text.isUserInteractionEnabled = false
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.showsHorizontalScrollIndicator = false
        canvas.bouncesZoom = false
        canvas.minimumZoomScale = 0.125
        canvas.maximumZoomScale = 8
        canvas.contentSize = CGSize(width: 8192, height: 24576)
        canvas.delegate = self
        canvas.accessibilityIdentifier = "web-journal-canvas"
        for layer in [grid, text, canvas] { addSubview(layer) }
        tap.addTarget(self, action: #selector(editText))
        tap.cancelsTouchesInView = false
        canvas.addGestureRecognizer(tap)
        trace.delegate = self
        // The shared document format describes erasing by trajectory. Only
        // observe that gesture, and only publish it if PencilKit changed ink.
        trace.onEnd = { [weak self] stroke, _ in
            guard let self, self.drawingTool == .eraser else { return }
            self.pendingErase = stroke.samples.map { sample in
                let pos = CGPoint(x: sample.point.x - self.margin, y: sample.point.y - self.margin)
                return InkSample(point: pos, time: sample.time, force: sample.force,
                                 altitude: sample.altitude, azimuth: sample.azimuth, roll: sample.roll)
            }
            self.publishErase()
        }
        canvas.addGestureRecognizer(trace)
    }

    required init?(coder: NSCoder) { fatalError("No storyboard") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !bounds.isEmpty else { return }
        grid.frame = bounds
        text.frame = bounds
        canvas.frame = bounds
        guard !ready else { place(); return }
        ready = true
        if let saved = UserDefaults.standard.array(forKey: viewKey) as? [Double], saved.count == 3,
           saved.allSatisfy(\.isFinite), (0.125...8).contains(saved[2]) {
            canvas.zoomScale = saved[2]
            canvas.contentOffset = CGPoint(x: saved[0], y: saved[1])
        } else { home() }
        place()
    }

    func remember() {
        guard ready else { return }
        UserDefaults.standard.set([Double(canvas.contentOffset.x), Double(canvas.contentOffset.y),
                                   Double(canvas.zoomScale)], forKey: viewKey)
    }

    private func home() {
        let zoom = min(1, max(0.25, (bounds.width - 78) / 620))
        canvas.zoomScale = zoom
        canvas.contentOffset = CGPoint(x: margin * zoom, y: margin * zoom - 60)
    }

    private var priorErase: PKDrawing?
    private var sequence = 0

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        LocalWorkScheduler.shared.nativeContact(canvasView, active: true)
        publishInk()
        usingTool = true
        sequence &+= 1
        model.marking = true
        pendingErase = []
        priorErase = drawingTool == .eraser ? canvas.drawing : nil
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        if !usingTool { publishInk() }
    }

    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        LocalWorkScheduler.shared.nativeContact(canvasView, active: false)
        usingTool = false
        publishInk()
        let current = sequence
        DispatchQueue.main.async { [weak self] in
            guard let self, current == self.sequence else { return }
            self.publishInk()
            self.model.marking = false
        }
    }

    private func publishErase() {
        guard !usingTool, let priorErase, !pendingErase.isEmpty, priorErase != canvas.drawing else { return }
        self.priorErase = nil
        committedCount = canvas.drawing.strokes.count
        model.add(pendingErase, tool: .eraser)
        pendingErase = []
        rendered = model.generation
    }

    private func publishInk() {
        guard !usingTool, rendered == model.generation else { return }
        if drawingTool == .eraser { publishErase(); return }
        let strokes = canvas.drawing.strokes
        guard strokes.count > committedCount else { return }
        let additions = strokes.dropFirst(committedCount)
        committedCount = strokes.count
        for stroke in additions {
            let points = stroke.path.map { point in
                let p = point.location.applying(stroke.transform)
                return InkSample(point: CGPoint(x: p.x - margin, y: p.y - margin),
                                 time: point.timeOffset, force: point.force,
                                 altitude: point.altitude, azimuth: point.azimuth, roll: 0)
            }
            model.add(points, tool: stroke.ink.inkType == .marker ? .marker : .pencil)
            // Do not replay our own published model over the system canvas.
            rendered = model.generation
        }
    }

    func display(fingerDrawing: Bool, reset: Int) {
        guard !usingTool else { return }
        if ready, reset != self.reset { self.reset = reset; home() }
        let tool = model.writable && !model.saving ? model.tool : .move
        let settings = model.settings
        let key = "\(tool.rawValue):\(fingerDrawing):\(settings)"
        if configured != key {
            configured = key
            drawingTool = tool
            let draw = tool != .move && tool != .text
            trace.includeFinger = fingerDrawing
            trace.isEnabled = tool == .eraser
            tap.isEnabled = tool == .text || tool == .move
            canvas.drawingPolicy = draw && fingerDrawing ? .anyInput : .pencilOnly
            canvas.drawingGestureRecognizer.isEnabled = draw
            canvas.panGestureRecognizer.minimumNumberOfTouches = draw && fingerDrawing ? 2 : 1
            if draw {
                canvas.tool = settings.tool(tool.instrument, on: .plain)
            }
        }
        guard rendered != model.generation else { return }
        rendered = model.generation
        let editionChanged = !displayedEdition.isEmpty && model.edition != displayedEdition
        displayedEdition = model.edition
        let bottom = model.board.blocks.last?.frame.maxY ?? 0
        let height = max(24576, min(260000, bottom + 2 * margin))
        if canvas.contentSize.height < height * canvas.zoomScale {
            canvas.contentSize.height = height * canvas.zoomScale
        }
        if ready && editionChanged && !canvas.isDragging && !canvas.isZooming && !canvas.isDecelerating {
            home()
        }
        priorErase = nil
        pendingErase = []
        committedCount = model.board.drawing.strokes.count
        canvas.drawing = model.board.drawing.transformed(using: CGAffineTransform(translationX: margin, y: margin))
        labels.values.forEach { $0.removeFromSuperview() }
        labels.removeAll()
        scales.removeAll()
        place()
    }

    private func place() {
        guard ready, rendered >= 0 else { return }
        let zoom = canvas.zoomScale
        trace.zoom = zoom
        let origin = CGPoint(x: canvas.contentOffset.x - margin * zoom, y: canvas.contentOffset.y - margin * zoom)
        grid.updateViewport(offset: origin, zoom: zoom, generation: model.generation)
        let visible = bounds.insetBy(dx: -100, dy: -220)
        var keep = Set<String>()
        var appearing = [(UILabel, Int)]()
        let blocks = model.board.blocks
        for (index, block) in blocks.enumerated() {
            let x = block.frame.minX * zoom - origin.x
            let y = block.frame.minY * zoom - origin.y
            let next = index + 1 < blocks.count ? blocks[index + 1].frame.minY - block.frame.minY : 0
            let height = next >= block.size * 1.5 ? next : block.frame.height + 40
            let box = CGRect(x: x, y: y, width: block.frame.width * zoom, height: height * zoom)
            guard visible.intersects(box) else { continue }
            let label: UILabel
            if let old = labels[block.id] { label = old }
            else {
                label = JournalGrid.label(block)
                if block.kind == .text && next >= block.size * 1.5 && label.bounds.height > next {
                    let fitted = max(0.65, next / label.bounds.height)
                    scales[block.id] = fitted
                }
                text.addSubview(label)
                labels[block.id] = label
            }
            keep.insert(block.id)
            let fit = scales[block.id] ?? 1
            let scale = zoom * fit
            let transform = CGAffineTransform(rotationAngle: block.rotation).scaledBy(x: scale, y: scale)
            label.transform = transform
            label.center = CGPoint(x: x + label.bounds.width * scale / 2, y: y + label.bounds.height * scale / 2)
            if entrance, box.intersects(bounds) { appearing.append((label, block.text.count)) }
        }
        for id in labels.keys.filter({ !keep.contains($0) }) { labels.removeValue(forKey: id)?.removeFromSuperview() }
        if entrance, !appearing.isEmpty {
            entrance = false
            guard !UIAccessibility.isReduceMotionEnabled else { return }
            let total = CGFloat(max(1, appearing.reduce(0) { $0 + $1.1 }))
            var elapsed: CGFloat = 0
            for (label, length) in appearing {
                let duration = CGFloat(length) / total
                JournalGrid.reveal(label, delay: elapsed, duration: duration)
                elapsed += duration
            }
        }
    }

    @objc private func editText() {
        let position = tap.location(in: canvas)
        let point = CGPoint(x: position.x / canvas.zoomScale - margin, y: position.y / canvas.zoomScale - margin)
        if drawingTool == .text { model.editText(at: point) } else { model.openDocument(at: point) }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        gestureRecognizer === trace || otherGestureRecognizer === trace
    }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { place() }
    func scrollViewDidScroll(_ scrollView: UIScrollView) { place() }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { remember() }
    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) { remember() }
}

final class JournalGrid: UIView {
    private struct Viewport: Equatable {
        let offset: CGPoint
        let zoom: CGFloat
        let bounds: CGRect
        let scale: CGFloat
        let generation: Int
        let traits: UITraitCollection
        let background: UIColor?
    }
    private var viewport: Viewport?

    @discardableResult
    func updateViewport(offset: CGPoint, zoom: CGFloat, generation: Int) -> Bool {
        let next = Viewport(offset: offset, zoom: zoom, bounds: bounds, scale: contentScaleFactor,
                            generation: generation, traits: traitCollection, background: backgroundColor)
        guard viewport != next else { return false }
        viewport = next
        setNeedsDisplay()
        return true
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // A reattached grid may need a fresh backing even at the same viewport.
        if window != nil { setNeedsDisplay() }
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let zoom = viewport?.zoom ?? 1
        let offset = viewport?.offset ?? .zero
        var gap = zoom * 24
        while gap < 9 { gap *= 2 }
        context.setFillColor(UIColor(inkHex: "#c9cdd3").cgColor)
        let diameter = max(0.8, 1.5 * zoom)
        let sx = gap / 2 - offset.x.truncatingRemainder(dividingBy: gap)
        let sy = gap / 2 - offset.y.truncatingRemainder(dividingBy: gap)
        for x in stride(from: sx, through: bounds.width, by: gap) {
            for y in stride(from: sy, through: bounds.height, by: gap) {
                context.fillEllipse(in: CGRect(x: x - diameter / 2, y: y - diameter / 2,
                                               width: diameter, height: diameter))
            }
        }
    }

    static func label(_ block: BoardBlock) -> UILabel {
        let view = UILabel()
        if block.kind != .text {
            view.bounds = CGRect(origin: .zero, size: block.frame.size)
            let image = Documents.preview(block, maxSize: CGSize(width: 1280, height: 1540))
            let preview = UIImageView(image: image)
            preview.frame = view.bounds
            preview.contentMode = .scaleAspectFit
            view.addSubview(preview)
            view.accessibilityLabel = block.title
            if image == nil { view.text = block.title }
            return view
        }
        view.numberOfLines = 0
        view.lineBreakMode = .byCharWrapping
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byCharWrapping
        style.minimumLineHeight = block.size * 1.5
        style.maximumLineHeight = style.minimumLineHeight
        let text = NSMutableAttributedString()
        let parts = block.text.components(separatedBy: "**")
        for (i, part) in parts.enumerated() {
            let weight: UIFont.Weight = i % 2 == 1 ? .bold : .regular
            let font = UIFont.systemFont(ofSize: block.size, weight: weight)
            text.append(NSAttributedString(string: part, attributes: [
                .foregroundColor: UIColor(inkHex: block.color), .font: font, .paragraphStyle: style,
                .baselineOffset: (style.minimumLineHeight - font.lineHeight) / 2
            ]))
        }
        view.attributedText = text
        view.accessibilityIdentifier = block.id
        let height = ceil(view.sizeThatFits(CGSize(width: block.frame.width, height: .greatestFiniteMagnitude)).height)
        view.bounds = CGRect(origin: .zero, size: CGSize(width: block.frame.width, height: height))
        return view
    }

    static func reveal(_ label: UILabel, delay: Double, duration: Double) {
        guard duration > 0, (label.attributedText?.length ?? 0) > 0 else { return }
        let mask = CAShapeLayer()
        let b = label.bounds
        let line = ((label.attributedText?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.minimumLineHeight) ?? b.height
        let rows = max(1, Int(round(b.height / max(1, line))))
        let path = UIBezierPath()
        for index in 0..<rows {
            let y = (CGFloat(index) + 0.5) * line
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: b.width, y: y))
        }
        mask.path = path.cgPath
        mask.strokeColor = UIColor.black.cgColor
        mask.lineWidth = line + 1
        label.layer.mask = mask
        let animation = CABasicAnimation(keyPath: "strokeEnd")
        animation.fromValue = 0
        animation.toValue = 1
        animation.duration = duration
        animation.beginTime = CACurrentMediaTime() + delay
        animation.fillMode = .backwards
        mask.add(animation, forKey: "journal-reveal")
        DispatchQueue.main.asyncAfter(deadline: .now() + delay + duration) { [weak label] in
            label?.layer.mask = nil
        }
    }
}
