import PencilKit
import SwiftUI

extension CanvasController {
    // Empty pages keep their quick actions across a failed save. Give recovery
    // the footer until a successful write releases it, without clearing that state.
    var pageFooterShowsStatus: Bool { !showPageTools || status == .failed }
}

extension DeskLayout {
    static func controlInsets(window: CGRect, region: CGRect, edges: EdgeInsets) -> EdgeInsets {
        // A docked keyboard can both shorten the proposed region and appear
        // in its safe area. Both describe the same occluded strip.
        EdgeInsets(top: region.minY - window.minY + edges.top,
                   leading: region.minX - window.minX + edges.leading,
                   bottom: max(0, window.maxY - region.maxY, edges.bottom),
                   trailing: window.maxX - region.maxX + edges.trailing)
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
                let insets = DeskLayout.controlInsets(window: window, region: region, edges: edges)
                controls(size: canvas.size, layout: DeskLayout(size: canvas.size, insets: insets, edge: toolbarEdge,
                                                              paged: board.pages != nil, focused: board.isFocused))
                    .onChange(of: [window, region, CGRect(x: edges.leading, y: edges.top, width: edges.trailing, height: edges.bottom)]) { _, value in
                        if ProcessInfo.processInfo.environment["MW_UI_TEXT_FOCUS"] == "1" {
                            print("SyntheticDeskInsets", value, insets.bottom)
                        }
                    }
            }
            .ignoresSafeArea()
        }
    }

    private func controls(size: CGSize, layout: DeskLayout) -> some View {
        ZStack(alignment: .topLeading) {
            Color.clear.allowsHitTesting(false)
            if board.palette || (filesOpen && staged == nil) {
                Button(action: closePopups) { Color.clear.contentShape(Rectangle()) }.accessibilityHidden(true)
            }
            if !reading {
                // Remove the dock's individual accessibility actions during placement.
                // The Pencil palette and the paper target keep their own lifetimes.
                if staged == nil {
                    ShapeOfferControl(state: board.inkControls, size: size, apply: board.applyShape)
                    noteControls(layout)
                    navigationControls(layout)
                } else if board.status == .failed {
                    // Retain the warning without offering a notebook switch mid-placement.
                    Text(verbatim: board.saveFailure.guidance)
                        .font(.caption).lineLimit(2).padding(.horizontal, 12)
                        .frame(maxWidth: layout.workWidth, minHeight: 44, maxHeight: 48)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                        .position(x: layout.workCenter, y: layout.work.maxY - 24)
                        .allowsHitTesting(false)
                }
                toolPanels(layout)
            }
            if let staged {
                // Scale the page sizes once outside the drag, even for a long handout.
                let prepared = board.pages?.fitted(staged) ?? staged
                AttachmentPlacement(board: board, item: prepared, layout: layout, size: size,
                                    showsActions: !board.palette && board.pencilMenu == nil &&
                                        !board.requiresReadRetry && imports.pages == nil,
                                    cancel: { dismissPlacement(staged) },
                                    confirm: { placeAttachment(staged, at: $0) })
                    .id(staged.id)
                    .onAppear { filesOpen = false }
                PlacementRecordingControl(voice: board.voice, closePopups: closePopups)
                    .position(x: layout.dock.midX, y: layout.dock.midY)
            }
            if let point = board.pencilMenu {
                pencilWheel(point, size: size)
            }
            if !reading { contextualControls(layout) }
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
            if tutorUI.visible { tutor(in: layout) }
            if let block = sheetInPlace {
                InlineSheet(block: block, owner: inlineSheetOwnerGeneration, viewport: board.visible,
                            zoom: board.canvas.zoomScale, work: layout.work, close: { id in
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
        // Pencil shortcuts can open the palette without going through a dock button.
        .onChange(of: board.palette) { _, showing in
            if showing { filesOpen = false }
        }
        .onChange(of: filesOpen || board.palette) { _, showing in
            guard showing, tutorUI.visible, !tutorUI.collapsed else { return }
            // Minimizing would cancel live dictation before its text reaches the draft.
            guard !board.voice.dictating else {
                filesOpen = false
                board.palette = false
                if board.issue == nil {
                    board.issue = String(localized: "请先结束助教语音输入，等文字出现在草稿里再打开工具面板。", table: "Canvas")
                }
                return
            }
            collapseTutor()
        }
    }

    @ViewBuilder private func navigationControls(_ layout: DeskLayout) -> some View {
        HStack(spacing: 8) {
            Button {
                let saved = saveCurrentBeforeNotebookDeparture(closeMenus: closePopups)
                if let next = TutorPDFQuestion.DeskOwner.newVisit(succeeded: saved, leavesDesk: true) {
                    tutorUI.pdfDeskVisit = next
                    showLibrary = true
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
                    Image(systemName: "rectangle.grid.2x2").frame(width: 44, height: 44)
                        .contentShape(Rectangle()).deskMaterial()
                }.accessibilityLabel("页面缩略图").accessibilityIdentifier("note-pages").help("页面缩略图")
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
        toolbar(layout)
    }

    @ViewBuilder private func toolPanels(_ layout: DeskLayout) -> some View {
        if board.palette {
            let width = min(228, layout.panelWidth)
            let slot = brushSlot
            let origin = layout.panelOrigin(width: width, slot: slot)
            let bottom = layout.edge == .bottom
            BrushPalette(board: board, finger: $fingerDrawing, width: width)
                .frame(height: bottom ? layout.work.height : max(1, layout.work.maxY - origin.y),
                       alignment: bottom ? .bottom : .top)
                .offset(x: origin.x, y: bottom ? layout.work.minY : origin.y)
        }
        if filesOpen && staged == nil {
            let slot = 8 + layout.quickInkCount
            let width: CGFloat = layout.workWidth >= 720 ? 320 : layout.panelWidth
            let origin = layout.panelOrigin(width: width, slot: slot)
            webFiles(width: width)
                .frame(height: layout.work.height, alignment: layout.edge == .top ? .top : layout.edge == .bottom ? .bottom : .center)
                .offset(x: origin.x, y: layout.work.minY)
                .transition(reduceMotion || lowPower ? .identity : .scale(scale: 0.96).combined(with: .opacity))
        }
    }

    @ViewBuilder private func contextualControls(_ layout: DeskLayout) -> some View {
        if !filesOpen && !board.palette && board.pencilMenu == nil &&
            (board.requiresReadRetry || imports.pages != nil ||
             (staged == nil && (board.inkSelection != nil || board.activeBlock != nil))) {
            if board.requiresReadRetry {
                contextualBar.frame(width: layout.workWidth)
                    .position(x: layout.workCenter, y: layout.work.midY)
            } else if let pending = imports.pages {
                let status = pdfPageInsertionStatus(pending)
                // Leave the page tools and the narrow window's page stepper reachable.
                let width = min(392, layout.workWidth)
                let besideStepper = layout.workCenter - width / 2 >= layout.pageStepper.maxX + 8
                let bottom = min(max(0, layout.work.height - 64), besideStepper ? 84 : layout.pageStepper.height + 8)
                ViewThatFits(in: .vertical) {
                    status.fixedSize(horizontal: false, vertical: true)
                    ScrollView { status }
                }
                .frame(maxWidth: width)
                .frame(height: max(1, layout.work.height - bottom), alignment: .bottom)
                .position(x: layout.workCenter, y: layout.work.midY - bottom / 2)
            } else if board.instrument == .lasso, let ink = board.inkSelection {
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
                    let saved = leavesNotebook ? saveCurrentBeforeNotebookDeparture(to: other) : saveCurrent()
                    if saved {
                        let departingTutor = tutorUI
                        perform {
                            try library.open(other)
                            if let next = TutorPDFQuestion.DeskOwner.newVisit(succeeded: true, leavesDesk: leavesNotebook) {
                                departingTutor.pdfDeskVisit = next
                            }
                        }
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
                    Text(verbatim: book.name).lineLimit(1).truncationMode(.middle)
                        .font(.subheadline.weight(.semibold))
                }
                if width < 82 { Image(systemName: "books.vertical").font(.subheadline) }
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
            }
            .padding(.horizontal, width >= 100 ? 14 : 4)
            .frame(minWidth: 44, maxWidth: width, minHeight: 48, maxHeight: 48)
            .fixedSize(horizontal: true, vertical: false)
            .contentShape(Capsule()).deskMaterial()
        }.help(Text(verbatim: book.name)).accessibilityLabel("切换笔记本")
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

    func dismissPlacement(_ item: BoardBlock) {
        guard staged?.id == item.id else { return }
        if item.kind == .pdf { clearPDFImportOffer(item.id) }
        else { staged = nil }
    }

    private func placeAttachment(_ item: BoardBlock, at point: CGPoint?) {
        guard staged?.id == item.id else { return }
        if item.kind == .pdf, !canPlaceImportedPDF(item.id) { return }
        var copy = item
        if let point { copy.center(at: point) }
        guard board.placeStagedBlock(copy, centerNew: point == nil) else { return }
        dismissPlacement(item)
    }
}

// Keep an active microphone visible and stoppable while the dock is absent.
private struct PlacementRecordingControl: View {
    @ObservedObject var voice: RecordingSession
    let closePopups: () -> Void

    var body: some View {
        if voice.capturing || voice.preparing {
            RecordButton(voice: voice, step: 48, horizontal: true, closePopups: closePopups)
                .deskMaterial()
        }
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
