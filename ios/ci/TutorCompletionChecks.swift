import Foundation

// Runs against the actual production parser and bundled contracts. No transport,
// account, application, SDK, model, or simulator is involved.
@main
enum TutorCompletionChecks {
    struct Failed: Error { let label: String }
    static func expect(_ condition: @autoclosure () throws -> Bool, _ label: String) throws {
        guard try condition() else { throw Failed(label: label) }
    }
    static func reject(_ label: String, _ operation: () throws -> Void) throws {
        do { try operation() } catch is TutorError { return }
        throw Failed(label: label)
    }
    static func requireSendable<T: Sendable>(_ value: T) {}
    static func event(_ choice: TutorJSON) throws -> Data {
        var line = Data("data: ".utf8)
        line.append(try JSONSerialization.data(withJSONObject: ["choices": [choice]]))
        return line
    }
    static func chunk(_ text: String) throws -> Data { try event(["delta": ["content": text]]) }
    static let done = Data("data: [DONE]\r".utf8)

    static func main() async throws {
        requireSendable(TutorCompletion())
        var stream = TutorCompletion()
        let first = try chunk("e")
        try expect(try stream.feed(first, now: 10) == "e", "first preview")
        try expect(try stream.feed(chunk("\u{301}"), now: 10.04) == nil, "throttled combining mark")
        try expect(try stream.feed(chunk("😀"), now: 10.09) == "e\u{301}😀", "complete preview")
        _ = try stream.feed(event(["finish_reason": "stop"]))
        _ = try stream.feed(Data(#"data: {"usage":{"total_tokens":1}}"#.utf8))
        try reject("late content") { _ = try stream.feed(chunk("late")) }
        _ = try stream.feed(done)
        let complete = try JSONSerialization.jsonObject(with: stream.finish()) as? TutorJSON
        let message = (complete?["choices"] as? [TutorJSON])?.first?["message"] as? TutorJSON
        try expect(message?["content"] as? String == "e\u{301}😀", "normalized text")

        var interleaved = TutorCompletion()
        // Reverse order on the wire; normalize by the original tool index.
        for (idx, name) in [(1, "read_pages"), (0, "inspect")] {
            _ = try interleaved.feed(event(["delta": ["tool_calls": [["index": idx, "id": "call-\(idx)",
                "function": ["name": name, "arguments": "{"]]]]]))
        }
        for idx in 0...1 {
            _ = try interleaved.feed(event(["delta": ["tool_calls": [["index": idx,
                "function": ["arguments": "\"ref\":\(idx + 1)}"]]]]]))
        }
        _ = try interleaved.feed(event(["finish_reason": "tool_calls"]))
        let envelope = try JSONSerialization.jsonObject(with: interleaved.finish()) as? TutorJSON
        let turn = (envelope?["choices"] as? [TutorJSON])?.first?["message"] as? TutorJSON
        let calls = (turn?["tool_calls"] as? [TutorJSON])?.compactMap { $0["function"] as? [String: String] }
        try expect(calls == [["name":"inspect","arguments":"{\"ref\":1}"],
                             ["name":"read_pages","arguments":"{\"ref\":2}"]], "interleaved arguments")

        var interrupted = TutorCompletion()
        _ = try interrupted.feed(first)
        try reject("truncated reply") { _ = try interrupted.finish() }
        try reject("invalid UTF-8") { _ = try interrupted.feed(Data([0xff])) }
        try reject("provider error") { _ = try interrupted.feed(Data(#"data: {"error":"test"}"#.utf8)) }
        var capped = TutorCompletion()
        let astral = String(repeating: "😀", count: 32_000)
        _ = try capped.feed(chunk(astral))
        try reject("64k UTF-16 cap") { _ = try capped.feed(first) }
        try expect(capped.answer == astral, "no mutation after text overflow")
        let argumentFrame = try event(["delta": ["tool_calls": [["index": 0, "function":
            ["name": "inspect", "arguments": String(repeating: "a", count: 262_145)]]]]])
        try reject("argument memory cap") { _ = try interrupted.feed(argumentFrame) }

        let cancelled = try await Task {
            var parser = TutorCompletion()
            _ = try parser.feed(first)
            _ = try parser.feed(done)
            withUnsafeCurrentTask { $0?.cancel() }
            do { _ = try parser.finish(); return false } catch is CancellationError {}
            do { _ = try parser.feed(first); return false } catch is CancellationError {}
            return true
        }.value
        try expect(cancelled, "cancelled request cannot publish final answer or accept input")

        let results = try await withThrowingTaskGroup(of: String.self) { group in
            for id in 0..<24 {
                group.addTask {
                    let expected = "question-\(id)"
                    var parser = TutorCompletion()
                    _ = try parser.feed(chunk(expected))
                    _ = try parser.feed(done)
                    _ = try parser.finish()
                    return parser.answer
                }
            }
            var values = Set<String>()
            for try await answer in group { values.insert(answer) }
            return values
        }
        try expect(results == Set((0..<24).map { "question-\($0)" }), "independent parallel requests")

        // Inspect each actual bundled localization and the tools available with no saved notes.
        for language in ["en", "zh-Hans", "zh-Hant"] {
            let tools = try TutorCompletion.tools(for: ["nativeTutor": 2, "intent": "graph", "language": language])
            let functions = tools.compactMap { $0["function"] as? TutorJSON }
            try expect(functions.count == 1 && functions[0]["name"] as? String == "plot_graph", "graph-only schema")
            try expect(functions[0]["description"] as? String == (try TutorPrompts.text("tool.plot_graph", language: language)),
                       "localized schema")
            try expect(JSONSerialization.isValidJSONObject(tools), "valid local wire representation")
        }
        print("TutorCompletion Swift 6 host checks passed (stream, limits, cancellation, 24 isolated requests, 3 locales)")
    }
}
