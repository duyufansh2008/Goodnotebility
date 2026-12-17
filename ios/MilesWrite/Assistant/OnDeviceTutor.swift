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
    func save(_ scope: String, defaults: UserDefaults = .standard) {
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

/// Intentionally has no account, attachment, conversation history or network provider.
enum OnDeviceTutor {
    enum Status: Error, LocalizedError, Equatable {
        case ready, requiresSystem, unsupportedDevice, intelligenceOff, preparing, unsupportedLanguage, unavailable
        var errorDescription: String? {
            switch self {
            case .ready: return nil
            case .requiresSystem: return String(localized: "本机问答需要 iOS 或 iPadOS 26 或更高版本。")
            case .unsupportedDevice: return String(localized: "此设备不支持 Apple Intelligence。")
            case .intelligenceOff: return String(localized: "请在系统设置中启用 Apple Intelligence。")
            case .preparing: return String(localized: "系统的本机模型尚未就绪，请稍后重试。")
            case .unsupportedLanguage: return String(localized: "本机模型不支持当前语言。")
            case .unavailable: return String(localized: "本机模型暂不可用。未改用在线服务。")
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
            throw TutorError("Apple 本机模型仅支持文字。请移除附件或圈选，输入问题，或自行切换到自定义模型。")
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
            throw TutorError("请缩短问题后重试。")
        }
        let answer = try await generate(question)
        try Task.checkCancellation()
        guard !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Status.unavailable }
        return answer
    }

    // Retrieval happens only after an explicit /web query. This session never has a network model or tools.
    static func webAnswer(query: String, evidence: String, available: () -> Status = status,
                          completion: (String, String) async throws -> String = generate) async throws -> String {
        try Task.checkCancellation()
        let state = available()
        guard state == .ready else { throw state }
        let prompt = String(decoding: try JSONEncoder().encode(["query":query, "excerpts":evidence]), as: UTF8.self)
        let answer = try await completion(prompt, TutorWeb.instructions)
        try Task.checkCancellation()
        guard !answer.tutorTrim.isEmpty else { throw Status.unavailable }
        return answer.tutorLimit(6000)
    }

    private static func respond(_ question: String) async throws -> String {
        try await generate(question, instructions: """
            You are a study assistant. Answer briefly in the student's language.
            Use only the text in this request. You cannot access files, previous turns, the canvas, or tools.
            Never claim to change a note or inspect an unseen image. Ask the student to enter relevant text
            or use the custom provider for those features.
            """)
    }

    private static func generate(_ question: String, instructions: String) async throws -> String {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            let model = SystemLanguageModel.default
            let session = LanguageModelSession(model: model, instructions: instructions)
            do {
                return try await session.respond(to: question, options: GenerationOptions(maximumResponseTokens: 512)).content
            } catch {
                try Task.checkCancellation()
                let state = status()
                if state != .ready { throw state }
                throw TutorError("本机模型未能完成回答，请修改或缩短问题。未发送到云端。")
            }
        }
        #endif
        throw Status.requiresSystem
    }
}
