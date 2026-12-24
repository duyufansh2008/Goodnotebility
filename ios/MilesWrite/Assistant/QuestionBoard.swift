import PhotosUI
import SwiftUI
import PencilKit

// Small text on paper and in the search sheet needs a solid foreground
// even when the system accent is translucent or the paper is off-white.
private enum QuestionText {
    static let accent = adaptive("#114F9C", "#98CAFF")
    static let secondary = adaptive("#46576C", "#C4CEDB")
    static let error = adaptive("#A2252C", "#FFABA9")

    private static func adaptive(_ light: String, _ dark: String) -> Color {
        Color(UIColor { traits in
            UIColor(inkHex: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }
}

enum QuestionFilter: String, CaseIterable {
    case all = "全部", wrong = "错题", check = "待确认", unanswered = "待作答", learning = "学习中"
    case corrected = "已订正", correct = "已答对", mastered = "已掌握", starred = "收藏", due = "待复习", past = "曾错过"
    case screened = "待筛选"

    static let taskFilters: [Self] = [.unanswered, .due, .screened]
    static let primaryFilters: [Self] = [.all] + taskFilters
    static let otherFilters: [Self] = allCases.filter { !primaryFilters.contains($0) }

    func includes(_ card: TutorMistake, at now: Date) -> Bool {
        includes(card, at: now, screening: QuestionIntake.needsScreening(card))
    }

    private func includes(_ card: TutorMistake, at now: Date, screening uncertain: Bool) -> Bool {
        if self == .screened { return uncertain }
        guard !uncertain else { return false }
        return switch self {
        case .all: true
        case .wrong: card.state == .wrong
        case .starred: card.starred == true
        case .past: card.wasWrong
        case .due: card.due <= now && card.state != .check
        default: card.state.rawValue == rawValue
        }
    }

    static func canKeepScreenedQuestion(_ preview: TutorMistake, current: TutorMistake) -> Bool {
        current.id == preview.id && current.prompt == preview.prompt && current.origin == preview.origin &&
        QuestionIntake.needsScreening(current)
    }

    static func snapshot(_ cards: [TutorMistake], selected: Self, at now: Date)
        -> (matches: [TutorMistake], taskCounts: [Self: Int]) {
        var matches = [TutorMistake]()
        var counts = Dictionary(uniqueKeysWithValues: taskFilters.map { ($0, 0) })
        for card in cards {
            // Screening can examine the original text. Share one decision and
            // time across the list and its badges, rather than work in the view.
            let uncertain = QuestionIntake.needsScreening(card)
            if selected.includes(card, at: now, screening: uncertain) { matches.append(card) }
            for task in taskFilters where task.includes(card, at: now, screening: uncertain) {
                counts[task, default: 0] += 1
            }
        }
        return (matches, counts)
    }
}

struct QuestionTile: View {
    let card: TutorMistake
    let scope: String?
    // The same face also lives under positioned handwriting on the board.
    // Only grid previews can reflow independently of their saved bounds.
    var enlargedGrid = false
    @State private var picture: UIImage?

    var body: some View {
        let topic = QuestionIntake.display(card.topic)
        let details = [card.subject, card.tag].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label(LocalizedStringKey(card.state.rawValue), systemImage: card.state == .wrong ? "exclamationmark.circle" : "bookmark")
                    .foregroundStyle(card.state == .wrong ? QuestionText.error : QuestionText.accent)
                Spacer(minLength: 4)
                if card.starred == true { Image(systemName: "star.fill").foregroundStyle(.orange) }
                if card.locked == true { Image(systemName: "lock") }
                if !enlargedGrid {
                    Text(verbatim: topic).lineLimit(1).truncationMode(.tail).foregroundStyle(QuestionText.secondary)
                }
            }.font(.subheadline.weight(.medium))
            if enlargedGrid && !topic.isEmpty {
                Text(verbatim: topic).font(.subheadline).foregroundStyle(QuestionText.secondary).lineLimit(2)
            }
            Text(verbatim: QuestionIntake.display(card.prompt))
                .font(enlargedGrid ? .body.weight(.medium) : .system(size: 17, weight: .medium))
                .lineSpacing(2).lineLimit(picture == nil ? 6 : 3)
                .frame(maxWidth: .infinity, alignment: .leading).layoutPriority(1)
            if let picture {
                Image(uiImage: picture).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 82, alignment: .leading).accessibilityLabel("圈选笔迹")
            }
            Spacer(minLength: 0)
            HStack {
                if enlargedGrid {
                    VStack(alignment: .leading, spacing: 4) {
                        if !details.isEmpty { Text(verbatim: details).lineLimit(2) }
                        if let page = card.origin.page { Text("第 \(page + 1) 页") }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.body).foregroundStyle(QuestionText.accent)
                } else {
                    Text(verbatim: details).lineLimit(1)
                    Spacer()
                    if let page = card.origin.page { Text("第 \(page + 1) 页").lineLimit(1) }
                    Color.clear.frame(width: 30, height: 20)
                }
            }.font(.caption).foregroundStyle(QuestionText.secondary)
        }
        .dynamicTypeSize(...(enlargedGrid ? DynamicTypeSize.accessibility5 : .large))
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .overlay(Rectangle().stroke(Color(uiColor: .separator), lineWidth: 1))
        .accessibilityElement(children: .combine)
        .task(id: card.id.uuidString + String(describing: card.hasPicture) + card.prompt + String(card.reviews)) {
            picture = nil
            guard let scope, card.hasPicture == true else { picture = nil; return }
            if let bytes = try? await TutorMistakeStore.shared.picture(scope, id: card.id), !Task.isCancelled {
                let decoded = await Task.detached(priority: .utility) { Documents.thumbnail(bytes, maxPixel: 700) }.value
                if !Task.isCancelled { picture = decoded }
            }
        }
    }
}

private enum QuestionSheet: Identifiable {
    case edit(TutorMistake, Bool), review(TutorMistake), index, concepts, settings, note(BoardBlock)
    var isReview: Bool {
        if case .review = self { return true }
        return false
    }
    var id: String {
        switch self {
        case .edit(let card, _): "edit-" + card.faceID
        case .review(let card): card.faceID
        case .index: "index"
        case .concepts: "concepts"
        case .settings: "settings"
        case .note(let block): block.id
        }
    }
}

struct QuestionSaveNavigation: Equatable {
    let revision: UInt64
    let sheetID: String?
    let selectedID: String?
    let filter: QuestionFilter
    let compactGrid: Bool

    func afterSave(current: Self, adding: Bool, keepsCard: Bool)
        -> (closeSheet: Bool, filter: QuestionFilter, canFocus: Bool) {
        let stillOwnsNavigation = self == current
        let showAll = stillOwnsNavigation && (adding || (current.filter == .screened && keepsCard))
        return (stillOwnsNavigation && sheetID != nil, showAll ? .all : current.filter, stillOwnsNavigation && keepsCard)
    }
}

@MainActor
struct QuestionBoard: View {
    @Environment(\.dynamicTypeSize) private var filterTextSize
    @ScaledMetric(relativeTo: .body) private var gridColumnWidth: CGFloat = 280
    @Environment(\.horizontalSizeClass) private var filterWidth
    @ObservedObject var library: Library
    @ObservedObject var account: CloudAccount
    let seed: TutorFocus?
    let resume: UUID?
    let locate: (Notebook, Destination, UUID) -> Void
    let compose: (String) -> Void
    @StateObject private var board: CanvasController
    // Keep the mounted editor and its data attached to the same workspace,
    // even if SwiftUI recreates this view value before dismissal.
    @State private var scope: String
    @State private var playbackGeneration: UInt64
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("lowPower") private var lowPower = false
    @AppStorage("localOCR") private var localOCR = false
    @AppStorage("imageOCR") private var imageOCR = false
    @AppStorage("hover") private var hover = true
    @AppStorage("shapeAssist") private var shapes = true
    @AppStorage("questionGrid") private var compactGrid = false
    @AppStorage("practiceFinger") private var finger = false
    @State private var cards = [TutorMistake]()
    @State private var lookup = [String: TutorMistake]()
    @State private var matches = [TutorMistake]()
    @State private var taskCounts: [QuestionFilter: Int] = [:]
    @State private var loadedFilterScope: String?
    @State private var filter = QuestionFilter.all
    @State private var presentedSheet: QuestionSheet?
    @State private var navigationRevision: UInt64 = 0
    @State private var query = ""
    @State private var error: String?
    @State private var loaded = false
    @State private var leased = false
    @State private var saving = false
    @State private var automatic: Bool
    @State private var processing: Task<Void, Never>?
    @State private var completed = 0
    @State private var total = 0
    @State private var initialImage: UIImage?
    private let store = TutorMistakeStore.shared
    private static var sessions = Set<String>()

    init(library: Library, account: CloudAccount, seed: TutorFocus?, resume: UUID? = nil,
         locate: @escaping (Notebook, Destination, UUID) -> Void,
         compose: @escaping (String) -> Void) {
        self.library = library
        self.account = account
        _scope = State(initialValue: library.workspace)
        _playbackGeneration = State(initialValue: account.generation)
        self.seed = seed
        self.resume = resume
        self.locate = locate
        self.compose = compose
        _automatic = State(initialValue: QuestionIntake.enabled(library.workspace))
        let url = TutorMistakeStore.shared.folder(library.workspace).appending(path: "Whiteboard.mwpk")
        _board = StateObject(wrappedValue: CanvasController(store: BoardStore(url: url, practiceLayout: true)))
    }

    private var sheet: QuestionSheet? {
        get { presentedSheet }
        nonmutating set {
            if presentedSheet == nil && newValue == nil { return }
            navigationRevision &+= 1
            presentedSheet = newValue
        }
    }

    private var saveNavigation: QuestionSaveNavigation {
        QuestionSaveNavigation(revision: navigationRevision, sheetID: sheet?.id, selectedID: board.selected,
                               filter: filter, compactGrid: compactGrid)
    }

    var body: some View {
        NavigationStack {
            if leased {
                content
                    .navigationTitle("题目本").navigationBarTitleDisplayMode(.inline)
                    .toolbar { actions }
            } else {
                ContentUnavailableView("题目本已在其他窗口打开", systemImage: "rectangle.on.rectangle")
                    .toolbar { Button("关闭") { dismiss() } }
            }
        }
        .tint(QuestionText.accent)
        .interactiveDismissDisabled()
        .onAppear {
            guard !leased else { return }
            leased = Self.sessions.insert(scope).inserted
        }
        .onDisappear {
            processing?.cancel()
            if leased {
                board.save()
                Self.sessions.remove(scope)
                leased = false
            }
        }
        .onChange(of: phase) { _, next in
            if next != .active { processing?.cancel(); board.save() }
            else { board.synchronizeAppearance() }
        }
        .onChange(of: library.workspace) { _, _ in dismiss() }
        .onChange(of: account.workspaceLocked) { _, locked in if locked { dismiss() } }
        .sheet(item: Binding(get: { sheet }, set: { sheet = $0 }), onDismiss: { initialImage = nil }) { page in
            sheetContent(page).tint(QuestionText.accent).disabled(saving).interactiveDismissDisabled(saving || page.isReview)
                .alert("题目本", isPresented: hasError) { Button("好") {} } message: { Text(verbatim: error ?? "") }
        }
        .alert("题目本", isPresented: Binding(get: { sheet == nil && error != nil }, set: { if !$0 { error = nil } })) {
            Button("好") {}
        } message: { Text(verbatim: error ?? "") }
    }

    private var hasError: Binding<Bool> {
        Binding(get: { error != nil && sheet != nil }, set: { if !$0 { error = nil } })
    }

    private var content: some View {
        VStack(spacing: 0) {
            filters
            Divider()
            ZStack {
                DeskCanvas(controller: board, fingerDrawing: finger, hover: hover, lowPower: lowPower,
                           meter: false, shapes: shapes, gesture: false, summon: false)
                    .allowsHitTesting(loaded && !compactGrid)
                    .accessibilityHidden(compactGrid)
                if compactGrid && loaded { questionGrid }
                if board.status == .unreadable {
                    ContentUnavailableView("无法读取画板，原文件已保留", systemImage: "exclamationmark.triangle")
                } else if board.status == .openingChanged {
                    VStack(spacing: 8) {
                        Text(LocalizedStringKey(board.status.rawValue))
                        Button("重新读取") { board.restore() }.buttonStyle(.borderedProminent)
                    }.padding()
                } else if !loaded {
                    if error == nil { ProgressView() }
                } else if cards.isEmpty && board.blocks.isEmpty && board.drawing.strokes.isEmpty {
                    VStack(spacing: 6) {
                        Text("把第一道题放进来").font(.title3.weight(.semibold))
                        Button("拍照或手动添加", systemImage: "plus") { add(seed: nil) }
                            .buttonStyle(.bordered).frame(minHeight: 44)
                        Text("也可以回笔记里圈选原题。这里空白处依然能手写。")
                            .font(.subheadline).foregroundStyle(QuestionText.secondary)
                            .allowsHitTesting(false)
                    }.multilineTextAlignment(.center).padding()
                } else if loaded && matches.isEmpty && filter == .all && !cards.isEmpty {
                    Text("旧的疑似误收内容在「待筛选」中").padding(12).background(.regularMaterial, in: Capsule()).allowsHitTesting(false)
                } else if matches.isEmpty && filter != .all {
                    VStack(spacing: 4) {
                        Text("暂无符合条件的题目")
                        Button("清除筛选") { selectFilter(.all) }
                            .frame(minHeight: 44)
                    }.padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
            if board.status == .failed {
                Button("保存失败，点按重试") { board.save() }.foregroundStyle(QuestionText.error)
            }
            if !compactGrid { Divider(); tools.disabled(!loaded) }
        }
        .task(id: board.ready) {
            guard board.ready, !loaded else { return }
            board.practiceScope = scope
            await reload()
            if loaded, let seed {
                initialImage = seed.image
                add(seed: seed)
            } else if loaded, let resume {
                do {
                    guard let card = try await store.detail(scope, id: resume), !Task.isCancelled,
                          leased, scope == library.workspace, !account.workspaceLocked else { return }
                    sheet = .review(card)
                } catch { self.error = error.localizedDescription }
            }
        }
        .onChange(of: board.issue) { _, issue in
            if let issue { error = issue; board.issue = nil }
        }
        .onChange(of: board.openSelected) { _, shouldOpen in
            if shouldOpen {
                board.openSelected = false
                if let selected { presentCard(selected) }
            }
        }
        .onChange(of: board.textPoint) { _, point in
            guard let point else { return }
            board.textPoint = nil
            if let item = board.hit(point), !item.id.hasPrefix("q-") { sheet = .note(item) }
        }
    }

    private func questionAccessibilityLabel(_ card: TutorMistake) -> Text {
        let prompt = QuestionIntake.display(card.prompt)
        return prompt.isEmpty ? Text("题目") : Text(verbatim: prompt)
    }

    private func questionAccessibilityValue(_ card: TutorMistake) -> Text {
        var details = [String(localized: String.LocalizationValue(card.state.rawValue))]
        let topic = QuestionIntake.display(card.topic)
        if !topic.isEmpty { details.append(topic) }
        if let subject = card.subject, !subject.isEmpty { details.append(subject) }
        if let page = card.origin.page { details.append(String(localized: "第 \(page + 1) 页")) }
        if card.hasPicture == true { details.append(String(localized: "圈选笔迹")) }
        return Text(verbatim: details.joined(separator: "，"))
    }

    private var questionGrid: some View {
        let enlarged = filterTextSize > .large
        let singleColumn = filterTextSize.isAccessibilitySize || (enlarged && filterWidth == .compact)
        let minimum = min(480, max(280, gridColumnWidth))
        let column = GridItem(singleColumn ? .flexible() : .adaptive(minimum: minimum, maximum: 480), spacing: 16)
        return ScrollView {
            LazyVGrid(columns: [column], spacing: 16) {
                ForEach(matches) { card in
                    Button {
                        board.selected = card.faceID
                        presentCard(card)
                    } label: {
                        QuestionTile(card: card, scope: scope, enlargedGrid: enlarged)
                            .frame(height: enlarged ? nil : 252)
                            .overlay(alignment: .bottomTrailing) {
                                if !enlarged {
                                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                                        .foregroundStyle(QuestionText.accent).frame(width: 44, height: 44)
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(questionAccessibilityLabel(card))
                    .accessibilityValue(questionAccessibilityValue(card))
                    .accessibilityHint("打开题目详情")
                    .contextMenu {
                        if filter == .screened { Button("保留题目") { confirm(card) } }
                        Button("编辑") { board.selected = card.faceID; presentCard(card, edit: true) }
                        Button("在画板中查看") { compactGrid = false; focus(card) }
                    }
                }
            }.padding(16)
        }
        .id(filter)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
    }

    @ToolbarContentBuilder private var actions: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("返回", systemImage: "chevron.backward") { _ = close() }.accessibilityIdentifier("questions-close")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                compactGrid.toggle()
                if !compactGrid, let selected { focus(selected) }
            } label: {
                if compactGrid { Label("手写画板", systemImage: "pencil.and.scribble") }
                else { Label("紧凑网格", systemImage: "square.grid.2x2") }
            }.disabled(!loaded)
            Button("查找题目", systemImage: "magnifyingglass") { query = ""; sheet = .index }
                .accessibilityIdentifier("questions-index").disabled(!loaded)
            Button("加入题目", systemImage: "plus") { add(seed: nil) }
                .accessibilityIdentifier("questions-add").disabled(!loaded)
            Menu {
                Button("添加文字", systemImage: "textformat") { compactGrid = false; sheet = .note(BoardBlock(kind: .text)) }
                Button("知识点关联图", systemImage: "point.3.connected.trianglepath.dotted") { sheet = .concepts }
                Button("收录与历史", systemImage: "clock.arrow.circlepath") { sheet = .settings }
                Button("刷新", systemImage: "arrow.clockwise") { Task { await reload() } }
            } label: { Label("更多", systemImage: "ellipsis.circle") }.disabled(!loaded)
        }
    }

    private var availableFilterScope: String? {
        guard leased, scope == library.workspace, !account.workspaceLocked else { return nil }
        return scope
    }

    private var canSelectFilter: Bool {
        loaded && loadedFilterScope != nil && loadedFilterScope == availableFilterScope
    }

    private var filters: some View {
        let available = canSelectFilter
        let advanced = QuestionFilter.otherFilters.contains(filter)
        let layout = filterTextSize.isAccessibilitySize || filterWidth == .compact
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            ScrollView(.horizontal) {
                HStack(spacing: 16) {
                    ForEach(QuestionFilter.primaryFilters, id: \.self) { value in
                        Button { selectFilter(value) } label: {
                            HStack(spacing: 5) {
                                Text(LocalizedStringKey(value.rawValue))
                                if available, let count = (filter == value ? matches.count : taskCounts[value]) {
                                    Text(count, format: .number).monospacedDigit()
                                }
                            }
                            .accessibilityElement(children: .combine)
                            .font(.subheadline.weight(filter == value ? .semibold : .regular))
                            .foregroundStyle(filter == value ? QuestionText.accent : QuestionText.secondary)
                            .frame(minWidth: 44, minHeight: 44)
                            .overlay(alignment: .bottom) {
                                if filter == value { Rectangle().fill(Color.accentColor).frame(height: 2) }
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(value == filter ? .isSelected : [])
                        .accessibilityIdentifier("questions-" + value.rawValue)
                    }
                }
            }
            HStack(spacing: 4) {
                Menu {
                    ForEach(QuestionFilter.otherFilters, id: \.self) { value in
                        Button { selectFilter(value) } label: {
                            if filter == value {
                                Label(LocalizedStringKey(value.rawValue), systemImage: "checkmark")
                            } else { Text(LocalizedStringKey(value.rawValue)) }
                        }
                        .accessibilityIdentifier("questions-" + value.rawValue)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                        Text(advanced ? LocalizedStringKey(filter.rawValue) : LocalizedStringKey("更多筛选"))
                        if advanced && available { Text(matches.count, format: .number).monospacedDigit() }
                    }
                    .font(.subheadline.weight(advanced ? .semibold : .regular))
                    .frame(minWidth: 44, minHeight: 44)
                }.accessibilityIdentifier("questions-other-filters")
                if advanced {
                    Button { selectFilter(.all) } label: {
                        Image(systemName: "xmark.circle").frame(minWidth: 44, minHeight: 44)
                    }.accessibilityLabel("清除筛选").accessibilityIdentifier("questions-clear-filter")
                }
            }
        }
        .padding(.horizontal, 18)
        .disabled(!available)
    }

    private var selected: TutorMistake? {
        guard let id = board.selected else { return nil }
        return lookup[id]
    }

    private var tools: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                if let selected {
                    if filter == .screened {
                        Button("保留题目") { confirm(selected) }.frame(minHeight: 44)
                    }
                    Button("复习") { presentCard(selected) }.frame(minWidth: 48, minHeight: 44)
                    Button("编辑") { presentCard(selected, edit: true) }.frame(minWidth: 48, minHeight: 44)
                    QuestionDeleteButton(card: selected) { delete(selected) }
                    Divider().frame(height: 24).padding(.horizontal, 4)
                } else if let note = board.activeBlock {
                    Button("编辑") { sheet = .note(note) }.frame(minWidth: 48, minHeight: 44)
                }
                ForEach([Instrument.pen, .marker, .eraser, .move], id: \.self) { item in
                    Button {
                        board.selected = nil
                        if board.instrument == item && item != .move { board.palette = true }
                        else { board.instrument = item }
                    } label: {
                        Image(systemName: item == .pen ? "pencil.tip" : item == .marker ? "highlighter" : item == .eraser ? "eraser" : "arrow.up.and.down.and.arrow.left.and.right")
                            .frame(width: 44, height: 44)
                            .foregroundStyle(board.instrument == item ? Color.accentColor : Color.primary)
                            .background(board.instrument == item ? Color.accentColor.opacity(0.12) : Color.clear, in: Circle())
                    }
                    .accessibilityLabel(LocalizedStringKey(item.rawValue))
                    .accessibilityIdentifier("questions-tool-" + item.web)
                    .accessibilityAddTraits(board.instrument == item ? .isSelected : [])
                }
                Button { finger.toggle() } label: {
                    Image(systemName: finger ? "hand.draw.fill" : "hand.draw")
                        .foregroundStyle(finger ? Color.accentColor : Color.secondary)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("手指书写").accessibilityIdentifier("questions-finger")
                .accessibilityAddTraits(finger ? .isSelected : [])
                Divider().frame(height: 24).padding(.horizontal, 4)
                Button { board.undo() } label: { Image(systemName: "arrow.uturn.backward").frame(width: 44, height: 44) }
                    .accessibilityLabel("撤销").accessibilityIdentifier("questions-undo")
                    .modifier(InkHistoryAvailability(ink: board.inkControls, action: .undo))
                Button { board.redo() } label: { Image(systemName: "arrow.uturn.forward").frame(width: 44, height: 44) }
                    .accessibilityLabel("重做").accessibilityIdentifier("questions-redo")
                    .modifier(InkHistoryAvailability(ink: board.inkControls, action: .redo))
                if let first = matches.first {
                    Divider().frame(height: 24).padding(.horizontal, 4)
                    Button {
                        let index = matches.firstIndex(where: { $0.faceID == board.selected })
                        focus(index.map { matches[($0 + 1) % matches.count] } ?? first)
                    } label: { Image(systemName: "arrow.right.to.line").frame(width: 44, height: 44) }
                    .accessibilityLabel("下一题")
                }
            }.controlSize(.large).buttonStyle(.borderless).padding(.horizontal, 14).padding(.vertical, 6)
        }
        .frame(height: 56)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .defaultScrollAnchor(.center)
        .popover(isPresented: $board.palette) { BrushPalette(board: board, finger: $finger, width: 310).padding() }
    }

    @ViewBuilder private func sheetContent(_ page: QuestionSheet) -> some View {
        switch page {
        case let .edit(card, fresh):
            QuestionEditor(draft: card, fresh: fresh, preview: initialImage) { updated, photo in
                save(previous: fresh ? nil : card, next: updated, photo: photo)
            }
        case let .note(block):
            QuestionNote(block: block, existing: board.blocks.contains { $0.id == block.id }) { next in
                if let next { board.apply(next) }
                else { board.change(block.id, to: nil) }
                sheet = nil
            }
        default:
            NavigationStack {
                Group {
                    switch page {
                    case .index: catalog
                    case .concepts:
                        ConceptMap(cards: matches, locate: { item in
                            sheet = nil
                            focus(item)
                        }, ask: { prompt in
                            if close() { compose(prompt) }
                        })
                    case .settings: settings
                    case .review(let card):
                        TutorCardReview(card: card, workspace: scope, library: library, account: account,
                                        locate: { go(card.origin, returningTo: card.id) }, variation: {
                            if close() { compose(card.variant) }
                        }, save: { revised, draft in save(previous: card, next: revised, reviewDraft: draft) },
                        remove: { save(previous: card, next: nil) }, closeLabel: "关闭", close: { sheet = nil },
                        sourceAction: { go($0, returningTo: card.id) }, listen: { go(card.origin, returningTo: card.id, listen: true) },
                        sourceTitle: titleForSource)
                    default: EmptyView()
                    }
                }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if !page.isReview {
                        ToolbarItem(placement: .cancellationAction) { Button("关闭") { sheet = nil } }
                    }
                }
            }
        }
    }

    private var catalog: some View {
        List {
            let names = Dictionary(library.books.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
            let visible = matches.filter { card in
                query.isEmpty || [card.prompt, card.topic, card.reason, card.subject ?? "", card.tag ?? "",
                                  names[card.book] ?? ""]
                    .contains { $0.localizedStandardContains(query) }
            }
            if visible.isEmpty { ContentUnavailableView("暂无符合条件的题目", systemImage: "magnifyingglass") }
            ForEach(visible) { card in
                HStack {
                    Button {
                        sheet = nil
                        compactGrid = false
                        focus(card)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(verbatim: QuestionIntake.display(card.prompt)).lineLimit(3).foregroundStyle(Color(uiColor: .label))
                            HStack {
                                Text(LocalizedStringKey(card.state.rawValue))
                                Text(verbatim: QuestionIntake.display(card.topic))
                                Spacer()
                                Image(systemName: "scope")
                            }.font(.footnote).foregroundStyle(QuestionText.accent)
                        }
                    }
                    QuestionDeleteButton(card: card) { delete(card) }
                }.buttonStyle(.borderless)
            }
        }.navigationTitle(LocalizedStringKey(filter.rawValue))
        .searchable(text: $query, prompt: "搜索题目、知识点或标签")
    }

    private var settings: some View {
        Form {
            Section {
                Toggle("自动收录新题", isOn: Binding(get: { automatic }, set: { value in
                    automatic = value
                    UserDefaults.standard.set(value, forKey: QuestionIntake.setting(scope))
                    if !value { processing?.cancel() }
                }))
            } footer: {
                Text("题目和白板只保存在当前用户的本机。识别不确定的题目会放入待确认。")
            }
            Section {
                if processing != nil {
                    ProgressView(value: Double(completed), total: Double(max(1, total)))
                    Button("停止整理", role: .cancel) { processing?.cancel() }
                } else {
                    Button("整理历史") { organize() }
                }
                if total > 0 { Text("已整理 \(completed) / \(total) 个画板") }
            } footer: {
                Text("仅在点按后分批读取本机画板和对话，跳过已归档画板。可随时停止，已收录的题目会保留。")
                if (!localOCR && !imageOCR) || lowPower { Text("本次只整理文字和对话。开启本机识别并关闭低电量模式后可补充手写和图片。") }
            }
        }.navigationTitle("收录与历史")
    }

    private func organize() {
        guard processing == nil, library.workspace == scope, !account.workspaceLocked else { return }
        let books = library.books.filter { !$0.archived }
        let owner = account.inAccountWorkspace ? account.subject : ""
        let generation = account.generation
        total = books.count
        completed = 0
        processing = Task {
            defer { processing = nil }
            var failure: String?
            for book in books {
                guard !Task.isCancelled, library.workspace == scope, !account.workspaceLocked,
                      generation == account.generation, phase == .active else { break }
                do {
                    try await store.importHistory(book, workspace: scope, owner: owner, recognize: (localOCR || imageOCR) && !lowPower)
                    completed += 1
                } catch is CancellationError { break }
                catch { failure = error.localizedDescription }
                await Task.yield()
            }
            if leased && library.workspace == scope {
                await reload()
                if let failure { error = failure }
            }
        }
    }

    private func add(seed: TutorFocus?) {
        var value = TutorMistake(id: UUID(), book: library.current.id, bounds: seed?.ink.bounds,
                                 prompt: seed?.formula ?? "", reason: "", solution: "")
        value.created = .now
        value.outcome = .unanswered
        sheet = .edit(value, true)
    }

    private func presentCard(_ item: TutorMistake, edit: Bool = false) {
        navigationRevision &+= 1
        Task {
            do {
                guard let full = try await store.detail(scope, id: item.id) else { await reload(); return }
                guard leased, scope == library.workspace, board.selected == item.faceID else { return }
                sheet = edit ? .edit(full, false) : .review(full)
            } catch { self.error = error.localizedDescription }
        }
    }

    private func selectFilter(_ value: QuestionFilter) {
        guard canSelectFilter, let loadedFilterScope else { return }
        navigationRevision &+= 1
        update(cards, filter: value, workspace: loadedFilterScope, jump: true)
    }

    private func confirm(_ item: TutorMistake) {
        guard let workspace = availableFilterScope else { return }
        let initiated = saveNavigation
        Task {
            do {
                let current = try await store.detail(workspace, id: item.id)
                guard workspace == availableFilterScope else { return }
                guard let full = current, QuestionFilter.canKeepScreenedQuestion(item, current: full) else {
                    if initiated == saveNavigation, error == nil {
                        error = String(localized: "这道题已经更改，请在题目本中处理。")
                    }
                    await reload(reportingErrorsIn: initiated)
                    return
                }
                var kept = full
                kept.confirmedQuestion = true
                save(previous: full, next: kept, initiatedIn: initiated)
            } catch {
                if workspace == availableFilterScope, initiated == saveNavigation { self.error = error.localizedDescription }
            }
        }
    }

    private func delete(_ preview: TutorMistake) {
        guard !saving, leased, library.workspace == scope, !account.workspaceLocked else { return }
        let initiated = saveNavigation
        Task {
            do {
                // The tile is only a projection. Use the full record for the revision check.
                guard let full = try await store.detail(scope, id: preview.id) else { await reload(); return }
                guard leased, full.prompt == preview.prompt else { await reload(); return }
                save(previous: full, next: nil, initiatedIn: initiated)
            } catch { self.error = error.localizedDescription }
        }
    }

    private func save(previous: TutorMistake?, next: TutorMistake?, photo: QuestionPicture? = nil,
                      initiatedIn: QuestionSaveNavigation? = nil, reviewDraft: QuestionReviewTicket? = nil) {
        guard !saving, let workspace = availableFilterScope else { return }
        let initiated = initiatedIn ?? saveNavigation
        let generation = account.generation
        saving = true
        Task {
            defer { saving = false }
            guard workspace == availableFilterScope, reviewDraft == nil || account.generation == generation else { return }
            do {
                var card = next
                if card != nil { card?.confirmedQuestion = true }
                if card?.provider == nil, let route = try? TutorRoute(account: account),
                   let memory = try? TutorMemory.load(route.memoryKey), memory.enabled, memory.automatic != false {
                    card?.provider = route.providerID
                }
                let list = try await store.change(workspace, previous: previous, new: card,
                                                   image: initialImage?.jpegData(compressionQuality: 0.72), photo: photo, previews: true,
                                                   reviewDraft: reviewDraft)
                guard workspace == availableFilterScope, reviewDraft == nil || account.generation == generation else { return }
                let navigation = initiated.afterSave(current: saveNavigation, adding: previous == nil, keepsCard: card != nil)
                if navigation.closeSheet { sheet = nil }
                update(list, filter: navigation.filter, workspace: workspace)
                if navigation.canFocus, let card {
                    let receipt = saveNavigation
                    // Resolving a merged card is optional navigation, not a second save.
                    if let id = try? await store.canonicalID(workspace, id: card.id),
                       workspace == availableFilterScope, receipt == saveNavigation,
                       let saved = matches.first(where: { $0.id == id }) { focus(saved) }
                }
            } catch let receipt as QuestionReviewRefreshFailure {
                guard workspace == availableFilterScope, account.generation == generation,
                      initiated == saveNavigation else { return }
                sheet = nil
                self.error = receipt.localizedDescription
            } catch {
                if workspace == availableFilterScope, initiated == saveNavigation,
                   reviewDraft == nil || account.generation == generation { self.error = error.localizedDescription }
            }
        }
    }

    private func reload(reportingErrorsIn initiated: QuestionSaveNavigation? = nil) async {
        guard let workspace = availableFilterScope else { return }
        do {
            let list = try await store.previews(workspace)
            guard workspace == availableFilterScope else { return }
            update(list, filter: filter, workspace: workspace)
            let visible = Set(matches.map(\.faceID))
            if !loaded, let first = matches.first, !board.blocks.contains(where: {
                visible.contains($0.id) && $0.frame.intersects(board.visible)
            }) { focus(first) }
            loaded = true
        } catch {
            if workspace == availableFilterScope, initiated == nil || initiated == saveNavigation {
                self.error = error.localizedDescription
            }
        }
    }

    private func update(_ list: [TutorMistake], filter nextFilter: QuestionFilter, workspace: String, jump: Bool = false) {
        guard workspace == availableFilterScope else { return }
        let snapshot = QuestionFilter.snapshot(list, selected: nextFilter, at: Date())
        if !jump || nextFilter == .all {
            cards = list
            lookup = Dictionary(uniqueKeysWithValues: list.map { ($0.faceID, $0) })
        }
        let filtered = snapshot.matches
        filter = nextFilter
        matches = filtered
        taskCounts = snapshot.taskCounts
        loadedFilterScope = workspace
        let ids = Set(filtered.map(\.faceID))
        if let selected = board.selected, !ids.contains(selected) { board.selected = nil }
        if jump { board.filterQuestions(ids) }
        else { board.displayQuestions(list, matching: ids) }
        if jump {
            if let first = filtered.first { focus(first) }
            else { board.selected = nil }
        }
    }

    private func focus(_ card: TutorMistake) {
        guard let block = board.blocks.first(where: { $0.id == card.faceID }) else { return }
        board.selected = card.faceID
        if board.canvas.zoomScale < 0.85 { board.setZoom(1) }
        board.go(to: CGPoint(x: block.frame.midX, y: block.frame.midY), animated: !reduceMotion)
    }

    private func titleForSource(_ source: QuestionSource) -> String {
        guard let book = library.books.first(where: { $0.id == source.book && !$0.archived }) else {
            return String(localized: "原笔记已移走或归档")
        }
        if let page = source.page { return String(localized: "\(book.name) · 文档第 \(page + 1) 页") }
        return book.name
    }

    private func go(_ source: QuestionSource, returningTo id: UUID, listen: Bool = false) {
        guard let item = library.books.first(where: { $0.id == source.book && !$0.archived }) else {
            error = String(localized: "原画板已移走或已归档。")
            return
        }
        let point = source.bounds.map { CGPoint(x: $0.midX, y: $0.midY) } ?? Board().center
        let target = Destination(point: point, block: source.block, page: source.page, bounds: source.bounds,
                                 pageCoordinates: source.pageCoordinates == true, reviewInk: listen)
        if listen {
            guard let admitted = availableFilterScope, playbackGeneration == account.generation,
                  library.workspaceIsReadable else { return }
            _ = close(beforeDismiss: {
                guard admitted == availableFilterScope, playbackGeneration == account.generation,
                      library.workspaceIsReadable else { return }
                locate(item, target, id)
            })
        } else if close() {
            locate(item, target, id)
        }
    }

    private func close(beforeDismiss: () -> Void = {}) -> Bool {
        guard !board.inkBusy else { return false }
        board.save()
        guard board.status != .failed else {
            error = String(localized: "保存失败，点按重试")
            return false
        }
        processing?.cancel()
        sheet = nil
        beforeDismiss()
        dismiss()
        return true
    }
}

private struct QuestionEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var draft: TutorMistake
    let fresh: Bool
    let preview: UIImage?
    let commit: (TutorMistake?, QuestionPicture?) -> Void
    @State private var deleting = false
    @State private var picked: PhotosPickerItem?
    @State private var photo: QuestionPicture?
    @State private var loading = false
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let preview {
                        Image(uiImage: preview).resizable().scaledToFit().frame(maxHeight: 180)
                    }
                    PhotosPicker(selection: $picked, matching: .images) {
                        Label("添加原题照片", systemImage: "photo.badge.plus")
                    }
                    if loading { ProgressView() }
                    if let photo, let image = UIImage(data: photo.data) {
                        Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 180)
                        Button("移除照片") { self.photo = nil; picked = nil }
                    }
                    if failed { Text("无法读取照片，请重新选择。").foregroundStyle(QuestionText.error) }
                    TextField("题目", text: $draft.prompt, axis: .vertical).lineLimit(2...8)
                        .accessibilityIdentifier("questions-prompt")
                    Picker("状态", selection: $draft.state) {
                        ForEach(QuestionState.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                    }
                    TextField("科目", text: Binding(get: { draft.subject ?? "" }, set: { draft.subject = $0.tutorLimit(80) }))
                    TextField("知识点", text: $draft.topic)
                    TextField("标签", text: Binding(get: { draft.tag ?? "" }, set: { draft.tag = $0.tutorLimit(100) }))
                }
                Section {
                    TextField("我之前的解答", text: $draft.attempt, axis: .vertical).lineLimit(2...8)
                    TextField("我之前错在哪里", text: $draft.reason, axis: .vertical).lineLimit(1...6)
                    TextField("订正或答案", text: $draft.solution, axis: .vertical).lineLimit(2...12)
                    DatePicker("下次复习", selection: $draft.due)
                    Toggle("收藏", isOn: Binding(get: { draft.starred == true }, set: { draft.starred = $0 }))
                    Toggle("锁定位置", isOn: Binding(get: { draft.locked == true }, set: { draft.locked = $0 }))
                }
                if !fresh { Button("删除题目", role: .destructive) { deleting = true } }
            }
            .navigationTitle(LocalizedStringKey(fresh ? "加入题目" : "编辑题目")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        draft.prompt = draft.prompt.tutorTrim
                        if draft.prompt.isEmpty {
                            draft.prompt = photo == nil ? String(localized: "圈选笔迹") : String(localized: "原题照片")
                        }
                        commit(draft, photo)
                    }.disabled(loading || (photo == nil && preview == nil && draft.prompt.tutorTrim.isEmpty)).accessibilityIdentifier("questions-save")
                }
            }
            .task(id: picked) {
                guard let picked else { loading = false; return }
                loading = true
                failed = false
                defer { if !Task.isCancelled { loading = false } }
                if let data = try? await picked.loadTransferable(type: Data.self), !Task.isCancelled,
                   let image = Documents.thumbnail(data, maxPixel: 1600),
                   let url = try? await Tutor.encodedCapture(image), !Task.isCancelled,
                   let result = QuestionPicture(url: url, kind: .photo) {
                    photo = result
                } else if !Task.isCancelled { failed = true }
            }
            .confirmationDialog("删除题目？", isPresented: $deleting, titleVisibility: .visible) {
                Button("删除题目", role: .destructive) { commit(nil, nil) }
            } message: { Text("题目和复习记录将被移除，且不可恢复；白板上的笔迹会保留。") }
        }
    }
}

private struct QuestionNote: View {
    @Environment(\.dismiss) private var dismiss
    @State var block: BoardBlock
    let existing: Bool
    let commit: (BoardBlock?) -> Void
    var body: some View {
        NavigationStack {
            Form {
                TextField("文字", text: $block.text, axis: .vertical).lineLimit(3...15)
                if existing { Button("删除", role: .destructive) { commit(nil) } }
            }
            .navigationTitle("文字").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { commit(block) }.disabled(block.text.tutorTrim.isEmpty)
                }
            }
        }
    }
}

/// Local evidence only. A link means the two subjects occur in the same
/// exercise; the app never infers a prerequisite or sends question text.
struct QuestionLinks {
    private(set) var members = [String: [Int]]()
    private(set) var edges = [String: [String: Int]]()
    init(_ cards: [TutorMistake]) {
        for (index, card) in cards.enumerated() {
            if Task.isCancelled { return }
            let text = [card.topic, card.tag ?? "", card.prompt.tutorLimit(320), card.reason.tutorLimit(120)].joined(separator: " ")
            var names = Set(StudyConcept.allCases.compactMap { concept in
                concept.terms.contains(where: { text.localizedCaseInsensitiveContains($0) }) ? concept.rawValue : nil
            })
            for value in [card.topic, card.tag ?? ""] {
                let name = value.tutorTrim
                guard !name.isEmpty, name.count <= 32 else { continue }
                names.insert(StudyConcept.find(name)?.rawValue ?? name)
            }
            for name in names {
                members[name, default: []].append(index)
                for other in names where other != name { edges[name, default: [:]][other, default: 0] += 1 }
            }
        }
    }
    var topics: [String] {
        members.keys.sorted {
            let a = members[$0]?.count ?? 0, b = members[$1]?.count ?? 0
            return a == b ? $0 < $1 : a > b
        }
    }
    func neighbors(_ topic: String) -> [String] {
        let counts = edges[topic] ?? [:]
        return counts.keys.sorted {
            let a = counts[$0] ?? 0, b = counts[$1] ?? 0
            return a == b ? $0 < $1 : a > b
        }
    }
}

private struct ConceptMap: View {
    let cards: [TutorMistake]
    let locate: (TutorMistake) -> Void
    let ask: (String) -> Void
    @State private var graph: QuestionLinks?
    @State private var selection = ""
    @State private var related: String?
    @State private var snapshot = [TutorMistake]()

    var body: some View {
        Group {
            if let graph {
                if graph.members.isEmpty {
                    ContentUnavailableView("暂无知识点", systemImage: "point.3.connected.trianglepath.dotted",
                                           description: Text("给题目添加知识点或标签后再试。"))
                } else { links(graph) }
            } else { ProgressView() }
        }
        .navigationTitle("知识点关联图")
        .task(id: cards.map(\.id)) {
            let source = cards
            let worker = Task.detached(priority: .userInitiated) { QuestionLinks(source) }
            let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            snapshot = source
            selection = result.topics.first ?? ""
            related = nil
            graph = result
        }
    }

    private func links(_ graph: QuestionLinks) -> some View {
        let neighbors = graph.neighbors(selection)
        let intersection = Set(graph.members[related ?? ""] ?? [])
        let rows = (graph.members[selection] ?? []).filter { related == nil || intersection.contains($0) }
        return List {
            Section {
                Picker("知识点", selection: $selection) {
                    ForEach(graph.topics, id: \.self) { name in Text(verbatim: name).tag(name) }
                }.onChange(of: selection) { _, _ in related = nil }
                ForEach(neighbors, id: \.self) { name in
                    Button { related = related == name ? nil : name } label: {
                        HStack {
                            Text(verbatim: selection).fontWeight(.medium)
                            Rectangle().fill(Color.accentColor.opacity(0.45)).frame(minWidth: 14, maxWidth: 80, maxHeight: 2)
                            Text(verbatim: name)
                            Spacer()
                            Text(String(graph.edges[selection]?[name] ?? 0)).monospacedDigit()
                            if name == related { Image(systemName: "checkmark") }
                        }
                    }
                }
                if let related {
                    Button("请助教讲解这两个知识点", systemImage: "bubble.left.and.text.bubble.right") {
                        ask(String(localized: "请解释以下两个知识点的联系，举一个例子并出一道练习题。") +
                            "\n" + selection + " · " + related)
                    }
                }
            } footer: {
                Text("按当前筛选范围在本机整理。连线数字表示共同出现的题数，点按可查看原题。")
            }
            Section("题目") {
                ForEach(rows, id: \.self) { index in
                    Button { locate(snapshot[index]) } label: {
                        Text(verbatim: snapshot[index].prompt).lineLimit(3).foregroundStyle(.primary)
                    }
                }
            }
        }
    }
}
