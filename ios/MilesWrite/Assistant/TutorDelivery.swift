import Foundation

struct TutorInput: Identifiable, Equatable {
    let id = UUID()
    let text: String
    var name = ""
    var pages: [String] = []
    var previousAnswer = ""
    var relayWeb = false
    var relayWebForced = false
    var isEmpty: Bool { text.tutorTrim.isEmpty && pages.isEmpty }
    var question: String { text.tutorTrim.isEmpty ? String(localized: "请总结附件内容") : text.tutorTrim }

    // Keep instructions out of the composer, the question book and retries.
    var prompt: String {
        guard !previousAnswer.isEmpty else { return question }
        let suffix = "\n" + String(localized: "接着上次未完成的回答继续") + "\n" + String(previousAnswer.suffix(500)).tutorLimit(1000)
        return question.tutorLimit(2000 - suffix.utf16.count) + suffix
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
        if hasDraft { fail(); return nil }
        defer { pending = nil }
        return pending
    }
}

@MainActor
enum TutorDraftCache {
    private static var drafts: [(String, TutorInput)] = []
    static func take(_ boardID: String) -> TutorInput? {
        guard let index = drafts.firstIndex(where: { $0.0 == boardID }) else { return nil }
        return drafts.remove(at: index).1
    }
    static func put(_ draft: TutorInput?, boardID: String) {
        drafts.removeAll { $0.0 == boardID }
        guard let draft, !draft.isEmpty else { return }
        drafts.insert((boardID, draft), at: 0)
        if drafts.count > 4 { drafts.removeLast() }
    }
    static func clear() { drafts.removeAll() }
}
