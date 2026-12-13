import Foundation

struct TutorInput: Identifiable, Equatable {
    let id = UUID()
    let text: String
    var name = ""
    var pages: [String] = []
    var isEmpty: Bool { text.tutorTrim.isEmpty && pages.isEmpty }
    var question: String { text.tutorTrim.isEmpty ? String(localized: "请总结附件内容") : text.tutorTrim }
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
