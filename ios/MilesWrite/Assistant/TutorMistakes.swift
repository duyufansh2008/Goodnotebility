import SwiftUI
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

    mutating func grade(_ rating: Grade, attempt: String, now: Date = Date()) {
        self.attempt = attempt.tutorTrim.tutorLimit(1200)
        reviews += 1
        switch rating {
        case .again:
            step = 0
            misses += 1
            due = now.addingTimeInterval(10 * 60)
        case .difficult:
            step = max(0, step - 1)
            due = now.addingTimeInterval(86_400)
        case .correct:
            let days = [1, 3, 7, 14, 30, 60, 90]
            let index = min(max(0, step), days.count - 1)
            due = now.addingTimeInterval(86_400 * Double(days[index]))
            step = min(index + 1, days.count - 1)
        }
    }

    /// This is only a prefill. Nothing is stored until the student has
    /// reviewed the question, error and correction in the sheet.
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

    private func folder(_ scope: String) -> URL {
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

    func read(_ scope: String) throws -> [TutorMistake] {
        do {
            let data = try Data(contentsOf: folder(scope).appending(path: "Cards.plist"))
            let cards = try PropertyListDecoder().decode([TutorMistake].self, from: data)
            guard Set(cards.map(\.id)).count == cards.count else { throw CocoaError(.fileReadCorruptFile) }
            return cards.sorted { $0.due < $1.due }
        } catch CocoaError.fileReadNoSuchFile { return [] }
    }

    @discardableResult
    func change(_ scope: String, previous: TutorMistake?, new: TutorMistake?, image: Data? = nil) throws -> [TutorMistake] {
        var cards = try read(scope)
        guard let id = previous?.id ?? new?.id,
              cards.first(where: { $0.id == id }) == previous, new == nil || new?.id == id
        else { throw TutorError("这道题已保存或已更改，请重新打开错题本。") }
        cards.removeAll { $0.id == id }
        if let new {
            guard cards.count < 512, !new.prompt.tutorTrim.isEmpty, !new.solution.tutorTrim.isEmpty,
                  new.prompt.utf16.count <= 1800, new.reason.utf16.count <= 800,
                  new.solution.utf16.count <= 6000, new.topic.utf16.count <= 80,
                  new.attempt.utf16.count <= 1200 else { throw TutorError("请精简题目或清理旧卡片。") }
            cards.append(new)
        }
        var directory = folder(scope)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var properties = URLResourceValues()
        properties.isExcludedFromBackup = true
        try directory.setResourceValues(properties)
        let photo = imageURL(scope, id: id)
        if let image, previous == nil {
            guard image.count <= 1_500_000 else { throw TutorError("图片过大，请取消保存预览。") }
            try image.write(to: photo, options: [.atomic, .completeFileProtection])
        }
        do {
            try PropertyListEncoder().encode(cards)
                .write(to: directory.appending(path: "Cards.plist"), options: [.atomic, .completeFileProtection])
        } catch {
            if image != nil && previous == nil { try? FileManager.default.removeItem(at: photo) }
            throw error
        }
        if new == nil, FileManager.default.fileExists(atPath: photo.path) { try FileManager.default.removeItem(at: photo) }
        return cards.sorted { $0.due < $1.due }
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
                        store(nil, item, image)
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
                if before == nil { dismiss() }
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

private struct TutorCardReview: View {
    let card: TutorMistake
    let workspace: String
    let locate: (() -> Void)?
    let variation: () -> Void
    let save: (TutorMistake) -> Void

    @State private var revealed = false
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
                TextField("先写下你的解答", text: $attempt, axis: .vertical).lineLimit(2...8)
            }
            if revealed {
                Section("订正或答案") {
                    if !card.reason.isEmpty { Text(verbatim: card.reason).foregroundStyle(.secondary) }
                    TutorMarkdown(source: card.solution)
                    if !card.attempt.isEmpty {
                        DisclosureGroup("上次作答") { Text(verbatim: card.attempt) }
                    }
                }
                Section("这次掌握得怎样？") {
                    Button("再练一次") { rate(.again) }
                    Button("有点难") { rate(.difficult) }
                    Button("已掌握") { rate(.correct) }
                }
                Section {
                    Button("准备一道变式题", systemImage: "wand.and.stars", action: variation)
                } footer: { Text("只将题目和知识点填入助教输入框，由你确认发送。") }
            } else {
                Button("查看答案") { revealed = true }
            }
        }
        .navigationTitle(LocalizedStringKey(card.isCard ? "复习卡" : "错题"))
        .task(id: card.id) {
            if let data = try? await TutorMistakeStore.shared.picture(workspace, id: card.id) {
                image = UIImage(data: data)
            }
        }
    }

    private func rate(_ rating: TutorMistake.Grade) {
        var updated = card
        updated.grade(rating, attempt: attempt)
        save(updated)
    }
}
