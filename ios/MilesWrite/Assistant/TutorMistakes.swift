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
    var created: Date?
    var hasPicture: Bool?

    mutating func grade(_ rating: Grade, attempt: String, now: Date = Date()) {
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

    private func imageURL(_ scope: String, id: UUID) -> URL {
        folder(scope).appending(path: id.uuidString + ".jpg")
    }

    func picture(_ scope: String, id: UUID) throws -> Data? {
        do { return try Data(contentsOf: imageURL(scope, id: id)) }
        catch CocoaError.fileReadNoSuchFile { return nil }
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

    @discardableResult
    func change(_ scope: String, previous: TutorMistake?, new: TutorMistake?, image: Data? = nil, previews: Bool = false) throws -> [TutorMistake] {
        let db = try ledger(scope)
        let id = try db.transaction {
            guard let id = previous?.id ?? new?.id, try db.cards(id: id).first == previous, new == nil || new?.id == id
            else { throw TutorError("这道题已保存或已更改，请重新打开错题本。") }
            if let new {
                guard !new.prompt.tutorTrim.isEmpty,
                      new.prompt.utf16.count <= 1800, new.reason.utf16.count <= 800,
                      new.solution.utf16.count <= 6000, new.topic.utf16.count <= 80,
                      new.attempt.utf16.count <= 1200 else { throw TutorError("请精简题目或清理旧卡片。") }
                if let image {
                    guard image.count <= 1_500_000 else { throw TutorError("图片过大，请取消保存预览。") }
                    try image.write(to: imageURL(scope, id: id), options: [.atomic, .completeFileProtection])
                }
                try db.put(new)
            } else { try db.remove(id) }
            return id
        }
        let photo = imageURL(scope, id: id)
        if new == nil, FileManager.default.fileExists(atPath: photo.path) { try FileManager.default.removeItem(at: photo) }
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
    @State private var deleting: TutorMistake?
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
                        let previous = cards.first { $0.id == turn.id || $0.origin.turn == turn.id ||
                            $0.otherSources?.contains(where: { $0.turn == turn.id }) == true }
                        var updated = previous ?? item
                        updated.prompt = item.prompt
                        updated.solution = item.solution
                        updated.reason = item.reason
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
        .confirmationDialog("删除这张复习卡？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { item in
            Button("删除", role: .destructive) { store(item, nil) }
            Button("取消", role: .cancel) {}
        }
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
                    .swipeActions {
                        Button("删除", role: .destructive) { deleting = item }
                    }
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
                                save: { updated in store(card, updated) })
                    .id(id)
            }
        }
    }

    private func open(_ card: TutorMistake) {
        guard library.workspace == workspace, let book = library.books.first(where: { !$0.archived && $0.id == card.book }) else {
            error = String(localized: "原画板已移走或已归档。")
            return
        }
        let point = card.bounds.map { CGPoint(x: $0.midX, y: $0.midY) } ?? .zero
        let hit = SearchHit(book: book, snippet: card.prompt, label: book.name, point: point,
                            block: nil, page: nil, bounds: card.bounds)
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
    @State private var includeImage = true
    @State private var flashcard = false

    private var valid: Bool {
        !prompt.tutorTrim.isEmpty && !solution.tutorTrim.isEmpty &&
            prompt.utf16.count <= 1800 && solution.utf16.count <= 6000 &&
            reason.utf16.count <= 800 && topic.utf16.count <= 80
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
                if !flashcard { TextField("错因", text: $reason, axis: .vertical).lineLimit(2...5) }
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
                    card.topic = topic.tutorTrim
                    card.isCard = flashcard
                    save(card, includeImage ? focus?.image.jpegData(compressionQuality: 0.78) : nil)
                }.disabled(!valid)
            }
        }
        .onAppear {
            let body = TutorAnswer.split(turn.answer).body
            let problem = TutorMistake.field(["原题", "原題", "original problem", "problem", "question"], in: body)
            let checked = focus?.formula.tutorTrim ?? ""
            prompt = (problem ?? (checked.isEmpty ? turn.question : checked)).tutorLimit(1800)
            topic = (TutorMistake.field(["知识点", "知識點", "topic", "concept"], in: body) ?? "").tutorLimit(80)
            reason = (TutorMistake.field(["错因", "錯因", "error", "mistake", "cause"], in: body) ?? "").tutorLimit(800)
            solution = body.tutorLimit(6000)
        }
    }
}

struct TutorCardReview: View {
    let card: TutorMistake
    let workspace: String
    let locate: (() -> Void)?
    let variation: () -> Void
    let save: (TutorMistake) -> Void
    var sourceAction: ((QuestionSource) -> Void)?

    @State private var revealed = false
    @State private var scratch = PKCanvasView()
    @State private var attempt = ""
    @State private var image: UIImage?

    var body: some View {
        Form {
            Section {
                Text(verbatim: card.prompt).textSelection(.enabled)
                if let image {
                    Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 230)
                        .accessibilityLabel("圈选笔迹")
                }
                if let locate { Button("回到原题", systemImage: "arrow.up.right.square", action: locate) }
                if let sourceAction, let links = card.otherSources, !links.isEmpty {
                    Menu("其他来源") {
                        ForEach(links.indices, id: \.self) { index in
                            Button("来源 \(index + 1)") { sourceAction(links[index]) }
                        }
                    }
                }
                TextField("先写下你的解答", text: $attempt, axis: .vertical).lineLimit(2...8)
            }
            Section("手写解答") {
                QuestionScratch(view: scratch).frame(height: 210)
                Button("清空草稿") { scratch.drawing = PKDrawing() }
            }
            if revealed {
                Section("订正或答案") {
                    if !card.reason.isEmpty { Text(verbatim: card.reason).foregroundStyle(.secondary) }
                    if card.solution.isEmpty { Text("尚未填写答案").foregroundStyle(.secondary) }
                    else { TutorMarkdown(source: card.solution) }
                    if let notes = card.followups, !notes.isEmpty {
                        DisclosureGroup("追问与讲解") {
                            ForEach(notes.indices, id: \.self) { i in Text(verbatim: notes[i]) }
                        }
                    }
                    if let attempts = card.attempts, !attempts.isEmpty {
                        DisclosureGroup("作答记录") {
                            ForEach(attempts.indices.reversed(), id: \.self) { i in
                                let item = attempts[i]
                                Text(LocalizedStringKey(item.result.rawValue)).font(.headline)
                                Text(item.date, style: .date).font(.caption)
                                if !item.response.isEmpty { Text(verbatim: item.response) }
                                if let bytes = item.ink, let drawing = try? PKDrawing(data: bytes) {
                                    Image(uiImage: drawing.image(from: drawing.bounds.insetBy(dx: -5, dy: -5), scale: 1))
                                        .resizable().scaledToFit().frame(maxHeight: 180)
                                }
                            }
                        }
                    }
                    if !card.attempt.isEmpty {
                        DisclosureGroup("上次作答") { Text(verbatim: card.attempt) }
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
                Button("查看答案") { revealed = true }
            }
        }
        .navigationTitle(LocalizedStringKey(card.isCard ? "复习卡" : card.state.rawValue))
        .task(id: card.id) {
            if let data = try? await TutorMistakeStore.shared.picture(workspace, id: card.id) {
                image = UIImage(data: data)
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
