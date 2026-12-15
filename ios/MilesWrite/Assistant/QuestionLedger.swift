import Foundation
import SQLite3
import PencilKit

enum QuestionState: String, Codable, CaseIterable {
    case check = "待确认", unanswered = "待作答", studying = "学习中", wrong = "答错"
    case corrected = "已订正", correct = "已答对", mastered = "已掌握"
}

struct QuestionAttempt: Codable, Equatable {
    var date = Date()
    let result: QuestionState
    let response: String
    let feedback: String
    var ink: Data?
}

struct QuestionSource: Codable, Equatable {
    let book: UUID
    var block: String?
    var page: Int?
    var bounds: CGRect?
    var turn: UUID?
}

extension TutorMistake {
    var state: QuestionState {
        get { outcome ?? (step > 0 ? .correct : isCard ? .studying : .wrong) }
        set {
            if state == .wrong || newValue == .wrong { previouslyWrong = true }
            outcome = newValue
        }
    }

    var wasWrong: Bool { previouslyWrong == true || state == .wrong || misses > 0 || (outcome == nil && !isCard) }
    var faceID: String { "q-" + id.uuidString }
    var origin: QuestionSource { source ?? QuestionSource(book: book, bounds: bounds, turn: id) }

    mutating func record(_ state: QuestionState, response: String, feedback: String, now: Date = Date()) {
        var entries = attempts ?? []
        entries.append(QuestionAttempt(date: now, result: state, response: response.tutorLimit(1200), feedback: feedback.tutorLimit(1600)))
        attempts = entries
        self.state = state
    }

    var fingerprint: String {
        // Preserve sign, units, decimals, and letter case. Bare deictic
        // prompts cannot identify a problem in a different source.
        let text = prompt.precomposedStringWithCanonicalMapping.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return SearchStore.hash(Data(text.utf8))
    }
}

/// The previous Cards.plist and JPEGs stay readable until a single import
/// transaction commits. Incremental inserts never rewrite the entire collection.
final class QuestionLedger {
    private let db: OpaquePointer
    private let directory: URL
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private var failure: TutorError { TutorError("题目本未能读写，请检查可用空间后重试。") }

    init(folder: URL) throws {
        directory = folder
        var folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                               attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        var handle: OpaquePointer?
        let path = folder.appending(path: "Questions.sqlite").path
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            throw TutorError("题目本未能读写，请检查可用空间后重试。")
        }
        db = handle
        sqlite3_busy_timeout(handle, 2500)
        try run("CREATE TABLE IF NOT EXISTS cards(id TEXT PRIMARY KEY, fingerprint TEXT NOT NULL, payload BLOB NOT NULL)")
        try run("CREATE INDEX IF NOT EXISTS by_prompt ON cards(fingerprint)")
        try run("CREATE TABLE IF NOT EXISTS faces(id TEXT PRIMARY KEY, payload BLOB NOT NULL)")
        try run("CREATE TABLE IF NOT EXISTS events(key TEXT PRIMARY KEY, card TEXT NOT NULL)")
        try run("CREATE TABLE IF NOT EXISTS insights(id TEXT PRIMARY KEY, provider TEXT, topic TEXT, status TEXT, stamp REAL)")
        try run("CREATE INDEX IF NOT EXISTS by_provider ON insights(provider,topic)")
        if try seen("import-v1") == nil {
            let file = folder.appending(path: "Cards.plist")
            let old: [TutorMistake]
            do { old = try PropertyListDecoder().decode([TutorMistake].self, from: Data(contentsOf: file)) }
            catch CocoaError.fileReadNoSuchFile { old = [] }
            guard Set(old.map(\.id)).count == old.count else { throw CocoaError(.fileReadCorruptFile) }
            try transaction {
                guard try seen("import-v1") == nil else { return }
                for card in old {
                    try put(card)
                    try mark("turn-" + card.id.uuidString, id: card.id)
                }
                try mark("import-v1", id: nil)
            }
        }
    }
    deinit { sqlite3_close(db) }

    private func run(_ sql: String, _ args: [String] = [], data: Data? = nil,
                     row: (OpaquePointer) throws -> Void = { _ in }) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure }
        defer { sqlite3_finalize(statement) }
        for (i, value) in args.enumerated() {
            guard sqlite3_bind_text(statement, Int32(i + 1), value, -1, transient) == SQLITE_OK else { throw failure }
        }
        if let data {
            let status = data.withUnsafeBytes { bytes in
                sqlite3_bind_blob(statement, Int32(args.count + 1), bytes.baseAddress, Int32(bytes.count), transient)
            }
            guard status == SQLITE_OK else { throw failure }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: try row(statement)
            case SQLITE_DONE: return
            default: throw failure
            }
        }
    }
    func transaction<T>(_ operation: () throws -> T) throws -> T {
        try run("BEGIN IMMEDIATE")
        do {
            let result = try operation()
            try run("COMMIT")
            return result
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    func seen(_ key: String) throws -> String? {
        var id: String?
        try run("SELECT card FROM events WHERE key=?", [key]) { row in
            if let ptr = sqlite3_column_text(row, 0) { id = String(cString: ptr) }
        }
        return id
    }
    func mark(_ key: String, id: UUID?) throws {
        try run("INSERT OR REPLACE INTO events(key,card) VALUES(?,?)", [key, id?.uuidString ?? ""])
    }
    func cards(id: UUID? = nil, fingerprint: String? = nil) throws -> [TutorMistake] {
        let filter = id != nil ? " WHERE id=?" : fingerprint != nil ? " WHERE fingerprint=?" : ""
        var result = [TutorMistake]()
        let decoder = PropertyListDecoder()
        try run("SELECT payload FROM cards" + filter + " ORDER BY rowid", [id?.uuidString ?? fingerprint].compactMap { $0 }) { row in
            guard let bytes = sqlite3_column_blob(row, 0) else { throw failure }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(row, 0)))
            result.append(try decoder.decode(TutorMistake.self, from: data))
        }
        return result
    }
    func previews() throws -> [TutorMistake] {
        var result = [TutorMistake]()
        let decoder = PropertyListDecoder()
        try run("SELECT payload FROM faces ORDER BY rowid") { row in
            guard let bytes = sqlite3_column_blob(row, 0) else { throw failure }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(row, 0)))
            result.append(try decoder.decode(TutorMistake.self, from: data))
        }
        return result
    }

    func patterns(_ provider: String, since: Date?, includeBoard: Bool) throws -> [LearningPattern] {
        var result = [LearningPattern]()
        let sql = """
        SELECT topic,count(*),sum(status='wrong'),sum(status='corrected') FROM insights
        WHERE (provider=? OR provider=?) AND stamp>=? GROUP BY topic HAVING count(*)>=2
        ORDER BY sum(status='wrong') DESC, count(*) DESC, topic
        """
        try run(sql, [provider, includeBoard ? "local.board" : provider, String(since?.timeIntervalSince1970 ?? 0)]) { row in
            guard let ptr = sqlite3_column_text(row, 0) else { return }
            let topic = String(cString: ptr)
            guard StudyConcept(rawValue: topic) != nil else { return }
            result.append(LearningPattern(topic: topic, studied: Int(sqlite3_column_int(row, 1)),
                          wrong: Int(sqlite3_column_int(row, 2)), corrected: Int(sqlite3_column_int(row, 3))))
        }
        return result
    }
    func put(_ card: TutorMistake) throws {
        // Keep review ink, follow-ups and worked solutions off the scrolling path.
        var face = card
        face.attempts = nil
        face.followups = nil
        face.attempt = ""
        face.otherSources = nil
        face.solution = ""
        face.hasPicture = FileManager.default.fileExists(atPath: directory.appending(path: card.id.uuidString + ".jpg").path)
        try run("INSERT INTO faces(id,payload) VALUES(?,?) ON CONFLICT(id) DO UPDATE SET payload=excluded.payload",
                [card.id.uuidString], data: PropertyListEncoder().encode(face))
        let source = card.provider ?? (card.source != nil && card.source?.turn == nil ? "local.board" : nil)
        if let provider = source, let date = card.created, card.state != .check,
           let concept = StudyConcept.find(card.topic) ?? StudyConcept.find(card.reason) ?? StudyConcept.find(card.prompt) {
            let status = card.state == .wrong ? "wrong" : card.wasWrong && [.corrected,.correct,.mastered].contains(card.state) ? "corrected" : "practice"
            try run("INSERT OR REPLACE INTO insights(id,provider,topic,status,stamp) VALUES(?,?,?,?,?)",
                    [card.id.uuidString, provider, concept.rawValue, status, String(date.timeIntervalSince1970)])
        } else { try run("DELETE FROM insights WHERE id=?", [card.id.uuidString]) }
        try run("INSERT INTO cards(id,fingerprint,payload) VALUES(?,?,?) ON CONFLICT(id) DO UPDATE SET fingerprint=excluded.fingerprint,payload=excluded.payload",
                [card.id.uuidString, card.fingerprint], data: PropertyListEncoder().encode(card))
    }
    func remove(_ id: UUID) throws {
        // Keep the source receipt so a subsequent history scan respects deletion.
        try run("DELETE FROM insights WHERE id=?", [id.uuidString])
        try run("DELETE FROM faces WHERE id=?", [id.uuidString])
        try run("DELETE FROM cards WHERE id=?", [id.uuidString])
    }
}

struct QuestionEvent {
    let key: String
    var card: TutorMistake
    var follows: UUID?
    var canMatch = true
}

extension TutorMistakeStore {
    func collect(_ events: [QuestionEvent], scope: String) throws {
        guard !events.isEmpty else { return }
        let ledger = try ledger(scope)
        try ledger.transaction {
            for event in events {
                try Task.checkCancellation()
                guard try ledger.seen(event.key) == nil else { continue }
                let incoming = event.card
                var previous: TutorMistake?
                if let pending = try ledger.seen("pending-" + event.key).flatMap(UUID.init(uuidString:)) {
                    guard let draft = try ledger.cards(id: pending).first else {
                        try ledger.mark(event.key, id: pending)
                        continue
                    }
                    previous = draft
                }
                if let id = event.follows, let target = try ledger.seen("turn-" + id.uuidString).flatMap(UUID.init(uuidString:)) {
                    previous = try ledger.cards(id: target).first
                }
                if previous == nil { previous = try ledger.cards(id: incoming.id).first }
                if previous == nil && event.canMatch {
                    previous = try ledger.cards(fingerprint: incoming.fingerprint).first(where: {
                        $0.prompt == incoming.prompt && !$0.isCard && ($0.book == incoming.book || incoming.prompt.count >= 20)
                    })
                }
                var next = previous ?? incoming
                if previous != nil {
                    if next.provider == nil && incoming.provider != nil {
                        next.provider = incoming.provider
                        next.created = incoming.created
                    }
                    if next.state == .unanswered, next.origin.turn == incoming.origin.turn,
                       incoming.origin.turn != nil && !incoming.solution.isEmpty {
                        next.source = incoming.source
                        next.prompt = incoming.prompt
                    }
                    if next.topic.isEmpty { next.topic = incoming.topic }
                    if next.solution.isEmpty { next.solution = incoming.solution }
                    if incoming.state == .wrong {
                        next.reason = incoming.reason
                        next.due = .now
                        next.step = 0
                    }
                    if incoming.state == .wrong || incoming.state == .correct || incoming.state == .corrected {
                        let result: QuestionState = next.state == .wrong && incoming.state == .correct ? .corrected : incoming.state
                        next.record(result, response: incoming.attempt, feedback: incoming.solution)
                    } else if next.state == .unanswered && !incoming.solution.isEmpty { next.state = .studying }
                    if next.origin != incoming.origin && !(next.otherSources ?? []).contains(incoming.origin) {
                        next.otherSources = (next.otherSources ?? []) + [incoming.origin]
                    }
                    if event.follows != nil, !incoming.solution.isEmpty {
                        next.followups = (next.followups ?? []) + [incoming.solution.tutorLimit(1600)]
                    }
                }
                try ledger.put(next)
                try ledger.mark(event.key, id: next.id)
            }
        }
    }
}
