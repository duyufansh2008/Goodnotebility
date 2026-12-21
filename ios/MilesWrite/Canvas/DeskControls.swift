import PencilKit
import SwiftUI

struct DeskIcon: View {
    let name: String
    let size: CGFloat
    init(_ name: String, size: CGFloat = 24) {
        self.name = name
        self.size = size
    }
    var body: some View {
        Image("desk-" + name).renderingMode(.template).resizable().scaledToFit()
            .frame(width: size, height: size).accessibilityHidden(true)
    }
}

struct ToolbarGlyph: View {
    let name: String
    var active = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Image("toolbar-" + name).renderingMode(.template).resizable().scaledToFit()
            .foregroundStyle(active && name != "select" ? Color(uiColor: .link) :
                (scheme == .dark ? Color(white: 0.92) : Color(red: 0.27, green: 0.31, blue: 0.38)))
            .background {
                if name == "select" && active {
                    Image("toolbar-hand-fill").renderingMode(.template).resizable()
                        .foregroundStyle(.indigo.opacity(0.32))
                }
            }
            .frame(width: 28, height: 28).accessibilityHidden(true)
    }
}

extension View {
    func edgeLight<S: InsettableShape>(_ shape: S) -> some View {
        overlay {
            shape.strokeBorder(LinearGradient(colors: [.black.opacity(0.20), .white.opacity(0.68)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 6)
                .blur(radius: 4).clipShape(shape).allowsHitTesting(false)
        }
        .overlay(shape.strokeBorder(LinearGradient(colors: [.black.opacity(0.11), .white.opacity(0.93)],
                                                   startPoint: .top, endPoint: .bottom), lineWidth: 1.25).allowsHitTesting(false))
    }

    @ViewBuilder func deskGlass(radius: CGFloat) -> some View {
        let outline = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if #available(iOS 26, *) {
            glassEffect(.regular.tint(.indigo.opacity(0.045)), in: outline).edgeLight(outline)
        } else {
            background(.regularMaterial, in: outline)
                .overlay(outline.stroke(.white.opacity(0.55), lineWidth: 1))
                .shadow(color: .black.opacity(0.09), radius: 5, y: 4)
        }
    }
}

enum ToolbarEdge: String, CaseIterable {
    case top, right, bottom, left
    var horizontal: Bool { self == .top || self == .bottom }
    var name: LocalizedStringKey {
        switch self {
        case .top: "顶部"
        case .bottom: "底部"
        case .left: "左侧"
        case .right: "右侧"
        }
    }
}

/// All controls and flyouts use the same unobscured rectangle in window coordinates.
struct DeskLayout {
    let safe: CGRect
    let work: CGRect
    let dock: CGRect
    let navigation: CGRect
    let boardPickerWidth: CGFloat
    let focusButtonWidth: CGFloat
    let edge: ToolbarEdge
    let step: CGFloat
    let scrolls: Bool

    init(size: CGSize, insets: EdgeInsets, edge: ToolbarEdge = .right, paged: Bool = false, focused: Bool = false) {
        let left = max(14, insets.leading), top = max(12, insets.top)
        let width = max(1, size.width - left - max(14, insets.trailing))
        let height = max(1, size.height - top - max(12, insets.bottom))
        self.init(safe: CGRect(x: left, y: top, width: width, height: height), edge: edge, paged: paged, focused: focused)
    }

    init(safe: CGRect, edge: ToolbarEdge, paged: Bool, focused: Bool) {
        self.safe = safe
        self.edge = edge
        // Size the leading controls from the safe window, never the dock-dependent work rect.
        // Keep their existing right-docked sizing, including the compact/paged variants.
        let navigationWidth = max(1, safe.width - 66)
        focusButtonWidth = navigationWidth >= 470 ? 142 : 44
        let focusSpace = focused ? focusButtonWidth + 8 : 0
        boardPickerWidth = paged && !focused
            ? (navigationWidth >= 300 ? 112 : 44)
            : max(44, min(168, navigationWidth - 52 - focusSpace))
        navigation = CGRect(origin: safe.origin, size: CGSize(width: 52 + boardPickerWidth + focusSpace, height: 48))

        // Give the dock, not the navigation, responsibility for avoiding the corner.
        // In narrow windows keep a usable scroll lane rather than squeezing tools out.
        var lane = safe
        if edge == .left {
            lane.origin.y = navigation.maxY + 10
            lane.size.height = max(1, safe.maxY - lane.minY)
        } else if edge == .top {
            let start = navigation.maxX + 10
            if safe.maxX - start >= 52 + 3 * 44 {
                lane.origin.x = start
                lane.size.width = safe.maxX - start
            } else {
                lane.origin.y = navigation.maxY + 10
                lane.size.height = max(1, safe.maxY - lane.minY)
            }
        }
        let slots = CGFloat(Instrument.allCases.count + 7)
        let length = edge.horizontal ? lane.width : lane.height
        // Reserve 44 pt for the fixed drag handle and 4 pt at either end.
        step = min(48, max(44, (length - 52) / slots))
        let full = slots * step + 52
        scrolls = full > length + 0.01
        let visible = min(full, length)
        if edge.horizontal {
            dock = CGRect(x: max(lane.minX, safe.midX - visible / 2), y: edge == .top ? lane.minY : safe.maxY - 56,
                          width: visible, height: 56)
        } else {
            dock = CGRect(x: edge == .left ? safe.minX : safe.maxX - 56, y: max(lane.minY, safe.midY - visible / 2),
                          width: 56, height: visible)
        }
        let workTop = edge == .top ? dock.maxY + 10 : safe.minY
        work = CGRect(x: safe.minX + (edge == .left ? 66 : 0), y: workTop,
                      width: max(1, safe.width - (edge.horizontal ? 0 : 66)),
                      height: max(1, safe.maxY - (edge == .bottom ? 66 : 0) - workTop))
    }

    func nearest(to p: CGPoint) -> ToolbarEdge {
        let distances: [(ToolbarEdge, CGFloat)] = [
            (.left, p.x - safe.minX), (.right, safe.maxX - p.x),
            (.top, p.y - safe.minY), (.bottom, safe.maxY - p.y)
        ]
        return distances.min { $0.1 < $1.1 }?.0 ?? edge
    }

    var workWidth: CGFloat { work.width }
    var workCenter: CGFloat { work.midX }
    var panelWidth: CGFloat { min(256, work.width) }
    var compactHistory: Bool { work.width < 296 }
    var historySpace: CGFloat { compactHistory ? 100 : 144 }
    var footerWidth: CGFloat { min(288, max(1, work.width - historySpace)) }
    var footerCenter: CGFloat {
        min(work.maxX - footerWidth / 2, max(safe.midX, work.minX + historySpace + footerWidth / 2))
    }
    func panelOrigin(width: CGFloat, slot: Int) -> CGPoint {
        let offset = 48 + CGFloat(slot) * step
        if edge.horizontal {
            let x = min(work.maxX - width, max(work.minX, dock.minX + offset + (step - width) / 2))
            return CGPoint(x: x, y: edge == .top ? work.minY : work.maxY)
        }
        let x = edge == .left ? work.minX : work.maxX - width
        let y = min(dock.minY + min(145, max(0, offset - 18)), max(work.minY, work.maxY - 280))
        // A tall brush palette on a short window must not cover the pinned buttons either.
        let sharesCorner = x < navigation.maxX && x + width > navigation.minX
        return CGPoint(x: x, y: sharesCorner ? max(navigation.maxY + 10, y) : y)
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
                controls(size: canvas.size, layout: DeskLayout(size: canvas.size, insets: insets, edge: toolbarEdge,
                                                              paged: board.pages != nil, focused: board.isFocused))
            }
            .ignoresSafeArea(.container)
        }
    }

    private func controls(size: CGSize, layout: DeskLayout) -> some View {
        ZStack(alignment: .topLeading) {
            Color.clear.allowsHitTesting(false)
            if board.palette || filesOpen {
                Button(action: closePopups) { Color.clear.contentShape(Rectangle()) }.accessibilityHidden(true)
            }
            ShapeOfferControl(state: board.inkControls, size: size, apply: board.applyShape)
            noteControls(layout)
            navigationControls(layout)
            toolPanels(layout)
            if let staged { placement(staged, size: size) }
            if let point = board.pencilMenu {
                pencilWheel(point, size: size)
            }
            if board.instrument == .lasso, let ink = board.inkSelection {
                LassoHandle(board: board, box: ink.bounds, viewport: board.visible, zoom: board.canvas.zoomScale)
            }
            contextualControls(layout)
            QuestionPlaybackChoices(voice: board.voice, pages: board.pages, visible: acceptsQuestionPlayback,
                                    work: layout.work, choose: chooseQuestionPlayback) {
                if collectedQuestion == nil, let studyReturn, !editorBusy {
                    HStack(spacing: 4) {
                        switch studyReturn {
                        case .question(let id):
                            Button("返回刚才的题卡", systemImage: "arrow.uturn.backward") {
                                openFullQuestions { questionResume = id; showQuestions = true; self.studyReturn = nil }
                            }
                        case .search(let resume):
                            Button("返回搜索结果", systemImage: "magnifyingglass") {
                                searchResume = resume
                                panel = .search
                                self.studyReturn = nil
                            }
                        }
                        Button("关闭返回提示", systemImage: "xmark") { self.studyReturn = nil }
                            .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
                    }.buttonStyle(.bordered).padding(5).deskMaterial()
                     .frame(maxWidth: max(1, layout.workWidth - 12))
                     .position(x: layout.workCenter, y: layout.work.minY + 76)
                } else if collectedQuestion != nil, !editorBusy {
                    HStack(spacing: 6) {
                        Label("已收录", systemImage: "checkmark.circle").font(.footnote)
                        Button("查看") {
                            openFullQuestions {
                                questionResume = collectedQuestion?.id
                                collectedQuestion = nil
                                showQuestions = true
                            }
                        }.frame(minHeight: 44)
                        Button("撤销") { undoSelectionCollection() }.frame(minHeight: 44).disabled(collectingQuestion)
                        Button { collectedQuestion = nil } label: {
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
            if tutorVisible { tutor(in: layout) }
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
                if saveCurrentBeforeNotebookDeparture(closeMenus: closePopups) { showLibrary = true }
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
                Button { closePopups(); panel = .pages } label: {
                    Image(systemName: "rectangle.on.rectangle").frame(width: 44, height: 44)
                        .contentShape(Rectangle()).deskMaterial()
                }.accessibilityLabel("页面缩略图").accessibilityIdentifier("note-pages")
            }.foregroundStyle(.primary)
             .offset(x: layout.work.maxX - 142, y: layout.work.minY + (layout.workWidth < 248 ? 52 : 0))
            if !board.showPageTools || board.status == .failed {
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
        if filesOpen {
            let slot = 8
            let origin = layout.panelOrigin(width: layout.panelWidth, slot: slot)
            webFiles(width: layout.panelWidth)
                .frame(height: layout.work.height, alignment: layout.edge == .top ? .top : layout.edge == .bottom ? .bottom : .center)
                .offset(x: origin.x, y: layout.work.minY)
                .transition(reduceMotion || lowPower ? .identity : .scale(scale: 0.96).combined(with: .opacity))
        }
    }

    @ViewBuilder private func contextualControls(_ layout: DeskLayout) -> some View {
        if !filesOpen && !board.palette && board.pencilMenu == nil &&
            (board.requiresReadRetry || pendingPDFPages != nil || staged != nil ||
             board.inkSelection != nil || board.activeBlock != nil) {
            if board.requiresReadRetry {
                contextualBar.frame(width: layout.workWidth)
                    .position(x: layout.workCenter, y: layout.work.midY)
            } else if let pending = pendingPDFPages {
                pdfPageInsertionStatus(pending)
                    .frame(maxWidth: min(392, layout.workWidth))
                    .position(x: layout.workCenter, y: layout.work.maxY - 86)
            } else if staged == nil, board.instrument == .lasso, let ink = board.inkSelection {
                ViewThatFits(in: .horizontal) {
                    lassoActions(ink, words: true).fixedSize(horizontal: true, vertical: false)
                    lassoActions(ink, words: false).fixedSize(horizontal: true, vertical: false)
                    ScrollView(.horizontal) { lassoActions(ink, words: false) }
                }
                .frame(minHeight: 54).frame(width: layout.workWidth)
                .position(x: layout.workCenter, y: layout.work.maxY - 86)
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

    private func collapseTutor() {
        // Removing the Tutor's own input relinquishes its responder. Never broadcast a
        // resignation to the key window: another canvas or scene may own its keyboard.
        tutorCollapsedAt = tutorCanvasScope
        tutorCollapsed = true
    }

    func showTutor(auto: Bool, focus: TutorFocus? = nil) {
        if !tutorVisible || focus != nil { tutorFocus = focus }
        if focus != nil && board.instrument == .lasso { board.instrument = .pen }
        tutorCollapsedAt = nil
        tutorIdleAt = nil
        tutorAuto = auto
        board.summonCenter = nil
        tutorCollapsed = false
        tutorVisible = true
    }

    private func tutor(in layout: DeskLayout) -> some View {
        TutorFrame(layout:layout, collapsed:tutorCollapsed, wide:tutorWide) {
            AssistantPanel(account: account, library: library, boardID: (account.inAccountWorkspace ? account.subject : "") + ":" + book.id.uuidString,
                              snapshot: { board.tutorSnapshot() }, blocks: { board.allBlocks }, apply: { item in
                                  if board.isFocused, !board.blocks.contains(where: { $0.id == item.id }),
                                     board.allBlocks.contains(where: { $0.id == item.id }) { board.exitFocus() }
                                  board.apply(item)
                              },
                              focus: $tutorFocus, inkContext: { TutorFocus.describe(board.drawing, within: board.visible) },
                              insert: { item, box in board.addLesson(item, beside: box) },
                              annotate: { item, box in try board.annotateLesson(item, around: box) },
                              drawing: { board.drawing }, viewport: { board.visible },
                              insertHandout: { items, anchor, paper in
                                  try board.addHandout(items, beside: anchor, within: paper)
                              },
                              studySurface: {
                                  guard board.ready, !board.isFocused, !board.voice.locked, !board.inkBusy else { return nil }
                                  if let pages = board.pages {
                                      let page = board.currentPage
                                      guard (0..<pages.count).contains(page) else { return nil }
                                      let id = pages.sheets.indices.contains(page) ? pages.sheets[page].id : nil
                                      return TutorStudySurface(canvas: library.canvasID, pageID: id,
                                                              paper: pages.frame(page))
                                  }
                                  return TutorStudySurface(canvas: library.canvasID, pageID: nil, paper: nil)
                              },
                              summoned: tutorAuto, close: { tutorVisible = false },
                              search: { openSearchForInspection() },
                              locate: { id, page, seconds in
                                  guard let block = board.allBlocks.first(where: { $0.id == id }) else { return }
                                  openResult(book, Destination(point: CGPoint(x: block.frame.midX, y: block.frame.midY),
                                                       block: id, page: page, recording: seconds.map { RecordingLocation(time: $0, summary: false) })) {
                                      tutorVisible = false
                                  }
                              }, visible: board.visible, selectedID: board.selected, locateSearch: { hit in
                                  openResult(hit.book, Destination(point: hit.point, block: hit.block, page: hit.page, bounds: hit.bounds,
                                                                    recording: hit.recording, graphFormula: hit.graphFormula)) {
                                      tutorVisible = false
                                  }
                              }, openQuestions: {
                                  openFullQuestions { tutorVisible = false; showQuestions = true }
                              }, openGraph: { launch in
                                  tutorVisible = false
                                  graphLaunch = launch
                              }, controller: board, collapse: { collapseTutor() },
                              expand: layout.work.width >= 720 ? { tutorWide.toggle() } : nil,
                              expanded: tutorWide, minimized:tutorCollapsed,
                              reportIdle: { scope in tutorIdleAt = scope })
        }.id(account.subject)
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
                    if saved { perform { try library.open(other) } }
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

    private var saveLabel: String {
        if board.status != .saved { return NSLocalizedString(board.status.rawValue, comment: "") }
        return String(localized: "已保存到本机")
    }

    @ViewBuilder private func statusBar(width: CGFloat) -> some View {
        let failed = board.status == .failed
        HStack(spacing: 6) {
            if failed {
                let workspace = library.workspace, generation = account.generation
                FailedNotebookSaveActions(reason: board.saveFailure, retry: {
                    guard library.current.id == book.id, library.current.directory == book.directory,
                          library.workspace == workspace, account.generation == generation,
                          !account.workspaceLocked, UIApplication.shared.isProtectedDataAvailable,
                          board.status == .failed, board.saveFailure != .conflict else { return }
                    board.save()
                }, copy: {
                    guard library.current.id == book.id, library.current.directory == book.directory,
                          library.workspace == workspace, account.generation == generation,
                          !account.workspaceLocked, UIApplication.shared.isProtectedDataAvailable else {
                        throw CocoaError(.fileWriteNoPermission)
                    }
                    let value = try board.recoveryScene(for: book)
                    _ = try library.openRecoveryCopy(value, of: book, workspace: workspace)
                })
            } else if board.requiresReadRetry {
                Button { board.restore() } label: {
                    Label("重新读取笔记", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.red)
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
            } else {
                if board.status == .saved, !account.workspaceLocked, library.current == book {
                    DeskSavedFeedback(book: book, savedEdition: board.savedContentRevision,
                        drive: account.hasSource && account.backupEnabled ?
                            DeskDriveFeedback(conflict: account.conflictingItems > 0 || account.remoteBoard != nil,
                                              paused: account.syncPaused, syncing: account.syncing) : nil,
                        driveDetail: account.backupMessage)
                } else {
                    Text(verbatim: saveLabel).lineLimit(2).multilineTextAlignment(.center)
                }
                Menu {
                    Button("适合页面", systemImage: "arrow.up.left.and.arrow.down.right") { board.fitPages() }
                } label: {
                    Text("\(board.zoomPercent)%").monospacedDigit().fontWeight(.semibold)
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }.accessibilityLabel("缩放")
                 .accessibilityValue(Text("\(board.zoomPercent)%"))
            }
        }
        .font(.caption).padding(.horizontal, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .frame(maxWidth: width, minHeight: 44)
        .accessibilityIdentifier("view-zoom")
        .accessibilityValue(Text(verbatim: failed ? board.saveFailure.guidance : String(board.zoomPercent)))
    }

    private var centerInkButton: some View {
        Button { board.centerOnFirstInk(animated: !reduceMotion && !lowPower) } label: {
            Image(systemName: "scope").font(.system(size: 19, weight: .medium))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("居中到第一笔").accessibilityIdentifier("center-first-ink")
        .disabled(!board.ready)
    }

    private func history(compact: Bool) -> some View {
        HStack(spacing: 0) {
            Button { board.undo() } label: { DeskIcon("undo", size: 20).frame(width: 44, height: 44).contentShape(Rectangle()) }
                .modifier(InkHistoryAvailability(ink: board.inkControls, action: .undo)).accessibilityLabel("撤销").accessibilityIdentifier("undo-action")
            Button { board.redo() } label: { DeskIcon("redo", size: 20).frame(width: 44, height: 44).contentShape(Rectangle()) }
                .modifier(InkHistoryAvailability(ink: board.inkControls, action: .redo)).accessibilityLabel("重做").accessibilityIdentifier("redo-action")
            if !compact { centerInkButton }
        }.padding(2).contentShape(Capsule()).deskMaterial()
    }

    private func pdfPageInsertionStatus(_ pending: DeskPDFPageInsertion) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: pending.candidate.block.title).lineLimit(1)
            if pending.status == .inserting {
                ProgressView("正在处理…")
            } else {
                Text("PDF 还未放入笔记。请完成当前操作后再试。")
            }
            HStack {
                Button("取消", role: .cancel) { cancelPDFPageInsertion(pending.selection.id) }
                    .accessibilityIdentifier("pdf-import-retry-cancel")
                    .frame(minHeight: 44)
                if pending.status == .retry {
                    Button("重试") { retryPDFPageInsertion(pending.selection.id) }
                        .accessibilityIdentifier("pdf-import-retry")
                        .frame(minHeight: 44)
                }
            }
        }
        .font(.footnote).padding(.horizontal, 12).padding(.vertical, 6)
        .deskMaterial()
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
                    if let p = placementPoint {
                        copy.center(at: CGPoint(x: board.visible.minX + p.x / board.canvas.zoomScale,
                                                y: board.visible.minY + p.y / board.canvas.zoomScale))
                    }
                    if copy.kind == .pdf, !canPlaceImportedPDF(copy.id) { return }
                    guard board.placeStagedBlock(copy, centerNew: placementPoint == nil) else { return }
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
                .disabled(tutorVisible && !tutorCollapsed)
                Button { collectSelection(ink) } label: {
                    lassoLabel("收进题目本", symbol: "book.pages", words: words)
                }.accessibilityLabel("收进题目本").accessibilityIdentifier("lasso-add-question")
                 .disabled(collectingQuestion)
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
                                questionSeed = focus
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
                }.accessibilityLabel("圈选笔迹的更多操作")
            }.padding(3).deskMaterial()
    }

    @ViewBuilder private func lassoLabel(_ name: LocalizedStringKey, symbol: String, words: Bool) -> some View {
        if words {
            Label(name, systemImage: symbol).padding(.horizontal, 8).frame(minHeight: 44)
        } else {
            Image(systemName: symbol).frame(minWidth: 44, minHeight: 44)
        }
    }

    @ViewBuilder private func lassoTransforms(includeLabels: Bool) -> some View {
        Button("放大") { board.transformLasso(scale: 1.2, includeLabels: includeLabels) }
        Button("缩小") { board.transformLasso(scale: 1 / 1.2, includeLabels: includeLabels) }
        Button("向左旋转 15°") { board.transformLasso(angle: -.pi / 12, includeLabels: includeLabels) }
        Button("向右旋转 15°") { board.transformLasso(angle: .pi / 12, includeLabels: includeLabels) }
    }

    private func closePopups() {
        board.finishCanvasText()
        board.palette = false
        filesOpen = false
    }

    private func moveToolbar(to edge: ToolbarEdge) {
        closePopups()
        withAnimation(reduceMotion || lowPower ? nil : .snappy(duration: 0.32)) {
            toolbarEdge = edge
        }
    }

    private func dockHandle(_ layout: DeskLayout) -> some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 15, weight: .semibold)).foregroundStyle(.secondary)
            .rotationEffect(.degrees(layout.edge.horizontal ? 90 : 0))
            .frame(width: 44, height: 44).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 5, coordinateSpace: .named("writing-desk"))
                .updating($toolbarDrag) { value, state, _ in state = value }
                .onEnded { moveToolbar(to: layout.nearest(to: $0.location)) })
            .onChange(of: toolbarDrag != nil) { _, active in if active { closePopups() } }
            .accessibilityElement()
            .accessibilityLabel("移动工具栏")
            .accessibilityValue(Text(layout.edge.name))
            .accessibilityHint("拖到屏幕边缘，或选择停靠方向")
            .accessibilityIdentifier("toolbar-handle")
            .accessibilityActions {
                ForEach(ToolbarEdge.allCases, id: \.self) { edge in
                    Button { moveToolbar(to: edge) } label: { Text(edge.name) }
                }
            }
    }

    @ViewBuilder private func toolbar(_ layout: DeskLayout) -> some View {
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
                ScrollView(horizontal ? .horizontal : .vertical) { toolButtons(step: layout.step) }
                    .scrollIndicatorsFlash(onAppear: true)
            } else {
                toolButtons(step: layout.step)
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

    private var brushSlot: Int {
        switch board.instrument {
        case .pen: board.tools.style == "毛笔" ? 0 : board.tools.style == "单线" ? 1 : 2
        case .marker: 3
        case .eraser: 4
        case .text: 5
        case .lasso: 6
        case .move: 10
        }
    }

    private func penButton(_ name: String, _ label: LocalizedStringKey, style: String,
                           slot: Int, step: CGFloat) -> some View {
        dockButton(name, label, step, !filesOpen && brushSlot == slot) {
            filesOpen = false
            if board.instrument == .pen && board.tools.style == style {
                board.palette.toggle()
            } else {
                board.palette = false
                board.tools.style = style
                if board.instrument != .pen { board.instrument = .pen }
            }
        }
        .accessibilityHint(brushSlot == slot ? Text("再次点按可调颜色、粗细与手指书写") : Text("选中这支笔"))
    }

    private func toolButtons(step: CGFloat) -> some View {
        let stack = toolbarEdge.horizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        return stack {
            penButton("fountain", "钢笔", style: "毛笔", slot: 0, step: step)
            penButton("ballpoint", "单线笔", style: "单线", slot: 1, step: step)
            penButton("pencil", "铅笔", style: "铅笔", slot: 2, step: step)
            ForEach([Instrument.marker, .eraser, .text, .lasso], id: \.self) { tool in
                dockButton(tool.web, LocalizedStringKey(tool.rawValue), step, !filesOpen && tool == board.instrument) {
                    filesOpen = false
                    if tool == board.instrument {
                        if tool != .lasso { board.palette.toggle() }
                    } else { board.instrument = tool }
                }
            }
            Button {
                closePopups()
                graphLaunch = GraphLaunch()
            } label: {
                Image(systemName:"chart.xyaxis.line").font(.system(size:21,weight:.medium))
                    .frame(width:toolbarEdge.horizontal ? step : 48,height:toolbarEdge.horizontal ? 48 : step)
                    .contentShape(Rectangle())
            }.accessibilityLabel("数学").accessibilityIdentifier("graph-tool").disabled(!board.ready)
            #if DEBUG && targetEnvironment(simulator)
            .accessibilityValue(Text(verbatim: String(board.blocks.filter { $0.mathArchive != nil }.count)))
            #endif
            dockButton("file", "文件", step, filesOpen) {
                board.palette = false
                filesOpen.toggle()
            }
            RecordButton(voice: board.voice, step: step, horizontal: toolbarEdge.horizontal, closePopups: closePopups)
            dockButton("select", "选择", step, !filesOpen && board.instrument == .move) {
                closePopups()
                board.instrument = .move
            }.overlay(alignment: toolbarEdge.horizontal ? .leading : .top) {
                Rectangle().fill(.secondary.opacity(0.4))
                    .frame(width: toolbarEdge.horizontal ? 0.5 : 24, height: toolbarEdge.horizontal ? 24 : 0.5)
                    .allowsHitTesting(false)
            }
            dockButton("search", "画布助教", step, tutorVisible && !tutorCollapsed) {
                closePopups()
                if tutorVisible && !tutorCollapsed { collapseTutor() }
                else { showTutor(auto:false) }
            }
            dockButton("settings", "设置", step, false) { closePopups(); accountSettings = false; showSettings = true }
        }
    }

    private func dockButton(_ name: String, _ label: LocalizedStringKey, _ step: CGFloat,
                            _ active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ToolbarGlyph(name: name, active: active).frame(width: toolbarEdge.horizontal ? step : 48, height: toolbarEdge.horizontal ? 48 : step).contentShape(Rectangle())
                .background {
                    if active && name == "search" { Lens() }
                    else if active { Lens().matchedGeometryEffect(id: "tool", in: lens) }
                }
        }.accessibilityLabel(Text(label)).accessibilityIdentifier("tool-" + name)
            .accessibilityAddTraits(active ? .isSelected : [])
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

extension WritingDesk {
    private func pencilWheel(_ point: CGPoint, size: CGSize) -> some View {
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
                    }.accessibilityLabel(Text(LocalizedStringKey(tool.rawValue)))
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

    private func placement(_ item: BoardBlock, size: CGSize) -> some View {
        let zoom = board.canvas.zoomScale
        let center = placementPoint ?? CGPoint(x: size.width / 2, y: size.height / 2)
        return ZStack {
            Color.clear.contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0).onChanged {
                placementPoint = CGPoint(x: max(0, min(size.width, $0.location.x)), y: max(0, min(size.height, $0.location.y)))
            })
            BlockLayer(item: item, selected: true)
                .scaleEffect(zoom).opacity(0.68).position(center).allowsHitTesting(false)
        }.clipped().frame(width: size.width, height: size.height)
    }

    var collapsedToolShortcuts: some View {
        ForEach(Instrument.allCases, id: \.self) { tool in
            Button(LocalizedStringKey(tool.rawValue)) { selectCollapsedTool(tool) }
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
                Button(LocalizedStringKey(tool.rawValue)) { closePopups(); board.instrument = tool }
                    .keyboardShortcut(key(tool), modifiers: [])
            }
            Button("粘贴") { paste() }.keyboardShortcut("v", modifiers: .command)
            if board.pencilMenu == nil {
                Button("取消选择") {
                    if let staged {
                        if staged.kind == .pdf { clearPDFImportOffer(staged.id) }
                        else { self.staged = nil }
                    } else if let pendingPDFPages { cancelPDFPageInsertion(pendingPDFPages.selection.id) }
                    else if filesOpen || board.palette { closePopups() }
                    else { board.selected = nil; board.instrument = .pen }
                }.keyboardShortcut(.escape, modifiers: [])
            }
            if board.instrument == .move {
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

enum InlineSheetCommit: Equatable {
    case close, keepDraft, update

    static func initialDraft(_ source: BoardBlock) -> BoardBlock {
        // BlockEditor gives an empty legacy table a starter grid on appearance.
        var draft = source
        if draft.rows.isEmpty { draft.rows = Array(repeating: ["", "", ""], count: 4) }
        return draft
    }

    static func decision(original: BoardBlock, draft: BoardBlock, current: BoardBlock?,
                         admittedOwner: UInt64?, currentOwner: UInt64?) -> Self {
        if draft == initialDraft(original) { return .close }
        guard let admittedOwner, currentOwner == admittedOwner, current == original,
              original.kind == .sheet, draft.kind == .sheet, draft.id == original.id, draft.valid
        else { return .keepDraft }
        return .update
    }
}

private struct InlineSheet: View {
    // Keep the first source value and desk lease across state-driven re-renders.
    @State private var original: BoardBlock
    @State private var admittedOwner: UInt64?
    @State private var block: BoardBlock
    @State private var saveConflict = false
    let owner: UInt64?
    let viewport: CGRect
    let zoom: CGFloat
    let close: (String) -> Void
    let commit: (BoardBlock, BoardBlock, UInt64?) -> InlineSheetCommit

    init(block: BoardBlock, owner: UInt64?, viewport: CGRect, zoom: CGFloat,
         close: @escaping (String) -> Void,
         commit: @escaping (BoardBlock, BoardBlock, UInt64?) -> InlineSheetCommit) {
        _original = State(initialValue: block)
        _admittedOwner = State(initialValue: owner)
        _block = State(initialValue: InlineSheetCommit.initialDraft(block))
        self.owner = owner
        self.viewport = viewport
        self.zoom = zoom
        self.close = close
        self.commit = commit
    }

    var body: some View {
        Group {
            if let admittedOwner, owner == admittedOwner {
                editor
            }
        }
        .onChange(of: owner) { _, owner in
            // A lock can transiently hide this same desk. A different admission
            // must not display or publish the earlier desk's private draft.
            if let owner, owner != admittedOwner { close(original.id) }
        }
    }

    private var editor: some View {
        GeometryReader { area in
            let w = max(1, min(area.size.width - 24, max(320, block.frame.width * zoom)))
            let h = max(1, min(area.size.height - 40, max(240, block.frame.height * zoom)))
            VStack(spacing: 0) {
                HStack {
                    Button("取消") { close(original.id) }.keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("inline-sheet-cancel")
                    Spacer()
                    Text(verbatim: block.title).font(.headline).lineLimit(1)
                    Spacer()
                    let done = Button("完成") {
                        switch commit(original, block, admittedOwner) {
                        case .close, .update: close(original.id)
                        case .keepDraft: saveConflict = true
                        }
                    }.disabled(!block.valid).keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("inline-sheet-done")
                    #if DEBUG && targetEnvironment(simulator)
                    done.accessibilityValue(Text(verbatim: original.id))
                    #else
                    done
                    #endif
                }.padding()
                if saveConflict {
                    Text("表格没有保存。可以先复制当前编辑的内容。")
                        .font(.footnote).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal)
                        .accessibilityIdentifier("inline-sheet-conflict")
                }
                BlockEditor(block: $block)
            }.frame(width: w, height: h)
                .background(.background, in: RoundedRectangle(cornerRadius: 16))
                .shadow(color: .black.opacity(0.13), radius: 12)
                .position(x: max(w/2, min(area.size.width - w/2, (block.frame.midX - viewport.minX) * zoom)),
                          y: max(h/2, min(area.size.height - h/2, (block.frame.midY - viewport.minY) * zoom)))
        }
    }
}

private struct LassoHandle: View {
    @ObservedObject var board: CanvasController
    let box: CGRect
    let viewport: CGRect
    let zoom: CGFloat
    @GestureState private var ratio: CGFloat = 1

    var body: some View {
        let x = (box.minX - viewport.minX) * zoom
        let y = (box.minY - viewport.minY) * zoom
        let width = box.width * zoom
        let height = box.height * zoom
        ZStack(alignment: .topLeading) {
            Rectangle().stroke(.tint, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                .frame(width: width * ratio, height: height * ratio)
                .offset(x: x, y: y).allowsHitTesting(false)
            Image(systemName: "arrow.up.left.and.arrow.down.right.circle.fill")
                .font(.title2).foregroundStyle(.white, Color.accentColor).frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .gesture(DragGesture(coordinateSpace: .global)
                    .updating($ratio) { value, current, _ in current = scale(value.translation) }
                    .onEnded { apply(scale($0.translation)) })
                .accessibilityLabel("缩放选中笔迹")
                .accessibilityAdjustableAction { apply($0 == .increment ? 1.1 : 1 / 1.1) }
                .offset(x: x + width * ratio - 22, y: y + height * ratio - 22)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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


// This is service activity, not evidence that Drive has this edition of this notebook.
enum DeskDriveFeedback: Equatable {
    case enabled, syncing, paused, attention
    init(conflict: Bool, paused: Bool, syncing: Bool) {
        self = conflict ? .attention : paused ? .paused : syncing ? .syncing : .enabled
    }
    var label: String {
        switch self {
        case .enabled: String(localized: "Drive 同步已开启", table: "Settings")
        case .syncing: String(localized: "Drive 正在同步", table: "Settings")
        case .paused: String(localized: "Drive 同步已暂停", table: "Settings")
        case .attention: String(localized: "Drive 需要处理", table: "Settings")
        }
    }
}

struct DeskReceiptTicket: Equatable {
    let book: Notebook
    let savedEdition: Int
    let identity: UUID
    let owner: ICloudBackupOwner
    let revision: UUID
    let working: Bool

    func receipt(from checked: (DeskReceiptTicket, ICloudAutoBackup.LocalReceipt)?) -> ICloudAutoBackup.LocalReceipt {
        guard let checked, checked.0 == self else { return .unavailable }
        return checked.1
    }
}

private struct DeskSavedFeedback: View {
    let book: Notebook
    let savedEdition: Int
    let drive: DeskDriveFeedback?
    let driveDetail: String
    @EnvironmentObject private var backup: ICloudAutoBackup
    @Environment(\.scenePhase) private var phase

    @State private var checked: (DeskReceiptTicket, ICloudAutoBackup.LocalReceipt)?
    private var ticket: DeskReceiptTicket? {
        guard backup.enabled, let owner = backup.owner, backup.accountFailure == nil, phase == .active else { return nil }
        return DeskReceiptTicket(book: book, savedEdition: savedEdition, identity: backup.identityVersion,
                                 owner: owner, revision: backup.receiptRevision, working: backup.working)
    }

    var body: some View {
        let expected = ticket
        let receipt = expected?.receipt(from: checked) ?? .unavailable
        let local = String(localized: "已保存到本机")
        let cloud: String? = if !backup.enabled { nil } else {
            switch receipt {
            case .confirmed: String(localized: "本版获 iCloud 确认", table: "Settings")
            case .unconfirmed: String(localized: "本版未获 iCloud 确认", table: "Settings")
            case .unavailable: String(localized: "本版 iCloud 状态未核实", table: "Settings")
            }
        }
        let labels = [cloud, drive?.label].compactMap { $0 }
        Group {
            if labels.isEmpty {
                Text(verbatim: local).lineLimit(2).multilineTextAlignment(.center)
            } else {
                Menu {
                    Text(verbatim: local)
                    if let cloud { Text(verbatim: cloud) }
                    if case .confirmed(let date) = receipt {
                        Text(date, format: .dateTime.year().month().day().hour().minute())
                    }
                    if let drive {
                        Section {
                            Text(verbatim: drive.label)
                            Text(String(localized: "Drive 同步状态不代表本版已备份。", table: "Settings"))
                            if !driveDetail.isEmpty { Text(verbatim: driveDetail) }
                        } header: { Text(verbatim: "Google Drive") }
                    }
                } label: {
                    VStack(spacing: 1) {
                        Text(verbatim: local).lineLimit(1)
                        ViewThatFits(in: .horizontal) {
                            Text(verbatim: labels.joined(separator: " · ")).fixedSize()
                            HStack(spacing: 3) {
                                if cloud != nil { Image(systemName: "icloud") }
                                if drive != nil { Image(systemName: "arrow.triangle.2.circlepath") }
                                Image(systemName: "chevron.down")
                            }
                        }.foregroundStyle(.secondary)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(Text(verbatim: ([local] + labels).joined(separator: " · ")))
                .accessibilityIdentifier("desk-save-details")
                .privacySensitive()
            }
        }
        .task(id: expected) {
            guard let expected else { checked = nil; return }
            let result = await backup.editorReceipt(for: book)
            guard !Task.isCancelled, ticket == expected else { return }
            checked = (expected, result)
        }
    }
}

// Evaluate Observation inside the leaf modifier, not inside the surrounding
// GeometryReader or toolbar builder. Each button follows only its own edge.
struct InkHistoryAvailability: ViewModifier {
    enum Action { case undo, redo }

    let ink: CanvasInkControlState
    let action: Action

    func body(content: Content) -> some View {
        let available = action == .undo ? ink.canUndo : ink.canRedo
        content.disabled(!available)
            .accessibilityHint(Text(verbatim: ink.historyBarrier?.hint ?? ""))
    }
}

private struct FailedNotebookSaveActions: View {
    let reason: CanvasController.SaveFailure
    let retry: () -> Void
    let copy: () throws -> Void
    @State private var failure: String?
    var body: some View {
        Menu {
            Text(verbatim: reason.guidance)
            if reason != .conflict { Button("重试保存", action: retry) }
            Button("另存副本并打开") {
                do { try copy() } catch {
                    if (error as? CocoaError)?.code == .userCancelled {
                        failure = String(localized: "请先结束正在进行的编辑、手势或录音，再另存副本。")
                    } else {
                        failure = String(localized: "未能保存副本。请保留当前笔记，不要退出应用。")
                    }
                }
            }
        } label: {
            Label("处理保存失败", systemImage: "exclamationmark.circle")
                .foregroundStyle(.red).frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityIdentifier("notebook-save-recovery")
        .alert("恢复副本", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("好") { failure = nil }
        } message: { Text(verbatim: failure ?? "") }
    }
}

private struct QuestionPlaybackChoices<Fallback: View>: View {
    @ObservedObject var voice: RecordingSession
    let pages: NotePages?
    let visible: Bool
    let work: CGRect
    let choose: (QuestionPlaybackOffer, QuestionPlaybackOffer.Candidate) -> Void
    let fallback: () -> Fallback

    init(voice: RecordingSession, pages: NotePages?, visible: Bool, work: CGRect,
         choose: @escaping (QuestionPlaybackOffer, QuestionPlaybackOffer.Candidate) -> Void,
         @ViewBuilder fallback: @escaping () -> Fallback) {
        self.voice = voice
        self.pages = pages
        self.visible = visible
        self.work = work
        self.choose = choose
        self.fallback = fallback
    }

    var body: some View {
        if visible, !voice.locked, !voice.expanded, !voice.settings, voice.error.isEmpty,
           let offer = voice.questionPlaybackOffer {
            let width = min(340, max(1, work.width - 12))
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) { title; Spacer(minLength: 0); cancel(offer.id) }
                        VStack(alignment: .leading, spacing: 2) { title; cancel(offer.id) }
                    }
                    ForEach(offer.options) { option in
                        Button { choose(offer, option) } label: {
                            rowLabel(option)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(option.title.isEmpty ? Text("录音") : Text(verbatim: option.title))
                        .accessibilityValue(accessiblePosition(option))
                        .accessibilityIdentifier("question-playback-" + option.id)
                    }
                }
                .padding(10)
            }
            .frame(width: width, height: min(244, max(44, work.height - 64)))
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .offset(x: work.midX - width / 2, y: work.minY + 48)
            .accessibilityIdentifier("question-playback-choices")
        } else { fallback() }
    }

    private var title: some View {
        Text("选择这道题的录音").font(.headline).accessibilityAddTraits(.isHeader)
    }

    private func cancel(_ nonce: UUID) -> some View {
        Button("取消") { voice.cancelQuestionPlayback(nonce: nonce) }.frame(minWidth: 44, minHeight: 44)
    }

    private func accessiblePosition(_ option: QuestionPlaybackOffer.Candidate) -> Text {
        let ordinal = Text("画板第 \(option.ordinal) 段 · \(Recording.clock(option.anchorTime))")
        if let page = pages?.ownedSheetIndex(for: option.frame) {
            return ordinal + Text(verbatim: ", ") + Text("第 \(page + 1) 页")
        }
        return ordinal
    }

    @ViewBuilder private func rowLabel(_ option: QuestionPlaybackOffer.Candidate) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if option.title.isEmpty { Text("录音") }
            else { Text(verbatim: option.title) }
            Text("画板第 \(option.ordinal) 段 · \(Recording.clock(option.anchorTime))")
                .font(.caption).foregroundStyle(.secondary)
            if let page = pages?.ownedSheetIndex(for: option.frame) {
                Text("第 \(page + 1) 页").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
