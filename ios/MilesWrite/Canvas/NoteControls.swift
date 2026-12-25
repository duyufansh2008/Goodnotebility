import SwiftUI
import VisionKit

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
            PagePosition(board: board, name: book.name, work: work, count: pages.count) {
                title = book.name
                rename = true
            }
            VStack(spacing: 0) {
                Button { board.showPage(board.currentPage - 1, explicit: true) } label: {
                    Image(systemName: "chevron.up").frame(width: 44, height: 44).contentShape(Rectangle())
                }.disabled(board.currentPage == 0).accessibilityLabel("上一页")
                Button(action: openPageThumbnails) {
                    VStack(spacing: 4) {
                        Text(verbatim: String(board.currentPage + 1))
                        Divider().frame(width: 12)
                        Text(verbatim: String(pages.count)).foregroundStyle(.secondary)
                    }.frame(width: 44, height: 50).contentShape(Rectangle())
                }.accessibilityLabel(Text("页码", tableName: "Documents"))
                    .accessibilityHint(Text("打开页面缩略图", tableName: "Canvas"))
                    .accessibilityValue(Text("第 \(board.currentPage + 1) 页，共 \(pages.count) 页"))
                    .accessibilityIdentifier("note-page-count")
                Button { board.showPage(board.currentPage + 1, explicit: true) } label: {
                    Image(systemName: "chevron.down").frame(width: 44, height: 44).contentShape(Rectangle())
                }.disabled(board.currentPage + 1 >= pages.count).accessibilityLabel("下一页")
            }
            .font(.caption.monospacedDigit()).foregroundStyle(.primary)
            .deskGlass(radius: 20)
            .offset(x: layout.pageStepper.minX, y: layout.pageStepper.minY)
            if !board.pageFooterShowsStatus && !board.typingOnCanvas {
                let width = min(736, max(1, work.width - 62))
                ViewThatFits(in: .horizontal) {
                    pageTools.fixedSize(horizontal: true, vertical: false)
                    ScrollView(.horizontal, showsIndicators: false) { pageTools }
                }
                .frame(width: width, height: 48)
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
            pageAction("导入", "square.and.arrow.down") { beginDeskFileImport(fromPageToolbar: true) }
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
                Button("纸张设置") { showSettings = true }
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

/// Capture the notebook and page order when editing begins. Retaining the
/// existing array is cheap; compare identifiers only on explicit submission.
struct NotePageJump {
    enum Result: Equatable {
        case page(Int)
        case invalidNumber
        case stale
    }

    private let url: URL
    private let book: UUID?
    private let sheets: [NotePages.Sheet]

    init(store: BoardStore, pages: NotePages) {
        url = store.url
        book = store.bookID
        sheets = pages.sheets
    }

    func resolve(_ input: String, store: BoardStore, pages: NotePages?) -> Result {
        guard store.url == url, store.bookID == book, let pages, !sheets.isEmpty,
              sheets.elementsEqual(pages.sheets, by: { $0.id == $1.id }) else { return .stale }
        var number = 0
        // Accept decimal digits from different keyboards, but never strip
        // signs, fractions or separators to manufacture a different page.
        for scalar in input.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars {
            guard scalar.properties.numericType == .decimal,
                  let digit = Character(scalar).wholeNumberValue else { return .invalidNumber }
            number = number * 10 + digit
            guard number <= pages.count else { return .invalidNumber }
        }
        // count includes the unmaterialized writing surface below the limit.
        return number > 0 ? .page(number - 1) : .invalidNumber
    }
}

/// Keep Return scoped to the first responder. The system keyboard uses the
/// delegate. Physical Return and keypad Enter arrive as key presses.
private struct PageNumberField: UIViewRepresentable {
    @Binding var text: String
    let refocus: Bool
    let begin: () -> Void
    let submit: () -> Void

    final class Field: UITextField, UITextFieldDelegate {
        var entry: PageNumberField?
        private var trace = ""
        func record(_ event: String) {
            #if DEBUG && targetEnvironment(simulator)
            guard ProcessInfo.processInfo.environment["MW_UI_JUMP_TRACE"] == "1", hasText else { return }
            trace = String((trace + " " + event + (isFirstResponder ? "+" : "-") +
                            (markedTextRange == nil ? "." : "m")).suffix(120))
            placeholder = trace
            #endif
        }

        override var keyCommands: [UIKeyCommand]? {
            // Supply the command before editing starts. Recheck the responder
            // and any in-progress composition when invoked.
            let enter = UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(submitCommand))
            enter.wantsPriorityOverSystemBehavior = true
            return [enter] + (super.keyCommands ?? [])
        }

        @objc func submitCommand() {
            record("command")
            guard isFirstResponder, markedTextRange == nil, hasText else { return }
            entry?.submit()
        }

        override func insertText(_ text: String) {
            record(text == "\n" || text == "\r" ? "newline" : "insert")
            // Text input services can deliver a line break as an insertion
            // without sending a physical key press. Never submit a multi-line
            // paste or commit text while an input method is still composing.
            if (text == "\n" || text == "\r"), isFirstResponder, hasText, markedTextRange == nil {
                entry?.submit()
                return
            }
            super.insertText(text)
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            if let key = presses.first?.key {
                let enter = key.keyCode == .keyboardReturnOrEnter || key.keyCode == .keypadEnter
                record(enter ? "enter-\(key.modifierFlags.rawValue)" : "other")
            } else { record("press") }
            // Leave composition, multi-key chords and modified shortcuts to UIKit.
            guard isFirstResponder, hasText, markedTextRange == nil,
                  presses.count == 1, let key = presses.first?.key,
                  key.keyCode == .keyboardReturnOrEnter || key.keyCode == .keypadEnter,
                  key.modifierFlags.intersection([.command, .control, .alternate, .shift]).isEmpty else {
                super.pressesBegan(presses, with: event)
                return
            }
            entry?.submit()
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            record("return")
            if isFirstResponder, markedTextRange == nil, hasText { entry?.submit() }
            return false
        }

        func textFieldDidBeginEditing(_ textField: UITextField) { entry?.begin() }
        @objc func changed() { entry?.text = text ?? "" }
    }

    func makeUIView(context: Context) -> Field {
        let field = Field()
        field.delegate = field
        field.keyboardType = UIDevice.current.userInterfaceIdiom == .pad ? .numbersAndPunctuation : .numberPad
        field.returnKeyType = .go
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.adjustsFontForContentSizeCategory = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.addTarget(field, action: #selector(Field.changed), for: .editingChanged)
        field.accessibilityIdentifier = "note-jump-number"
        return field
    }

    func updateUIView(_ field: Field, context: Context) {
        let focus = field.entry.map { $0.refocus != refocus } ?? false
        field.entry = self
        let label = String(localized: "页码", table: "Documents", locale: context.environment.locale)
        field.placeholder = label
        field.accessibilityLabel = label
        field.font = .monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize,
                                                weight: .regular)
        if field.text != text, field.markedTextRange == nil { field.text = text }
        field.record("updated")
        if focus && !field.isFirstResponder { field.becomeFirstResponder() }
    }
}

/// Isolate input updates from the thumbnail list, even for a 10,000-page book.
private struct PageNumberEntry: View {
    let board: CanvasController
    let pages: NotePages
    let beginEditing: () -> Void
    let complete: (Bool) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @ScaledMetric(relativeTo: .body) private var lineHeight: CGFloat = 30
    @State private var refocus = false
    @State private var source: NotePageJump?
    @State private var text = ""
    @State private var error: String?

    var body: some View {
        let stacked = typeSize.isAccessibilitySize || sizeClass == .compact
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 16))
        VStack(alignment: .leading, spacing: 6) {
            layout {
                Text("第 \(board.currentPage + 1) 页，共 \(pages.count) 页")
                    .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    numberField
                        .frame(maxWidth: stacked ? .infinity : 155)
                    Button(action: submit) {
                        Text("前往", tableName: "Canvas").font(.body.weight(.semibold))
                            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                    .disabled(text.isEmpty)
                    .accessibilityIdentifier("note-jump-go")
                }
            }
            if let error {
                Text(verbatim: error).font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("note-jump-error")
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 8)
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private var numberField: some View {
        HStack(spacing: 0) {
            PageNumberField(text: Binding(get: { text }, set: update), refocus: refocus, begin: {
                beginEditing()
                if text.isEmpty { source = NotePageJump(store: board.store, pages: pages) }
            }, submit: submit)
            // A UIKit field otherwise accepts the entire inset proposal,
            // pushing the list of thumbnails below the sheet.
            .frame(height: max(44, lineHeight))
            .padding(.leading, 12)
            if !text.isEmpty {
                Button {
                    update("")
                    refocus.toggle()
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(Text("清除页码", tableName: "Canvas"))
                .accessibilityIdentifier("note-jump-clear")
            }
        }
        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12))
    }

    private func update(_ value: String) {
        if value.isEmpty { source = nil }
        else if source == nil { source = NotePageJump(store: board.store, pages: pages) }
        text = value
        error = nil
    }

    private func submit() {
        guard let source, !text.isEmpty else { return }
        let message: String
        switch source.resolve(text, store: board.store, pages: board.pages) {
        case .page(let index):
            error = nil
            let accepted = board.ready && !board.isFocused && board.showPage(index, explicit: true)
            // The field and its button share a destination. Consume a
            // successful jump once, but still allow a refused action to retry.
            if accepted { self.source = nil }
            complete(accepted)
            return
        case .invalidNumber:
            message = String(localized: "请输入 1 到 \(pages.count) 之间的页码。", table: "Canvas")
        case .stale:
            message = String(localized: "页面已变化，请清空后重新输入页码。", table: "Canvas")
        }
        error = message
        if voiceOver { UIAccessibility.post(notification: .announcement, argument: message) }
    }
}

struct NotePageList: View {
    private enum Destination: Hashable {
        case sheet(UUID)
        case reserve
    }

    @ObservedObject var board: CanvasController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @AccessibilityFocusState(for: .voiceOver) private var focusedPage: Destination?
    @State private var initialFocus: Destination?
    @State private var positioned = false
    @State private var actionRefused = false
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
                            Button("前往末尾空白页", systemImage: "doc") {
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
                .scrollDismissesKeyboard(.interactively)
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
                if let pages = board.pages {
                    PageNumberEntry(board: board, pages: pages, beginEditing: { initialFocus = nil }, complete: complete)
                        .id(ObjectIdentifier(board))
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
            .navigationTitle(Text("页面", tableName: "Canvas")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("加一页同样的纸", systemImage: "plus") {
                        complete(board.applyPageListAction(.insertAfter(nil)))
                    }
                }
            }
            .onAppear { if let pages = board.pages { renderer = NoteRenderer(board.scene, pages: pages) } }
            .confirmationDialog("删除此页及页内内容？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { id in
                Button("删除此页", role: .destructive) {
                    complete(board.applyPageListAction(.delete(id)))
                }
            }
        }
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
            .accessibilityLabel(Text("第 \(index + 1) 页，共 \(pages.count) 页"))
            .accessibilityAddTraits(current ? .isSelected : [])
            .accessibilityFocused($focusedPage, equals: .sheet(sheet.id))
            .task(id: initialFocus) { takeInitialFocus(.sheet(sheet.id)) }
            Menu {
                Button("加一页同样的纸", systemImage: "plus") { complete(board.applyPageListAction(.insertAfter(sheet.id))) }
                if index > 0 {
                    Button("上移", systemImage: "arrow.up") {
                        complete(board.applyPageListAction(.move(sheet.id, by: -1, across: pages.sheets[index - 1].id)))
                    }
                }
                if index + 1 < pages.sheets.count {
                    Button("下移", systemImage: "arrow.down") {
                        complete(board.applyPageListAction(.move(sheet.id, by: 1, across: pages.sheets[index + 1].id)))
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
        .task(id: renderer != nil) {
            guard let renderer, !Task.isCancelled else { return }
            image = renderer.preview(index)
        }.onDisappear { image = nil }
        .accessibilityHidden(true)
    }
}
