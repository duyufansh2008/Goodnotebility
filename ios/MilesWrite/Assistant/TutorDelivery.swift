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

// The user has reviewed exactly this rendered leaf. This value is retained only by the live
// composer or its local routed retry, never by a plain draft, history persistence or a provider.
struct TutorPDFQuestion: Equatable {
    struct DeskOwner: Equatable {
        let generation: UInt64
        let visit: UUID

        static func newVisit(succeeded: Bool, leavesDesk: Bool) -> UUID? {
            succeeded && leavesDesk ? UUID() : nil
        }
    }

    struct Scope: Equatable {
        let identity: TutorSendPlan.Identity
        let canvas: String
        let directory: URL
        let visit: UUID
        let deskVisit: UUID

        var permitsCustomProvider: Bool {
            if case .relay = identity.target { return true }
            return false
        }
    }

    struct Visit {
        private(set) var id = UUID()
        private(set) var visible = false

        mutating func observe(_ current: Bool) {
            guard visible != current else { return }
            visible = current
            id = UUID()
        }
    }

    let scope: Scope
    let preview: TutorSources.PDFLeafPreview

    func isCurrent(_ currentScope: Scope?, blocks: [BoardBlock]) -> Bool {
        scope.permitsCustomProvider && currentScope == scope && preview.leaf.isCurrent(in: blocks)
    }
}

struct TutorInput: Identifiable, Equatable {
    let id = UUID()
    let text: String
    var name = ""
    var pages: [String] = []
    var previousAnswer = ""
    var publicLookup: TutorLookupIntent? = nil
    var frozenPlan: TutorSendPlan? = nil

    // A failed first question has no history row to reopen. Keep only the identity of
    // its source material, never a second copy of the canvas or a persisted blank row.
    struct FirstQuestionSource: Equatable {
        let canvas: String
        let revision: Int
        let viewport: CGRect?
    }
    var firstQuestionSource: FirstQuestionSource? = nil
    var forbidsWebSearch = false
    var pdfQuestion: TutorPDFQuestion? = nil
    var keepsRetryMode: Bool { publicLookup != nil || forbidsWebSearch || pdfQuestion != nil }

    func forPDFQuestion(_ question: TutorPDFQuestion) -> Self {
        var input = self
        input.pdfQuestion = question
        input.publicLookup = nil
        input.frozenPlan = nil
        input.firstQuestionSource = nil
        input.previousAnswer = ""
        input.forbidsWebSearch = true
        input.name = question.preview.leaf.caption
        input.pages = []
        return input
    }
    var isEmpty: Bool { text.tutorTrim.isEmpty && pages.isEmpty }
    var question: String { text.tutorTrim.isEmpty ? String(localized: "请总结附件内容") : text.tutorTrim }

    // Keep instructions out of the composer, the question book and retries.
    var prompt: String {
        guard !previousAnswer.isEmpty else { return question }
        let suffix = "\n" + String(localized: "接着上次未完成的回答继续") + "\n" + String(previousAnswer.suffix(500)).tutorLimit(1000)
        return question.tutorLimit(2000 - suffix.utf16.count) + suffix
    }

    func frozenForRetry(_ plan: TutorSendPlan) -> Self {
        var input = self
        input.frozenPlan = plan
        return input
    }

    func permitsRetry(_ plan: TutorSendPlan, source: FirstQuestionSource?) -> Bool {
        guard let frozenPlan else { return true }
        return frozenPlan == plan && (firstQuestionSource == nil || firstQuestionSource == source)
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
            throw TutorError("原联网请求的账号、模型或授权已变更，未发送。请重新选择联网后提问。", table: "Assistant")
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

/// The visible scope is also the send policy. A public route cannot carry ordinary fields.
struct TutorSendPlan: Equatable {
    enum Target: Equatable, Sendable {
        case apple, managed, relay(UUID, URL), unconfigured
    }

    struct Identity: Equatable, Sendable {
        let workspace: String
        let book: UUID
        let thread: UUID
        let board: String
        let scope: String
        let generation: UInt64
        let revision: String?
        let permissionEpoch: String?
        let target: Target

        /// Copying explicit question text on this device is not a retry or permission to send it.
        func permitsLocalQuestionRecovery(in current: Self) -> Bool {
            workspace == current.workspace && book == current.book && board == current.board &&
                scope == current.scope && generation == current.generation
        }
    }

    struct Fields: OptionSet {
        let rawValue: Int
        static let picture = Self(rawValue: 1 << 0)
        static let board = Self(rawValue: 1 << 1)
        static let attachments = Self(rawValue: 1 << 2)
        static let history = Self(rawValue: 1 << 3)
        static let memory = Self(rawValue: 1 << 4)
        static let workspace = Self(rawValue: 1 << 5)
    }

    enum Block: Equatable {
        case privateContext, searchUnavailable, pendingEdit
    }

    enum Mode: Equatable {
        case local
        case publicLookup(TutorLookupIntent)
        case ordinary(Fields)
        case blocked(Block)
    }

    struct Access: Equatable {
        var target: Target = .unconfigured
        var lookup: TutorLookupIntent.Destination?
        var permit: TutorPermissions.WebPermit?
    }

    let identity: Identity
    let mode: Mode
    let selection: UUID?
    let selectedObject: String?
    let pinned: Bool
    private let generatedQuestion: Bool

    var lookup: TutorLookupIntent? {
        if case .publicLookup(let lookup) = mode { return lookup }
        return nil
    }

    var isBlocked: Bool {
        if case .blocked = mode { return true }
        return false
    }

    var fields: Fields {
        if case .ordinary(let fields) = mode { return fields }
        return []
    }

    /// An escaping SwiftUI action retains the original selected ID. Read the live
    /// editor when the selection determines the catalog or eligibility for web search.
    @MainActor func checkSource(in editor: CanvasController?, focus: UUID?) throws {
        try Task.checkCancellation()
        guard let editor, editor.editorOwnerGeneration == identity.generation else { throw CloudFailure.identity }
        let followsObject = fields.contains(.board) || lookup != nil
        guard selection == focus, !followsObject || editor.selected == selectedObject else {
            throw TutorError("发送范围已变化。请查看当前范围后再发送。", table: "Assistant")
        }
    }

    @MainActor init(identity: Identity, access: Access, input: TutorInput, forced: Bool, canvas: Bool,
         privateContext: Bool, pendingEdit: Bool, selection: UUID?, selectedObject: String?,
         hasAttachment: Bool, pinned: Bool, textOnly: Bool, includeBoard: Bool, inspect: Bool,
         includeHistory: Bool, includeMemory: Bool, permitsPublicRoute: Bool) {
        self.identity = identity
        self.selection = selection
        self.selectedObject = selectedObject
        self.pinned = pinned
        // A retry no longer comes from the canvas button. Retain its original intent
        // even if the visible prompt is translated or edited in the string catalog.
        let generated = canvas || input.text.tutorTrim.isEmpty || input.frozenPlan?.generatedQuestion == true
        generatedQuestion = generated

        let local = identity.target == .apple
        let explicit = canvas || input.forbidsWebSearch ? nil :
            TutorWeb.forcedQuery(input.text, button: forced || input.publicLookup?.forced == true)
        let noPrivateContext = !privateContext && selection == nil && !hasAttachment && !pinned &&
            (selectedObject == nil || textOnly) && input.pages.isEmpty && input.previousAnswer.isEmpty
        let canConsiderPublic = !canvas && noPrivateContext &&
            (explicit != nil || input.publicLookup != nil ||
             (access.permit != nil && (local || permitsPublicRoute) &&
              (TutorPublicTopic.asksForSources(input.text) || TutorPublicTopic.canonical(input.text) != nil)))
        let acceptsPlainText = canConsiderPublic &&
            TutorRelayWeb.acceptsPlainTurn(input, canvas: false, selection: false, attached: false)
        let allowExplicit: Bool
        if case .relay = identity.target { allowExplicit = acceptsPlainText }
        else { allowExplicit = true }
        let plainTurn = !canvas && noPrivateContext && ((explicit != nil && allowExplicit) ||
            (explicit == nil && (local || permitsPublicRoute || input.publicLookup != nil) && acceptsPlainText))
        if let saved = input.publicLookup {
            // A retry cannot be recast as a wider ordinary request after editing its inputs or changing providers.
            let current = Self.intent(saved.query, forced: saved.forced, identity: identity, access: access)
            mode = plainTurn && !input.forbidsWebSearch && current == saved ?
                .publicLookup(saved) : .blocked(.searchUnavailable)
        } else if explicit != nil && !plainTurn {
            mode = .blocked(.privateContext)
        } else if plainTurn, !input.forbidsWebSearch,
                  let lookup = Self.intent(explicit ?? input.text, forced: explicit != nil, identity: identity, access: access) {
            mode = .publicLookup(lookup)
        } else if explicit != nil {
            mode = .blocked(.searchUnavailable)
        } else if pendingEdit {
            // A normal model turn could replace an existing edit. Public/local read-only work does not.
            mode = local ? .local : .blocked(.pendingEdit)
        } else if local {
            mode = .local
        } else {
            var fields: Fields = []
            if !textOnly {
                fields.insert(.picture)
                if includeBoard && selection == nil {
                    fields.insert(.board)
                    if inspect && !generated { fields.insert(.workspace) }
                }
            }
            if !input.pages.isEmpty { fields.insert(.attachments) }
            if includeHistory { fields.insert(.history) }
            if includeMemory { fields.insert(.memory) }
            mode = .ordinary(fields)
        }
    }

    @MainActor static func intent(_ query: String, forced: Bool, identity: Identity, access: Access) -> TutorLookupIntent? {
        guard access.target == identity.target, let destination = access.lookup, let permit = access.permit,
              permit.scope == identity.scope, permit.epoch == identity.permissionEpoch,
              forced || TutorPublicTopic.asksForSources(query) || TutorPublicTopic.canonical(query) != nil,
              let search = TutorPublicTopic.query(query, forced: forced, originalAuthorized: permit.originalAuthorized) else { return nil }
        let receiver: String
        switch (identity.target, destination) {
        case (.apple, .apple): receiver = TutorPermissions.appleWebReceiver
        case (.managed, .managed): receiver = TutorPermissions.managedWebReceiver
        case (.relay(let id, let endpoint), .relay(let selected, _, _)) where id == selected:
            receiver = TutorPermissions.relayWebReceiver(endpoint)
        default: return nil
        }
        guard permit.receiver == receiver else { return nil }
        return TutorLookupIntent(query: search, forced: forced, destination: destination, scope: identity.scope,
                                 generation: identity.generation, providerRevision: identity.revision, permit: permit)
    }

    /// Preserve the relay's existing question-only offline fallback, including its separate ordinary-text grant.
    /// The transport gets a narrow value; callers have no way to pass a screenshot, note or history here.
    @MainActor static func relayReply(_ intent: TutorLookupIntent, profile: TutorProfile, language: String,
                                      validate: @escaping TutorWeb.DispatchCheck,
                                      exchange: (@Sendable (URLRequest) async throws -> TutorRelayWeb.HTTPReply)? = nil,
                                      permitsTextFallback: @MainActor (TutorJSON) -> Bool,
                                      textFallback: @MainActor (TutorJSON) async throws -> String) async throws -> TutorRelayWeb.Reply {
        guard case .relay(let profileID, let method, let revision) = intent.destination,
              profileID == profile.id, method == profile.searchAccess?.verification.method,
              revision == profile.searchAccess?.revision,
              intent.permit?.receiver == TutorPermissions.relayWebReceiver(profile.base) else { throw CloudFailure.identity }
        do {
            try validate()
            let reply = try await TutorRelayWeb.answer(profile, question: intent.query, forced: true,
                                                       validate: validate, exchange: exchange)
            try validate()
            return reply
        } catch {
            try validate()
            let body: TutorJSON = ["question": intent.query, "offlineSourceFallback": true, "language": language]
            guard !intent.forced, intent.permit?.originalAuthorized == true,
                  TutorPublicTopic.canonical(intent.query) == nil, permitsTextFallback(body) else {
                return .init(answer: TutorWeb.noLiveEvidence, evidence: nil)
            }
            let answer = try await textFallback(body)
            try validate()
            guard !answer.tutorTrim.isEmpty else { throw TutorError() }
            return .init(answer: TutorWeb.noLiveEvidence + "\n\n" + answer, evidence: nil)
        }
    }
}

struct TutorDelivery {
    private(set) var pending: TutorInput?
    var retry: TutorInput?

    func activePDF(staged: TutorPDFQuestion?) -> TutorPDFQuestion? { pending?.pdfQuestion ?? staged }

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
        let requiresRoute = draft?.publicLookup != nil || draft?.pdfQuestion != nil
        let composer = requiresRoute ? nil : draft
        let retry = routedRetry ?? (requiresRoute ? draft : nil)
        guard composer != nil || retry != nil else { return }
        drafts.insert((boardID, Entry(draft: composer, routedRetry: retry)), at: 0)
        if drafts.count > 4 { drafts.removeLast() }
    }
    static func clear() { drafts.removeAll() }
}
