import PencilKit
import SwiftUI
import VisionKit

// Observe just the existing Pencil contact edge in these two arrows.
// The navigation command still validates inkBusy itself, so a tap can
// never become a queued turn after contact ends.
@MainActor
struct NotePageArrowAvailability: ViewModifier {
    let ink: CanvasInkControlState
    let hasDestination: Bool

    var allowsTurning: Bool { hasDestination && !ink.busy }
    var hint: String {
        hasDestination && ink.busy ? CanvasInkControlState.HistoryBarrier.ink.hint : ""
    }

    func body(content: Content) -> some View {
        content.disabled(!allowsTurning).accessibilityHint(Text(verbatim: hint))
    }
}

extension WritingDesk {
    func openPageThumbnails() {
        closePopups()
        panel = .pages
    }

    @ViewBuilder
    func noteControls(_ layout: DeskLayout) -> some View {
        if let pages = board.pages, !board.isFocused, !filesOpen, !board.palette,
           staged == nil, board.pencilMenu == nil, board.activeBlock == nil, board.inkSelection == nil {
            let work = layout.work
            let total = pages.pdfPageCount(drawing: board.canvas.drawing, blocks: board.blocks, blockIndex: board.blockIndex)
            let reserve = board.currentPage == total && total < pages.count
            PagePosition(board: board, name: book.name, work: work, count: pages.count) {
                title = book.name
                rename = true
            }
            VStack(spacing: 0) {
                Button { board.showPage(board.currentPage - 1, explicit: true) } label: {
                    Image(systemName: "chevron.up").frame(width: 44, height: 44).contentShape(Rectangle())
                }.modifier(NotePageArrowAvailability(ink: board.inkControls, hasDestination: board.currentPage > 0))
                    .accessibilityLabel("上一页")
                Button(action: openPageThumbnails) {
                    VStack(spacing: 4) {
                        if reserve {
                            Image(systemName: "doc.badge.plus")
                        } else {
                            Text(verbatim: String(board.currentPage + 1))
                            Divider().frame(width: 12)
                            Text(verbatim: String(total)).foregroundStyle(.secondary)
                        }
                    }.frame(width: 44, height: 50).contentShape(Rectangle())
                }.accessibilityLabel(Text("页码", tableName: "Documents"))
                    .accessibilityHint(Text("打开页面缩略图", tableName: "Canvas"))
                    .accessibilityValue(reserve
                        ? Text("下一张空白纸，写后加入", tableName: "Canvas")
                        : Text("第 \(board.currentPage + 1) 页，共 \(total) 页"))
                    .accessibilityIdentifier("note-page-count")
                Button { board.showPage(board.currentPage + 1, explicit: true) } label: {
                    Image(systemName: "chevron.down").frame(width: 44, height: 44).contentShape(Rectangle())
                }.modifier(NotePageArrowAvailability(ink: board.inkControls, hasDestination: board.currentPage + 1 < pages.count))
                    .accessibilityLabel("下一页")
            }
            .font(.caption.monospacedDigit()).foregroundStyle(.primary)
            .deskGlass(radius: 20)
            .offset(x: layout.pageStepper.minX, y: layout.pageStepper.minY)
            // Keep the page counter available while typing. Hide just the
            // empty-page actions until the inline text session ends.
            if !board.typingOnCanvas && !board.pageFooterShowsStatus {
                let width = min(736, max(1, work.width - 62))
                ViewThatFits(in: .horizontal) {
                    pageTools.fixedSize(horizontal: true, vertical: false)
                    ScrollView(.horizontal, showsIndicators: false) { pageTools }
                }
                .frame(width: width, height: 48)
                .overlay(alignment: .top) {
                    if reserve {
                        Text("下一张空白纸，写后加入", tableName: "Canvas")
                            .font(.footnote).padding(.horizontal, 10).padding(.vertical, 4)
                            .background(.regularMaterial, in: Capsule())
                            .alignmentGuide(.top) { $0[.bottom] + 4 }
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .position(x: min(work.maxX - width / 2, max(work.minX + 52 + width / 2, layout.safe.midX)),
                          y: work.maxY - 53)
            }
        }
    }

    private var pageTools: some View {
        HStack(spacing: 3) {
            pageAction("加一页同样的纸", "plus") {
                if !board.applyPageListAction(.insertAfter(nil)), board.issue == nil {
                    board.issue = String(localized: "页面操作未完成，请确认当前页后重试。", table: "Canvas")
                }
            }.accessibilityIdentifier("note-add-following-page")
            Divider().frame(height: 20)
            if (board.instrument == .pen || board.instrument == .marker) &&
                !fingerDrawing && !fingerOfferDismissed && board.currentPage == 0 &&
                board.pages?.sheets.count == 1 && board.blocks.isEmpty && board.canvas.drawing.strokes.isEmpty {
                Button {
                    fingerDrawing = true
                    fingerOfferDismissed = true
                } label: {
                    Label { Text("用手指写字",tableName:"Canvas") } icon: { Image(systemName:"hand.draw") }
                        .frame(minHeight:44)
                }
                Button { fingerOfferDismissed = true } label: {
                    Image(systemName:"xmark").frame(width:44,height:44).contentShape(Rectangle())
                }.accessibilityLabel("关闭")
            }
            pageAction("导入", "square.and.arrow.down") { beginDeskFileImport() }
                .disabled(busy)
            if VNDocumentCameraViewController.isSupported {
                pageAction("扫描", "doc.viewfinder") { panel = .scanner }
            }
            Menu {
                Button("空白纸") { board.setPattern(.blank) }
                Button("横线纸") { board.setPattern(.lines) }
                Button("方格纸") { board.setPattern(.grid) }
                Button("点阵纸") { board.setPattern(.dots) }
                Divider()
                Button("纸张设置") { accountSettings = false; showSettings = true }
                Button("另建无限白板", systemImage: "rectangle.on.easel") { perform { try create(Board()) } }
            } label: {
                Label("本页纸张", systemImage: "rectangle.split.3x1")
                    .padding(.horizontal, 10).frame(minHeight: 44).contentShape(Rectangle())
            }
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(Color.primary.opacity(0.76))
        .padding(.horizontal, 10)
        .background(.regularMaterial, in: Capsule())
        .accessibilityIdentifier("note-new-content")
    }

    private func pageAction(_ label: LocalizedStringKey, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: icon)
                .padding(.horizontal, 10).frame(minHeight: 44).contentShape(Rectangle())
        }
    }
}

/// Only this overlay tracks the moving paper. The main toolbar stays fixed.
private struct PagePosition: View {
    let board: CanvasController
    let name: String
    let work: CGRect
    let count: Int
    let rename: () -> Void
    @State private var viewport: CGRect?
    var body: some View {
        let visible = viewport ?? board.visible
        let z = board.canvas.zoomScale
        let left = max(work.minX, -visible.minX * z + 10)
        let top = -visible.minY * z
        let width = max(1, min(work.maxX - left, NotePages.size.width * z - 20))
        let extent = CGFloat(count) * NotePages.pitch
        let height = max(1, work.height - 20)
        let thumb = min(height, max(26, height * visible.height / extent))
        let fraction = min(1, max(0, visible.minY / max(1, extent - visible.height)))
        ZStack(alignment: .topLeading) {
            if top >= work.minY + 90 && width > 60 {
                Button(action: rename) {
                    Text(verbatim: name).lineLimit(1).truncationMode(.tail)
                        .font(.title3).foregroundStyle(.primary)
                        .frame(maxWidth: width, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }.offset(x: left, y: top - 46).accessibilityIdentifier("note-title")
            }
            Capsule().fill(.secondary.opacity(0.42)).frame(width: 3, height: thumb)
                .offset(x: board.canvas.bounds.width - 5, y: work.minY + fraction * (height - thumb))
                .allowsHitTesting(false)
        }.onReceive(board.viewportChanges) { viewport = board.visible }
    }
}

/// A page-number request names the visible numbered pages of one editor.
@MainActor
struct NotePageJump {
    let id = UUID()
    let count: Int
    private let owner: ObjectIdentifier
    private let generation: UInt64
    private let sheets: [UUID]

    init?(_ board: CanvasController) {
        guard let generation = board.editorOwnerGeneration, let pages = board.pages else { return nil }
        self.owner = ObjectIdentifier(board)
        self.generation = generation
        self.sheets = pages.sheets.map(\.id)
        self.count = Self.numberedPages(pages, on: board)
    }

    private static func numberedPages(_ pages: NotePages, on board: CanvasController) -> Int {
        // The unwritten trailing reserve is not a numbered page. Its existing
        // separate thumbnail button remains available for starting new content.
        pages.pdfPageCount(drawing: board.canvas.drawing, blocks: board.blocks, blockIndex: board.blockIndex)
    }

    func navigate(_ input: String, in board: CanvasController) -> Bool {
        guard ObjectIdentifier(board) == owner, board.editorOwnerGeneration == generation,
              !board.inkBusy, !board.committingNotebookEdit, !board.isFocused,
              let pages = board.pages, pages.sheets.map(\.id) == sheets,
              Self.numberedPages(pages, on: board) == count,
              let target = PageNumberInput.index(input, count: count) else { return false }
        // Like cancel, entering the current number must not recenter a
        // student who is midway down that page.
        return target == board.currentPage || board.showPage(target, explicit: true)
    }
}

struct NotePageList: View {
    private enum Destination: Hashable {
        case sheet(UUID)
        case reserve
        case jump
        case jumpInput
    }

    @ObservedObject var board: CanvasController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @AccessibilityFocusState(for: .voiceOver) private var focusedPage: Destination?
    @State private var initialFocus: Destination?
    @State private var positioned = false
    @State private var actionRefused = false
    private struct Move {
        let source: UUID
        let ids: [UUID]
    }
    @State private var jumping: NotePageJump?
    @State private var jumpPosition = ""
    @FocusState private var jumpFieldFocused: Bool
    @State private var moving: Move?
    @State private var position = ""
    @State private var recenter: UUID?
    @State private var deleting: UUID?
    @State private var renderer: NoteRenderer?

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    if let pages = board.pages {
                        ForEach(Array(pages.sheets.enumerated()), id: \.element.id) { index, sheet in
                            pageRow(index, sheet: sheet, in: pages)
                        }
                        if pages.count > pages.sheets.count {
                            let empty = listTotal(pages) == pages.sheets.count
                            let name = empty ? String(localized: "下一张空白纸，写后加入", table: "Canvas")
                                : String(localized: "第 \(pages.count) 页，共 \(pages.count) 页")
                            Button(name, systemImage: empty ? "doc.badge.plus" : "doc") {
                                guard let live = board.pages, live.count > live.sheets.count,
                                      live.sheets.last?.id == pages.sheets.last?.id else {
                                    complete(false)
                                    return
                                }
                                complete(board.showPage(live.sheets.count, explicit: true))
                            }
                            .accessibilityAddTraits(board.currentPage == pages.sheets.count ? .isSelected : [])
                            .accessibilityFocused($focusedPage, equals: .reserve)
                            .task(id: initialFocus) { takeInitialFocus(.reserve) }
                            .id(Destination.reserve)
                        }
                    }
                }
                .disabled(jumping != nil)
                .onChange(of: recenter) { _, id in
                    guard let id else { return }
                    recenter = nil
                    if voiceOver { initialFocus = .sheet(id) }
                    proxy.scrollTo(id, anchor: .center)
                }
                .onAppear {
                    guard !positioned, let pages = board.pages else { return }
                    positioned = true
                    let index = board.currentPage
                    if pages.sheets.indices.contains(index) {
                        let id = pages.sheets[index].id
                        if voiceOver { initialFocus = .sheet(id) }
                        // The List already knows this stable ForEach ID; avoid
                        // adding a second .id to every row of a long notebook.
                        proxy.scrollTo(id, anchor: .center)
                    } else if index == pages.sheets.count && pages.count > index {
                        if voiceOver { initialFocus = .reserve }
                        proxy.scrollTo(Destination.reserve, anchor: .center)
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if let jumping {
                    jumpEntry(jumping)
                } else if let pages = board.pages, listTotal(pages) > 1 {
                    jumpControl
                }
            }
            .safeAreaInset(edge: .bottom) {
                if actionRefused {
                    Text("页面操作未完成，请确认当前页后重试。", tableName: "Canvas")
                        .font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding()
                        .background(.regularMaterial)
                }
            }
            .navigationTitle(jumping == nil ? Text("页面", tableName: "Canvas") :
                             Text("跳到指定页", tableName: "Documents")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if let request = jumping {
                        Button(role: .cancel) { endJump(request, restoreFocus: true) } label: {
                            Text("取消").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                        }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("note-jump-cancel")
                    } else {
                        Button("完成") { dismiss() }
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    if let request = jumping {
                        Button { submitJump(request) } label: {
                            Text("前往", tableName: "Documents")
                                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                        }
                        .disabled(PageNumberInput.index(jumpPosition, count: request.count) == nil)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("note-jump-confirm")
                    } else {
                        Button("加一页同样的纸", systemImage: "plus") {
                            complete(board.applyPageListAction(.insertAfter(nil)))
                        }.accessibilityIdentifier("note-page-list-add")
                    }
                }
            }
            .onAppear { if let pages = board.pages { renderer = NoteRenderer(board.scene, pages: pages) } }
            .alert(String(localized: "移动到第几页？", table: "Canvas"), isPresented: Binding(
                get: { moving != nil }, set: { if !$0 { moving = nil } }
            ), presenting: moving) { move in
                let target = PageNumberInput.index(position, count: move.ids.count)
                TextField(String(localized: "页码", table: "Documents"), text: $position).keyboardType(.numberPad)
                Button(String(localized: "移动此页", table: "Canvas")) {
                    guard let target else { return }
                    organize(.moveTo(move.source, position: target, replacing: move.ids[target]))
                }.disabled(target.map { move.ids[$0] == move.source } ?? true)
                Button("取消", role: .cancel) {}
            } message: { move in Text("输入 1 到 \(move.ids.count) 之间的页码", tableName: "Documents") }
            .confirmationDialog("删除此页及页内内容？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { id in
                Button("删除此页", role: .destructive) {
                    organize(.delete(id))
                }
            }
        }
    }

    private var jumpControl: some View {
        Button {
            guard jumping == nil, moving == nil, deleting == nil,
                  let request = NotePageJump(board), request.count > 1 else {
                complete(false)
                return
            }
            actionRefused = false
            initialFocus = nil
            jumpPosition = ""
            jumping = request
        } label: {
            Label {
                Text("跳到指定页", tableName: "Documents")
            } icon: {
                Image(systemName: "number")
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("note-jump-page")
        .accessibilityFocused($focusedPage, equals: .jump)
        .task(id: initialFocus) { takeInitialFocus(.jump) }
        .padding(.horizontal, 16)
        .background(.regularMaterial)
    }

    // Keep input inside the already mounted thumbnail sheet. A second
    // alert over the popover can place keyboard/autofill above its Cancel
    // control. The sheet's native navigation buttons remain above the input.
    private func jumpEntry(_ request: NotePageJump) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(String(localized: "页码", table: "Documents"), text: Binding(get: {
                jumping?.id == request.id ? jumpPosition : ""
            }, set: { value in
                if jumping?.id == request.id { jumpPosition = value }
            }))
            .textFieldStyle(.roundedBorder)
            // On iPad the PIN-style number pad can be a separate popover
            // over the field and the sheet's Cancel button. Keep native
            // numeric keys without requesting that auxiliary keypad.
            .keyboardType(UIDevice.current.userInterfaceIdiom == .pad ? .numbersAndPunctuation : .numberPad)
            .autocorrectionDisabled()
            .frame(minHeight: 44)
            .focused($jumpFieldFocused)
            .accessibilityFocused($focusedPage, equals: .jumpInput)
            .accessibilityIdentifier("note-jump-input")
            .onSubmit { submitJump(request) }
            .task(id: request.id) {
                guard !Task.isCancelled, jumping?.id == request.id else { return }
                jumpFieldFocused = true
                if voiceOver { focusedPage = .jumpInput }
            }
            Text("输入 1 到 \(request.count) 之间的页码", tableName: "Documents")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial)
    }

    private func endJump(_ request: NotePageJump, restoreFocus: Bool) {
        guard jumping?.id == request.id else { return }
        jumpFieldFocused = false
        jumping = nil
        jumpPosition = ""
        if restoreFocus && voiceOver { initialFocus = .jump }
    }

    private func submitJump(_ request: NotePageJump) {
        guard jumping?.id == request.id,
              PageNumberInput.index(jumpPosition, count: request.count) != nil else { return }
        let input = jumpPosition
        endJump(request, restoreFocus: false)
        let accepted = request.navigate(input, in: board)
        if !accepted && voiceOver { initialFocus = .jump }
        complete(accepted)
    }

    private func listTotal(_ pages: NotePages) -> Int {
        if let renderer, renderer.pages.sheets.count == pages.sheets.count { return renderer.pdfPageCount }
        return pages.pdfPageCount(drawing: board.canvas.drawing, blocks: board.blocks, blockIndex: board.blockIndex)
    }

    private func pageRow(_ index: Int, sheet: NotePages.Sheet, in pages: NotePages) -> some View {
        let current = index == board.currentPage
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 16))
        return HStack(spacing: 16) {
            Button {
                let live = board.pages?.sheets.firstIndex { $0.id == sheet.id }
                complete(live.map { board.showPage($0, explicit: true) } ?? false)
            } label: {
                layout {
                    PagePreview(index: index, renderer: renderer)
                    HStack {
                        Text("第 \(index + 1) 页")
                            .fixedSize(horizontal: false, vertical: true)
                        if current {
                            Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                .accessibilityHidden(true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("第 \(index + 1) 页，共 \(listTotal(pages)) 页"))
            .accessibilityAddTraits(current ? .isSelected : [])
            .accessibilityFocused($focusedPage, equals: .sheet(sheet.id))
            .task(id: initialFocus) { takeInitialFocus(.sheet(sheet.id)) }
            Menu {
                Button(String(localized: "在此页前插入", table: "Canvas"), systemImage: "plus") { organize(.insertBefore(sheet.id)) }
                Button(String(localized: "在此页后插入", table: "Canvas"), systemImage: "plus") { organize(.insertAfter(sheet.id)) }
                if pages.sheets.count > 1 {
                    Button(String(localized: "移动到指定位置…", table: "Canvas"), systemImage: "arrow.up.arrow.down") {
                        position = ""
                        moving = Move(source: sheet.id, ids: pages.sheets.map(\.id))
                    }
                }
                if index > 0 {
                    Button("上移", systemImage: "arrow.up") {
                        organize(.move(sheet.id, by: -1, across: pages.sheets[index - 1].id))
                    }
                }
                if index + 1 < pages.sheets.count {
                    Button("下移", systemImage: "arrow.down") {
                        organize(.move(sheet.id, by: 1, across: pages.sheets[index + 1].id))
                    }
                }
                if pages.sheets.count > 1 {
                    Button("删除此页", systemImage: "trash", role: .destructive) { deleting = sheet.id }
                }
            } label: {
                Image(systemName: "ellipsis.circle").frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel(Text("第 \(index + 1) 页的操作"))
        }
    }

    private func takeInitialFocus(_ destination: Destination) {
        // A far-away row may only exist after the initial scroll. Once focus
        // lands (or VoiceOver is off), let the user explore without recentering.
        guard !Task.isCancelled, initialFocus == destination else { return }
        initialFocus = nil
        if voiceOver { focusedPage = destination }
    }

    private func organize(_ action: CanvasController.PageListAction) {
        guard board.applyPageListAction(action), let pages = board.pages else { complete(false); return }
        actionRefused = false
        renderer = NoteRenderer(board.scene, pages: pages)
        if pages.sheets.indices.contains(board.currentPage) { recenter = pages.sheets[board.currentPage].id }
    }

    private func complete(_ accepted: Bool) {
        guard accepted else {
            actionRefused = true
            if voiceOver {
                UIAccessibility.post(notification: .announcement,
                                     argument: String(localized: "页面操作未完成，请确认当前页后重试。", table: "Canvas"))
            }
            return
        }
        dismiss()
    }
}

private struct PagePreview: View {
    let index: Int
    let renderer: NoteRenderer?
    @State private var image: UIImage?
    var body: some View {
        ZStack {
            Color.white
            if let image { Image(uiImage: image).resizable().scaledToFit() }
        }
        .frame(width: 76, height: 108)
        .overlay(Rectangle().stroke(.secondary.opacity(0.25)))
        .task(id: renderer == nil ? nil : index) {
            guard let renderer, !Task.isCancelled else { return }
            image = renderer.preview(index)
        }.onDisappear { image = nil }
        .accessibilityHidden(true)
    }
}
