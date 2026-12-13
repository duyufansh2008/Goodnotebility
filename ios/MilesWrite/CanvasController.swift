import PencilKit
import SwiftUI
import PDFKit

enum Instrument: String, CaseIterable {
    case pen = "铅笔", eraser = "橡皮", marker = "荧光笔", text = "文字", move = "选择", lasso = "套索"

    var web: String {
        switch self {
        case .pen: return "pencil"
        case .marker: return "marker"
        case .eraser: return "eraser"
        case .text: return "text"
        case .lasso: return "lasso"
        case .move: return "select"
        }
    }
    init?(web: String) {
        guard let known = Self.allCases.first(where: { $0.web == web }) else { return nil }
        self = known
    }
}

struct BlockLayer: View {
    let item: BoardBlock
    let selected: Bool
    var body: some View {
        Group {
            if item.kind == .text || item.kind == .sheet { BlockContent(block: item) }
            else { DocumentView(block: item) }
        }
        .frame(width: item.frame.width, height: item.frame.height)
        .clipped()
        .overlay {
            if selected {
                Rectangle().stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [7, 4]))
            }
        }
    }
}

@MainActor
final class CanvasController: UIViewController, ObservableObject, PKCanvasViewDelegate, UIGestureRecognizerDelegate {
    enum Status: String {
        case saved = "已保存到本机", pending = "待保存", failed = "保存失败，点按重试"
        case unreadable = "无法读取画板，原文件已保留"
    }
    private let history: UndoManager = {
        let manager = UndoManager()
        manager.levelsOfUndo = 100
        return manager
    }()
    override var undoManager: UndoManager? { history }
    let canvas = PKCanvasView()
    let trace = PencilTrace()
    let cursor = PencilCursor()
    let meter = FrameMonitor()
    private let background = PaperView()
    private let objects = UIView()
    private var playingVideo: (id: String, host: UIHostingController<BoardVideoPlayer>)?
    private var hosts = [String: UIHostingController<BlockLayer>]()
    private let store: BoardStore
    private(set) var ready = false
    private var pendingSave: Task<Void, Never>?
    private var firstDirty: ContinuousClock.Instant?
    private let writes = DispatchQueue(label: "bar.miles.write.autosave", qos: .utility)
    private var revision = 0
    private var previous = Instrument.eraser
    private var fingerDrawing = false
    private var moving: BoardBlock?
    private let pinch = UIPinchGestureRecognizer()
    private let turn = UIRotationGestureRecognizer()
    private var transformSource: BoardBlock?
    private var transformFocus = CGPoint.zero
    private var zoomingBoard = false
    private var pinchStart: CGFloat = 1
    private var worldAnchor = CGPoint.zero
    private let drag = UIPanGestureRecognizer()
    private let pick = UITapGestureRecognizer()
    private let double = UITapGestureRecognizer()
    private let rulerTap = UITapGestureRecognizer()
    var inkWorkspace: String?
    let liveInk = LiveInk()
    private let tiles = InkTiles()
    var drawing: PKDrawing {
        guard !tiles.strokes.isEmpty else { return canvas.drawing }
        var result = canvas.drawing
        result.strokes.append(contentsOf: tiles.strokes)
        return result
    }
    var lastInkDate: Date? {
        (tiles.strokes.last ?? canvas.drawing.strokes.last)?.path.creationDate
    }
    var mayReload: Bool {
        ready && status == .saved && !liveInk.isActive && !trace.trackingInput && !canvas.isDragging &&
        !canvas.isDecelerating && !zoomingBoard && !canvas.isZooming && !canvas.isTracking &&
        canvas.drawingGestureRecognizer.state == .possible && selected == nil && inkSelection == nil &&
        !palette && moving == nil && transformSource == nil && pencilMenu == nil
    }
    @Published var pencilMenu: CGPoint?
    var tapChoice: PencilChoice = .system
    var squeezeChoice: PencilChoice = .system
    @Published private(set) var status = Status.saved
    @Published private(set) var zoomPercent = 100
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published private(set) var blocks = [BoardBlock]()
    @Published var selected: String? { didSet { refresh(oldValue); refresh(selected); positionObjects() } }
    @Published var palette = false
    @Published var openSelected = false
    var summonCenter: CGPoint?
    @Published var ask = false
    @Published var inkSelection: PKDrawing?
    @Published var textPoint: CGPoint?
    @Published var issue: String?
    @Published var paper = Paper.plain {
        didSet { background.paper = paper; background.position(canvas); configureTool(); changed() }
    }
    @Published var tools = ToolSettings() { didSet { configureTool(); changed() } }
    @Published var instrument = Instrument.pen {
        didSet {
            if oldValue != instrument {
                inkSelection = nil
                if instrument != .move { stopVideo() }
                previous = oldValue
                palette = false
                if ready && instrument != .move && instrument != .lasso {
                    tools.lastTool = instrument.web
                    return
                }
            }
            configureTool()
        }
    }
    private var inkGroups = [String: String]()
    var shapeAssist = true
    var lowPower = false
    var askGesture = true
    var allowGestureScreenshot = false
    var activeBlock: BoardBlock? { blocks.first { $0.id == selected } }
    var scene: Board {
        Board(drawing: drawing, zoom: canvas.zoomScale, center: boardCenter,
              blocks: blocks, paper: paper, tools: tools, inkGroups: inkGroups)
    }

    init(store: BoardStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("No storyboard") }

    override func loadView() {
        view = UIView()
        for part in [background, objects, canvas] {
            part.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            part.frame = view.bounds
            view.addSubview(part)
        }
        background.isUserInteractionEnabled = false
        objects.isUserInteractionEnabled = false
        objects.clipsToBounds = true
        canvas.accessibilityIdentifier = "writing-surface"
        canvas.isAccessibilityElement = true
        canvas.accessibilityLabel = "书写画板"
        canvas.backgroundColor = .clear
        canvas.showsHorizontalScrollIndicator = false
        canvas.showsVerticalScrollIndicator = false
        canvas.isOpaque = false
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.contentSize = Board.size
        canvas.minimumZoomScale = Board.magnification.lowerBound
        canvas.maximumZoomScale = Board.magnification.upperBound
        canvas.bouncesZoom = false
        canvas.bounces = false
        turn.addTarget(self, action: #selector(turnObject(_:)))
        turn.delegate = self
        turn.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        canvas.addGestureRecognizer(turn)
        trace.delegate = self
        tiles.attach(canvas)
        liveInk.attach(to: canvas)
        trace.onUpdate = { [weak self] samples in
            guard let self, self.ready, self.usesWebInk else { return }
            self.cursor.hideTip()
            self.meter.tick(lowPower: self.lowPower, action: .writing)
            self.liveInk.update(samples, in: self)
        }
        trace.onEnd = { [weak self] samples, _ in
            guard let self, self.ready else { return }
            if self.instrument == .lasso { self.selectInk(samples.samples); return }
            guard self.usesWebInk else { return }
            self.liveInk.finish(samples, in: self)
        }
        canvas.addGestureRecognizer(trace)
        cursor.attach(to: canvas)
        cursor.onAction = { [weak self] action, point, squeeze in
            guard let self, !self.trace.trackingInput else { return }
            let custom = squeeze ? self.squeezeChoice : self.tapChoice
            let chosen = custom.resolved(action, squeeze: squeeze)
            self.pencilMenu = nil
            switch chosen {
            case .eraser: self.instrument = self.instrument == .eraser ? self.previous : .eraser
            case .previous: self.instrument = self.previous
            case .palette: self.palette = true
            case .quick: self.pencilMenu = point ?? CGPoint(x: self.canvas.bounds.midX, y: self.canvas.bounds.midY)
            case .undo: self.undo()
            case .system, .off: return
            }
            self.cursor.confirmShape(at: point ?? CGPoint(x: self.canvas.bounds.midX, y: self.canvas.bounds.midY))
        }
        rulerTap.numberOfTouchesRequired = 2
        rulerTap.numberOfTapsRequired = 2
        rulerTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        rulerTap.addTarget(self, action: #selector(toggleRuler))
        rulerTap.cancelsTouchesInView = false
        view.addGestureRecognizer(rulerTap)
        pick.addTarget(self, action: #selector(tap(_:)))
        double.numberOfTapsRequired = 2
        double.addTarget(self, action: #selector(tap(_:)))
        drag.maximumNumberOfTouches = 1
        drag.addTarget(self, action: #selector(dragBlock(_:)))
        pick.require(toFail: double)
        for gesture in [pick, double, drag] {
            gesture.delegate = self
            canvas.addGestureRecognizer(gesture)
        }
        canvas.panGestureRecognizer.require(toFail: drag)
        // PencilKit retains pen input. The desk owns the anchor shared by paper, files and ink.
        canvas.pinchGestureRecognizer?.isEnabled = false
        pinch.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        pinch.addTarget(self, action: #selector(magnify(_:)))
        pinch.delegate = self
        view.addGestureRecognizer(pinch)
        configureTool()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if ready { canvas.becomeFirstResponder() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !ready, status != .unreadable, !canvas.bounds.isEmpty else { return }
        for name in [Notification.Name.NSUndoManagerDidCloseUndoGroup,
                     .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(historyEvent),
                                                    name: name, object: nil)
        }
        restore()
    }

    func restore() {
        guard !ready else { return }
        do {
            let board = try store.load()
            paper = board.paper
            tools = board.tools
            instrument = Instrument(web: tools.lastTool ?? "pencil") ?? .pen
            inkGroups = board.inkGroups
            blocks = board.blocks
            install(board.drawing)
            canvas.accessibilityValue = String(board.drawing.strokes.count)
            canvas.zoomScale = board.zoom
            trace.zoom = board.zoom
            updateMargins()
            canvas.contentOffset = CGPoint(x: board.center.x * board.zoom - canvas.bounds.width / 2,
                                           y: board.center.y * board.zoom - canvas.bounds.height / 2)
            if board.blocks.isEmpty, board.drawing.strokes.isEmpty,
               board.center == Board().center, board.zoom == 1 {
                let gap: CGFloat = 24
                canvas.contentOffset = CGPoint(x: (canvas.contentOffset.x/gap).rounded()*gap,
                                               y: (canvas.contentOffset.y/gap).rounded()*gap)
            }
            canvas.isUserInteractionEnabled = true
            zoomPercent = Int((board.zoom * 100).rounded())
            ready = true
            status = .saved
            canvas.delegate = self
            history.removeAllActions()
            positionObjects()
        } catch {
            canvas.isUserInteractionEnabled = false
            status = .unreadable
        }
    }

    private func updateMargins() {
        // A virtual scroll extent keeps negative web coordinates reachable without a giant bitmap.
        // Respect the same signed coordinate range as .mileswrite. Increasing
        // contentInset does not allocate a full-size drawing or background.
        let edge: CGFloat = 98_000_000 * canvas.zoomScale
        canvas.contentInset = UIEdgeInsets(top: edge, left: edge, bottom: edge, right: edge)
    }

    func setFingerDrawing(_ enabled: Bool) {
        fingerDrawing = enabled
        trace.includeFinger = enabled && instrument != .move && instrument != .text
        let editing = instrument == .move || instrument == .text
        let canSelect = editing || !enabled
        if pick.isEnabled != canSelect { pick.isEnabled = canSelect }
        let canOpen = instrument == .move || (!enabled && instrument != .text)
        if double.isEnabled != canOpen { double.isEnabled = canOpen }
        let policy: PKCanvasViewDrawingPolicy = enabled ? .anyInput : .pencilOnly
        if canvas.drawingPolicy != policy { canvas.drawingPolicy = policy }
        let minimum = enabled && instrument != .move && instrument != .text ? 2 : 1
        if canvas.panGestureRecognizer.minimumNumberOfTouches != minimum {
            canvas.panGestureRecognizer.minimumNumberOfTouches = minimum
        }
    }

    var usesWebInk: Bool {
        !canvas.isRulerActive && (instrument == .marker || (instrument == .pen && tools.style == "铅笔"))
    }

    func configureTool() {
        liveInk.cancel()
        let swapMode = ready && (usesWebInk ? tiles.strokes.isEmpty && canvas.drawing.strokes.last?.hasMilesFootprint == true : !tiles.strokes.isEmpty)
        canvas.tool = tools.tool(instrument, on: paper)
        cursor.settings = tools
        cursor.tool = instrument
        cursor.color = tools.color(instrument, on: paper)
        let editing = instrument == .move || instrument == .text
        if #available(iOS 18.0, *) { canvas.isDrawingEnabled = !editing && !usesWebInk }
        else { canvas.drawingGestureRecognizer.isEnabled = !editing && !usesWebInk }
        drag.isEnabled = instrument == .move
        if !editing, selected != nil { selected = nil }
        if swapMode { install(drawing) }
        setFingerDrawing(fingerDrawing)
    }

    func setZoom(_ scale: CGFloat) {
        guard ready else { return }
        let old = boardCenter
        canvas.setZoomScale(scale, animated: false)
        updateMargins()
        scrollViewDidZoom(canvas)
        go(to: old, animated: false)
    }

    private func target(for gesture: UIGestureRecognizer) -> BoardBlock? {
        guard gesture.numberOfTouches == 2 else { return nil }
        let targets = (0..<2).compactMap { i -> BoardBlock? in
            let p = gesture.location(ofTouch: i, in: canvas)
            return hit(CGPoint(x: p.x / canvas.zoomScale, y: p.y / canvas.zoomScale))
        }
        guard targets.count == 2, targets[0].id == targets[1].id else { return nil }
        return targets[0]
    }

    @objc private func turnObject(_ gesture: UIRotationGestureRecognizer) { transformObject(gesture) }

    private func transformObject(_ gesture: UIGestureRecognizer) {
        if gesture.state == .began, transformSource == nil {
            guard let block = target(for: gesture) else { return }
            transformSource = block
            transformFocus = point(gesture)
            selected = block.id
            moving = block
            canvas.panGestureRecognizer.isEnabled = false
            pinch.scale = 1
            turn.rotation = 0
        }
        guard let source = transformSource else { return }
        switch gesture.state {
        case .changed:
            let minimum = max(0.01, 32 / max(1, min(source.frame.width, source.frame.height)))
            let zoom = min(32768 / max(source.frame.width, source.frame.height), max(minimum, pinch.scale))
            let delta = CGPoint(x: source.frame.midX-transformFocus.x, y: source.frame.midY-transformFocus.y)
                .applying(CGAffineTransform(rotationAngle: turn.rotation))
            var item = source
            item.rotation += turn.rotation
            item.frame.size = CGSize(width: source.frame.width * zoom, height: source.frame.height * zoom)
            if item.kind == .text { item.size = min(96, max(8, source.size * zoom)) }
            let p = point(gesture)
            item.center(at: CGPoint(x: p.x + zoom*delta.x, y: p.y + zoom*delta.y))
            moving = item
            positionObjects()
        case .ended, .failed, .cancelled:
            let result = moving
            transformSource = nil
            moving = nil
            canvas.panGestureRecognizer.isEnabled = true
            if gesture.state == .ended, let result, result != source { apply(result, centerNew: false) }
            positionObjects()
        default: break
        }
    }

    @objc private func magnify(_ gesture: UIPinchGestureRecognizer) {
        if transformSource != nil || (gesture.state == .began && target(for: gesture) != nil) {
            transformObject(gesture)
            return
        }
        if gesture.state != .began && !zoomingBoard { return }
        let focus = gesture.location(in: view)
        switch gesture.state {
        case .began:
            zoomingBoard = true
            pinchStart = canvas.zoomScale
            worldAnchor = CGPoint(x: (canvas.contentOffset.x + focus.x) / pinchStart,
                                  y: (canvas.contentOffset.y + focus.y) / pinchStart)
            canvas.panGestureRecognizer.isEnabled = false
        case .changed:
            let range = Board.magnification
            let z = min(range.upperBound, max(range.lowerBound, pinchStart * gesture.scale))
            canvas.setZoomScale(z, animated: false)
            let actual = canvas.zoomScale
            canvas.contentOffset = CGPoint(x: worldAnchor.x * actual - focus.x, y: worldAnchor.y * actual - focus.y)
            scrollViewDidZoom(canvas)
        case .ended, .cancelled, .failed:
            zoomingBoard = false
            canvas.panGestureRecognizer.isEnabled = true
            updateMargins()
            scrollViewDidZoom(canvas)
        default: break
        }
    }

    func go(to center: CGPoint, animated: Bool = true) {
        canvas.setContentOffset(CGPoint(x: center.x * canvas.zoomScale - canvas.bounds.width / 2,
                                         y: center.y * canvas.zoomScale - canvas.bounds.height / 2), animated: animated)
    }

    var boardCenter: CGPoint {
        CGPoint(x: canvas.bounds.midX / canvas.zoomScale, y: canvas.bounds.midY / canvas.zoomScale)
    }
    var visible: CGRect {
        canvas.bounds.applying(CGAffineTransform(scaleX: 1 / canvas.zoomScale, y: 1 / canvas.zoomScale))
    }

    func selectInk(_ samples: [InkSample]) {
        guard let first = samples.first, samples.count > 2 else { inkSelection = nil; return }
        let path = CGMutablePath()
        path.move(to: first.point)
        for point in samples.dropFirst() { path.addLine(to: point.point) }
        path.closeSubpath()
        let bounds = path.boundingBoxOfPath
        let selected = drawing.strokes.filter { stroke in
            guard bounds.intersects(stroke.renderBounds) else { return false }
            return stroke.path.contains { path.contains($0.location.applying(stroke.transform), using: .evenOdd) }
        }
        let groups = Set(selected.compactMap { inkGroups[$0.groupKey] })
        let members = Set(selected.map(\.groupKey))
        let all = drawing.strokes.filter { stroke in
            members.contains(stroke.groupKey) || (inkGroups[stroke.groupKey].map(groups.contains) ?? false)
        }
        inkSelection = all.isEmpty ? nil : PKDrawing(strokes: all)
    }

    var groupedSelection: Bool {
        inkSelection?.strokes.contains { inkGroups[$0.groupKey] != nil } == true
    }
    func groupInk(_ join: Bool) {
        guard let inkSelection else { return }
        let group = join ? UUID().uuidString : nil
        var next = inkGroups
        for stroke in inkSelection.strokes { next[stroke.groupKey] = group }
        setGroups(next)
    }
    private func setGroups(_ next: [String: String]) {
        let previous = inkGroups
        history.registerUndo(withTarget: self) { $0.setGroups(previous) }
        inkGroups = next
        objectWillChange.send()
        changed()
        updateHistory()
    }

    func transformSelection(by transform: CGAffineTransform?) {
        guard let selected = inkSelection else { return }
        let keys = Set(selected.strokes.map(\.groupKey))
        let strokes = drawing.strokes.compactMap { stroke -> PKStroke? in
            guard keys.contains(stroke.groupKey) else { return stroke }
            guard let transform else { return nil }
            var copy = stroke
            copy.transform = stroke.transform.concatenating(transform)
            return copy
        }
        inkSelection = nil
        replaceInk(PKDrawing(strokes: strokes))
    }

    private func install(_ drawing: PKDrawing) {
        tiles.reset()
        let strokes = drawing.strokes
        var split = strokes.endIndex
        if usesWebInk {
            while split > 0 && strokes[split - 1].hasMilesFootprint { split -= 1 }
            for stroke in strokes[split...] { tiles.push(stroke) }
        }
        let registrar = canvas.undoManager
        registrar?.disableUndoRegistration()
        canvas.drawing = split == strokes.count ? drawing : PKDrawing(strokes: Array(strokes.prefix(split)))
        tiles.position(canvas)
        registrar?.enableUndoRegistration()
        canvas.accessibilityValue = String(drawing.strokes.count)
    }

    func appendInk(_ stroke: PKStroke) {
        guard usesWebInk && stroke.hasMilesFootprint else {
            var next = drawing
            next.strokes.append(stroke)
            replaceInk(next)
            return
        }
        tiles.push(stroke)
        history.registerUndo(withTarget: self) { $0.undoAppend(stroke) }
        committedInkChanged()
    }

    private func undoAppend(_ stroke: PKStroke) {
        guard lastInkDate == stroke.path.creationDate else { return }
        if tiles.pop() == nil {
            var next = drawing
            next.strokes.removeLast()
            install(next)
        }
        history.registerUndo(withTarget: self) { $0.appendInk(stroke) }
        committedInkChanged()
    }

    private func committedInkChanged() {
        tiles.position(canvas)
        canvas.accessibilityValue = String(canvas.drawing.strokes.count + tiles.strokes.count)
        changed()
        updateHistory()
    }

    func replaceInk(_ next: PKDrawing) {
        let previous = drawing
        install(next)
        history.registerUndo(withTarget: self) { target in target.replaceInk(previous) }
        changed()
        updateHistory()
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        inkSelection = nil
        canvas.accessibilityValue = String(canvasView.drawing.strokes.count + tiles.strokes.count)
        changed()
        updateHistory()
    }

    func undo() { history.undo(); updateHistory() }
    func redo() { history.redo(); updateHistory() }

    @objc private func historyEvent() { updateHistory() }

    func updateHistory() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let undo = self.history.canUndo
            let redo = self.history.canRedo
            if self.canUndo != undo { self.canUndo = undo }
            if self.canRedo != redo { self.canRedo = redo }
        }
    }

    var followsViewport = false

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if followsViewport { objectWillChange.send() }
        positionObjects()
        meter.tick(lowPower: lowPower, action: zoomingBoard ? .zoom : .pan)
        changed()
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        meter.tick(lowPower: lowPower, action: .zoom)
        trace.zoom = canvas.zoomScale
        let percent = Int((scrollView.zoomScale * 100).rounded())
        if percent != zoomPercent { zoomPercent = percent }
        positionObjects()
        changed()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        updateMargins()
    }

    private func stopVideo() {
        guard let video = playingVideo else { return }
        video.host.willMove(toParent: nil)
        video.host.view.removeFromSuperview()
        video.host.removeFromParent()
        playingVideo = nil
    }

    private func positionObjects() {
        tiles.position(canvas)
        if playingVideo != nil && (playingVideo?.id != selected || instrument != .move) { stopVideo() }
        background.position(canvas)
        guard !blocks.isEmpty else { return }
        let z = canvas.zoomScale
        let viewport = visible.insetBy(dx: -120/z, dy: -120/z)
        for item in blocks {
            let rect = item.id == moving?.id ? moving!.frame : item.frame
            let buffer = item.rotation == 0 ? 0 : max(rect.width, rect.height) / 2
            guard viewport.intersects(rect.insetBy(dx: -buffer, dy: -buffer)) else {
                unload(item.id)
                continue
            }
            if hosts[item.id] == nil { refresh(item.id) }
            guard let layer = hosts[item.id]?.view else { continue }
            layer.bounds = CGRect(origin: .zero, size: rect.size)
            layer.center = CGPoint(x: rect.midX * z - canvas.contentOffset.x, y: rect.midY * z - canvas.contentOffset.y)
            let angle = item.id == moving?.id ? moving!.rotation : item.rotation
            layer.transform = CGAffineTransform(rotationAngle: angle).scaledBy(x: z, y: z)
            if item.kind == .video && item.id == selected && instrument == .move {
                if playingVideo == nil {
                    let host = UIHostingController(rootView: BoardVideoPlayer(block: item))
                    host.view.backgroundColor = .clear
                    addChild(host)
                    view.addSubview(host.view)
                    host.didMove(toParent: self)
                    playingVideo = (item.id, host)
                }
                if let surface = playingVideo?.host.view {
                    surface.bounds = CGRect(origin: .zero, size: CGSize(width: max(1, rect.width - 24), height: max(1, rect.height - 24)))
                    surface.center = layer.center
                    surface.transform = layer.transform
                }
            }
        }
    }

    private func unload(_ id: String) {
        if playingVideo?.id == id { stopVideo() }
        if let host = hosts.removeValue(forKey: id) {
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
        }
    }
    private func refresh(_ id: String?) {
        guard let id, let item = blocks.first(where: { $0.id == id }) else { return }
        let layer = BlockLayer(item: item, selected: selected == id)
        if let host = hosts[id] { host.rootView = layer; return }
        let host = UIHostingController(rootView: layer)
        host.view.backgroundColor = .clear
        addChild(host)
        objects.addSubview(host.view)
        host.didMove(toParent: self)
        hosts[id] = host
    }

    private func point(_ gesture: UIGestureRecognizer) -> CGPoint {
        let location = gesture.location(in: canvas)
        return CGPoint(x: location.x / canvas.zoomScale, y: location.y / canvas.zoomScale)
    }
    func hit(_ p: CGPoint) -> BoardBlock? {
        blocks.last { item in
            let delta = CGPoint(x: p.x - item.frame.midX, y: p.y - item.frame.midY)
                .applying(CGAffineTransform(rotationAngle: -item.rotation))
            return abs(delta.x) <= item.frame.width / 2 && abs(delta.y) <= item.frame.height / 2
        }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        g === trace || other === trace || g === pinch || other === pinch
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === turn { return !zoomingBoard && (transformSource != nil || target(for: turn) != nil) }
        if gestureRecognizer === drag { return transformSource == nil && hit(point(drag)) != nil }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === pick || gestureRecognizer === double {
            return touch.type != .pencil || instrument == .move || instrument == .text
        }
        return true
    }

    @objc private func toggleRuler() {
        guard ready, !trace.trackingInput, !zoomingBoard, transformSource == nil else { return }
        canvas.isRulerActive.toggle()
        if canvas.isRulerActive && (instrument == .move || instrument == .text || instrument == .lasso) {
            instrument = .pen
        }
        configureTool()
        UIAccessibility.post(notification: .announcement, argument: canvas.isRulerActive
            ? String(localized: "直尺已打开") : String(localized: "直尺已关闭"))
    }

    @objc private func tap(_ gesture: UITapGestureRecognizer) {
        if instrument == .text { textPoint = point(gesture); return }
        selected = hit(point(gesture))?.id
        if gesture === double && selected != nil {
            if activeBlock?.kind == .text { textPoint = point(gesture) }
            else { openSelected = true }
        }
    }
    @objc private func dragBlock(_ gesture: UIPanGestureRecognizer) {
        guard transformSource == nil else { return }
        switch gesture.state {
        case .began:
            moving = hit(point(gesture))
            selected = moving?.id
        case .changed:
            guard let original = activeBlock else { return }
            let delta = gesture.translation(in: view)
            moving?.frame = original.frame.offsetBy(dx: delta.x / canvas.zoomScale, dy: delta.y / canvas.zoomScale)
            positionObjects()
        case .ended:
            if let moved = moving { moving = nil; apply(moved) }
        default: moving = nil; positionObjects()
        }
    }

    func apply(_ incoming: BoardBlock, centerNew: Bool = true) {
        var block = incoming
        if centerNew && !blocks.contains(where: { $0.id == block.id }) { block.center(at: boardCenter) }
        guard block.valid else { issue = "内容超过画板支持的范围"; return }
        if block.supportsMarkup, let current = blocks.first(where: { $0.id == block.id }) {
            var old = current
            var drawing = self.drawing
            do {
                if block.frame != current.frame || block.rotation != current.rotation ||
                    block.page != current.page || block.mode != current.mode {
                    try Documents.collectPageInk(&old, drawing: &drawing)
                    block.markupInk = old.markupInk
                    try Documents.restorePageInk(&block, drawing: &drawing)
                    change(block.id, to: block, drawing: drawing)
                } else {
                    change(block.id, to: block)
                }
            } catch { issue = error.localizedDescription; return }
        } else {
            change(block.id, to: block)
        }
        instrument = .move
        selected = block.id
    }

    func beginReading(_ input: BoardBlock) throws -> BoardBlock {
        var current = input
        var drawing = self.drawing
        if try Documents.collectPageInk(&current, drawing: &drawing) {
            change(current.id, to: current, drawing: drawing)
        }
        return current
    }

    func endReading(_ input: BoardBlock) {
        guard input.supportsMarkup else { apply(input, centerNew: false); return }
        var current = input
        var drawing = self.drawing
        do {
            try Documents.restorePageInk(&current, drawing: &drawing)
            change(current.id, to: current, drawing: drawing)
        } catch { issue = error.localizedDescription }
    }

    func change(_ id: String, to block: BoardBlock?, drawing: PKDrawing? = nil) {
        guard ready else { return }
        if let block, !block.valid { issue = "无法保存超出限制的对象"; return }
        let old = blocks.first { $0.id == id }
        guard old != block || drawing != nil else { return }
        let before = drawing == nil ? nil : self.drawing
        if let drawing { install(drawing) }
        history.registerUndo(withTarget: self) { target in target.change(id, to: old, drawing: before) }
        if let i = blocks.firstIndex(where: { $0.id == id }) {
            if let block { blocks[i] = block }
            else { blocks.remove(at: i); unload(id); selected = nil }
        } else if let block { blocks.append(block) }
        refresh(id)
        positionObjects()
        changed()
        updateHistory()
    }

    func snapshot() -> UIImage {
        let bounds = view.bounds
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(2, 1400 / max(1, bounds.width, bounds.height))
        return UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in
            background.drawHierarchy(in: bounds, afterScreenUpdates: true)
            objects.drawHierarchy(in: bounds, afterScreenUpdates: true)
            drawing.image(from: visible, scale: format.scale * canvas.zoomScale).draw(in: bounds)
        }
    }

    private func changed() {
        guard ready else { return }
        if status == .saved { status = .pending }
        revision &+= 1
        pendingSave?.cancel()
        let now = ContinuousClock.now
        let started = firstDirty ?? now
        firstDirty = started
        let deadline = min(now + .milliseconds(450), started + .seconds(2))
        pendingSave = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            self?.firstDirty = nil
            self?.writeSnapshot()
        }
    }

    private func writeSnapshot() {
        let snapshot = scene
        let current = revision
        let destination = store
        writes.async { [weak self] in
            let success: Bool
            do { try destination.save(snapshot); success = true }
            catch { success = false }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.revision == current else { return }
                self.status = success ? .saved : .failed
            }
        }
    }

    func save() {
        guard ready, status != .saved else { return }
        pendingSave?.cancel()
        pendingSave = nil
        firstDirty = nil
        revision &+= 1
        let snapshot = scene
        do { try writes.sync { try store.save(snapshot) }; status = .saved }
        catch { status = .failed }
    }
}

extension PKStroke {
    // PencilKit preserves the creation date when a stroke is moved or archived.
    var groupKey: String { String(path.creationDate.timeIntervalSinceReferenceDate.bitPattern, radix: 16) }
}
