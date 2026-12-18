import Foundation

/// The authorization and destination of a single public lookup. In-memory only, never exported or synced.
struct TutorLookupIntent: Equatable {
    enum Destination: Equatable {
        case apple(consent: String?)
        case managed
        case unavailable
        case relay(profile: UUID, protocolVersion: TutorRelayWeb.Method?, consent: UUID?)
    }
    let query: String
    let forced: Bool
    let destination: Destination
    let scope: String
    let generation: UInt64
    let providerRevision: String?
    var permit: TutorPermissions.WebPermit? = nil
}

struct TutorInput: Identifiable, Equatable {
    let id = UUID()
    let text: String
    var name = ""
    var pages: [String] = []
    var previousAnswer = ""
    var publicLookup: TutorLookupIntent? = nil
    var forbidsWebSearch = false
    var keepsRetryMode: Bool { publicLookup != nil || forbidsWebSearch }
    var isEmpty: Bool { text.tutorTrim.isEmpty && pages.isEmpty }
    var question: String { text.tutorTrim.isEmpty ? String(localized: "请总结附件内容") : text.tutorTrim }

    // Keep instructions out of the composer, the question book and retries.
    var prompt: String {
        guard !previousAnswer.isEmpty else { return question }
        let suffix = "\n" + String(localized: "接着上次未完成的回答继续") + "\n" + String(previousAnswer.suffix(500)).tutorLimit(1000)
        return question.tutorLimit(2000 - suffix.utf16.count) + suffix
    }

    func withoutWebSearch() -> Self {
        var input = self
        input.forbidsWebSearch = true
        return input
    }

    func canStartWebLookup(privateContextRequested: Bool) -> Bool {
        !forbidsWebSearch && publicLookup == nil && !privateContextRequested
    }

    func forPublicLookup(_ intent: TutorLookupIntent) -> Self {
        var input = self
        input.publicLookup = intent
        return input
    }

    func checkedLookup(_ current: (String, Bool) -> TutorLookupIntent?) throws -> TutorLookupIntent? {
        guard let intent = publicLookup else { return nil }
        guard !forbidsWebSearch, current(intent.query, intent.forced) == intent else {
            throw TutorError("原联网请求的账号、模型或授权已变更，未发送。请重新选择联网后提问。")
        }
        return intent
    }

    func continuing(_ answer: String) -> Self {
        var input = self
        input.previousAnswer = answer
        return input
    }

    func joined(_ answer: String) -> String {
        guard !previousAnswer.isEmpty, !answer.hasPrefix(previousAnswer) else { return answer }
        return previousAnswer + answer
    }
}

struct TutorDelivery {
    private(set) var pending: TutorInput?
    var retry: TutorInput?

    mutating func begin(_ input: TutorInput) -> Bool {
        guard !input.isEmpty, pending == nil else { return false }
        pending = input
        retry = nil
        return true
    }

    mutating func complete(_ id: UUID) {
        if pending?.id == id { pending = nil }
    }

    mutating func fail() {
        if let pending { retry = pending }
        pending = nil
    }

    mutating func cancel(hasDraft: Bool) -> TutorInput? {
        if hasDraft || pending?.keepsRetryMode == true { fail(); return nil }
        defer { pending = nil }
        return pending
    }
}

@MainActor
enum TutorDraftCache {
    struct Entry {
        let draft: TutorInput?
        let routedRetry: TutorInput?
    }

    private static var drafts: [(String, Entry)] = []
    static func takeState(_ boardID: String) -> Entry? {
        guard let index = drafts.firstIndex(where: { $0.0 == boardID }) else { return nil }
        return drafts.remove(at: index).1
    }
    static func take(_ boardID: String) -> TutorInput? { takeState(boardID)?.draft }
    static func put(_ draft: TutorInput?, boardID: String, routedRetry: TutorInput? = nil) {
        drafts.removeAll { $0.0 == boardID }
        let draft = draft.flatMap { $0.isEmpty ? nil : $0 }
        let composer = draft?.publicLookup == nil ? draft : nil
        let retry = routedRetry ?? (draft?.publicLookup != nil ? draft : nil)
        guard composer != nil || retry != nil else { return }
        drafts.insert((boardID, Entry(draft: composer, routedRetry: retry)), at: 0)
        if drafts.count > 4 { drafts.removeLast() }
    }
    static func clear() { drafts.removeAll() }
}
