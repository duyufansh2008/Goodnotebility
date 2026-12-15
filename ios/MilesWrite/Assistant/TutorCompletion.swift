import Foundation

enum TutorCompatibility: Error { case tools, streaming }

// Normalize streamed Chat Completions to the same validated proposal path as JSON.
struct TutorCompletion {
    private static let contract: TutorJSON = {
        guard let url = Bundle.main.url(forResource: "TutorTools", withExtension: "json"),
              let bytes = try? Data(contentsOf: url),
              let data = try? JSONSerialization.jsonObject(with: bytes) as? TutorJSON else { return [:] }
        return data
    }()
    static let instructions = ["studyInstructions", "interactivePrompt"]
        .compactMap { contract[$0] as? String }.joined(separator: "\n")

    static func tools(for body: TutorJSON) throws -> [TutorJSON] {
        guard let definitions = contract["tools"] as? [TutorJSON], definitions.count == 8 else { throw TutorError() }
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
        return definitions.filter { definition in
            switch (definition["function"] as? TutorJSON)?["name"] as? String {
            case "read_pages": return adaptive && inspect && items.contains { ["pdf", "word", "presentation", "epub", "recording"].contains($0["kind"] as? String ?? "") }
            case "search": return inspect && board?["canSearch"] as? Bool == true
            case "inspect": return inspect
            case "edit": return edit
            case "previous": return (body["history"] as? [[String: String]])?.isEmpty == false
            default: return true
            }
        }
    }

    private var answer = ""
    private var name = ""
    private var arguments = ""
    private var reason: String?
    private var lastUpdate = 0
    private(set) var done = false

    mutating func feed(_ line: Data) throws -> String? {
        guard !done, let source = String(data: line, encoding: .utf8) else { throw TutorError() }
        guard source.hasPrefix("data:") else { return nil }
        let data = String(source.dropFirst(5)).tutorTrim
        if data == "[DONE]" { done = true; return nil }
        guard let event = try JSONSerialization.jsonObject(with: Data(data.utf8)) as? TutorJSON,
              event["error"] == nil, let choices = event["choices"] as? [TutorJSON] else { throw TutorError() }
        guard let choice = choices.first else { return nil } // optional usage event
        guard reason == nil, (choice["index"] as? Int ?? 0) == 0 else { throw TutorError() }
        reason = choice["finish_reason"] as? String
        let delta = choice["delta"] as? TutorJSON ?? [:]
        if let calls = delta["tool_calls"] as? [TutorJSON], !calls.isEmpty {
            guard calls.count == 1, (calls[0]["index"] as? Int ?? 0) == 0,
                  let function = calls[0]["function"] as? TutorJSON else { throw TutorError() }
            name += function["name"] as? String ?? ""
            arguments += function["arguments"] as? String ?? ""
            guard name.utf8.count <= 32, arguments.utf8.count <= 262_144 else { throw TutorError() }
        }
        guard let part = delta["content"] as? String, !part.isEmpty else { return nil }
        answer += part
        let size = answer.utf16.count
        guard size <= 64_000 else { throw TutorError() }
        guard lastUpdate == 0 || size - lastUpdate >= 24 else { return nil }
        lastUpdate = size
        return answer
    }

    func finish() throws -> Data {
        guard done || reason != nil, reason == nil || reason == "stop" || reason == "tool_calls" else { throw TutorError() }
        var message: TutorJSON = ["content": answer]
        if reason == "tool_calls" || !name.isEmpty || !arguments.isEmpty {
            guard !name.isEmpty, !arguments.isEmpty else { throw TutorError() }
            message["tool_calls"] = [["function": ["name": name, "arguments": arguments]]]
        }
        return try JSONSerialization.data(withJSONObject: ["choices": [["message": message]]])
    }
}
