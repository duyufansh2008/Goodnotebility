import PencilKit
import SwiftUI

// Keep the document and Web identifiers independent of the tool names.
private extension Instrument {
    var deskLabel: LocalizedStringKey {
        switch self {
        case .move: "选择对象"
        case .lasso: "套索圈选笔迹"
        default: LocalizedStringKey(rawValue)
        }
    }
}

enum DeskPenIdentity: Equatable {
    case fountain, monoline, pencil, crayon, reed, watercolor, plain

    init(_ type: PKInkingTool.InkType) {
        if #available(iOS 26, *) {
            if type == .reed { self = .reed; return }
            if type == .watercolor { self = .watercolor; return }
        }
        switch type {
        case .fountainPen: self = .fountain
        case .monoline: self = .monoline
        case .pencil: self = .pencil
        case .crayon: self = .crayon
        default: self = .plain
        }
    }

    var label: LocalizedStringKey {
        switch self {
        case .fountain: "钢笔"
        case .monoline: "单线笔"
        case .pencil: "铅笔"
        case .crayon: "蜡笔"
        case .watercolor: "水彩"
        case .reed: "芦苇笔"
        case .plain: "笔"
        }
    }

    var compatibilitySymbol: String {
        switch self {
        case .crayon: "scribble"
        case .reed: "paintbrush.pointed"
        case .watercolor: "paintbrush"
        default: "pencil.tip"
        }
    }
}

// An old pen occupies the existing third slot only while it is the saved
// pen. Choosing a different normal brush is still an explicit choice;
// neither opening the palette nor returning from an eraser rewrites it.
struct DeskPenSlot {
    static let pencilStyle = "铅笔"
    let style: String
    let identity: DeskPenIdentity
    let compatibility: Bool

    static func usesCompatibilityStyle(_ style: String) -> Bool {
        !["毛笔", "单线", pencilStyle].contains(style)
    }

    static func third(for settings: ToolSettings) -> Self {
        let compatibility = usesCompatibilityStyle(settings.style)
        var choice = settings
        if !compatibility { choice.style = pencilStyle }
        return .init(style: choice.style, identity: DeskPenIdentity(choice.penInkType), compatibility: compatibility)
    }
}

private extension ToolSettings {
    var penLabel: LocalizedStringKey { DeskPenIdentity(penInkType).label }
}

private extension View {
    @ViewBuilder func selectionToolHelp(_ tool: Instrument) -> some View {
        if tool == .move || tool == .lasso {
            self.help(Text(tool.deskLabel))
                .accessibilityInputLabels([Text(tool.deskLabel), Text(LocalizedStringKey(tool.rawValue))])
        } else {
            self
        }
    }
}

// A single spare slot swaps the same first two existing quick colors. The
// displayed target is always the next color when the tool is already active.
// A color that can resume the pen keeps that earlier quick-button behavior.
enum DeskQuickInk {
    static func compactChoice(tool: Instrument, pinned: String, currentHex: String, toolActive: Bool) -> BrushSwatch {
        let colors = BrushSwatch.quick(tool: tool, pinned: pinned)
        let current = currentHex.lowercased()
        if !toolActive, let previous = colors.first(where: { $0.hex(for: tool) == current }) {
            return previous
        }
        return current == colors[0].hex(for: tool) ? colors[1] : colors[0]
    }
}

extension CanvasController {
    // The ordinary dock buttons and the restored third pen use one action.
    // Repeated taps on the current style open its existing parameters.
    func activateDockPen(style: String) {
        if instrument == .pen && tools.style == style {
            palette.toggle()
        } else {
            palette = false
            tools.style = style
            if instrument != .pen { instrument = .pen }
        }
    }
}

// Keep per-stroke availability local to the swatches. Replacing the dock
// or changing the active instrument during a stroke can interrupt input.
private struct QuickInkAvailability: ViewModifier {
    let ink: CanvasInkControlState
    let ready: Bool

    func body(content: Content) -> some View {
        let busy = ink.busy
        content.disabled(!ready || busy)
            .accessibilityHint(Text(verbatim: busy ? CanvasInkControlState.HistoryBarrier.ink.hint : ""))
    }
}

extension CanvasController {
    // Escape belongs to an actual selection or a selection mode. It is not
    // another shortcut for choosing the pen while writing, erasing or typing.
    var hasDeskShortcutSelection: Bool {
        selected != nil || inkSelection != nil || instrument == .move || instrument == .lasso
    }

    func cancelDeskShortcutSelection() {
        guard ready, hasDeskShortcutSelection, !typingOnCanvas, !inkBusy,
              !committingNotebookEdit, !zoomingBoard, moving == nil, transformSource == nil else { return }
        selected = nil
        inkSelection = nil
        // Keep the existing escape from the two dedicated selection modes,
        // including an empty move/lasso. A selected PDF or other object while
        // using an ink tool only needs deselection, not another tool.
        if instrument == .move || instrument == .lasso { instrument = .pen }
    }
}

extension WritingDesk {
    func closePopups() {
        board.finishCanvasText()
        board.palette = false
        filesOpen = false
    }

    func moveToolbar(to edge: ToolbarEdge) {
        closePopups()
        withAnimation(reduceMotion || lowPower ? nil : .snappy(duration: 0.32)) {
            toolbarEdge = edge
        }
    }

    func dockHandle(_ layout: DeskLayout) -> some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 15, weight: .semibold)).foregroundStyle(.secondary)
            .rotationEffect(.degrees(layout.edge.horizontal ? 90 : 0))
            .frame(width: 44, height: 44).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 5, coordinateSpace: .named("writing-desk"))
                .updating($toolbarDrag) { value, state, _ in state = value }
                .onEnded { moveToolbar(to: layout.nearest(to: $0.location)) })
            .onChange(of: toolbarDrag != nil) { _, active in if active { closePopups() } }
            .accessibilityElement()
            .accessibilityLabel(Text("移动工具栏", tableName: "Canvas"))
            .accessibilityValue(Text(layout.edge.name))
            .accessibilityHint(Text("拖到屏幕边缘，或选择停靠方向", tableName: "Canvas"))
            .accessibilityIdentifier("toolbar-handle")
            .accessibilityActions {
                ForEach(ToolbarEdge.allCases, id: \.self) { edge in
                    Button { moveToolbar(to: edge) } label: { Text(edge.name) }
                }
            }
    }

    private struct DockButtons: View {
        let source: DeskControlSource
        var body: some View { source.desk.toolButtons(step: source.layout.step, quickColors: source.layout.quickInkCount) }
    }

    @ViewBuilder func toolbar(_ source: DeskControlSource) -> some View {
        let layout = source.layout
        if let drag = toolbarDrag {
            let target = DeskLayout(safe: layout.safe, edge: layout.nearest(to: drag.location),
                                    paged: board.pages != nil, focused: board.isFocused)
            Capsule().fill(Color.accentColor.opacity(0.12))
                .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.65), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
                .frame(width: target.dock.width, height: target.dock.height)
                .position(x: target.dock.midX, y: target.dock.midY)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
        let horizontal = layout.edge.horizontal
        let stack = horizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        let translation = toolbarDrag?.translation ?? .zero
        let frame = layout.dock
        let x = min(layout.safe.maxX - frame.width / 2, max(layout.safe.minX + frame.width / 2, frame.midX + translation.width))
        let y = min(layout.safe.maxY - frame.height / 2, max(layout.safe.minY + frame.height / 2, frame.midY + translation.height))
        stack {
            dockHandle(layout)
            if layout.scrolls {
                ScrollView(horizontal ? .horizontal : .vertical) { DockButtons(source: source) }
                    .scrollIndicatorsFlash(onAppear: true)
            } else {
                DockButtons(source: source)
            }
        }
        .padding(4)
        .frame(width: frame.width, height: frame.height)
        .clipShape(Capsule())
        .deskMaterial()
        .shadow(color: .black.opacity(toolbarDrag == nil ? 0 : 0.14), radius: 10, y: 4)
        .animation(reduceMotion || lowPower ? nil : .snappy(duration: 0.2), value: board.instrument)
        .position(x: x, y: y)
        .animation(reduceMotion || lowPower ? nil : .snappy(duration: 0.28), value: toolbarDrag == nil)
    }

    var brushSlot: Int {
        switch board.instrument {
        case .pen: board.tools.style == "毛笔" ? 0 : board.tools.style == "单线" ? 1 : 2
        case .marker: 3
        case .eraser: 4
        case .text: 5
        case .lasso: 6
        case .move: 10
        }
    }

    func penButton(_ name: String, _ label: LocalizedStringKey, style: String,
                           slot: Int, step: CGFloat, compatibility: DeskPenIdentity? = nil) -> some View {
        dockButton(name, label, step, !filesOpen && brushSlot == slot, compatibility: compatibility) {
            filesOpen = false
            board.activateDockPen(style: style)
        }
        .accessibilityHint(brushSlot == slot ? Text("再次点按可调颜色、粗细与手指书写", tableName: "Canvas") : Text("选中这支笔", tableName: "Canvas"))
    }

    // Slots never move when changing tools. A color tapped while erasing
    // or selecting resumes the last pen style, just like its dock button.
    @ViewBuilder private func quickInk(count: Int, step: CGFloat) -> some View {
        if count > 0 {
            let tool: Instrument = switch board.instrument {
            case .marker: .marker
            case .text: .text
            default: .pen
            }
            if count == 1 {
                let swatch = DeskQuickInk.compactChoice(tool: tool, pinned: quickPen,
                    currentHex: board.tools.inkHex(for: tool), toolActive: board.instrument == tool)
                // This is one actual control, not a changing set of buttons.
                // Keep its accessibility identity when its next color changes.
                quickInkButton(swatch, tool: tool, step: step, compact: true)
            } else {
                ForEach(BrushSwatch.quick(tool: tool, pinned: quickPen).prefix(count), id: \.self) { swatch in
                    quickInkButton(swatch, tool: tool, step: step, compact: false)
                }
            }
        }
    }

    private func quickInkButton(_ swatch: BrushSwatch, tool: Instrument, step: CGFloat, compact: Bool) -> some View {
        let hex = swatch.hex(for: tool)
        let selected = board.instrument == tool && board.tools.inkHex(for: tool).lowercased() == hex
        let name = tool == .text ? Text("新文字", tableName: "Canvas")
            : Text(tool == .pen ? board.tools.penLabel : tool.deskLabel)
        let title = Text("\(name) · \(Text(swatch.label))", tableName: "Canvas")
        return Button {
            guard board.ready, !board.inkBusy else { return }
            filesOpen = false
            board.palette = false
            if board.instrument != tool { board.instrument = tool }
            if board.tools.inkHex(for: tool).lowercased() != hex {
                switch tool {
                case .marker: board.tools.markerColor = hex
                case .text: board.tools.textColor = hex
                default: board.tools.penColor = hex
                }
            }
        } label: {
            Group {
                if compact {
                    ViewThatFits(in: .vertical) {
                        VStack(spacing: 0) {
                            swatch.sample(for: tool, on: board.paper, selected: selected)
                            Text(swatch.label).font(.caption2).lineLimit(1)
                        }.fixedSize(horizontal: false, vertical: true)
                        Text(swatch.label).font(.caption).lineLimit(1).minimumScaleFactor(0.5)
                    }.accessibilityHidden(true)
                } else {
                    swatch.sample(for: tool, on: board.paper, selected: selected)
                }
            }
            .frame(width: toolbarEdge.horizontal ? step : 48, height: toolbarEdge.horizontal ? 48 : step)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(title).help(title)
        .accessibilityIdentifier(compact ? "desk-ink-compact" : "desk-ink-" + swatch.rawValue)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .modifier(QuickInkAvailability(ink: board.inkControls, ready: board.ready))
    }

    private var toolSeparator: some View {
        Rectangle().fill(.secondary.opacity(0.4))
            .frame(width: toolbarEdge.horizontal ? 0.5 : 24, height: toolbarEdge.horizontal ? 24 : 0.5)
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    func toolButtons(step: CGFloat, quickColors: Int) -> some View {
        let stack = toolbarEdge.horizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        let third = DeskPenSlot.third(for: board.tools)
        return stack {
            penButton("fountain", "钢笔", style: "毛笔", slot: 0, step: step)
            penButton("ballpoint", "单线笔", style: "单线", slot: 1, step: step)
            penButton("pencil", third.identity.label, style: third.style, slot: 2, step: step,
                      compatibility: third.compatibility ? third.identity : nil)
            ForEach([Instrument.marker, .eraser, .text, .lasso], id: \.self) { tool in
                dockButton(tool.web, tool.deskLabel, step, !filesOpen && tool == board.instrument) {
                    filesOpen = false
                    if tool == board.instrument {
                        if tool != .lasso { board.palette.toggle() }
                    } else { board.instrument = tool }
                }
                .selectionToolHelp(tool)
            }
            quickInk(count: quickColors, step: step)
            Button {
                closePopups()
                graphLaunch = GraphLaunch()
            } label: {
                Image(systemName:"chart.xyaxis.line").font(.system(size:21,weight:.medium))
                    .frame(width:toolbarEdge.horizontal ? step : 48,height:toolbarEdge.horizontal ? 48 : step)
                    .contentShape(Rectangle())
            }
            .overlay(alignment: toolbarEdge.horizontal ? .leading : .top) { toolSeparator }
            .accessibilityLabel("数学").accessibilityIdentifier("graph-tool").help("数学").disabled(!board.ready)
            #if DEBUG && targetEnvironment(simulator)
            .accessibilityValue(Text(verbatim: String(board.blocks.filter { $0.mathArchive != nil }.count)))
            #endif
            dockButton("file", "文件", step, filesOpen) {
                board.palette = false
                filesOpen.toggle()
            }
            RecordButton(voice: board.voice, step: step, horizontal: toolbarEdge.horizontal, closePopups: closePopups)
            dockButton("select", Instrument.move.deskLabel, step, !filesOpen && board.instrument == .move) {
                closePopups()
                board.instrument = .move
            }
            .selectionToolHelp(.move)
            .overlay(alignment: toolbarEdge.horizontal ? .leading : .top) { toolSeparator }
            dockButton("search", "画布助教", step, tutorUI.visible && !tutorUI.collapsed) {
                closePopups()
                if tutorUI.visible && !tutorUI.collapsed { collapseTutor() }
                else { showTutor(auto:false) }
            }
            dockButton("settings", "设置", step, false) { closePopups(); accountSettings = false; showSettings = true }
        }
    }

    func dockButton(_ name: String, _ label: LocalizedStringKey, _ step: CGFloat,
                            _ active: Bool, compatibility: DeskPenIdentity? = nil,
                            action: @escaping () -> Void) -> some View {
        let tool = board.instrument
        let opensPanel = name == "file" || name == "search"
        let showsInk = active && !opensPanel && (tool == .pen || tool == .marker || tool == .text)
        return Button(action: action) {
            Group {
                if let compatibility {
                    // The same 44–48 pt button and accessibility identity.
                    // An honest brush name and symbol, not the pencil asset.
                    VStack(spacing: 0) {
                        Image(systemName: compatibility.compatibilitySymbol).font(.system(size: 16))
                        Text(compatibility.label).font(.caption2).lineLimit(1).minimumScaleFactor(0.5)
                    }
                    .foregroundStyle(active ? Color(uiColor: .link) : Color.primary.opacity(0.76))
                    .frame(width: 38, height: 28)
                    .accessibilityHidden(true)
                } else {
                    ToolbarGlyph(name: name, active: active)
                }
            }
                .frame(width: toolbarEdge.horizontal ? step : 48, height: toolbarEdge.horizontal ? 48 : step)
                .overlay(alignment: .bottom) {
                    if showsInk {
                        Capsule().fill(Color(board.tools.color(tool, on: board.paper)))
                            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.28), lineWidth: 0.75))
                            .frame(width: 18, height: 4).padding(.bottom, 4)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
        }.accessibilityLabel(Text(label)).help(Text(label)).accessibilityIdentifier("tool-" + name)
            .accessibilityAddTraits(active ? .isSelected : [])
            // A moving lens inside the label can pull its accessibility hit
            // point into the next slot. Keep it decorative and only move it
            // between tools. Opening a panel doesn't change the instrument.
            .background {
                if active {
                    Group {
                        if opensPanel { Lens() }
                        else { Lens().matchedGeometryEffect(id: "tool", in: lens) }
                    }
                    .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
    }
    func pencilWheel(_ point: CGPoint, size: CGSize) -> some View {
        let p = CGPoint(x: min(size.width - 110, max(110, point.x - board.canvas.bounds.minX)),
                        y: min(size.height - 110, max(110, point.y - board.canvas.bounds.minY)))
        let items: [Instrument] = [.pen, .marker, .eraser, .lasso, .move, .text]
        return ZStack {
            Button { board.pencilMenu = nil } label: { Color.clear.contentShape(Rectangle()) }
                .accessibilityHidden(true)
            ZStack {
                Circle().fill(.clear).frame(width: 202, height: 202).deskMaterial()
                ForEach(Array(items.enumerated()), id: \.element) { i, tool in
                    let angle = CGFloat(i) * .pi / 3 - .pi / 2
                    let selected = tool == board.instrument
                    Button {
                        board.pencilMenu = nil
                        if tool == board.instrument { board.palette = tool != .move && tool != .lasso }
                        else { board.instrument = tool }
                        board.cursor.confirmShape(at: point)
                    } label: {
                        DeskIcon(tool.web).frame(width: 50, height: 50)
                            .background(selected ? Color.accentColor.opacity(0.22) : .clear, in: Circle())
                            .overlay(alignment: .topTrailing) {
                                if selected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(.primary)
                                        .background(Color(uiColor: .systemBackground), in: Circle())
                                        .accessibilityHidden(true)
                                        .allowsHitTesting(false)
                                }
                            }
                            .contentShape(Rectangle())
                    }.accessibilityLabel(Text(tool.deskLabel))
                        .selectionToolHelp(tool)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .offset(x: 69 * cos(angle), y: 69 * sin(angle))
                }
                Button { board.undo(); board.pencilMenu = nil } label: { icon("arrow.uturn.backward") }
                    .accessibilityLabel("撤销").modifier(InkHistoryAvailability(ink: board.inkControls, action: .undo))
                Button { board.pencilMenu = nil } label: { icon("xmark").deskMaterial() }
                    .accessibilityLabel("关闭").accessibilityIdentifier("pencil-wheel-close")
                    .keyboardShortcut(.cancelAction)
                    // Keep the 44pt target outside the tool slots, within the 110pt edge clearance.
                    .offset(x: 84, y: 84)
            }.buttonStyle(.plain).position(p)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { board.pencilMenu = nil }
    }
    var collapsedToolShortcuts: some View {
        ForEach(Instrument.allCases, id: \.self) { tool in
            Button(tool.deskLabel) { selectCollapsedTool(tool) }
                .keyboardShortcut(key(tool), modifiers: [])
        }
        .frame(width: 0, height: 0).clipped().opacity(0).accessibilityHidden(true).allowsHitTesting(false)
    }

    private func selectCollapsedTool(_ tool: Instrument) {
        guard permitsCollapsedTutorToolKeys, let window = board.viewIfLoaded?.window,
              board.canvas.window === window else { return }
        // Check only the window physically hosting this canvas. Never query UIApplication,
        // activate a scene, or ask a responder to surrender/become first responder.
        let presented = window.rootViewController?.presentedViewController != nil || board.presentedViewController != nil
        let active = window.isKeyWindow && !window.isHidden && window.windowScene?.activationState == .foregroundActive
        guard TutorCanvasShortcutScope.mayHandleKey(activeWindow: active, presentedSurface: presented,
                  recordingSurface: board.voice.settings || board.voice.expanded || !board.voice.error.isEmpty,
                  competingInput: Self.hasCompetingTutorKeyResponder(in: window, canvas: board.canvas)) else { return }
        board.instrument = tool
    }

    private static func hasCompetingTutorKeyResponder(in view: UIView, canvas: UIView) -> Bool {
        if view.isFirstResponder {
            if view is any UIKeyInput || view is any UITextInput { return true }
            return view !== canvas && view !== canvas.window && !view.isDescendant(of: canvas)
        }
        return view.subviews.contains { hasCompetingTutorKeyResponder(in: $0, canvas: canvas) }
    }

    var deskShortcuts: some View {
        Group {
            ForEach(Instrument.allCases, id: \.self) { tool in
                Button(tool.deskLabel) { closePopups(); board.instrument = tool }
                    .keyboardShortcut(key(tool), modifiers: [])
            }
            if imports.acceptsPaste(staged: staged) {
                Button("粘贴") { paste() }.keyboardShortcut("v", modifiers: .command)
            }
            if board.pencilMenu == nil,
               filesOpen || board.palette || staged != nil || imports.pages != nil || board.hasDeskShortcutSelection {
                Button("取消选择") {
                    guard board.pencilMenu == nil, !board.typingOnCanvas else { return }
                    if filesOpen || board.palette { closePopups() }
                    else if let staged { dismissPlacement(staged) }
                    else if let pages = imports.pages { cancelPDFPageInsertion(pages.selection.id) }
                    else { board.cancelDeskShortcutSelection() }
                }.keyboardShortcut(.escape, modifiers: [])
            }
            if staged == nil, board.instrument == .move {
                Button("上一个对象") { selectNeighbor(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
                Button("下一个对象") { selectNeighbor(1) }.keyboardShortcut(.rightArrow, modifiers: [])
                if let item = board.activeBlock {
                    Button("打开或编辑") { openBlock() }.keyboardShortcut(.return, modifiers: [])
                    Button("移除") { board.change(item.id, to: nil) }.keyboardShortcut(.delete, modifiers: [])
                }
            }
        }
        .frame(width: 0, height: 0).clipped().opacity(0).accessibilityHidden(true).allowsHitTesting(false)
    }

    private func key(_ tool: Instrument) -> KeyEquivalent {
        switch tool {
        case .pen: "p"
        case .eraser: "e"
        case .marker: "h"
        case .text: "t"
        case .lasso: "l"
        case .move: "v"
        }
    }

    private func selectNeighbor(_ offset: Int) {
        let items = board.blocks
        guard !items.isEmpty else { return }
        let index = items.firstIndex(where: { $0.id == board.selected }) ?? (offset > 0 ? -1 : 0)
        let item = items[(index + offset + items.count) % items.count]
        board.selected = item.id
        if !item.isVisible(in: board.visible) {
            board.go(to: item.focusCenter)
        }
    }
}

struct Lens: View {
    var body: some View {
        if #available(iOS 26, *) {
            Color.clear.glassEffect(.regular.tint(.blue.opacity(0.18)).interactive(), in: .capsule)
                .overlay(Capsule().strokeBorder(.white.opacity(0.72), lineWidth: 1))
                .overlay(Capsule().strokeBorder(.blue.opacity(0.18), lineWidth: 5).blur(radius: 4).clipShape(Capsule()))
        } else {
            Capsule().fill(.blue.opacity(0.18)).overlay(Capsule().stroke(.white.opacity(0.8)))
        }
    }
}
