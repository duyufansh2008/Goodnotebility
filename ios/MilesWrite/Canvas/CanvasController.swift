import Combine
import PencilKit
import SwiftUI
import PDFKit

// PencilKit can request first responder after a tap has already installed
// its sibling text editor. Give the current editor exclusive keyboard focus.
@MainActor private final class DeskInkCanvas: PKCanvasView {
    weak var textEditor: UITextView?
    #if DEBUG && targetEnvironment(simulator)
    var inkDiagnostic: (@MainActor () -> String)?
    override var accessibilityLabel: String? {
        get { inkDiagnostic?() ?? super.accessibilityLabel }
        set { super.accessibilityLabel = newValue }
    }
    #endif
    override var canBecomeFirstResponder: Bool {
        textEditor == nil && super.canBecomeFirstResponder
    }
}

@MainActor
final class CanvasController: UIViewController, ObservableObject, PKCanvasViewDelegate, UIGestureRecognizerDelegate {
    enum Status: String {
        case saved = "已保存到本机", pending = "待保存", failed = "保存失败，点按重试"
        case openingChanged = "笔记正在更新，请重新读取"
        case unreadable = "无法读取画板，原文件已保留"
    }

    let autosave = CanvasAutosave()

    private static func makeHistory() -> UndoManager {
        let manager = UndoManager()
        manager.levelsOfUndo = 100
        return manager
    }
    // Retain one return path across a read-only page visit. Any intervening
    // board edit invalidates it before a native full-drawing undo can run.
    private var parkedHistory: (document: String, page: Int, manager: UndoManager)?
    func invalidateReturnHistory() { parkedHistory = nil }
    let reader = CanvasReaderSession()

    private(set) var history = CanvasController.makeHistory()
    override var undoManager: UndoManager? { history }
    private let nativeCanvas = DeskInkCanvas()
    var canvas: PKCanvasView { nativeCanvas }
    let trace = PencilTrace()
    let cursor = PencilCursor()
    let meter = FrameMonitor()
    let viewportChanges = PassthroughSubject<Void, Never>()
    let background = PaperView()
    @Published private(set) var pages: NotePages? {
        didSet {
            pageLayoutState.replace(oldValue, with: pages)
            background.pages = pages
        }
    }
    @Published private(set) var currentPage = 0
    @Published var showPageTools = false
    var pageViewport = CGSize.zero
    let pageLayoutState = CanvasPageGeometry()
    let objects = UIView()
    // A fixed translation for the lifetime of this canvas keeps PencilKit's
    // coordinate space positive, including the left edge at minimum zoom.
    // Drawing, selection, files, and annotations use world coordinates.
    private(set) var inkOrigin = CGPoint(x: 49_152, y: 49_152)
    var worldOffset: CGPoint {
        CGPoint(x: canvas.contentOffset.x - inkOrigin.x * canvas.zoomScale,
                y: canvas.contentOffset.y - inkOrigin.y * canvas.zoomScale)
    }
    let pencilInput = CanvasPencilInput()

    let inkControls = CanvasInkControlState()

    let inkSurface = UIView()  // Non-interactive assistant cue only.
    @Published private(set) var openingReadOnly = false
    private var openingTask: Task<Void, Never>?
    private var openingEpoch = UUID()
    private let openingOwnerGeneration: @MainActor () -> UInt64?
    // The same notebook can be reopened with a replacement editor after a sync.
    var editorOwnerGeneration: UInt64? { ready && !openingReadOnly ? openingOwnerGeneration() : nil }
    private weak var openingSurface: OpeningPaperView?
    private var observingHistory = false
    private var restoring = false
    let rendering = CanvasRenderState()

    var blockIndex: CanvasSpatialIndex?
    var strokeIndex: CanvasInkSpatialIndex? {
        didSet { if strokeIndex == nil { voice.invalidateInk() } }
    }
    let voice = RecordingSession()
    private var recordingLockUpdates: AnyCancellable?
    let store: BoardStore
    @Published private(set) var ready = false
    var practiceScope: String?

    var onSavedBlocks: (([BoardBlock]) -> Void)?
    var editedBlocks = Set<String>()
    var recognizesQuestionsSince = Date()
    var requiresReadRetry: Bool { status == .openingChanged || status == .unreadable }
    var canLeaveAfterLoad: Bool { ready || (!openingReadOnly && requiresReadRetry) }
    // Navigating away is harmless when no edit was admitted. Importing a file
    // into a transiently unavailable board is not.
    var canHandleQueuedOpen: Bool { ready || (!openingReadOnly && status == .unreadable) }
    // Before the controller is mounted, no edit can be pending. During the
    // first layout we still require a successful (or explicitly failed) restore.
    var canLeaveWithoutLoading: Bool { !isViewLoaded && !restoring }

    private(set) var committingNotebookEdit = false {
        didSet { if oldValue != committingNotebookEdit { refreshHistoryLayoutEdge() } }
    }
    private(set) var lastNotebookEdit: NotebookEditReceipt?

    @Published private(set) var savedContentRevision = 0

    private var previous = Instrument.eraser
    var fingerDrawing = false
    // The live recording uses the same world coordinates and gestures as a
    // saved object. Its unfinished audio belongs to the crash recovery draft.
    private(set) var recordingDraft: BoardBlock?
    var displayedBlocks: [BoardBlock] {
        guard let recordingDraft else { return blocks }
        return blocks + [recordingDraft]
    }

    func showRecordingDraft(_ item: BoardBlock?) {
        if let previous = recordingDraft { unload(previous.id) }
        recordingDraft = item
        setFingerDrawing(fingerDrawing)
        positionObjects()
    }

    let objectGesture = CanvasObjectGesture()
    // A drag resolves the first committed ID both for the preview and for the
    // viewport's moving exception. Keep a slot only, never a stale block or array.
    var movingSlot: (id: String, index: Int?)?
    let pinch = UIPinchGestureRecognizer()
    let turn = UIRotationGestureRecognizer()
    var zoomingBoard = false {
        didSet { if oldValue != zoomingBoard { refreshHistoryLayoutEdge() } }
    }
    var applyingViewport = false
    let viewport = CanvasViewportState()

    let drag = UIPanGestureRecognizer()
    weak var paletteStroke: UITouch?
    let pick = UITapGestureRecognizer()
    let typeTap = UITapGestureRecognizer()
    let double = UITapGestureRecognizer()
    private let rulerTap = UITapGestureRecognizer()
    let inkAssist = InkAssist()
    private(set) var darkPaper = false

    var drawing: PKDrawing { nativeDrawing }
    var hasUnreportedInk: Bool { observedDrawing != canvas.drawing }
    var mayReload: Bool {
        ready && !committingNotebookEdit && !typingOnCanvas && !voice.locked && !isFocused && status == .saved && !inkBusy && !hasUnreportedInk && !canvas.isDragging &&
        !canvas.isDecelerating && !zoomingBoard && !canvas.isZooming && !canvas.isTracking &&
        canvas.drawingGestureRecognizer.state == .possible && selected == nil && inkSelection == nil &&
        !palette && moving == nil && transformSource == nil && pencilMenu == nil
    }
    @Published var pencilMenu: CGPoint?
    var tapChoice: PencilChoice = .system
    var squeezeChoice: PencilChoice = .system
    @Published private(set) var status = Status.saved
    @Published private(set) var zoomPercent = 100
    var canUndo: Bool { inkControls.canUndo }
    var canRedo: Bool { inkControls.canRedo }
    // Includes in-place replacements and document page changes. Unlike the
    // autosave revision this stays stable through unrelated ink and tool edits.
    private(set) var blockRevision: UInt64 = 0
    @Published private(set) var blocks = [BoardBlock]() {
        didSet { movingSlot = nil; blockRevision &+= 1 }
    }
    @Published var selected: String? { didSet { refresh(oldValue); refresh(selected); positionObjects() } }
    @Published private(set) var typingOnCanvas = false
    private(set) var inlineText: CanvasTextSession?
    var editingGraphID: String? { didSet { positionObjects() } }
    @Published var palette = false
    @Published var openSelected = false
    @Published var expandedMemoID: String?
    var summonCenter: CGPoint?
    @Published var ask = false
    @Published private var selectedInk: PKDrawing?
    var inkSelection: PKDrawing? {
        get { selectedInk }
        set {
            if newValue == nil {
                lasso.clear()
                // An ordinary stroke has no lasso to dismiss. Real selection
                // changes still notify existing observers, without comparing
                // the contents of potentially large PencilKit drawings.
                guard selectedInk != nil else { return }
            }
            selectedInk = newValue
        }
    }
    let lasso = CanvasLassoSelection()
    @Published var textPoint: CGPoint?
    @Published var issue: String?
    @Published var paper = Paper.plain {
        didSet { background.paper = paper; refreshAppearance(); changed(.content(scope: .all)) }
    }
    @Published var tools = ToolSettings() { didSet { configureTool(); changed(.toolPreference) } }
    @Published var instrument = Instrument.pen {
        didSet {
            if oldValue != instrument {
                finishCanvasText()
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
    private(set) var inkGroups = [String: String]() {
        didSet { strokeIndex = nil } // Includes group undo and board/focus restoration.
    }
    var shapeAssist = true
    var lowPower = false {
        didSet { meter.lowPower = lowPower }
    }
    var askGesture = true {
        didSet { if oldValue && !askGesture { inkAssist.cancel() } }
    }
    var allowGestureScreenshot = false
    var activeBlock: BoardBlock? { blocks.first { $0.id == selected } }
    // Rendering, hit testing and tools share one editable subset. Only a complete
    // board may leave this controller for autosave, sync or export.
    struct Focus {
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
            var replacements = Dictionary(grouping: edits.strokes, by: InkIdentity.init)
            var result = [PKStroke]()
            for (i, stroke) in strokes.enumerated() {
                if !inkIndices.contains(i) { result.append(stroke) }
                else if let group = replacements.removeValue(forKey: InkIdentity(stroke)) {
                    result.append(contentsOf: group)
                }
            }
            result.append(contentsOf: edits.strokes.filter { replacements[InkIdentity($0)] != nil })
            return PKDrawing(strokes: result)
        }
    }
    @Published private(set) var focus: Focus?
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
              blocks: allBlocks, paper: paper, pages: pages, tools: tools, inkGroups: inkGroups)
    }

    func enterFocus(_ file: BoardBlock) {
        finishCanvasText()
        guard ready, !isFocused, !inkBusy, !zoomingBoard,
              canvas.drawingGestureRecognizer.state == .possible, moving == nil, transformSource == nil,
              let index = blocks.firstIndex(where: { $0.id == file.id }) else { return }
        parkedHistory = nil
        let original = scene
        let item = blocks[index]
        let indices = Documents.focusInk(item, in: original.drawing,
                                         above: Documents.blocksAbove(item.id, in: original.blocks)) { point in
            item.supportsMarkup || self.hit(point)?.id == item.id
        }
        focus = Focus(original: original, blockIndex: index, inkIndices: indices, boardHistory: history)
        history = Self.makeHistory()
        let strokes = original.drawing.strokes
        setContents([item], drawing: PKDrawing(strokes: indices.map { strokes[$0] }))
    }

    func exitFocus() { exitFocus(editAlreadyRecorded: false) }

    func exitFocus(editAlreadyRecorded: Bool) {
        guard let focus, !inkBusy else { return }
        finishCanvasText()
        captureNativeChanges()
        let merged = scene
        let edited = history.canUndo || parkedHistory?.manager.canUndo == true
        parkedHistory = nil
        var original = focus.original
        let index = focus.blockIndex
        if merged.blocks.indices.contains(index), merged.blocks[index].id == focus.id,
           original.blocks[index].supportsMarkup, original.blocks[index].mode == merged.blocks[index].mode,
           original.blocks[index].page != merged.blocks[index].page {
            var anchored = original.blocks[index]
            do {
                let above = Documents.blocksAbove(anchored.id, in: original.blocks)
                try Documents.collectPageInk(&anchored, drawing: &original.drawing, above: above)
                anchored.page = merged.blocks[index].page
                if anchored.kind == .pdf { anchored.updatePDFFrame() }
                try Documents.restorePageInk(&anchored, drawing: &original.drawing)
                original.blocks[index] = anchored
            } catch { issue = error.localizedDescription; return }
            if !anchored.continuousPDF { focus.boardHistory.removeAllActions() }
        }
        history = focus.boardHistory
        self.focus = nil
        confirmFocusExit = false
        setContents(merged.blocks, drawing: merged.drawing)
        if edited {
            history.registerUndo(withTarget: self) { [original] in $0.restoreContents(original) }
            updateHistory()
            if !editAlreadyRecorded { changed(.content(scope: .all)) }
        }
    }

    // Group the session's edits in the full board history. Its undo commands
    // must never install a partial drawing after the other files are visible.
    private func restoreContents(_ state: Board) {
        let previous = scene
        history.registerUndo(withTarget: self) { $0.restoreContents(previous) }
        if pages != state.pages { pages = state.pages }
        inkGroups = state.inkGroups
        setContents(state.blocks, drawing: state.drawing)
        changed(.content(scope: .all))
    }

    func setContents(_ items: [BoardBlock], drawing: PKDrawing) {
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

    let offerSavedWindow: ((Board, BoardStore.JournalFiles) -> Void)?
    init(store: BoardStore, offerSavedWindow: ((Board, BoardStore.JournalFiles) -> Void)? = nil,
         openingOwnerGeneration: @escaping @MainActor () -> UInt64? = { 0 }) {
        self.offerSavedWindow = offerSavedWindow
        self.store = store
        self.openingOwnerGeneration = openingOwnerGeneration
        super.init(nibName: nil, bundle: nil)
        voice.connect(self, store: store)
        recordingLockUpdates = voice.lockChanges.sink { [weak self] locked in
            self?.inkControls.updateRecordingLock(locked)
        }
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
        canvas.isUserInteractionEnabled = false
        canvas.accessibilityIdentifier = "writing-surface"
        canvas.isAccessibilityElement = true
        canvas.accessibilityLabel = String(localized: "书写画板", table: "Canvas")
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["MW_UI_INK_DIAGNOSTIC"] == "1" {
            // Preserve the normal stroke-count value. Read both states without
            // forcing a capture, updating history or touching the file.
            nativeCanvas.inkDiagnostic = { [weak self] in
                guard let self else { return "detached" }
                return "native=\(canvas.drawing.strokes.count) observed=\(observedDrawing.strokes.count) " +
                    "ready=\(ready) busy=\(inkBusy) tracking=\(trace.trackingInput) " +
                    "gesture=\(canvas.drawingGestureRecognizer.state.rawValue) undo=\(history.canUndo)"
            }
        }
        #endif
        canvas.overrideUserInterfaceStyle = .light
        canvas.backgroundColor = .clear
        background.onStyleChange = { [weak self] in self?.refreshAppearance() }
        canvas.showsHorizontalScrollIndicator = false
        canvas.showsVerticalScrollIndicator = false
        canvas.isOpaque = false
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.contentSize = CGSize(width: Board.size.width + inkOrigin.x, height: Board.size.height + inkOrigin.y)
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
        trace.boardCanvas = canvas
        trace.onContactChanged = { [weak self] active in
            guard let self else { return }
            self.cursor.inContact = active
            self.inkControls.updateBusy(self.inkBusy)
            if active {
                if self.palette { self.palette = false }
                self.beginInkContact()
            }
        }
        inkAssist.attach(to: inkSurface)
        trace.onUpdate = { [weak self] samples in
            guard let self, self.ready else { return }
            if samples.samples.isEmpty { self.inkAssist.cancel(); return }
            DeviceEvents.record(.writing)
            if self.meter.enabled { self.meter.tick(lowPower: self.lowPower) }
            if self.observesNativeKnot { self.inkAssist.observe(samples, in: self) }
        }
        trace.onEnd = { [weak self] samples, held in
            guard let self, self.ready else { return }
            defer { self.inkAssist.cancel() }
            if self.instrument == .lasso { self.selectInk(samples.samples); return }
            if self.observesNativeKnot { self.inkAssist.finish(samples, in: self) }
            guard held, self.shapeAssist, !self.canvas.isRulerActive, !self.ask,
                  self.instrument == .pen || self.instrument == .marker,
                  let shape = InkModel.fitShape(samples.samples, zoom: self.canvas.zoomScale) else { return }
            self.proposeShape(shape)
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
            case .palette:
                guard self.instrument != .move && self.instrument != .lasso else { return }
                self.palette.toggle()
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
        // Typing is a single tap, not a selection gesture waiting for a
        // competing double tap on PencilKit's internal scroll view.
        typeTap.addTarget(self, action: #selector(tap(_:)))
        typeTap.delegate = self
        view.addGestureRecognizer(typeTap)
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
        // A finger lifting from a pinch must not turn into a tap on the image.
        for tap in [pick, double, typeTap] { tap.require(toFail: pinch) }
        configureTool()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        synchronizeAppearance()
        alignInkSurface()
        // An inline editor can already be active when this appearance finishes.
        // Leave its native text session in charge instead of stealing its responder.
        if ready, inlineText == nil { canvas.becomeFirstResponder() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        synchronizeAppearance()
        if let screen = view.window?.screen { meter.screen = screen }
        alignInkSurface()
        restoreIfNeeded()
        if ready, pages != nil, !applyingViewport, !canvas.bounds.isEmpty, pageViewport != canvas.bounds.size {
            resizePages()
        }
    }

    func restoreIfNeeded() {
        guard !ready, !restoring, !requiresReadRetry, !canvas.bounds.isEmpty else { return }
        if !observingHistory {
            observingHistory = true
            for name in [Notification.Name.NSUndoManagerDidCloseUndoGroup,
                         .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
                NotificationCenter.default.addObserver(self, selector: #selector(historyEvent),
                                                        name: name, object: nil)
            }
        }
        restore()
    }

    func restore() {
        // Explicit retry is allowed after a failed read, but only for the current owner.
        guard !ready, !restoring, let owner = openingOwnerGeneration() else { return }
        restoring = true
        var budget = PagedOpening.CompleteReadBudget()
        do {
            let files = try store.journalFiles()
            let ticket = PagedOpening.ticket(store: store, files: files)
            // Large local archives and possible external audio benefit even without a preview ticket.
            // A new notebook (no base) still opens immediately.
            if ticket != nil || (store.bookID != nil && !store.practiceLayout && files.base != nil &&
                                 (!files.fitsInlineBudget || store.hasLocalAudioDirectoryHint)) {
                beginOpening(projection: ticket.map { ($0, files) }, owner: owner, budget: budget)
                return
            }
            let (loaded, revision) = try PagedOpening.complete(store, initial: files)
            try installOpenedBoard(loaded, files: revision)
            restoring = false
        } catch {
            if budget.retry(after: error) {
                // Do not synchronously decode a second large notebook on main.
                beginOpening(projection: nil, owner: owner, budget: budget)
            } else {
                restoring = false
                showOpeningFailure(error)
            }
        }
    }

    /// This is the sole writable admission path. Never pass a preview board
    /// here: the input has gone through BoardStore.load and journal replay.
    private func installOpenedBoard(_ complete: Board, files openedFiles: BoardStore.JournalFiles) throws {
        var board = complete
        guard try store.journalFiles() == openedFiles else { throw BoardStore.SaveConflict() }
        offerSavedWindow?(complete, openedFiles)
        autosave.bind(openedFiles)

        for index in board.blocks.indices where board.blocks[index].pdfSizes != nil {
            // Web archives and interrupted reader sessions can contain page-local ink.
            // Leave damaged annotations intact instead of refusing the rest of the board.
            if (try? Documents.restorePageInk(&board.blocks[index], drawing: &board.drawing)) == true {
                // Checkpoint the restored layer before any new strokes can be journaled above it.
                board.baseline = nil
            }
        }
        // The saved viewport is only one part of a board. A new stroke or
        // document placed well above or left of it must remain reachable
        // when the board reopens. Keep the origin fixed during editing.
        var extent = board.drawing.bounds
        for block in board.blocks { extent = extent.union(block.canvasBounds) }
        let topLeft = CGPoint(x: board.center.x - canvas.bounds.width / (2 * board.zoom),
                              y: board.center.y - canvas.bounds.height / (2 * board.zoom))
        func margin(_ first: CGFloat, _ visibleEdge: CGFloat) -> CGFloat {
            let edge = first.isFinite ? min(first, visibleEdge) : visibleEdge
            return edge <= -49_152 ? 49_152 + ceil(-edge / 24) * 24 : 49_152
        }
        pageLayoutState.clearAnchor()
        inkOrigin = CGPoint(x: margin(extent.minX, topLeft.x), y: margin(extent.minY, topLeft.y))
        pages = board.pages
        if pages != nil { inkOrigin = .zero }
        trace.worldOrigin = inkOrigin
        canvas.contentSize = CGSize(width: inkOrigin.x + Board.size.width, height: inkOrigin.y + Board.size.height)
        paper = board.paper
        tools = board.tools
        instrument = Instrument(web: tools.lastTool ?? "pencil") ?? .pen
        inkGroups = board.inkGroups
        blockIndex = nil
        blocks = board.blocks
        install(board.drawing)
        canvas.accessibilityValue = String(board.drawing.strokes.count)
        if let pages {
            pageViewport = canvas.bounds.size
            canvas.showsVerticalScrollIndicator = true
            showPageTools = board.blocks.isEmpty && board.drawing.strokes.isEmpty
            let fit = NotePages.fit(pageViewport)
            if board.center == .zero {
                board.zoom = fit
                board.center = CGPoint(x: NotePages.size.width / 2,
                                       y: (pageViewport.height / 2 - topSpace) / fit)
            } else { board.zoom = max(fit, board.zoom) }
            canvas.minimumZoomScale = fit
            canvas.contentSize = CGSize(width: NotePages.size.width, height: pages.frame(pages.count - 1).maxY)
        }
        canvas.zoomScale = board.zoom
        trace.zoom = canvas.zoomScale
        updateMargins()
        canvas.contentOffset = CGPoint(x: (board.center.x + inkOrigin.x) * board.zoom - canvas.bounds.width / 2,
                                       y: (board.center.y + inkOrigin.y) * board.zoom - canvas.bounds.height / 2)
        if board.blocks.isEmpty, board.drawing.strokes.isEmpty,
           board.center == Board().center, board.zoom == 1 {
            let gap: CGFloat = 24
            canvas.contentOffset = CGPoint(x: (canvas.contentOffset.x/gap).rounded()*gap,
                                           y: (canvas.contentOffset.y/gap).rounded()*gap)
        }
        constrainPages()
        canvas.isUserInteractionEnabled = true
        zoomPercent = Int((board.zoom * 100).rounded())
        if let id = board.baseline {
            autosave.installBase(id, native: canvas.drawing, pages: Self.continuousPages(in: blocks))
        }
        alignInkSurface()
        resetViewportMeasurement()

        ready = true
        status = .saved
        voice.recover()
        canvas.delegate = self
        history.removeAllActions()
        tutorUndo.clear()
        positionObjects()
    }

    private func beginOpening(projection: (PagedOpening.Ticket, BoardStore.JournalFiles)?,
                              owner: UInt64, budget initial: PagedOpening.CompleteReadBudget) {
        let epoch = UUID(), source = store
        openingEpoch = epoch
        openingReadOnly = true
        canvas.isUserInteractionEnabled = false
        let surface = OpeningPaperView(frame: view.bounds)
        surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(surface)
        openingSurface = surface
        openingTask = Task { [weak self] in
            guard !Task.isCancelled, self?.openingEpoch == epoch else { return }
            guard self?.openingOwnerGeneration() == owner else { self?.finishOpening(); return }
            if let (ticket, files) = projection {
                let preview = try? await PagedOpening.Loader.shared.project(source, ticket: ticket, files: files)
                guard !Task.isCancelled, self?.openingEpoch == epoch else { return }
                guard self?.openingOwnerGeneration() == owner else { self?.finishOpening(); return }
                if let preview, let surface = self?.openingSurface, (try? source.journalFiles()) == files {
                    surface.show(preview)
                }
            }
            // A preview belongs to one revision. Hide it before retrying
            // a replacement or if the loader captured a different revision.
            var budget = initial
            while !Task.isCancelled, self?.openingEpoch == epoch {
                guard self?.openingOwnerGeneration() == owner else { self?.finishOpening(); return }
                do {
                    if let files = projection?.1, (try? source.journalFiles()) != files {
                        self?.openingSurface?.clearPreview()
                    }
                    let (loaded, revision) = try await PagedOpening.Loader.shared.complete(source)
                    guard let self, !Task.isCancelled, self.openingEpoch == epoch else { return }
                    guard self.openingOwnerGeneration() == owner else { self.finishOpening(); return }
                    try self.installOpenedBoard(loaded, files: revision)
                    self.finishOpening()
                    if self.inlineText == nil, self.viewIfLoaded?.window != nil { self.canvas.becomeFirstResponder() }
                    return
                } catch {
                    guard let self, !Task.isCancelled, self.openingEpoch == epoch else { return }
                    guard self.openingOwnerGeneration() == owner else { self.finishOpening(); return }
                    if budget.retry(after: error) {
                        self.openingSurface?.clearPreview()
                        continue
                    }
                    self.finishOpening()
                    self.showOpeningFailure(error)
                    return
                }
            }
        }
    }

    private func showOpeningFailure(_ error: Error) {
        guard !(error is CancellationError) else { return }
        canvas.isUserInteractionEnabled = false
        status = error is BoardStore.SaveConflict ? .openingChanged : .unreadable
    }

    private func finishOpening() {
        openingSurface?.removeFromSuperview()
        openingSurface = nil
        openingReadOnly = false
        restoring = false
        openingTask = nil
    }

    func cancelOpeningWindow() {
        guard openingReadOnly else { return }
        openingEpoch = UUID()
        openingTask?.cancel()
        finishOpening()
    }

    // Programmatic ink edits and paper changes couple the before-value
    // to one undo entry. Keep commitInk and setSheets private to this owner.
    func transformSelection(by transform: CGAffineTransform?) {
        _ = applySelectionTransform(transform)
    }

    private func applySelectionTransform(_ transform: CGAffineTransform?) -> (indices: IndexSet, strokes: [PKStroke])? {
        guard let selected = inkSelection else { return nil }
        let previous = drawing
        var strokes = previous.strokes
        guard let indices = matchingIndices(selected, in: strokes) else { inkSelection = nil; return nil }
        if let transform {
            for index in indices {
                var copy = strokes[index]
                copy.transform = copy.transform.concatenating(transform)
                // A selected stroke can keep its old pixels even after its
                // bounds change and the native selection is dismissed. Give
                // only the replacement a new PencilKit identity. Copying the
                // stroke keeps its mask, grain, wet-ink group and path intact.
                if #available(iOS 27.0, *), instrument == .lasso { copy.id = UUID() }
                let bounds = copy.renderBounds
                guard !bounds.isNull, !bounds.isInfinite, bounds.midX.isFinite, bounds.midY.isFinite else { return nil }
                if let pages {
                    // A transform must keep every selected stroke. Clipping or dropping one here
                    // would both lose ink and make the existing selection slots point at other ink.
                    guard let start = copy.path.first?.location.applying(copy.transform),
                          pages.frame(pages.index(start.y)).contains(bounds) else {
                        issue = "所选笔迹不能移出纸张"
                        return nil
                    }
                }
                strokes[index] = copy
            }
        } else {
            strokes = strokes.enumerated().compactMap { indices.contains($0.offset) ? nil : $0.element }
        }
        commitInk(PKDrawing(strokes: strokes), slotEdit: transform == nil ? .remove(indices) : .replace(indices),
                  previousDrawing: previous, resizingLasso: transform != nil)
        return transform.map { _ in (indices, indices.map { strokes[$0] }) }
    }

    func appendInk(_ stroke: PKStroke) {
        voice.wrote(stroke)
        var next = drawing
        next.strokes.append(stroke)
        if pages == nil { commitInk(next, slotEdit: .append(1)) }
        else { replaceInk(next) } // Page clipping can change more than the appended stroke.
    }

    func replaceInk(_ next: PKDrawing) {
        guard let pages else { commitInk(next); return }
        let cleaned = next.strokes.compactMap { stroke -> PKStroke? in
            let sheet = pages.frame(pages.index(stroke.renderBounds.midY))
            return sheet.contains(stroke.renderBounds) ? stroke : pages.bounded(stroke)
        }
        commitInk(PKDrawing(strokes: cleaned))
    }

    private func commitInk(_ next: PKDrawing, restoringSheets: NotePages? = nil,
                           slotEdit: InkSlotEdit? = nil, previousDrawing: PKDrawing? = nil,
                           resizingLasso: Bool = false) {
        // A synchronous edit may already own its exact canonical before-value.
        // Undo/redo omit it and capture whatever is live when replay begins.
        let previous = previousDrawing ?? drawing
        let previousSheets = pages
        if let restoringSheets, pages != restoringSheets {
            pages = restoringSheets
            constrainPages()
        }
        // The native lasso owns a separate presentation of the selected ink.
        // End it before replacing the drawing, including undoing a resize.
        if #available(iOS 27.0, *), resizingLasso, instrument == .lasso, !canvas.selection.isEmpty {
            canvas.selection = []
        }
        install(next, slotEdit: slotEdit)
        promoteReserveIfNeeded()
        inkSelection = nil
        history.registerUndo(withTarget: self) { target in
            target.commitInk(previous, restoringSheets: previousSheets, resizingLasso: resizingLasso)
        }
        changed(.ink(appendable: false))
        updateHistory()
    }

    struct ShapeProposal {
        let shape: InkModel.Shape
        let sequence: Int
        let original: PKDrawing
    }

    let tutorGhost = TutorGhost()
    let tutorUndo = TutorUndo()
    let tutorWriting = TutorWritingSession()

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        DeviceEvents.record(.memoryWarning)
        strokeIndex = nil
        blockIndex = nil
    }

    func change(_ id: String, to incoming: BoardBlock?, drawing: PKDrawing? = nil, navigation: Bool = false, inlineCheckpoint: Bool = false) {
        if incoming == nil, drawing == nil, !navigation, !inlineCheckpoint, focus?.id == id {
            // Merge while the edited object still exists. Ordinary Remove can
            // then restore its latest contents and its slot on the full board.
            guard ready, !inkBusy else { return }
            exitFocus(editAlreadyRecorded: true)
            guard !isFocused else { return }
            // The focus edit and Remove share one menu/keyboard event. Split
            // its top-level group, leaving a group open for both Remove and
            // the pending automatic close at the end of this event.
            if history.groupsByEvent, history.groupingLevel == 1 {
                history.endUndoGrouping()
                history.beginUndoGrouping()
            }
        }
        change(id, to: incoming, drawing: drawing, navigation: navigation, inlineCheckpoint: inlineCheckpoint, fitOnPage: true)
    }

    func change(_ id: String, to incoming: BoardBlock?, drawing: PKDrawing?, navigation: Bool,
                        inlineCheckpoint: Bool, fitOnPage: Bool, restoringRemovedIndex: Int? = nil) {
        if !inlineCheckpoint, inlineText?.seed.id == id {
            let previouslyVisible = blocks.first { $0.id == id }
            finishCanvasText()
            // A replacement prepared before the draft was settled is stale.
            // Explicit removals are safe; interactive mutations re-fetch by ID.
            if incoming != nil && previouslyVisible != blocks.first(where: { $0.id == id }) { return }
        }
        guard ready else { return }
        let oldIndex = blocks.firstIndex { $0.id == id }
        // The inverse of Remove brings back the already placed object, not a
        // new import. Keep its frame even when page fitting would move it.
        let restoreIndex = !isFocused && history.isUndoing && oldIndex == nil && incoming?.id == id
            ? restoringRemovedIndex : nil
        var block = incoming
        if restoreIndex == nil, fitOnPage, let pages, let value = block { block = pages.fitted(value) }
        if history.isUndoing || history.isRedoing, let visible = blocks.first(where: { $0.id == id }),
           visible.continuousPDF, visible.mode == incoming?.mode, visible.data == incoming?.data {
            block?.page = visible.page
        }
        if let block, !block.valid { issue = String(localized: "无法保存超出限制的对象", table: "Canvas"); return }
        let old = oldIndex.map { blocks[$0] }
        guard old != block || drawing != nil else { return }
        if onSavedBlocks != nil {
            if let block, QuestionIntake.changed(from: old, to: block) { editedBlocks.insert(id) }
            else if block == nil { editedBlocks.remove(id) }
        }
        blockIndex = nil
        if old?.pdfSizes != nil || block?.pdfSizes != nil {
            invalidateDocumentLayout(id)
            if old?.data != block?.data || block?.pdfSizes == nil { unload(id) }
        }
        let before = drawing == nil ? nil : self.drawing
        if let drawing { install(drawing) }
        if navigation, let old, let block {
            // A paged document has swapped the active PencilKit drawing.
            // Native undo actions retain the previous full drawing, including
            // its hidden page. They cannot safely run on the new spread.
            inkSelection = nil
            if let parkedHistory, parkedHistory.document == id, parkedHistory.page == block.page {
                history = parkedHistory.manager
                self.parkedHistory = nil
            } else {
                if parkedHistory?.document != id { parkedHistory = nil }
                if history.canUndo || history.canRedo { parkedHistory = (id, old.page, history) }
                history = Self.makeHistory()
            }
        } else if !inlineCheckpoint {
            // An ordinary Remove (or its redo) captures its current slot. Undo
            // of a new insertion is still the existing remove/append pair.
            let removedIndex = block == nil && drawing == nil && !isFocused && !navigation && !history.isUndoing
                ? oldIndex : nil
            history.registerUndo(withTarget: self) { target in
                target.change(id, to: old, drawing: before, navigation: false, inlineCheckpoint: false,
                              fitOnPage: true, restoringRemovedIndex: removedIndex)
            }
        }
        if let i = blocks.firstIndex(where: { $0.id == id }) {
            if let block { blocks[i] = block }
            else { blocks.remove(at: i); unload(id); selected = nil }
        } else if let block {
            if let restoreIndex { blocks.insert(block, at: min(restoreIndex, blocks.count)) }
            else { blocks.append(block) }
        }
        if block == nil && focus?.id == id { exitFocus() }
        if let pages, let block {
            if pages.index(block.frame.midY) == pages.sheets.count { promoteReserve() }
            if showPageTools { showPageTools = false }
        }
        refresh(id)
        positionObjects()
        // A plain text edit is confined to this object's old and new
        // footprints. Focus, native undo, attachment pages and drawing swaps
        // can change other coordinate spaces; do not guess their bounds.
        var scope = NotebookChangeSet.Scope.all
        let objects = [old, block].compactMap { $0 }
        if !isFocused, !history.isUndoing, !history.isRedoing, drawing == nil, !navigation,
           !objects.isEmpty, objects.allSatisfy({ $0.id == id && $0.kind == .text }),
           let region = NotebookChangeSet.Region.make(objects.map(\.canvasBounds), pages: pages, objects: [id]) {
            scope = .textObjects(region)
        }
        changed(navigation ? .navigation(scope: scope) : .object(scope: scope))
        updateHistory()
    }

    func setPattern(_ pattern: Paper.Pattern) {
        guard var next = pages else { paper = Paper(pattern: pattern, tone: paper.tone); return }
        guard !inkBusy, !isFocused, (0..<next.count).contains(currentPage),
              next.pattern(currentPage) != pattern else { return }
        if currentPage == next.sheets.count { next.sheets.append(.init(pattern: pattern)) }
        else { next.sheets[currentPage].pattern = pattern }
        setSheets(next)
    }

    private func setSheets(_ next: NotePages) {
        guard let old = pages else { return }
        history.registerUndo(withTarget: self) { $0.setSheets(old) }
        pages = next
        positionObjects()
        changed(.content(scope: .all))
        updateHistory()
    }

    // Keep published mutations here so feature extensions cannot replace the
    // backing bindings, bypass observer hooks or mutate the projected values.
    func installGroups(_ groups: [String: String]) { inkGroups = groups }
    func setPageLayout(_ next: NotePages?) { pages = next }
    func publishPage(_ index: Int) { currentPage = index }
    func publishZoom(_ percent: Int) { zoomPercent = percent }
    func replaceBlockList(_ items: [BoardBlock]) { blocks = items }
    func setDocumentPage(_ page: Int, at index: Int) { blocks[index].page = page }

    // Call only after validating the entire edit. Publish ink, layout and
    // history synchronously, with one autosave and one matching receipt.
    func publishNotebookEdit(_ id: UUID, apply: () -> Void) {
        committingNotebookEdit = true
        defer { committingNotebookEdit = false }
        apply()
        changed(.content(scope: .all))
        lastNotebookEdit = NotebookEditReceipt(id: id, revision: contentRevision)
        positionObjects()
        updateHistory()
    }

    func publishSavedRevision(_ value: Int) {
        if savedContentRevision != value { savedContentRevision = value }
    }
    func publishStatus(_ next: Status) { status = next }

    func beginTextSession(_ session: CanvasTextSession, editor: UITextView) {
        inlineText = session
        nativeCanvas.textEditor = editor
        typingOnCanvas = true
    }

    func endTextSession(resign: () -> Void, removeHost: () -> Void) {
        inlineText = nil // clear before resignFirstResponder calls its delegate
        resign()
        nativeCanvas.textEditor = nil
        removeHost()
        typingOnCanvas = false
    }

    func moveRecordingDraft(_ block: BoardBlock) { recordingDraft = block }
    func setDarkPaper(_ dark: Bool) { darkPaper = dark }
}
