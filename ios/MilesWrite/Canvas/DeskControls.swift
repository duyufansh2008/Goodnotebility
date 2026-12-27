import PencilKit
import SwiftUI

extension CanvasController {
    // Empty pages keep their quick actions across a failed save. Give recovery
    // the footer until a successful write releases it, without clearing that state.
    var pageFooterShowsStatus: Bool { !showPageTools || status == .failed }
}

// Keep one snapshot per layout pass. WritingDesk contains several large value
// types. Storing a copy in every child would grow the parent ZStack again.
@MainActor
final class DeskControlSource {
    let desk: WritingDesk
    let layout: DeskLayout

    init(_ desk: WritingDesk, layout: DeskLayout) {
        self.desk = desk
        self.layout = layout
    }
}

extension WritingDesk {
    var deskControls: some View {
        // Canvas coordinates span the whole window. Measure the unobscured area
        // before expanding the overlay so the controls also avoid the camera cutout.
        GeometryReader { available in
            GeometryReader { canvas in
                let window = canvas.frame(in: .global)
                let region = available.frame(in: .global)
                let edges = available.safeAreaInsets
                let insets = EdgeInsets(top: region.minY - window.minY + edges.top,
                                        leading: region.minX - window.minX + edges.leading,
                                        bottom: window.maxY - region.maxY + edges.bottom,
                                        trailing: window.maxX - region.maxX + edges.trailing)
                let layout = DeskLayout(size: canvas.size, insets: insets, edge: toolbarEdge,
                                        paged: board.pages != nil, focused: board.isFocused)
                ControlOverlay(source: DeskControlSource(self, layout: layout), size: canvas.size)
            }
            .ignoresSafeArea(.container)
        }
    }

    private var writingObscured: Bool {
        phase != .active || showLibrary || showQuestions || reading || showSettings || filesOpen ||
        account.workspaceLocked || panel != nil || sharing != nil || sheetInPlace != nil ||
        board.isFocused || board.typingOnCanvas || board.palette || !tutorUI.collapsed
    }

    // Named children keep the concrete types of closed menus out of the
    // GeometryReader hit-test path. A helper returning some View alone still
    // embeds its entire result type and storage in the surrounding builder.
    private struct ControlOverlay: View {
        let source: DeskControlSource
        let size: CGSize
        var body: some View { source.desk.controls(size: size, source: source) }
    }

    private struct PageControls: View {
        let source: DeskControlSource
        var body: some View { source.desk.noteControls(source.layout) }
    }

    private struct NavigationControls: View {
        let source: DeskControlSource
        var body: some View { source.desk.navigationControls(source.layout) }
    }

    private struct ToolDock: View {
        let source: DeskControlSource
        var body: some View { source.desk.toolbar(source) }
    }

    private struct SelectionControls: View {
        let source: DeskControlSource
        var body: some View { source.desk.contextualControls(source.layout) }
    }

    private struct TutorPanel: View {
        let source: DeskControlSource
        var body: some View { source.desk.tutor(in: source.layout) }
    }

    private func controls(size: CGSize, source: DeskControlSource) -> some View {
        let layout = source.layout
        return ZStack(alignment: .topLeading) {
            Color.clear.allowsHitTesting(false)
            if board.palette || filesOpen {
                Button(action: closePopups) { Color.clear.contentShape(Rectangle()) }.accessibilityHidden(true)
            }
            ShapeOfferControl(state: board.inkControls, size: size, apply: board.applyShape)
            // Full-screen presentation can leave the covered editor in the
            // window's accessibility tree. Remove only the editor actions,
            // keeping the tutor and inline sheet mounted with their drafts.
            if !reading && !showLibrary {
                PageControls(source: source)
                NavigationControls(source: source)
                ToolDock(source: source)
                if board.palette { PenPanel(source: source) }
                if filesOpen {
                    DocumentPanel(source: source)
                        .transition(reduceMotion || lowPower ? .identity : .scale(scale: 0.96).combined(with: .opacity))
                }
            }
            if let staged { placement(staged, size: size) }
            if let point = board.pencilMenu {
                pencilWheel(point, size: size)
            }
            if !reading && !showLibrary { SelectionControls(source: source) }
            QuestionPlaybackChoices(voice: board.voice, pages: board.pages, visible: acceptsQuestionPlayback,
                                    work: layout.work, choose: chooseQuestionPlayback) {
                if questionUI.collected == nil, let studyReturn, !editorBusy {
                    HStack(spacing: 4) {
                        switch studyReturn {
                        case .question(let id):
                            Button("返回刚才的题卡", systemImage: "arrow.uturn.backward") {
                                openFullQuestions { questionUI.resume = id; showQuestions = true; self.studyReturn = nil }
                            }
                        case .search(let resume):
                            Button("返回搜索结果", systemImage: "magnifyingglass") {
                                searchUI.resume = resume
                                panel = .search
                                self.studyReturn = nil
                            }
                        }
                        Button("关闭返回提示", systemImage: "xmark") { self.studyReturn = nil }
                            .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
                    }.buttonStyle(.bordered).padding(5).deskMaterial()
                     .frame(maxWidth: max(1, layout.workWidth - 12))
                     .position(x: layout.workCenter, y: layout.work.minY + 76)
                } else if questionUI.collected != nil, !editorBusy {
                    HStack(spacing: 6) {
                        Label("已收录", systemImage: "checkmark.circle").font(.footnote)
                        Button("查看") {
                            openFullQuestions {
                                questionUI.resume = questionUI.collected?.id
                                questionUI.collected = nil
                                showQuestions = true
                            }
                        }.frame(minHeight: 44)
                        Button("撤销") { undoSelectionCollection() }.frame(minHeight: 44).disabled(questionUI.collecting)
                        Button { questionUI.collected = nil } label: {
                            Image(systemName: "xmark").frame(width: 44, height: 44)
                        }.accessibilityLabel("关闭收录提示")
                    }.buttonStyle(.bordered).padding(4).deskMaterial()
                     .position(x: layout.work.midX, y: layout.work.minY + 76)
                }
            }
            if meter && !filesOpen && !board.palette {
                CanvasFrameBadge(meter: board.meter, zoom: board.zoomPercent)
                    .font(.caption.monospacedDigit()).padding(8).deskMaterial()
                    .position(x: layout.workCenter, y: layout.work.minY + (layout.workWidth < 780 ? 76 : 24))
                    .allowsHitTesting(false)
            }
            if tutorUI.visible { TutorPanel(source: source) }
            if board.tutorWriting.presented {
                TutorWritingControls(session:board.tutorWriting,layout:layout,lowPower:lowPower,
                    blocked:writingObscured)
            }
            if let block = sheetInPlace {
                InlineSheet(block: block, owner: inlineSheetOwnerGeneration, viewport: board.visible,
                            zoom: board.canvas.zoomScale, close: { id in
                    if sheetInPlace?.id == id { sheetInPlace = nil }
                }, commit: { original, draft, admittedOwner in
                    let current = sheetInPlace == original ? board.blocks.first(where: { $0.id == original.id }) : nil
                    let ownsEdit = panel == nil && board.inkControls.historyBarrier == nil &&
                        !board.inkBusy && !board.typingOnCanvas && !board.committingNotebookEdit
                    let decision = InlineSheetCommit.decision(original: original, draft: draft, current: current,
                        admittedOwner: admittedOwner, currentOwner: ownsEdit ? inlineSheetOwnerGeneration : nil)
                    if decision == .update { board.change(original.id, to: draft) }
                    return decision
                }).id(block.id)
            }

        }
        .coordinateSpace(name: "writing-desk")
        .buttonStyle(.plain)
    }

    @ViewBuilder private func navigationControls(_ layout: DeskLayout) -> some View {
        HStack(spacing: 8) {
            Button {
                if saveCurrentBeforeNotebookDeparture(closeMenus: closePopups) {
                    completeNotebookDeparture(to: nil)
                }
            } label: {
                DeskIcon("home", size: 20).frame(width: 44, height: 44).contentShape(Rectangle()).deskMaterial()
            }.accessibilityLabel("返回书架").accessibilityIdentifier("go-home")
            #if DEBUG && targetEnvironment(simulator)
            .accessibilityValue(Text(verbatim: book.id.uuidString))
            #endif
            boardPicker(width: layout.boardPickerWidth)
            if board.isFocused { exitFocusButton(width: layout.focusButtonWidth) }
        }
        .foregroundStyle(Color.primary).offset(x: layout.navigation.minX, y: layout.navigation.minY)
        if board.pages != nil && !board.isFocused {
            HStack(spacing: 6) {
                history(compact: true)
                Button(action: openPageThumbnails) {
                    Image(systemName: "rectangle.on.rectangle").frame(width: 44, height: 44)
                        .contentShape(Rectangle()).deskMaterial()
                }.accessibilityLabel("页面缩略图").accessibilityIdentifier("note-pages")
            }.foregroundStyle(.primary)
             .offset(x: layout.pageActions.minX, y: layout.pageActions.minY)
            if board.pageFooterShowsStatus {
                statusBar(width: min(288, max(48, layout.workWidth - 104)))
                    .position(x: layout.workCenter, y: layout.work.maxY - 24)
            }
        } else {
            history(compact: layout.compactHistory).offset(x: layout.work.minX, y: layout.work.maxY - 48)
            if layout.compactHistory {
                centerInkButton.padding(2).deskMaterial().offset(x: layout.work.minX, y: layout.work.maxY - 104)
            }
            statusBar(width: layout.footerWidth)
                .position(x: layout.footerCenter, y: layout.work.maxY - 24)
        }
    }

    private struct PenPanel: View {
        let source: DeskControlSource

        var body: some View {
            let layout = source.layout
            let width = min(228, layout.panelWidth)
            let origin = layout.panelOrigin(width: width, slot: source.desk.brushSlot)
            let bottom = layout.edge == .bottom
            BrushPalette(board: source.desk.board, finger: source.desk.$fingerDrawing, width: width)
                .frame(height: bottom ? layout.work.height : max(1, layout.work.maxY - origin.y),
                       alignment: bottom ? .bottom : .top)
                .offset(x: origin.x, y: bottom ? layout.work.minY : origin.y)
        }
    }

    private struct DocumentPanel: View {
        let source: DeskControlSource

        var body: some View {
            let layout = source.layout
            let origin = layout.panelOrigin(width: layout.panelWidth, slot: 8)
            source.desk.webFiles(source)
                .frame(height: layout.work.height, alignment: layout.edge == .top ? .top : layout.edge == .bottom ? .bottom : .center)
                .offset(x: origin.x, y: layout.work.minY)
        }
    }

    @ViewBuilder private func contextualControls(_ layout: DeskLayout) -> some View {
        if !filesOpen && !board.palette && board.pencilMenu == nil &&
            (board.requiresReadRetry || imports.pages != nil || staged != nil ||
             board.inkSelection != nil || board.activeBlock != nil) {
            if board.requiresReadRetry {
                contextualBar.frame(width: layout.workWidth)
                    .position(x: layout.workCenter, y: layout.work.midY)
            } else if let pending = imports.pages {
                pdfPageInsertionStatus(pending)
                    .frame(maxWidth: min(392, layout.workWidth))
                    .position(x: layout.workCenter, y: layout.work.maxY - 86)
            } else if staged == nil, board.instrument == .lasso, let ink = board.inkSelection {
                LassoHandle(board: board, box: ink.bounds, layout: layout) {
                    ViewThatFits {
                        lassoActions(ink, words: true).fixedSize()
                        lassoActions(ink, words: false).fixedSize()
                        ScrollView(.horizontal) { lassoActions(ink, words: false) }
                    }
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    contextualBar.fixedSize(horizontal: true, vertical: false)
                    ScrollView(.horizontal) { contextualBar }
                        .scrollBounceBehavior(.basedOnSize)
                }
                .frame(width: layout.workWidth, height: 54)
                .position(x: layout.workCenter, y: layout.work.maxY - 86)
            }
        }
    }
    func beginText(at point: CGPoint) {
        closePopups()
        board.beginCanvasText(at: point, afterViewUpdate: true)
    }

    private func exitFocusButton(width: CGFloat) -> some View {
        Button {
            closePopups()
            board.exitFocus()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "viewfinder")
                if width > 44 { Text("退出专注").lineLimit(1) }
            }
            .frame(width: width, height: 44)
            .contentShape(Capsule()).deskMaterial()
        }
        .accessibilityLabel("退出专注").accessibilityIdentifier("focus-exit")
        .confirmationDialog("退出专注模式？", isPresented: $board.confirmFocusExit, titleVisibility: .visible) {
            Button("退出专注") { board.exitFocus() }
            Button("继续专注", role: .cancel) {}
        }
    }

    private func boardPicker(width: CGFloat) -> some View {
        Menu {
            ForEach(library.books.filter { !$0.archived }) { other in
                Button {
                    let leavesNotebook = other.id != book.id || other.directory != book.directory
                    if leavesNotebook {
                        if saveCurrentBeforeNotebookDeparture(to: other) { completeNotebookDeparture(to: other) }
                    } else if !board.voice.capturing && saveCurrent() {
                        perform { try library.open(other) }
                    }
                } label: {
                    if other.id == book.id { Label(other.name, systemImage: "checkmark") }
                    else { Text(verbatim: other.name) }
                }
            }
            Divider()
            if board.pages != nil {
                Button("居中到第一笔", systemImage: "scope") { board.centerOnFirstInk(animated: !reduceMotion && !lowPower) }
            }
            Button("重命名", systemImage: "pencil") { title = book.name; rename = true }
            fileExtras
        } label: {
            HStack(spacing: 5) {
                if width >= 82 {
                    Text(verbatim: book.name).lineLimit(1).truncationMode(.middle).font(.subheadline)
                    Spacer(minLength: 0)
                }
                if width < 82 { Image(systemName: "books.vertical").font(.subheadline) }
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
            }.padding(.horizontal, width >= 100 ? 14 : 4).frame(width: width, height: 48).deskMaterial()
        }.accessibilityLabel("切换笔记本")
         .accessibilityValue(Text(verbatim: book.name)).accessibilityIdentifier("board-picker")
    }
    @ViewBuilder private var contextualBar: some View {
        if board.requiresReadRetry {
            VStack {
                Text(LocalizedStringKey(board.status.rawValue))
                Button("重新读取") { board.restore() }.buttonStyle(.borderedProminent)
                if board.status == .unreadable, book.store.hasPrevious {
                    Button("恢复上次保存的副本") { perform { try library.recoverPrevious(book) } }
                }
            }.padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        } else if let staged {
            HStack {
                Button("取消", role: .cancel) {
                    if staged.kind == .pdf { clearPDFImportOffer(staged.id) }
                    else { self.staged = nil }
                }.frame(minWidth: 44, minHeight: 44)
                Text(verbatim: staged.title).lineLimit(1).truncationMode(.middle).font(.footnote).frame(maxWidth: 120)
                Button("放在这里") {
                    var copy = staged
                    if let p = imports.point {
                        copy.center(at: CGPoint(x: board.visible.minX + p.x / board.canvas.zoomScale,
                                                y: board.visible.minY + p.y / board.canvas.zoomScale))
                    }
                    if copy.kind == .pdf, !canPlaceImportedPDF(copy.id) { return }
                    guard board.placeStagedBlock(copy, centerNew: imports.point == nil) else { return }
                    if copy.kind == .pdf { clearPDFImportOffer(copy.id) }
                    else { self.staged = nil }
                }.frame(minHeight: 44)
            }.padding(.horizontal, 16).frame(height: 48).deskMaterial()
        } else if let item = board.activeBlock { selection(item) }
    }

    private func lassoActions(_ ink: PKDrawing, words: Bool) -> some View {
            HStack(spacing: 3) {
                Button {
                    if let focus = TutorFocus(ink) { showTutor(auto: false, focus: focus) }
                } label: {
                    lassoLabel("问助教", symbol: "text.bubble", words: words)
                }
                .accessibilityLabel("询问圈选笔迹").accessibilityIdentifier("lasso-tutor")
                .disabled(tutorUI.visible && !tutorUI.collapsed)
                Button { collectSelection(ink) } label: {
                    lassoLabel("收进题目本", symbol: "book.pages", words: words)
                }.accessibilityLabel("收进题目本").accessibilityIdentifier("lasso-add-question")
                 .disabled(questionUI.collecting)
                Menu {
                    Button("识别手写", systemImage: "text.viewfinder") { panel = .recognition }
                        .accessibilityIdentifier("ink-recognize")
                    Button("智能整理", systemImage: "text.alignleft") { panel = .tidy }
                        .disabled(ink.strokes.count > 2500)
                    Button("识别公式", systemImage: "function") { panel = .equation }
                    Button("AI 整理草图",systemImage:"wand.and.stars") {
                        if let focus = TutorFocus(ink) {
                            graphLaunch = GraphLaunch(sketch: focus.selectionImage,
                                captured: GraphSketch.selection(focus.ink), assistant: true)
                        }
                    }
                    Button("编辑后收进题目本", systemImage: "square.and.pencil") {
                        if let focus = TutorFocus(ink) {
                            openFullQuestions {
                                questionUI.seed = focus
                                showQuestions = true
                            }
                        }
                    }
                    lassoTransforms(includeLabels: false)
                    if board.hasLassoLabels {
                        Section("连同圈内文字") { lassoTransforms(includeLabels: true) }
                    }
                    Button("组合笔迹", systemImage: "square.stack.3d.up") { board.groupInk(true) }
                    if board.groupedSelection {
                        Button("取消组合", systemImage: "rectangle.on.rectangle.slash") { board.groupInk(false) }
                    }
                    Button("移除笔迹", systemImage: "trash", role: .destructive) { board.transformSelection(by: nil) }
                } label: {
                    lassoLabel("更多", symbol: "ellipsis", words: words)
                }.accessibilityLabel("圈选笔迹的更多操作").accessibilityIdentifier("lasso-more")
            }.padding(3).deskMaterial()
    }

    @ViewBuilder private func lassoLabel(_ name: LocalizedStringKey, symbol: String, words: Bool) -> some View {
        if words {
            Label(name, systemImage: symbol).padding(.horizontal, 8).frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        } else {
            Image(systemName: symbol).font(.title3).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
    }

    @ViewBuilder private func lassoTransforms(includeLabels: Bool) -> some View {
        Button("放大") { board.transformLasso(scale: 1.2, includeLabels: includeLabels) }
        Button("缩小") { board.transformLasso(scale: 1 / 1.2, includeLabels: includeLabels) }
        Button("向左旋转 15°") { board.transformLasso(angle: -.pi / 12, includeLabels: includeLabels) }
        Button("向右旋转 15°") { board.transformLasso(angle: .pi / 12, includeLabels: includeLabels) }
    }
    private func placement(_ item: BoardBlock, size: CGSize) -> some View {
        let zoom = board.canvas.zoomScale
        let center = imports.point ?? CGPoint(x: size.width / 2, y: size.height / 2)
        return ZStack {
            Color.clear.contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0).onChanged {
                imports.point = CGPoint(x: max(0, min(size.width, $0.location.x)), y: max(0, min(size.height, $0.location.y)))
            })
            BlockLayer(item: item, selected: true)
                .scaleEffect(zoom).opacity(0.68).position(center).allowsHitTesting(false)
        }.clipped().frame(width: size.width, height: size.height)
    }
}

extension DeskLayout {
    // Only the controls move. The outline and the origin of the scale
    // transform stay attached to the ink, including at a window edge.
    func lassoControls(corner: CGPoint, paged: Bool) -> (handle: CGRect, bar: CGRect) {
        let top = work.minY + (paged && work.width < 248 ? 108 : 56)
        let bottom = work.maxY - (!paged && compactHistory ? 112 : 56)
        let lastBarY = max(work.minY, bottom - 54)
        let firstBarY = min(top, lastBarY)
        let handle = CGRect(x: max(work.minX, min(work.maxX - 44, corner.x - 22)),
                            y: max(firstBarY, min(bottom - 44, corner.y - 22)), width: 44, height: 44)
        var bar = CGRect(x: work.minX, y: max(firstBarY, min(lastBarY, work.maxY - 86 - 27)),
                         width: work.width, height: 54)
        let clearance = handle.insetBy(dx: -8, dy: -8)
        if bar.intersects(clearance) {
            if clearance.minY - bar.height >= firstBarY {
                bar.origin.y = clearance.minY - bar.height
            } else if clearance.maxY <= lastBarY {
                bar.origin.y = clearance.maxY
            } else {
                // Short landscape windows: use the wider side of the grip.
                let left = handle.midX > work.midX
                let x = left ? work.minX : clearance.maxX
                bar.origin.x = x
                bar.size.width = max(1, (left ? clearance.minX : work.maxX) - x)
            }
        }
        return (handle, bar)
    }
}

private struct LassoHandle<Actions: View>: View {
    @ObservedObject var board: CanvasController
    let box: CGRect
    @State private var viewport: CGRect?
    private var zoom: CGFloat { board.canvas.zoomScale }
    let layout: DeskLayout
    @ViewBuilder var actions: () -> Actions
    @GestureState private var ratio: CGFloat = 1

    var body: some View {
        let visible = viewport ?? board.visible
        let x = (box.minX - visible.minX) * zoom
        let y = (box.minY - visible.minY) * zoom
        let width = box.width * zoom
        let height = box.height * zoom
        let selection = CGRect(x: x, y: y, width: width, height: height)
        let corner = CGPoint(x: x + width * ratio, y: y + height * ratio)
        let controls = layout.lassoControls(corner: corner, paged: board.pages != nil && !board.isFocused)
        ZStack(alignment: .topLeading) {
            Rectangle().stroke(.tint, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                .frame(width: width * ratio, height: height * ratio)
                .offset(x: x, y: y).allowsHitTesting(false)
            actions()
                .frame(width: controls.bar.width, height: controls.bar.height)
                .position(x: controls.bar.midX, y: controls.bar.midY)
                .opacity(ratio == 1 ? 1 : 0)
                .allowsHitTesting(ratio == 1)
            if selection.intersects(layout.work) {
                Image(systemName: "arrow.up.left.and.arrow.down.right.circle.fill")
                    .font(.title2).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .foregroundStyle(.white, Color.accentColor).frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(coordinateSpace: .global)
                        .updating($ratio) { value, current, _ in current = scale(value.translation) }
                        .onEnded { apply(scale($0.translation)) })
                    .accessibilityLabel("缩放选中笔迹")
                    .accessibilityAdjustableAction { apply($0 == .increment ? 1.1 : 1 / 1.1) }
                    .accessibilityIdentifier("lasso-resize")
                    .position(x: controls.handle.midX, y: controls.handle.midY)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onReceive(board.viewportChanges) { viewport = board.visible }
    }
    private func scale(_ delta: CGSize) -> CGFloat {
        let projection = (delta.width * box.width + delta.height * box.height) / max(0.01, zoom * (box.width * box.width + box.height * box.height))
        return min(8, max(0.125, 1 + projection))
    }
    private func apply(_ scale: CGFloat) {
        guard max(box.width, box.height) * scale <= 32768 else { return }
        board.transformSelection(by: CGAffineTransform(translationX: box.minX, y: box.minY)
            .scaledBy(x: scale, y: scale).translatedBy(x: -box.minX, y: -box.minY))
    }
}

// Only the badge observes the counter. Never invalidate the whole desk per frame.
private struct CanvasFrameBadge: View {
    @ObservedObject var meter: FrameMonitor
    let zoom: Int

    var body: some View {
        Text("画面 \(meter.fps) FPS · \(zoom)%")
    }
}

// The rest of the desk does not read this signal. The action fetches the
// controller's current proposal at tap time, never the previous drawing.
private struct ShapeOfferControl: View {
    let state: CanvasInkControlState
    let size: CGSize
    let apply: () -> Void

    var body: some View {
        if state.offersShape {
            Button(action: apply) {
                Label("停笔整形", systemImage: "wand.and.stars")
                    .padding(.horizontal, 14).frame(minHeight: 44)
            }
            .buttonStyle(.plain).deskGlass(radius: 22)
            .position(x: size.width / 2, y: max(64, size.height - 120))
            .accessibilityIdentifier("apply-ink-shape")
        }
    }
}
