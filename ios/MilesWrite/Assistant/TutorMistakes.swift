import SwiftUI
import PencilKit
import CryptoKit

enum TutorPracticeSheet: Identifiable {
    case library
    case save(TutorTurn, TutorFocus?)

    var id: String {
        switch self {
        case .library: return "practice"
        case .save(let turn, _): return turn.id.uuidString
        }
    }
}

struct TutorMistake: Codable, Equatable, Identifiable {
    enum Grade { case again, difficult, correct }
    let id: UUID
    let book: UUID
    let bounds: CGRect?
    var prompt: String
    var reason: String
    var solution: String
    var topic = ""
    var attempt = ""
    var reviews = 0
    var misses = 0
    var step = 0
    var due = Date()
    var isCard = false
    var outcome: QuestionState?
    var previouslyWrong: Bool?
    var source: QuestionSource?
    var otherSources: [QuestionSource]?
    var attempts: [QuestionAttempt]?
    var followups: [String]?
    var starred: Bool?
    var subject: String?
    var tag: String?
    var provider: String?
    var locked: Bool?
    var confirmedQuestion: Bool?
    var created: Date?
    var hasPicture: Bool?
    var extractedProblem: String?
    var extractedWork: String?

    mutating func grade(_ rating: Grade, attempt: String, now: Date = Date()) {
        // A manually entered or legacy solution may predate the attempt log.
        if !self.attempt.isEmpty && !(attempts ?? []).contains(where: { $0.response == self.attempt }) {
            let prior = QuestionAttempt(date: created ?? now, result: state, response: self.attempt, feedback: reason)
            attempts = (attempts ?? []) + [prior]
        }
        self.attempt = attempt.tutorTrim.tutorLimit(1200)
        reviews += 1
        switch rating {
        case .again:
            record(.wrong, response: attempt, feedback: reason, now: now)
            step = 0
            misses += 1
            due = now.addingTimeInterval(10 * 60)
        case .difficult:
            record(.studying, response: attempt, feedback: "", now: now)
            step = max(0, step - 1)
            due = now.addingTimeInterval(86_400)
        case .correct:
            record(step >= 2 ? .mastered : state == .wrong ? .corrected : .correct,
                   response: attempt, feedback: "", now: now)
            let days = [1, 3, 7, 14, 30, 60, 90]
            let index = min(max(0, step), days.count - 1)
            due = now.addingTimeInterval(86_400 * Double(days[index]))
            step = min(index + 1, days.count - 1)
        }
    }

    /// Extract a labelled field without consuming the sign of an equation.
    static func field(_ names: [String], in answer: String) -> String? {
        let trim = CharacterSet(charactersIn: " \t*#:：「」『』【】")
        for line in answer.prefix(6000).split(separator: "\n") {
            let text = String(line).trimmingCharacters(in: trim.union(CharacterSet(charactersIn: "-")))
            for name in names where text.lowercased().hasPrefix(name) {
                let tail = text.dropFirst(name.count)
                guard let first = tail.first, [":", "：", "*", "」", "】", " "].contains(first) else { continue }
                let value = String(tail).trimmingCharacters(in: trim)
                if !value.isEmpty { return value }
            }
        }
        return nil
    }

    var variant: String {
        let subject = ([topic, prompt].filter { !$0.isEmpty }).joined(separator: "\n")
        return String(localized: "请根据下面的知识点和原题设计一道难度相近的变式题。先出题，等我作答后再讲解。") + "\n" + subject.tutorLimit(1600)
    }
}

/// Metadata and optional local crops are kept apart. Revising a single score
/// does not decode the photos of every saved question. Never forward a crop
/// to the tutor when building the next practice prompt.
actor TutorMistakeStore {
    static let shared = TutorMistakeStore()
    private let root: URL

    init(root: URL = .applicationSupportDirectory) { self.root = root }

    private var database: (String, QuestionLedger)?
    func ledger(_ scope: String) throws -> QuestionLedger {
        if let database, database.0 == scope { return database.1 }
        let next = try QuestionLedger(folder: folder(scope))
        database = (scope, next)
        return next
    }
    nonisolated func folder(_ scope: String) -> URL {
        let key = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appending(path: "Tutor/Practice", directoryHint: .isDirectory)
            .appending(path: key, directoryHint: .isDirectory)
    }

    func picture(_ scope: String, id: UUID) throws -> Data? {
        try ledger(scope).pictures(id, firstOnly: true).first?.data
    }

    func pictures(_ scope: String, id: UUID) throws -> [QuestionPicture] {
        try ledger(scope).pictures(id)
    }

    func previews(_ scope: String) throws -> [TutorMistake] {
        try ledger(scope).previews()
    }
    func detail(_ scope: String, id: UUID) throws -> TutorMistake? {
        try ledger(scope).cards(id: id).first
    }
    func read(_ scope: String) throws -> [TutorMistake] {
        try ledger(scope).cards().sorted { $0.due < $1.due }
    }

    // The manual quick-save entry always creates its own card. Undo can only
    // remove that exact unchanged card; it must never remove a deduplicated original.
    func collectSelection(_ card: TutorMistake, scope: String, image: Data) throws -> TutorMistake {
        let db = try ledger(scope)
        return try db.transaction {
            _ = try db.saveUnique(card, pictures: [QuestionPicture(data: image, kind: .ink)], match: false)
            // Compare the persisted representation on undo, including date encoding,
            // rather than the transient value before its round-trip.
            guard let stored = try db.cards(id: card.id).first else { throw TutorError() }
            return stored
        }
    }

    func undoCollectedSelection(_ card: TutorMistake, scope: String) throws {
        let db = try ledger(scope)
        try db.transaction {
            guard let saved = try db.cards(id: card.id).first, saved == card else {
                throw TutorError(String(localized: "这道题已经更改，请在题目本中处理。"))
            }
            try db.remove(card.id)
        }
    }

    @discardableResult
    func change(_ scope: String, previous: TutorMistake?, new: TutorMistake?, image: Data? = nil,
                photo: QuestionPicture? = nil, previews: Bool = false) throws -> [TutorMistake] {
        let db = try ledger(scope)
        try db.transaction {
            guard let id = previous?.id ?? new?.id, try db.cards(id: id).first == previous, new == nil || new?.id == id
            else { throw TutorError("这道题已保存或已更改，请重新打开错题本。") }
            if let new {
                guard !new.prompt.tutorTrim.isEmpty,
                      new.prompt.utf16.count <= 1800, new.reason.utf16.count <= 800,
                      new.solution.utf16.count <= 6000, new.topic.utf16.count <= 80,
                      new.attempt.utf16.count <= 1200 else { throw TutorError("请精简题目或清理旧卡片。") }
                var pictures = image.map { [QuestionPicture(data: $0, kind: .ink)] } ?? []
                if let photo { pictures.append(photo) }
                let saved = try db.saveUnique(new, pictures: pictures, historical: previous != nil)
                if previous == nil, new.origin.turn == new.id {
                    try db.mark("turn-" + new.id.uuidString, id: saved)
                }
            } else { try db.remove(id) }
        }
        return try previews ? db.previews() : read(scope)
    }
}

struct TutorMistakeBook: View {
    let page: TutorPracticeSheet
    @ObservedObject var library: Library
    let locate: ((SearchHit) -> Void)?
    let compose: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var workspace: String?
    @State private var cards: [TutorMistake] = []
    @State private var selection: [UUID] = []
    @State private var query = ""
    @State private var dueOnly = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack(path: $selection) {
            Group {
                switch page {
                case .library: catalog
                case .save(let turn, let focus):
                    TutorMistakeEditor(turn: turn, focus: focus, book: library.current.id) { item, image in
                        let previous = cards.first { $0.id == turn.id } ?? cards.first {
                            ($0.origin.turn == turn.id || $0.otherSources?.contains(where: { $0.turn == turn.id }) == true)
                                && $0.comparisonText == item.comparisonText
                        }
                        var updated = previous ?? item
                        updated.prompt = item.prompt
                        updated.solution = item.solution
                        updated.reason = item.reason
                        if !item.attempt.isEmpty { updated.attempt = item.attempt }
                        if updated.extractedProblem == nil { updated.extractedProblem = item.extractedProblem }
                        if updated.extractedWork == nil { updated.extractedWork = item.extractedWork }
                        updated.topic = item.topic
                        updated.isCard = item.isCard
                        updated.outcome = item.isCard ? .studying : .wrong
                        store(previous, updated, image)
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .disabled(busy || workspace == nil)
        .task {
            let scope = library.workspace
            do {
                let list = try await TutorMistakeStore.shared.read(scope)
                guard scope == library.workspace, !Task.isCancelled else { return }
                workspace = scope
                cards = list
            } catch { self.error = error.localizedDescription }
        }
        .onChange(of: library.workspace) { _, _ in dismiss() }
        .alert("错题本", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("完成") { if workspace == nil { dismiss() } }
        } message: { Text(verbatim: error ?? "") }
    }

    private var catalog: some View {
        let now = Date()
        let cards = self.cards.filter { $0.wasWrong || $0.isCard }
        let due = cards.filter { $0.due <= now }
        let matches = (dueOnly ? due : cards).filter { item in
            query.isEmpty || item.prompt.localizedStandardContains(query) ||
                item.reason.localizedStandardContains(query) || item.topic.localizedStandardContains(query)
        }
        return List {
            if !cards.isEmpty {
                Section {
                    Picker("复习范围", selection: $dueOnly) {
                        Text("全部").tag(false)
                        Text("待复习").tag(true)
                    }.pickerStyle(.segmented)
                    if let next = due.first, query.isEmpty {
                        Button { selection.append(next.id) } label: {
                            HStack {
                                Label("开始复习", systemImage: "play.circle.fill")
                                Spacer()
                                Text(verbatim: String(due.count)).monospacedDigit()
                            }
                        }
                    }
                }
                if matches.isEmpty {
                    ContentUnavailableView("暂无符合条件的题目", systemImage: "checkmark.circle")
                }
                ForEach(matches) { item in
                    HStack {
                        NavigationLink(value: item.id) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(verbatim: item.topic.isEmpty ? item.prompt : item.topic).font(.headline).lineLimit(2)
                                if !item.topic.isEmpty { Text(verbatim: item.prompt).font(.subheadline).lineLimit(2) }
                                HStack {
                                    Image(systemName: item.isCard ? "rectangle.stack" : "pencil.and.list.clipboard")
                                    if item.due <= now { Text("待复习") }
                                    else { Text(item.due, style: .relative) }
                                    Spacer()
                                    if item.misses > 0 {
                                        Label(String(item.misses), systemImage: "arrow.counterclockwise")
                                    }
                                }.font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        QuestionDeleteButton(card: item) { store(item, nil) }
                    }.buttonStyle(.borderless)
                }
            }
        }
        .overlay {
            if cards.isEmpty {
                ContentUnavailableView("暂无错题", systemImage: "rectangle.stack",
                                       description: Text("从助教回答的更多菜单添加错题或复习卡。"))
            }
        }
        .navigationTitle("错题本")
        .searchable(text: $query, prompt: "搜索题目、知识点或错因")
        .navigationDestination(for: UUID.self) { id in
            if let card = cards.first(where: { $0.id == id }), let workspace {
                TutorCardReview(card: card, workspace: workspace, locate: locate == nil ? nil : { open(card) },
                                variation: { if workspace == library.workspace { dismiss(); compose(card.variant) } },
                                save: { updated in store(card, updated) }, remove: { store(card, nil) })
                    .id(id)
            }
        }
    }

    private func open(_ card: TutorMistake) {
        guard library.workspace == workspace, let book = library.books.first(where: { !$0.archived && $0.id == card.book }) else {
            error = String(localized: "原画板已移走或已归档。")
            return
        }
        let point = card.origin.bounds.map { CGPoint(x: $0.midX, y: $0.midY) } ?? Board().center
        let hit = SearchHit(book: book, snippet: card.prompt, label: book.name, point: point,
                            block: card.origin.block, page: card.origin.page, bounds: card.origin.bounds)
        dismiss()
        locate?(hit)
    }

    private func store(_ before: TutorMistake?, _ next: TutorMistake?, _ image: Data? = nil) {
        guard let workspace, workspace == library.workspace, !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let list = try await TutorMistakeStore.shared.change(workspace, previous: before, new: next, image: image)
                guard library.workspace == workspace else { return }
                cards = list
                selection = []
                if case .save = page { dismiss() }
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct TutorMistakeEditor: View {
    let turn: TutorTurn
    let focus: TutorFocus?
    let book: UUID
    let save: (TutorMistake, Data?) -> Void
    @State private var prompt = ""
    @State private var reason = ""
    @State private var topic = ""
    @State private var solution = ""
    @State private var attempt = ""
    @State private var includeImage = true
    @State private var flashcard = false

    private var valid: Bool {
        !prompt.tutorTrim.isEmpty && !solution.tutorTrim.isEmpty &&
            prompt.utf16.count <= 1800 && solution.utf16.count <= 6000 &&
            reason.utf16.count <= 800 && topic.utf16.count <= 80 && attempt.utf16.count <= 1200
    }

    var body: some View {
        Form {
            Picker("类型", selection: $flashcard) {
                Text("错题").tag(false)
                Text("复习卡").tag(true)
            }.pickerStyle(.segmented)
            Section {
                TextField("知识点", text: $topic)
                TextField("题目", text: $prompt, axis: .vertical).lineLimit(2...8)
                if let focus {
                    Toggle("保留圈选预览", isOn: $includeImage)
                    if includeImage {
                        Image(uiImage: focus.image).resizable().scaledToFit().frame(maxHeight: 180)
                            .accessibilityLabel("圈选笔迹")
                    }
                }
            }
            Section {
                TextField("我之前的解答", text: $attempt, axis: .vertical).lineLimit(2...8)
                if !flashcard { TextField("我之前错在哪里", text: $reason, axis: .vertical).lineLimit(2...5) }
                TextField("订正或答案", text: $solution, axis: .vertical).lineLimit(3...12)
                if !valid { Text("请精简题目或清理旧卡片。").foregroundStyle(.secondary) }
            } footer: {
                Text("仅保存在当前用户的本机错题本。复习时会先隐藏订正和答案。")
            }
        }
        .navigationTitle("加入错题本")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    var card = TutorMistake(id: turn.id, book: book, bounds: turn.anchor, prompt: prompt.tutorTrim,
                                            reason: flashcard ? "" : reason.tutorTrim, solution: solution.tutorTrim)
                    card.confirmedQuestion = true
                    card.topic = topic.tutorTrim
                    card.attempt = attempt.tutorTrim
                    let extraction = QuestionExtraction.parse(turn.answer).first
                    card.extractedProblem = extraction?.problem
                    card.extractedWork = extraction?.work
                    card.created = .now
                    if let ref = turn.references?.first {
                        card.source = QuestionSource(book: book, block: ref.blockID, page: ref.page, bounds: turn.anchor, turn: turn.id)
                    }
                    card.isCard = flashcard
                    save(card, includeImage ? focus?.image.jpegData(compressionQuality: 0.78) : nil)
                }.disabled(!valid)
            }
        }
        .onAppear {
            let body = TutorAnswer.split(turn.answer).body
            let extraction = QuestionExtraction.parse(body).first
            let problem = extraction?.problem ?? TutorMistake.field(["原题", "原題", "original problem", "problem", "question"], in: body)
            attempt = extraction?.work ?? QuestionIntake.events(turn, book: book).first?.card.attempt ?? ""
            let checked = focus?.formula.tutorTrim ?? ""
            prompt = (problem ?? (checked.isEmpty ? turn.question : checked)).tutorLimit(1800)
            topic = (TutorMistake.field(["知识点", "知識點", "topic", "concept"], in: body) ?? "").tutorLimit(80)
            reason = (TutorMistake.field(["错因", "錯因", "error", "mistake", "cause"], in: body) ?? "").tutorLimit(800)
            if let error = extraction?.reason { reason = error }
            solution = extraction?.correction ?? body.tutorLimit(6000)
        }
    }
}

struct TutorCardReview: View {
    let card: TutorMistake
    let workspace: String
    let locate: (() -> Void)?
    let variation: () -> Void
    let save: (TutorMistake) -> Void
    let remove: () -> Void
    var sourceAction: ((QuestionSource) -> Void)?
    var listen: (() -> Void)?
    var sourceTitle: ((QuestionSource) -> String)?

    @State private var revealed = false
    @State private var scratch = PKCanvasView()
    @State private var attempt = ""
    @State private var photos = [QuestionPicture]()
    @State private var zoomed: QuestionPicture?

    var body: some View {
        Form {
            Section("题目") {
                if card.extractedProblem == card.prompt {
                    Label("AI 原题提取", systemImage: "text.viewfinder").font(.caption).foregroundStyle(.secondary)
                }
                if card.state == .check {
                    Label("识别结果待核对", systemImage: "text.magnifyingglass")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                TutorMarkdown(source: card.prompt)
                if let problem = card.extractedProblem, problem != card.prompt {
                    DisclosureGroup("AI 原题提取") { TutorMarkdown(source: problem) }
                }
                ForEach(photos.filter { $0.kind != .capture }) { photo in
                    QuestionImageRow(photo: photo) { zoomed = photo }
                }
                if let locate {
                    if let sourceTitle {
                        Button(action: locate) {
                            VStack(alignment: .leading, spacing: 4) {
                                Label("回到原题", systemImage: "arrow.up.right.square")
                                Text(verbatim: sourceTitle(card.origin)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        Button("回到原题", systemImage: "arrow.up.right.square", action: locate)
                    }
                }
                if let listen, card.origin.bounds != nil {
                    Button("回听这道题", systemImage: "waveform", action: listen)
                }
                if let sourceAction, let links = card.otherSources, !links.isEmpty {
                    Menu("其他来源") {
                        ForEach(links.indices, id: \.self) { index in
                            Button {
                                sourceAction(links[index])
                            } label: {
                                Text(verbatim: sourceTitle?(links[index]) ?? String(localized: "来源 \(index + 1)"))
                            }
                        }
                    }
                }
            }
            Section {
                TextField("先写下你的解答", text: $attempt, axis: .vertical).lineLimit(2...8)
            }
            Section("手写解答") {
                QuestionScratch(view: scratch).frame(height: 210)
                Button("清空草稿") { scratch.drawing = PKDrawing() }
            }
            if revealed {
                Section("我之前的解答") {
                    ForEach(photos.filter { $0.kind == .capture }) { photo in
                        QuestionImageRow(photo: photo) { zoomed = photo }
                    }
                    if let work = card.extractedWork {
                        Label("AI 手写提取", systemImage: "pencil.and.outline").font(.caption).foregroundStyle(.secondary)
                        TutorMarkdown(source: work)
                    }
                    if !card.attempt.isEmpty && card.attempt != card.extractedWork {
                        TutorMarkdown(source: card.attempt)
                    }
                    if card.extractedWork == nil && card.attempt.isEmpty &&
                        !photos.contains(where: { $0.kind == .capture || $0.kind == .ink }) &&
                        !(card.attempts ?? []).contains(where: { $0.ink != nil || !$0.response.isEmpty }) {
                        Text("尚未记录解答").foregroundStyle(.secondary)
                    }
                    if let attempts = card.attempts, !attempts.isEmpty {
                        DisclosureGroup("作答记录") {
                            ForEach(attempts.indices.reversed(), id: \.self) { i in
                                QuestionAttemptRow(item: attempts[i])
                            }
                        }
                    }
                }
                Section("我之前错在哪里") {
                    if !card.reason.isEmpty { TutorMarkdown(source: card.reason) }
                    else { Text("暂无明确错因").foregroundStyle(.secondary) }
                }
                Section("订正或答案") {
                    if card.solution.isEmpty { Text("尚未填写答案").foregroundStyle(.secondary) }
                    else { TutorMarkdown(source: card.solution) }
                    if let notes = card.followups, !notes.isEmpty {
                        DisclosureGroup("追问与讲解") {
                            ForEach(notes.indices, id: \.self) { i in TutorMarkdown(source: notes[i]) }
                        }
                    }
                }
                Section("这次掌握得怎样？") {
                    Button("再练一次") { rate(.again) }
                    Button("有点难") { rate(.difficult) }
                    Button("答对了") { rate(.correct) }
                }
                Section {
                    Button("准备一道变式题", systemImage: "wand.and.stars", action: variation)
                } footer: { Text("只将题目和知识点填入助教输入框，由你确认发送。") }
            } else {
                Button("查看我的解答、错因和订正") { revealed = true }
                    .accessibilityIdentifier("question-reveal")
            }
        }
        .navigationTitle(LocalizedStringKey(card.isCard ? "复习卡" : card.state.rawValue))
        .toolbar {
            ToolbarItem(placement: .destructiveAction) { QuestionDeleteButton(card: card, action: remove) }
        }
        .task(id: card.id) {
            if let list = try? await TutorMistakeStore.shared.pictures(workspace, id: card.id), !Task.isCancelled {
                photos = list
            }
        }
        .sheet(item: $zoomed) { photo in
            NavigationStack {
                if let image = UIImage(data: photo.data) {
                    QuestionZoomImage(image: image).accessibilityLabel(photo.title)
                    .navigationTitle(photo.title).navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("关闭") { zoomed = nil } }
                }
            }
        }
    }

    private func rate(_ rating: TutorMistake.Grade) {
        var updated = card
        updated.grade(rating, attempt: attempt)
        if !scratch.drawing.strokes.isEmpty, let count = updated.attempts?.count, count > 0 {
            updated.attempts?[count - 1].ink = scratch.drawing.dataRepresentation()
        }
        save(updated)
    }
}

private struct QuestionScratch: UIViewRepresentable {
    let view: PKCanvasView
    func makeUIView(context: Context) -> PKCanvasView {
        view.drawingPolicy = .anyInput
        view.tool = PKInkingTool(.pen, color: .black, width: 3)
        view.isScrollEnabled = false
        return view
    }
    func updateUIView(_ view: PKCanvasView, context: Context) {}
}

struct QuestionDeleteButton: View {
    let card: TutorMistake
    let action: () -> Void
    @State private var confirming = false

    var body: some View {
        Button(role: .destructive) { confirming = true } label: {
            Image(systemName: "trash").foregroundStyle(.red)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("删除题目")
        .accessibilityValue(Text(verbatim: card.prompt.tutorLimit(100)))
        .accessibilityIdentifier("question-delete-\(card.id)")
        .alert("删除题目？", isPresented: $confirming) {
            Button("删除题目", role: .destructive, action: action)
            Button("取消", role: .cancel) {}
        } message: {
            Text(verbatim: card.prompt.tutorLimit(100) + "\n" +
                 String(localized: "题目和复习记录将被移除，白板上的笔迹会保留。"))
        }
    }
}

private extension QuestionPicture {
    var title: String {
        switch kind {
        case .photo: return String(localized: "原题照片")
        case .ink: return String(localized: "手写原稿")
        case .attachment: return String(localized: "原题附件")
        case .capture: return String(localized: "作答时的画面")
        case .pdf:
            if let page { return "PDF · " + String(localized: "第 \(page) 页") }
            return "PDF"
        }
    }
}

private struct QuestionImageRow: View {
    let photo: QuestionPicture
    let open: () -> Void
    @State private var thumbnail: UIImage?
    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(verbatim: photo.title).font(.subheadline.weight(.medium))
                    Spacer()
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                }
                if let thumbnail {
                    Image(uiImage: thumbnail).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 240)
                        .accessibilityHidden(true)
                }
            }
        }
        .task(id: photo.id) {
            thumbnail = Documents.thumbnail(photo.data, maxPixel: 900)
        }
    }
}

private struct QuestionAttemptRow: View {
    let item: QuestionAttempt
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(LocalizedStringKey(item.result.rawValue)).font(.subheadline.bold())
                Spacer()
                Text(item.date, style: .date).font(.caption).foregroundStyle(.secondary)
            }
            if !item.response.isEmpty { TutorMarkdown(source: item.response) }
            if let bytes = item.ink, let drawing = try? PKDrawing(data: bytes), !drawing.strokes.isEmpty {
                Image(uiImage: drawing.image(from: drawing.bounds.insetBy(dx: -5, dy: -5), scale: 1))
                    .resizable().scaledToFit().frame(maxHeight: 180).accessibilityLabel("手写解答")
            }
            if !item.feedback.isEmpty { Text(verbatim: item.feedback).foregroundStyle(.secondary) }
        }
    }
}


private struct QuestionZoomImage: UIViewRepresentable {
    let image: UIImage
    final class ZoomView: UIScrollView, UIScrollViewDelegate {
        let picture = UIImageView()
        private var lastSize = CGSize.zero
        override func layoutSubviews() {
            super.layoutSubviews()
            let size = bounds.size
            guard size != lastSize, min(size.width, size.height) > 0, let image = picture.image else { return }
            lastSize = size
            zoomScale = 1
            picture.frame = CGRect(origin: .zero, size: Documents.fit(image.size, in: size))
            contentSize = picture.frame.size
            scrollViewDidZoom(self)
        }
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            let x = max(0, (bounds.width - contentSize.width) / 2)
            let y = max(0, (bounds.height - contentSize.height) / 2)
            contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
        }
    }

    func makeUIView(context: Context) -> ZoomView {
        let view = ZoomView()
        view.delegate = view
        view.contentInsetAdjustmentBehavior = .never
        view.maximumZoomScale = 6
        view.picture.image = image
        view.addSubview(view.picture)
        return view
    }
    func updateUIView(_ view: ZoomView, context: Context) {}
}
