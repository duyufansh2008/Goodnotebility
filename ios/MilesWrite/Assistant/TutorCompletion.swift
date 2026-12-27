import Foundation

typealias TutorJSON = [String: Any]

struct TutorError: LocalizedError {
    let errorDescription: String?
    init(_ message: String = "助教返回的内容无法使用，请重试", table: String? = nil) {
        errorDescription = NSLocalizedString(message, tableName: table, comment: "")
    }
}

/// Same immutable catalog used by the managed service. Never interpolate caller-supplied
/// language tags, student text, document excerpts or tool results into system instructions.
enum TutorPrompts {
    private static let catalog: [String: [String: String]]? = {
        guard let url = Bundle.main.url(forResource: "tutor-prompts", withExtension: "json"),
              let bytes = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode([String: [String: String]].self, from: bytes)
    }()

    static func preferred(_ tags: [String]) -> String {
        for tag in tags {
            let locale = Locale.Language(identifier: tag)
            switch locale.languageCode?.identifier {
            case "en": return "en"
            case "zh": return Locale.Language(identifier: locale.maximalIdentifier).script?.identifier == "Hant" ? "zh-Hant" : "zh-Hans"
            default: continue
            }
        }
        return "en"
    }

    static func text(_ key: String, language: String? = nil) throws -> String {
        let locale = language.flatMap { ["en", "zh-Hans", "zh-Hant"].contains($0) ? $0 : nil } ?? preferred(Locale.preferredLanguages)
        guard let value = catalog?[key]?[locale], !value.isEmpty else { throw TutorError() }
        return value
    }

    static func joined(_ keys: [String], language: String? = nil) throws -> String {
        try keys.map { try text($0, language: language) }.joined(separator: "\n")
    }

    private static func localizedSchema(_ schema: Any, field: String? = nil, language: String?) throws -> Any {
        if let list = schema as? [Any] {
            return try list.map { try localizedSchema($0, language: language) }
        }
        guard let original = schema as? TutorJSON else { return schema }
        var result = original
        for (key, value) in original {
            if key == "description", let field {
                result[key] = try text(field == "place" ? "tool.place" : "field." + field, language: language)
            } else {
                result[key] = try localizedSchema(value, field: key, language: language)
            }
        }
        return result
    }

    static func localizedTool(_ tool: TutorJSON, language: String?) throws -> TutorJSON {
        guard var function = tool["function"] as? TutorJSON, let name = function["name"] as? String,
              let parameters = function["parameters"] as? TutorJSON else { throw TutorError() }
        function["description"] = try text("tool." + name, language: language)
        function["parameters"] = try localizedSchema(parameters, language: language)
        var result = tool
        result["function"] = function
        return result
    }
}

enum TutorCompatibility: Error { case tools, streaming }

// Normalize streamed Chat Completions to the same validated proposal path as JSON.
struct TutorCompletion: Sendable {
    // Repeated SSE metadata can outweigh the actual text by orders of
    // magnitude. Keep probes, individual frames and decoded payloads bounded.
    static func wireLimit(events: Bool, limit: Int) -> Int {
        events && limit == 1_048_576 ? 8 * 1_048_576 : limit
    }

    // A cached [String: Any] would share a non-Sendable object graph. Keep the
    // original immutable bytes and materialize a local schema only for tool requests.
    private static let contract: Data? = Bundle.main.url(forResource: "TutorTools", withExtension: "json")
        .flatMap { try? Data(contentsOf: $0) }
    static func guidance(_ body: TutorJSON) throws -> String {
        let intent = body["intent"] as? String ?? "auto"
        var keys = ["native.core"]
        if let mode = body["tutorMode"] as? String,
           ["逐步板书","引导思考","只给提示","快速回答","深度讲解","课堂学习","批改","考试复习","整理笔记"].contains(mode) {
            keys.append("mode." + mode)
        }
        if let subject = body["tutorSubject"] as? String, ["economics","physics","chemistry","math"].contains(subject) {
            keys.append("subject." + subject)
        }
        if intent == "explain" { keys.append("native.explain") }
        else {
            keys += ["native.tools", "native.graph"]
            if intent == "graph" { keys.append("native.graphCall") }
            if intent == "plan" { keys.append("native.planCall") }
        }
        if body["study"] != nil { keys.append("study") }
        if body["collect"] as? Bool == true { keys.append("native.intake") }
        if body["interactive"] as? Bool == true { keys.append("interactive") }
        if body["retryTools"] as? Bool == true { keys.append("native.retry") }
        keys += ["native.customContext", "language"]
        return try TutorPrompts.joined(keys, language: body["language"] as? String)
    }

    static func tools(for body: TutorJSON) throws -> [TutorJSON] {
        guard let bytes = contract,
              let contract = try JSONSerialization.jsonObject(with: bytes) as? TutorJSON,
              var definitions = contract["tools"] as? [TutorJSON], !definitions.isEmpty else { throw TutorError() }
        let native = body["nativeTutor"] as? Int == 2
        let intent = body["intent"] as? String ?? "auto"
        if native {
            guard let extra = contract["nativeTools"] as? [TutorJSON] else { throw TutorError() }
            definitions += extra
        }
        let board = body["board"] as? TutorJSON
        let items = board?["items"] as? [TutorJSON] ?? []
        let reads = board?["reads"] as? [TutorJSON] ?? []
        let adaptive = board == nil || board?["adaptive"] as? Bool == true
        let remaining = (adaptive ? Int.max : 2) - ((body["pages"] as? [String])?.count ?? 0) - reads.count
        guard remaining >= 0 else { throw TutorError() }
        var inspect = false, edit = false
        for item in items {
            let kind = item["kind"] as? String
            guard kind != "excerpt", kind != "audio_locked", let ref = item["ref"] as? Int else { continue }
            let pages = item["pages"] as? Int ?? 100_000
            // Even if every read matches this ref, an unread page must remain.
            if remaining > 0 && pages > reads.count { inspect = true }
            let needsPageCount = !inspect && remaining > 0 && pages > 0
            let needsEditWitness = !edit && kind != "recording"
            let threshold = needsPageCount ? pages : (needsEditWitness ? 1 : 0)
            var matches = 0
            if threshold > 0 {
                for read in reads where read["ref"] as? Int == ref {
                    matches += 1
                    if matches == threshold { break }
                }
            }
            // Below the page threshold, the loop exhausted all reads for this item.
            if needsPageCount && matches < pages { inspect = true }
            if needsEditWitness && matches > 0 { edit = true }
            if (inspect || remaining == 0) && (edit || reads.isEmpty) { break }
        }
        return try definitions.filter { definition in
            guard let name = (definition["function"] as? TutorJSON)?["name"] as? String else { return false }
            if native, body["retryTools"] as? Bool == true, ["graph","plan"].contains(intent) {
                return name == (intent == "graph" ? "plot_graph" : "canvas_plan")
            }
            if native && intent != "auto" && !["search","inspect","read_pages"].contains(name) {
                return (name == "plot_graph" && intent == "graph") || (name == "canvas_plan" && intent == "plan")
            }
            switch name {
            case "read_pages": return adaptive && inspect && items.contains { ["pdf", "word", "presentation", "epub", "recording"].contains($0["kind"] as? String ?? "") }
            case "search": return inspect && board?["canSearch"] as? Bool == true
            case "inspect": return inspect
            case "edit": return edit
            case "previous": return (body["history"] as? [[String: String]])?.isEmpty == false
            default: return true
            }
        }.map { try TutorPrompts.localizedTool($0, language: body["language"] as? String) }
    }

    private struct Call: Sendable {
        var id: String?
        var name = ""
        var arguments = ""
    }
    static let maxCalls = 16
    private var calls = [Int: Call]()
    private var argumentBytes = 0
    private(set) var answer = ""
    private var answerUnits = 0
    private var reason: String?
    private var nextUpdate: TimeInterval = 0
    private(set) var done = false

    // JSONSerialization is deliberately confined to decoding one flexible relay
    // frame. Only immutable Swift values enter the per-request accumulator.
    private struct ToolFragment: Sendable {
        let index: Int
        let id: String?
        let name: String?
        let arguments: String?
    }

    private enum Frame: Sendable {
        case ignored, done
        case delta(String, [ToolFragment], finish: String?)

        static func decode(_ line: Data) throws -> Self {
            guard let source = String(data: line, encoding: .utf8) else { throw TutorError() }
            guard source.hasPrefix("data:") else { return .ignored }
            let data = source.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
            if data.isEmpty { return .ignored }
            if data == "[DONE]" { return .done }
            guard let event = try? JSONSerialization.jsonObject(with: Data(data.utf8)) as? TutorJSON,
                  event["error"] == nil else { throw TutorError("回答已中断") }
            guard let choices = event["choices"] as? [TutorJSON] else {
                if event["usage"] != nil { return .ignored }
                throw TutorError()
            }
            guard let choice = choices.first else { return .ignored }
            guard (choice["index"] as? Int ?? 0) == 0 else { throw TutorError() }
            let delta = choice["delta"] as? TutorJSON
            let raw = delta?["tool_calls"] as? [TutorJSON] ?? []
            let fragments = raw.map { item in
                let function = item["function"] as? TutorJSON
                return ToolFragment(index: item["index"] as? Int ?? (raw.count == 1 ? 0 : -1),
                                    id: item["id"] as? String, name: function?["name"] as? String,
                                    arguments: function?["arguments"] as? String)
            }
            return .delta(delta?["content"] as? String ?? "", fragments, finish: choice["finish_reason"] as? String)
        }
    }

    private mutating func append(_ fragments: [ToolFragment]) throws {
        for fragment in fragments {
            let index = fragment.index
            guard (0..<Self.maxCalls).contains(index) else { throw TutorError() }
            var call = calls[index] ?? Call()
            if let id = fragment.id, !id.isEmpty {
                guard call.id == nil || call.id == id else { throw TutorError() }
                call.id = id
            }
            if let name = fragment.name, name != call.name { call.name += name }
            if let args = fragment.arguments {
                guard args.utf8.count <= 262_144 - argumentBytes else { throw TutorError("接口返回的内容过大。", table: "Assistant") }
                argumentBytes += args.utf8.count
                call.arguments += args
            }
            guard call.name.utf8.count <= 32 else { throw TutorError("接口返回的内容过大。", table: "Assistant") }
            calls[index] = call
        }
    }

    mutating func feed(_ line: Data, now: TimeInterval? = nil) throws -> String? {
        try Task.checkCancellation()
        guard !done else { throw TutorError() }
        let frame = try Frame.decode(line)
        if case .done = frame { done = true; return nil }
        guard case let .delta(part, fragments, finish) = frame else { return nil }
        if let reason {
            // A trailing usage/empty stop frame must never repeat or extend the answer.
            guard part.isEmpty, fragments.isEmpty, finish == nil || finish == reason else { throw TutorError() }
            return nil
        }
        if let finish, !finish.isEmpty { reason = finish }
        try append(fragments)
        guard !part.isEmpty else { return nil }
        let units = part.utf16.count
        guard units <= 64_000 - answerUnits else { throw TutorError("接口返回的内容过大。", table: "Assistant") }
        answerUnits += units
        answer += part
        let now = now ?? ProcessInfo.processInfo.systemUptime
        guard now >= nextUpdate else { return nil }
        nextUpdate = now + 0.08
        return answer
    }

    func finish() throws -> Data {
        try Task.checkCancellation()
        guard done || reason != nil else { throw TutorError("连接已中断，请重试", table: "Assistant") }
        guard reason == nil || reason == "stop" || reason == "tool_calls" else { throw TutorError("回答已中断") }
        var message: TutorJSON = ["content": answer]
        if reason == "tool_calls" || !calls.isEmpty {
            guard !calls.isEmpty else { throw TutorError("回答已中断") }
            message["tool_calls"] = try (0..<calls.count).map { index -> TutorJSON in
                guard let call = calls[index], !call.name.isEmpty, !call.arguments.isEmpty else {
                    throw TutorError("回答已中断")
                }
                return ["function": ["name": call.name, "arguments": call.arguments]]
            }
        }
        return try JSONSerialization.data(withJSONObject: ["choices": [["message": message]]])
    }
}
