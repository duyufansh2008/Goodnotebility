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
        return String(localized: "请根据下面的知识点和原题设计一道难度相近的变式题。先出题，等我作答后再讲解。", table: "Questions") + "\n" + subject.tutorLimit(1600)
    }
}

/// Metadata and optional local crops are kept apart. Revising a single score
/// does not decode the photos of every saved question. Never forward a crop
/// to the tutor when building the next practice prompt.
actor TutorMistakeStore {
    static let shared: TutorMistakeStore = {
        #if DEBUG && targetEnvironment(simulator)
        // The question ledger normally lives outside Library. Keep the entire
        // synthetic review, including the whiteboard, in the same temporary root.
        if let id = ProcessInfo.processInfo.environment["MW_UI_ANSWER_B"] {
            guard let fixture = OpeningUITestFixture.active, fixture.b.uuidString == id else {
                fatalError("Missing isolated review library")
            }
            return TutorMistakeStore(root: fixture.root)
        }
        #endif
        return TutorMistakeStore()
    }()
    private let root: URL

    init(root: URL = .applicationSupportDirectory) { self.root = root }

    private var database: (String, QuestionLedger)?
    private var reviewSessions = [QuestionReviewTicket.Route: (ticket: QuestionReviewTicket, lastWrite: UInt64)]()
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
        try ledger(scope).firstPictureData(id)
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

    func openReviewDraft(_ scope: String, card: TutorMistake,
                         access: QuestionReviewAccess = QuestionReviewAccess()) async throws -> (QuestionReviewTicket, QuestionReviewDraft?) {
        try Task.checkCancellation()
        guard await access.admitsCurrentOwner() else { throw CancellationError() }
        try Task.checkCancellation()
        let route = QuestionReviewTicket.Route(workspace: scope, card: card.id)
        let db = try ledger(scope)
        let result = try db.transaction {
            guard access.isAllowed else { throw CancellationError() }
            guard let revision = try db.reviewRevision(card.id, matching: card) else { throw changedReview() }
            let ticket = QuestionReviewTicket(route: route, revision: revision, session: UUID(), access: access)
            return (ticket, try db.reviewDraft(ticket))
        }
        guard access.isAllowed else { throw CancellationError() }
        if let previous = reviewSessions[route]?.ticket, previous.access !== access { previous.access.revoke() }
        reviewSessions[route] = (result.0, 0)
        return result
    }

    func saveReviewDraft(_ value: QuestionReviewDraft, ticket: QuestionReviewTicket, sequence: UInt64) async throws {
        try Task.checkCancellation()
        guard await ticket.access.admitsCurrentOwner() else { throw changedReview() }
        try Task.checkCancellation()
        guard ticket.access.isAllowed, let active = reviewSessions[ticket.route], active.ticket == ticket else { throw changedReview() }
        guard sequence > active.lastWrite else { return }
        let db = try ledger(ticket.route.workspace)
        try db.transaction {
            guard try db.reviewRevision(ticket.route.card) == ticket.revision, ticket.access.isAllowed
            else { throw changedReview() }
            // Once this write starts it can only affect the authorized old
            // workspace, never whichever account subsequently becomes active.
            try db.putReviewDraft(value, ticket: ticket)
        }
        reviewSessions[ticket.route] = (ticket, sequence)
    }

    func closeReviewDraft(_ ticket: QuestionReviewTicket) {
        if reviewSessions[ticket.route]?.ticket == ticket {
            ticket.access.revoke()
            reviewSessions[ticket.route] = nil
        }
    }

    private func changedReview() -> TutorError {
        TutorError(String(localized: "题目已更改。请回到题目本重新打开。", table: "Questions"))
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
                photo: QuestionPicture? = nil, previews: Bool = false,
                reviewDraft: QuestionReviewTicket? = nil) async throws -> [TutorMistake] {
        if let reviewDraft, !(await reviewDraft.access.admitsCurrentOwner()) { throw changedReview() }
        let db = try ledger(scope)
        try db.transaction {
            guard let id = previous?.id ?? new?.id, try db.cards(id: id).first == previous, new == nil || new?.id == id
            else { throw TutorError("这道题已保存或已更改，请重新打开错题本。", table: "Questions") }
            if let ticket = reviewDraft {
                guard let previous, let new, new.reviews == previous.reviews + 1,
                      ticket.route.workspace == scope, ticket.route.card == id,
                      reviewSessions[ticket.route]?.ticket == ticket,
                      try db.reviewRevision(id) == ticket.revision, ticket.access.isAllowed else { throw changedReview() }
            }
            if let new {
                guard !new.prompt.tutorTrim.isEmpty,
                      new.prompt.utf16.count <= 1800, new.reason.utf16.count <= 800,
                      new.solution.utf16.count <= 6000, new.topic.utf16.count <= 80,
                      new.attempt.utf16.count <= 1200 else { throw TutorError("请精简题目或清理旧卡片。", table: "Questions") }
                var pictures = image.map { [QuestionPicture(data: $0, kind: .ink)] } ?? []
                if let photo { pictures.append(photo) }
                if let reviewDraft, !reviewDraft.access.isAllowed { throw changedReview() }
                let saved = try db.saveUnique(new, pictures: pictures, historical: previous != nil)
                if previous == nil, new.origin.turn == new.id {
                    try db.mark("turn-" + new.id.uuidString, id: saved)
                }
            } else { try db.remove(id) }
            if let reviewDraft { try db.removeReviewDraft(reviewDraft) }
        }
        // The score and draft consumption already committed together, even if
        // refreshing the catalog fails. A later edit cannot revive this attempt.
        if let reviewDraft { closeReviewDraft(reviewDraft) }
        do { return try previews ? db.previews() : read(scope) }
        catch {
            if reviewDraft != nil { throw QuestionReviewRefreshFailure.ratingRecorded }
            throw error
        }
    }
}

enum QuestionReviewRefreshFailure: LocalizedError, Equatable {
    case ratingRecorded

    var errorDescription: String? {
        String(localized: "评分已保存，但暂时无法刷新列表。请重新打开后查看。", table: "Questions")
    }
}

struct TutorMistakeBook: View {
    let page: TutorPracticeSheet
    @ObservedObject var library: Library
    @ObservedObject var account: CloudAccount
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
                if selection.isEmpty {
                    ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .interactiveDismissDisabled(!selection.isEmpty)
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
        .onChange(of: account.generation) { _, _ in dismiss() }
        .onChange(of: account.workspaceLocked) { _, locked in if locked { dismiss() } }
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
                                       description: Text("从助教回答的更多菜单添加错题或复习卡。", tableName: "Questions"))
            }
        }
        .navigationTitle("错题本")
        .searchable(text: $query, prompt: "搜索题目、知识点或错因")
        .navigationDestination(for: UUID.self) { id in
            if let card = cards.first(where: { $0.id == id }), let workspace {
                TutorCardReview(card: card, workspace: workspace, library: library, account: account,
                                locate: locate == nil ? nil : { open(card) },
                                variation: { if workspace == library.workspace { dismiss(); compose(card.variant) } },
                                save: { updated, draft in store(card, updated, reviewDraft: draft) }, remove: { store(card, nil) },
                                closeLabel: "返回", close: { if selection.last == card.id { selection.removeLast() } })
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
                            block: card.origin.block, page: card.origin.page, questionSheet: card.origin.sheet, bounds: card.origin.bounds)
        dismiss()
        locate?(hit)
    }

    private func store(_ before: TutorMistake?, _ next: TutorMistake?, _ image: Data? = nil,
                       reviewDraft: QuestionReviewTicket? = nil) {
        guard let workspace, workspace == library.workspace, !account.workspaceLocked, !busy else { return }
        let generation = account.generation
        busy = true
        Task {
            defer { busy = false }
            guard library.workspace == workspace, account.generation == generation, !account.workspaceLocked else { return }
            do {
                let list = try await TutorMistakeStore.shared.change(workspace, previous: before, new: next,
                                                                   image: image, reviewDraft: reviewDraft)
                guard library.workspace == workspace, account.generation == generation, !account.workspaceLocked else { return }
                cards = list
                selection = []
                if case .save = page { dismiss() }
            } catch let receipt as QuestionReviewRefreshFailure {
                guard library.workspace == workspace, account.generation == generation, !account.workspaceLocked else { return }
                selection = []
                self.error = receipt.localizedDescription
            } catch {
                guard library.workspace == workspace, account.generation == generation, !account.workspaceLocked else { return }
                self.error = error.localizedDescription
            }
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
                if !valid { Text("请精简题目或清理旧卡片。", tableName: "Questions").foregroundStyle(.secondary) }
            } footer: {
                Text("仅保存在当前用户的本机错题本。复习时会先隐藏订正和答案。", tableName: "Questions")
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

@MainActor
private enum QuestionReviewDraftWrites {
    private struct Pending {
        let id: UUID
        let task: Task<Void, Never>
    }

    private static var pending = [QuestionReviewTicket.Route: Pending]()

    static func wait(for route: QuestionReviewTicket.Route) async {
        await pending[route]?.task.value
    }

    static func enqueue(_ route: QuestionReviewTicket.Route, _ write: @escaping @MainActor () async -> Void) {
        let previous = pending[route]?.task
        let id = UUID()
        pending[route] = Pending(id: id, task: Task {
            await previous?.value
            await write()
            if pending[route]?.id == id { pending[route] = nil }
        })
    }
}

struct TutorCardReview: View {
    let card: TutorMistake
    let workspace: String
    @ObservedObject var library: Library
    @ObservedObject var account: CloudAccount
    let locate: (() -> Void)?
    let variation: () -> Void
    let save: (TutorMistake, QuestionReviewTicket) -> Void
    let remove: () -> Void
    let closeLabel: LocalizedStringKey
    let close: () -> Void
    var sourceAction: ((QuestionSource) -> Void)?
    var listen: (() -> Void)?
    var sourceTitle: ((QuestionSource) -> String)?

    @State private var revealed = false
    @State private var scratch = QuestionAnswerCanvas()
    @State private var scratchViewport = QuestionScratchViewport()
    @State private var clearedInk: QuestionReviewInkClear?
    @State private var input = QuestionReviewInput()
    @State private var attempt = ""
    @State private var inputStillFinishing = false
    @State private var offerLeavingWithSavedDraft = false
    @State private var pendingDeparture: (@MainActor () -> Void)?
    @State private var inkPending = false
    @State private var keyboardComposing = false
    @State private var photos = [QuestionPicture]()
    @State private var zoomed: QuestionPicture?
    @Environment(\.scenePhase) private var scenePhase
    @State private var openedGeneration: UInt64?
    @State private var revoked = false
    @State private var draftLoaded = false
    @State private var draftFailed = false
    @State private var leavingDraft = false
    @State private var draftAccess: QuestionReviewAccess?
    @State private var draftTicket: QuestionReviewTicket?
    @State private var draftDelay: Task<Void, Never>?
    @State private var draftSequence: UInt64 = 0
    @State private var lastEnqueued: QuestionReviewDraft?
    @State private var confirmedDraft: QuestionReviewDraft?
    @State private var requestingGrade = false

    private var draftRoute: QuestionReviewTicket.Route { .init(workspace: workspace, card: card.id) }
    private var mayUseDraft: Bool {
        guard !revoked, workspace == library.workspace, openedGeneration == account.generation,
              !account.workspaceLocked, library.workspaceIsReadable, UIApplication.shared.isProtectedDataAvailable else { return false }
        if workspace.isEmpty { return account.subject.isEmpty || account.visitingGuest }
        return account.inAccountWorkspace && workspace == Library.key(account.subject)
    }

    var body: some View {
        reviewContents
        #if DEBUG && targetEnvironment(simulator)
        // Rotating a full-screen iPad can leave the review sheet the same width.
        .frame(width: ProcessInfo.processInfo.environment["MW_UI_ANSWER_B"] != nil &&
               ProcessInfo.processInfo.environment["MW_UI_NARROW_ANSWER"] == card.prompt ? 320 : nil)
        #endif
        .task(id: draftRoute) {
            await loadDraft()
            if mayUseDraft, let list = try? await TutorMistakeStore.shared.pictures(workspace, id: card.id),
               mayUseDraft, !Task.isCancelled {
                photos = list
            }
        }
        .onChange(of: attempt) { _, _ in draftEdited() }
        .onDisappear { persistDraft(closing: true) }
        .onChange(of: scenePhase) { _, phase in if phase != .active { persistDraft() } }
        .onReceive(library.$workspace) { current in if workspace != current { revokeDraft() } }
        .onChange(of: library.workspaceIsReadable) { _, readable in if !readable { revokeDraft() } }
        .onChange(of: account.generation) { _, next in if let openedGeneration, next != openedGeneration { revokeDraft() } }
        .onReceive(account.$workspaceLocked) { locked in if locked { revokeDraft() } }
        .accessibilityAction(.escape) { requestDeparture(close) }
        .alert("最新输入还未确认保存", isPresented: $offerLeavingWithSavedDraft) {
            Button("取消", role: .cancel) { pendingDeparture = nil }
            Button("保留已保存的草稿并离开") { leaveWithSavedDraft() }
        } message: {
            Text("请先完成当前输入，再试一次。")
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            revokeDraft()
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

    private var reviewContents: some View {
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
                        Button { requestDeparture(locate) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Label("回到原题", systemImage: "arrow.up.right.square")
                                Text(verbatim: sourceTitle(card.origin)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        Button("回到原题", systemImage: "arrow.up.right.square") { requestDeparture(locate) }
                    }
                }
                if let listen, card.origin.bounds != nil {
                    Button("回听这道题", systemImage: "waveform") { requestDeparture(listen) }
                }
                if let sourceAction, let links = card.otherSources, !links.isEmpty {
                    Menu("其他来源") {
                        ForEach(links.indices, id: \.self) { index in
                            Button {
                                requestDeparture { sourceAction(links[index]) }
                            } label: {
                                Text(verbatim: sourceTitle?(links[index]) ?? String(localized: "来源 \(index + 1)"))
                            }
                        }
                    }
                }
            }
            draftEditor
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
                        Text("尚未记录解答", tableName: "Questions").foregroundStyle(.secondary)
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
                    else { Text("暂无明确错因", tableName: "Questions").foregroundStyle(.secondary) }
                }
                Section("订正或答案") {
                    if card.solution.isEmpty { Text("尚未填写答案", tableName: "Questions").foregroundStyle(.secondary) }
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
                }.disabled(draftTicket == nil || !mayUseDraft || requestingGrade || leavingDraft)
                Section {
                    Button("准备一道变式题", systemImage: "wand.and.stars") { requestDeparture(variation) }
                } footer: { Text("只将题目和知识点填入助教输入框，由你确认发送。", tableName: "Questions") }
            } else {
                Button("查看我的解答、错因和订正") { revealed = true }
                    .accessibilityIdentifier("question-reveal")
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(LocalizedStringKey(card.isCard ? "复习卡" : card.state.rawValue))
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(closeLabel) { requestDeparture(close) }
                    .accessibilityIdentifier("question-review-close")
                    .disabled(leavingDraft || requestingGrade)
            }
            ToolbarItem(placement: .destructiveAction) {
                QuestionDeleteButton(card: card, action: remove)
                    .disabled(!mayUseDraft || leavingDraft || requestingGrade)
            }
        }
    }

    @ViewBuilder private var draftEditor: some View {
        Section {
            QuestionReviewAnswer(input: input, text: $attempt, composing: $keyboardComposing,
                                 editable: draftLoaded && mayUseDraft && !requestingGrade && !leavingDraft)
        }
        Section("手写解答") {
            QuestionScratch(view: scratch, input: input, pending: $inkPending, didFinishEdit: draftEdited,
                            didPan: { scratchViewport.didPan(scratch) })
                .frame(height: 210)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { scratchViewport.fit(scratch, to: $0) }
                .allowsHitTesting(draftLoaded && mayUseDraft && !requestingGrade && !leavingDraft)
            if scratchViewport.canMoveLeft || scratchViewport.canMoveRight {
                HStack(spacing: 8) {
                    Button { scratchViewport.move(scratch, right: false) } label: {
                        Image(systemName: "chevron.left").frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel(Text("查看左侧解答", tableName: "Questions"))
                    .accessibilityIdentifier("question-review-left")
                    .disabled(!scratchViewport.canMoveLeft)
                    Text("双指左右滑动查看解答", tableName: "Questions")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                    Button { scratchViewport.move(scratch, right: true) } label: {
                        Image(systemName: "chevron.right").frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel(Text("查看右侧解答", tableName: "Questions"))
                    .accessibilityIdentifier("question-review-right")
                    .disabled(!scratchViewport.canMoveRight)
                }
                .buttonStyle(.borderless)
                .disabled(!draftLoaded || !mayUseDraft || inkPending || requestingGrade || leavingDraft)
            }
            if clearedInk != nil {
                Button {
                    replaceReviewInk(restoring: true)
                } label: {
                    Label { Text("撤销清空手写解答", tableName: "Questions") } icon: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                }
                .accessibilityIdentifier("question-review-restore-ink")
                .disabled(!draftLoaded || !mayUseDraft || requestingGrade || leavingDraft)
            } else {
                Button("清空手写解答", role: .destructive) { replaceReviewInk() }
                    .accessibilityIdentifier("question-review-clear-ink")
                    .disabled(!draftLoaded || !mayUseDraft || requestingGrade || leavingDraft ||
                              (!inkPending && scratch.answer.strokes.isEmpty))
            }
            if inputStillFinishing {
                Label("请先完成当前输入，再试一次。", systemImage: "pencil.and.outline").font(.footnote)
            }
            if draftFailed {
                Label("暂时无法读取或保存草稿。", systemImage: "exclamationmark.circle").font(.footnote)
                Button("重试") {
                    if draftTicket != nil { persistDraft() }
                    else { Task { await loadDraft() } }
                }.disabled(!mayUseDraft || requestingGrade || leavingDraft)
                if draftTicket != nil {
                    Button("放弃更改", role: .destructive) {
                        revokeDraft()
                        close()
                    }.disabled(requestingGrade || leavingDraft)
                }
            } else if !keyboardComposing, !inkPending, confirmedDraft == lastEnqueued,
                      confirmedDraft?.isEmpty == false, confirmedDraft?.answer == attempt, draftDelay == nil {
                Text("草稿已保存在本机。", tableName: "Questions").font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("question-review-draft-saved")
                    #if DEBUG && targetEnvironment(simulator)
                    .accessibilityValue(Text(verbatim: confirmedDraft?.ink == nil ? "no-ink" : "has-ink"))
                    #endif
            }
        }
    }

    private func replaceReviewInk(restoring: Bool = false) {
        guard draftLoaded, mayUseDraft, !requestingGrade, !leavingDraft,
              let ticket = draftTicket, ticket.route == draftRoute, ticket.access.isAllowed else { return }
        guard input.canFinishInk else { inputStillFinishing = true; return }
        if restoring {
            guard let drawing = clearedInk?.restore(over: scratch.answer, ticket: ticket) else { return }
            clearedInk = nil
            scratch.restoreAfterLayout(drawing)
        } else {
            guard let undo = QuestionReviewInkClear(drawing: scratch.answer, ticket: ticket) else { return }
            clearedInk = undo
            scratch.answer = PKDrawing()
        }
        scratchViewport.fit(scratch)
        inkPending = false
        draftEdited()
    }

    private func snapshotDraft() -> QuestionReviewDraft {
        .init(answer: attempt, ink: scratch.draftInk)
    }

    private func loadDraft() async {
        if openedGeneration == nil { openedGeneration = account.generation }
        guard mayUseDraft, draftTicket == nil, let generation = openedGeneration else { return }
        await QuestionReviewDraftWrites.wait(for: draftRoute)
        guard mayUseDraft, !Task.isCancelled else { return }
        let scope = workspace
        let currentLibrary = library
        let currentAccount = account
        let access = QuestionReviewAccess { [weak currentLibrary, weak currentAccount] in
            guard let library = currentLibrary, let account = currentAccount,
                  account.generation == generation, library.workspace == scope,
                  library.workspaceIsReadable, !account.workspaceLocked, UIApplication.shared.isProtectedDataAvailable else { return false }
            if scope.isEmpty { return account.subject.isEmpty || account.visitingGuest }
            return account.inAccountWorkspace && scope == Library.key(account.subject)
        }
        draftAccess = access
        do {
            let (ticket, stored) = try await TutorMistakeStore.shared.openReviewDraft(workspace, card: card, access: access)
            guard mayUseDraft, draftAccess === access, !Task.isCancelled else {
                await TutorMistakeStore.shared.closeReviewDraft(ticket)
                return
            }
            let initial = stored ?? QuestionReviewDraft(answer: "", ink: nil)
            try scratch.openDraft(initial.ink)
            confirmedDraft = initial
            lastEnqueued = initial
            attempt = initial.answer
            scratchViewport.fit(scratch)
            draftTicket = ticket
            draftLoaded = true
            draftFailed = false
        } catch is CancellationError {} catch {
            if mayUseDraft { draftFailed = true }
        }
    }

    private func draftEdited() {
        guard draftLoaded, mayUseDraft, draftTicket != nil, !leavingDraft, !requestingGrade else { return }
        if clearedInk != nil, input.canFinishInk, !scratch.answer.strokes.isEmpty { clearedInk = nil }
        if input.canCheckpoint { inputStillFinishing = false }
        draftDelay?.cancel()
        draftDelay = Task {
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard !Task.isCancelled else { return }
            persistDraft()
        }
    }

    private func persistDraft(closing: Bool = false) {
        draftDelay?.cancel()
        draftDelay = nil
        guard let ticket = draftTicket else { return }
        if closing { clearedInk = nil; draftTicket = nil }
        let snapshot = mayUseDraft && input.canCheckpoint ? snapshotDraft() : nil
        let changed = snapshot != nil && (snapshot != lastEnqueued || draftFailed)
        if changed { lastEnqueued = snapshot; draftSequence &+= 1 }
        let sequence = draftSequence
        guard changed || closing else { return }
        QuestionReviewDraftWrites.enqueue(draftRoute) {
            if changed, let snapshot, mayUseDraft {
                do {
                    try await TutorMistakeStore.shared.saveReviewDraft(snapshot, ticket: ticket, sequence: sequence)
                    if !closing, mayUseDraft, draftTicket == ticket, sequence == draftSequence {
                        confirmedDraft = snapshot
                        draftFailed = false
                    }
                } catch {
                    if !closing, mayUseDraft, draftTicket == ticket, sequence == draftSequence { draftFailed = true }
                }
            }
            if closing { await TutorMistakeStore.shared.closeReviewDraft(ticket) }
        }
    }

    private func revokeDraft() {
        draftAccess?.revoke()
        draftAccess = nil
        revoked = true
        draftDelay?.cancel()
        draftDelay = nil
        let ticket = draftTicket
        draftTicket = nil
        clearedInk = nil
        input.redact()
        offerLeavingWithSavedDraft = false
        pendingDeparture = nil
        keyboardComposing = false
        inkPending = false
        attempt = ""
        scratch.answer = PKDrawing()
        scratchViewport.fit(scratch)
        confirmedDraft = nil
        lastEnqueued = nil
        revealed = false
        if let ticket {
            QuestionReviewDraftWrites.enqueue(draftRoute) { await TutorMistakeStore.shared.closeReviewDraft(ticket) }
        }
    }

    private func requestDeparture(_ action: @escaping @MainActor () -> Void) {
        guard !leavingDraft, !requestingGrade else { return }
        // A failed read never enabled editing, so leaving cannot overwrite it.
        guard let ticket = draftTicket, mayUseDraft else { action(); return }
        guard prepareInputForCheckpoint() else {
            // A no-op or interrupted native sequence might not deliver another
            // drawing update. Offer an explicit safe exit without authorizing a grade.
            if input.canLeaveWithPreviousDraft {
                pendingDeparture = action
                offerLeavingWithSavedDraft = true
            }
            return
        }
        leavingDraft = true
        Task {
            defer { leavingDraft = false }
            if await settleLatestDraft(ticket) { action() }
        }
    }

    private func leaveWithSavedDraft() {
        guard let action = pendingDeparture else { return }
        pendingDeparture = nil
        guard let ticket = draftTicket, mayUseDraft, !requestingGrade, !leavingDraft else { return }
        if input.canFinishInk {
            requestDeparture(action)
            return
        }
        guard input.canLeaveWithPreviousDraft else { return }
        draftDelay?.cancel()
        draftDelay = nil
        leavingDraft = true
        Task {
            defer { leavingDraft = false }
            // Allow already admitted earlier snapshots to finish. Never replace
            // them with unconfirmed input, clear the durable draft, or reuse a stale route.
            await QuestionReviewDraftWrites.wait(for: draftRoute)
            guard mayUseDraft, draftTicket == ticket, !input.usingInk else { return }
            if input.canFinishInk {
                // The final update may have arrived while the earlier write finished.
                guard prepareInputForCheckpoint(), await settleLatestDraft(ticket) else { return }
            } else {
                guard input.canLeaveWithPreviousDraft else { return }
                revokeDraft()
            }
            action()
        }
    }

    private func prepareInputForCheckpoint() -> Bool {
        guard input.canFinishInk, let committedText = input.finishText(fallback: attempt) else {
            inputStillFinishing = true
            return false
        }
        attempt = committedText
        inputStillFinishing = false
        return true
    }

    private func settleLatestDraft(_ ticket: QuestionReviewTicket) async -> Bool {
        guard mayUseDraft, draftTicket == ticket, input.canCheckpoint else { return false }
        persistDraft()
        await QuestionReviewDraftWrites.wait(for: draftRoute)
        guard mayUseDraft, draftTicket == ticket, !draftFailed, input.canCheckpoint else { return false }
        guard confirmedDraft == snapshotDraft() else {
            draftFailed = true
            return false
        }
        return true
    }

    private func rate(_ rating: TutorMistake.Grade) {
        guard let ticket = draftTicket, mayUseDraft, !requestingGrade, !leavingDraft else { return }
        guard prepareInputForCheckpoint() else { return }
        requestingGrade = true
        Task {
            defer { requestingGrade = false }
            guard await settleLatestDraft(ticket) else { return }
            let snapshot = snapshotDraft()
            var updated = card
            updated.grade(rating, attempt: snapshot.answer)
            if let ink = snapshot.ink, let count = updated.attempts?.count, count > 0 {
                updated.attempts?[count - 1].ink = ink
            }
            save(updated, ticket)
        }
    }
}

/// Retain one native drawing only while its original review session is open.
/// A later stroke or a different card must never be replaced by a stale button.
struct QuestionReviewInkClear {
    private let drawing: PKDrawing
    private let owner: QuestionReviewTicket

    init?(drawing: PKDrawing, ticket: QuestionReviewTicket) {
        guard !drawing.strokes.isEmpty, ticket.access.isAllowed else { return nil }
        self.drawing = drawing
        owner = ticket
    }

    func restore(over current: PKDrawing, ticket: QuestionReviewTicket) -> PKDrawing? {
        guard ticket == owner, owner.access.isAllowed, current.strokes.isEmpty else { return nil }
        return drawing
    }
}

@MainActor
final class QuestionReviewInput {
    fileprivate weak var textView: UITextView?
    private enum Ink { case idle, usingTool, waitingForFinalChange }
    private var ink = Ink.idle
    private var expectedStrokeCount = 0

    var usingInk: Bool { ink == .usingTool }
    var canFinishInk: Bool { ink == .idle }
    var canLeaveWithPreviousDraft: Bool { ink == .waitingForFinalChange }
    var canCheckpoint: Bool { canFinishInk && textView?.markedTextRange == nil }

    func beganInk(strokeCount: Int) {
        // Anchor each pen sequence to the drawing that actually exists. A
        // no-op contact must not consume a phantom stroke on later sequences.
        expectedStrokeCount = strokeCount + 1
        ink = .usingTool
    }

    func endedInk() { if ink == .usingTool { ink = .waitingForFinalChange } }
    func cancelledInk() { ink = .idle }
    func inkChanged(strokeCount: Int) {
        if ink == .waitingForFinalChange && strokeCount >= expectedStrokeCount { ink = .idle }
    }

    fileprivate func finishText(fallback: String) -> String? {
        guard let textView else { return fallback }
        if textView.isFirstResponder && !textView.resignFirstResponder() { return nil }
        // UITextView closes pending native edits before reporting did-end.
        guard !textView.isFirstResponder, textView.markedTextRange == nil else { return nil }
        return textView.text ?? ""
    }

    fileprivate func redact() {
        cancelledInk()
        textView?.resignFirstResponder()
        textView?.text = ""
    }
}

private struct QuestionReviewAnswer: UIViewRepresentable {
    let input: QuestionReviewInput
    @Binding var text: String
    @Binding var composing: Bool
    let editable: Bool

    final class Entry: UITextView {
        private let placeholder = UILabel()

        func prepare() {
            backgroundColor = .clear
            textContainerInset = .zero
            textContainer.lineFragmentPadding = 0
            font = .preferredFont(forTextStyle: .body)
            adjustsFontForContentSizeCategory = true
            accessibilityLabel = String(localized: "先写下你的解答", table: "Questions")
            accessibilityIdentifier = "question-review-attempt"
            placeholder.text = accessibilityLabel
            placeholder.textColor = .placeholderText
            placeholder.font = font
            placeholder.adjustsFontForContentSizeCategory = true
            placeholder.numberOfLines = 2
            placeholder.isAccessibilityElement = false
            placeholder.isUserInteractionEnabled = false
            placeholder.translatesAutoresizingMaskIntoConstraints = false
            addSubview(placeholder)
            NSLayoutConstraint.activate([
                placeholder.leadingAnchor.constraint(equalTo: frameLayoutGuide.leadingAnchor),
                placeholder.topAnchor.constraint(equalTo: frameLayoutGuide.topAnchor),
                placeholder.trailingAnchor.constraint(lessThanOrEqualTo: frameLayoutGuide.trailingAnchor)
            ])
        }

        func updatePlaceholder() { placeholder.isHidden = !((text ?? "").isEmpty) }

        func permitEditing(_ enabled: Bool) {
            if isEditable != enabled { isEditable = enabled }
            if isSelectable != enabled { isSelectable = enabled }
            if enabled { accessibilityTraits.remove(.notEnabled) }
            else { accessibilityTraits.insert(.notEnabled) }
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        let input: QuestionReviewInput
        var text: Binding<String>
        var composing: Binding<Bool>

        init(_ input: QuestionReviewInput, text: Binding<String>, composing: Binding<Bool>) {
            self.input = input
            self.text = text
            self.composing = composing
        }

        func textViewDidChange(_ textView: UITextView) { readCommittedText(textView) }
        func textViewDidEndEditing(_ textView: UITextView) { readCommittedText(textView) }

        private func readCommittedText(_ view: UITextView) {
            guard input.textView === view else { return }
            (view as? Entry)?.updatePlaceholder()
            let marked = view.markedTextRange != nil
            if composing.wrappedValue != marked { composing.wrappedValue = marked }
            guard !marked else { return }
            let value = view.text ?? ""
            if value != text.wrappedValue { text.wrappedValue = value }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(input, text: $text, composing: $composing) }

    func makeUIView(context: Context) -> Entry {
        let view = Entry()
        view.prepare()
        view.text = text
        view.permitEditing(editable)
        view.updatePlaceholder()
        view.delegate = context.coordinator
        input.textView = view
        return view
    }

    func updateUIView(_ view: Entry, context: Context) {
        context.coordinator.text = $text
        context.coordinator.composing = $composing
        view.permitEditing(editable)
        if !view.isFirstResponder, view.markedTextRange == nil, view.text != text { view.text = text }
        view.updatePlaceholder()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Entry, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        let line = uiView.font?.lineHeight ?? UIFont.preferredFont(forTextStyle: .body).lineHeight
        let height = uiView.sizeThatFits(CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)).height
        return CGSize(width: width, height: ceil(min(max(height, 2 * line), 8 * line)))
    }
}

// A Form can size and attach a row during a presentation transition. Wait for
// its appearance before giving the stored ink to PencilKit's drawing layer.
@MainActor
final class QuestionAnswerHost: UIViewController {
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        (viewIfLoaded as? QuestionAnswerCanvas)?.visibleInForm = true
    }

    override func viewWillDisappear(_ animated: Bool) {
        (viewIfLoaded as? QuestionAnswerCanvas)?.visibleInForm = false
        super.viewWillDisappear(animated)
    }
}

// Keep the original bytes available to a text-only edit or early departure.
@MainActor
final class QuestionAnswerCanvas: PKCanvasView {
    private var opening: (bytes: Data, ink: PKDrawing)?
    private var scheduled = false
    fileprivate var visibleInForm = false {
        didSet {
            if visibleInForm { setNeedsLayout() }
            else { discardPreview() }
        }
    }
    private(set) var installingDraft = false

    // The transparent canvas can lose its rendered tiles when a Form row
    // moves or reattaches. Keep a bounded, display-only copy of the settled
    // pen underneath. Only PencilKit receives input or supplies saved bytes.
    private let preview = UIImageView()
    private var needsPreview = true
    private var previewStyle: UIUserInterfaceStyle = .unspecified
    var previewRect: CGRect? { preview.image == nil ? nil : preview.frame }

    private func discardPreview() {
        preview.image = nil
        needsPreview = true
    }

    fileprivate func inkDidChange() {
        needsPreview = true
        if drawing.strokes.isEmpty { discardPreview() }
        setNeedsLayout()
    }

    private func displaySettledInk() {
        guard visibleInForm, window != nil, opening == nil, !bounds.isEmpty,
              drawingGestureRecognizer.state != .began, drawingGestureRecognizer.state != .changed else { return }
        let style = traitCollection.userInterfaceStyle
        let scale = min(max(traitCollection.displayScale, 1), 2)
        guard needsPreview || previewStyle != style || preview.image?.scale != scale ||
                !preview.frame.contains(bounds) else { return }
        guard !drawing.strokes.isEmpty else { discardPreview(); return }
        let rect = bounds.insetBy(dx: -bounds.width / 2, dy: 0).integral
        if preview.superview == nil {
            preview.isUserInteractionEnabled = false
            preview.accessibilityElementsHidden = true
            insertSubview(preview, at: 0)
        }
        preview.frame = rect
        traitCollection.performAsCurrent {
            preview.image = drawing.image(from: rect, scale: scale)
        }
        previewStyle = style
        needsPreview = false
    }

    func openDraft(_ bytes: Data?) throws {
        guard let bytes else { answer = PKDrawing(); return }
        opening = (bytes, try PKDrawing(data: bytes))
        discardPreview()
        setNeedsLayout()
    }

    // Undo also brings the horizontal navigation row back into the form.
    // Fit the new scroll range before handing the drawing to PencilKit,
    // exactly as when reopening this answer from a saved draft.
    func restoreAfterLayout(_ ink: PKDrawing) {
        opening = (ink.dataRepresentation(), ink)
        setNeedsLayout()
    }

    var draftInk: Data? {
        if let opening { return opening.bytes }
        return drawing.strokes.isEmpty ? nil : drawing.dataRepresentation()
    }

    var answer: PKDrawing {
        get { opening?.ink ?? drawing }
        set {
            // A clear, undo or workspace redaction supersedes any queued opening.
            opening = nil
            discardPreview()
            drawing = newValue
            setNeedsLayout()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { discardPreview() }
        else { setNeedsLayout() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        displaySettledInk()
        guard visibleInForm, opening != nil, !scheduled, window != nil, !bounds.isEmpty else { return }
        scheduled = true
        // Don't change PencilKit's drawing from inside its own layout pass.
        // Re-read opening so a lock, clear or edit supersedes queued work.
        DispatchQueue.main.async { [weak self] in self?.installIfVisible() }
    }

    private func installIfVisible() {
        scheduled = false
        guard visibleInForm, let opening, window != nil, !bounds.isEmpty else { return }
        installingDraft = true
        answer = opening.ink
        accessibilityValue = String(drawing.strokes.count)
        installingDraft = false
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        opening == nil && super.point(inside: point, with: event)
    }
}

// Review drafts store unscaled PencilKit coordinates. Fit the scrollable
// area on resize and drawing replacement, never transform the saved strokes.
@MainActor
struct QuestionScratchViewport {
    private var size = CGSize.zero
    private(set) var canMoveLeft = false
    private(set) var canMoveRight = false

    mutating func fit(_ canvas: QuestionAnswerCanvas, to proposed: CGSize? = nil) {
        if let proposed, proposed.width > 0, proposed.height > 0 { size = proposed }
        guard size.width > 0 else { return }
        let ink = canvas.answer.bounds
        let end = ink.isNull || !ink.maxX.isFinite ? 0 : ceil(ink.maxX)
        let width = end > size.width ? end + 8 : size.width
        var x = min(max(0, canvas.contentOffset.x), width - size.width)
        // A lone answer on the far right should not reopen on a blank pad.
        if end > 0, (ink.minX >= x + size.width || end <= x) {
            x = min(max(0, floor(ink.minX) - 8), width - size.width)
        }
        canvas.isScrollEnabled = width > size.width
        if canvas.isScrollEnabled { canvas.panGestureRecognizer.minimumNumberOfTouches = 2 }
        canvas.contentSize = CGSize(width: width, height: size.height)
        canvas.contentOffset = CGPoint(x: x, y: 0)
        didPan(canvas)
    }

    mutating func didPan(_ canvas: PKCanvasView) {
        canMoveLeft = canvas.contentOffset.x > 0
        canMoveRight = canvas.contentOffset.x + size.width < canvas.contentSize.width
    }

    mutating func move(_ canvas: PKCanvasView, right: Bool) {
        // Overlap the two views so an equation can be followed across the edge.
        let step = size.width * 0.8
        let limit = max(0, canvas.contentSize.width - size.width)
        let x = min(limit, max(0, canvas.contentOffset.x + (right ? step : -step)))
        canvas.contentOffset = CGPoint(x: x, y: 0)
        didPan(canvas)
    }
}

private struct QuestionScratch: UIViewControllerRepresentable {
    let view: PKCanvasView
    let input: QuestionReviewInput
    @Binding var pending: Bool
    let didFinishEdit: @MainActor () -> Void
    let didPan: @MainActor () -> Void

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        let input: QuestionReviewInput
        var pending: Binding<Bool>
        var didFinishEdit: @MainActor () -> Void
        var didPan: @MainActor () -> Void

        init(_ input: QuestionReviewInput, pending: Binding<Bool>, edit: @escaping @MainActor () -> Void,
             didPan: @escaping @MainActor () -> Void) {
            self.input = input
            self.pending = pending
            didFinishEdit = edit
            self.didPan = didPan
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { didPan() }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { didPan() }

        func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
            input.beganInk(strokeCount: canvasView.drawing.strokes.count)
            pending.wrappedValue = true
        }
        func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
            input.endedInk()
            (canvasView as? QuestionAnswerCanvas)?.inkDidChange()
        }

        @objc func drawingGestureChanged(_ gesture: UIGestureRecognizer) {
            if gesture.state == .cancelled || gesture.state == .failed {
                // A two-finger pan can fail a new gesture before it began.
                // It must not release the preceding stroke's pending save.
                guard !input.canFinishInk, gesture.state != .failed || input.usingInk else { return }
                input.cancelledInk()
                (gesture.view as? QuestionAnswerCanvas)?.inkDidChange()
                pending.wrappedValue = false
                didFinishEdit()
            }
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            (canvasView as? QuestionAnswerCanvas)?.inkDidChange()
            guard (canvasView as? QuestionAnswerCanvas)?.installingDraft != true else { return }
            let count = canvasView.drawing.strokes.count
            canvasView.accessibilityValue = String(count)
            // Touch-up is not the final PencilKit drawing update.
            input.inkChanged(strokeCount: count)
            if input.canFinishInk {
                pending.wrappedValue = false
                didFinishEdit()
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(input, pending: $pending, edit: didFinishEdit, didPan: didPan) }

    func makeUIViewController(context: Context) -> QuestionAnswerHost {
        // Let the form supply the paper, as in the journal and page editor.
        view.backgroundColor = .clear
        view.isOpaque = false
        view.drawingPolicy = .anyInput
        view.tool = PKInkingTool(.pen, color: .black, width: 3)
        view.bounces = false
        view.contentInsetAdjustmentBehavior = .never
        view.delegate = context.coordinator
        view.drawingGestureRecognizer.addTarget(context.coordinator, action: #selector(Coordinator.drawingGestureChanged(_:)))
        view.isAccessibilityElement = true
        view.accessibilityLabel = String(localized: "手写解答")
        view.accessibilityIdentifier = "question-review-scratch"
        view.accessibilityValue = String(view.drawing.strokes.count)
        let host = QuestionAnswerHost()
        host.view = view
        return host
    }

    func updateUIViewController(_ host: QuestionAnswerHost, context: Context) {
        context.coordinator.didFinishEdit = didFinishEdit
        context.coordinator.didPan = didPan
        context.coordinator.pending = $pending
        view.accessibilityValue = String(view.drawing.strokes.count)
    }

    static func dismantleUIViewController(_ host: QuestionAnswerHost, coordinator: Coordinator) {
        guard let view = host.viewIfLoaded as? PKCanvasView else { return }
        view.drawingGestureRecognizer.removeTarget(coordinator, action: #selector(Coordinator.drawingGestureChanged(_:)))
        if view.delegate === coordinator { view.delegate = nil }
        coordinator.input.cancelledInk()
    }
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
                 String(localized: "题目和复习记录将被移除，且不可恢复；白板上的笔迹会保留。"))
        }
    }
}

private extension QuestionPicture {
    var title: String {
        switch kind {
        case .photo: return String(localized: "原题照片")
        case .ink: return String(localized: "手写原稿", table: "Questions")
        case .attachment: return String(localized: "原题附件", table: "Questions")
        case .capture: return String(localized: "作答时的画面", table: "Questions")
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
