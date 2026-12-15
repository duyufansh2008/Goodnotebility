import Combine
import PencilKit
import SwiftUI
import PDFKit

@MainActor
final class CanvasController: UIViewController, ObservableObject, PKCanvasViewDelegate, UIGestureRecognizerDelegate {
    enum Status: String {
        case saved = "已保存到本机", pending = "待保存", failed = "保存失败，点按重试"
        case unreadable = "无法读取画板，原文件已保留"
    }
    private static func makeHistory() -> UndoManager {
        let manager = UndoManager()
        manager.levelsOfUndo = 100
        return manager
    }
    private var history = CanvasController.makeHistory()
    override var undoManager: UndoManager? { history }
    let canvas = PKCanvasView()
    let trace = PencilTrace()
    let cursor = PencilCursor()
    let meter = FrameMonitor()
    let viewportChanges = PassthroughSubject<Void, Never>()
    private let background = PaperView()
    private let objects = UIView()
    // Keep ink above PencilKit's lazily created drawing and scroll subviews.
    // Use the scroll view's bounds so all existing board coordinates stay valid.
    let inkSurface = UIView()
    private var restoring = false
    private var erasePending = false
    private var activeSurface: (id: String, host: UIViewController)?
    private var hosts = [String: UIHostingController<BlockLayer>]()
    private let pdfPages = CanvasPDFPages()
    private var blockIndex: CanvasSpatialIndex?
    private var strokeIndex: CanvasSpatialIndex? {
        didSet { if strokeIndex == nil { voice.invalidateInk() } }
    }
    let voice = RecordingSession()
    private let store: BoardStore
    @Published private(set) var ready = false
    var practiceScope: String?
    private var questionCards = [String: TutorMistake]()
    private var questionMatches: Set<String>?
    var onSavedBlocks: (([BoardBlock]) -> Void)?
    private var editedBlocks = Set<String>()
    var recognizesQuestionsSince = Date()
    var canLeaveAfterLoad: Bool { ready || status == .unreadable }
    private var pendingSave: Task<Void, Never>?
    private var firstDirty: ContinuousClock.Instant?
    private var saveDeadline = ContinuousClock.now
    private var contentRevision = 0
    @Published private(set) var savedContentRevision = 0
    private var nativePrefix: PKDrawing?
    private let writes = DispatchQueue(label: "bar.miles.write.autosave", qos: .userInitiated)
    private var revision = 0
    private var baseline: UUID?
    private var additions: [PKStroke] = []
    private var retryAttempt = 0
    private var lastCheckpoint = ContinuousClock.now
    private var previous = Instrument.eraser
    private var fingerDrawing = false
    private var panTouchTypes: [NSNumber]?
    // The live recording uses the same world coordinates and gestures as a
    // saved object. Its unfinished audio belongs to the crash recovery draft.
    private(set) var recordingDraft: BoardBlock?
    private var displayedBlocks: [BoardBlock] {
        guard let recordingDraft else { return blocks }
        return blocks + [recordingDraft]
    }

    func showRecordingDraft(_ item: BoardBlock?) {
        if let previous = recordingDraft { unload(previous.id) }
        recordingDraft = item
        setFingerDrawing(fingerDrawing)
        positionObjects()
    }

    private var moving: BoardBlock?
    private let pinch = UIPinchGestureRecognizer()
    private let turn = UIRotationGestureRecognizer()
    private var transformSource: BoardBlock?
    private var transformFocus = CGPoint.zero
    private var zoomingBoard = false
    private var applyingViewport = false
    private var pinchStart: CGFloat = 1
    private var worldAnchor = CGPoint.zero
    private let drag = UIPanGestureRecognizer()
    private let pick = UITapGestureRecognizer()
    private let double = UITapGestureRecognizer()
    private let rulerTap = UITapGestureRecognizer()
    let liveInk = LiveInk()
    private let tiles = InkTiles()
    var darkPaper: Bool { tiles.darkPaper }
    // PencilKit runs in a fixed light appearance so it cannot also adjust colored ink.
    // Keep the stored ink separate from its on-screen substitute even when
    // several imported strokes share the same creation date.
    private struct InkIdentity: Hashable {
        let date: Date
        let seed: UInt32
        init(_ stroke: PKStroke) {
            date = stroke.path.creationDate
            seed = stroke.randomSeed
        }
    }
    private var originalInk = [InkIdentity: PKInk]()
    private struct NativeContact {
        let start: Int
        let ink: PKInk
        var ended = false
    }
    private var nativeContact: NativeContact?
    private var applyingInkAppearance = false

    private var nativeDrawing: PKDrawing {
        let native = canvas.drawing
        guard !originalInk.isEmpty else { return native }
        var strokes = native.strokes
        for i in strokes.indices {
            if let ink = originalInk[InkIdentity(strokes[i])] { strokes[i].ink = ink }
        }
        return PKDrawing(strokes: strokes)
    }

    private func displayDrawing(_ source: PKDrawing, remember: Bool) -> PKDrawing {
        if remember { originalInk.removeAll(keepingCapacity: true) }
        return Paper.displayDrawing(source, dark: darkPaper) { stroke in
            if remember { originalInk[InkIdentity(stroke)] = stroke.ink }
        }
    }

    var drawing: PKDrawing {
        var result = nativeDrawing
        guard !tiles.strokes.isEmpty else { return result }
        result.strokes.append(contentsOf: tiles.strokes)
        return result
    }
    var lastInkDate: Date? {
        (tiles.strokes.last ?? canvas.drawing.strokes.last)?.path.creationDate
    }
    var mayReload: Bool {
        ready && !voice.locked && !isFocused && status == .saved && !liveInk.isActive && !trace.trackingInput && !canvas.isDragging &&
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
    var editingGraphID: String? { didSet { positionObjects() } }
    @Published var palette = false
    @Published var openSelected = false
    var summonCenter: CGPoint?
    @Published var ask = false
    @Published var inkSelection: PKDrawing? {
        didSet { if inkSelection == nil { lassoLabels.removeAll() } }
    }
    private var lassoLabels = Set<String>()
    var hasLassoLabels: Bool { !lassoLabels.isEmpty }
    @Published var textPoint: CGPoint?
    @Published var issue: String?
    @Published var paper = Paper.plain {
        didSet { background.paper = paper; refreshAppearance(); changed() }
    }
    @Published var tools = ToolSettings() { didSet { configureTool(); changed() } }
    @Published var instrument = Instrument.pen {
        didSet {
            if oldValue != instrument {
                inkSelection = nil
                if instrument != .move { stopSurface() }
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
    var lowPower = false {
        didSet { meter.lowPower = lowPower }
    }
    var askGesture = true {
        didSet { if oldValue && !askGesture { liveInk.cancelSummon() } }
    }
    var allowGestureScreenshot = false
    var activeBlock: BoardBlock? { blocks.first { $0.id == selected } }
    // Rendering, hit testing and tools share one editable subset. Only a complete
    // board may leave this controller for autosave, sync or export.
    private struct Focus {
        let original: Board
        let blockIndex: Int
        let inkIndices: IndexSet
        let boardHistory: UndoManager

        var id: String { original.blocks[blockIndex].id }

        func merging(_ edits: PKDrawing) -> PKDrawing {
            let strokes = original.drawing.strokes
            guard inkIndices.count < strokes.count else { return edits }
            // PencilKit preserves the path date when moving or erasing. Keep the
            // original depth of annotations interleaved with unrelated ink.
            var replacements = Dictionary(grouping: edits.strokes, by: { $0.path.creationDate })
            var result = [PKStroke]()
            for (i, stroke) in strokes.enumerated() {
                if !inkIndices.contains(i) { result.append(stroke) }
                else if let group = replacements.removeValue(forKey: stroke.path.creationDate) {
                    result.append(contentsOf: group)
                }
            }
            result.append(contentsOf: edits.strokes.filter { replacements[$0.path.creationDate] != nil })
            return PKDrawing(strokes: result)
        }
    }
    @Published private var focus: Focus?
    var isFocused: Bool { focus != nil }
    @Published var confirmFocusExit = false

    var allBlocks: [BoardBlock] {
        guard let focus else { return blocks }
        var result = focus.original.blocks
        if let file = blocks.first(where: { $0.id == focus.id }) { result[focus.blockIndex] = file }
        else { result.remove(at: focus.blockIndex) }
        result.append(contentsOf: blocks.filter { $0.id != focus.id })
        return result
    }

    var scene: Board {
        Board(drawing: focus?.merging(drawing) ?? drawing, zoom: canvas.zoomScale, center: boardCenter,
              blocks: allBlocks, paper: paper, tools: tools, inkGroups: inkGroups)
    }

    func enterFocus(_ file: BoardBlock) {
        guard ready, !isFocused, !liveInk.isActive, !trace.trackingInput, !zoomingBoard,
              canvas.drawingGestureRecognizer.state == .possible, moving == nil, transformSource == nil,
              let index = blocks.firstIndex(where: { $0.id == file.id }) else { return }
        let original = scene
        let item = blocks[index]
        let indices = Documents.focusInk(item, in: original.drawing) { point in
            self.hit(point)?.id == item.id
        }
        focus = Focus(original: original, blockIndex: index, inkIndices: indices, boardHistory: history)
        history = Self.makeHistory()
        let strokes = original.drawing.strokes
        setContents([item], drawing: PKDrawing(strokes: indices.map { strokes[$0] }))
    }

    func exitFocus() {
        guard let focus else { return }
        let merged = scene
        let edited = history.canUndo
        history = focus.boardHistory
        self.focus = nil
        confirmFocusExit = false
        setContents(merged.blocks, drawing: merged.drawing)
        if edited {
            history.registerUndo(withTarget: self) { [original = focus.original] in $0.restoreContents(original) }
            updateHistory()
            changed()
        }
    }

    // Group the session's edits in the full board history. Its undo commands
    // must never install a partial drawing after the other files are visible.
    private func restoreContents(_ state: Board) {
        let previous = scene
        history.registerUndo(withTarget: self) { $0.restoreContents(previous) }
        inkGroups = state.inkGroups
        setContents(state.blocks, drawing: state.drawing)
        changed()
    }

    private func setContents(_ items: [BoardBlock], drawing: PKDrawing) {
        inkSelection = nil
        selected = nil
        // Keep unchanged tiles mounted so the current document never flashes blank.
        let retained = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        for item in blocks where retained[item.id] != item { unload(item.id) }
        blockIndex = nil
        blocks = items
        install(drawing)
        positionObjects()
        updateHistory()
    }

    init(store: BoardStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
        voice.connect(self, store: store)
    }
    required init?(coder: NSCoder) { fatalError("No storyboard") }

    override func loadView() {
        view = UIView()
        for part in [background, objects, canvas, inkSurface] {
            part.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            part.frame = view.bounds
            view.addSubview(part)
        }
        inkSurface.isUserInteractionEnabled = false
        inkSurface.backgroundColor = .clear
        inkSurface.isOpaque = false
        inkSurface.clipsToBounds = true
        background.isUserInteractionEnabled = false
        objects.isUserInteractionEnabled = false
        objects.clipsToBounds = true
        canvas.accessibilityIdentifier = "writing-surface"
        canvas.isAccessibilityElement = true
        canvas.accessibilityLabel = "书写画板"
        canvas.overrideUserInterfaceStyle = .light
        canvas.backgroundColor = .clear
        background.onStyleChange = { [weak self] in self?.refreshAppearance() }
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
        view.addGestureRecognizer(turn)
        trace.delegate = self
        meter.observePower()
        trace.monitor = meter
        cursor.monitor = meter
        meter.onDisplay = { [weak self] interval in
            guard let self else { return }
            if self.erasePending {
                self.erasePending = false
                self.tiles.erase(self.trace.stroke, width: self.tools.eraser, whole: self.tools.byStroke)
                self.tiles.position(self.canvas)
            }
            self.liveInk.displayPending(interval: interval, meter: self.meter)
        }
        trace.boardCanvas = canvas
        trace.onContactChanged = { [weak self] active in self?.cursor.inContact = active }
        tiles.busy = { [weak self] in self?.trace.trackingInput == true || self?.liveInk.isActive == true }
        tiles.attach(inkSurface)
        liveInk.attach(to: inkSurface)
        trace.onUpdate = { [weak self] samples in
            guard let self, self.ready else { return }
            if !samples.samples.isEmpty {
                DeviceEvents.record(.writing)
                if self.usesTracedInk || (self.instrument == .eraser && !self.tiles.strokes.isEmpty) {
                    self.alignInkSurface()
                    self.meter.tick(lowPower: self.lowPower)
                } else if self.meter.enabled { self.meter.tick(lowPower: self.lowPower) }
            }
            if self.instrument == .eraser {
                self.erase(samples, commit: false)
                return
            }
            if self.usesTracedInk {
                self.liveInk.update(samples, in: self)
            } else if self.observesNativeKnot {
                self.liveInk.observeNative(samples, in: self)
            }
        }
        trace.onEnd = { [weak self] samples, _ in
            guard let self, self.ready else { return }
            defer { self.settleInkOwner() }
            if self.usesTracedInk || self.instrument == .eraser { self.alignInkSurface() }
            if self.meter.enabled && !samples.samples.isEmpty { self.meter.tick(lowPower: self.lowPower) }
            if self.instrument == .eraser { self.erase(samples, commit: true); return }
            if self.instrument == .lasso { self.selectInk(samples.samples); return }
            if self.usesTracedInk {
                self.liveInk.finish(samples, in: self)
            } else if self.observesNativeKnot {
                self.liveInk.finishNative(samples, in: self)
            }
        }
        // Observe contact at the desk boundary, independent of PKCanvasView's
        // internal gesture setup and the drawing-enabled state of its current tool.
        view.addGestureRecognizer(trace)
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

    private func alignInkSurface() {
        // Insets make empty space scrollable, but only contentSize gives
        // PencilKit a drawable region. Grow outside of an active stroke.
        if ready, !applyingViewport, !trace.trackingInput {
            let size = InkLayout.expandedSize(canvas.contentSize, viewport: canvas.bounds)
            if size != canvas.contentSize {
                applyingViewport = true
                let offset = canvas.contentOffset
                UIView.performWithoutAnimation {
                    canvas.contentSize = size
                    if canvas.contentOffset != offset { canvas.contentOffset = offset }
                }
                applyingViewport = false
            }
        }
        guard inkSurface.bounds != canvas.bounds else { return }
        UIView.performWithoutAnimation { inkSurface.bounds = canvas.bounds }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        synchronizeAppearance()
        alignInkSurface()
        liveInk.prepareForDisplay()
        if ready { canvas.becomeFirstResponder() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        synchronizeAppearance()
        if let screen = view.window?.screen { meter.screen = screen }
        alignInkSurface()
        restoreIfNeeded()
        // A style change can arrive while the desk has no drawable bounds.
        if ready, tiles.needsLayout { tiles.position(canvas) }
    }

    private func restoreIfNeeded() {
        guard !ready, !restoring, status != .unreadable, !canvas.bounds.isEmpty else { return }
        for name in [Notification.Name.NSUndoManagerDidCloseUndoGroup,
                     .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(historyEvent),
                                                    name: name, object: nil)
        }
        restore()
    }

    func restore() {
        guard !ready, !restoring, status != .unreadable else { return }
        restoring = true
        defer { restoring = false }
        do {
            var board = try store.load()
            for index in board.blocks.indices where board.blocks[index].pdfSizes != nil {
                // Web archives and interrupted reader sessions can contain page-local ink.
                // Leave damaged annotations intact instead of refusing the rest of the board.
                if (try? Documents.restorePageInk(&board.blocks[index], drawing: &board.drawing)) == true {
                    // Checkpoint the restored layer before any new strokes can be journaled above it.
                    board.baseline = nil
                }
            }
            // Resolve the input owner before splitting the restored drawing.
            canvas.zoomScale = board.zoom
            trace.zoom = canvas.zoomScale
            paper = board.paper
            tools = board.tools
            instrument = Instrument(web: tools.lastTool ?? "pencil") ?? .pen
            inkGroups = board.inkGroups
            blockIndex = nil
            blocks = board.blocks
            install(board.drawing)
            canvas.accessibilityValue = String(board.drawing.strokes.count)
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
            baseline = board.baseline
            alignInkSurface()
            measuredOrigin = canvas.bounds.origin
            measuredZoom = canvas.zoomScale
            ready = true
            status = .saved
            voice.recover()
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
        if canvas.contentInset.top != edge {
            canvas.contentInset = UIEdgeInsets(top: edge, left: edge, bottom: edge, right: edge)
        }
    }

    func setFingerDrawing(_ enabled: Bool) {
        fingerDrawing = enabled
        trace.includeFinger = enabled && instrument != .move && instrument != .text
        let editing = instrument == .move || instrument == .text
        let canSelect = editing || !enabled || voice.itemID != nil || voice.capturing
        let canDrag = instrument == .move || !enabled
        if drag.isEnabled != canDrag { drag.isEnabled = canDrag }
        if pick.isEnabled != canSelect { pick.isEnabled = canSelect }
        let canOpen = instrument == .move || (!enabled && instrument != .text)
        if double.isEnabled != canOpen { double.isEnabled = canOpen }
        let policy: PKCanvasViewDrawingPolicy = enabled ? .anyInput : .pencilOnly
        if canvas.drawingPolicy != policy { canvas.drawingPolicy = policy }
        // PencilKit may give back Pencil scrolling when its own pen is off.
        // A custom pen still owns Pencil contact. Preserve touchpad and finger pan.
        let pan = canvas.panGestureRecognizer
        if usesTracedInk {
            if panTouchTypes == nil { panTouchTypes = pan.allowedTouchTypes }
            let types = [UITouch.TouchType.direct, .indirect, .indirectPointer].map { NSNumber(value: $0.rawValue) }
            if pan.allowedTouchTypes != types { pan.allowedTouchTypes = types }
        } else if let original = panTouchTypes {
            pan.allowedTouchTypes = original
            panTouchTypes = nil
        }
        let minimum = enabled && instrument != .move && instrument != .text ? 2 : 1
        if canvas.panGestureRecognizer.minimumNumberOfTouches != minimum {
            canvas.panGestureRecognizer.minimumNumberOfTouches = minimum
        }
    }

    // Read the installed owner, not the transient zoom of an in-flight pinch.
    private var usesTracedInk: Bool { trace.ownsContact }

    private var wantsTracedInk: Bool {
        guard !canvas.isRulerActive else { return false }
        if instrument == .marker { return true }
        guard instrument == .pen else { return false }
        if tools.style == "铅笔" { return true }
        return canvas.zoomScale <= InkLayout.overviewLimit && (tools.style == "单线" || tools.style == "毛笔")
    }

    private func settleInkOwner() {
        guard ready, !zoomingBoard, !trace.trackingInput, !liveInk.isActive,
              usesTracedInk != wantsTracedInk else { return }
        configureTool()
    }

    var observesNativeKnot: Bool {
        askGesture && instrument == .pen && !canvas.isRulerActive && !usesTracedInk
    }

    // PencilKit continues to own native strokes and the single eraser cursor.
    // Never transfer the visible Miles masks to its asynchronous renderer on tap.
    private var displaysTiles: Bool { usesTracedInk || instrument == .eraser }

    private func erase(_ samples: StrokeTrace, commit: Bool) {
        guard !tiles.strokes.isEmpty else { return }
        // The trace is cumulative. Fold all intervening contacts into a single
        // sweep, consuming corrections before PencilTrace clears dirtyIndex.
        erasePending = !commit && samples.dirtyIndex == nil && samples.samples.count > 1 &&
            meter.driving && view.window != nil
        if erasePending { return }
        tiles.erase(samples, width: tools.eraser, whole: tools.byStroke)
        if commit, tiles.canCommitMasks {
            let previous = drawing
            tiles.commitMasks()
            history.registerUndo(withTarget: self) { target in target.replaceInk(previous) }
            committedInkChanged()
        } else if commit, let strokes = tiles.erasedStrokes() {
            replaceInk(PKDrawing(strokes: nativeDrawing.strokes + strokes))
        } else {
            if commit { tiles.cancelErase() }
            tiles.position(canvas)
        }
    }

    func synchronizeAppearance() {
        guard isViewLoaded else { return }
        if paper.isDark(in: background.paperTraits) != darkPaper { refreshAppearance() }
    }

    private func refreshAppearance() {
        let next = paper.isDark(in: background.paperTraits)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        background.refreshPaper()
        background.position(canvas)
        guard next != darkPaper else { return }
        // Reconstruct original ink under the old mapping before changing it.
        rememberNativeInk(canvas)
        let source = nativeDrawing
        tiles.darkPaper = next
        if !source.strokes.isEmpty { installNative(source, appearanceOnly: true) }
        tiles.position(canvas)
        liveInk.recolor(dark: next)
        cursor.hideTip()
        refreshToolInk()
    }

    private func refreshToolInk() {
        canvas.tool = tools.tool(instrument, on: darkPaper ? .dark : .plain)
        cursor.color = Paper.displayInk(tools.baseColor(instrument), dark: darkPaper)
    }

    func configureTool() {
        erasePending = false
        cursor.hideTip()
        tiles.cancelErase()
        tiles.position(canvas)
        liveInk.cancel()
        trace.ownsContact = wantsTracedInk
        let swapMode = ready && (displaysTiles ? tiles.strokes.isEmpty && canvas.drawing.strokes.last?.hasMilesFootprint == true : !tiles.strokes.isEmpty)
        refreshToolInk()
        cursor.settings = tools
        cursor.tool = instrument
        let editing = instrument == .move || instrument == .text
        if #available(iOS 18.0, *) { canvas.isDrawingEnabled = !editing && !usesTracedInk }
        else { canvas.drawingGestureRecognizer.isEnabled = !editing && !usesTracedInk }
        trace.needsPredictions = usesTracedInk
        if !editing, selected != nil { selected = nil }
        if swapMode { install(drawing) }
        setFingerDrawing(fingerDrawing)
    }

    func setZoom(_ scale: CGFloat) {
        guard ready, !zoomingBoard else { return }
        let focus = CGPoint(x: canvas.bounds.width / 2, y: canvas.bounds.height / 2)
        applyZoom(scale, anchor: boardCenter, at: focus)
    }

    // UIScrollView may report intermediate offsets during both the scale and
    // inset writes. Publish just the final anchored viewport to all renderers.
    private func applyZoom(_ scale: CGFloat, anchor: CGPoint, at focus: CGPoint) {
        guard scale.isFinite, scale > 0, anchor.x.isFinite, anchor.y.isFinite,
              focus.x.isFinite, focus.y.isFinite else { return }
        let range = Board.magnification
        let z = min(range.upperBound, max(range.lowerBound, scale))
        applyingViewport = true
        UIView.performWithoutAnimation {
            if canvas.zoomScale != z { canvas.setZoomScale(z, animated: false) }
            updateMargins()
            let actual = canvas.zoomScale
            canvas.setContentOffset(CGPoint(x: anchor.x * actual - focus.x,
                                            y: anchor.y * actual - focus.y), animated: false)
        }
        applyingViewport = false
        scrollViewDidZoom(canvas)
    }

    func beginBoardZoom(at focus: CGPoint) {
        guard ready, !zoomingBoard, focus.x.isFinite, focus.y.isFinite,
              Board.magnification.contains(canvas.zoomScale) else { return }
        DeviceEvents.record(.zoom)
        zoomingBoard = true
        tiles.pinching = true
        pinchStart = canvas.zoomScale
        let offset = canvas.contentOffset
        worldAnchor = CGPoint(x: (offset.x + focus.x) / pinchStart, y: (offset.y + focus.y) / pinchStart)
        tiles.focus = worldAnchor
        canvas.panGestureRecognizer.isEnabled = false
        canvas.setContentOffset(offset, animated: false)
    }

    func updateBoardZoom(scale: CGFloat, at focus: CGPoint, touches: Int) {
        // On lift the centroid can briefly be the remaining finger.
        guard zoomingBoard, touches == 2 else { return }
        applyZoom(pinchStart * scale, anchor: worldAnchor, at: focus)
    }

    func endBoardZoom() {
        guard zoomingBoard else { return }
        let offset = canvas.contentOffset
        UIView.performWithoutAnimation {
            canvas.panGestureRecognizer.isEnabled = true
            if canvas.contentOffset != offset { canvas.setContentOffset(offset, animated: false) }
        }
        zoomingBoard = false
        tiles.pinching = false
        settleInkOwner()
        tiles.position(canvas)
        tiles.focus = nil
        changed(incremental: true, viewportOnly: true)
    }

    private func target(for gesture: UIGestureRecognizer) -> BoardBlock? {
        guard gesture.numberOfTouches == 2, !isFocused || instrument == .move else { return nil }
        let targets = (0..<2).compactMap { i -> BoardBlock? in
            let p = gesture.location(ofTouch: i, in: canvas)
            return hit(CGPoint(x: p.x / canvas.zoomScale, y: p.y / canvas.zoomScale))
        }
        // A selected diagram may be smaller than the distance between fingers.
        // A pinch centred on it should still move the object, not the paper.
        if instrument == .move, let selected, let center = hit(point(gesture)), center.id == selected,
           questionCards[center.id]?.locked != true, [.image, .text, .sheet].contains(center.kind) { return center }
        guard targets.count == 2, targets[0].id == targets[1].id, !targets[0].continuousPDF,
              targets[0].recording?.locked != true,
              questionCards[targets[0].id] == nil || (instrument == .move && questionCards[targets[0].id]?.locked != true) else { return nil }
        return targets[0]
    }

    @objc private func turnObject(_ gesture: UIRotationGestureRecognizer) { transformObject(gesture) }

    private func transformObject(_ gesture: UIGestureRecognizer) {
        if gesture.state == .began, transformSource == nil {
            guard !zoomingBoard, let block = target(for: gesture) else { return }
            DeviceEvents.record(.object)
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
            guard gesture.numberOfTouches == 2, pinch.scale.isFinite, pinch.scale > 0, turn.rotation.isFinite else { return }
            let minimum = max(0.01, 32 / max(1, min(source.frame.width, source.frame.height)))
            let zoom = min(32768 / max(source.frame.width, source.frame.height), max(minimum, pinch.scale))
            let delta = CGPoint(x: source.frame.midX-transformFocus.x, y: source.frame.midY-transformFocus.y)
                .applying(CGAffineTransform(rotationAngle: turn.rotation))
            var item = source
            item.rotation = atan2(sin(source.rotation + turn.rotation), cos(source.rotation + turn.rotation))
            item.frame.size = CGSize(width: source.frame.width * zoom, height: source.frame.height * zoom)
            if item.kind == .text { item.size = min(96, max(8, source.size * zoom)) }
            let p = point(gesture)
            item.center(at: CGPoint(x: p.x + zoom*delta.x, y: p.y + zoom*delta.y))
            guard item.valid else { return }
            moving = item
            meter.tick(lowPower: lowPower, action: .zoom)
            positionObjects()
        case .ended, .failed, .cancelled:
            let result = moving
            transformSource = nil
            moving = nil
            canvas.panGestureRecognizer.isEnabled = true
            if gesture.state == .ended, let result, result != source { commitTransform(result) }
            positionObjects()
        default: break
        }
    }

    @objc private func magnify(_ gesture: UIPinchGestureRecognizer) {
        if transformSource != nil || (gesture.state == .began && target(for: gesture) != nil) {
            transformObject(gesture)
            return
        }
        switch gesture.state {
        case .began:
            if gesture.numberOfTouches == 2 { beginBoardZoom(at: gesture.location(in: view)) }
        case .changed:
            updateBoardZoom(scale: gesture.scale, at: gesture.location(in: view), touches: gesture.numberOfTouches)
        case .ended, .cancelled, .failed:
            if isFocused && zoomingBoard && gesture.state == .ended && gesture.scale < 0.62 {
                confirmFocusExit = true
            }
            endBoardZoom()
        default: break
        }
    }

    func highlightSearch(_ bounds: CGRect) {
        let highlight = UIView(frame: bounds.insetBy(dx: -4, dy: -3).applying(
            CGAffineTransform(scaleX: canvas.zoomScale, y: canvas.zoomScale)))
        highlight.isUserInteractionEnabled = false
        highlight.backgroundColor = UIColor.systemYellow.withAlphaComponent(0.38)
        highlight.layer.cornerRadius = 5
        canvas.addSubview(highlight)
        UIView.animate(withDuration: 0.45, delay: 1.6, options: [.allowUserInteraction],
                       animations: { highlight.alpha = 0 }, completion: { _ in highlight.removeFromSuperview() })
    }

    // Native and tiled ink have separate storage orders. A moved stroke keeps its
    // creation date, but its first sample must be mapped back to canvas coordinates.
    static func firstInkPoint(_ strokes: [PKStroke]) -> CGPoint? {
        var earliest: Date?
        var first: CGPoint?
        for stroke in strokes {
            if let earliest, stroke.path.creationDate >= earliest { continue }
            guard let sample = stroke.path.first else { continue }
            var location = sample.location
            if let mask = stroke.mask, !mask.contains(location) {
                guard let start = stroke.maskedPathRanges.first?.lowerBound else { continue }
                location = stroke.path.interpolatedPoint(at: start).location
            }
            let point = location.applying(stroke.transform)
            guard point.x.isFinite, point.y.isFinite else { continue }
            first = point
            earliest = stroke.path.creationDate
        }
        return first
    }

    func centerOnFirstInk(animated: Bool) {
        guard ready, !liveInk.isActive, !trace.trackingInput, !zoomingBoard else { return }
        let point = Self.firstInkPoint(drawing.strokes) ?? blocks.first?.focusCenter ?? Board().center
        go(to: point, animated: animated)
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
        // Pre-1.5.1 diagrams stored labels separately. Only include enclosed
        // plain text when explicitly requested from the lasso menu.
        lassoLabels = Set(self.candidates(in: bounds).compactMap { _, item in
            guard item.kind == .text, item.exerciseCode == nil,
                  path.contains(CGPoint(x: item.frame.midX, y: item.frame.midY), using: .evenOdd)
            else { return nil }
            return item.id
        })
        let strokes = drawing.strokes
        if strokeIndex == nil, strokes.count >= 256 {
            strokeIndex = CanvasSpatialIndex(strokes.map(\.renderBounds))
        }
        let candidates = strokeIndex?.candidates(in: bounds) ?? Array(strokes.indices)
        let selected = candidates.compactMap { index -> PKStroke? in
            guard strokes.indices.contains(index) else { return nil }
            let stroke = strokes[index]
            guard bounds.intersects(stroke.renderBounds),
                  stroke.path.contains(where: { path.contains($0.location.applying(stroke.transform), using: .evenOdd) })
            else { return nil }
            return stroke
        }
        let groups = Set(selected.compactMap { inkGroups[$0.groupKey] })
        guard !groups.isEmpty else {
            inkSelection = selected.isEmpty ? nil : PKDrawing(strokes: selected)
            return
        }
        let members = Set(selected.map(\.groupKey))
        let all = strokes.filter { stroke in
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

    func layoutForSelection(_ selection: PKDrawing) -> InkArrangement {
        InkArrangement(selection, groups: inkGroups)
    }

    func arrangeSelection(_ input: PKDrawing, result: PKDrawing) {
        guard inkSelection == input, result.strokes.count == input.strokes.count else { return }
        let keys = Set(input.strokes.map(\.groupKey))
        var all = drawing.strokes
        let indices = all.indices.filter { keys.contains(all[$0].groupKey) }
        guard indices.count == result.strokes.count else { return }
        for (index, replacement) in zip(indices, result.strokes) {
            guard all[index].groupKey == replacement.groupKey else { return }
            all[index] = replacement
        }
        inkSelection = nil
        replaceInk(PKDrawing(strokes: all))
    }

    func transformLasso(scale: CGFloat = 1, angle: CGFloat = 0, includeLabels: Bool) {
        guard let selection = inkSelection, !selection.bounds.isEmpty, scale.isFinite, scale > 0,
              angle.isFinite, max(selection.bounds.width, selection.bounds.height) * scale <= 32768 else { return }
        let labels = includeLabels ? blocks.filter { lassoLabels.contains($0.id) } : []
        let bounds = labels.reduce(selection.bounds) { $0.union($1.canvasBounds) }
        let transform = CGAffineTransform(translationX: bounds.midX, y: bounds.midY)
            .rotated(by: angle).scaledBy(x: scale, y: scale).translatedBy(x: -bounds.midX, y: -bounds.midY)
        let edits = labels.map { original in
            var item = original
            let center = CGPoint(x: item.frame.midX, y: item.frame.midY).applying(transform)
            item.frame.size = CGSize(width: item.frame.width * scale, height: item.frame.height * scale)
            item.center(at: center)
            item.size *= scale
            item.rotation += angle
            return item
        }
        guard edits.allSatisfy(\.valid) else { issue = "内容超过画板支持的范围"; return }
        let keys = Set(selection.strokes.map(\.groupKey))
        let savedLabels = lassoLabels
        history.beginUndoGrouping()
        defer { history.endUndoGrouping() }
        transformSelection(by: transform)
        for item in edits { change(item.id, to: item) }
        let updated = drawing.strokes.filter { keys.contains($0.groupKey) }
        if !updated.isEmpty {
            inkSelection = PKDrawing(strokes: updated)
            lassoLabels = savedLabels
        }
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
        strokeIndex = nil
        tiles.reset()
        let strokes = drawing.strokes
        var split = strokes.endIndex
        if displaysTiles {
            while split > 0 && strokes[split - 1].hasMilesFootprint { split -= 1 }
            for stroke in strokes[split...] { tiles.push(stroke) }
        }
        installNative(split == strokes.count ? drawing : PKDrawing(strokes: Array(strokes.prefix(split))))
        tiles.position(canvas)
        canvas.accessibilityValue = String(drawing.strokes.count)
    }

    private func installNative(_ source: PKDrawing, appearanceOnly: Bool = false) {
        let wasAdapted = !originalInk.isEmpty
        let display = displayDrawing(source, remember: true)
        if appearanceOnly && !wasAdapted && originalInk.isEmpty { return }
        if !appearanceOnly { nativeContact = nil }
        let wasApplying = applyingInkAppearance
        applyingInkAppearance = appearanceOnly
        defer { applyingInkAppearance = wasApplying }
        let registrar = canvas.undoManager
        registrar?.disableUndoRegistration()
        defer { registrar?.enableUndoRegistration() }
        canvas.drawing = display
    }

    func appendInk(_ stroke: PKStroke) {
        voice.wrote(stroke)
        guard usesTracedInk && stroke.hasMilesFootprint else {
            var next = drawing
            next.strokes.append(stroke)
            replaceInk(next)
            return
        }
        tiles.push(stroke)
        history.registerUndo(withTarget: self) { $0.undoAppend(stroke) }
        committedInkChanged(append: stroke)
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

    private func committedInkChanged(append: PKStroke? = nil) {
        strokeIndex = nil
        tiles.position(canvas)
        canvas.accessibilityValue = String(canvas.drawing.strokes.count + tiles.strokes.count)
        if let append, baseline != nil, !isFocused, additions.count < 128 {
            additions.append(append)
            changed(incremental: true)
        } else { changed() }
        updateHistory()
    }

    func replaceInk(_ next: PKDrawing) {
        let previous = drawing
        install(next)
        history.registerUndo(withTarget: self) { target in target.replaceInk(previous) }
        changed()
        updateHistory()
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        nativeContact = nil
        if nativePrefix == nil, baseline != nil, additions.isEmpty, !isFocused,
           !usesTracedInk, tiles.strokes.isEmpty, instrument == .pen || instrument == .marker {
            nativePrefix = nativeDrawing
        }
        guard darkPaper, !usesTracedInk, instrument == .pen || instrument == .marker,
              let pen = canvasView.tool as? PKInkingTool else { return }
        let source = tools.baseColor(instrument)
        guard !Paper.displayInk(source, dark: true).isEqual(source) else { return }
        // Capture the chosen ink at contact, never infer it from a white stroke
        // or from the tool selected when PencilKit eventually finishes.
        nativeContact = NativeContact(start: canvasView.drawing.strokes.count,
                                      ink: PKInk(pen.inkType, color: source))
    }

    private func rememberNativeInk(_ view: PKCanvasView) {
        guard let contact = nativeContact else { return }
        let strokes = view.drawing.strokes
        guard strokes.count > contact.start else { return }
        for stroke in strokes.dropFirst(contact.start) {
            originalInk[InkIdentity(stroke)] = contact.ink
        }
        // Drawing-change callbacks may arrive before or after the tool-end event.
        if contact.ended {
            nativeContact = nil
            // The final white display stroke can arrive after the paper has
            // already returned to light. Restore the captured source now.
            if !darkPaper { installNative(nativeDrawing, appearanceOnly: true) }
        }
    }

    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        nativeContact?.ended = true
        rememberNativeInk(canvasView)
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !applyingInkAppearance else { return }
        rememberNativeInk(canvasView)
        strokeIndex = nil
        inkSelection = nil
        if voice.capturing, !usesTracedInk, let stroke = canvasView.drawing.strokes.last { voice.wrote(stroke) }
        canvas.accessibilityValue = String(canvasView.drawing.strokes.count + tiles.strokes.count)
        changed(incremental: nativePrefix != nil && !usesTracedInk && tiles.strokes.isEmpty &&
                (instrument == .pen || instrument == .marker))
        updateHistory()
    }

    func undo() { inkSelection = nil; history.undo(); updateHistory() }
    func redo() { inkSelection = nil; history.redo(); updateHistory() }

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

    private var measuredOrigin = CGPoint.zero
    private var measuredZoom: CGFloat = 1

    private func measureViewportChange() {
        let zoom = canvas.zoomScale, origin = canvas.bounds.origin
        guard ready, zoom != measuredZoom || origin != measuredOrigin else { return }
        let scaling = zoomingBoard || zoom != measuredZoom
        let distance = hypot(origin.x - measuredOrigin.x, origin.y - measuredOrigin.y)
        measuredOrigin = origin
        measuredZoom = zoom
        meter.tick(lowPower: lowPower, action: scaling ? .zoom : .pan, distance: distance)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !applyingViewport else { return }
        if followsViewport { objectWillChange.send() }
        positionObjects()
        measureViewportChange()
        changed(incremental: true, viewportOnly: true)
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        guard !applyingViewport, Board.magnification.contains(scrollView.zoomScale) else { return }
        if followsViewport { objectWillChange.send() }
        measureViewportChange()
        trace.zoom = canvas.zoomScale
        settleInkOwner()
        let percent = Int((scrollView.zoomScale * 100).rounded())
        if percent != zoomPercent { zoomPercent = percent }
        positionObjects()
        if !zoomingBoard { changed(incremental: true, viewportOnly: true) }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { trackPDFPage() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { trackPDFPage() }

    private func trackPDFPage() {
        guard let item = hit(boardCenter, reading: true), item.continuousPDF,
              let index = blocks.firstIndex(where: { $0.id == item.id }), blocks[index].page != item.page else { return }
        blocks[index].page = item.page
        if selected == item.id { positionObjects() }
        changed()
    }

    private func stopSurface() {
        guard let surface = activeSurface else { return }
        hosts[surface.id]?.view.isHidden = false
        surface.host.willMove(toParent: nil)
        surface.host.view.removeFromSuperview()
        surface.host.removeFromParent()
        activeSurface = nil
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        DeviceEvents.record(.memoryWarning)
        strokeIndex = nil
        blockIndex = nil
        liveInk.trimTextures()
        tiles.trim()
        tiles.position(canvas)
    }

    private func candidates(in rect: CGRect, includeMoving: Bool = false) -> [(Int, BoardBlock)] {
        // Keep a linear fast path for the typical small board. A drag changes
        // only its preview, never the index of committed world coordinates.
        if blockIndex == nil, blocks.count >= 32 {
            blockIndex = CanvasSpatialIndex(blocks.map(\.canvasBounds))
        }
        var indices = blockIndex?.candidates(in: rect) ?? Array(blocks.indices)
        if includeMoving, let moving, moving.id != recordingDraft?.id,
           let index = blocks.firstIndex(where: { $0.id == moving.id }), !indices.contains(index) {
            indices.append(index)
        }
        var result = indices.map { ($0, blocks[$0]) }
        if let recordingDraft { result.append((blocks.count, recordingDraft)) }
        return result
    }

    private func positionObjects() {
        guard !applyingViewport, Board.magnification.contains(canvas.zoomScale),
              canvas.bounds.midX.isFinite, canvas.bounds.midY.isFinite else { return }
        alignInkSurface()
        tiles.position(canvas)
        if let surface = activeSurface,
           surface.id != selected || instrument != .move || (activeBlock?.kind != .video && activeBlock?.exerciseCode == nil) {
            stopSurface()
        }
        background.position(canvas)
        viewportChanges.send()
        guard !blocks.isEmpty || recordingDraft != nil else { return }
        let z = canvas.zoomScale
        let viewport = visible.insetBy(dx: -120/z, dy: -120/z)
        let visibleItems = candidates(in: viewport, includeMoving: true)
        let ids = Set(visibleItems.map { $0.1.id })
        for id in Set(hosts.keys).union(pdfPages.mountedIDs) where !ids.contains(id) { unload(id) }
        for (depth, item) in visibleItems {
            if item.pdfSizes != nil {
                pdfPages.position(item, in: viewport, depth: CGFloat(depth),
                                  canvas: canvas, objects: objects, view: view,
                                  moving: moving, selected: selected)
                continue
            }
            let current = moving.flatMap { $0.id == item.id ? $0 : nil } ?? item
            let rect = current.frame
            guard viewport.intersects(current.canvasBounds) else {
                unload(item.id)
                continue
            }
            if hosts[item.id] == nil { mount(item) }
            guard let layer = hosts[item.id]?.view else { continue }
            layer.isHidden = item.id == editingGraphID
            layer.layer.zPosition = CGFloat(depth)
            // The SwiftUI root still describes the committed block during a
            // gesture. Scale that view without clipping it to a new layout.
            layer.bounds = CGRect(origin: .zero, size: item.frame.size)
            layer.center = CGPoint(x: rect.midX * z - canvas.contentOffset.x, y: rect.midY * z - canvas.contentOffset.y)
            layer.transform = CGAffineTransform(rotationAngle: current.rotation)
                .scaledBy(x: z * rect.width / item.frame.width, y: z * rect.height / item.frame.height)
            if (item.kind == .video || item.exerciseCode != nil) && item.id == selected && instrument == .move {
                if activeSurface == nil {
                    let host: UIViewController
                    if item.kind == .video { host = UIHostingController(rootView: BoardVideoPlayer(block: item)) }
                    else { host = UIHostingController(rootView: BlockContent(block: item)) }
                    host.view.backgroundColor = .clear
                    addChild(host)
                    view.addSubview(host.view)
                    host.didMove(toParent: self)
                    activeSurface = (item.id, host)
                }
                if let surface = activeSurface?.host.view {
                    if item.exerciseCode != nil { layer.isHidden = true }
                    surface.bounds = CGRect(origin: .zero, size: CGSize(width: max(1, item.frame.width - 24), height: max(1, item.frame.height - 24)))
                    surface.center = layer.center
                    surface.transform = layer.transform
                }
            }
        }
    }

    private func unload(_ id: String) {
        pdfPages.unload(id)
        if activeSurface?.id == id { stopSurface() }
        if let host = hosts.removeValue(forKey: id) {
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
        }
    }
    private func refresh(_ id: String?) {
        guard let id, hosts[id] != nil, let item = displayedBlocks.first(where: { $0.id == id }),
              item.pdfSizes == nil else { return }
        mount(item)
    }

    // Question faces are resolved from the scoped ledger. The editable
    // document only contains the geometry and the user's own ink / notes.
    func filterQuestions(_ matching: Set<String>?) {
        questionMatches = matching
        for id in Array(hosts.keys) where questionCards[id] != nil { refresh(id) }
    }

    func displayQuestions(_ cards: [TutorMistake], matching: Set<String>?) {
        guard ready else { return }
        questionMatches = matching
        questionCards = Dictionary(uniqueKeysWithValues: cards.map { ($0.faceID, $0) })
        let removed = blocks.filter { $0.id.hasPrefix("q-") && questionCards[$0.id] == nil }
        let existing = Set(blocks.map(\.id))
        let additions = cards.filter { !existing.contains($0.faceID) }
        if !removed.isEmpty || !additions.isEmpty {
            var layout = blocks.filter { !$0.id.hasPrefix("q-") || questionCards[$0.id] != nil }
            for item in removed {
                unload(item.id)
                if selected == item.id { selected = nil }
            }
            if !removed.isEmpty {
                // Do not let undo recreate a layout whose record was deleted.
                history.removeAllActions()
                updateHistory()
            }
            if !additions.isEmpty {
                QuestionLayout.place(additions, into: &layout, drawing: drawing)
            }
            blockIndex = nil
            blocks = layout
            changed()
        }
        for id in Array(hosts.keys) where questionCards[id] != nil { refresh(id) }
        positionObjects()
    }

    private func mount(_ item: BoardBlock) {
        let id = item.id
        if let activeSurface, activeSurface.id == id,
           let exercise = activeSurface.host as? UIHostingController<BlockContent> {
            exercise.rootView = BlockContent(block: item)
        }
        let layer = BlockLayer(item: item, selected: selected == id, voice: voice,
                               question: questionCards[id], scope: practiceScope, dimmed: questionMatches?.contains(id) == false)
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
    func hit(_ p: CGPoint, reading: Bool = false) -> BoardBlock? {
        let contact = CGRect(origin: p, size: .zero).insetBy(dx: -0.001, dy: -0.001)
        for (_, candidate) in candidates(in: contact).reversed() {
            var item = candidate
            if item.pdfSizes != nil {
                let layout = pdfPages.strip(for: item)
                let local = p.applying(item.worldToPDF)
                guard let page = reading ? layout.readingPage(at: local) : layout.hit(local) else { continue }
                item.page = page
                return item
            }
            let delta = CGPoint(x: p.x - item.frame.midX, y: p.y - item.frame.midY)
                .applying(CGAffineTransform(rotationAngle: -item.rotation))
            if abs(delta.x) <= item.frame.width / 2 && abs(delta.y) <= item.frame.height / 2 { return item }
        }
        return nil
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        g === trace || other === trace || g === pinch || other === pinch
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if (gestureRecognizer === pinch || gestureRecognizer === turn) && trace.pencilInContact { return false }
        if gestureRecognizer === turn { return !zoomingBoard && (transformSource != nil || target(for: turn) != nil) }
        if gestureRecognizer === drag {
            guard transformSource == nil, let item = hit(point(drag)), !item.continuousPDF,
                  item.recording?.locked != true, questionCards[item.id]?.locked != true else { return false }
            return instrument == .move || (item.kind == .recording && !fingerDrawing)
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === trace {
            // Ignore palm and navigation touches *before* the recognizer starts.
            // A rejected finger must not fail the next Pencil contact.
            guard touch.type == .pencil || (touch.type == .direct && trace.includeFinger && !trace.pencilInContact),
                  instrument != .move, instrument != .text, activeSurface == nil else { return false }
            restoreIfNeeded()
            guard ready else { return false }
            alignInkSurface()
            trace.zoom = canvas.zoomScale
            return true
        }
        if gestureRecognizer === drag && instrument != .move { return touch.type == .direct }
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
        let position = point(gesture)
        let touched = hit(position)
        if let item = touched, questionCards[item.id] != nil {
            selected = item.id
            if gesture === double { openSelected = true }
            return
        }
        if let item = touched, item.kind == .recording {
            let delta = CGPoint(x: position.x-item.frame.midX, y: position.y-item.frame.midY)
                .applying(CGAffineTransform(rotationAngle: -item.rotation))
            let x = delta.x / item.frame.width + 0.5, y = delta.y / item.frame.height + 0.5
            if voice.isCapturing(item.id) {
                if y > 0.61 {
                    if x > 0.82 { voice.finish() }
                    else if x > 0.64 { voice.togglePause() }
                    else if x > 0.46 { voice.mark() }
                }
                return
            }
            guard let note = item.recording, voice.selectForReview(item) else { return }
            if instrument == .move { selected = item.id }
            if y < 0.3 || (y > 0.65 && x > 0.78) { voice.expanded = true }
            else if y > 0.65 {
                if x < 0.42 { voice.seek(voice.elapsed-15) }
                else if x > 0.58 { voice.seek(voice.elapsed+15) }
                else { voice.togglePlay() }
            } else { voice.seek(note.duration * Double(max(0,min(1,(x-0.04)/0.92))), start: true) }
            return
        }
        if instrument == .text { textPoint = position; return }
        if gesture === pick, voice.tapInk(position) { return }
        if let touched, touched.pdfSizes != nil, let index = blocks.firstIndex(where: { $0.id == touched.id }),
           blocks[index].page != touched.page {
            blocks[index].page = touched.page
            changed()
        }
        selected = touched?.id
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
            if moving?.recording?.locked == true { moving = nil }
            selected = moving?.id
        case .changed:
            guard let original = displayedBlocks.first(where: { $0.id == moving?.id }) else { return }
            let delta = gesture.translation(in: view)
            moving?.frame = original.frame.offsetBy(dx: delta.x / canvas.zoomScale, dy: delta.y / canvas.zoomScale)
            meter.tick(lowPower: lowPower, action: .pan)
            positionObjects()
        case .ended:
            if let moved = moving { moving = nil; commitTransform(moved) }
        default: moving = nil; positionObjects()
        }
    }

    private func commitTransform(_ result: BoardBlock) {
        if let card = questionCards[result.id], let before = blocks.first(where: { $0.id == result.id }) {
            guard card.locked != true, result.valid, result.frame.width >= 240, result.frame.height >= 160 else {
                positionObjects()
                return
            }
            let ink = QuestionLayout.movingInk(drawing, from: before, to: result)
            change(result.id, to: result, drawing: ink)
        } else if result.id == recordingDraft?.id {
            recordingDraft = result
            voice.savePlacement(result)
            refresh(result.id)
            positionObjects()
        } else if result.kind == .recording {
            // Transcription may have finished during the gesture.
            guard var saved = blocks.first(where: { $0.id == result.id }) else { return }
            saved.frame = result.frame
            saved.rotation = result.rotation
            change(saved.id, to: saved)
        } else {
            apply(result, centerNew: false)
        }
    }

    func apply(_ incoming: BoardBlock, centerNew: Bool = true) {
        if let focus, incoming.id != focus.id,
           focus.original.blocks.contains(where: { $0.id == incoming.id }) { return }
        var block = incoming
        let existing = blocks.first { $0.id == block.id }
        if block.kind == .pdf {
            if block.pdfSizes == nil {
                do { block.pdfSizes = try Documents.pageSizes(Documents.document(block.data)) }
                catch { issue = error.localizedDescription; return }
            }
            if let existing, block.mode == existing.mode, block.page == existing.page,
               block.mode == "flip", existing.frame.width != block.frame.width {
                let center = CGPoint(x: block.frame.midX, y: block.frame.midY)
                let gap: CGFloat = (block.pdfSizes?.count ?? 0) > block.page - block.page % 2 + 1 ? 2 : 0
                let ratio = (block.frame.width - gap) / (existing.frame.width - gap)
                block.pdfSizes = block.pdfSizes?.map { CGSize(width: $0.width * ratio, height: $0.height * ratio) }
                block.updatePDFFrame()
                block.center(at: center)
            } else { block.updatePDFFrame() }
        }
        if centerNew && existing == nil { block.center(at: boardCenter) }
        guard block.valid else { issue = "内容超过画板支持的范围"; return }
        if block.continuousPDF, let current = existing, current.mode == block.mode,
           current.frame == block.frame, current.page != block.page,
           let index = blocks.firstIndex(where: { $0.id == block.id }) {
            // Navigation doesn't move any ink or consume undo history in a continuous layout.
            blocks[index].page = block.page
            changed()
        } else if let current = existing, current.continuousPDF, current.mode != block.mode,
                  let index = blocks.firstIndex(where: { $0.id == block.id }),
                  let reflowed = Documents.reflowPDF(from: current, to: block, drawing: drawing,
                                                     above: Array(blocks.dropFirst(index + 1))) {
            change(block.id, to: block, drawing: reflowed)
        } else if block.supportsMarkup, let current = existing {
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
        } else if block.pdfSizes != nil, block.pageInk != nil {
            var drawing = self.drawing
            do { try Documents.restorePageInk(&block, drawing: &drawing) }
            catch { issue = error.localizedDescription; return }
            change(block.id, to: block, drawing: drawing)
        } else {
            change(block.id, to: block)
        }
        instrument = .move
        selected = block.id
        if block.pdfSizes != nil {
            tools.selectedPDF = block.id
            if let existing, existing.page != block.page || existing.mode != block.mode {
                go(to: block.focusCenter, animated: false)
            }
        }
    }

    func beginReading(_ input: BoardBlock) throws -> BoardBlock {
        var current = input
        var drawing = self.drawing
        if try Documents.collectPageInk(&current, drawing: &drawing), current.kind != .pdf {
            change(current.id, to: current, drawing: drawing)
        }
        return current
    }

    func endReading(_ input: BoardBlock) {
        guard input.supportsMarkup else { apply(input, centerNew: false); return }
        var current = input
        var drawing = self.drawing
        do {
            if current.kind == .pdf, var before = blocks.first(where: { $0.id == input.id }) {
                // The reader owns a snapshot. Commit only once so Undo restores live ink.
                try Documents.collectPageInk(&before, drawing: &drawing)
                if current.mode != before.mode { current.rotation = 0 }
                current.updatePDFFrame()
                if current == before {
                    if let index = blocks.firstIndex(where: { $0.id == current.id }) {
                        blocks[index].page = current.page
                    }
                    go(to: current.focusCenter, animated: false)
                    return
                }
            }
            try Documents.restorePageInk(&current, drawing: &drawing)
            change(current.id, to: current, drawing: drawing)
            if current.pdfSizes != nil {
                setZoom(FilePanelLayout.scale(item: current, viewport: canvas.bounds.size))
                go(to: current.focusCenter, animated: false)
            }
        } catch { issue = error.localizedDescription }
    }

    func change(_ id: String, to block: BoardBlock?, drawing: PKDrawing? = nil) {
        guard ready else { return }
        if let block, !block.valid { issue = "无法保存超出限制的对象"; return }
        let old = blocks.first { $0.id == id }
        guard old != block || drawing != nil else { return }
        if onSavedBlocks != nil {
            if let block, QuestionIntake.changed(from: old, to: block) { editedBlocks.insert(id) }
            else if block == nil { editedBlocks.remove(id) }
        }
        blockIndex = nil
        if old?.pdfSizes != nil || block?.pdfSizes != nil {
            pdfPages.invalidateLayout(id)
            if old?.data != block?.data || block?.pdfSizes == nil { unload(id) }
        }
        let before = drawing == nil ? nil : self.drawing
        if let drawing { install(drawing) }
        history.registerUndo(withTarget: self) { target in target.change(id, to: old, drawing: before) }
        if let i = blocks.firstIndex(where: { $0.id == id }) {
            if let block { blocks[i] = block }
            else { blocks.remove(at: i); unload(id); selected = nil }
        } else if let block { blocks.append(block) }
        if block == nil && focus?.id == id { exitFocus() }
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
            // A remote assistant may receive this snapshot. Never include a recording thumbnail or title.
            let privateViews = displayedBlocks.filter { $0.kind == .recording }.compactMap { hosts[$0.id]?.viewIfLoaded }.filter { !$0.isHidden }
            for view in privateViews { view.isHidden = true }
            objects.drawHierarchy(in: bounds, afterScreenUpdates: true)
            for view in privateViews { view.isHidden = false }
            if let surface = activeSurface, surface.host is UIHostingController<BlockContent>,
               let content = surface.host.view {
                let context = UIGraphicsGetCurrentContext()!
                context.saveGState()
                context.translateBy(x: content.center.x, y: content.center.y)
                context.concatenate(content.transform)
                content.drawHierarchy(in: content.bounds.offsetBy(dx: -content.bounds.midX, dy: -content.bounds.midY),
                                      afterScreenUpdates: true)
                context.restoreGState()
            }
            let imageInk = displayDrawing(drawing, remember: false)
            UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                imageInk.image(from: visible, scale: format.scale * canvas.zoomScale).draw(in: bounds)
            }
        }
    }

    private func changed(incremental: Bool = false, viewportOnly: Bool = false) {
        guard ready else { return }
        if !viewportOnly { contentRevision &+= 1; voice.invalidateInk() }
        if !incremental || isFocused {
            nativePrefix = nil
            baseline = nil
            additions.removeAll(keepingCapacity: true)
        }
        retryAttempt = 0
        if status == .saved { status = .pending }
        revision &+= 1
        let now = ContinuousClock.now
        saveDeadline = min(now + .milliseconds(450), (firstDirty ?? now) + .seconds(2))
        // One sleeper per burst, including a long pan. Keep the original
        // upper bound on unsaved work even with 120 viewport updates per second.
        guard firstDirty == nil else { return }
        firstDirty = now
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            while let deadline = self?.saveDeadline {
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                guard !Task.isCancelled else { return }
                guard self?.saveDeadline == deadline else { continue }
                self?.firstDirty = nil
                self?.writeSnapshot()
                return
            }
        }
    }

    private func saved() {
        status = .saved
        if savedContentRevision != contentRevision { savedContentRevision = contentRevision }
        if !editedBlocks.isEmpty {
            let changed = allBlocks.filter { editedBlocks.contains($0.id) }
            editedBlocks.removeAll()
            if !changed.isEmpty { onSavedBlocks?(changed) }
        }
    }

    private func retry(_ error: Error) {
        DeviceEvents.record(.saveFailed)
        status = .failed
        guard retryAttempt < 4, (error as? CocoaError)?.code != .fileWriteOutOfSpace,
              (error as? CocoaError)?.code != .fileWriteNoPermission else { return }
        let delay = 1 << retryAttempt
        retryAttempt += 1
        pendingSave = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            self?.writeSnapshot()
        }
    }

    private func writeSnapshot() {
        let current = revision
        let destination = store
        if lastCheckpoint.duration(to: .now) >= .seconds(300) { baseline = nil }
        let base = baseline
        let prefix = nativePrefix
        let native = prefix == nil || base == nil ? nil : nativeDrawing
        let prepare = BoardSignposts.begin("Prepare autosave")
        let snapshot = base == nil ? scene : nil
        BoardSignposts.end("Prepare autosave", prepare)
        let suffix = additions, zoom = canvas.zoomScale, center = boardCenter
        writes.async { [weak self] in
            var append = suffix
            let interval = BoardSignposts.begin("Autosave")
            defer { BoardSignposts.end("Autosave", interval) }
            if let prefix, let native {
                guard let extra = BoardStore.verifiedAppend(native, after: prefix) else {
                    // The prefix changed (lasso, undo, delayed correction or
                    // replacement). A newer queued write must not use an old base.
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.revision == current else { return }
                        self.baseline = nil
                        self.nativePrefix = nil
                        self.writeSnapshot()
                    }
                    return
                }
                append = extra
            }
            let result = Result<UUID?, Error> {
                if let base {
                    try destination.saveSuffix(append, zoom: zoom, center: center, base: base)
                    return nil
                }
                guard let snapshot else { throw CocoaError(.fileWriteUnknown) }
                let id = try destination.save(snapshot)
                try? destination.archiveAutosave()
                return id
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.revision == current else { return }
                switch result {
                case let .success(id):
                    if let id {
                        self.baseline = id
                        self.nativePrefix = nil
                        self.additions.removeAll(keepingCapacity: true)
                        self.lastCheckpoint = .now
                    }
                    self.saved()
                case let .failure(error): self.retry(error)
                }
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
        do {
            baseline = try writes.sync { try store.save(snapshot) }
            additions.removeAll(keepingCapacity: true)
            lastCheckpoint = .now
            nativePrefix = nil
            saved()
            let destination = store
            writes.async { try? destination.archiveAutosave() }
        } catch { retry(error) }
    }
}

extension PKStroke {
    // PencilKit preserves the creation date when a stroke is moved or archived.
    var groupKey: String { String(path.creationDate.timeIntervalSinceReferenceDate.bitPattern, radix: 16) }
}
