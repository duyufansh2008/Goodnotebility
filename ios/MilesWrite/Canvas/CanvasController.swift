import Combine
import Observation
import os
import PencilKit
import SwiftUI
import PDFKit

/// The queue orders complete disk transactions. The lock protects only the
/// last accepted receipt, never disk I/O, PencilKit, or a MainActor callback.
private struct CanvasSaveSequence: Sendable {
    let writer = DispatchQueue(label: "bar.miles.write.autosave", qos: .userInitiated)
    private let receipt = OSAllocatedUnfairLock(initialState: BoardStore.JournalFiles?.none)

    func bind(_ files: BoardStore.JournalFiles) {
        dispatchPrecondition(condition: .onQueue(writer))
        receipt.withLock { $0 = files }
    }

    func expected() throws -> BoardStore.JournalFiles {
        dispatchPrecondition(condition: .onQueue(writer))
        guard let files = receipt.withLock({ $0 }) else { throw BoardStore.SaveConflict() }
        return files
    }
}

// UI-only edge signals, owned by a single controller. Pencil samples, drawings
// and UndoManager stay in UIKit; observing a shape affordance must not subscribe
// a view to every callback (or to undo availability and contact changes).
@MainActor
@Observable
final class CanvasInkControlState {
    private(set) var offersShape = false
    private(set) var busy = false
    private(set) var recordingLocked = false
    private var hasUndo = false
    private var hasRedo = false
    private var layoutBarrier: HistoryBarrier?

    enum HistoryBarrier: Equatable {
        case ink, recording, zoom, object, transaction
        static func current(ink: Bool, recording: Bool, layout: Self?) -> Self? {
            if ink { return .ink }
            if recording { return .recording }
            return layout
        }
        var hint: String {
            switch self {
            case .ink: return String(localized: "等这一笔完成后再试。")
            case .recording: return String(localized: "当前音频操作结束后再试。")
            case .zoom, .object: return String(localized: "等当前手势完成后再试。")
            case .transaction: return String(localized: "等当前笔记操作完成后再试。")
            }
        }
    }
    var historyBarrier: HistoryBarrier? {
        HistoryBarrier.current(ink: busy, recording: recordingLocked, layout: layoutBarrier)
    }
    var canUndo: Bool { hasUndo && historyBarrier == nil }
    var canRedo: Bool { hasRedo && historyBarrier == nil }

    func updateLayoutBarrier(_ next: HistoryBarrier?) {
        if layoutBarrier != next { layoutBarrier = next }
    }

    func updateShape(_ visible: Bool) {
        if offersShape != visible { offersShape = visible }
    }

    func updateBusy(_ value: Bool) {
        if busy != value { busy = value }
    }

    func updateRecordingLock(_ value: Bool) {
        if recordingLocked != value { recordingLocked = value }
    }

    func updateHistory(undo: Bool, redo: Bool) {
        if hasUndo != undo { hasUndo = undo }
        if hasRedo != redo { hasRedo = redo }
    }
}

// PencilKit can request first responder after a tap has already installed
// its sibling text editor. Give the current editor exclusive keyboard focus.
@MainActor private final class DeskInkCanvas: PKCanvasView {
    weak var textEditor: UITextView?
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
    enum SaveFailure: Equatable {
        case space, access, conflict, other
        init(_ error: Error) {
            if error is BoardStore.SaveConflict { self = .conflict; return }
            var value = error as NSError
            for _ in 0..<4 {
                if value.domain == NSCocoaErrorDomain {
                    switch CocoaError.Code(rawValue: value.code) {
                    case .fileWriteOutOfSpace: self = .space; return
                    case .fileWriteNoPermission, .fileWriteVolumeReadOnly: self = .access; return
                    default: break
                    }
                } else if value.domain == NSPOSIXErrorDomain {
                    if value.code == Int(ENOSPC) { self = .space; return }
                    if [Int(EACCES), Int(EPERM), Int(EROFS)].contains(value.code) { self = .access; return }
                }
                guard let next = value.userInfo[NSUnderlyingErrorKey] as? NSError else { break }
                value = next
            }
            self = .other
        }
        var guidance: String {
            switch self {
            case .space: return String(localized: "本机空间不足。请保留当前笔记，腾出空间后重试。")
            case .access: return String(localized: "目前无法写入这个位置。请保留当前笔记，恢复写入权限后重试。")
            case .conflict: return String(localized: "原件已更改，未覆盖原件。请把当前修改另存为副本。")
            case .other: return String(localized: "修改还没有保存。请不要退出应用，可以重试或另存副本。")
            }
        }
    }
    private(set) var saveFailure = SaveFailure.other

    private static func makeHistory() -> UndoManager {
        let manager = UndoManager()
        manager.levelsOfUndo = 100
        return manager
    }
    // Retain one return path across a read-only page visit. Any intervening
    // board edit invalidates it before a native full-drawing undo can run.
    private var parkedHistory: (document: String, page: Int, manager: UndoManager)?
    private var readerSnapshot: BoardBlock?
    private var readerLiveSource: BoardBlock?
    private var readerContentRevision: Int?
    private var snapshotInFlight: Int?
    private var needsSnapshot = false
    private var backgroundSave = UIBackgroundTaskIdentifier.invalid
    private var history = CanvasController.makeHistory()
    override var undoManager: UndoManager? { history }
    private let nativeCanvas = DeskInkCanvas()
    var canvas: PKCanvasView { nativeCanvas }
    let trace = PencilTrace()
    let cursor = PencilCursor()
    let meter = FrameMonitor()
    let viewportChanges = PassthroughSubject<Void, Never>()
    private let background = PaperView()
    @Published private(set) var pages: NotePages? {
        didSet {
            if edgePageSelection != nil {
                let samePages = oldValue?.sheets.elementsEqual(pages?.sheets ?? [], by: { $0.id == $1.id }) == true
                if !samePages { edgePageSelection = nil }
            }
            appliedPageClip = nil
            background.pages = pages
        }
    }
    @Published private(set) var currentPage = 0
    @Published var showPageTools = false
    private var pageViewport = CGSize.zero
    // A short page at a scroll end cannot always reach the centre of a tall
    // split window. Only an explicit navigation keeps that visible selection.
    private struct EdgePageSelection {
        let index: Int
        let id: UUID
        let reserve: Bool
        let y: CGFloat
        let zoom: CGFloat
        let size: CGSize
    }
    private var edgePageSelection: EdgePageSelection?
    // Pure geometry for the currently installed vector masks; no page content or bitmap.
    private struct PageClip: Equatable {
        let rows: ClosedRange<Int>
        let zoom: CGFloat
        let offset: CGPoint
    }
    private var appliedPageClip: PageClip?
    private let paperMask = CAShapeLayer()
    private let objectMask = CAShapeLayer()
    private var checkingBounds = false
    private var lastPageStrokeCount: Int?
    private let objects = UIView()
    // A fixed translation for the lifetime of this canvas keeps PencilKit's
    // coordinate space positive, including the left edge at minimum zoom.
    // Drawing, selection, files, and annotations use world coordinates.
    private(set) var inkOrigin = CGPoint(x: 49_152, y: 49_152)
    private var worldOffset: CGPoint {
        CGPoint(x: canvas.contentOffset.x - inkOrigin.x * canvas.zoomScale,
                y: canvas.contentOffset.y - inkOrigin.y * canvas.zoomScale)
    }
    private var usingTool = false
    private var settlingTool = false
    private var toolSequence = 0
    private var observedDrawing = PKDrawing()
    private var needsToolRefresh = false
    let inkControls = CanvasInkControlState()
    var inkBusy: Bool { usingTool || settlingTool || trace.trackingInput }
    let inkSurface = UIView()  // Non-interactive assistant cue only.
    @Published private(set) var openingReadOnly = false
    private var openingTask: Task<Void, Never>?
    private var openingEpoch = UUID()
    private let openingOwnerGeneration: @MainActor () -> UInt64?
    private weak var openingSurface: OpeningPaperView?
    private var observingHistory = false
    private var restoring = false
    private var activeSurface: (id: String, host: UIViewController)?
    private var hosts = [String: UIHostingController<BlockLayer>]()
    private let pdfPages = CanvasPDFPages()
    private var blockIndex: CanvasSpatialIndex?
    private var strokeIndex: CanvasInkSpatialIndex? {
        didSet { if strokeIndex == nil { voice.invalidateInk() } }
    }
    let voice = RecordingSession()
    private var recordingLockUpdates: AnyCancellable?
    private let store: BoardStore
    @Published private(set) var ready = false
    var practiceScope: String?
    private var questionCards = [String: TutorMistake]()
    private var questionMatches: Set<String>?
    private var questionButtons = [String: UIButton]()

    // The object hosts sit below PencilKit and intentionally ignore touches.
    // Put just the disclosure control above the canvas in screen coordinates.
    private func positionQuestionButton(_ id: String, layer: UIView, depth: Int) {
        let button: UIButton
        if let existing = questionButtons[id] { button = existing }
        else {
            button = UIButton(type: .system)
            button.setImage(UIImage(systemName: "arrow.up.left.and.arrow.down.right"), for: .normal)
            button.accessibilityLabel = String(localized: "展开题目")
            button.accessibilityIdentifier = "expand-" + id
            button.backgroundColor = UIColor.secondarySystemGroupedBackground.withAlphaComponent(0.94)
            button.layer.cornerRadius = 15
            button.addAction(UIAction { [weak self] _ in
                guard let self, !self.inkBusy, self.questionCards[id] != nil,
                      self.questionMatches?.contains(id) != false else { return }
                self.selected = id
                self.openSelected = true
            }, for: .primaryActionTriggered)
            view.addSubview(button)
            questionButtons[id] = button
        }
        let z = max(0.01, canvas.zoomScale)
        let inset = max(24 / z, 25)
        button.bounds = CGRect(x: 0, y: 0, width: 44, height: 44)
        button.center = layer.convert(CGPoint(x: layer.bounds.maxX - inset, y: layer.bounds.maxY - inset), to: view)
        button.layer.zPosition = 20 + CGFloat(depth)
        button.isHidden = layer.isHidden || layer.bounds.width * z < 90 || layer.bounds.height * z < 60
    }
    var onSavedBlocks: (([BoardBlock]) -> Void)?
    private var editedBlocks = Set<String>()
    var recognizesQuestionsSince = Date()
    var requiresReadRetry: Bool { status == .openingChanged || status == .unreadable }
    var canLeaveAfterLoad: Bool { ready || (!openingReadOnly && requiresReadRetry) }
    // Navigating away is harmless when no edit was admitted. Importing a file
    // into a transiently unavailable board is not.
    var canHandleQueuedOpen: Bool { ready || (!openingReadOnly && status == .unreadable) }
    // Before the controller is mounted, no edit can be pending. During the
    // first layout we still require a successful (or explicitly failed) restore.
    var canLeaveWithoutLoading: Bool { !isViewLoaded && !restoring }
    private var pendingSave: Task<Void, Never>?
    private var firstDirty: ContinuousClock.Instant?
    private var saveDeadline = ContinuousClock.now
    private(set) var committingNotebookEdit = false {
        didSet { if oldValue != committingNotebookEdit { refreshHistoryLayoutEdge() } }
    }
    private(set) var lastNotebookEdit: NotebookEditReceipt?
    private let changeSession = UUID()
    private var changeSequence = 0
    private var pendingScope = NotebookChangeSet.Scope.viewport
    private(set) var durableChanges = [NotebookChangeSet]()
    private var contentRevision = 0
    @Published private(set) var savedContentRevision = 0
    private let saveSequence = CanvasSaveSequence()
    private var revision = 0
    private struct JournalBase: Sendable {
        let id: UUID
        let native: PKDrawing
        let suffix: BoardStore.InkSuffix
        let contentRevision: Int
    }
    private var baseline: JournalBase?
    private var journalGeneration = 0
    private var retryAttempt = 0
    private var lastCheckpoint = ContinuousClock.now
    private var previous = Instrument.eraser
    private var fingerDrawing = false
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

    private var moving: BoardBlock? {
        didSet {
            if moving == nil { movingSlot = nil }
            if (oldValue == nil) != (moving == nil) { refreshHistoryLayoutEdge() }
        }
    }
    // A drag resolves the first committed ID both for the preview and for the
    // viewport's moving exception. Keep a slot only, never a stale block or array.
    private var movingSlot: (id: String, index: Int?)?
    private let pinch = UIPinchGestureRecognizer()
    private let turn = UIRotationGestureRecognizer()
    private var transformSource: BoardBlock? {
        didSet { if (oldValue == nil) != (transformSource == nil) { refreshHistoryLayoutEdge() } }
    }
    private weak var transformOwner: UIGestureRecognizer?
    private var transformFocus = CGPoint.zero
    private var zoomingBoard = false {
        didSet { if oldValue != zoomingBoard { refreshHistoryLayoutEdge() } }
    }
    private var applyingViewport = false
    private struct BoardViewportSample: Equatable {
        var zoom: CGFloat
        var center: CGPoint
        var size: CGSize
    }
    private var pinchCheckpointViewport: BoardViewportSample?
    private var endedPinchViewport: BoardViewportSample?
    private var pinchStart: CGFloat = 1
    private var worldAnchor = CGPoint.zero
    private let drag = UIPanGestureRecognizer()
    private let pick = UITapGestureRecognizer()
    private let typeTap = UITapGestureRecognizer()
    private let double = UITapGestureRecognizer()
    private let rulerTap = UITapGestureRecognizer()
    let inkAssist = InkAssist()
    private(set) var darkPaper = false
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
    private struct AppearanceKey: Hashable {
        let identity: InkIdentity
        let type: String
        let count: Int
        let firstX: CGFloat
        let firstY: CGFloat
        let lastX: CGFloat
        let lastY: CGFloat

        init(_ stroke: PKStroke) {
            identity = InkIdentity(stroke)
            type = stroke.ink.inkType.rawValue
            count = stroke.path.count
            let first = stroke.path.first?.location ?? .zero
            let last = stroke.path.last?.location ?? .zero
            firstX = first.x
            firstY = first.y
            lastX = last.x
            lastY = last.y
        }
    }
    private var originalInk = [AppearanceKey: PKInk]()
    private struct NativeContact {
        let start: Int
        let ink: PKInk
        var ended = false
    }
    private var nativeContact: NativeContact?
    private var applyingInkAppearance = false

    private var nativeDrawing: PKDrawing {
        Self.canonicalInk(canvas.drawing, origin: inkOrigin, originalInk: originalInk)
    }

    private nonisolated static func canonicalInk(_ drawing: PKDrawing, origin: CGPoint,
                                                  originalInk: [AppearanceKey: PKInk]) -> PKDrawing {
        let native = origin == .zero ? drawing : drawing.transformed(
            using: CGAffineTransform(translationX: -origin.x, y: -origin.y))
        guard !originalInk.isEmpty else { return native }
        var strokes = native.strokes
        for i in strokes.indices {
            if let ink = originalInk[AppearanceKey(strokes[i])],
               Self.sameDisplayColor(strokes[i].ink.color, Paper.displayInk(ink.color, dark: true)) {
                strokes[i].ink = ink
            }
        }
        return PKDrawing(strokes: strokes)
    }

    private nonisolated static func sameDisplayColor(_ first: UIColor, _ second: UIColor) -> Bool {
        // PencilKit may round-trip equivalent gray or RGB color spaces.
        first.inkHex == second.inkHex && abs(first.cgColor.alpha - second.cgColor.alpha) < 0.0001
    }

    private func displayDrawing(_ source: PKDrawing, remember: Bool = true) -> PKDrawing {
        if remember { originalInk.removeAll(keepingCapacity: true) }
        guard darkPaper else { return source }
        var strokes = source.strokes
        var keys = Set<AppearanceKey>()
        var ambiguous = Set<AppearanceKey>()
        for stroke in strokes {
            let key = AppearanceKey(stroke)
            if !keys.insert(key).inserted { ambiguous.insert(key) }
        }
        for i in strokes.indices {
            let stroke = strokes[i]
            let key = AppearanceKey(stroke)
            let color = Paper.displayInk(stroke.ink.color, dark: true)
            // The native display can make a black stroke look identical to a
            // real white one. Fall back to the true color for ambiguous paths.
            guard !ambiguous.contains(key), !color.isEqual(stroke.ink.color) else { continue }
            if remember { originalInk[key] = stroke.ink }
            strokes[i].ink = PKInk(stroke.ink.inkType, color: color)
        }
        return PKDrawing(strokes: strokes)
    }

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
    @Published private(set) var blocks = [BoardBlock]() {
        didSet { movingSlot = nil } // Covers removal, reorder, restore and in-place replacements.
    }
    @Published var selected: String? { didSet { refresh(oldValue); refresh(selected); positionObjects() } }
    @Published private(set) var typingOnCanvas = false
    private var inlineText: CanvasTextSession?
    var editingGraphID: String? { didSet { positionObjects() } }
    @Published var palette = false
    @Published var openSelected = false
    var summonCenter: CGPoint?
    @Published var ask = false
    @Published private var selectedInk: PKDrawing?
    var inkSelection: PKDrawing? {
        get { selectedInk }
        set {
            if newValue == nil {
                lassoLabels.removeAll()
                selectedIndices.removeAll()
                // An ordinary stroke has no lasso to dismiss. Real selection
                // changes still notify existing observers, without comparing
                // the contents of potentially large PencilKit drawings.
                guard selectedInk != nil else { return }
            }
            selectedInk = newValue
        }
    }
    private var selectedIndices = IndexSet()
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
    private var inkGroups = [String: String]() {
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

    private func exitFocus(editAlreadyRecorded: Bool) {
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
            if !editAlreadyRecorded { changed() }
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

    private let offerSavedWindow: ((Board, BoardStore.JournalFiles) -> Void)?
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
        canvas.accessibilityLabel = "书写画板"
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
                self.shapeProposal = nil
                self.contactCount = self.canvas.drawing.strokes.count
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

    private func alignInkSurface() {
        // Insets make empty space scrollable, but only contentSize gives
        // PencilKit a drawable region. Grow outside of an active stroke.
        if pages == nil, ready, !applyingViewport, !inkBusy {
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

    private func restoreIfNeeded() {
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
        let sequence = saveSequence
        sequence.writer.sync { sequence.bind(openedFiles) }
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
        edgePageSelection = nil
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
            baseline = JournalBase(id: id, native: canvas.drawing, suffix: .init([]), contentRevision: contentRevision)
        }
        alignInkSurface()
        measuredOrigin = canvas.bounds.origin
        measuredZoom = canvas.zoomScale
        ready = true
        status = .saved
        voice.recover()
        canvas.delegate = self
        history.removeAllActions()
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

    private func updateMargins() {
        if let pages {
            let z = canvas.zoomScale
            let width = NotePages.size.width * z
            let side = max(0, (canvas.bounds.width - width) / 2)
            let size = CGSize(width: width, height: pages.frame(pages.count - 1).maxY * z)
            let inset = UIEdgeInsets(top: topSpace, left: side, bottom: max(96, inlineText?.keyboardPadding ?? 0), right: side)
            if canvas.contentInset != inset { canvas.contentInset = inset }
            if canvas.contentSize != size { canvas.contentSize = size }
            return
        }
        // Only the positive edges use an expanding scroll extent. Never expose negative PencilKit space.
        // Respect the same signed coordinate range as .mileswrite. Increasing
        // contentInset does not allocate a full-size drawing or background.
        let edge: CGFloat = 98_000_000 * canvas.zoomScale
        if canvas.contentInset.bottom != edge {
            canvas.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: edge, right: edge)
        }
    }

    func setFingerDrawing(_ enabled: Bool) {
        fingerDrawing = enabled
        trace.includeFinger = enabled && instrument != .move && instrument != .text
        let editing = instrument == .move || instrument == .text
        let canSelect = instrument != .text && (editing || !enabled || voice.itemID != nil || voice.capturing)
        let canType = instrument == .text
        if typeTap.isEnabled != canType { typeTap.isEnabled = canType }
        let canDrag = instrument == .move || (!enabled && !canType)
        if drag.isEnabled != canDrag { drag.isEnabled = canDrag }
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

    var observesNativeKnot: Bool { askGesture && instrument == .pen && !canvas.isRulerActive }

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
        background.position(canvas, offset: worldOffset)
        refreshCanvasTextInk()
        guard next != darkPaper, !usingTool, !settlingTool else { return }
        // Reconstruct original ink under the old mapping before changing it.
        rememberNativeInk(canvas)
        let source = nativeDrawing
        darkPaper = next
        if !source.strokes.isEmpty { installNative(source, appearanceOnly: true) }
        cursor.hideTip()
        refreshToolInk()
    }

    private func refreshToolInk() {
        canvas.tool = tools.tool(instrument, on: darkPaper ? .dark : .plain)
        cursor.color = Paper.displayInk(tools.baseColor(instrument), dark: darkPaper)
    }

    func configureTool() {
        guard !usingTool, !settlingTool else { needsToolRefresh = true; return }
        needsToolRefresh = false
        cursor.hideTip()
        shapeProposal = nil
        inkAssist.cancel()
        refreshToolInk()
        cursor.settings = tools
        cursor.tool = instrument
        let editing = instrument == .move || instrument == .text
        if #available(iOS 18.0, *) { canvas.isDrawingEnabled = !editing }
        else { canvas.drawingGestureRecognizer.isEnabled = !editing }
        if !editing, selected != nil { selected = nil }
        setFingerDrawing(fingerDrawing)
    }

    func setZoom(_ scale: CGFloat) {
        guard ready, !zoomingBoard, !inkBusy else { return }
        let focus = CGPoint(x: canvas.bounds.width / 2, y: canvas.bounds.height / 2)
        applyZoom(scale, anchor: boardCenter, at: focus)
    }

    // UIScrollView may report intermediate offsets during both the scale and
    // inset writes. Publish just the final anchored viewport to all renderers.
    private func applyZoom(_ scale: CGFloat, anchor: CGPoint, at focus: CGPoint) {
        guard scale.isFinite, scale > 0, anchor.x.isFinite, anchor.y.isFinite,
              focus.x.isFinite, focus.y.isFinite else { return }
        let range = Board.magnification
        let z = min(range.upperBound, max(canvas.minimumZoomScale, scale))
        applyingViewport = true
        UIView.performWithoutAnimation {
            if canvas.zoomScale != z { canvas.setZoomScale(z, animated: false) }
            updateMargins()
            let actual = canvas.zoomScale
            canvas.setContentOffset(CGPoint(x: (anchor.x + inkOrigin.x) * actual - focus.x,
                                            y: (anchor.y + inkOrigin.y) * actual - focus.y), animated: false)
        }
        applyingViewport = false
        scrollViewDidZoom(canvas)
    }

    func beginBoardZoom(at focus: CGPoint) {
        guard ready, !zoomingBoard, focus.x.isFinite, focus.y.isFinite,
              Board.magnification.contains(canvas.zoomScale) else { return }
        DeviceEvents.record(.zoom)
        pinchCheckpointViewport = persistenceViewport
        endedPinchViewport = nil
        zoomingBoard = true
        pinchStart = canvas.zoomScale
        let offset = canvas.contentOffset
        worldAnchor = CGPoint(x: (worldOffset.x + focus.x) / pinchStart, y: (worldOffset.y + focus.y) / pinchStart)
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
        let before = pinchCheckpointViewport
        pinchCheckpointViewport = nil
        let actual = persistenceViewport
        endedPinchViewport = actual
        if let before, before == actual { return }
        changed(incremental: true, viewportOnly: true)
    }

    private var persistenceViewport: BoardViewportSample? {
        let zoom = canvas.zoomScale, size = canvas.bounds.size, center = boardCenter
        guard Board.magnification.contains(zoom), !canvas.bounds.isEmpty,
              size.width.isFinite, size.height.isFinite, center.x.isFinite, center.y.isFinite else { return nil }
        return .init(zoom: zoom, center: center, size: size)
    }

    private func requestViewportCheckpointFromDelegate() {
        // The custom pinch owns its final checkpoint. UIKit can still report
        // intermediate offsets here, and repeat the exact terminal view later.
        guard !zoomingBoard else { return }
        if let endedPinchViewport, endedPinchViewport == persistenceViewport { return }
        endedPinchViewport = nil
        changed(incremental: true, viewportOnly: true)
    }

    private func checkpointActivePinchBeforeLeaving() {
        // Backgrounding or leaving can save before the recognizer sends end.
        // Preserve a real viewport at that point; an identical sample needs no write.
        guard zoomingBoard else { return }
        let actual = persistenceViewport
        if let actual, actual == pinchCheckpointViewport { return }
        pinchCheckpointViewport = actual
        changed(incremental: true, viewportOnly: true)
    }

    private func requiresTransformSelection(_ block: BoardBlock) -> Bool {
        // Pictures already require selection. Ordinary text, tables and PDFs
        // now follow that rule; question cards and live media keep their
        // existing, separate gesture lifecycles until those flows are verified.
        if block.kind == .image { return true }
        guard questionCards[block.id] == nil else { return false }
        return block.kind == .text || block.kind == .sheet || block.kind == .pdf
    }

    private func target(for gesture: UIGestureRecognizer) -> BoardBlock? {
        guard !typingOnCanvas, gesture.numberOfTouches == 2, !isFocused || instrument == .move else { return nil }
        // A selected image/diagram, text or table can be smaller than the fingers' span.
        if instrument == .move, let selected, let center = hit(point(gesture)), center.id == selected,
           questionCards[center.id]?.locked != true, [.image, .text, .sheet].contains(center.kind) { return center }
        let targets = (0..<2).compactMap { i -> BoardBlock? in
            let p = gesture.location(ofTouch: i, in: canvas)
            return hit(CGPoint(x: p.x / canvas.zoomScale - inkOrigin.x, y: p.y / canvas.zoomScale - inkOrigin.y))
        }
        guard targets.count == 2, targets[0].id == targets[1].id, !targets[0].continuousPDF,
              targets[0].recording?.locked != true,
              questionCards[targets[0].id] == nil || (instrument == .move && questionCards[targets[0].id]?.locked != true) else { return nil }
        let block = targets[0]
        if requiresTransformSelection(block) && (instrument != .move || selected != block.id) { return nil }
        return block
    }

    @objc func turnObject(_ gesture: UIRotationGestureRecognizer) { transformObject(gesture) }

    private func transformObject(_ gesture: UIGestureRecognizer) {
        if gesture.state == .began, transformSource == nil {
            guard !zoomingBoard, let block = target(for: gesture) else { return }
            DeviceEvents.record(.object)
            cancelDraggingForPinch()
            transformSource = block
            transformOwner = gesture
            transformFocus = point(gesture)
            if selected != block.id { selected = block.id } // unchanged for media/other legacy owners
            moving = block
            canvas.panGestureRecognizer.isEnabled = false
            pinch.scale = 1
            turn.rotation = 0
        }
        guard let source = transformSource else { return }
        switch gesture.state {
        case .changed:
            let scale = (gesture as? UIPinchGestureRecognizer)?.scale ?? pinch.scale
            let angle = (gesture as? UIRotationGestureRecognizer)?.rotation ?? turn.rotation
            guard gesture.numberOfTouches == 2, scale.isFinite, scale > 0, angle.isFinite else { return }
            let minimum = max(0.01, 32 / max(1, min(source.frame.width, source.frame.height)))
            let zoom = min(32768 / max(source.frame.width, source.frame.height), max(minimum, scale))
            let delta = CGPoint(x: source.frame.midX-transformFocus.x, y: source.frame.midY-transformFocus.y)
                .applying(CGAffineTransform(rotationAngle: angle))
            var item = source
            item.rotation = atan2(sin(source.rotation + angle), cos(source.rotation + angle))
            item.frame.size = CGSize(width: source.frame.width * zoom, height: source.frame.height * zoom)
            if item.kind == .text { item.size = min(96, max(8, source.size * zoom)) }
            let p = point(gesture)
            item.center(at: CGPoint(x: p.x + zoom*delta.x, y: p.y + zoom*delta.y))
            guard item.valid else { return }
            moving = item
            meter.tick(lowPower: lowPower, action: .zoom)
            positionObjects()
        case .ended, .failed, .cancelled:
            // Pinch and rotation can recognize together. A late cancellation of
            // the secondary recognizer must not clear or commit the owner's edit.
            guard transformOwner === gesture else { return }
            let result = moving
            transformOwner = nil
            transformSource = nil
            moving = nil
            canvas.panGestureRecognizer.isEnabled = true
            if gesture.state == .ended, let result, result != source { commitTransform(result) }
            positionObjects()
        default: break
        }
    }

    @objc func magnify(_ gesture: UIPinchGestureRecognizer) {
        if transformSource != nil || (gesture.state == .began && target(for: gesture) != nil) {
            transformObject(gesture)
            return
        }
        switch gesture.state {
        case .began:
            if gesture.numberOfTouches == 2 {
                cancelDraggingForPinch()
                beginBoardZoom(at: gesture.location(in: view))
            }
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
        let highlight = UIView(frame: bounds.offsetBy(dx: inkOrigin.x, dy: inkOrigin.y).insetBy(dx: -4, dy: -3).applying(
            CGAffineTransform(scaleX: canvas.zoomScale, y: canvas.zoomScale)))
        highlight.isUserInteractionEnabled = false
        highlight.backgroundColor = UIColor.systemYellow.withAlphaComponent(0.38)
        highlight.layer.cornerRadius = 5
        canvas.addSubview(highlight)
        UIView.animate(withDuration: 0.45, delay: 1.6, options: [.allowUserInteraction],
                       animations: { highlight.alpha = 0 }, completion: { _ in highlight.removeFromSuperview() })
    }

    // A moved stroke keeps its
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
        guard ready, !inkBusy, !zoomingBoard else { return }
        let point = Self.firstInkPoint(drawing.strokes) ?? blocks.first?.focusCenter ?? Board().center
        go(to: point, animated: animated)
    }

    func go(to center: CGPoint, animated: Bool = true) {
        canvas.setContentOffset(CGPoint(x: (center.x + inkOrigin.x) * canvas.zoomScale - canvas.bounds.width / 2,
                                         y: (center.y + inkOrigin.y) * canvas.zoomScale - canvas.bounds.height / 2), animated: animated)
    }

    var boardCenter: CGPoint {
        CGPoint(x: visible.midX, y: visible.midY)
    }
    var visible: CGRect {
        canvas.bounds.applying(CGAffineTransform(scaleX: 1 / canvas.zoomScale, y: 1 / canvas.zoomScale))
            .offsetBy(dx: -inkOrigin.x, dy: -inkOrigin.y)
    }

    /// Both PencilKit's render bounds and image(from:scale:) use the live
    /// drawing's coordinates. Neither the viewport's zoom nor its offset
    /// belongs in this conversion: the input is already a world rectangle.
    private func nativeInkRect(_ world: CGRect) -> CGRect {
        world.offsetBy(dx: inkOrigin.x, dy: inkOrigin.y)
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
        // Keep slots in native draw order. In particular, do not translate
        // and recolor the entire notebook just to test a small polygon.
        let native = canvas.drawing
        let strokes = native.strokes
        let nativeBounds = nativeInkRect(bounds)
        let toWorld = CGAffineTransform(translationX: -inkOrigin.x, y: -inkOrigin.y)
        let candidates: [Int]
        if strokes.count >= 256 {
            // A same-count move or erase can arrive before the delegate. A
            // matching count/revision alone does not identify these bounds.
            if strokeIndex?.source != native {
                strokeIndex = CanvasInkSpatialIndex(native, groups: inkGroups)
            }
            candidates = strokeIndex?.candidates(in: nativeBounds) ?? Array(strokes.indices)
        } else {
            candidates = Array(strokes.indices)
        }
        var indices = IndexSet()
        for i in candidates {
            let stroke = strokes[i]
            guard nativeBounds.intersects(stroke.renderBounds), !stroke.path.isEmpty else { continue }
            let worldTransform = stroke.transform.concatenating(toWorld)
            // Only visible pieces count. Sample between sparse controls without
            // bridging the gap left by a bitmap eraser.
            let pieces = stroke.visibleCenterline
            for piece in pieces {
                let segment = CGMutablePath()
                var t = piece.lowerBound
                while t <= piece.upperBound {
                    let sample = stroke.path.count == 1 ? stroke.path[0] : stroke.path.interpolatedPoint(at: t)
                    let p = sample.location.applying(worldTransform)
                    if path.contains(p, using: .evenOdd) { indices.insert(i); break }
                    if t == piece.lowerBound { segment.move(to: p) } else { segment.addLine(to: p) }
                    if t == piece.upperBound { break }
                    t = min(t + 0.5, piece.upperBound)
                }
                if indices.contains(i) { break }
                if piece.lowerBound < piece.upperBound,
                   path.intersects(segment.copy(strokingWithWidth: 0.01, lineCap: .round, lineJoin: .round, miterLimit: 1)) {
                    indices.insert(i)
                    break
                }
            }
        }
        if !inkGroups.isEmpty {
            let groups = Set(indices.compactMap { inkGroups[strokes[$0].groupKey] })
            if !groups.isEmpty, strokes.count >= 256, let strokeIndex {
                strokeIndex.addMembers(of: groups, to: &indices)
            } else if !groups.isEmpty {
                for i in strokes.indices where inkGroups[strokes[i].groupKey].map(groups.contains) == true {
                    indices.insert(i)
                }
            }
        }
        selectedIndices = indices
        inkSelection = indices.isEmpty ? nil : Self.canonicalInk(
            PKDrawing(strokes: indices.map { strokes[$0] }), origin: inkOrigin, originalInk: originalInk)
    }

    // A date is not unique. Before any destructive edit revalidate the
    // exact selected slots, including path, transform, color and eraser mask.
    private func matchingIndices(_ selection: PKDrawing, in strokes: [PKStroke]) -> IndexSet? {
        guard !selectedIndices.isEmpty, selectedIndices.count == selection.strokes.count,
              let last = selectedIndices.last, last < strokes.count,
              BoardStore.hasPrefix(selectedIndices.map { strokes[$0] }, selection) else { return nil }
        return selectedIndices
    }

    var groupedSelection: Bool {
        inkSelection?.strokes.contains { inkGroups[$0.groupKey] != nil } == true
    }
    func groupInk(_ join: Bool) {
        guard let inkSelection else { return }
        let all = drawing.strokes
        guard let indices = matchingIndices(inkSelection, in: all) else { return }
        let keys = Set(inkSelection.strokes.map(\.groupKey))
        guard !all.indices.contains(where: { !indices.contains($0) && keys.contains(all[$0].groupKey) }) else { return }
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
        var all = drawing.strokes
        guard let indices = matchingIndices(input, in: all), indices.count == result.strokes.count else { return }
        for (index, replacement) in zip(indices, result.strokes) {
            guard all[index].groupKey == replacement.groupKey else { return }
            all[index] = replacement
        }
        inkSelection = nil
        replaceInk(PKDrawing(strokes: all))
    }

    // A lasso transformation edits selected PencilKit slots and optional legacy
    // text labels, not a whole notebook. Keep only their inverses in history.
    private struct LassoLabelEdit {
        let index: Int
        let before: BoardBlock
        let after: BoardBlock
    }

    private struct LassoEdit {
        let id = UUID()
        let focusID: String?
        let indices: IndexSet
        let labels: [LassoLabelEdit]
        let sheetCount: Int?
        let promotedSheet: NotePages.Sheet?
    }

    private var canApplyLassoEdit: Bool {
        ready && !committingNotebookEdit && !typingOnCanvas && !inkBusy && !hasUnreportedInk &&
        !zoomingBoard && !voice.locked && moving == nil && transformSource == nil
    }

    func transformLasso(scale: CGFloat = 1, angle: CGFloat = 0, includeLabels: Bool) {
        guard canApplyLassoEdit, let selection = inkSelection, !selection.bounds.isEmpty,
              scale.isFinite, scale > 0, angle.isFinite, scale != 1 || angle != 0,
              max(selection.bounds.width, selection.bounds.height) * scale <= 32768 else { return }
        let labels = includeLabels ? blocks.enumerated().filter { lassoLabels.contains($0.element.id) } : []
        guard !includeLabels || (labels.count == lassoLabels.count &&
            labels.allSatisfy { $0.element.kind == .text && $0.element.exerciseCode == nil }) else { return }
        let bounds = labels.reduce(selection.bounds) { $0.union($1.element.canvasBounds) }
        let transform = CGAffineTransform(translationX: bounds.midX, y: bounds.midY)
            .rotated(by: angle).scaledBy(x: scale, y: scale).translatedBy(x: -bounds.midX, y: -bounds.midY)

        var promote = false
        func fits(_ rect: CGRect) -> Bool {
            guard !rect.isNull, !rect.isInfinite, rect.midX.isFinite, rect.midY.isFinite else { return false }
            guard let pages else { return true }
            let index = pages.index(rect.midY)
            guard pages.frame(index).contains(rect) else { return false }
            if index == pages.sheets.count { promote = true }
            return true
        }
        var edits: [LassoLabelEdit] = []
        for (index, original) in labels {
            var item = original
            let center = CGPoint(x: item.frame.midX, y: item.frame.midY).applying(transform)
            item.frame.size = CGSize(width: item.frame.width * scale, height: item.frame.height * scale)
            item.center(at: center)
            item.size *= scale
            item.rotation += angle
            // Fitting each label separately would shear the group at a paper edge.
            guard item.valid, fits(item.canvasBounds) else { issue = "内容超过画板支持的范围"; return }
            edits.append(LassoLabelEdit(index: index, before: original, after: item))
        }
        var replacements = selection.strokes
        for i in replacements.indices {
            replacements[i].transform = replacements[i].transform.concatenating(transform)
            guard fits(replacements[i].renderBounds) else { issue = "所选笔迹不能移出纸张"; return }
        }
        let newSheet = promote ? pages.map { NotePages.Sheet(pattern: $0.pattern($0.sheets.count)) } : nil
        let edit = LassoEdit(focusID: focus?.id, indices: selectedIndices, labels: edits,
                             sheetCount: pages?.sheets.count, promotedSheet: newSheet)
        applyLassoEdit(edit, expected: selection, replacingWith: PKDrawing(strokes: replacements),
                       reverse: false, keepSelection: true)
    }

    private func applyLassoEdit(_ edit: LassoEdit, expected: PKDrawing, replacingWith replacement: PKDrawing,
                                reverse: Bool, keepSelection: Bool = false) {
        guard canApplyLassoEdit, focus?.id == edit.focusID else { return }
        var nextPages = pages
        if let sheet = edit.promotedSheet {
            guard var paper = nextPages, let count = edit.sheetCount,
                  paper.sheets.count >= count else { return }
            if !reverse, paper.sheets.count == count {
                guard count < NotePages.limit, !paper.sheets.contains(where: { $0.id == sheet.id }) else { return }
                paper.sheets.append(sheet)
            }
            nextPages = paper
        } else if (pages == nil) != (edit.sheetCount == nil) { return }

        var nextInk = drawing.strokes
        let target = replacement.strokes
        guard let last = edit.indices.last, last < nextInk.count,
              edit.indices.count == expected.strokes.count, edit.indices.count == target.count,
              BoardStore.hasPrefix(edit.indices.map { nextInk[$0] }, expected) else { return }
        var nextBlocks = blocks
        for label in edit.labels {
            let expectedLabel = reverse ? label.after : label.before
            let slot: Int
            if nextBlocks.indices.contains(label.index), nextBlocks[label.index].id == expectedLabel.id {
                slot = label.index
            } else if let moved = nextBlocks.firstIndex(where: { $0.id == expectedLabel.id }) {
                slot = moved
            } else { return }
            guard nextBlocks[slot] == expectedLabel else { return }
            nextBlocks[slot] = reverse ? label.before : label.after
        }
        for (slot, stroke) in zip(edit.indices, target) { nextInk[slot] = stroke }
        if reverse, let promoted = edit.promotedSheet, let paper = pages,
           let index = edit.sheetCount, paper.sheets.count == index + 1,
           paper.sheets.last == promoted {
            let sheet = paper.frame(index)
            // Removing a now-unused tail is optional. Retain it when any other
            // content still occupies that sheet, including hidden focus content.
            let occupied = nextBlocks.contains { sheet.intersects($0.canvasBounds) } ||
                nextInk.contains { sheet.intersects($0.renderBounds) }
            let hidden = focus.map { focus in
                focus.original.blocks.contains { $0.id != focus.id && sheet.intersects($0.canvasBounds) } ||
                focus.original.drawing.strokes.enumerated().contains {
                    !focus.inkIndices.contains($0.offset) && sheet.intersects($0.element.renderBounds)
                }
            } ?? false
            if !occupied && !hidden { nextPages?.sheets.removeLast() }
        }

        // No fallible work from here to publication. The registered closure
        // captures the touched slots, never nextInk, nextBlocks or the whole board.
        committingNotebookEdit = true
        defer { committingNotebookEdit = false }
        install(PKDrawing(strokes: nextInk), slotEdit: .replace(edit.indices))
        if nextPages != pages { pages = nextPages; constrainPages() }
        if !edit.labels.isEmpty {
            blockIndex = nil
            blocks = nextBlocks
            for label in edit.labels { refresh(label.before.id) }
            if showPageTools { showPageTools = false }
        }
        let native = canvas.drawing.strokes
        let actual = Self.canonicalInk(PKDrawing(strokes: edit.indices.map { native[$0] }),
                                       origin: inkOrigin, originalInk: originalInk)
        if keepSelection { inkSelection = actual } else { inkSelection = nil }
        history.registerUndo(withTarget: self) { target in
            target.applyLassoEdit(edit, expected: actual, replacingWith: expected, reverse: !reverse)
        }
        changed()
        lastNotebookEdit = NotebookEditReceipt(id: edit.id, revision: contentRevision)
        positionObjects()
        updateHistory()
    }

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
                  previousDrawing: previous)
        return transform.map { _ in (indices, indices.map { strokes[$0] }) }
    }

    private func install(_ drawing: PKDrawing, slotEdit edit: InkSlotEdit? = nil) {
        shapeProposal = nil
        if let edit, let index = strokeIndex, !darkPaper, originalInk.isEmpty,
           let native = patchedNative(drawing, edit: edit) {
            let old = canvas.drawing
            nativeContact = nil
            publishNative(native)
            // PencilKit may replace the assigned drawing. Never carry the
            // receipt through a normalization that cannot be proved identical.
            if observedDrawing != native ||
                !index.advance(from: old, to: observedDrawing, edit: edit, groups: inkGroups) {
                strokeIndex = nil
            } else { voice.invalidateInk() }
        } else {
            strokeIndex = nil
            installNative(drawing)
        }
        canvas.accessibilityValue = String(drawing.strokes.count)
    }

    /// Keep precisely the previously displayed native strokes for untouched
    /// slots. Project only changed canonical ink. Dark-paper recoloring can
    /// affect an untouched colliding key, so it deliberately takes the full path.
    private func patchedNative(_ next: PKDrawing, edit: InkSlotEdit) -> PKDrawing? {
        let prior = canvas.drawing
        guard prior == observedDrawing else { return nil }
        var native = prior.strokes
        let world = next.strokes
        guard edit.fits(from: native.count, to: world.count) else { return nil }
        let translation = CGAffineTransform(translationX: inkOrigin.x, y: inkOrigin.y)
        switch edit {
        case .replace(let slots):
            let patches = PKDrawing(strokes: slots.map { world[$0] }).transformed(using: translation).strokes
            guard patches.count == slots.count else { return nil }
            for (slot, patch) in zip(slots, patches) { native[slot] = patch }
        case .remove(let slots):
            // Compact once even when thousands of disjoint slots were selected.
            native = native.enumerated().compactMap { slots.contains($0.offset) ? nil : $0.element }
        case .append(let count):
            let patches = PKDrawing(strokes: Array(world.suffix(count))).transformed(using: translation).strokes
            guard patches.count == count else { return nil }
            native.append(contentsOf: patches)
        }
        return PKDrawing(strokes: native)
    }

    private func installNative(_ source: PKDrawing, appearanceOnly: Bool = false) {
        let wasAdapted = !originalInk.isEmpty
        let display = displayDrawing(source)
        if appearanceOnly && !wasAdapted && originalInk.isEmpty { return }
        if !appearanceOnly { nativeContact = nil }
        publishNative(display.transformed(using: CGAffineTransform(translationX: inkOrigin.x, y: inkOrigin.y)))
    }

    private func publishNative(_ native: PKDrawing) {
        let wasApplying = applyingInkAppearance
        applyingInkAppearance = true
        defer { applyingInkAppearance = wasApplying }
        let registrar = canvas.undoManager
        registrar?.disableUndoRegistration()
        defer { registrar?.enableUndoRegistration() }
        canvas.drawing = native
        observedDrawing = canvas.drawing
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
                           slotEdit: InkSlotEdit? = nil, previousDrawing: PKDrawing? = nil) {
        // A synchronous edit may already own its exact canonical before-value.
        // Undo/redo omit it and capture whatever is live when replay begins.
        let previous = previousDrawing ?? drawing
        let previousSheets = pages
        if let restoringSheets, pages != restoringSheets {
            pages = restoringSheets
            constrainPages()
        }
        install(next, slotEdit: slotEdit)
        promoteReserveIfNeeded()
        inkSelection = nil
        history.registerUndo(withTarget: self) { target in
            target.commitInk(previous, restoringSheets: previousSheets)
        }
        changed()
        updateHistory()
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        captureNativeChanges()
        usingTool = true
        settlingTool = false
        inkControls.updateBusy(inkBusy)
        toolSequence &+= 1
        nativeContact = nil
        contactCount = canvasView.drawing.strokes.count
        if pages != nil {
            lastPageStrokeCount = contactCount
            if showPageTools && (instrument == .pen || instrument == .marker) { showPageTools = false }
        }
        guard darkPaper, instrument == .pen || instrument == .marker,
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
            originalInk[AppearanceKey(stroke)] = contact.ink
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
        usingTool = false
        settlingTool = true
        inkControls.updateBusy(inkBusy)
        nativeContact?.ended = true
        captureNativeChanges()
        // PencilKit may report drawing changes on either side of tool end.
        // Never clear an active stroke, or reload a remote file during handoff.
        let token = toolSequence
        DispatchQueue.main.async { [weak self] in
            guard let self, self.toolSequence == token else { return }
            self.captureNativeChanges()
            self.settlingTool = false
            self.inkControls.updateBusy(self.inkBusy)
            if self.needsToolRefresh { self.configureTool() }
            self.synchronizeAppearance()
        }
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !applyingInkAppearance else { return }
        captureNativeChanges()
    }

    private func captureNativeChanges() {
        guard ready, !applyingInkAppearance else { return }
        if pages != nil, !usingTool, !checkingBounds { settlePageInk() }
        let priorCount = observedDrawing.strokes.count
        let modified = hasUnreportedInk
        rememberNativeInk(canvas)
        guard modified else { return }
        observedDrawing = canvas.drawing
        strokeIndex = nil
        inkSelection = nil
        shapeProposal = nil
        if voice.capturing {
            for stroke in observedDrawing.strokes.dropFirst(priorCount) { voice.wrote(stroke) }
        }
        let count = observedDrawing.strokes.count
        canvas.accessibilityValue = String(count)
        // PencilKit can change its drawing outside a regular pen/marker
        // transaction. Undo, erasing, corrections of existing paths and
        // programmatic edits belong on the full-checkpoint path.
        let mayAppend = (usingTool || settlingTool) && (instrument == .pen || instrument == .marker) &&
            count > priorCount && !history.isUndoing && !history.isRedoing
        changed(incremental: mayAppend)
        updateHistory()
    }

    private var contactCount = 0
    struct ShapeProposal {
        let shape: InkModel.Shape
        let sequence: Int
        let original: PKDrawing
    }
    private(set) var shapeProposal: ShapeProposal? {
        didSet { inkControls.updateShape(shapeProposal != nil) }
    }

    private func proposeShape(_ shape: InkModel.Shape) {
        let sequence = toolSequence
        let count = contactCount
        DispatchQueue.main.async { [weak self] in
            guard let self, sequence == self.toolSequence, !self.usingTool,
                  self.canvas.drawing.strokes.count == count + 1 else { return }
            self.captureNativeChanges()
            self.shapeProposal = ShapeProposal(shape: shape, sequence: sequence, original: self.canvas.drawing)
        }
    }

    func applyShape() {
        defer { shapeProposal = nil }
        guard let proposal = shapeProposal, toolSequence == proposal.sequence, !inkBusy,
              proposal.original == canvas.drawing else { return }
        var result = drawing
        guard let old = result.strokes.last, let first = old.path.first else { return }
        let vertices = proposal.shape.vertices
        let controls = vertices.flatMap { [$0, $0, $0] }.enumerated().map { index, point in
            PKStrokePoint(location: point, timeOffset: Double(index) * 0.005,
                          size: first.size, opacity: first.opacity, force: first.force,
                          azimuth: first.azimuth, altitude: first.altitude)
        }
        let path = PKStrokePath(controlPoints: controls, creationDate: old.path.creationDate)
        result.strokes[result.strokes.count - 1] = PKStroke(ink: old.ink, path: path, transform: .identity,
                                                            mask: nil, randomSeed: old.randomSeed)
        replaceInk(result)
    }

    private var historyLayoutBarrier: CanvasInkControlState.HistoryBarrier? {
        if committingNotebookEdit { return .transaction }
        if zoomingBoard { return .zoom }
        if moving != nil || transformSource != nil { return .object }
        return nil
    }

    private func refreshHistoryLayoutEdge() { inkControls.updateLayoutBarrier(historyLayoutBarrier) }

    // Refuse a transiently unsafe history request before UndoManager pops the
    // inverse. Finishing typing still checkpoints the IME exactly as before.
    private func prepareHistoryNavigation() -> Bool {
        guard CanvasInkControlState.HistoryBarrier.current(ink: inkBusy, recording: voice.locked,
                                                           layout: historyLayoutBarrier) == nil else { return false }
        finishCanvasText()
        captureNativeChanges()
        guard !hasUnreportedInk else { return false }
        inkSelection = nil
        return true
    }

    func undo() {
        guard prepareHistoryNavigation() else { return }
        history.undo(); updateHistory()
    }
    func redo() {
        guard prepareHistoryNavigation() else { return }
        history.redo(); updateHistory()
    }

    @objc private func historyEvent() { updateHistory() }

    func updateHistory() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let undo = self.history.canUndo || self.inlineText?.hasChanges == true
            let redo = self.history.canRedo && self.inlineText?.hasChanges != true
            self.inkControls.updateHistory(undo: undo, redo: redo)
        }
    }

    let tutorGhost = TutorGhost()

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
        positionObjects()
        measureViewportChange()
        requestViewportCheckpointFromDelegate()
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        guard !applyingViewport, Board.magnification.contains(scrollView.zoomScale) else { return }
        measureViewportChange()
        trace.zoom = canvas.zoomScale
        let percent = Int((scrollView.zoomScale * 100).rounded())
        if percent != zoomPercent { zoomPercent = percent }
        positionObjects()
        requestViewportCheckpointFromDelegate()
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
    }

    private static let blockIndexThreshold = 32

    private func movingIndex(for id: String) -> Int? {
        guard blocks.count >= Self.blockIndexThreshold else { return blocks.firstIndex { $0.id == id } }
        if let slot = movingSlot, slot.id == id {
            guard let i = slot.index else { return nil }
            if blocks.indices.contains(i), blocks[i].id == id { return i }
        }
        let i = blocks.firstIndex { $0.id == id }
        movingSlot = (id, i)
        return i
    }

    // Match displayedBlocks.first without copying all blocks to append a live draft.
    func dragOriginal(for id: String) -> BoardBlock? {
        if let i = movingIndex(for: id) { return blocks[i] }
        return recordingDraft?.id == id ? recordingDraft : nil
    }

    private func candidates(in rect: CGRect, includeMoving: Bool = false) -> [(Int, BoardBlock)] {
        // Keep a linear fast path for the typical small board. A drag changes
        // only its preview, never the index of committed world coordinates.
        if blockIndex == nil, blocks.count >= Self.blockIndexThreshold {
            blockIndex = CanvasSpatialIndex(blocks.map(\.canvasBounds))
        }
        var indices = blockIndex?.candidates(in: rect) ?? Array(blocks.indices)
        if includeMoving, blockIndex != nil, let moving, moving.id != recordingDraft?.id,
           let index = movingIndex(for: moving.id), !indices.contains(index) {
            indices.append(index)
        }
        if let questionMatches {
            indices.removeAll { questionCards[blocks[$0].id] != nil && !questionMatches.contains(blocks[$0].id) }
        }
        var result = indices.map { ($0, blocks[$0]) }
        if let recordingDraft { result.append((blocks.count, recordingDraft)) }
        return result
    }

    private func positionObjects() {
        guard !applyingViewport, Board.magnification.contains(canvas.zoomScale),
              canvas.bounds.midX.isFinite, canvas.bounds.midY.isFinite else { return }
        constrainPages()
        alignInkSurface()
        if let surface = activeSurface,
           surface.id != selected || instrument != .move || (activeBlock?.kind != .video && activeBlock?.exerciseCode == nil) {
            stopSurface()
        }
        background.position(canvas, offset: worldOffset)
        tutorGhost.position(in:self)
        viewportChanges.send()
        positionCanvasText()
        guard !blocks.isEmpty || recordingDraft != nil else { return }
        let z = canvas.zoomScale
        let screen = visible
        let viewport = screen.insetBy(dx: -120/z, dy: -120/z)
        let visibleItems = candidates(in: viewport, includeMoving: true)
        let ids = Set(visibleItems.map { $0.1.id })
        for id in Set(hosts.keys).union(pdfPages.mountedIDs) where !ids.contains(id) { unload(id) }
        for (depth, item) in visibleItems {
            if item.pdfSizes != nil {
                pdfPages.position(item, in: viewport, screen: screen, depth: CGFloat(depth),
                                  canvas: canvas, offset: worldOffset, objects: objects, view: view,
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
            layer.isHidden = item.id == editingGraphID || item.id == inlineText?.seed.id
            layer.layer.zPosition = CGFloat(depth)
            // The SwiftUI root still describes the committed block during a
            // gesture. Scale that view without clipping it to a new layout.
            layer.bounds = CGRect(origin: .zero, size: item.frame.size)
            layer.center = CGPoint(x: rect.midX * z - worldOffset.x, y: rect.midY * z - worldOffset.y)
            layer.transform = CGAffineTransform(rotationAngle: current.rotation)
                .scaledBy(x: z * rect.width / item.frame.width, y: z * rect.height / item.frame.height)
            if questionCards[item.id] != nil { positionQuestionButton(item.id, layer: layer, depth: depth) }
            if item.id != inlineText?.seed.id && (item.kind == .video || item.exerciseCode != nil) && item.id == selected && instrument == .move {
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
        questionButtons.removeValue(forKey: id)?.removeFromSuperview()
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
        positionObjects()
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
        return CGPoint(x: location.x / canvas.zoomScale - inkOrigin.x, y: location.y / canvas.zoomScale - inkOrigin.y)
    }
    func hit(_ p: CGPoint, reading: Bool = false) -> BoardBlock? {
        resolveHit(p, reading: reading) { item, _ in item }
    }

    /// The dwell offer needs the row of the page under the viewport centre,
    /// not necessarily the stored reading page. Use the same strip that hit it.
    func readingHit(_ p: CGPoint) -> (file: BoardBlock, focusFrame: CGRect)? {
        resolveHit(p, reading: true) { item, strip in
            (item, strip?.row(at: item.page) ?? item.frame)
        }
    }

    private func resolveHit<Result>(_ p: CGPoint, reading: Bool,
                                    result: (BoardBlock, PDFPageStrip?) -> Result) -> Result? {
        let contact = CGRect(origin: p, size: .zero).insetBy(dx: -0.001, dy: -0.001)
        for (_, candidate) in candidates(in: contact).reversed() {
            var item = candidate
            if item.pdfSizes != nil {
                let layout = pdfPages.strip(for: item)
                let local = p.applying(item.worldToPDF)
                guard let page = reading ? layout.readingPage(at: local) : layout.hit(local) else { continue }
                item.page = page
                return result(item, layout)
            }
            let delta = CGPoint(x: p.x - item.frame.midX, y: p.y - item.frame.midY)
                .applying(CGAffineTransform(rotationAngle: -item.rotation))
            if abs(delta.x) <= item.frame.width / 2 && abs(delta.y) <= item.frame.height / 2 { return result(item, nil) }
        }
        return nil
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // PencilKit installs its own tap recognizers on the scroll content.
        // Let the text tool observe a single tap even if one of them wins.
        if g === typeTap || other === typeTap {
            let peer = g === typeTap ? other : g
            if peer is UITapGestureRecognizer, let host = peer.view,
               host === canvas || host.isDescendant(of: canvas) { return true }
        }
        return g === trace || other === trace || g === pinch || other === pinch
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if (gestureRecognizer === pinch || gestureRecognizer === turn) && trace.pencilInContact { return false }
        if gestureRecognizer === turn { return !zoomingBoard && (transformSource != nil || target(for: turn) != nil) }
        if gestureRecognizer === drag {
            guard inlineText == nil, !zoomingBoard, transformSource == nil, let item = hit(point(drag)), !item.continuousPDF,
                  item.recording?.locked != true, questionCards[item.id]?.locked != true else { return false }
            return instrument == .move || (item.kind == .recording && !fingerDrawing)
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if let editor = inlineText?.editor, let v = touch.view, v === editor || v.isDescendant(of: editor) {
            return gestureRecognizer === pinch // UIKit owns selection; two fingers may still zoom the paper.
        }
        if gestureRecognizer === typeTap {
            guard ready, instrument == .text, let hit = touch.view else { return false }
            // With native drawing disabled PencilKit may pass through an
            // empty sheet to the controller. Never intercept editor controls.
            return hit === view || hit === canvas || hit.isDescendant(of: canvas)
        }
        if gestureRecognizer === trace {
            if let hit = touch.view, questionButtons.values.contains(where: { hit === $0 || hit.isDescendant(of: $0) }) { return false }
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
        guard ready, !inkBusy, !zoomingBoard, transformSource == nil else { return }
        canvas.isRulerActive.toggle()
        if canvas.isRulerActive && (instrument == .move || instrument == .text || instrument == .lasso) {
            instrument = .pen
        }
        configureTool()
        UIAccessibility.post(notification: .announcement, argument: canvas.isRulerActive
            ? String(localized: "直尺已打开") : String(localized: "直尺已关闭"))
    }

    @objc private func tap(_ gesture: UITapGestureRecognizer) {
        finishCanvasText()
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
        if gesture === typeTap {
            guard ready, instrument == .text, !zoomingBoard, !canvas.isDragging else { return }
            if store.practiceLayout { textPoint = position }
            else { beginCanvasText(at: position, afterViewUpdate: true) }
            return
        }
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
    private func cancelDraggingForPinch() {
        // A staggered pinch may have started a one-finger drag preview. Drop
        // that preview before either the board or the selected object takes over.
        if drag.state == .began || drag.state == .changed {
            drag.isEnabled = false
            drag.isEnabled = true
        }
        if moving != nil { moving = nil; positionObjects() }
    }

    @objc func dragBlock(_ gesture: UIPanGestureRecognizer) {
        guard !zoomingBoard, transformSource == nil else { return }
        switch gesture.state {
        case .began:
            moving = hit(point(gesture))
            if moving?.recording?.locked == true { moving = nil }
            // Selection-backed objects wait until a completed drag; a second
            // finger may still turn the preview into navigation. Preserve the
            // original early selection for media and other specialised objects.
            if moving.map({ !requiresTransformSelection($0) }) ?? true { selected = moving?.id }
        case .changed:
            guard let id = moving?.id, let original = dragOriginal(for: id) else { return }
            let delta = gesture.translation(in: view)
            moving?.frame = original.frame.offsetBy(dx: delta.x / canvas.zoomScale, dy: delta.y / canvas.zoomScale)
            meter.tick(lowPower: lowPower, action: .pan)
            positionObjects()
        case .ended:
            if let moved = moving {
                moving = nil
                commitTransform(moved)
            }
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
            // A late gesture is never an insertion. A deleted target may be
            // gone by the time UIKit delivers the final drag/rotation event.
            guard blocks.contains(where: { $0.id == result.id }) else { positionObjects(); return }
            apply(result, centerNew: false)
        }
    }

    /// For a new placement, membership (not the selected ID) acknowledges that the canvas accepted it.
    /// A rejected edit must never consume the caller's ready-to-place preview.
    func placeStagedBlock(_ block: BoardBlock, centerNew: Bool) -> Bool {
        apply(block, centerNew: centerNew)
        // New objects are normally appended. Keep the general membership check for other layouts.
        guard blocks.last?.id == block.id || blocks.contains(where: { $0.id == block.id }) else {
            if issue == nil {
                issue = block.kind == .pdf
                    ? String(localized: "PDF 还未放入笔记。请完成当前操作后再试。")
                    : String(localized: "内容还未放入笔记。请完成当前操作后再试。")
            }
            return false
        }
        return true
    }

    func apply(_ incoming: BoardBlock, centerNew: Bool = true) {
        if let focus, incoming.id != focus.id,
           focus.original.blocks.contains(where: { $0.id == incoming.id }) { return }
        if incoming.supportsMarkup {
            guard !inkBusy else { return }
            captureNativeChanges()
        }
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
        if let pages { block = pages.fitted(block) }
        guard block.valid else { issue = "内容超过画板支持的范围"; return }
        if block.continuousPDF, let current = existing, current.mode == block.mode,
           current.frame == block.frame, current.page != block.page,
           let index = blocks.firstIndex(where: { $0.id == block.id }) {
            // Navigation doesn't move any ink or consume undo history in a continuous layout.
            blocks[index].page = block.page
            changed(navigation: true)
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
                    let above = Documents.blocksAbove(old.id, in: blocks)
                    try Documents.collectPageInk(&old, drawing: &drawing, above: above)
                    block.markupInk = old.markupInk
                    try Documents.restorePageInk(&block, drawing: &drawing)
                    let navigation = current.page != incoming.page && current.mode == incoming.mode
                        && current.data == incoming.data && current.rotation == incoming.rotation
                    change(block.id, to: block, drawing: drawing, navigation: navigation)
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
        guard !inkBusy else { throw CocoaError(.userCancelled) }
        captureNativeChanges()
        var current = input
        var drawing = self.drawing
        let above = Documents.blocksAbove(current.id, in: blocks)
        try Documents.collectPageInk(&current, drawing: &drawing, above: above)
        readerSnapshot = current
        readerLiveSource = blocks.first { $0.id == input.id }
        readerContentRevision = contentRevision
        return current
    }

    /// Prepare just this page's annotations without publishing an undoable edit.
    /// Commit its actual page and position alongside the ink.
    func commitReaderMarkup(from page: BoardBlock, ink: Data?) throws {
        guard ready, !committingNotebookEdit, !typingOnCanvas, !inkBusy, !hasUnreportedInk,
              readerContentRevision == contentRevision, let source = readerLiveSource,
              source.id == page.id, source.kind == page.kind, source.supportsMarkup,
              source.data == page.data, source.text == page.text,
              (0..<Documents.pageCount(source)).contains(page.page),
              let readerSnapshot, readerSnapshot.id == page.id,
              readerSnapshot.markupInk?[page.page] == page.markupInk?[page.page],
              let current = blocks.first(where: { $0.id == source.id }), current == source
        else { throw ReaderMarkupCommitError.stale }

        var pageState = current
        var detached = drawing
        let above = Documents.blocksAbove(current.id, in: blocks)
        try Documents.collectPageInk(&pageState, drawing: &detached, above: above)
        pageState.page = page.page
        pageState.mode = page.mode
        if pageState.kind == .pdf {
            if current.mode != page.mode { pageState.rotation = 0 }
            pageState.updatePDFFrame()
        }
        if let pages { pageState = pages.fitted(pageState) }

        var replacement = pageState
        var nextDrawing = detached
        replacement.setReaderMarkup(ink, at: page.page)
        try Documents.restorePageInk(&replacement, drawing: &nextDrawing)
        guard replacement.valid else { throw DocumentError.invalid }

        // Stage the undo baseline on the destination page without changing
        // history or moving the canvas until the checkpoint has succeeded.
        let navigates = current.page != page.page && current.mode == page.mode
        let continuous = navigates && current.continuousPDF && current.frame == replacement.frame
        var anchored = pageState
        var anchoredDrawing = detached
        if navigates && !continuous {
            try Documents.restorePageInk(&anchored, drawing: &anchoredDrawing)
            guard anchored.valid else { throw DocumentError.invalid }
        }

        var snapshot = scene
        guard let slot = snapshot.blocks.firstIndex(where: { $0.id == source.id }),
              let liveSlot = blocks.firstIndex(where: { $0.id == source.id }),
              snapshot.blocks[slot] == source else { throw ReaderMarkupCommitError.stale }
        snapshot.blocks[slot] = replacement
        snapshot.drawing = focus?.merging(nextDrawing) ?? nextDrawing
        let destination = replacement.pdfSizes.map { _ in
            FilePanelLayout.destination(item: replacement, viewport: canvas.bounds.size)
        }
        if let destination {
            snapshot.zoom = min(Board.magnification.upperBound, max(canvas.minimumZoomScale, destination.scale))
            snapshot.center = destination.center
        }

        // The synchronous checkpoint shares the serial writer and journal CAS
        // with ordinary Save. No canvas or reader edit can escape a rejected write.
        let checkpoint: NotebookChangeSet.Commit
        do { checkpoint = try writeCheckpoint(snapshot, scope: .all) }
        catch { throw ReaderMarkupCommitError.write(SaveFailure(error)) }
        if continuous {
            // As with normal PDF scrolling, this changes position, not undo.
            blocks[liveSlot].page = page.page
            changed(navigation: true)
        } else if navigates {
            change(source.id, to: anchored, drawing: anchoredDrawing, navigation: true, inlineCheckpoint: false, fitOnPage: false)
        }
        change(source.id, to: replacement, drawing: nextDrawing, navigation: false, inlineCheckpoint: false, fitOnPage: false)
        if let destination {
            setZoom(snapshot.zoom)
            go(to: destination.center, animated: false)
        }
        prepareSynchronousCheckpoint()
        acceptSynchronousCheckpoint(checkpoint)
        self.readerSnapshot?.page = page.page
        self.readerSnapshot?.mode = page.mode
        self.readerSnapshot?.setReaderMarkup(ink, at: page.page)
        readerLiveSource = replacement
        readerContentRevision = contentRevision
    }

    func endReading(_ input: BoardBlock) {
        guard input.supportsMarkup else { apply(input, centerNew: false); return }
        guard var before = blocks.first(where: { $0.id == input.id }) else { return }
        var current = input
        do {
            // The reader owns page-local ink. Commit navigation first so the
            // inverse of a note or markup edit always targets the visible page.
            if before.mode == input.mode, before.page != input.page {
                before.page = input.page
                apply(before, centerNew: false)
                guard let visible = blocks.first(where: { $0.id == input.id }), visible.page == input.page else { return }
                before = visible
            }
            var baseline = readerSnapshot
            baseline?.page = input.page
            if baseline != input {
                var drawing = self.drawing
                let above = Documents.blocksAbove(before.id, in: blocks)
                try Documents.collectPageInk(&before, drawing: &drawing, above: above)
                if current.kind == .pdf {
                    if current.mode != before.mode { current.rotation = 0 }
                    current.updatePDFFrame()
                }
                try Documents.restorePageInk(&current, drawing: &drawing)
                guard current.valid else { issue = "无法保存超出限制的对象"; return }
                change(current.id, to: current, drawing: drawing)
                readerSnapshot = input
            } else { current = before }
            if current.pdfSizes != nil {
                let destination = FilePanelLayout.destination(item: current, viewport: canvas.bounds.size)
                setZoom(destination.scale)
                go(to: destination.center, animated: false)
            }
        } catch { issue = error.localizedDescription }
    }

    func finishReading(_ input: BoardBlock) {
        defer {
            readerSnapshot = nil
            readerLiveSource = nil
            readerContentRevision = nil
        }
        // Closing a stale reader may apply navigation, notes and the source
        // object. It must not restore a replaced or deleted attachment.
        guard let source = readerLiveSource, source.id == input.id,
              blocks.first(where: { $0.id == source.id }) == source
        else { return }
        endReading(input)
    }

    func change(_ id: String, to incoming: BoardBlock?, drawing: PKDrawing? = nil, navigation: Bool = false, inlineCheckpoint: Bool = false) {
        change(id, to: incoming, drawing: drawing, navigation: navigation, inlineCheckpoint: inlineCheckpoint, fitOnPage: true)
    }

    private func change(_ id: String, to incoming: BoardBlock?, drawing: PKDrawing?, navigation: Bool,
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
        if let block, !block.valid { issue = "无法保存超出限制的对象"; return }
        let old = oldIndex.map { blocks[$0] }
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
        changed(navigation: navigation, scope: scope)
        updateHistory()
    }

    // During window changes the dock can outlive the drawing surface. Never
    // ask UIKit or PencilKit to render an empty or non-finite viewport.
    func tutorSnapshot() -> UIImage? {
        guard isViewLoaded, view.window != nil, canvas.zoomScale.isFinite, canvas.zoomScale > 0,
              Self.canCapture(view.bounds), Self.canCapture(visible) else { return nil }
        return snapshot()
    }

    static func canCapture(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isInfinite && rect.width > 0 && rect.height > 0 &&
            rect.minX.isFinite && rect.minY.isFinite && rect.maxX.isFinite && rect.maxY.isFinite
    }

    func snapshot() -> UIImage {
        let bounds = view.bounds
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(2, 1400 / max(1, bounds.width, bounds.height))
        return UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in
            background.drawHierarchy(in: bounds, afterScreenUpdates: true)
            // A remote assistant may receive this snapshot. Never include a recording thumbnail or title.
            let privateViews = hosts.values.compactMap { host -> UIView? in
                guard host.rootView.item.kind == .recording, let face = host.viewIfLoaded,
                      !face.isHidden else { return nil }
                return face
            }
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
            // Capture the exact display ink (including overlapping markers,
            // native masks and dark-paper substitutions) without rewriting
            // the live palette or materializing the offscreen world drawing.
            let imageInk = canvas.drawing
            let inkRect = nativeInkRect(visible)
            UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                imageInk.image(from: inkRect, scale: format.scale * canvas.zoomScale).draw(in: bounds)
            }
        }
    }

    private func changed(incremental: Bool = false, viewportOnly: Bool = false, navigation: Bool = false,
                         scope: NotebookChangeSet.Scope = .all) {
        guard ready else { return }
        if !viewportOnly && !navigation { parkedHistory = nil }
        if !viewportOnly {
            pendingScope = pendingScope.adding(scope)
            contentRevision &+= 1
            voice.invalidateInk()
        }
        if !incremental || isFocused {
            baseline = nil
            journalGeneration &+= 1
        }
        retryAttempt = 0
        if status == .saved {
            // Drop the editor-only share before evolving its copy-on-write state.
            // A visible reader can keep displaying the last saved revision.
            if offerSavedWindow != nil { NotebookWindowWorkset.shared.dropSeed(at: store.url) }
            status = .pending
        }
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

    private func saved(_ commit: NotebookChangeSet.Commit) {
        if let id = store.bookID, commit.after?.base != nil {
            // Intermediate or superseded writes intentionally have no narrow
            // scope. Only the next contiguous acknowledgment is eligible.
            let contiguous = durableChanges.last?.commit.after == commit.before
            let event = NotebookChangeSet.Commit(before: commit.before, after: commit.after,
                checkpoint: commit.checkpoint, scope: contiguous ? commit.scope : .all, center: commit.center)
            changeSequence &+= 1
            if !contiguous { durableChanges.removeAll(keepingCapacity: true) }
            durableChanges.append(NotebookChangeSet(notebookID: id, url: store.url, session: changeSession,
                sequence: changeSequence, previousCheckpoint: durableChanges.last?.commit.checkpoint,
                contentRevision: contentRevision, commit: event))
            if durableChanges.count > 32 { durableChanges.removeFirst() }
        } else { durableChanges.removeAll() }
        NotebookChangeSet.Ledger.shared.publish(durableChanges, at: store.url)
        pendingScope = .viewport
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
        saveFailure = SaveFailure(error)
        status = .failed
        // A known conflict, read-only destination or full disk requires a
        // user action. Retry transient/unclassified failures as before.
        guard saveFailure == .other, retryAttempt < 4 else { return }
        let delay = 1 << retryAttempt
        retryAttempt += 1
        pendingSave = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            self?.writeSnapshot()
        }
    }

    private(set) var lastSnapshotMS: (prepare: Double, write: Double)?

    private func writeSnapshot() {
        guard !committingNotebookEdit else { return }
        captureNativeChanges()
        // A new edit schedules its own save. Do not start a second writer.
        guard firstDirty == nil else { return }
        guard snapshotInFlight == nil else { needsSnapshot = true; return }
        let current = revision
        snapshotInFlight = current
        let destination = store
        let sequence = saveSequence
        let generation = journalGeneration
        let base = lastCheckpoint.duration(to: .now) >= .seconds(300) || isFocused ? nil : baseline
        // Do not use the old ticket if this operation replaces the checkpoint.
        // Reinstall a successful ticket only when no incompatible edit intervened.
        baseline = nil
        let prepare = BoardSignposts.begin("Prepare autosave")
        // Freeze model values on the main actor, never read a live view from
        // the writer. Focus mode still merges the original layers here.
        let zoom = canvas.zoomScale, center = boardCenter
        // A previously queued ink save can also capture an intermediate
        // viewport. Its eventual lift must compare against that last write.
        if zoomingBoard { pinchCheckpointViewport = persistenceViewport }
        let start = ProcessInfo.processInfo.systemUptime
        let content = contentRevision
        let scope = pendingScope
        let pageLayout = pages
        let viewportOnly = base?.contentRevision == content
        let native = canvas.drawing
        let deferred = !isFocused
        let origin = inkOrigin
        let palette = deferred ? originalInk : [:]
        let mayAppend = deferred && !inkBusy && !darkPaper && palette.isEmpty && nativeContact == nil
        let snapshot: Board = deferred
            ? Board(drawing: native, zoom: zoom, center: center, blocks: blocks,
                    paper: paper, pages: pages, tools: tools, inkGroups: inkGroups)
            : scene
        let preparation = ProcessInfo.processInfo.systemUptime - start
        BoardSignposts.end("Prepare autosave", prepare)
        sequence.writer.async { [weak self] in
            let interval = BoardSignposts.begin("Autosave")
            defer { BoardSignposts.end("Autosave", interval) }
            let started = ProcessInfo.processInfo.systemUptime
            let result = Result<(ticket: JournalBase?, checkpoint: Bool, change: NotebookChangeSet.Commit), Error> {
                let expected = try sequence.expected()
                if let base {
                    // A viewport save carries forward all committed suffix ink.
                    // Only skip verification when there is no pending content.
                    let suffix = viewportOnly ? base.suffix : mayAppend
                        ? BoardStore.cumulativeSuffix(native, after: base.native, keeping: base.suffix.strokes, origin: origin)
                            .map { BoardStore.InkSuffix($0) }
                        : nil
                    if let suffix {
                        let (after, committed) = try destination.saveInkSuffix(suffix, zoom: zoom, center: center,
                                                                               base: base.id, expected: expected)
                        sequence.bind(after)
                        let ticket = JournalBase(id: base.id, native: viewportOnly ? base.native : native,
                                                 suffix: committed, contentRevision: content)
                        // Only the writer has proved the full saved prefix is
                        // unchanged. Never infer append geometry from a live
                        // delegate callback or a mere difference in counts.
                        let bounds = suffix.strokes.dropFirst(base.suffix.strokes.count).map(\.renderBounds)
                        let region = NotebookChangeSet.Region.make(bounds, pages: pageLayout)
                        let delta: NotebookChangeSet.Scope = viewportOnly ? .viewport : region.map { .appendedInk($0) } ?? .all
                        return (ticket, false, .init(before: expected, after: after,
                                                    checkpoint: base.id, scope: delta, center: center))
                    }
                }
                var complete = snapshot
                if deferred {
                    complete.drawing = Self.canonicalInk(native, origin: origin, originalInk: palette)
                }
                let (id, after) = try destination.saveRevision(complete, expected: expected)
                sequence.bind(after)
                let ticket = deferred
                    ? JournalBase(id: id, native: native, suffix: .init([]), contentRevision: content) : nil
                return (ticket, true, .init(before: expected, after: after,
                                             checkpoint: id, scope: scope, center: complete.center))
            }
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            DispatchQueue.main.async { [weak self] in
                guard let self, self.snapshotInFlight == current else { return }
                if case let .success(commit) = result {
                    if commit.checkpoint {
                        self.lastSnapshotMS = (preparation * 1000, elapsed * 1000)
                        self.lastCheckpoint = .now
                    }
                    if self.journalGeneration == generation { self.baseline = commit.ticket }
                } else if case let .failure(error) = result, !(error is BoardStore.SaveConflict),
                          self.journalGeneration == generation {
                    self.baseline = base
                }
                self.snapshotInFlight = nil
                let queued = self.needsSnapshot
                self.needsSnapshot = false
                if case let .failure(error) = result, error is BoardStore.SaveConflict {
                    // Keep the live edits in memory, but never retry over the
                    // external file. Synchronous saves use the same guard.
                    self.pendingSave?.cancel()
                    self.pendingSave = nil
                    self.firstDirty = nil
                    self.endBackgroundSave()
                    self.retry(error)
                    return
                }
                if self.revision != current {
                    if self.status != .saved {
                        if self.backgroundSave != .invalid { self.expediteAutosave() }
                        else if queued { self.writeSnapshot() }
                    } else {
                        self.endBackgroundSave()
                    }
                    return
                }
                self.endBackgroundSave()
                switch result {
                case let .success(commit): self.saved(commit.change)
                case let .failure(error): self.retry(error)
                }
            }
            // Acknowledge the atomic replacement without waiting for optional
            // history bookkeeping. Keep archiving on the same serial queue.
            if case let .success(commit) = result, commit.checkpoint, let after = commit.change.after {
                try? destination.archiveAutosave(expected: after)
            }
        }
    }

    // Start at the inactive transition, before UIKit suspends the app. Unlike
    // switching notebooks, suspending does not require a synchronous success
    // veto. All durable writes still go through the same serialized writer.
    func saveForInactivity() {
        guard ready, !committingNotebookEdit else { return }
        captureNativeChanges()
        checkpointActivePinchBeforeLeaving()
        guard status != .saved else { return }
        if backgroundSave == .invalid {
            backgroundSave = UIApplication.shared.beginBackgroundTask(withName: "Save notebook") {
                // UIKit calls the expiration handler on the main thread.
                MainActor.assumeIsolated { self.endBackgroundSave() }
            }
            if backgroundSave == .invalid {
                save()
                return
            }
        }
        if snapshotInFlight != revision { expediteAutosave() }
    }

    private func expediteAutosave() {
        pendingSave?.cancel()
        pendingSave = nil
        firstDirty = nil
        writeSnapshot()
    }

    private func endBackgroundSave() {
        guard backgroundSave != .invalid else { return }
        let token = backgroundSave
        backgroundSave = .invalid
        UIApplication.shared.endBackgroundTask(token)
    }

    /// A copy gets its own notebook, never a write against the stale source
    /// receipt. Do not snapshot transient interactions or an unfinished take.
    func recoveryScene(for source: Notebook) throws -> Board {
        guard source.store.url == store.url, ready, status == .failed,
              !committingNotebookEdit, !typingOnCanvas, inlineText == nil, !voice.locked, !inkBusy,
              !hasUnreportedInk, !canvas.isDragging, !canvas.isDecelerating, !canvas.isTracking,
              !zoomingBoard, !canvas.isZooming, canvas.drawingGestureRecognizer.state == .possible,
              moving == nil, transformSource == nil, !isFocused else { throw CocoaError(.userCancelled) }
        // No editor commit, writer, receipt, or undo entry is produced here.
        return scene
    }

    func save() {
        guard ready, !committingNotebookEdit else { return }
        flushCanvasText()
        captureNativeChanges()
        checkpointActivePinchBeforeLeaving()
        guard status != .saved else { return }
        defer { endBackgroundSave() }
        prepareSynchronousCheckpoint()
        // Switch/lock remains a synchronous full checkpoint. It supersedes
        // any queued completion without allowing that completion to restore
        // its older ticket after this serial write.
        do { acceptSynchronousCheckpoint(try writeCheckpoint(scene, scope: pendingScope)) }
        catch { retry(error) }
    }

    private func prepareSynchronousCheckpoint() {
        pendingSave?.cancel()
        pendingSave = nil
        firstDirty = nil
        needsSnapshot = false
        snapshotInFlight = nil
        revision &+= 1
        journalGeneration &+= 1
        baseline = nil
    }

    private func writeCheckpoint(_ snapshot: Board, scope: NotebookChangeSet.Scope) throws -> NotebookChangeSet.Commit {
        let sequence = saveSequence, destination = store
        return try sequence.writer.sync {
            let expected = try sequence.expected()
            let (id, after) = try destination.saveRevision(snapshot, expected: expected)
            sequence.bind(after)
            return NotebookChangeSet.Commit(before: expected, after: after, checkpoint: id, scope: scope, center: snapshot.center)
        }
    }

    private func acceptSynchronousCheckpoint(_ commit: NotebookChangeSet.Commit) {
        if !isFocused {
            baseline = JournalBase(id: commit.checkpoint, native: canvas.drawing, suffix: .init([]), contentRevision: contentRevision)
        }
        lastCheckpoint = .now
        saved(commit)
        let sequence = saveSequence, destination = store
        if let after = commit.after { sequence.writer.async { try? destination.archiveAutosave(expected: after) } }
    }
}

// One assistant action can change both the object layer and PencilKit. Prepare
// the entire edit before touching either. Ordinary pencil input, typing and
// per-document navigation continue to use their existing native histories.
extension CanvasController {
    struct NotebookEditReceipt {
        let id: UUID
        let revision: Int
    }

    private struct CompoundEdit {
        let id = UUID()
        let focusID: String?
        let removed: BoardBlock?
        let index: Int?
        let added: [BoardBlock]
        let ink: [PKStroke]
        let priorStrokeCount: Int
        let oldPages: NotePages?
        let newPages: NotePages?
    }

    // Scoped to this controller's current local board, not a sync ACK.
    var lastNotebookEditIsDurable: Bool {
        guard let edit = lastNotebookEdit else { return false }
        return savedContentRevision >= edit.revision
    }

    func applyNotebookEdit(removing original: BoardBlock? = nil, adding incoming: [BoardBlock],
                           appending strokes: [PKStroke] = []) throws {
        guard ready, !committingNotebookEdit, !typingOnCanvas, !inkBusy, !hasUnreportedInk,
              !zoomingBoard, !voice.locked, moving == nil, transformSource == nil,
              !incoming.isEmpty || !strokes.isEmpty else { throw TutorError("请回到原画板再加入讲义。") }
        guard incoming.allSatisfy({ $0.valid && [.text, .sheet, .image].contains($0.kind) }) else { throw TutorError() }
        let ids = Set(incoming.map(\.id))
        let all = allBlocks
        let removedIndex = original.flatMap { blocks.firstIndex(of: $0) }
        guard original == nil || removedIndex != nil, ids.count == incoming.count,
              !all.contains(where: { ids.contains($0.id) }),
              all.count - (original == nil ? 0 : 1) + incoming.count <= store.blockLimit else { throw TutorError() }

        // Fit/promote on a private value. No reserve sheet leaks if the last
        // label or stroke is invalid. Never re-clip the user's existing ink.
        var nextPages = pages
        func promote(at y: CGFloat) {
            guard var p = nextPages, p.sheets.count < NotePages.limit,
                  p.index(y) == p.sheets.count else { return }
            let pattern = p.pattern(p.sheets.count)
            p.sheets.append(.init(pattern: pattern))
            nextPages = p
        }
        let added = try incoming.map { source -> BoardBlock in
            let block = nextPages?.fitted(source) ?? source
            guard block.valid else { throw TutorError() }
            promote(at: block.frame.midY)
            return block
        }
        let ink = try strokes.map { source -> PKStroke in
            guard !source.path.isEmpty, !source.renderBounds.isNull, !source.renderBounds.isInfinite else { throw TutorError() }
            guard let p = nextPages else { return source }
            guard let bounded = p.bounded(source), let first = bounded.path.first else { throw TutorError() }
            promote(at: first.location.applying(bounded.transform).y)
            return bounded
        }
        let count = ink.isEmpty ? 0 : canvas.drawing.strokes.count
        let edit = CompoundEdit(focusID: focus?.id, removed: original, index: removedIndex, added: added,
                                ink: ink, priorStrokeCount: count, oldPages: pages, newPages: nextPages)
        try commitNotebookEdit(edit, undoing: false)
        // Removing a focused diagram must merge the labels AND ink, not close
        // focus halfway through the edit. The parent keeps its session undo.
        if let original, focus?.id == original.id { exitFocus(editAlreadyRecorded: true) }
    }

    private func commitNotebookEdit(_ edit: CompoundEdit, undoing: Bool, expectedTail: PKDrawing? = nil) throws {
        let changesPages = edit.oldPages != edit.newPages
        guard ready, !committingNotebookEdit, !inkBusy, !hasUnreportedInk, focus?.id == edit.focusID,
              !changesPages || pages == (undoing ? edit.newPages : edit.oldPages) else { throw TutorError() }
        let ids = Set(edit.added.map(\.id))
        var next = blocks
        if undoing {
            let visible = next.filter { ids.contains($0.id) }
            guard visible == edit.added else { throw TutorError() }
            next.removeAll { ids.contains($0.id) }
            if let original = edit.removed, let index = edit.index {
                guard index <= next.count, !allBlocks.contains(where: { $0.id == original.id }) else { throw TutorError() }
                next.insert(original, at: index)
            }
        } else {
            guard !allBlocks.contains(where: { ids.contains($0.id) }) else { throw TutorError() }
            if let original = edit.removed, let index = edit.index {
                guard next.indices.contains(index), next[index] == original else { throw TutorError() }
                next.remove(at: index)
            }
            next.append(contentsOf: edit.added)
        }
        var nextInk: PKDrawing?
        if !edit.ink.isEmpty {
            var existing = drawing.strokes
            if undoing {
                guard existing.count == edit.priorStrokeCount + edit.ink.count, let expectedTail,
                      BoardStore.hasPrefix(Array(existing.suffix(edit.ink.count)), expectedTail) else { throw TutorError() }
                existing.removeLast(edit.ink.count)
            } else {
                guard existing.count == edit.priorStrokeCount else { throw TutorError() }
                existing.append(contentsOf: edit.ink)
            }
            nextInk = PKDrawing(strokes: existing)
        }

        // No await or fallible work below this line. Publish the complete
        // object list once, and schedule one autosave for the compound edit.
        committingNotebookEdit = true
        defer { committingNotebookEdit = false }
        let removed = edit.removed.map { [$0] } ?? []
        let before = undoing ? edit.added : removed
        let after = undoing ? removed : edit.added
        blockIndex = nil
        for item in before {
            unload(item.id)
            if onSavedBlocks != nil { editedBlocks.remove(item.id) }
        }
        if onSavedBlocks != nil {
            for item in after where QuestionIntake.changed(from: nil, to: item) { editedBlocks.insert(item.id) }
        }
        if let nextInk {
            let slots = edit.priorStrokeCount..<(edit.priorStrokeCount + edit.ink.count)
            install(nextInk, slotEdit: undoing ? .remove(IndexSet(integersIn: slots)) : .append(edit.ink.count))
            inkSelection = nil
        }
        let targetPages = undoing ? edit.oldPages : edit.newPages
        if changesPages { pages = targetPages }
        blocks = next
        if let selected, before.contains(where: { $0.id == selected }) { self.selected = nil }
        if pages != nil, showPageTools, !after.isEmpty { showPageTools = false }
        // Compare the canonical tail read back from PencilKit, not the input
        // stroke transform before translation to/from the scroll origin.
        let tail: PKDrawing? = (!undoing && nextInk != nil)
            ? Self.canonicalInk(PKDrawing(strokes: Array(canvas.drawing.strokes.suffix(edit.ink.count))),
                                origin: inkOrigin, originalInk: originalInk) : nil
        history.registerUndo(withTarget: self) { target in
            do { try target.commitNotebookEdit(edit, undoing: !undoing, expectedTail: tail) }
            catch { target.issue = error.localizedDescription }
        }
        changed()
        lastNotebookEdit = NotebookEditReceipt(id: edit.id, revision: contentRevision)
        positionObjects()
        updateHistory()
    }
}

extension PKStroke {
    // PencilKit preserves the creation date when a stroke is moved or archived.
    var groupKey: String { String(path.creationDate.timeIntervalSinceReferenceDate.bitPattern, radix: 16) }
}

extension CanvasController {
    var currentPaper: Paper {
        Paper(pattern: pages?.pattern(currentPage) ?? paper.pattern, tone: paper.tone)
    }

    private var topSpace: CGFloat {
        max(112, min(142, canvas.bounds.height * 0.132))
    }

    private func resizePages() {
        let old = pageViewport
        let new = canvas.bounds.size
        let scale = canvas.zoomScale
        let center = CGPoint(x: (canvas.contentOffset.x + old.width / 2) / scale,
                             y: (canvas.contentOffset.y + old.height / 2) / scale)
        let atStart = canvas.contentOffset.y <= -canvas.contentInset.top + 1
        pageViewport = new
        let fit = NotePages.fit(new)
        let adjusted = max(fit, scale / NotePages.fit(old) * fit)
        applyingViewport = true
        canvas.minimumZoomScale = fit
        applyingViewport = false
        applyZoom(adjusted, anchor: atStart ? CGPoint(x: center.x, y: 0) : center,
                  at: CGPoint(x: new.width / 2, y: atStart ? topSpace : new.height / 2))
    }

    private func constrainPages() {
        guard let pages, !applyingViewport, !canvas.bounds.isEmpty else { return }
        applyingViewport = true
        defer { applyingViewport = false }
        updateMargins()
        let inset = canvas.contentInset
        let x = min(max(-inset.left, canvas.contentOffset.x),
                    canvas.contentSize.width - canvas.bounds.width + inset.right)
        let y = max(-inset.top, min(canvas.contentOffset.y,
                                    canvas.contentSize.height - canvas.bounds.height + inset.bottom))
        let requestedOffset = CGPoint(x: x, y: y)
        if canvas.contentOffset != requestedOffset { canvas.contentOffset = requestedOffset }
        var page = pages.index(visible.midY)
        if let anchor = edgePageSelection {
            let owner = anchor.reserve ? pages.sheets.last?.id
                : (pages.sheets.indices.contains(anchor.index) ? pages.sheets[anchor.index].id : nil)
            let pixel = 1 / max(1, canvas.traitCollection.displayScale)
            if owner == anchor.id, anchor.index < pages.count,
               (!anchor.reserve || anchor.index == pages.sheets.count), canvas.bounds.size == anchor.size,
               canvas.zoomScale == anchor.zoom, abs(canvas.contentOffset.y - anchor.y) <= pixel,
               visible.intersects(pages.frame(anchor.index)) {
                page = anchor.index
            } else { edgePageSelection = nil }
        }
        if currentPage != page { currentPage = page }
        // UIScrollView may align the requested offset to display pixels. Keep
        // the cache and both masks in the same viewport as the visible paper.
        let clip = PageClip(rows: pages.visible(visible), zoom: canvas.zoomScale, offset: canvas.contentOffset)
        // Layout, selection and scroll callbacks can repeat the exact same viewport.
        // Always constrain scrolling and publish the current page before considering reuse.
        if clip == appliedPageClip, canvas.layer.mask === paperMask, objects.layer.mask === objectMask,
           paperMask.frame == canvas.bounds, objectMask.frame == objects.bounds,
           paperMask.path != nil, objectMask.path != nil { return }
        let shape = CGMutablePath()
        for i in clip.rows {
            shape.addRect(pages.frame(i).applying(CGAffineTransform(scaleX: clip.zoom, y: clip.zoom))
                .offsetBy(dx: -clip.offset.x, dy: -clip.offset.y))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        paperMask.frame = canvas.bounds
        objectMask.frame = objects.bounds
        paperMask.path = shape
        objectMask.path = shape
        if canvas.layer.mask !== paperMask { canvas.layer.mask = paperMask }
        if objects.layer.mask !== objectMask { objects.layer.mask = objectMask }
        CATransaction.commit()
        appliedPageClip = clip
    }

    @discardableResult
    func showPage(_ index: Int, explicit: Bool = false) -> Bool {
        guard let pages, index >= 0, index < pages.count, !inkBusy else { return false }
        let z = canvas.zoomScale, page = pages.frame(index), half = canvas.bounds.height / 2
        var top = page.minY * z - (index == 0 ? topSpace : 72)
        if explicit, pages.index((top + half) / z) != index {
            top = page.midY * z - half
        }
        edgePageSelection = nil
        canvas.setContentOffset(CGPoint(x: canvas.contentOffset.x, y: top), animated: false)
        positionObjects()
        if currentPage != index, explicit, !canvas.bounds.isEmpty, visible.intersects(page) {
            let reserve = index == pages.sheets.count
            guard let id = reserve ? pages.sheets.last?.id : pages.sheets[index].id else { return false }
            edgePageSelection = .init(index: index, id: id, reserve: reserve, y: canvas.contentOffset.y,
                                      zoom: z, size: canvas.bounds.size)
            currentPage = index
        }
        return currentPage == index
    }

    enum PageListAction {
        case insertAfter(UUID?) // nil means the current page, including the trailing writing surface
        case move(UUID, by: Int, across: UUID)
        case delete(UUID)

        func indices(in sheets: [NotePages.Sheet], current: Int) -> (source: Int, target: Int)? {
            guard !sheets.isEmpty else { return nil }
            switch self {
            case let .insertAfter(id):
                guard sheets.count < NotePages.limit else { return nil }
                let source: Int
                if let id {
                    guard let i = sheets.firstIndex(where: { $0.id == id }) else { return nil }
                    source = i
                } else {
                    source = min(max(0, current), sheets.count - 1)
                }
                return (source, source + 1)
            case let .move(id, delta, adjacent):
                guard delta == -1 || delta == 1, let i = sheets.firstIndex(where: { $0.id == id }),
                      sheets.indices.contains(i + delta), sheets[i + delta].id == adjacent else { return nil }
                return (i, i + delta)
            case let .delete(id):
                guard sheets.count > 1, let i = sheets.firstIndex(where: { $0.id == id }) else { return nil }
                return (i, min(i, sheets.count - 2))
            }
        }
    }

    /// Resolve a menu action against today's sheets, not the SwiftUI row's old
    /// index. A refused menu action must not commit a draft or its IME composition.
    func applyPageListAction(_ action: PageListAction) -> Bool {
        guard canEditPages, !committingNotebookEdit, let before = pages else { return false }
        if case .insertAfter = action, before.sheets.count >= NotePages.limit {
            issue = String(localized: "页数或对象数量超过上限。")
            return false
        }
        if let session = inlineText {
            guard session.editor.markedTextRange == nil,
                  action.indices(in: before.sheets, current: currentPage) != nil else { return false }
            finishCanvasText()
        }
        // A completed text edit may have materialized the trailing virtual sheet.
        guard canEditPages, !committingNotebookEdit, let pages,
              let (source, target) = action.indices(in: pages.sheets, current: currentPage) else { return false }
        var sheets = pages.sheets
        switch action {
        case .insertAfter: sheets.insert(.init(pattern: sheets[source].pattern), at: target)
        case .move: sheets.swapAt(source, target)
        case .delete: sheets.remove(at: source)
        }
        // commitPages checks again after native ink capture and creates one undo transaction.
        return commitPages(sheets, focus: target, additions: [], replacing: pages, explicitFocus: true)
    }

    func fitPages() {
        guard pages != nil else { setZoom(1); return }
        let index = currentPage
        setZoom(NotePages.fit(canvas.bounds.size))
        showPage(index)
    }

    private func promoteReserve() {
        guard var next = pages, next.sheets.count < NotePages.limit else { return }
        next.sheets.append(.init(pattern: next.pattern(next.sheets.count)))
        pages = next
        constrainPages()
        changed()
    }

    private func promoteReserveIfNeeded() {
        guard let pages, pages.count > pages.sheets.count else { return }
        let spare = pages.frame(pages.sheets.count)
        if canvas.drawing.strokes.contains(where: { spare.intersects($0.renderBounds) }) { promoteReserve() }
    }

    private func settlePageInk() {
        guard let pages else { return }
        let first = lastPageStrokeCount ?? observedDrawing.strokes.count
        let incoming = canvas.drawing.strokes
        checkingBounds = true
        defer { checkingBounds = false }
        let hadContact = lastPageStrokeCount != nil
        lastPageStrokeCount = nil
        guard incoming.count > first else {
            // Native lasso (and native redo) may translate a stroke without
            // appending one. A virtual sheet with ink must become a real sheet.
            if hasUnreportedInk || (hadContact && instrument == .lasso) { promoteReserveIfNeeded() }
            return
        }
        // Interior strokes stay entirely on PencilKit's normal path.
        let tail = incoming.dropFirst(first)
        if tail.contains(where: { !pages.frame(pages.index($0.renderBounds.midY)).contains($0.renderBounds) }) {
            rememberNativeInk(canvas)
            let source = drawing.strokes
            let changedInk = Array(source.prefix(first)) + source.dropFirst(first).compactMap { pages.bounded($0) }
            install(PKDrawing(strokes: changedInk))
            changed()
            updateHistory()
        }
        let spare = pages.frame(pages.sheets.count)
        if canvas.drawing.strokes.dropFirst(first).contains(where: { spare.intersects($0.renderBounds) }) {
            promoteReserve()
        }
        if showPageTools { showPageTools = false }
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
        changed()
        updateHistory()
    }

    var canEditPages: Bool {
        ready && !isFocused && !inkBusy && !voice.locked && !zoomingBoard && moving == nil && transformSource == nil
    }

    private func installPages(_ state: Board, replacing previous: Board) {
        // The caller already captured the live board before its synchronous edit.
        // On undo/redo, snapshot at replay time, not when this closure is created.
        history.registerUndo(withTarget: self) { target in
            target.installPages(previous, replacing: target.scene)
        }
        lastPageStrokeCount = nil
        pages = state.pages
        inkGroups = state.inkGroups
        setContents(state.blocks, drawing: state.drawing)
        go(to: state.center, animated: false)
        showPageTools = state.drawing.strokes.isEmpty && state.blocks.isEmpty
        changed()
        updateHistory()
    }

    var canInsertPendingPDFPages: Bool { canEditPages && !typingOnCanvas && !committingNotebookEdit }

    // The unmaterialized last sheet means “after the last real sheet”.
    var pdfInsertionPage: UUID? {
        guard let sheets = pages?.sheets, !sheets.isEmpty else { return nil }
        return sheets[min(max(0, currentPage), sheets.count - 1)].id
    }

    func containsPDFInsertionPage(_ id: UUID) -> Bool {
        pages?.sheets.contains(where: { $0.id == id }) == true
    }

    @discardableResult
    func editPages(_ updated: [NotePages.Sheet], focus index: Int, additions: [BoardBlock] = []) -> Bool {
        finishCanvasText()
        guard canEditPages, let pages else { return false }
        return commitPages(updated, focus: index, additions: additions, replacing: pages)
    }

    private func commitPages(_ updated: [NotePages.Sheet], focus index: Int, additions: [BoardBlock],
                             replacing pages: NotePages, explicitFocus: Bool = false) -> Bool {
        guard !updated.isEmpty, updated.count <= NotePages.limit, blocks.count + additions.count <= 10_000,
              Set(updated.map(\.id)).count == updated.count else {
            issue = String(localized: "页数或对象数量超过上限。")
            return false
        }
        captureNativeChanges()
        // Native capture can materialize an additional sheet after the plan
        // was made. The caller must retry instead of overwriting live work.
        guard pages == self.pages, canEditPages, !hasUnreportedInk else { return false }
        let before = scene
        var next = pages.reordered(before, into: updated)
        next.blocks.append(contentsOf: additions)
        next.center.y = pages.frame(index).minY + (canvas.bounds.height / 2 - 72) / canvas.zoomScale
        installPages(next, replacing: before)
        showPage(index, explicit: explicitFocus)
        return true
    }

    @discardableResult
    func insertPages(_ files: [BoardBlock], after destination: UUID? = nil) throws -> Bool {
        guard pages != nil, canEditPages, !files.isEmpty else { throw DocumentError.invalid }
        // Inline text can materialize the virtual trailing sheet. Plan insertions
        // only after that final edit so a newly created sheet cannot be lost.
        finishCanvasText()
        guard canEditPages, let pages else { return false }
        let previousIndex: Int
        if let destination {
            guard let index = pages.sheets.firstIndex(where: { $0.id == destination }) else { return false }
            previousIndex = index
        } else {
            previousIndex = currentPage
        }
        var sheets = pages.sheets
        if sheets.count == 1, blocks.isEmpty, drawing.strokes.isEmpty { sheets.removeAll() }
        let position = min(previousIndex + 1, sheets.count)
        guard sheets.count + files.count <= NotePages.limit, blocks.count + files.count <= 10_000 else {
            throw DocumentError.large
        }
        sheets.insert(contentsOf: files.map { _ in NotePages.Sheet() }, at: position)
        var placed = files
        for i in placed.indices {
            let box = pages.frame(position + i)
            placed[i].center(at: CGPoint(x: box.midX, y: box.midY))
        }
        guard commitPages(sheets, focus: position, additions: placed, replacing: pages) else { return false }
        instrument = .pen
        return true
    }
}

// Give UIKit's text view its normal undo lookup in a responder scope that
// ends before the canvas controller's notebook history. A new inline session
// gets a new fallback manager; the view never replaces UIKit's own manager.
@MainActor private final class CanvasTypingUndoHost: UIView {
    private let sessionHistory = UndoManager()
    override var undoManager: UndoManager? { sessionHistory }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // The transparent overlay must never swallow paper or Pencil touches.
        let result = super.hitTest(point, with: event)
        return result === self ? nil : result
    }
}

// The editor stays over the same paper, not in a separate window or sheet.
// Its document-space bounds use the same world transform as BlockLayer.
@MainActor private final class CanvasTypingView: UITextView {
    var escape: (() -> Void)?
    override var keyCommands: [UIKeyCommand]? {
        let undo = UIKeyCommand(input: "z", modifierFlags: .command, action: #selector(undoTyping))
        let redo = UIKeyCommand(input: "z", modifierFlags: [.command, .shift], action: #selector(redoTyping))
        undo.wantsPriorityOverSystemBehavior = true
        redo.wantsPriorityOverSystemBehavior = true
        let escape = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(cancelTyping))
        return [undo, redo, escape] + (super.keyCommands ?? [])
    }
    @objc private func undoTyping() {
        guard isFirstResponder, markedTextRange == nil, let manager = undoManager, manager.canUndo else { return }
        manager.undo()
    }
    @objc private func redoTyping() {
        guard isFirstResponder, markedTextRange == nil, let manager = undoManager, manager.canRedo else { return }
        manager.redo()
    }
    @objc private func cancelTyping() {
        guard markedTextRange == nil else { return }
        escape?()
    }
    override func accessibilityPerformEscape() -> Bool { escape?(); return true }
}

private struct CanvasTextPromotion {
    let index: Int
    let sheet: NotePages.Sheet
}

/// A newly mounted empty field may lose native focus before the input
/// system establishes its first keyboard layout. Only one unclaimed
/// handoff is recoverable; deliberate exits do not use this permit.
struct CanvasTextFocusStartup {
    private var deadline: ContinuousClock.Instant?

    mutating func begin(at now: ContinuousClock.Instant = ContinuousClock.now) {
        // Hardware input can start without a keyboard-frame notification.
        // Bound the startup permit, not the speed of the normal first focus.
        deadline = now.advanced(by: .seconds(1))
    }

    mutating func settle() { deadline = nil }

    mutating func consumeEarlyLoss(empty: Bool, at now: ContinuousClock.Instant = ContinuousClock.now)
        -> ContinuousClock.Instant? {
        defer { settle() }
        guard empty, let deadline, now < deadline else { return nil }
        // Eligibility is measured when UIKit reports the loss. A cold keyboard
        // can keep the main queue busy past that deadline before the next turn.
        // Only this already-consumed handoff gets a separate bounded lifetime.
        return now.advanced(by: .seconds(2))
    }
}

@MainActor fileprivate final class CanvasTextResponderProbe: NSObject {
    weak var responder: UIResponder?
}

extension UIResponder {
    @objc fileprivate func milesWriteCanvasCurrentResponder(_ probe: CanvasTextResponderProbe) {
        probe.responder = self
    }
}

@MainActor private final class CanvasTextSession {
    let seed: BoardBlock
    let original: BoardBlock?
    let editor = CanvasTypingView()
    let undoHost = CanvasTypingUndoHost()
    let rich = NativeRichEditor.Coordinator(text: .constant(""))
    var draft: BoardBlock
    var checkpoint: Task<Void, Never>?
    var styledSize: CGFloat?
    var editorInk = UIColor.black
    var keyboardPadding: CGFloat = 0
    var focusStartup = CanvasTextFocusStartup()
    weak var startupWindow: UIWindow?
    var revealPending = false
    var lastSelection: NSRange?
    var seedSourceOverflows = false
    var usesSeedEditor = true
    var seedMinimumHeight: CGFloat = 0
    var promotion: CanvasTextPromotion?
    var hasChanges: Bool { draft.text != (original?.text ?? "") }
    init(_ block: BoardBlock, existing: Bool) {
        seed = block
        original = existing ? block : nil
        draft = block
    }
}

extension CanvasController {
    // Toolbar actions capture only an ID. Calling after finalizing retains
    // uncheckpointed typing and returns nil if the user erased the whole item.
    func canvasBlockForAction(_ id: String) -> BoardBlock? {
        finishCanvasText()
        return blocks.first { $0.id == id }
    }

    func beginCanvasText(at point: CGPoint, afterViewUpdate: Bool = false) {
        guard ready else { return }
        if let item = hit(point), item.kind == .text {
            beginCanvasText(item, existing: true, caretAt: point, afterViewUpdate: afterViewUpdate)
            return
        }
        let page = pages.map { $0.frame($0.index(point.y)) }
        guard page?.contains(point) != false else { return }
        guard blocks.count < 10_000 else { issue = String(localized: "页数或对象数量超过上限。"); return }
        let width = min(page?.width ?? 544, max(96, min(544, (page?.maxX ?? visible.maxX) - point.x)))
        let size = tools.textSize ?? 20
        let height = max(32, ceil(UIFont.systemFont(ofSize: size).lineHeight) + 12)
        var frame = CGRect(x: point.x - 6, y: point.y - 6, width: width, height: height)
        if let page {
            frame.origin.x = max(page.minX, min(frame.minX, page.maxX - width))
            frame.origin.y = max(page.minY, min(frame.minY, page.maxY - height))
        }
        beginCanvasText(BoardBlock(kind: .text, title: "文字", frame: frame,
                                   color: tools.textColor ?? "#282828", size: size), existing: false,
                        afterViewUpdate: afterViewUpdate)
    }

    func beginCanvasText(_ requested: BoardBlock, existing: Bool, caretAt point: CGPoint? = nil,
                         afterViewUpdate: Bool = false) {
        guard ready, !inkBusy, requested.kind == .text else { return }
        if inlineText?.seed.id == requested.id { return }
        finishCanvasText()
        guard let block = existing ? blocks.first(where: { $0.id == requested.id }) : requested,
              block.kind == .text, block.valid, questionCards[block.id] == nil else { return }
        stopSurface()
        let s = CanvasTextSession(block, existing: existing)
        s.editorInk = Self.canvasTypingInk(block.color.tutorColor ?? .black,
                                         on: paper.background.resolvedColor(with: background.paperTraits))
        let input = s.editor
        input.isOpaque = false
        input.backgroundColor = .clear
        input.isScrollEnabled = false
        input.contentInsetAdjustmentBehavior = .never
        input.textContainerInset = UIEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)
        input.textContainer.lineFragmentPadding = 0
        input.smartQuotesType = .no
        input.smartDashesType = .no
        input.smartInsertDeleteType = .no
        input.accessibilityIdentifier = "canvas-editor"
        input.accessibilityLabel = String(localized: "编辑画布文字")
        input.delegate = s.rich
        input.text = block.text
        s.rich.decorate(input, size: block.size, color: s.editorInk)
        s.styledSize = block.size
        if existing {
            // The saved height describes rendered text (a Markdown link may
            // appear as just a few characters). Let TextKit scroll the raw
            // source when it does not fit, without resizing the stored object.
            let sourceBounds = CGSize(width: block.frame.width, height: .greatestFiniteMagnitude)
            s.seedSourceOverflows = block.text.utf16.prefix(16_001).count > 16_000 ||
                input.sizeThatFits(sourceBounds).height > block.frame.height + 0.5
            s.seedMinimumHeight = ceil(UIFont.systemFont(ofSize: block.size).lineHeight) + 12
        }
        s.rich.mount(input)
        s.rich.canvasChange = { [weak self, weak s] _ in
            guard let self, let s, self.inlineText === s else { return }
            self.updateCanvasText(s)
        }
        s.rich.canvasSelection = { [weak self, weak s] in
            guard let self, let s, self.inlineText === s, s.editor.selectedRange != s.lastSelection else { return }
            s.lastSelection = s.editor.selectedRange
            self.queueCanvasCaretReveal(s)
        }
        s.rich.canvasEnd = { [weak self, weak s] in
            guard let self, let s, self.inlineText === s else { return }
            self.canvasTextFocusEnded(s)
        }
        s.rich.dismissCanvasEditor = { [weak self, weak s] in
            guard let self, let s, self.inlineText === s else { return }
            self.finishCanvasText()
        }
        input.escape = { [weak self] in self?.finishCanvasText(cancel: true) }
        inlineText = s
        nativeCanvas.textEditor = input
        typingOnCanvas = true
        s.undoHost.frame = view.bounds
        s.undoHost.bounds = view.bounds
        s.undoHost.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        s.undoHost.isOpaque = false
        s.undoHost.addSubview(input)
        view.addSubview(s.undoHost)
        positionObjects()
        view.keyboardLayoutGuide.followsUndockedKeyboard = true
        NotificationCenter.default.addObserver(self, selector: #selector(typingKeyboardChanged(_:)),
            name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
        if afterViewUpdate {
            // A SwiftUI tap arrives during an onChange update. Let that
            // transaction attach the field before asking UIKit for focus.
            DispatchQueue.main.async { [weak self, weak s, weak window = view.window] in
                guard let self, let s, self.inlineText === s else { return }
                guard let window, self.isCanvasTextWindow(window, session: s) else {
                    self.finishCanvasText(cancel: true)
                    return
                }
                if s.original == nil, self.instrument == .text { s.startupWindow = window }
                self.activateCanvasText(s, caretAt: point)
            }
        } else {
            activateCanvasText(s, caretAt: point)
        }
    }

    private func isCanvasTextWindow(_ window: UIWindow, session: CanvasTextSession) -> Bool {
        window.isKeyWindow && !window.isHidden && window.windowScene?.activationState == .foregroundActive &&
            viewIfLoaded?.window === window && viewIfLoaded?.isHidden == false &&
            session.editor.window === window && !session.editor.isHidden
    }

    private func canvasTextFocusEnded(_ s: CanvasTextSession) {
        // UIKit's delegate also reports an aborted initial keyboard attachment
        // as ordinary editing end. Keep just that empty draft through one
        // handoff, and never take focus from another control.
        let empty = s.draft.text.isEmpty && (s.editor.text ?? "").isEmpty && s.editor.markedTextRange == nil
        guard let window = s.startupWindow, let deadline = s.focusStartup.consumeEarlyLoss(empty: empty) else {
            finishCanvasText()
            return
        }
        DispatchQueue.main.async { [weak self, weak s, weak window] in
            guard let self, let s, self.inlineText === s else { return }
            guard let window, ContinuousClock.now < deadline, self.instrument == .text,
                  self.isCanvasTextWindow(window, session: s), !self.hasCompetingCanvasTextResponder(s.editor),
                  s.editor.isFirstResponder || s.editor.becomeFirstResponder() else {
                self.finishCanvasText()
                return
            }
            guard self.inlineText === s else { return }
            if UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(notification: .layoutChanged, argument: s.editor)
            }
            self.revealCanvasCaret()
        }
    }

    private func hasCompetingCanvasTextResponder(_ editor: UITextView) -> Bool {
        // A nil action target follows UIKit's real responder chain, including
        // controllers that are not in the window's UIView descendants.
        let probe = CanvasTextResponderProbe()
        UIApplication.shared.sendAction(#selector(UIResponder.milesWriteCanvasCurrentResponder(_:)),
                                        to: nil, from: probe, for: nil)
        guard let current = probe.responder, current !== editor, current.isFirstResponder else { return false }
        // PencilKit can restore focus to its own drawing surface during the
        // first keyboard attachment. Only yield that passive canvas responder.
        guard let surface = current as? UIView, surface === canvas || surface.isDescendant(of: canvas) else {
            return true
        }
        return surface is UIControl || surface is UITextInput
    }

    private func activateCanvasText(_ s: CanvasTextSession, caretAt point: CGPoint?) {
        let input = s.editor
        guard input.becomeFirstResponder() else { finishCanvasText(cancel: true); return }
        guard inlineText === s else { return }
        if s.startupWindow != nil { s.focusStartup.begin() }
        if let point {
            let boardPoint = CGPoint(x: point.x * canvas.zoomScale - worldOffset.x, y: point.y * canvas.zoomScale - worldOffset.y)
            if let caret = input.closestPosition(to: input.convert(boardPoint, from: view)) {
                input.selectedTextRange = input.textRange(from: caret, to: caret)
            }
        }
        if UIAccessibility.isVoiceOverRunning { UIAccessibility.post(notification: .layoutChanged, argument: input) }
        revealCanvasCaret()
    }

    private func positionCanvasText() {
        guard let s = inlineText else { return }
        let b = s.draft, input = s.editor, z = canvas.zoomScale
        let scrolls = s.seedSourceOverflows && s.usesSeedEditor
        let height = scrolls ? max(b.frame.height, s.seedMinimumHeight) : b.frame.height
        let dy = (height - b.frame.height) / 2
        let x = b.frame.midX - sin(b.rotation) * dy
        let y = b.frame.midY + cos(b.rotation) * dy
        // Keep the world-space top edge fixed even if a legacy block was
        // shorter than a line. Never reset TextKit selection or marked text.
        // A scrolling UITextView also uses bounds.origin as its scroll offset;
        // change only its size when the paper pans.
        let size = CGSize(width: b.frame.width, height: height)
        if input.bounds.size != size { input.bounds.size = size }
        if input.isScrollEnabled != scrolls {
            input.isScrollEnabled = scrolls
            if !scrolls { input.setContentOffset(.zero, animated: false) }
        }
        input.center = CGPoint(x: x * z - worldOffset.x, y: y * z - worldOffset.y)
        input.transform = CGAffineTransform(rotationAngle: b.rotation).scaledBy(x: z, y: z)
        // Scrolling/zooming must not rerun Markdown highlighting.
        if input.markedTextRange == nil, s.styledSize != b.size {
            s.styledSize = b.size
            s.rich.decorate(input, size: b.size, color: s.editorInk)
        }
    }

    private func updateCanvasText(_ s: CanvasTextSession) {
        let input = s.editor
        guard input.markedTextRange == nil else { return }
        let value = input.text ?? ""
        guard value != s.draft.text else { return }
        s.focusStartup.settle()
        let base = s.seed
        // A legacy imported source may exceed the interactive limit. Allow it
        // to be shortened without ever slicing its Unicode text on entry.
        let limit = max(16_000, base.text.utf16.count)
        func reject(_ message: String) {
            input.text = s.draft.text
            s.styledSize = s.draft.size
            s.rich.decorate(input, size: s.draft.size, color: s.editorInk)
            issue = message
        }
        guard value.utf16.count <= limit else { reject(String(localized: "文字超过 16000 字符")); return }
        var next = base
        if value != base.text {
            next.text = value
            next.exerciseCode = nil
            if next.title == "文字" || next.title == String(base.text.prefix(32)) {
                next.title = String(value.prefix(32))
            }
            // The old export/BlockContent and this editor keep six *document*
            // points of padding even after a paper fit. Re-measure after each
            // actual width/font change; assuming height scales would clip lines.
            func measure(_ b: BoardBlock) -> CGFloat {
                s.rich.decorate(input, size: b.size, color: s.editorInk)
                s.styledSize = b.size
                let fit = CGSize(width: b.frame.width, height: .greatestFiniteMagnitude)
                var height = input.sizeThatFits(fit).height
                // Markdown or a rendered formula can have a different height
                // from its editing source. Measure the same attributed content
                // as the committed block only when it can differ.
                if value.rangeOfCharacter(from: CharacterSet(charactersIn: "#*_~`$\\[]<>!")) != nil {
                    let label = UILabel()
                    label.numberOfLines = 0
                    label.lineBreakMode = .byWordWrapping
                    label.attributedText = TutorTextRenderer(source: value, size: b.size, color: s.editorInk).attributedText()
                    height = max(height, 12 + label.sizeThatFits(CGSize(width: max(1, b.frame.width - 12),
                                                                       height: .greatestFiniteMagnitude)).height)
                }
                return max(32, ceil(height))
            }
            let page = pages.map { $0.frame($0.index(base.frame.midY)) }
            var fits = false
            for _ in 0..<5 {
                let height = measure(next)
                guard height.isFinite, height <= 32_768 else { break }
                let oldCenter = CGPoint(x: next.frame.midX, y: next.frame.midY)
                let dy = (height - next.frame.height) / 2
                next.frame.size.height = height
                next.center(at: CGPoint(x: oldCenter.x - sin(next.rotation) * dy,
                                        y: oldCenter.y + cos(next.rotation) * dy))
                guard let pages, let page else { fits = true; break }
                next.center(at: CGPoint(x: next.frame.midX, y: min(page.maxY, max(page.minY, next.frame.midY))))
                let fitted = pages.fitted(next)
                let sameLayout = fitted.frame.width == next.frame.width && fitted.size == next.size
                next = fitted
                if sameLayout || measure(next) <= next.frame.height { fits = true; break }
            }
            guard fits else {
                reject(page == nil ? String(localized: "内容超过画板支持的范围") :
                           String(localized: "本次输入无法完整放在这一页，已保留之前的文字。请分段输入或使用无限画布。"))
                return
            }
            guard next.valid else { reject(String(localized: "内容超过画板支持的范围")); return }
        }
        s.draft = next
        s.usesSeedEditor = value == base.text
        positionCanvasText()
        queueCanvasCaretReveal(s)
        updateHistory()
        // One bounded wake per burst, not one full board mutation per key.
        if s.checkpoint == nil {
            s.checkpoint = Task { @MainActor [weak self, weak s] in
                do { try await Task.sleep(for: .milliseconds(380)) } catch { return }
                guard let self, let s, self.inlineText === s else { return }
                s.checkpoint = nil
                self.flushCanvasText()
            }
        }
    }

    private func flushCanvasText() {
        guard let s = inlineText else { return }
        // A new empty draft is never a notebook object. Blanking an existing
        // block retains its original until the user actually leaves the field.
        if s.draft.text.isEmpty { return }
        let current = blocks.first { $0.id == s.seed.id }
        if current != s.draft { applyCanvasTypingBlock(s.draft, session: s) }
    }

    func finishCanvasText(cancel: Bool = false) {
        guard let s = inlineText else { return }
        if !cancel {
            if s.editor.markedTextRange != nil { s.editor.unmarkText() }
            updateCanvasText(s)
        }
        let after: BoardBlock? = cancel || !s.hasChanges ? s.original : (s.draft.text.isEmpty ? nil : s.draft)
        inlineText = nil // clear before resignFirstResponder calls its delegate
        s.checkpoint?.cancel()
        NotificationCenter.default.removeObserver(self, name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
        view.keyboardLayoutGuide.followsUndockedKeyboard = false
        s.editor.delegate = nil
        s.editor.resignFirstResponder()
        s.editor.removeFromSuperview()
        nativeCanvas.textEditor = nil
        s.undoHost.removeFromSuperview()
        typingOnCanvas = false
        if blocks.first(where: { $0.id == s.seed.id }) != after {
            applyCanvasTypingBlock(after, session: s)
        }
        if after == nil, let promotion = s.promotion { removeTypingPageIfEmpty(promotion) }
        if after != s.original {
            let id = s.seed.id, before = s.original, promotion = s.promotion
            history.registerUndo(withTarget: self) { $0.restoreTypingEdit(id: id, block: before, page: promotion) }
        }
        positionObjects()
        updateHistory()
    }

    // Record only an append induced by this text checkpoint, not any page
    // promoted by subsequent handwriting or unrelated edits.
    private func applyCanvasTypingBlock(_ block: BoardBlock?, session: CanvasTextSession) {
        let oldCount = pages?.sheets.count
        change(session.seed.id, to: block, inlineCheckpoint: true)
        if session.promotion == nil, let oldCount, let pages,
           pages.sheets.count == oldCount + 1, let sheet = pages.sheets.last {
            session.promotion = CanvasTextPromotion(index: oldCount, sheet: sheet)
        }
    }

    private func removeTypingPageIfEmpty(_ promotion: CanvasTextPromotion) {
        guard var next = pages, next.sheets.count == promotion.index + 1, next.sheets.last == promotion.sheet,
              !inkBusy else { return }
        let rect = next.frame(promotion.index)
        // An object crossing a page boundary still counts. Include audio
        // drafts and native ink not yet delivered through the save observer.
        guard !blocks.contains(where: { rect.intersects($0.canvasBounds) }),
              recordingDraft.map({ !rect.intersects($0.canvasBounds) }) ?? true,
              !canvas.drawing.strokes.contains(where: { rect.intersects($0.renderBounds) }) else { return }
        next.sheets.removeLast()
        pages = next // the same blank surface remains available as the virtual sheet
        changed()
    }

    private func restoreTypingEdit(id: String, block: BoardBlock?, page: CanvasTextPromotion?) {
        let previous = blocks.first { $0.id == id }
        if let block, let page, var next = pages, next.sheets.count == page.index,
           next.index(block.frame.midY) == page.index {
            // Redo recreates the same automatically promoted page identity.
            next.sheets.append(page.sheet)
            pages = next
            changed()
        }
        change(id, to: block, inlineCheckpoint: true)
        if block == nil, let page { removeTypingPageIfEmpty(page) }
        history.registerUndo(withTarget: self) { $0.restoreTypingEdit(id: id, block: previous, page: page) }
        positionObjects()
        updateHistory()
    }

    static func canvasTypingInk(_ source: UIColor, on background: UIColor) -> UIColor {
        func luminance(_ color: UIColor) -> Double {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
            guard color.getRed(&r, green: &g, blue: &b, alpha: nil) else { return 0 }
            func linear(_ value: CGFloat) -> Double {
                let x = Double(value)
                return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }
        let paper = luminance(background)
        let ink = luminance(source)
        guard (max(paper, ink) + 0.05) / (min(paper, ink) + 0.05) < 4.5 else { return source }
        return (paper + 0.05) / 0.05 >= 1.05 / (paper + 0.05) ? .black : .white
    }

    private func refreshCanvasTextInk() {
        guard let s = inlineText else { return }
        let next = Self.canvasTypingInk(s.draft.color.tutorColor ?? .black,
                                      on: paper.background.resolvedColor(with: background.paperTraits))
        guard !s.editorInk.isEqual(next) else { return }
        s.editorInk = next
        s.styledSize = nil // changed appearance, not the saved color
        positionCanvasText()
    }

    static func canvasHorizontalCaretOffset(_ caret: CGRect, in viewport: CGRect) -> CGFloat {
        guard !caret.isNull, !viewport.isEmpty, viewport.width.isFinite,
              caret.minX.isFinite, caret.maxX.isFinite else { return 0 }
        let padding = min(10, viewport.width / 4)
        let left = viewport.minX + padding, right = viewport.maxX - padding
        if caret.width > right - left { return caret.midX - viewport.midX }
        if caret.minX < left { return caret.minX - left }
        if caret.maxX > right { return caret.maxX - right }
        return 0
    }

    static func canvasCaretOffset(_ caret: CGRect, in viewport: CGRect, keyboard: CGRect?, docked: Bool) -> CGFloat {
        guard caret.minY.isFinite, caret.maxY.isFinite, viewport.height.isFinite,
              !caret.isNull, !viewport.isNull, !viewport.isEmpty else { return 0 }
        func offset(top: CGFloat, bottom: CGFloat) -> CGFloat? {
            guard bottom > top else { return nil }
            let padding = min(10, (bottom - top) / 4)
            let upper = top + padding
            let lower = bottom - padding
            if caret.height > lower - upper { return caret.midY - (upper + lower) / 2 }
            if caret.minY < upper { return caret.minY - upper }
            if caret.maxY > lower { return caret.maxY - lower }
            return 0
        }
        let keyboard = keyboard.flatMap { $0.isNull || $0.isEmpty ? nil : $0 }
        if docked, let keyboard {
            return offset(top: viewport.minY, bottom: min(viewport.maxY, keyboard.minY)) ?? 0
        }
        let ordinary = offset(top: viewport.minY, bottom: viewport.maxY) ?? 0
        // The viewport edges apply even with a hardware keyboard. A floating
        // keyboard only gets a vote if it overlaps the caret's projected x/y.
        let projected = caret.offsetBy(dx: 0, dy: -ordinary)
        guard let keyboard, projected.maxX > keyboard.minX, projected.minX < keyboard.maxX,
              projected.maxY + 10 > keyboard.minY, projected.minY < keyboard.maxY else { return ordinary }
        let above = offset(top: viewport.minY, bottom: min(viewport.maxY, keyboard.minY))
        let below = offset(top: max(viewport.minY, keyboard.maxY), bottom: viewport.maxY)
        if let above, let below { return abs(above) <= abs(below) ? above : below }
        return above ?? below ?? ordinary
    }

    @objc private func typingKeyboardChanged(_ note: Notification) {
        guard let s = inlineText, s.editor.isFirstResponder else { return }
        if let screen = s.editor.window?.windowScene?.screen,
           let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue {
            let keyboard = view.convert(frame.cgRectValue, from: screen.coordinateSpace).intersection(view.bounds)
            if !keyboard.isNull, keyboard.height > view.safeAreaInsets.bottom + 8 { s.focusStartup.settle() }
        }
        queueCanvasCaretReveal(s)
    }

    private func queueCanvasCaretReveal(_ s: CanvasTextSession) {
        guard !s.revealPending else { return }
        s.revealPending = true
        // Let UIKit finish updating the selection/caret layout after paste.
        DispatchQueue.main.async { [weak self, weak s] in
            guard let self, let s, self.inlineText === s else { return }
            s.revealPending = false
            self.revealCanvasCaret()
        }
    }

    private func revealCanvasCaret() {
        guard let s = inlineText, s.editor.isFirstResponder,
              s.editor.markedTextRange == nil, let range = s.editor.selectedTextRange else { return }
        let kb = view.keyboardLayoutGuide.layoutFrame.intersection(view.bounds)
        let visible = !kb.isNull && kb.height > view.safeAreaInsets.bottom + 8
        let docked = visible && abs(kb.maxY - view.bounds.maxY) <= 2 &&
            kb.minX <= view.bounds.minX + view.safeAreaInsets.left + 2 &&
            kb.maxX >= view.bounds.maxX - view.safeAreaInsets.right - 2
        let padding = docked ? kb.height + 10 : 0
        if s.keyboardPadding != padding {
            s.keyboardPadding = padding
            if pages != nil { constrainPages() }
        }
        let input = s.editor
        if input.isScrollEnabled {
            // The editor may just have gained its document-sized bounds.
            // Resolve the inner TextKit scroll before panning the outer canvas.
            input.layoutIfNeeded()
            UIView.performWithoutAnimation {
                input.scrollRangeToVisible(input.selectedRange)
                let insertion = input.caretRect(for: range.end)
                if Self.canCapture(insertion) { input.scrollRectToVisible(insertion, animated: false) }
            }
        }
        let caret = input.convert(input.caretRect(for: range.end), to: view)
        let viewport = view.bounds.inset(by: view.safeAreaInsets)
        let inset = canvas.adjustedContentInset
        let original = canvas.contentOffset
        let minX = -inset.left, minY = -inset.top
        let maxX = max(minX, canvas.contentSize.width + inset.right - canvas.bounds.width)
        let maxY = max(minY, canvas.contentSize.height + inset.bottom - canvas.bounds.height)
        let x = min(maxX, max(minX, original.x + Self.canvasHorizontalCaretOffset(caret, in: viewport)))
        // Evaluate a floating keyboard against the position the caret will occupy after the pan.
        let projected = caret.offsetBy(dx: original.x - x, dy: 0)
        let dy = Self.canvasCaretOffset(projected, in: viewport, keyboard: visible ? kb : nil, docked: docked)
        let y = min(maxY, max(minY, original.y + dy))
        guard x.isFinite, y.isFinite, abs(x - original.x) > 0.5 || abs(y - original.y) > 0.5 else { return }
        canvas.setContentOffset(CGPoint(x: x, y: y), animated: false)
    }
}

extension CanvasController {
    func applyTutor(_ draft: TutorDraft, count: Int) throws -> TutorReceipt {
        guard canEditPages, canvas.drawingGestureRecognizer.state == .possible else {
            throw TutorError("请先退出专注模式或结束当前笔迹操作。")
        }
        captureNativeChanges()
        let before = scene
        var updated = try draft.result(before,count:count)
        let parts = Array(draft.parts.prefix(count))
        if let b = parts.last?.bounds, !visible.intersects(b) {
            updated.center = CGPoint(x:b.midX,y:b.midY)
        } else { updated.center = before.center }
        if parts.contains(where:{ $0.step.action != .select }) { installPages(updated, replacing: before) }
        if let part = parts.last, part.step.action == .select {
            let keys = Set(part.indices.map { before.drawing.strokes[$0].groupKey })
            let ink = drawing.strokes
            let ids = IndexSet(ink.indices.filter { keys.contains(ink[$0].groupKey) })
            if !ids.isEmpty {
                instrument = .lasso
                selectedIndices = ids
                inkSelection = PKDrawing(strokes:ids.map { ink[$0] })
            }
        }
        return TutorReceipt(before:before,after:scene,parts:parts)
    }

    func undoTutor(_ receipt: TutorReceipt) throws {
        guard canEditPages, canvas.drawingGestureRecognizer.state == .possible else { throw TutorError() }
        captureNativeChanges()
        let before = scene
        let result = try receipt.restoring(before)
        installPages(result, replacing: before)
    }
}
