import SwiftUI
import CryptoKit
import PDFKit

typealias TutorJSON = [String: Any]

struct TutorError: LocalizedError {
    let errorDescription: String?
    init(_ message: String = "助教返回的内容无法使用，请重试") { errorDescription = NSLocalizedString(message, comment: "") }
}

extension String {
    func tutorLimit(_ limit: Int) -> String {
        guard utf16.count > limit else { return self }
        return String(decoding: utf16.prefix(limit), as: UTF16.self)
    }

    var tutorTrim: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var tutorColor: UIColor? {
        guard hasPrefix("#"), count == 7, let code = Int(dropFirst(), radix: 16), code >= 0 else { return nil }
        return UIColor(red: CGFloat((code >> 16) & 255) / 255,
                       green: CGFloat((code >> 8) & 255) / 255,
                       blue: CGFloat(code & 255) / 255, alpha: 1)
    }
}

// ChatKit forwards complete messages as well as streamed deltas. Append each item only once.
struct TutorStream {
    private var streamed = Set<String>()
    private var completed = false
    private var buffer = ""
    private(set) var answer = ""
    private(set) var proposal: TutorJSON?

    mutating func feed(_ line: String) throws -> String? {
        if line.hasPrefix("data:") {
            buffer += String(line.dropFirst(5)) + "\n"
            guard buffer.utf8.count <= 262_144 else { throw TutorError() }
        }
        guard line.isEmpty, !buffer.isEmpty else { return nil }
        defer { buffer = "" }
        guard let event = try JSONSerialization.jsonObject(with: Data(buffer.utf8)) as? TutorJSON,
              let type = event["type"] as? String else { throw TutorError() }
        let old = answer.count
        switch type {
        case "error": throw TutorError((event["message"] as? String)?.tutorLimit(200) ?? "回答已中断")
        case "thread.item.updated":
            if let update = event["update"] as? TutorJSON,
               update["type"] as? String == "assistant_message.content_part.text_delta",
               let delta = update["delta"] as? String, let id = event["item_id"] as? String {
                streamed.insert(id)
                answer += delta
            }
        case "thread.item.done":
            if let item = event["item"] as? TutorJSON, item["type"] as? String == "assistant_message",
               let id = item["id"] as? String {
                if streamed.insert(id).inserted, let parts = item["content"] as? [TutorJSON] {
                    answer += parts.compactMap { $0["text"] as? String }.joined()
                }
                completed = true
            }
        case "client_effect":
            if event["name"] as? String == "canvas.proposal" {
                guard proposal == nil, let value = event["data"] as? TutorJSON else { throw TutorError() }
                proposal = value
            }
        default: break
        }
        guard answer.utf16.count <= 64_000 else { throw TutorError() }
        return old == answer.count ? nil : answer
    }

    mutating func finish() throws {
        _ = try feed("")
        guard completed || proposal != nil else { throw TutorError("连接已中断，请重试") }
    }
}

struct TutorReference: Identifiable, Codable, Equatable {
    let blockID: String
    let page: Int
    let label: String
    var id: String { blockID + "-" + String(page) }
}

struct TutorTurn: Identifiable, Codable {
    var id = UUID()
    let question: String
    let answer: String
    let sources: [String]
    let output: BoardBlock?
    var references: [TutorReference]?
    var isEdit: Bool?
}

struct TutorThread: Identifiable, Codable {
    var id = UUID()
    var turns: [TutorTurn] = []
    var updated: Date?
    var customTitle: String?
    var title: String {
        if let name = customTitle?.tutorTrim, !name.isEmpty { return name.tutorLimit(80) }
        return turns.first?.question.tutorLimit(36) ?? String(localized: "新对话")
    }

    func matches(_ query: String) -> Bool {
        let term = query.tutorTrim
        if term.isEmpty || title.localizedStandardContains(term) { return true }
        return turns.contains { turn in
            turn.question.localizedStandardContains(term) || turn.answer.localizedStandardContains(term) ||
            turn.sources.contains { $0.localizedStandardContains(term) }
        }
    }

    func transcript() -> String {
        var lines = [title]
        for turn in turns {
            lines.append(String(localized: "提问") + "\n" + turn.question)
            if !turn.sources.isEmpty { lines.append(turn.sources.joined(separator: " · ")) }
            lines.append(String(localized: "回答") + "\n" + turn.answer)
            if let output = turn.output, output.kind == .sheet {
                lines.append(output.rows.map { $0.joined(separator: "\t") }.joined(separator: "\n"))
            }
        }
        return lines.joined(separator: "\n\n")
    }

    func export() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stem = title.replacingOccurrences(of: #"[/\\:*?"<>|\x00-\x1f]"#, with: "_", options: .regularExpression)
        let url = directory.appendingPathComponent(stem.tutorLimit(56) + ".txt")
        try Data(transcript().utf8).write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }

    static func location(_ boardID: String) -> URL {
        let hash = SHA256.hash(data: Data(boardID.utf8)).map { String(format: "%02x", $0) }.joined()
        return URL.applicationSupportDirectory.appending(path: "Tutor/\(hash).plist")
    }

    static func load(_ boardID: String) throws -> [TutorThread] {
        let url = location(boardID)
        do {
            return try PropertyListDecoder().decode([TutorThread].self, from: Data(contentsOf: url))
        } catch CocoaError.fileReadNoSuchFile { return [] }
    }

    static func persist(_ threads: [TutorThread], boardID: String) throws {
        let url = location(boardID)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let file = try PropertyListEncoder().encode(threads)
        try file.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
    }

    var history: [[String: String]] {
        turns.suffix(3).flatMap { turn -> [[String: String]] in
            var content = turn.answer
            if let sheet = turn.output, sheet.kind == .sheet {
                content += "\n" + sheet.rows.map { $0.joined(separator: "\t") }.joined(separator: "\n")
            }
            return [["role": "user", "content": turn.question.tutorLimit(2000)],
                    ["role": "assistant", "content": content.tutorLimit(6000)]]
        }
    }
}

enum Tutor {
    static var language: String {
        let value = Locale.preferredLanguages.first ?? "en"
        if value.hasPrefix("zh") { return value.contains("Hant") ? "zh-Hant" : "zh-Hans" }
        return "en"
    }

    static func request(_ path: String, _ body: TutorJSON) throws -> URLRequest {
        let data = try JSONSerialization.data(withJSONObject: body)
        guard data.count <= 5 * 1024 * 1024 else { throw TutorError("画面和附件超过 5 MB，请减少附件后重试") }
        var request = URLRequest(url: URL(string: "https://miles.bar/write/api/")!.appendingPathComponent(path),
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 95)
        request.httpMethod = "POST"
        request.httpBody = data
        request.setValue("https://miles.bar", forHTTPHeaderField: "Origin")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(path == "ask" ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
        return request
    }

    static func check(_ response: URLResponse, type: String) throws {
        guard let http = response as? HTTPURLResponse, http.url?.host == "miles.bar" else { throw TutorError() }
        switch http.statusCode {
        case 401, 403: throw TutorError("请先在账户设置里登录 Miles Write")
        case 429: throw TutorError("提问过于频繁，请稍后再试")
        case 200 where http.mimeType == type: return
        default: throw TutorError("助教服务暂不可用，请稍后重试")
        }
    }

    static func image(_ source: UIImage) throws -> String {
        let side = max(source.size.width, source.size.height)
        guard side.isFinite, side > 0 else { throw TutorError("画面为空") }
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = 1
        let scale = min(1, 1200 / side)
        let rect = CGRect(x: 0, y: 0, width: max(1, source.size.width * scale), height: max(1, source.size.height * scale))
        let jpeg = UIGraphicsImageRenderer(size: rect.size, format: format).jpegData(withCompressionQuality: 0.79) { ctx in
            UIColor.white.setFill()
            ctx.fill(rect)
            source.draw(in: rect)
        }
        guard jpeg.count <= 1_500_000 else { throw TutorError("图像过大，请缩小后重试") }
        return "data:image/jpeg;base64," + jpeg.base64EncodedString()
    }

    static func name(session: URLSession, context: String, snapshot: UIImage?) async throws -> String {
        let pages = try snapshot.map { [try image($0)] } ?? []
        let body: TutorJSON = ["language": language, "context": context.tutorLimit(2400), "pages": pages]
        let (data, response) = try await session.data(for: request("name", body))
        try check(response, type: "application/json")
        return try boardName(data)
    }

    static func boardName(_ data: Data) throws -> String {
        let names = try JSONDecoder().decode([String: String].self, from: data)
        guard let title = names["board"]?.tutorTrim, !title.isEmpty else {
            throw TutorError("暂时无法判断画板主题，原标题已保留。")
        }
        return title.tutorLimit(64)
    }

    @MainActor
    static func preview(_ block: BoardBlock, page: Int) throws -> String {
        var copy = block
        copy.page = page - 1
        copy.mode = "single"
        guard let bitmap = Documents.preview(copy, maxSize: CGSize(width: 1200, height: 1200)) else {
            throw TutorError("这页没有可用预览")
        }
        return try image(bitmap)
    }

    @MainActor
    static func attachment(_ url: URL) async throws -> [String] {
        let item = try await Documents.load(url)
        return try previews(item)
    }

    @MainActor
    static func previews(_ item: BoardBlock) throws -> [String] {
        let count = min(2, Documents.pageCount(item))
        guard count > 0 else { throw TutorError() }
        return try (1...count).map { try preview(item, page: $0) }
    }

    static func stream(session: URLSession, body: TutorJSON, update: @MainActor (String) -> Void) async throws -> TutorStream {
        let (result, response) = try await session.bytes(for: request("ask", body))
        try check(response, type: "text/event-stream")
        var stream = TutorStream()
        var total = 0
        var next = Date.distantPast
        var bytes = Data()
        for try await byte in result {
            total += 1
            guard total <= 4_194_304, bytes.count <= 262_144 else { throw TutorError() }
            if byte != 10 { bytes.append(byte); continue }
            try Task.checkCancellation()
            if bytes.last == 13 { bytes.removeLast() }
            guard let line = String(data: bytes, encoding: .utf8) else { throw TutorError() }
            bytes.removeAll(keepingCapacity: true)
            if let text = try stream.feed(line), Date() >= next {
                await update(text)
                next = Date().addingTimeInterval(0.045)
            }
        }
        if !bytes.isEmpty {
            guard let line = String(data: bytes, encoding: .utf8) else { throw TutorError() }
            _ = try stream.feed(line)
        }
        try stream.finish()
        return stream
    }
}
