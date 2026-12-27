import SwiftUI
import CryptoKit
import Security
import PDFKit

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
    private var openItems = Set<String>()
    private var finishedItems = Set<String>()
    private var answerUTF16Count = 0
    private var completed = false
    private var buffer = ""
    var requestBytes = 0
    var requestCount = 1
    private(set) var answer = ""
    private(set) var proposal: TutorJSON?
    var additionalReads: [TutorJSON] = []

    static func external(text: String, proposal: TutorJSON? = nil) throws -> TutorStream {
        guard text.utf16.count <= 64_000, !text.tutorTrim.isEmpty || proposal != nil else { throw TutorError() }
        var stream = TutorStream()
        stream.answer = text
        stream.answerUTF16Count = text.utf16.count
        stream.proposal = proposal
        stream.completed = true
        return stream
    }

    mutating func feed(_ line: String) throws -> String? {
        if line.hasPrefix("data:") {
            buffer += String(line.dropFirst(5)) + "\n"
            guard buffer.utf8.count <= 262_144 else { throw TutorError() }
        }
        guard line.isEmpty, !buffer.isEmpty else { return nil }
        defer { buffer = "" }
        guard let event = try JSONSerialization.jsonObject(with: Data(buffer.utf8)) as? TutorJSON,
              let type = event["type"] as? String else { throw TutorError() }
        var fragment = ""
        switch type {
        case "error": throw TutorError((event["message"] as? String)?.tutorLimit(200) ?? "回答已中断")
        case "thread.item.updated":
            if let update = event["update"] as? TutorJSON,
               update["type"] as? String == "assistant_message.content_part.text_delta",
               let delta = update["delta"] as? String, let id = event["item_id"] as? String {
                guard !finishedItems.contains(id), !delta.isEmpty else { return nil }
                openItems.insert(id)
                fragment = delta
            }
        case "thread.item.done":
            if let item = event["item"] as? TutorJSON, item["type"] as? String == "assistant_message",
               let id = item["id"] as? String {
                guard finishedItems.insert(id).inserted else { return nil }
                if openItems.remove(id) == nil, let parts = item["content"] as? [TutorJSON] {
                    fragment = parts.compactMap { $0["text"] as? String }.joined()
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
        guard !fragment.isEmpty else { return nil }
        // Counts of UTF-16 units are additive even when a delta extends the last grapheme.
        let units = fragment.utf16.count
        guard units <= 64_000 - answerUTF16Count else { throw TutorError() }
        answerUTF16Count += units
        answer += fragment
        return answer
    }

    mutating func finish() throws {
        _ = try feed("")
        guard openItems.isEmpty, completed || proposal != nil else { throw TutorError("连接已中断，请重试", table: "Assistant") }
    }
}

struct TutorReference: Identifiable, Codable, Equatable {
    let blockID: String
    let page: Int
    let label: String
    var seconds: Double? = nil
    var id: String { blockID + "-" + String(page) + "-" + String(seconds ?? -1) }
}

struct TutorTurn: Identifiable, Codable {
    var id = UUID()
    let question: String
    let answer: String
    let sources: [String]
    let output: BoardBlock?
    var references: [TutorReference]?
    var isEdit: Bool?
    var providerID: String?
    var snippets: [TutorExcerpt]?
    var anchor: CGRect?
    var diagram: TutorDiagram?
    var sourceFocusID: UUID?
    var elapsedMS: Int?
    var firstTextMS: Int?
    var requests: Int?
    var inputBytes: Int?
    var excludeFromPractice: Bool?
    var publicEvidence: TutorWeb.Result?
    var nativeSteps: [TutorStep]?
    var toolName: String?
    var nativeReport: String?
}

struct TutorThread: Identifiable, Codable {
    var id = UUID()
    var turns: [TutorTurn] = []
    var updated: Date?
    var customTitle: String?
    var lessonNotes: [TutorNote]?
    var writingProgress: TutorWritingProgress?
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
            lines.append(String(localized: "提问", table: "Assistant") + "\n" + turn.question)
            if !turn.sources.isEmpty { lines.append(turn.sources.joined(separator: " · ")) }
            lines.append(String(localized: "回答", table: "Assistant") + "\n" + turn.answer)
            if let web = turn.publicEvidence {
                for (i, source) in web.sources.enumerated() where source.verifiedLink {
                    var entry = "[\(i + 1)] " + source.title + " " + source.url.absoluteString
                    if source.verified { entry += "\n" + source.excerpt }
                    lines.append(entry)
                }
            }
            if let graph = turn.output?.mathGraph {
                lines.append(graph.layers.filter { !$0.hidden }.map { $0.label + " " + $0.equation }.joined(separator:"\n"))
            }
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
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try TutorArchive.load(url)
    }

    static func persist(_ threads: [TutorThread], boardID: String) throws {
        let url = location(boardID)
        try TutorArchive.store(threads, url: url)
    }

    var history: [[String: String]] { history(for: nil) }

    func history(for providerID: String?) -> [[String: String]] {
        turns.reversed().prefix(while: { $0.providerID == providerID }).prefix(3).reversed().flatMap { turn -> [[String: String]] in
            var content = turn.answer
            if let steps = turn.nativeSteps, let data = try? JSONEncoder().encode(steps), data.count < 4200 {
                content += "\nLast preview (untrusted): " + String(decoding: data, as: UTF8.self)
            }
            if let graph = turn.output?.mathGraph {
                content += "\n" + GraphTutor.context(graph)
            }
            if let sheet = turn.output, sheet.kind == .sheet {
                content += "\n" + sheet.rows.map { $0.joined(separator: "\t") }.joined(separator: "\n")
            }
            return [["role": "user", "content": turn.question.tutorLimit(2000)],
                    ["role": "assistant", "content": content.tutorLimit(6000)]]
        }
    }
}

// These are permissions for actual external transfers, not a privacy-policy receipt.
struct TutorDisclosure: OptionSet {
    let rawValue: Int
    static let question = Self(rawValue: 1 << 0)
    static let materials = Self(rawValue: 1 << 1)
    static let history = Self(rawValue: 1 << 2)
    static let notes = Self(rawValue: 1 << 3)
    static let transcript = Self(rawValue: 1 << 4)
    static let naming = Self(rawValue: 1 << 5)

    static func content(_ body: TutorJSON, naming: Bool) -> Self {
        if body["recordingSummary"] as? Bool == true { return .transcript }
        var result: Self = naming ? .naming : .question
        if body["image"] != nil || body["board"] != nil || (body["pages"] as? [String])?.isEmpty == false {
            result.insert(.materials)
        }
        if (body["history"] as? [[String: String]])?.isEmpty == false { result.insert(.history) }
        if (body["study"] as? String)?.isEmpty == false { result.insert(.notes) }
        // The catalog can carry a recording title and selected transcript passages, never the audio.
        if let catalog = body["board"] as? TutorJSON,
           let items = catalog["items"] as? [TutorJSON],
           items.contains(where: { ($0["kind"] as? String) == "recording" }) {
            result.insert(.transcript)
        }
        return result
    }

    // The grant is incremental. The student still needs to see the full scope
    // of this particular request, without disclosing unused prior permissions.
    func consentMessage(destination: String, adding: Self) -> String {
        let purpose: String
        if contains(.naming) {
            purpose = String(localized: "建议笔记名称", table: "Assistant")
        } else if self == .transcript {
            purpose = String(localized: "整理录音要点", table: "Assistant")
        } else {
            purpose = String(localized: "回答问题或协助编辑", table: "Assistant")
        }
        let known = subtracting(adding)
        let scope = known.isEmpty
            ? String(localized: "本次发送：\(message)", table: "Assistant")
            : String(localized: "新增授权：\(adding.message)\n本次还会发送（已授权）：\(known.message)", table: "Assistant")
        return String(localized: "接收方：\(destination)\n用途：\(purpose)\n\(scope)\n\n本空间会记住对此接收方的授权，可在「AI 模型」撤回。", table: "Assistant")
    }

    var message: String {
        var types: [String] = []
        if contains(.question) { types.append(String(localized: "问题文字", table: "Assistant")) }
        if contains(.materials) { types.append(String(localized: "截图、附件页面或所选笔记资料", table: "Assistant")) }
        if contains(.history) { types.append(String(localized: "对话历史", table: "Assistant")) }
        if contains(.notes) { types.append(String(localized: "画板文字、图形数据或启用的学习记忆", table: "Assistant")) }
        if contains(.transcript) { types.append(String(localized: "所选录音的转写文字（不含音频）", table: "Assistant")) }
        if contains(.naming) { types.append(String(localized: "用于命名的笔记文字", table: "Assistant")) }
        return types.joined(separator: " · ")
    }
}

@MainActor
final class TutorPermissions {
    static let shared = TutorPermissions(defaults: .standard)
    typealias Prompt = @MainActor (_ destination: String, _ types: TutorDisclosure) async throws -> Bool
    private let defaults: UserDefaults
    private var pending = false
    static let revoked = Notification.Name("bar.miles.write.tutor.permissionsRevoked")
    struct WebPermit: Equatable, Sendable {
        let scope: String
        let receiver: String
        let epoch: String?
        let recipientRevision: String?
        let originalAuthorized: Bool
    }

    // The settings below only identify data processors; they are not credentials or notes.
    static let appleWebReceiver = "public-web:miles.bar:apple"
    static let managedWebReceiver = "public-web:miles.bar:managed"
    static func relayWebReceiver(_ base: URL) -> String { "public-web:relay:" + base.absoluteString }
    init(defaults: UserDefaults) { self.defaults = defaults }

    private func storageKey(_ scope: String) -> String { "TutorDisclosure.v1." + scope }
    private func receiverKey(_ destination: String) -> String {
        SHA256.hash(data: Data(destination.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func grants(_ scope: String) -> [String: Int] {
        defaults.dictionary(forKey: storageKey(scope)) as? [String: Int] ?? [:]
    }

    func permits(_ data: TutorDisclosure, scope: String, receiver: String) -> Bool {
        TutorDisclosure(rawValue: grants(scope)[receiverKey(receiver)] ?? 0).isSuperset(of: data)
    }

    func epoch(_ scope: String) -> String? {
        defaults.string(forKey: storageKey(scope) + ".epoch")
    }

    private func webKey(_ scope: String, _ receiver: String) -> String {
        storageKey(scope) + ".publicWeb." + receiverKey(receiver)
    }

    /// Before the first revocation, an existing user opt-in or a deliberate one-shot may be used.
    /// Once revoked, only fresh settings authorization for this exact receiver can permit dispatch.
    func webPermit(scope: String, receiver: String, existingConsent: Bool) -> WebPermit? {
        let epoch = epoch(scope)
        let saved = defaults.dictionary(forKey: webKey(scope, receiver)) as? [String: String]
        if let saved {
            guard saved["allowed"] == "1", saved["epoch"] == (epoch ?? ""), let revision = saved["revision"] else { return nil }
            return .init(scope: scope, receiver: receiver, epoch: epoch, recipientRevision: revision,
                         originalAuthorized: saved["original"] != "0")
        }
        guard existingConsent, epoch == nil else { return nil }
        return .init(scope: scope, receiver: receiver, epoch: nil, recipientRevision: nil, originalAuthorized: false)
    }

    /// The switch represents a successful capability check, not a legacy default or raw-text permission.
    func confirmedWeb(scope: String, receiver: String) -> WebPermit? {
        guard let record = defaults.dictionary(forKey: webKey(scope, receiver)) as? [String: String],
              record["verified"] == "1" else { return nil }
        return webPermit(scope: scope, receiver: receiver, existingConsent: false)
    }

    func webRevision(scope: String, receiver: String) -> String? {
        (defaults.dictionary(forKey: webKey(scope, receiver)) as? [String: String])?["revision"]
    }

    func setWeb(_ allowed: Bool, scope: String, receiver: String, originalAuthorized: Bool = false, afterVerification: Bool = false) {
        let verified = allowed && (afterVerification || confirmedWeb(scope: scope, receiver: receiver) != nil)
        defaults.set(["verified": verified ? "1" : "0", "allowed": allowed ? "1" : "0", "original": originalAuthorized ? "1" : "0", "epoch": epoch(scope) ?? "", "revision": UUID().uuidString],
                     forKey: webKey(scope, receiver))
        NotificationCenter.default.post(name: TutorRelayWeb.searchGrantChanged, object: scope)
    }

    func checkWeb(_ permit: WebPermit) throws {
        try Task.checkCancellation()
        guard webPermit(scope: permit.scope, receiver: permit.receiver, existingConsent: true) == permit else {
            throw TutorError("已撤回此空间的外部 AI 授权。请在 AI 模型设置中恢复联网。", table: "Assistant")
        }
    }

    func revoke(_ scope: String) {
        defaults.set(UUID().uuidString, forKey: storageKey(scope) + ".epoch")
        defaults.removeObject(forKey: storageKey(scope))
        NotificationCenter.default.post(name: Self.revoked, object: scope)
    }

    func authorize(_ data: TutorDisclosure, scope: String, receiver: String, label: String,
                   validate: @MainActor () throws -> Void, prompt: Prompt) async throws {
        try validate()
        guard !permits(data, scope: scope, receiver: receiver) else { return }
        guard !pending else { throw TutorError("请先完成打开的 AI 隐私确认。", table: "Assistant") }
        let stamp = epoch(scope), key = receiverKey(receiver)
        let old = TutorDisclosure(rawValue: grants(scope)[key] ?? 0)
        pending = true
        defer { pending = false }
        guard try await prompt(label, data.subtracting(old)) else { throw TutorError("未发送。可继续离线书写。", table: "Assistant") }
        try validate()
        guard stamp == epoch(scope) else { throw CancellationError() }
        var updated = grants(scope)
        updated[key] = old.union(data).rawValue
        defaults.set(updated, forKey: storageKey(scope))
    }

    func approve(_ data: TutorDisclosure, scope: String, receiver: String, label: String,
                 validate: @escaping @MainActor () throws -> Void, prompt: Prompt) async throws -> @MainActor () throws -> Void {
        try await authorize(data, scope: scope, receiver: receiver, label: label, validate: validate, prompt: prompt)
        return {
            try validate()
            guard self.permits(data, scope: scope, receiver: receiver) else {
                throw TutorError("已撤回外部 AI 权限。", table: "Assistant")
            }
        }
    }

    static func ask(destination: String, sending: TutorDisclosure, adding: TutorDisclosure) async throws -> Bool {
        let prompt = TutorConsentPrompt()
        return try await withTaskCancellationHandler {
            try await prompt.present(details: sending.consentMessage(destination: destination, adding: adding))
        } onCancel: {
            Task { @MainActor in prompt.finish(false, dismiss: true) }
        }
    }
}

@MainActor
private final class TutorConsentPrompt {
    private var answer: CheckedContinuation<Bool, any Error>?
    private weak var alert: UIAlertController?

    func present(details: String) async throws -> Bool {
        try Task.checkCancellation()
        let presenters = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
            .compactMap { $0.keyWindow?.rootViewController }
        guard presenters.count == 1, var view = presenters.first else { throw TutorError("请从当前书写窗口重试。", table: "Assistant") }
        while let next = view.presentedViewController { view = next }
        guard !(view is UIAlertController), !view.isBeingDismissed,
              view.viewIfLoaded?.window != nil else { throw TutorError("请关闭其他提示后重试。", table: "Assistant") }
        let title = String(localized: "允许发送给外部 AI？", table: "Assistant")
        let alert = UIAlertController(title: title, message: details, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "保持本机", table: "Assistant"), style: .cancel) { [weak self] _ in
            self?.finish(false)
        })
        alert.addAction(UIAlertAction(title: String(localized: "允许发送", table: "Assistant"), style: .default) { [weak self] _ in
            self?.finish(true)
        })
        return try await withCheckedThrowingContinuation { answer in
            self.answer = answer
            self.alert = alert
            view.present(alert, animated: true)
        }
    }

    func finish(_ value: Bool, dismiss: Bool = false) {
        let pending = answer
        answer = nil
        if dismiss { alert?.dismiss(animated: true) }
        pending?.resume(returning: value)
    }
}

enum Tutor {
    static var language: String {
        TutorPrompts.preferred(Locale.preferredLanguages)
    }

    static func request(_ path: String, _ body: TutorJSON, admin: String) throws -> URLRequest {
        guard ["ask", "name"].contains(path), !admin.isEmpty else { throw CloudFailure.identity }
        let data = try JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes])
        guard data.count <= 5 * 1024 * 1024 else { throw TutorError("画面和附件超过 5 MB，请减少附件后重试", table: "Assistant") }
        var request = URLRequest(url: URL(string: "https://miles.bar/write/api/admin/")!.appendingPathComponent(path),
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 95)
        request.httpMethod = "POST"
        request.httpBody = data
        request.setValue("https://miles.bar", forHTTPHeaderField: "Origin")
        request.setValue(admin, forHTTPHeaderField: "X-Write-Subject")
        request.setValue("to-tokens-v1", forHTTPHeaderField: "X-Write-Model-Recipient")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(path == "ask" ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
        return request
    }

    static func check(_ response: URLResponse, type: String) throws {
        guard let http = response as? HTTPURLResponse, http.url?.host == "miles.bar" else { throw TutorError() }
        switch http.statusCode {
        case 401, 403: throw TutorError("请先在账户设置里登录 Goodnotebility", table: "Assistant")
        case 429: throw TutorError("提问过于频繁，请稍后再试", table: "Assistant")
        case 200 where http.mimeType == type: return
        default: throw TutorError("助教服务暂不可用，请稍后重试", table: "Assistant")
        }
    }

    // The source is an immutable preview. Keep the JPEG pass off the UI actor.
    static func encodedCapture(_ source: UIImage) async throws -> String {
        try Task.checkCancellation()
        return try image(source)
    }

    static func image(_ source: UIImage, budget: Int? = nil) throws -> String {
        let side = max(source.size.width, source.size.height)
        guard side.isFinite, side > 0 else { throw TutorError("画面为空", table: "Assistant") }
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = 1
        var scale = min(1, 1200 / side)
        let prefix = "data:image/jpeg;base64,"
        let limit = min(1_500_000, ((budget ?? 2_100_000) - prefix.utf8.count) / 4 * 3)
        while limit > 0 {
            try Task.checkCancellation()
            let rect = CGRect(x: 0, y: 0, width: max(1, source.size.width * scale), height: max(1, source.size.height * scale))
            let jpeg = UIGraphicsImageRenderer(size: rect.size, format: format).jpegData(withCompressionQuality: 0.79) { ctx in
                UIColor.white.setFill()
                ctx.fill(rect)
                source.draw(in: rect)
            }
            if jpeg.count <= limit { return prefix + jpeg.base64EncodedString() }
            guard budget != nil, side * scale > 320 else { break }
            let ratio = sqrt(CGFloat(limit) / CGFloat(jpeg.count))
            let next = max(320 / side, scale * min(0.85, 0.92 * ratio))
            guard next < scale else { break }
            scale = next
        }
        throw TutorError("画面和附件超过 5 MB，请减少附件后重试", table: "Assistant")
    }

    @MainActor
    static func name(account: CloudAccount, context: String, snapshot: UIImage?) async throws -> String {
        let route = try TutorRoute(account: account)
        let pages = try snapshot.map { [try image($0)] } ?? []
        let body: TutorJSON = ["language": language, "context": context.tutorLimit(2400), "pages": pages]
        let result: String
        let permission = try await route.approve(body, naming: true, account: account)
        if let profile = route.personal {
            let response = try await TutorProvider.respond(profile, naming: true, body: body, verify: permission) { _ in }
            result = try TutorProvider.title(response.answer)
        } else {
            try permission()
            let (data, response) = try await account.session.data(for: request("name", body, admin: route.subject))
            try check(response, type: "application/json")
            result = try boardName(data)
        }
        try route.check(account)
        return result
    }

    static func boardName(_ data: Data) throws -> String {
        let names = try JSONDecoder().decode([String: String].self, from: data)
        guard let title = names["board"]?.tutorTrim, !title.isEmpty else {
            throw TutorError("暂时无法判断画板主题，原标题已保留。", table: "Assistant")
        }
        return title.tutorLimit(64)
    }

    @MainActor
    static func preview(_ block: BoardBlock, page: Int) throws -> String {
        var copy = block
        copy.page = page - 1
        copy.mode = "single"
        let pdf = block.kind == .pdf ? try Documents.extractionPDF(block.data) : nil
        guard let bitmap = Documents.preview(copy, maxSize: CGSize(width: 1200, height: 1200), cachedPDF: pdf) else {
            throw TutorError("这页没有可用预览", table: "Assistant")
        }
        return try image(bitmap)
    }

    @MainActor
    static func attachment(_ url: URL) async throws -> [String] {
        let item = try await Documents.load(url)
        return try previews(item)
    }

    @MainActor
    static func previews(_ item: BoardBlock, pages: [Int]) throws -> [String] {
        var size = 0
        return try pages.map { page in
            let value = try autoreleasepool { try preview(item, page: page) }
            size += value.utf8.count
            guard size <= 5 * 1024 * 1024 else { throw TutorError("画面和附件超过 5 MB，请减少附件后重试", table: "Assistant") }
            return value
        }
    }

    @MainActor
    static func previews(_ item: BoardBlock) throws -> [String] {
        let count = min(2, Documents.pageCount(item))
        guard count > 0 else { throw TutorError() }
        return try (1...count).map { try preview(item, page: $0) }
    }

    @MainActor
    static func stream(account: CloudAccount, route: TutorRoute, body: TutorJSON,
                       writingPage: Bool = false, webDispatch: TutorWeb.DispatchCheck? = nil,
                       update: @MainActor (String) -> Void) async throws -> TutorStream {
        // The prompt may outlive the editor. Check the source before persisting
        // any new grant as well as before and after transport.
        let validate = try await route.approve(body, naming: false, account: account, currentSource: webDispatch)
        if let profile = route.personal {
            let response = try await TutorProvider.respond(profile, naming: false, body: body, writingPage: writingPage, verify: validate) { text in
                if route.isCurrent(account) { update(text) }
            }
            try validate()
            return response
        }
        let response = try await adminStream(session: account.session, subject: route.subject, body: body, verify: validate) { text in
            if route.isCurrent(account) { update(text) }
        }
        try validate()
        return response
    }

    @MainActor private static func adminStream(session: URLSession, subject: String, body: TutorJSON,
                                    verify: @MainActor () throws -> Void,
                                    update: @MainActor (String) -> Void) async throws -> TutorStream {
        let outgoing = try request("ask", body, admin: subject)
        try verify()
        try Task.checkCancellation()
        let (result, response) = try await session.bytes(for: outgoing)
        try check(response, type: "text/event-stream")
        var stream = TutorStream()
        stream.requestBytes = outgoing.httpBody?.count ?? 0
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
                update(text)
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

/// A saved provider is never shared across account and guest workspaces.
/// The endpoint, selection and credential are written together to avoid
/// accidentally sending an old key to a newly entered address.
struct TutorProfile: Codable, Equatable {
    let id: UUID
    let base: URL
    let token: String
    let assistant: String
    let naming: String
    var briefModel: String? = nil
    var searchAccess: TutorRelayWeb.Access? = nil

    init(endpoint: String, key: String, assistant: String, naming: String, id: UUID = UUID()) throws {
        base = try TutorProvider.endpoint(endpoint)
        token = try TutorProvider.credential(key)
        guard TutorProvider.validModel(assistant), TutorProvider.validModel(naming) else {
            throw TutorError("请选择助教模型和命名模型。", table: "Assistant")
        }
        self.assistant = assistant
        self.naming = naming
        self.id = id
    }

    func checked() throws -> TutorProfile {
        var copy = try TutorProfile(endpoint: base.absoluteString, key: token, assistant: assistant, naming: naming, id: id)
        if let briefModel, TutorProvider.validModel(briefModel) { copy.briefModel = briefModel }
        copy.searchAccess = searchAccess
        return copy
    }
}

enum TutorVault {
    static func scope(subject: String, personal: Bool) -> String {
        let name = personal && !subject.isEmpty ? "account:" + subject : "guest"
        return SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func query(_ scope: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "bar.miles.write.native.models.v1",
         kSecAttrAccount as String: scope, kSecAttrSynchronizable as String: false]
    }

    static func read(_ scope: String) throws -> TutorProfile? {
        #if DEBUG && targetEnvironment(simulator)
        if PaperUIRelay.book != nil { return PaperUIRelay.profile }
        #endif
        var request = query(scope)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data,
              let profile = try? JSONDecoder().decode(TutorProfile.self, from: bytes).checked()
        else { throw TutorError("无法读取本机钥匙串，请解锁设备后重试。", table: "Assistant") }
        return profile
    }

    static func save(_ profile: TutorProfile, scope: String) throws {
        var request = query(scope)
        let value: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(profile.checked()),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var result = SecItemUpdate(request as CFDictionary, value as CFDictionary)
        if result == errSecItemNotFound {
            request.merge(value) { _, new in new }
            result = SecItemAdd(request as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw TutorError("无法保存到本机钥匙串。", table: "Assistant") }
    }

    static func remove(_ scope: String) throws {
        let result = SecItemDelete(query(scope) as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw TutorError("无法移除本机密钥。", table: "Assistant") }
    }
}

struct TutorRoute {
    let generation: UInt64
    let subject: String
    let scope: String
    let personal: TutorProfile?
    var providerID: String { personal?.id.uuidString ?? "managed-admin-v1" }
    static let managedRecipient = "miles.bar → To-Tokens"
    var disclosureReceiver: String { personal?.base.absoluteString ?? "managed:miles.bar:to-tokens:v1" }

    @MainActor init(account: CloudAccount) throws {
        guard !account.workspaceLocked else { throw CloudFailure.identity }
        generation = account.generation
        subject = account.subject
        scope = TutorVault.scope(subject: account.subject, personal: account.inAccountWorkspace)
        // This legacy route is exclusively online (naming, graph tools and managed/admin included).
        // Refuse BEFORE reading credentials or creating any network request.
        guard TutorModelChoice.read(scope) == .custom else {
            throw TutorError("Apple 本机模型仅支持文字。请移除附件或圈选，输入问题，或自行切换到自定义模型。", table: "Assistant")
        }
        if account.isAdmin && account.inAccountWorkspace {
            personal = nil
        } else {
            guard let profile = try TutorVault.read(scope) else { throw TutorError("请先设置 AI 接口和模型。", table: "Assistant") }
            personal = profile
        }
    }

    @MainActor func isCurrent(_ account: CloudAccount) -> Bool {
        !account.workspaceLocked && TutorModelChoice.read(scope) == .custom &&
        generation == account.generation && subject == account.subject &&
        (account.inAccountWorkspace && account.isAdmin) == (personal == nil) &&
        scope == TutorVault.scope(subject: account.subject, personal: account.inAccountWorkspace)
    }

    @MainActor func approve(_ body: TutorJSON, naming: Bool, account: CloudAccount,
                            currentSource: (@MainActor () throws -> Void)? = nil) async throws -> @MainActor () throws -> Void {
        let data = TutorDisclosure.content(body, naming: naming)
        let receiver = disclosureReceiver
        let label = personal?.base.absoluteString ?? Self.managedRecipient
        let permissions = TutorPermissions.shared, epoch = TutorPermissions.shared.epoch(scope)
        let validate: @MainActor () throws -> Void = {
            try self.check(account)
            guard permissions.epoch(self.scope) == epoch else { throw CancellationError() }
            try currentSource?()
        }
        if personal == nil && !naming {
            // Verify the managed provider without sending content or credentials
            // before asking permission (old/unconfigured backends fail closed).
            try validate()
            let url = URL(string: "https://miles.bar/write/api/ios/ai-recipient")!
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
            req.httpShouldHandleCookies = false
            let (bytes, response) = try await CloudTransport.send(req, session: account.session, deadline: .seconds(8))
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  (try? JSONDecoder().decode([String: String].self, from: bytes)["recipient"]) == "to-tokens-v1" else {
                throw TutorError("暂时无法核实 AI 接收方，未发送。", table: "Assistant")
            }
        }
        return try await permissions.approve(data, scope: scope, receiver: receiver, label: label,
            validate: validate, prompt: { destination, adding in
                try await TutorPermissions.ask(destination: destination, sending: data, adding: adding)
            })
    }

    @MainActor func check(_ account: CloudAccount) throws {
        try Task.checkCancellation()
        guard isCurrent(account) else { throw CloudFailure.identity }
        if let personal {
            guard var current = try TutorVault.read(scope) else { throw CloudFailure.identity }
            // Search-only grants have independent per-request validation. They do not revoke ordinary chat.
            current.searchAccess = personal.searchAccess
            guard current == personal else { throw CloudFailure.identity }
        }
    }
}

enum TutorProvider {
    // Never reuse the account session for a user-provided origin. This session
    // has no cookies, credential store, cached requests or HTTP redirects.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        #if DEBUG && targetEnvironment(simulator)
        if PaperUIRelay.book != nil { config.protocolClasses = [PaperUIRelay.self] }
        #endif
        config.timeoutIntervalForRequest = 90
        config.timeoutIntervalForResource = 120
        return URLSession(configuration: config, delegate: CloudTransport(), delegateQueue: nil)
    }()

    static func endpoint(_ input: String) throws -> URL {
        let address = input.tutorTrim
        guard address.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              address.rangeOfCharacter(from: .controlCharacters) == nil,
              address.utf8.count <= 1600, !address.contains("\\"),
              var parts = URLComponents(string: address), parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, (1...65535).contains(parts.port ?? 443),
              !parts.path.contains("\\"), !parts.path.contains("//"),
              !parts.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
        else { throw TutorError("请输入不含密钥、参数或账号信息的 HTTPS 接口地址。", table: "Assistant") }
        var path = parts.path
        while path.hasSuffix("/") { path.removeLast() }
        for suffix in ["/chat/completions", "/models", "/responses"] where path.hasSuffix(suffix) {
            path.removeLast(suffix.count)
        }
        parts.path = path.isEmpty ? "/v1" : path
        parts.scheme = "https"
        guard let url = parts.url else { throw TutorError("请输入有效的接口地址。", table: "Assistant") }
        return url
    }

    static func credential(_ value: String) throws -> String {
        let key = value.tutorTrim
        guard (1...4096).contains(key.utf8.count), key.utf8.allSatisfy({ (33...126).contains($0) })
        else { throw TutorError("请输入有效的 API 密钥。", table: "Assistant") }
        return key
    }

    static func validModel(_ name: String) -> Bool {
        !name.isEmpty && name == name.tutorTrim && name.utf8.count <= 256 &&
            name.rangeOfCharacter(from: .controlCharacters) == nil
    }

    static func request(base: URL, key: String, body: TutorJSON?) throws -> URLRequest {
        let root = try endpoint(base.absoluteString)
        let address = body == nil ? root.appendingPathComponent("models") :
            root.appendingPathComponent("chat").appendingPathComponent("completions")
        var request = URLRequest(url: address, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpShouldHandleCookies = false
        request.httpMethod = body == nil ? "GET" : "POST"
        request.setValue("Bearer " + (try credential(key)), forHTTPHeaderField: "Authorization")
        request.setValue(body?["stream"] as? Bool == true ? "text/event-stream, application/json" : "application/json", forHTTPHeaderField: "Accept")
        if let body {
            let bytes = try JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes])
            guard bytes.count <= 5 * 1024 * 1024 else { throw TutorError("画面和附件超过 5 MB，请减少附件后重试", table: "Assistant") }
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = bytes
            #if DEBUG && targetEnvironment(simulator)
            if PaperUIRelay.book != nil, address.host == "exam.invalid" {
                guard body["tools"] == nil, let messages = body["messages"] as? [TutorJSON], messages.count == 2,
                      let system = messages.first?["content"] as? String, system.contains(TutorWritingAnswer.instructions),
                      let parts = messages.last?["content"] as? [TutorJSON], parts.count == 2,
                      let text = parts.first?["text"] as? String, text.contains(ExamUIData.question),
                      text.contains("choiceBox"), text.contains("highlightBox"), text.contains("pencils"),
                      let image = parts.last?["image_url"] as? TutorJSON, image["url"] is String,
                      let page = (1...11).first(where:{ text.contains("only the supplied page \($0).") })
                else { throw TutorError() }
                request.setValue(String(page),forHTTPHeaderField:"X-Synthetic-Page")
            }
            #endif
        }
        return request
    }

    static func models(_ data: Data) throws -> [String] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? TutorJSON,
              let entries = object["data"] as? [TutorJSON], entries.count <= 10_000 else { throw TutorError("无法获取模型列表。", table: "Assistant") }
        let identifiers = Set(entries.compactMap { $0["id"] as? String }.filter(validModel))
        guard !identifiers.isEmpty else { throw TutorError("接口没有返回可用模型。", table: "Assistant") }
        return identifiers.sorted()
    }

    static func discover(endpoint input: String, key: String) async throws -> [String] {
        let request = try Self.request(base: endpoint(input), key: key, body: nil)
        let data = try await exchange(request, limit: 2_097_152)
        return try models(data)
    }

    static func exchange(_ request: URLRequest, limit: Int, stream: Bool = false,
                         update: @MainActor (String) -> Void = { _ in }) async throws -> Data {
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.url == request.url else { throw TutorError() }
            switch http.statusCode {
            case 200: break
            case 400, 422:
                // Never replay a successful or partially received generation.
                if request.httpBody != nil {
                    var reason = Data()
                    for try await byte in bytes { if reason.count >= 4096 { break }; reason.append(byte) }
                    let description = String(decoding: reason, as: UTF8.self).lowercased()
                    if description.contains("tool") || description.contains("function_call") {
                        throw TutorCompatibility.tools
                    }
                    if description.contains("stream") { throw TutorCompatibility.streaming }
                }
                throw TutorError("请求失败，请确认接口地址、模型及图片输入能力。", table: "Assistant")
            case 401, 403: throw TutorError("接口拒绝访问，请检查 API 密钥和权限。", table: "Assistant")
            case 429: throw TutorError("提问过于频繁，请稍后再试", table: "Assistant")
            case 300...399: throw TutorError("已阻止接口重定向，请直接填写最终地址。", table: "Assistant")
            default: throw TutorError("请求失败，请确认接口地址、模型及图片输入能力。", table: "Assistant")
            }
            let events = stream && http.mimeType?.lowercased() == "text/event-stream"
            let wireLimit = TutorCompletion.wireLimit(events:events, limit:limit)
            guard http.expectedContentLength <= wireLimit else { throw TutorError("接口返回的内容过大。", table: "Assistant") }
            if events {
                var parser = TutorCompletion()
                var line = Data()
                var size = 0
                do {
                    for try await byte in bytes {
                        size += 1
                        guard size <= wireLimit, byte == 10 || line.count < limit else {
                            throw TutorError("接口返回的内容过大。", table: "Assistant")
                        }
                        if size % 8192 == 0 { try Task.checkCancellation() }
                        if byte != 10 { line.append(byte); continue }
                        if let text = try parser.feed(line) { await update(text) }
                        line.removeAll(keepingCapacity: true)
                        if parser.done { break }
                    }
                    try Task.checkCancellation()
                    if !line.isEmpty { _ = try parser.feed(line) }
                    return try parser.finish()
                } catch {
                    // Include the tail received inside the last display interval.
                    if !Task.isCancelled, !parser.answer.isEmpty, parser.answer.utf16.count <= 64_000 {
                        await update(parser.answer)
                    }
                    throw error
                }
            }
            var result = Data()
            for try await byte in bytes {
                guard result.count < limit else { throw TutorError("接口返回的内容过大。", table: "Assistant") }
                if result.count % 8192 == 0 { try Task.checkCancellation() }
                result.append(byte)
            }
            try Task.checkCancellation()
            return result
        } catch is CancellationError { throw CancellationError() }
        catch let error as TutorCompatibility { throw error }
        catch let error as TutorError { throw error }
        catch { throw TutorError("无法连接模型接口，请检查网络和地址。", table: "Assistant") }
    }
}

extension TutorProvider {
    static func payload(_ profile: TutorProfile, naming: Bool, body: TutorJSON, writingPage: Bool = false) throws -> TutorJSON {
        let language = body["language"] as? String
        if writingPage {
            guard !naming, body["nativeTutor"] as? Int == 2, body["intent"] as? String == "explain",
                  body["canvasActions"] as? Bool == false, body["board"] == nil, body["image"] == nil,
                  (body["pages"] as? [String])?.count == 1 else { throw TutorError() }
        }
        if !naming, body["offlineSourceFallback"] as? Bool == true, let query = body["question"] as? String {
            // Construct from an allowlist, not from the normal composer. No tools, history or private attachments.
            let messages: [TutorJSON] = [
                ["role": "system", "content": String(localized: "本次没有网页来源。请回答无需联网的部分，并明确说明不能核实实时信息；不要猜测或编造引用。", table: "Assistant")],
                ["role": "user", "content": query.tutorLimit(2000)]
            ]
            return ["model": profile.assistant, "stream": true, "messages": messages]
        }
        let answerFromReads = !naming && body["answerFromReads"] as? Bool == true
        let instructions: String
        var keys: [String] = []
        if body["graphRequest"] as? Bool == true { keys = ["customGraph", "language"] }
        else if answerFromReads { keys = ["customRead", "language"] }
        else if body["recordingSummary"] as? Bool == true { keys = ["recording", "metadataLanguage"] }
        else if naming { keys = ["customName", "metadataLanguage"] }
        else if body["nativeTutor"] as? Int != 2 { keys = ["customTutor", "operations", "study", "interactive", "language"] }
        // General chat asks for Markdown, which conflicts with the page
        // decoder. This contract is selected by the session, never by text.
        if writingPage {
            instructions = TutorWritingAnswer.instructions + "\n" + (try TutorPrompts.text("language", language:language))
        } else if keys.isEmpty { instructions = try TutorCompletion.guidance(body) }
        else { instructions = try TutorPrompts.joined(keys, language: language) }
        var messages: [TutorJSON] = [["role": "system", "content": instructions]]
        if !naming, let history = body["history"] as? [[String: String]] {
            for turn in history.suffix(6) {
                if let role = turn["role"], role == "user" || role == "assistant", let text = turn["content"] {
                    messages.append(["role": role, "content": text.tutorLimit(role == "user" ? 2000 : 6000)])
                }
            }
        }
        var text = (body[naming ? "context" : "question"] as? String ?? "").tutorLimit(2400)
        if text.isEmpty { text = try TutorPrompts.text(naming ? "nameBoard" : "explainImage", language: language) }
        var images: [String] = []
        if !naming, let image = body["image"] as? String { images.append(image) }
        let native = body["nativeTutor"] as? Int == 2
        var structured: TutorJSON = ["question":text]
        if body["omitCapture"] as? Bool == true { text += "\n" + (try TutorPrompts.text("noCapture", language: language)) }
        if let pages = body["pages"] as? [String] { images += naming ? Array(pages.prefix(1)) : pages }
        if !naming, let board = body["board"] as? TutorJSON {
            let entries = board["items"] as? [TutorJSON] ?? []
            let reads = board["reads"] as? [TutorJSON] ?? []
            let data = TutorPhotos.attach(reads, to: &images)
            let remaining = board["adaptive"] as? Bool == true ? -1 : 2 - ((body["pages"] as? [String])?.count ?? 0) - reads.count
            var catalog: TutorJSON = ["items": entries, "reads": data]
            if remaining >= 0 { catalog["remaining"] = remaining }
            if let hints = board["searchContext"] as? String { catalog["searchContext"] = hints.tutorLimit(900) }
            catalog["canSearch"] = board["canSearch"] as? Bool == true
            structured["board"] = catalog
            text += "\n" + (try TutorPrompts.text("boardLabel", language: language)) + "\n" + String(decoding: try JSONSerialization.data(withJSONObject: catalog), as: UTF8.self)
        }
        if !naming, let study = body["study"] as? String {
            structured["study"] = study
            text += "\n" + (try TutorPrompts.text("studyLabel", language: language)) + "\n" + study
        }
        if native {
            structured["hasScreenshot"] = body["image"] != nil
            structured["attachmentPages"] = (body["pages"] as? [String])?.count ?? 0
            text = String(decoding: try JSONSerialization.data(withJSONObject: structured, options: .sortedKeys), as: UTF8.self)
        }
        var content: [TutorJSON] = [["type": "text", "text": text]]
        for image in images {
            guard image.hasPrefix("data:image/jpeg;base64,") else { throw TutorError() }
            content.append(["type": "image_url", "image_url": ["url": image]])
        }
        if images.isEmpty { messages.append(["role": "user", "content": text]) }
        else { messages.append(["role": "user", "content": content]) }
        if naming { return ["model": profile.naming, "stream": false, "messages": messages] }
        if writingPage || answerFromReads || body["graphRequest"] as? Bool == true || body["recordingSummary"] as? Bool == true {
            return ["model": profile.assistant, "stream": true, "messages": messages]
        }
        if (!native || body["intent"] as? String == "explain"), body["textOnly"] as? Bool == true, let brief = profile.briefModel,
           (body["history"] as? [[String:String]])?.isEmpty == true, images.isEmpty,
           body["board"] == nil, text.utf16.count <= 1200 {
            return ["model": brief, "stream": true, "messages": messages]
        }
        let tools = try TutorCompletion.tools(for: body)
        var result: TutorJSON = ["model": profile.assistant, "stream": true, "messages": messages]
        if !tools.isEmpty { result["tools"] = tools }
        if native, let intent = body["intent"] as? String, ["graph","plan"].contains(intent),
           tools.count == 1 || body["retryTools"] as? Bool == true {
            result["tool_choice"] = ["type":"function", "function":["name":intent == "graph" ? "plot_graph" : "canvas_plan"]] as TutorJSON
        }
        return result
    }

    static func title(_ answer: String) throws -> String {
        let title = answer.tutorTrim.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”")).tutorTrim
        guard !title.isEmpty, title.utf16.count <= 128, !title.contains("\n"), !title.contains("\r"),
              !title.contains("{"), !title.contains("\u{60}") else {
            throw TutorError("暂时无法判断画板主题，原标题已保留。", table: "Assistant")
        }
        return title.tutorLimit(64)
    }

    static func parse(_ bytes: Data, naming: Bool, catalogEnabled: Bool) throws -> TutorStream {
        func operation(_ kind: String, _ value: TutorJSON) throws -> TutorStream {
            guard !naming, ["previous", "text", "sheet", "diagram", "inspect", "search", "read_pages", "edit", "plot_graph", "canvas_plan"].contains(kind),
                  catalogEnabled || (kind != "inspect" && kind != "search" && kind != "read_pages" && kind != "edit") else { throw TutorError() }
            var proposal = value
            if kind == "diagram" {
                guard let spec = value["diagram"] as? TutorJSON else { throw TutorError() }
                let diagram = try TutorDiagram.template(spec)
                proposal["diagram"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(diagram))
            }
            proposal["kind"] = kind
            proposal["place"] = false
            return try TutorStream.external(text: "", proposal: proposal)
        }
        guard let response = try? JSONSerialization.jsonObject(with: bytes) as? TutorJSON,
              let choices = response["choices"] as? [TutorJSON], let choice = choices.first,
              !["length", "content_filter"].contains(choice["finish_reason"] as? String ?? ""),
              let turn = choice["message"] as? TutorJSON
        else { throw TutorError("请求失败，请确认接口地址、模型及图片输入能力。", table: "Assistant") }
        if let calls = turn["tool_calls"] as? [TutorJSON], !calls.isEmpty {
            guard !naming, calls.count <= TutorCompletion.maxCalls else { throw TutorError() }
            // Only independent source reads may be batched. Never execute the
            // first of several edits or a mixture of read and write operations.
            let operations = try calls.map { call -> TutorStream in
                guard let action = call["function"] as? TutorJSON, let kind = action["name"] as? String,
                      calls.count == 1 || kind == "inspect" || kind == "read_pages",
                      let args = action["arguments"] as? String,
                      let value = try? JSONSerialization.jsonObject(with: Data(args.utf8)) as? TutorJSON
                else { throw TutorError("助教返回的工具请求不完整或不兼容，请重试。", table: "Assistant") }
                return try operation(kind, value)
            }
            var result = operations[0]
            result.additionalReads = operations.dropFirst().compactMap(\.proposal)
            return result
        }
        let content = turn["content"]
        let plain = content as? String
        func absent(_ value: Any?) -> Bool { value == nil || value is NSNull }
        let finish = choice["finish_reason"]
        let tools = turn["tool_calls"]
        // Only a direct reply with explicit "stop" proves this empty case.
        // The SSE normalizer does not retain finish_reason or unsupported fields.
        if !naming, (finish as? String) == "stop", absent(response["error"]),
           absent(content) || plain?.tutorTrim.isEmpty == true,
           absent(tools) || (tools as? [TutorJSON])?.isEmpty == true,
           absent(turn["function_call"]), absent(turn["refusal"]) {
            throw TutorError("回答为空，请重试", table: "Assistant")
        }
        guard let answer = plain else { throw TutorError() }
        let text = answer.tutorTrim
        if naming { return try TutorStream.external(text: title(text)) }
        var candidate = text
        let fence = String(repeating: "\u{60}", count: 3)
        if candidate.hasPrefix(fence + "json\n") && candidate.hasSuffix(fence) {
            candidate = String(candidate.dropFirst(8).dropLast(3)).tutorTrim
        }
        if candidate.hasPrefix("{"), let object = try? JSONSerialization.jsonObject(with: Data(candidate.utf8)) as? TutorJSON,
           let kind = object["kind"] as? String,
           ["inspect", "search", "read_pages", "edit", "text", "sheet", "diagram", "previous", "plot_graph", "canvas_plan"].contains(kind) {
            return try operation(kind, object)
        }
        return try TutorStream.external(text: answer)
    }

    @MainActor
    static func respond(_ profile: TutorProfile, naming: Bool, body: TutorJSON,
                        writingPage: Bool = false, verify: @MainActor () throws -> Void,
                        transport: (@MainActor (URLRequest) async throws -> Data)? = nil,
                        update: @MainActor (String) -> Void) async throws -> TutorStream {
        var message = try payload(profile, naming: naming, body: body, writingPage: writingPage)
        let bytes: Data
        var attempts = 0, sentBytes = 0
        while true {
            try verify()
            let stream = message["stream"] as? Bool == true
            let request = try Self.request(base: profile.base, key: profile.token, body: message)
            attempts += 1
            sentBytes += request.httpBody?.count ?? 0
            do {
                try Task.checkCancellation()
                if let transport {
                    bytes = try await transport(request)
                } else {
                    bytes = try await exchange(request, limit: 1_048_576, stream: stream, update: update)
                }
                break
            } catch TutorCompatibility.tools where message["tools"] != nil {
                if message.removeValue(forKey: "tool_choice") != nil { continue }
                message.removeValue(forKey: "tools")
                if body["nativeTutor"] as? Int == 2, body["intent"] as? String != "explain",
                   var messages = message["messages"] as? [TutorJSON], !messages.isEmpty {
                    let names = TutorStep.Action.allCases.map(\.rawValue).joined(separator: ",")
                    let language = body["language"] as? String
                    let fallback = try TutorPrompts.text("native.fallback", language: language)
                    let example = try TutorPrompts.text("native.sevenFields", language: language)
                    let sample = #"{"action":"circle","target":"row:1","brush":"fountain","color":"auto","width":0,"box":[],"value":""}"#
                    messages[0]["content"] = [messages[0]["content"] as? String ?? "", fallback, names, example + " " + sample]
                        .joined(separator: "\n")
                    message["messages"] = messages
                }
            } catch TutorCompatibility.streaming where stream {
                message["stream"] = false
            } catch is TutorCompatibility {
                throw TutorError("请求失败，请确认接口地址、模型及图片输入能力。", table: "Assistant")
            }
        }
        var result = try parse(bytes, naming: naming, catalogEnabled: body["board"] != nil)
        if body["nativeTutor"] as? Int == 2, let kind = result.proposal?["kind"] as? String {
            let names = try TutorCompletion.tools(for: body).compactMap { ($0["function"] as? TutorJSON)?["name"] as? String }
            guard body["answerFromReads"] as? Bool != true, names.contains(kind) else { throw TutorError() }
        }
        result.requestBytes = sentBytes
        result.requestCount = attempts
        if !result.answer.isEmpty { update(result.answer) }
        return result
    }
}
