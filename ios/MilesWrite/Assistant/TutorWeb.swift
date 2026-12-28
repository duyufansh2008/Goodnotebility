import Foundation

/// The default never attempts to redact arbitrary prose. Its output consists only of public
/// topic names from this table; no student text, names, URLs, coordinates or credentials are copied.
/// Broader queries use a separate, explicit, revocable per-destination grant.
enum TutorPublicTopic {
    static let places: [(String, [String])] = [
        ("Hong Kong", ["hong kong", "香港"]), ("Macao", ["macao","macau","澳门","澳門"]),
        ("Taipei", ["taipei","台北","臺北"]), ("Beijing", ["beijing","北京"]),
        ("Shanghai", ["shanghai","上海"]), ("Singapore", ["singapore","新加坡"]),
        ("London", ["london","伦敦","倫敦"]), ("Tokyo", ["tokyo","东京","東京"]),
        ("New York", ["new york","纽约","紐約"]), ("Sydney", ["sydney","悉尼","雪梨"])
    ]
    private static let topics: [(String, [String])] = [
        ("HKDSE", ["hkdse","dse","文凭试","文憑試"]), ("JUPAS", ["jupas","大学联招","大學聯招"]),
        ("Apple", ["apple","苹果","蘋果"]), ("NASA", ["nasa","美国太空总署","美國太空總署"]),
        ("James Webb Space Telescope", ["james webb","韦布望远镜","韋布望遠鏡"]),
        ("International Space Station", ["international space station","国际空间站","國際太空站"]),
        ("Olympic Games", ["olympic","奥运","奧運"]), ("United Nations", ["united nations","联合国","聯合國"])
    ]
    static func explicitRequest(_ text: String) -> Bool {
        let q = text.lowercased()
        return !forbidsSearch(q) && ["联网查","聯網查","上网查","上網查","搜索网页","搜尋網頁","查网","查網","search the web","look up online"].contains { q.contains($0) }
    }
    static func forbidsSearch(_ q: String) -> Bool {
        ["不要联网","不要聯網","不要搜索","不要搜尋","不要上网","不要上網","离线回答","離線回答","without searching","do not search","don’t search","don't search","without web","offline only"].contains { q.contains($0) }
    }
    static func asksForSources(_ text: String) -> Bool {
        let q = text.lowercased()
        return explicitRequest(q) || ["最新","公告","日期","截止","时间表","時間表","天气","天氣","预报","預報","官方","查网","查網","上网查","上網查",
                "联网","聯網","来源","來源","出处","出處","新闻","新聞","weather","forecast","latest","announcement","deadline",
                "official","sources","look up","search the web","current","news","timetable","release date"].contains { q.contains($0) }
    }
    // Canonical strings also round-trip through retry/revocation checks without accessing the composer.
    static func canonical(_ text: String) -> String? {
        let q = text.lowercased()
        // Match ASCII names as whole words rather than substrings (“pineapple” is not “Apple”);
        // normalize once per question, rather than compiling a regex for each candidate while typing.
        func tokens(_ value: String) -> String {
            let bytes = value.utf8.map { ((97...122).contains($0) || (48...57).contains($0)) ? $0 : 32 }
            return String(decoding: bytes, as: UTF8.self).split(separator: " ").joined(separator: " ")
        }
        let latin = " " + tokens(q) + " "
        func has(_ words: [String]) -> Bool { words.contains { word in
            if word.unicodeScalars.allSatisfy({ $0.isASCII }) { return latin.contains(" " + tokens(word) + " ") }
            return q.contains(word)
        } }
        let found = places.filter { has($0.1) }
        if has(["weather","forecast","天气","天氣","预报","預報","气温","氣溫","会下雨","會下雨"]), found.count == 1 {
            let withDate = has(["current date", "what date", "today’s date", "today's date", "几号", "幾號", "日期"])
            let when: String
            if has(["tomorrow","明天","明日"]) { when = "tomorrow" }
            else if has(["next seven days","next week","未来一周","未來一週","下周","下週"]) { when = "next seven days" }
            else if has(["yesterday","last week","昨天","昨日","上周","上週"]) { return nil }
            else { when = "today" }
            return found[0].0 + (withDate ? " current date and " : " ") + "weather forecast " + when
        }
        let matched = topics.filter { has($0.1) }
        guard matched.count == 1, asksForSources(q) else { return nil }
        let kind: String
        if has(["deadline","deadlines","截止"]) { kind = "official deadlines" }
        else if has(["timetable","schedule","时间表","時間表","日程"]) { kind = "official timetable" }
        else { kind = "latest official announcements" }
        return matched[0].0 + " " + kind
    }
    static func query(_ text: String, forced: Bool, originalAuthorized: Bool) -> String? {
        let q = text.lowercased()
        if forbidsSearch(q) { return nil }
        if originalAuthorized, forced || asksForSources(text) || canonical(text) != nil {
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty ? nil : clean
        }
        return canonical(text)
    }
}

/// Single-use public retrieval, shared by automatic and deliberate searches. No canvas or history argument exists here.
enum TutorWeb {
    struct Source: Codable, Equatable, Sendable {
        let title: String
        let url: URL
        let excerpt: String

        var verifiedLink: Bool {
            !title.isEmpty && title.utf16.count <= 280 && title.rangeOfCharacter(from: .controlCharacters) == nil &&
                url.absoluteString.utf8.count <= 2048 && url.scheme == "https" && url.user == nil && url.password == nil &&
                (url.port == nil || url.port == 443) && TutorWeb.isPublicHost(url.host?.lowercased() ?? "")
        }
        var verified: Bool { verifiedLink && !excerpt.isEmpty && excerpt.utf16.count <= 1040 }
    }
    static func isPublicHost(_ host: String) -> Bool {
        let invalid = ["localhost", "local", "localdomain", "internal", "intranet", "lan", "corp", "home", "test", "invalid", "example", "onion", "arpa", "alt"]
        return host.utf8.count <= 253 &&
            host.range(of: #"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$"#, options: .regularExpression) != nil &&
            !invalid.contains(where: { host == $0 || host.hasSuffix("." + $0) })
    }

    enum Scope: String, Codable, Sendable { case wikipedia, web }
    struct Result: Codable, Equatable, Sendable {
        let scope: Scope
        let sources: [Source]
    }

    /// A search failure is a completed no-evidence turn, not permission to attach the private composer.
    static var noLiveEvidence: String {
        String(localized: "这次没有可核实的网页来源，不能确认实时信息。普通问答仍可使用。", table: "Assistant")
    }

    /// The ordinary route remains available. Never present an ungrounded forecast or deadline as checked.
    static func offlinePrompt(_ text: String) -> String {
        guard TutorPublicTopic.asksForSources(text) || TutorPublicTopic.canonical(text) != nil else { return text }
        return String(localized: "本次没有网页来源。请回答无需联网的部分，并明确说明不能核实实时信息；不要猜测或编造引用。", table: "Assistant") + "\n" + text
    }

    static let endpoint = URL(string: "https://miles.bar/write/api/tutor/web")!
    static func command(_ text: String) -> String? {
        let trimmed = text.tutorTrim
        guard let head = trimmed.split(maxSplits: 1, whereSeparator: { $0.isWhitespace }).first,
              head.lowercased() == "/web" else { return nil }
        return String(trimmed.dropFirst(head.count)).tutorTrim
    }
    /// A natural request to search is as explicit as the composer shortcut. Decide this before
    /// ordinary model routing, even when the subject cannot be safely canonicalized.
    static func forcedQuery(_ text: String, button: Bool) -> String? {
        command(text) ?? ((button || TutorPublicTopic.explicitRequest(text)) ? text.tutorTrim : nil)
    }

    static func request(query: String, language: String, authenticated: Bool) throws -> URLRequest {
        guard !query.isEmpty, query.utf16.count <= 240, query.rangeOfCharacter(from: .controlCharacters) == nil
        else { throw TutorError("请输入不超过 240 个字符的单行公开查询。", table: "Assistant") }
        var req = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.httpShouldHandleCookies = authenticated
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("https://miles.bar", forHTTPHeaderField: "Origin")
        req.httpBody = try JSONEncoder().encode(["query":query, "language":language])
        return req
    }

    typealias DispatchCheck = @MainActor @Sendable () throws -> Void

    @MainActor static func lookup(_ req: URLRequest, session: URLSession, validate: DispatchCheck) async throws -> Result {
        guard req.url == endpoint, req.httpMethod == "POST" else { throw TutorError() }
        try validate()
        try Task.checkCancellation()
        let (stream,response) = try await session.bytes(for: req, delegate: CloudTransport())
        guard let http = response as? HTTPURLResponse, http.url == endpoint else { throw TutorError() }
        if http.statusCode == 429 { throw TutorError("提问过于频繁，请稍后再试", table: "Assistant") }
        guard http.statusCode == 200, http.mimeType == "application/json", response.expectedContentLength <= 32768
        else { throw TutorError("公开资料服务暂不可用，未改用模型猜测。", table: "Assistant") }
        var data = Data()
        for try await byte in stream {
            guard data.count < 32768 else { throw TutorError() }
            if data.count % 1024 == 0 { try Task.checkCancellation() }
            data.append(byte)
        }
        try validate()
        let result = try JSONDecoder().decode(Result.self, from: data)
        guard result.sources.count <= 3, result.sources.allSatisfy(\.verified) else { throw TutorError() }
        if result.scope == .wikipedia, let body = req.httpBody,
           let fields = try? JSONDecoder().decode([String: String].self, from: body),
           let query = fields["query"], TutorPublicTopic.canonical(query)?.contains("weather forecast ") == true {
            throw TutorError("当前搜索只提供百科资料，无法核实实时天气。", table: "Assistant")
        }
        return result
    }

    // Numbering matches the tappable sources. Send no URLs, Markdown links, private context or tools to a model.
    static func evidence(_ result: Result) throws -> String {
        let rows: [[String:String]] = result.sources.enumerated().map { index, row in
            ["id":String(index+1),"title":row.title.tutorLimit(100),"excerpt":row.excerpt.tutorLimit(440)]
        }
        return String(decoding: try JSONEncoder().encode(rows), as: UTF8.self)
    }

    @MainActor static func summarize(query: String, result: Result, choice: TutorModelChoice,
                                     account: CloudAccount, live: LiveNarration? = nil, validate: @escaping DispatchCheck) async throws -> String {
        try validate()
        let data = try evidence(result)
        if choice == .apple {
            return try await OnDeviceTutor.webAnswerScoped(query: query, evidence: data, validate: validate)
        }
        let route = try TutorRoute(account: account)
        try route.check(account)
        // A saved personal relay does its own query-only search; first-party results never go there.
        guard route.personal == nil else { throw CloudFailure.identity }
        let body: TutorJSON = ["question":query, "study":data, "history":[], "pages":[], "webEvidence":true,
                               "language":live?.promptLanguage ?? Tutor.language, "threadId":UUID().uuidString.lowercased(),
                               "protocol":"chatkit","textOnly":true,"canvasActions":false]
        // Public retrieval already succeeded. Don't ask for another provider's data permission
        // just to summarize optional public excerpts; the UI always shows those sources.
        guard TutorPermissions.shared.permits(TutorDisclosure.content(body, naming: false),
                                              scope: route.scope, receiver: route.disclosureReceiver) else {
            return String(localized: "已找到公开资料。未发送给在线模型整理，以下是原文摘录。", table: "Assistant")
        }
        let reply = try await Tutor.stream(account:account,route:route,body:body,webDispatch:validate) { _ in }
        guard reply.proposal == nil else { throw TutorError() }
        let answer = reply.answer
        try validate()
        try route.check(account)
        guard !answer.tutorTrim.isEmpty else { throw TutorError() }
        return answer.tutorLimit(6000)
    }
}
