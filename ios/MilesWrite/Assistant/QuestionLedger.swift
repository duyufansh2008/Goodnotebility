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
    var pageCoordinates: Bool?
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
struct QuestionReviewDraft: Codable, Equatable, Sendable {
    let answer: String
    let ink: Data?

    var isEmpty: Bool { answer.isEmpty && ink == nil }

    func validate() throws {
        guard answer.utf8.count <= 16_384,
              (ink?.count ?? 0) <= 4 * 1024 * 1024
        else { throw TutorError(String(localized: "草稿太大，无法保存在本机。", table: "Questions")) }
        if let ink { _ = try PKDrawing(data: ink) }
    }
}

/// Synchronously revoked by the view's scope/protected-data notifications.
final class QuestionReviewAccess: @unchecked Sendable {
    private let lock = NSLock()
    private var allowed = true
    private let validateOwner: (@MainActor @Sendable () -> Bool)?

    init(validateOwner: (@MainActor @Sendable () -> Bool)? = nil) { self.validateOwner = validateOwner }
    var isAllowed: Bool { lock.withLock { allowed } }
    func revoke() { lock.withLock { allowed = false } }

    func admitsCurrentOwner() async -> Bool {
        guard isAllowed else { return false }
        if let validateOwner, !(await validateOwner()) { revoke(); return false }
        return isAllowed
    }
}

struct QuestionReviewTicket: Equatable, Sendable {
    struct Route: Hashable, Sendable {
        let workspace: String
        let card: UUID
    }
    let route: Route
    let revision: String
    let session: UUID
    let access: QuestionReviewAccess

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.route == rhs.route && lhs.revision == rhs.revision && lhs.session == rhs.session && lhs.access === rhs.access
    }
}

// Only the presenting view holds the contents. No deleted answers or images
// are added to the database, history scans, backups, or a global undo stack.
final class QuestionRemoval: Sendable {
    let workspace: String
    let generation: UInt64
    let card: TutorMistake
    let pictures: [QuestionPicture]
    let draft: QuestionReviewDraft?
    let alias: String?
    let access: QuestionReviewAccess

    init(workspace: String, generation: UInt64, card: TutorMistake,
         pictures: [QuestionPicture], draft: QuestionReviewDraft?, alias: String?, access: QuestionReviewAccess) {
        self.workspace = workspace
        self.generation = generation
        self.card = card
        self.pictures = pictures
        self.draft = draft
        self.alias = alias
        self.access = access
    }
}

final class QuestionLedger {
    weak var lastRemoval: QuestionRemoval?
    private let db: OpaquePointer
    private let directory: URL
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private var failure: TutorError { TutorError("题目本未能读写，请检查可用空间后重试。", table: "Questions") }

    init(folder: URL) throws {
        directory = folder
        var folder = folder
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true,
                                    attributes: [.protectionKey: FileProtectionType.complete])
        try manager.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: folder.path)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try Self.protectDatabaseFiles(in: folder)
        var handle: OpaquePointer?
        let path = folder.appending(path: "Questions.sqlite").path
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_FILEPROTECTION_COMPLETE
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            throw TutorError("题目本未能读写，请检查可用空间后重试。", table: "Questions")
        }
        do { try Self.protectDatabaseFiles(in: folder) }
        catch { sqlite3_close(handle); throw error }
        db = handle
        sqlite3_busy_timeout(handle, 2500)
        try run("CREATE TABLE IF NOT EXISTS cards(id TEXT PRIMARY KEY, fingerprint TEXT NOT NULL, payload BLOB NOT NULL)")
        // Review drafts are only read through the matching card session.
        // Never include them in cards, faces, pictures, events or insights.
        try run("CREATE TABLE IF NOT EXISTS review_revisions(id TEXT PRIMARY KEY, version TEXT NOT NULL)")
        try run("CREATE TABLE IF NOT EXISTS review_drafts(id TEXT PRIMARY KEY, revision TEXT NOT NULL, payload BLOB NOT NULL)")
        try run("CREATE INDEX IF NOT EXISTS by_prompt ON cards(fingerprint)")
        try run("CREATE TABLE IF NOT EXISTS faces(id TEXT PRIMARY KEY, payload BLOB NOT NULL)")
        try run("CREATE TABLE IF NOT EXISTS events(key TEXT PRIMARY KEY, card TEXT NOT NULL)")
        try run("CREATE TABLE IF NOT EXISTS insights(id TEXT PRIMARY KEY, provider TEXT, topic TEXT, status TEXT, stamp REAL)")
        try run("CREATE INDEX IF NOT EXISTS by_provider ON insights(provider,topic)")
        try run("CREATE TABLE IF NOT EXISTS pictures(hash TEXT PRIMARY KEY, bytes BLOB NOT NULL)")
        try run("CREATE TABLE IF NOT EXISTS links(card TEXT, hash TEXT, kind TEXT, page TEXT, PRIMARY KEY(card,hash))")
        try run("CREATE INDEX IF NOT EXISTS by_image ON links(hash)")
        try run("CREATE INDEX IF NOT EXISTS by_card ON events(card)")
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
        if try seen("group-v2") == nil {
            var migrated = [URL]()
            try transaction {
                guard try seen("group-v2") == nil else { return }
                // Reindex once without loading all of the student's drawings at once.
                let faces = try previews()
                try run("UPDATE cards SET fingerprint=''")
                for face in faces {
                    try Task.checkCancellation()
                    guard let card = try cards(id: face.id).first else { throw failure }
                    let url = directory.appending(path: face.id.uuidString + ".jpg")
                    var photos = [QuestionPicture]()
                    if FileManager.default.fileExists(atPath: url.path) {
                        photos.append(QuestionPicture(data: try Data(contentsOf: url), kind: .ink))
                        migrated.append(url)
                    }
                    try saveUnique(card, pictures: photos, historical: true)
                }
                try mark("group-v2", id: nil)
            }
            for url in migrated { try? FileManager.default.removeItem(at: url) }
        }
    }
    deinit { sqlite3_close(db) }

    private static func protectDatabaseFiles(in folder: URL) throws {
        let manager = FileManager.default
        for name in ["Questions.sqlite", "Questions.sqlite-journal", "Questions.sqlite-wal", "Questions.sqlite-shm"] {
            let file = folder.appending(path: name)
            let attributes: URLResourceValues
            do { attributes = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) }
            catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile { continue }
            guard attributes.isRegularFile == true, attributes.isSymbolicLink != true else { throw CocoaError(.fileReadInvalidFileName) }
            try manager.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: file.path)
        }
    }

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
        let before = lastRemoval
        try run("BEGIN IMMEDIATE")
        do {
            let result = try operation()
            try run("COMMIT")
            return result
        } catch {
            try? run("ROLLBACK")
            lastRemoval = before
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
    // Called under the ledger's transaction. Existing cards get a version
    // only when opened for review; edits never restore a previous version.
    func reviewRevision(_ id: UUID, matching expected: TutorMistake? = nil) throws -> String? {
        if let expected, try cards(id: id).first != expected { return nil }
        var found = false
        var version: String?
        try run("SELECT version FROM cards LEFT JOIN review_revisions USING(id) WHERE cards.id=?", [id.uuidString]) { row in
            found = true
            if let text = sqlite3_column_text(row, 0) { version = String(cString: text) }
        }
        guard found else { return nil }
        if let version { return version }
        let new = UUID().uuidString
        try run("INSERT INTO review_revisions(id,version) VALUES(?,?)", [id.uuidString, new])
        return new
    }

    func reviewDraft(_ ticket: QuestionReviewTicket) throws -> QuestionReviewDraft? {
        var draft: QuestionReviewDraft?
        try run("SELECT payload FROM review_drafts WHERE id=? AND revision=?",
                [ticket.route.card.uuidString, ticket.revision]) { row in
            let count = Int(sqlite3_column_bytes(row, 0))
            guard (1...5_242_880).contains(count), let bytes = sqlite3_column_blob(row, 0) else { throw failure }
            let value = try PropertyListDecoder().decode(QuestionReviewDraft.self, from: Data(bytes: bytes, count: count))
            try value.validate()
            draft = value
        }
        return draft
    }

    func putReviewDraft(_ draft: QuestionReviewDraft, ticket: QuestionReviewTicket) throws {
        if draft.isEmpty {
            try removeReviewDraft(ticket)
            return
        }
        try draft.validate()
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try run("""
            INSERT INTO review_drafts(id,revision,payload) VALUES(?,?,?)
            ON CONFLICT(id) DO UPDATE SET revision=excluded.revision,payload=excluded.payload
            """, [ticket.route.card.uuidString, ticket.revision], data: try encoder.encode(draft))
    }

    func removeReviewDraft(_ ticket: QuestionReviewTicket) throws {
        try run("DELETE FROM review_drafts WHERE id=? AND revision=?", [ticket.route.card.uuidString, ticket.revision])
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
        if lastRemoval?.card.id == card.id { lastRemoval = nil }
        // Keep review ink, follow-ups and worked solutions off the scrolling path.
        var face = card
        face.attempts = nil
        face.followups = nil
        face.attempt = ""
        face.otherSources = nil
        face.solution = ""
        face.extractedWork = nil
        face.extractedProblem = nil
        face.hasPicture = try !hashes(card.id).isEmpty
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
                [card.id.uuidString, card.matchKey], data: PropertyListEncoder().encode(card))
        try run("UPDATE review_revisions SET version=? WHERE id=?", [UUID().uuidString, card.id.uuidString])
    }
    private func hashes(_ id: UUID) throws -> Set<String> {
        var result = Set<String>()
        try run("SELECT hash FROM links WHERE card=?", [id.uuidString]) { row in
            if let value = sqlite3_column_text(row, 0) { result.insert(String(cString: value)) }
        }
        return result
    }

    func restorablePictures(_ id: UUID) throws -> [QuestionPicture] {
        let images = try pictures(id)
        guard images.allSatisfy({ (1...1_500_000).contains($0.data.count) }),
              Set(images.map(\.id)) == (try hashes(id)) else { throw failure }
        return images
    }

    func firstPictureData(_ id: UUID) throws -> Data? {
        var first: Data?
        try readPictureRows(id, firstOnly: true) { data, _, _ in first = data }
        return first
    }

    func pictures(_ id: UUID) throws -> [QuestionPicture] {
        var result = [QuestionPicture]()
        try readPictureRows(id, firstOnly: false) { data, kind, page in
            result.append(QuestionPicture(data: data, kind: kind, page: page))
        }
        return result
    }

    // Both projections validate the same row and own its bytes before SQLite advances.
    // A preview needs the bytes, not the content identity used by full picture records.
    private func readPictureRows(_ id: UUID, firstOnly: Bool,
                                 visit: (Data, QuestionPicture.Kind, Int?) -> Void) throws {
        let sql = "SELECT bytes,kind,page FROM links JOIN pictures USING(hash) WHERE card=? ORDER BY links.rowid"
        try run(sql + (firstOnly ? " LIMIT 1" : ""), [id.uuidString]) { row in
            guard let bytes = sqlite3_column_blob(row, 0), let name = sqlite3_column_text(row, 1),
                  let kind = QuestionPicture.Kind(rawValue: String(cString: name)) else { throw failure }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(row, 0)))
            let page = sqlite3_column_text(row, 2).flatMap { Int(String(cString: $0)) }
            visit(data, kind, page)
        }
    }

    private func attach(_ pictures: [QuestionPicture], to id: UUID) throws {
        for image in pictures {
            guard !image.data.isEmpty, image.data.count <= 1_500_000 else {
                throw TutorError("图片过大，请取消保存预览。", table: "Questions")
            }
            try run("INSERT OR IGNORE INTO pictures(hash,bytes) VALUES(?,?)", [image.id], data: image.data)
            try run("INSERT OR IGNORE INTO links(card,hash,kind,page) VALUES(?,?,?,?)",
                    [id.uuidString, image.id, image.kind.rawValue, image.page.map(String.init) ?? ""])
        }
    }

    // Called inside the same transaction as the event receipt. Consolidate
    // again after a pending turn has been replaced by its actual problem.
    @discardableResult
    func saveUnique(_ card: TutorMistake, pictures: [QuestionPicture] = [], historical: Bool = false,
                    match: Bool = true) throws -> UUID {
        try attach(pictures, to: card.id)
        if match {
            let candidates = try cards(fingerprint: card.matchKey)
            for var existing in candidates where existing.id != card.id && existing.comparisonText == card.comparisonText {
                if card.needsEvidence || existing.needsEvidence {
                    let evidence = try hashes(card.id)
                    guard !evidence.isEmpty, try hashes(existing.id) == evidence else { continue }
                }
                existing.absorb(card, historical: historical)
                try run("INSERT OR IGNORE INTO links SELECT ?,hash,kind,page FROM links WHERE card=? ORDER BY rowid",
                        [existing.id.uuidString, card.id.uuidString])
                try run("UPDATE events SET card=? WHERE card=?", [existing.id.uuidString, card.id.uuidString])
                try mark("alias-" + card.id.uuidString, id: existing.id)
                try remove(card.id)
                try put(existing)
                return existing.id
            }
        }
        try put(card)
        return card.id
    }

    func remove(_ id: UUID) throws {
        if lastRemoval?.card.id == id { lastRemoval = nil }
        try run("DELETE FROM review_drafts WHERE id=?", [id.uuidString])
        try run("DELETE FROM review_revisions WHERE id=?", [id.uuidString])
        let removed = try hashes(id)
        try run("DELETE FROM links WHERE card=?", [id.uuidString])
        for hash in removed {
            try run("DELETE FROM pictures WHERE hash=? AND NOT EXISTS(SELECT 1 FROM links WHERE hash=?)", [hash, hash])
        }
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
    func collect(_ events: [QuestionEvent], scope: String, pictures: [QuestionPicture] = []) throws {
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
                if event.follows != nil && previous == nil { continue }
                if previous == nil { previous = try ledger.cards(id: incoming.id).first }
                var next = previous ?? incoming
                if let previous {
                    if previous.state == .unanswered && previous.origin.turn == incoming.origin.turn &&
                        incoming.origin.turn != nil && incoming.state != .unanswered {
                        next.source = incoming.source
                        next.prompt = incoming.prompt
                    }
                    next.absorb(incoming, follow: event.follows != nil)
                }
                let id = try ledger.saveUnique(next, pictures: pictures, match: event.canMatch)
                try ledger.mark(event.key, id: id)
            }
        }
    }

    func canonicalID(_ scope: String, id: UUID) throws -> UUID {
        try ledger(scope).seen("alias-" + id.uuidString).flatMap(UUID.init(uuidString:)) ?? id
    }
}
