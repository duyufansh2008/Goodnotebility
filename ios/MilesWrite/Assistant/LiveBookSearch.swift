import SwiftUI

/// Only live, unarchived local titles are selectable. No search result goes into model history.
struct LiveBookChoice: Identifiable {
    let id = UUID()
    let book: Notebook
    var attachment: String?
    var title: String?
    var label: String {
        [book.category, book.name, title].compactMap { $0 }.joined(separator: " · ")
    }
    static func narrowed(_ choices: [Self], by words: String) -> [Self] {
        let hint = LiveIntent.compact(words)
        let term = hint.hasSuffix("的") ? String(hint.dropLast()) : hint
        guard !term.isEmpty else { return choices }
        return choices.filter { choice in
            if LiveIntent.compact(choice.label).contains(term) { return true }
            var source = choice.book
            source.name = choice.title ?? source.name
            return !LiveIntent.matches(term, [source]).isEmpty
        }
    }

    func current(in books: [Notebook]) -> Bool { !book.archived && books.contains(book) }
}

/// A page of the fixed ranked matches. Never rotate the underlying list:
/// a short last page must not include candidates from the first page, and
/// "another book" after opening still uses the selected absolute index.
struct LiveBookGroup {
    enum Movement: Equatable {
        case previous, next

        init?(words: String) {
            switch LiveIntent.compact(words) {
            case "上一组", "前一组", "上一批", "返回上一组", "上一組", "前一組", "返回上一組", "previousgroup":
                self = .previous
            case "下一组", "换一批", "更多", "不是这几份", "下一組", "換一批", "不是這幾份", "nextgroup":
                self = .next
            default: return nil
            }
        }

        var command: String { self == .previous ? "上一组" : "下一组" }
    }

    static let size = 3
    let choices: [LiveBookChoice]
    let index: Int

    init(choices: [LiveBookChoice], index: Int) {
        self.choices = choices
        let last = max(0, (choices.count - 1) / Self.size)
        self.index = min(max(0, index), last)
    }

    var count: Int { choices.count / Self.size + (choices.count % Self.size == 0 ? 0 : 1) }
    var visible: ArraySlice<LiveBookChoice> {
        let start = index * Self.size
        return choices[start..<min(start + Self.size, choices.count)]
    }

    /// UI numbering and spoken numbering both refer to this exact visible
    /// group. A late tap from a different row must not open its replacement.
    func absoluteIndex(for position: Int, expectedID: UUID? = nil) -> Int? {
        guard (0..<visible.count).contains(position) else { return nil }
        let result = visible.startIndex + position
        guard expectedID == nil || choices[result].id == expectedID else { return nil }
        return result
    }

    func destination(_ movement: Movement) -> Int? {
        let next = index + (movement == .previous ? -1 : 1)
        return (0..<count).contains(next) ? next : nil
    }
}

@MainActor
extension LiveSession {
    var bookChoiceGroup: LiveBookGroup { .init(choices: choices, index: choiceGroupIndex) }

    func replaceBookChoices(_ next: [LiveBookChoice]) {
        choices = next
        candidates = next.map(\.book.id)
        choiceGroupIndex = 0
        candidateIndex = 0
    }

    @discardableResult
    func moveBookChoiceGroup(_ movement: LiveBookGroup.Movement) -> Bool {
        guard choosingBook, let destination = bookChoiceGroup.destination(movement) else { return false }
        choiceGroupIndex = destination
        return true
    }

    func submitBookChoice(position: Int, expectedID: UUID, groupIndex: Int) {
        let group = bookChoiceGroup
        guard active, choosingBook, turn == nil, phase != .finalizing, group.index == groupIndex,
              group.absoluteIndex(for: position, expectedID: expectedID) != nil else { return }
        // submit invalidates the in-flight voice recognition token before the
        // numbered turn is dispatched. The ranked list isn't changed here.
        submit(String(position + 1))
    }

    func submitBookGroup(_ movement: LiveBookGroup.Movement, from offeredGroup: LiveBookGroup) {
        let group = bookChoiceGroup
        guard active, choosingBook, turn == nil, phase != .finalizing,
              group.index == offeredGroup.index,
              group.choices.map(\.id) == offeredGroup.choices.map(\.id),
              group.destination(movement) != nil else { return }
        submit(movement.command)
    }
}

extension WritingDesk {
    func findLiveBook(_ query: String, in session: LiveSession, check: TutorWeb.DispatchCheck) async throws {
        let pending = session.awaitingExam || session.choosingBook ? session.requestedLesson : nil
        let compound = LiveStudyCommand.split(query)
        let query = compound?.book ?? query
        session.resetChoices()
        session.requestedLesson = compound?.lesson ?? pending
        let books = library.books.filter { !$0.archived }
        let course = showLibrary ? liveShelfNavigation.filter(in: .init(workspace:library.workspace, generation:account.generation)) : nil
        let ordered = course.map { selected in
            books.filter { ($0.category ?? "") == selected } + books.filter { ($0.category ?? "") != selected }
        } ?? books
        let names = Dictionary(uniqueKeysWithValues: ordered.map { ($0.id, $0) })
        let key = LiveIntent.searchKey(query).key
        var results = LiveIntent.matches(query,ordered).compactMap { id in
            names[id].map { LiveBookChoice(book:$0) }
        }
        // Search attachment titles only in an already available local index.
        // Bound a conversational search; never start OCR or read a recording.
        let exam = LiveIntent.wantsExam(query)
        let weak = exam ? results.filter { !LiveIntent.wantsExam($0.book.name) } : []
        if exam { results.removeAll { !LiveIntent.wantsExam($0.book.name) } }
        if results.isEmpty || (exam && results.count == 1 && !key.isEmpty) {
            let year = key.firstMatch(of: /(?:19|20)[0-9]{2}/).map { String($0.output) }
            let token = BoardSearchIndex.fold(year ?? (key.isEmpty ? "卷" : key))
            if !token.isEmpty {
                for item in ordered.prefix(32) {
                    try check()
                    let hits = try? await BoardSearchIndex.shared.search(item,query:token,recognize:false,
                        limit:12,includeRecordings:false,cachedOnly:true,source:.body)
                    try check()
                    for hit in hits ?? [] where hit.isBlockTitle && (!exam || LiveIntent.wantsExam(hit.snippet)) {
                        guard let block = hit.block, !results.contains(where:{ $0.book.id == item.id && $0.attachment == block }) else { continue }
                        var candidate = item
                        candidate.name = hit.snippet
                        guard !LiveIntent.matches(query,[candidate]).isEmpty else { continue }
                        results.append(LiveBookChoice(book:item,attachment:block,title:hit.snippet))
                    }
                    if results.count >= 6 { break }
                }
            }
        }
        try check()
        if results.isEmpty { results = weak }
        // Never silently substitute a marking scheme for a question paper.
        if LiveStudyCommand.isKey(query) { results = results.filter { LiveStudyCommand.isKey($0.label) } }
        results = results.filter { $0.current(in:library.books) }
        session.replaceBookChoices(results)
        session.awaitingExam = exam
        guard !results.isEmpty else {
            session.narrate(String(localized:"在笔记标题和已索引的附件中没找到。请补充年份或科目。",table:"Assistant"))
            return
        }
        let first = results[0]
        let name = LiveIntent.compact(first.book.name)
        let precise = !key.isEmpty && (name.contains(key) || LiveIntent.searchKey(name).key == key)
        let unique = results.count == 1
        let exact = !key.isEmpty && name == key && !results.dropFirst().contains { LiveIntent.compact($0.book.name) == key }
        let safeExam = !exam || (unique && LiveIntent.wantsExam(name) &&
            (!LiveStudyCommand.isKey(first.label) || LiveStudyCommand.isKey(query)))
        if first.attachment == nil && safeExam && ((unique && (precise || key.isEmpty)) || exact) {
            try openLiveBook(0,in:session)
        } else {
            session.choosingBook = true
            let hasKey = results.contains { LiveStudyCommand.isKey($0.label) }
            let paper = results.contains { !LiveStudyCommand.isKey($0.label) }
            session.narrate(hasKey && paper ? String(localized:"要打开试题还是答案？",table:"Assistant")
                                         : String(localized:"要打开哪一份？可以说序号或点选。",table:"Assistant"))
        }
    }

    func resolveLiveChoice(_ words: String, in session: LiveSession, check: TutorWeb.DispatchCheck) async throws -> Bool {
        try check()
        let value = LiveIntent.compact(words)
        if ["刚才那份","打开刚才那份","刚才那本","上一本试卷"].contains(value), let last = session.lastOpened,
           let book = library.books.first(where: { $0.id == last && !$0.archived }) {
            session.replaceBookChoices([.init(book:book)])
            try openLiveBook(0,in:session)
            return true
        }
        guard session.choosingBook || session.awaitingExam else { return false }
        if ["不要","不用","别","怎么打开","如何打开","唔好","唔使","dont","donot"].contains(where:value.contains) ||
            words.contains(where:{ "“”「」\"?？".contains($0) }) ||
            ["取消","算了","不用了","都不是","别打开","不要打开","cancel"].contains(value) {
            session.resetChoices()
            session.narrate(String(localized:"已取消查找",table:"Assistant"))
            return true
        }
        let command = LiveIntent.parse(words,onShelf:showLibrary)
        if command == .finish || command == .shelf { session.resetChoices(); return false }
        if session.choosingBook, let position = LiveIntent.choice(words) {
            guard let index = session.bookChoiceGroup.absoluteIndex(for: position) else {
                session.narrate(String(localized:"要打开哪一份？可以说序号或点选。",table:"Assistant"))
                return true
            }
            try openLiveBook(index,in:session)
            return true
        }
        if session.choosingBook, let movement = LiveBookGroup.Movement(words: words) {
            if !session.moveBookChoiceGroup(movement) {
                session.narrate(movement == .previous
                    ? String(localized:"已是第一组。",table:"Assistant")
                    : String(localized:"已是最后一组，可补充年份或科目。",table:"Assistant"))
            }
            return true
        }
        if session.awaitingExam && !session.choosingBook && (value.contains("讲解") || value.contains("怎么做")) {
            session.resetChoices()
            return false
        }
        let matches: [LiveBookChoice]
        if ["试题","試題","题目","題目","questionpaper","qp"].contains(value) {
            matches = session.choices.filter { !LiveStudyCommand.isKey($0.label) }
        } else if LiveStudyCommand.isKey(words) {
            matches = session.choices.filter { LiveStudyCommand.isKey($0.label) }
        } else { matches = LiveBookChoice.narrowed(session.choices, by: words) }
        if !matches.isEmpty {
            session.replaceBookChoices(matches)
            if matches.count == 1 {
                try openLiveBook(0,in:session)
            } else {
                session.narrate(String(localized:"要打开哪一份？可以说序号或点选。",table:"Assistant"))
            }
        } else {
            let exam = session.awaitingExam && !LiveIntent.wantsExam(words)
            try await findLiveBook(words + (exam ? "试卷" : ""),in:session,check:check)
        }
        return true
    }

    func openLiveBook(_ index: Int, in session: LiveSession) throws {
        guard session.choices.indices.contains(index) else { throw TutorError("没有找到其他匹配的笔记",table:"Assistant") }
        let choice = session.choices[index]
        let item = choice.book
        guard choice.current(in:library.books), item.directory == library.current.directory,
              !account.workspaceLocked, session.scope == tutorCanvasScope else { throw CancellationError() }
        try checkLiveDeparture()
        guard showLibrary ? saveCurrent() : saveCurrentBeforeNotebookDeparture(to:item) else { throw CocoaError(.fileWriteUnknown) }
        if item.id != book.id {
            session.plannedBook = item.id
            try library.open(item)
        }
        session.candidateIndex = index
        session.choosingBook = false
        session.awaitingExam = false
        session.lastOpened = item.id
        session.pendingAttachment = choice.attachment == nil ? nil : choice
        withAnimation(.smooth(duration:0.32)) { showLibrary = false }
        if let question = session.requestedLesson {
            session.destination = .init(book:item.id,question:question)
            session.requestedLesson = nil
            session.caption = item.name
        } else { session.narrate(item.name) }
        if item.id == book.id { revealLiveAttachment(session) }
    }

    func revealLiveAttachment(_ session: LiveSession) {
        guard session.active, let choice = session.pendingAttachment, choice.book.id == book.id,
              library.current.id == book.id, !account.workspaceLocked, board.ready, !showLibrary else { return }
        session.pendingAttachment = nil
        guard let id = choice.attachment, let item = board.blocks.first(where: { $0.id == id }),
              item.kind != .recording, !item.title.isEmpty, let title = choice.title,
              LiveIntent.compact(item.title).contains(LiveIntent.compact(title)) else {
            session.destination = nil
            session.caption = String(localized:"已打开笔记，附件有变化，请重新查找。",table:"Assistant")
            return
        }
        board.go(to: CGPoint(x:item.frame.midX,y:item.frame.midY),animated:false)
    }
}
