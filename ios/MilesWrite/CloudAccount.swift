import AuthenticationServices
import CryptoKit
import Security
import SwiftUI

enum CloudFailure: LocalizedError {
    case service(String), invalid, exceeded, identity, conflict, transient, unmappable
    var errorDescription: String? {
        switch self {
        case .service(let message): return NSLocalizedString(message, comment: "")
        case .invalid: return NSLocalizedString("无法验证服务器响应", comment: "")
        case .exceeded: return NSLocalizedString("资料超过本机处理范围，请在网页中分批导出", comment: "")
        case .identity: return NSLocalizedString("账号已变更，请重新打开", comment: "")
        case .conflict: return NSLocalizedString("云端记录已变化，上传已暂停。请核对远端版本，本机编辑已保留。", comment: "")
        case .transient: return NSLocalizedString("Google Drive 暂不可用，请稍后重试。", comment: "")
        case .unmappable: return NSLocalizedString("此画板有无法安全对应的笔迹或文档。请另存本机副本，原云端画板不会被修改。", comment: "")
        }
    }
}

// Reject redirects on requests that can carry authenticated data.
final class CloudTransport: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct CloudLogin {
    let state: String
    let verifier: String
    static let endpoint = URL(string: "https://miles.bar/write/api/auth/google/ios")!

    private static func encode(_ bytes: Data) -> String {
        bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func secret() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, 32, &bytes) == errSecSuccess else {
            throw CloudFailure.invalid
        }
        return encode(Data(bytes))
    }

    init() throws {
        state = try Self.secret()
        verifier = try Self.secret()
    }

    var start: URL {
        let challenge = Self.encode(Data(SHA256.hash(data: Data(verifier.utf8))))
        return Self.endpoint.appending(queryItems: [
            URLQueryItem(name: "state", value: state), URLQueryItem(name: "challenge", value: challenge)
        ])
    }

    func exchange(_ callback: URL) throws -> [String: String] {
        let parts = URLComponents(url: callback, resolvingAgainstBaseURL: false)
        let query = parts?.queryItems ?? []
        guard callback.scheme == "mileswrite", callback.host == "oauth", callback.port == nil,
              callback.user == nil, callback.password == nil, callback.path == "/complete",
              callback.fragment == nil, query.count == 2,
              query.first(where: { $0.name == "state" })?.value == state,
              let code = query.first(where: { $0.name == "code" })?.value,
              code.range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil else {
            throw CloudFailure.service("Google 授权未完成，请重新登录")
        }
        return ["code": code, "state": state, "verifier": verifier]
    }
}

@MainActor
final class CloudAccount: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    private struct Identity: Decodable {
        var subject: String?
        var role: String?
        var drive: Bool?
        var expires: Int64?
    }
    @Published private(set) var subject = ""
    @Published private(set) var workspaceLocked = false
    @Published private(set) var visitingGuest = false
    private var pendingGuest = false
    var inAccountWorkspace: Bool {
        !workspaceLocked && !visitingGuest && !subject.isEmpty && library?.workspace == Library.key(subject)
    }
    @Published private(set) var drive = false
    @Published private(set) var isAdmin = false
    @Published private(set) var working = false
    @Published var message = ""
    private var browser: ASWebAuthenticationSession?
    private var sessionExpiry: Int64 = 0
    private(set) var generation: UInt64 = 0

    func acceptsDrive(subject owner: String, generation requestGeneration: UInt64) -> Bool {
        drive && inAccountWorkspace && subject == owner && generation == requestGeneration
    }
    let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = nil
        config.timeoutIntervalForRequest = 95
        return URLSession(configuration: config, delegate: CloudTransport(), delegateQueue: nil)
    }()

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?.keyWindow ?? ASPresentationAnchor()
    }

    func request(_ path: String, method: String = "GET", body: [String: String]? = nil, payload: Data? = nil) async throws -> Data {
        guard let url = URL(string: "https://miles.bar/write/api/" + path),
              url.host == "miles.bar", url.path.hasPrefix("/write/api/") else { throw CloudFailure.invalid }
        let started = generation
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("https://miles.bar", forHTTPHeaderField: "Origin")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if !subject.isEmpty { request.setValue(subject, forHTTPHeaderField: "X-Write-Subject") }
        if let body { request.httpBody = try JSONEncoder().encode(body) }
        if let payload { request.httpBody = payload }
        if request.httpBody != nil {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard generation == started else { throw CloudFailure.identity }
        guard let http = response as? HTTPURLResponse else { throw CloudFailure.invalid }
        guard http.statusCode == 200 else {
            if http.statusCode == 401 { clear() }
            let detail = (try? JSONDecoder().decode([String: String].self, from: data))?["error"]
            throw CloudFailure.service(detail ?? "服务暂时不可用")
        }
        return data
    }

    private func clear() {
        generation &+= 1
        sessionExpiry = 0
        stopBackup()
        subject = ""
        drive = false
        isAdmin = false
        try? changeWorkspace(guest: false)
    }

    private func accept(_ data: Data) throws {
        let identity = try JSONDecoder().decode(Identity.self, from: data)
        let next = identity.subject ?? ""
        guard next.isEmpty || next.range(of: "^[a-zA-Z0-9_-]{1,128}$", options: .regularExpression) != nil else {
            throw CloudFailure.invalid
        }
        let changedUser = next != subject
        let switched = changedUser || (identity.drive ?? false) != drive || (identity.expires ?? 0) != sessionExpiry
        if switched {
            generation &+= 1
            stopBackup()
        }
        subject = next
        sessionExpiry = identity.expires ?? 0
        drive = !next.isEmpty && next != "admin" && identity.drive == true
        isAdmin = identity.role == "admin"
        if changedUser {
            try changeWorkspace(guest: false)
        } else if switched { restoreBackup() }
    }

    func perform(_ action: () async throws -> Void) async {
        guard !working else { return }
        working = true
        message = ""
        defer { working = false }
        do { try await action() }
        catch is CancellationError { return }
        catch { message = error.localizedDescription }
    }

    func refresh() async throws {
        // First launch and offline use need no network round trip for sign-in.
        if subject.isEmpty {
            let cookies = session.configuration.httpCookieStorage?.cookies(for: CloudLogin.endpoint) ?? []
            guard cookies.contains(where: { $0.name == "write_session" }) else { return }
        }
        let data = try await request("session")
        try accept(data)
    }

    func admin(_ username: String, _ password: String) async throws {
        let data = try await request("admin-session", method: "POST",
                                     body: ["username": username, "password": password])
        try accept(data)
    }

    func google() async throws {
        let login = try CloudLogin()
        defer { browser = nil }
        let response: URL = try await withCheckedThrowingContinuation { continuation in
            let auth = ASWebAuthenticationSession(url: login.start, callbackURLScheme: "mileswrite") { url, _ in
                if let url { continuation.resume(returning: url) }
                else { continuation.resume(throwing: CancellationError()) }
            }
            auth.presentationContextProvider = self
            auth.prefersEphemeralWebBrowserSession = true
            browser = auth
            if !auth.start() { continuation.resume(throwing: CloudFailure.service("无法打开登录窗口")) }
        }
        let data = try await request("auth/google/ios", method: "POST", body: login.exchange(response))
        try accept(data)
    }

    func disconnect() async throws {
        stopBackup()
        _ = try await request("drive-token", method: "DELETE")
        generation &+= 1
        drive = false
    }

    func logout() async throws {
        stopBackup()
        defer {
            let cookies = session.configuration.httpCookieStorage
            for cookie in cookies?.cookies(for: CloudLogin.endpoint) ?? [] where cookie.name == "write_session" {
                cookies?.deleteCookie(cookie)
            }
            clear()
        }
        _ = try await request("session", method: "DELETE")
    }

    private struct Source {
        let id: UUID
        let title: String
        let save: () -> Bool
        let export: () throws -> Data
    }
    private var source: Source?
    private weak var library: Library?
    private var task: Task<Void, Never>?
    private var monitor: Task<Void, Never>?
    @Published private(set) var remoteBoard: String?
    private var dirty = false
    @Published private(set) var backupEnabled = false
    @Published private(set) var backupMessage = ""
    var hasSource: Bool { inAccountWorkspace && source != nil && source?.id == library?.current.id }
    var sourceTitle: String { source?.title ?? "" }

    // A consent only belongs to this Google login and notebook. Signing in
    // again cannot resume upload of edits made under another user's session.
    static func consent(subject: String, expires: Int64, id: UUID) -> Data {
        Data(SHA256.hash(data: Data("\(subject):\(expires):\(id)".utf8)))
    }

    private func consentKey(_ id: UUID) -> String { "Drive.consent." + id.uuidString }
    private func consent(for id: UUID) -> Data { Self.consent(subject: subject, expires: sessionExpiry, id: id) }

    private func checkpointURL(for id: UUID) -> URL {
        let identity = SHA256.hash(data: Data(subject.utf8)).map { String(format: "%02x", $0) }.joined()
        return URL.applicationSupportDirectory.appending(path: "Drive-\(identity)-\(id).plist")
    }

    private var checkpointURL: URL? {
        guard hasSource, let source, drive, sessionExpiry > 0 else { return nil }
        return checkpointURL(for: source.id)
    }

    func configureSync(id: UUID, title: String, library: Library, save: @escaping () -> Bool,
                       export: @escaping () throws -> Data) {
        guard library.current.id == id else { return }
        stopBackup()
        self.library = library
        source = Source(id: id, title: title, save: save, export: export)
        do { try changeWorkspace(guest: visitingGuest) }
        catch { message = error.localizedDescription }
    }

    func retryWorkspace() {
        do { try changeWorkspace(guest: pendingGuest) }
        catch { message = error.localizedDescription }
    }

    func changeWorkspace(guest: Bool) throws {
        guard let library else { return }
        let owner = guest ? "" : subject
        pendingGuest = guest
        if library.workspace != Library.key(owner) {
            // Cancel uploads before saving, even when the target cannot open.
            // A failed switch holds the old controller behind the lock screen.
            generation &+= 1
            stopBackup()
            do {
                guard let old = source, old.id == library.current.id, old.save() else {
                    throw CloudFailure.service("请先保存当前画板，然后重试切换。")
                }
                try library.activate(subject: owner)
                source = nil
            } catch {
                workspaceLocked = true
                throw error
            }
        }
        visitingGuest = guest && !subject.isEmpty
        workspaceLocked = false
        if !backupEnabled { restoreBackup() }
        if inAccountWorkspace, !backupEnabled, !UserDefaults.standard.bool(forKey: guestHintKey),
           (try? library.guestCandidates().isEmpty) == false {
            backupMessage = NSLocalizedString("点按选择要复制到账号的游客画板", comment: "")
        }
    }

    private var guestHintKey: String { "GuestCopy.hint." + Library.key(subject) }

    func dismissGuestHint() {
        guard inAccountWorkspace else { return }
        UserDefaults.standard.set(true, forKey: guestHintKey)
        if !backupEnabled { backupMessage = "" }
    }

    func guestCandidates() throws -> [Notebook] {
        guard inAccountWorkspace, let library else { throw CloudFailure.identity }
        return try library.guestCandidates()
    }

    func copyGuests(_ ids: Set<UUID>, generation expected: UInt64) async throws {
        guard generation == expected, inAccountWorkspace, let library else { throw CloudFailure.identity }
        let workspace = Library.key(subject)
        try await library.copyGuests(ids, into: workspace) {
            self.generation == expected && self.inAccountWorkspace
        }
        // The copies have new UUIDs with no Drive approval or checkpoint.
        dismissGuestHint()
        message = "已复制 \(ids.count) 块画板到本机账号书架。游客原件已保留，未上传。"
    }

    private func stopBackup() {
        task?.cancel()
        monitor?.cancel()
        task = nil
        monitor = nil
        dirty = false
        backupEnabled = false
        remoteBoard = nil
        backupMessage = ""
    }

    private func restoreBackup() {
        guard let source, let url = checkpointURL, FileManager.default.fileExists(atPath: url.path),
              UserDefaults.standard.data(forKey: consentKey(source.id)) == consent(for: source.id) else { return }
        backupEnabled = true
        didSave()
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                guard let self, self.backupEnabled else { return }
                if UIApplication.shared.applicationState == .active, self.task == nil, !self.working, self.remoteBoard == nil {
                    self.schedule(checkOnly: true)
                }
            }
        }
    }

    private func write(_ checkpoint: CloudCheckpoint, url: URL) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(checkpoint).write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
    }

    private func persist(_ checkpoint: CloudCheckpoint, url: URL) throws {
        guard checkpointURL == url, !Task.isCancelled else { throw CancellationError() }
        try write(checkpoint, url: url)
    }

    func enableBackup(_ enabled: Bool) {
        guard let source, let url = checkpointURL, enabled != backupEnabled else { return }
        do {
            if enabled {
                try persist(CloudCheckpoint(), url: url)
                UserDefaults.standard.set(consent(for: source.id), forKey: consentKey(source.id))
                restoreBackup()
            } else {
                UserDefaults.standard.removeObject(forKey: consentKey(source.id))
                stopBackup()
                try FileManager.default.removeItem(at: url)
            }
        } catch { backupMessage = error.localizedDescription }
    }

    // Called only from the explicit "import and sync" confirmation. Construct
    // the baseline from a native round trip so opening it is never an edit.
    func link(_ copy: CloudCopy, cursor: String, owner: String) async throws {
        guard owner == subject, !owner.isEmpty, let library, let source, let active = checkpointURL else {
            throw CloudFailure.identity
        }
        let started = generation
        let scene = try await Self.decode(copy.data)
        let snapshot = try WebBoard.export(scene, visible: .zero)
        var checkpoint = try await Self.makeLink(copy, native: snapshot, cursor: cursor)
        let client = try await driveClient()
        checkpoint.cursor = try await client.checkedCursor(checkpoint)
        try Task.checkCancellation()
        guard generation == started, owner == subject, active == checkpointURL,
              library.current.id == source.id else { throw CloudFailure.identity }
        let item = try library.appendRemote(scene, title: copy.title)
        do {
            try write(checkpoint, url: checkpointURL(for: item.id))
            if remoteBoard == copy.id { enableBackup(false) }
            UserDefaults.standard.set(consent(for: item.id), forKey: consentKey(item.id))
        } catch {
            throw CloudFailure.service("云端画板已另存到本机，但未开启同步。请检查存储空间。")
        }
        message = NSLocalizedString("已另存到“我的画板”。打开新副本即可同步，原画板已保留。", comment: "")
    }

    private nonisolated static func decode(_ data: Data) async throws -> Board {
        // PencilKit quantizes serialized points. Hash the same values that
        // the reopened notebook will produce, not the pre-save doubles.
        let scene = try WebBoard.read(data, viewport: .zero)
        return try BoardStore.decode(BoardStore.encode(scene))
    }

    private nonisolated static func makeLink(_ copy: CloudCopy, native: Data, cursor: String) async throws -> CloudCheckpoint {
        try CloudCheckpoint.linked(copy, native: native, cursor: cursor)
    }

    func didSave() { schedule(checkOnly: false) }

    private func schedule(checkOnly: Bool) {
        guard backupEnabled, remoteBoard == nil, let url = checkpointURL, let source else { return }
        if !checkOnly { dirty = true }
        guard task == nil else { return }
        if !checkOnly { backupMessage = NSLocalizedString("等待同步", comment: "") }
        task = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.task = nil } }
            var delay = 2
            var poll = checkOnly
            var checking: String?
            while (self.dirty || poll) && !Task.isCancelled {
                do {
                    let export = self.dirty
                    self.dirty = false
                    poll = false
                    if export {
                        try await Task.sleep(for: .seconds(delay))
                        try Task.checkCancellation()
                        if self.dirty { continue }
                    }
                    let snapshot = export ? try source.export() : nil
                    let stored = try Data(contentsOf: url)
                    let prepared = try await Self.prepare(stored, source.title, snapshot)
                    var checkpoint = prepared.0
                    let packs = prepared.1
                    try Task.checkCancellation()
                    checking = checkpoint.board
                    let client = try await self.driveClient()
                    checkpoint.cursor = try await client.checkedCursor(checkpoint)
                    // Reserve a monotonic revision and retry keys before every upload.
                    try self.persist(checkpoint, url: url)
                    if !packs.isEmpty {
                        self.backupMessage = NSLocalizedString("正在同步到 Drive", comment: "")
                        try await client.upload(packs)
                        checkpoint.pending.removeAll()
                        try self.persist(checkpoint, url: url)
                    }
                    delay = 2
                    if !checkpoint.pending.isEmpty {
                        self.dirty = true
                        self.backupMessage = NSLocalizedString("上次同步未完成，正在重试", comment: "")
                    } else {
                        self.backupMessage = NSLocalizedString("已同步到 Drive", comment: "")
                    }
                } catch {
                    if Task.isCancelled { return }
                    self.backupMessage = error.localizedDescription
                    if let failure = error as? CloudFailure {
                        switch failure {
                        case .conflict: self.remoteBoard = checking; return
                        case .transient: break
                        default: return
                        }
                    } else if !(error is URLError) { return }
                    self.dirty = true
                    delay = min(120, delay * 2)
                }
            }
        }
    }

    private nonisolated static func prepare(_ data: Data, _ title: String, _ snapshot: Data?) async throws -> (CloudCheckpoint, [Data]) {
        var checkpoint = try PropertyListDecoder().decode(CloudCheckpoint.self, from: data)
        guard (checkpoint.board == "home" || UUID(uuidString: checkpoint.board) != nil),
              UUID(uuidString: checkpoint.writer) != nil,
              (0..<9_007_199_254_740_990).contains(checkpoint.clock),
              checkpoint.clock == 0 || checkpoint.cursor != nil else { throw CloudFailure.invalid }
        guard let snapshot else { return (checkpoint, []) }
        let packs = try CloudArchive.delta(title: title, board: snapshot, checkpoint: &checkpoint)
        return (checkpoint, packs)
    }
}
