import Foundation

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
        let locale = language.flatMap { ["en", "zh-Hans", "zh-Hant"].contains($0) ? $0 : nil } ?? Tutor.language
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
struct TutorCompletion {
    private static let contract: TutorJSON = {
        guard let url = Bundle.main.url(forResource: "TutorTools", withExtension: "json"),
              let bytes = try? Data(contentsOf: url),
              let data = try? JSONSerialization.jsonObject(with: bytes) as? TutorJSON else { return [:] }
        return data
    }()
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
        guard var definitions = contract["tools"] as? [TutorJSON], !definitions.isEmpty else { throw TutorError() }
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
        for item in items where !["excerpt", "audio_locked"].contains(item["kind"] as? String ?? "") {
            guard let ref = item["ref"] as? Int else { continue }
            let count = reads.filter { $0["ref"] as? Int == ref }.count
            if remaining > 0 && count < (item["pages"] as? Int ?? 100_000) { inspect = true }
            if count > 0 && item["kind"] as? String != "recording" { edit = true }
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

    private struct Call {
        var id: String?
        var name = ""
        var arguments = ""
    }
    static let maxCalls = 16
    private var calls = [Int: Call]()
    private var argumentBytes = 0
    private(set) var answer = ""
    private var reason: String?
    private var nextUpdate: TimeInterval = 0
    private(set) var done = false

    private mutating func append(_ fragments: [TutorJSON]) throws {
        for fragment in fragments {
            let index = fragment["index"] as? Int ?? (fragments.count == 1 ? 0 : -1)
            guard (0..<Self.maxCalls).contains(index) else { throw TutorError() }
            var call = calls[index] ?? Call()
            if let id = fragment["id"] as? String, !id.isEmpty {
                guard call.id == nil || call.id == id else { throw TutorError() }
                call.id = id
            }
            let function = fragment["function"] as? TutorJSON
            if let name = function?["name"] as? String, name != call.name { call.name += name }
            if let args = function?["arguments"] as? String {
                argumentBytes += args.utf8.count
                call.arguments += args
            }
            guard call.name.utf8.count <= 32, argumentBytes <= 262_144 else { throw TutorError("接口返回的内容过大。") }
            calls[index] = call
        }
    }

    mutating func feed(_ line: Data) throws -> String? {
        guard !done, let source = String(data: line, encoding: .utf8) else { throw TutorError() }
        guard source.hasPrefix("data:") else { return nil }
        let data = String(source.dropFirst(5)).tutorTrim
        if data.isEmpty { return nil }
        if data == "[DONE]" { done = true; return nil }
        guard let event = try? JSONSerialization.jsonObject(with: Data(data.utf8)) as? TutorJSON,
              event["error"] == nil else { throw TutorError("回答已中断") }
        guard let choices = event["choices"] as? [TutorJSON] else {
            if event["usage"] != nil { return nil }
            throw TutorError()
        }
        guard let choice = choices.first else { return nil }
        guard (choice["index"] as? Int ?? 0) == 0 else { throw TutorError() }
        let finish = choice["finish_reason"] as? String
        let delta = choice["delta"] as? TutorJSON ?? [:]
        let part = delta["content"] as? String ?? ""
        let fragments = delta["tool_calls"] as? [TutorJSON] ?? []
        if let reason {
            // A trailing usage/empty stop frame must never repeat or extend the answer.
            guard part.isEmpty, fragments.isEmpty, finish == nil || finish == reason else { throw TutorError() }
            return nil
        }
        if let finish, !finish.isEmpty { reason = finish }
        try append(fragments)
        guard !part.isEmpty else { return nil }
        answer += part
        guard answer.utf16.count <= 64_000 else { throw TutorError("接口返回的内容过大。") }
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= nextUpdate else { return nil }
        nextUpdate = now + 0.08
        return answer
    }

    func finish() throws -> Data {
        guard done || reason != nil else { throw TutorError("连接已中断，请重试") }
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
