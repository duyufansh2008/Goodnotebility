import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// A provider preference is not a credential. Existing workspaces keep their current remote configuration.
enum TutorModelChoice: String {
    case custom, apple
    static let changed = Notification.Name("bar.miles.write.tutor.choiceChanged.v1")
    private static func key(_ scope: String) -> String { "tutor.provider.v1." + scope }
    static func read(_ scope: String, defaults: UserDefaults = .standard) -> Self {
        guard let saved = defaults.string(forKey: key(scope)) else { return .custom }
        return Self(rawValue: saved) ?? .apple // unknown future choices must not silently send a question online
    }
    static func revision(_ scope: String, defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: key(scope) + ".revision")
    }
    func save(_ scope: String, defaults: UserDefaults = .standard) {
        if Self.read(scope, defaults: defaults) != self {
            defaults.set(UUID().uuidString, forKey: Self.key(scope) + ".revision")
        }
        defaults.set(rawValue, forKey: Self.key(scope))
        NotificationCenter.default.post(name: Self.changed, object: scope)
    }
    func route<T>(apple: () throws -> T, custom: () throws -> T) rethrows -> T {
        switch self {
        case .apple: return try apple()
        case .custom: return try custom()
        }
    }
}

/// A fresh local session receives only the current typed question. Network lookup is optional and constrained.
enum OnDeviceTutor {
    enum Status: Error, LocalizedError, Equatable {
        case ready, requiresSystem, unsupportedDevice, intelligenceOff, preparing, unsupportedLanguage, unavailable
        var errorDescription: String? {
            switch self {
            case .ready: return nil
            case .requiresSystem: return String(localized: "本机问答需要 iOS 或 iPadOS 26 或更高版本。", table: "Assistant")
            case .unsupportedDevice: return String(localized: "此设备不支持 Apple Intelligence。", table: "Assistant")
            case .intelligenceOff: return String(localized: "请在系统设置中启用 Apple Intelligence。", table: "Assistant")
            case .preparing: return String(localized: "系统的本机模型尚未就绪，请稍后重试。", table: "Assistant")
            case .unsupportedLanguage: return String(localized: "本机模型不支持当前语言。", table: "Assistant")
            case .unavailable: return String(localized: "本机模型暂不可用。未改用在线服务。", table: "Assistant")
            }
        }
    }

    static func status() -> Status {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            let model = SystemLanguageModel.default
            switch model.availability {
            case .available: return model.supportsLocale(Locale.current) ? .ready : .unsupportedLanguage
            case .unavailable(.deviceNotEligible): return .unsupportedDevice
            case .unavailable(.appleIntelligenceNotEnabled): return .intelligenceOff
            case .unavailable(.modelNotReady): return .preparing
            default: return .unavailable
            }
        }
        #endif
        return .requiresSystem
    }

    static let providerID = "apple-on-device-text-v1"
    static func checkInput(_ input: TutorInput, canvas: Bool, selection: Bool) throws {
        guard input.pages.isEmpty, !canvas, !selection, input.previousAnswer.isEmpty,
              !GraphTutor.requestsGraph(input.text, continuing: false) else {
            throw TutorError("Apple 本机模型仅支持文字。请移除附件或圈选，输入问题，或自行切换到自定义模型。", table: "Assistant")
        }
    }

    static let inputLimit = 3_000 // UTF-8 bytes; the system still enforces its own token limits.

    static func ask(_ input: String, available: () -> Status = status,
                    generate: (String) async throws -> String = respond) async throws -> String {
        try Task.checkCancellation()
        let state = available()
        guard state == .ready else { throw state }
        let question = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, question.utf8.count <= inputLimit else {
            throw TutorError("请缩短问题后重试。", table: "Assistant")
        }
        let answer = try await generate(question)
        try Task.checkCancellation()
        guard !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Status.unavailable }
        return answer
    }

    static func askScoped(_ input: String, live: LiveNarration? = nil, validate: @escaping TutorWeb.DispatchCheck) async throws -> String {
        try await ask(input, generate: { question in
            var instructions = try TutorPrompts.joined(["appleText", "language"],language:live?.promptLanguage)
            if let live { instructions += "\n" + live.direction }
            return try await generate(question,instructions:instructions,validate:validate)
        })
    }

    static func webAnswerScoped(query: String, evidence: String,
                                validate: @escaping TutorWeb.DispatchCheck) async throws -> String {
        try await webAnswer(query: query, evidence: evidence, completion: { prompt, instructions in
            try await generate(prompt, instructions: instructions, validate: validate)
        })
    }

    // Use this offline summarizer when the user explicitly selected public lookup.
    static func webAnswer(query: String, evidence: String, available: () -> Status = status,
                          completion: (String, String) async throws -> String = generate) async throws -> String {
        try Task.checkCancellation()
        let state = available()
        guard state == .ready else { throw state }
        let prompt = String(decoding: try JSONEncoder().encode(["query":query, "excerpts":evidence]), as: UTF8.self)
        let answer = try await completion(prompt, TutorPrompts.joined(["publicEvidence", "language"]))
        try Task.checkCancellation()
        guard !answer.tutorTrim.isEmpty else { throw Status.unavailable }
        return answer.tutorLimit(6000)
    }

    static func withPublicSearch(_ question: String, request: URLRequest, session: URLSession,
                                 onLookup: @escaping @MainActor @Sendable (Bool) -> Void,
                                 validate: @escaping TutorWeb.DispatchCheck) async throws -> (String, TutorWeb.Result?) {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            try await validate()
            let state = status()
            guard state == .ready else { throw state }
            let attempt = ApplePublicLookup { @MainActor in
                try validate()
                // Only the tool's actual invocation changes the progress row. Never surface its arguments.
                onLookup(true)
                defer {
                    // A cancelled or superseded turn must not repaint a newer turn's status.
                    if (try? validate()) != nil { onLookup(false) }
                }
                let result = try await TutorWeb.lookup(request, session: session, validate: validate)
                try validate()
                return result
            }
            let instructions = try TutorPrompts.joined(["appleSearch", "language"])
            let model = SystemLanguageModel.default
            let tool = ApplePublicTutorTool(description: try TutorPrompts.text("publicTool"), attempt: attempt)
            let local = LanguageModelSession(model: model, tools: [tool], instructions: instructions)
            let response: String
            do {
                response = try await local.respond(to: question, options: GenerationOptions(maximumResponseTokens: 512)).content
            } catch {
                try await validate()
                let found = await attempt.result
                if let found, !found.sources.isEmpty {
                    return (String(localized: "本机模型未能完成讲解，仅列出查到的公开资料。", table: "Assistant"), found)
                }
                let searched = await attempt.used
                if searched {
                    return (String(localized: "未能查到可核对的公开资料。未转用其他服务。", table: "Assistant"), nil)
                }
                throw Status.unavailable
            }
            try await validate()
            return try groundedReply(response, evidence: await attempt.result)
        }
        #endif
        throw Status.requiresSystem
    }

    /// Only used for source-dependent turns. If the model skips its tool, its prose is not
    /// evidence of live weather or a current deadline.
    static func groundedReply(_ response: String, evidence: TutorWeb.Result?) throws -> (String, TutorWeb.Result?) {
        guard let evidence, !evidence.sources.isEmpty else {
            return (String(localized: "未能查到可核对的公开资料。未转用其他服务。", table: "Assistant"), nil)
        }
        let answer = response.tutorTrim.tutorLimit(6000)
        guard !answer.isEmpty else { throw Status.unavailable }
        return (answer, evidence)
    }

    private static func respond(_ question: String) async throws -> String {
        try await generate(question, instructions: TutorPrompts.joined(["appleText", "language"]))
    }

    private static func generate(_ question: String, instructions: String) async throws -> String {
        try await generate(question, instructions: instructions, validate: {})
    }

    private static func generate(_ question: String, instructions: String,
                                 validate: @escaping TutorWeb.DispatchCheck) async throws -> String {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            // Never hold the slot during a public lookup or share a session.
            return try await LocalInferenceGate.run(.interactive) {
                try await validate()
                try Task.checkCancellation()
                let current = status()
                guard current == .ready else { throw current }
                let model = SystemLanguageModel.default
                let session = LanguageModelSession(model: model, instructions: instructions)
                do {
                    return try await session.respond(to: question, options: GenerationOptions(maximumResponseTokens: 512)).content
                } catch {
                    try Task.checkCancellation()
                    let state = status()
                    if state != .ready { throw state }
                    throw TutorError("本机模型未能完成回答，请修改或缩短问题。未发送到云端。", table: "Assistant")
                }
            }
        }
        #endif
        throw Status.requiresSystem
    }
}

// One actor serializes the tool's budget; it marks it used before any suspension.
actor ApplePublicLookup {
    private let lookup: @Sendable () async throws -> TutorWeb.Result
    private(set) var used = false
    private(set) var result: TutorWeb.Result?

    init(_ lookup: @escaping @Sendable () async throws -> TutorWeb.Result) { self.lookup = lookup }

    func run() async throws -> String {
        try Task.checkCancellation()
        guard !used else { return try TutorPrompts.text("usedSearch") }
        used = true
        do {
            let found = try await lookup()
            try Task.checkCancellation()
            result = found
            return try TutorWeb.evidence(found)
        } catch {
            try Task.checkCancellation()
            return try TutorPrompts.text("failedSearch")
        }
    }
}

#if canImport(FoundationModels)
@available(iOS 26.0, *)
private struct ApplePublicTutorTool: Tool {
    let name = "lookupPublicSources"
    let description: String
    let attempt: ApplePublicLookup

    @Generable struct Arguments {
        var reason: String
    }

    func call(arguments: Arguments) async throws -> String {
        // Deliberately ignore model-generated arguments: the tool can only use the pre-built original request.
        try await attempt.run()
    }
}
#endif
