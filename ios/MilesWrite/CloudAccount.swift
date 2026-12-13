import AuthenticationServices
import CryptoKit
import Security
import SwiftUI

enum CloudFailure: LocalizedError {
    case service(String), invalid, exceeded, identity, conflict
    var errorDescription: String? {
        switch self {
        case .service(let message): return message
        case .invalid: return "无法验证服务器响应"
        case .exceeded: return "资料超过本机处理范围，请在网页中分批导出"
        case .identity: return "账号已变更，请重新打开"
        case .conflict: return "云端副本已变更，自动备份暂停。请先导入云端副本核对，重新开启备份会另建副本。"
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
    }
    @Published private(set) var subject = ""
    @Published private(set) var drive = false
    @Published private(set) var isAdmin = false
    @Published private(set) var working = false
    @Published var message = ""
    private var browser: ASWebAuthenticationSession?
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
        guard let http = response as? HTTPURLResponse else { throw CloudFailure.invalid }
        guard http.statusCode == 200 else {
            if http.statusCode == 401 { clear() }
            let detail = (try? JSONDecoder().decode([String: String].self, from: data))?["error"]
            throw CloudFailure.service(detail ?? "服务暂时不可用")
        }
        return data
    }

    private func clear() {
        stopBackup()
        subject = ""
        drive = false
        isAdmin = false
    }

    private func accept(_ data: Data) throws {
        let identity = try JSONDecoder().decode(Identity.self, from: data)
        let switched = identity.subject != subject || identity.drive != drive
        if switched { stopBackup() }
        subject = identity.subject ?? ""
        drive = identity.drive ?? false
        isAdmin = identity.role == "admin"
        if switched { restoreBackup() }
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
        let export: () throws -> Data
    }
    private var source: Source?
    private var task: Task<Void, Never>?
    private var dirty = false
    @Published private(set) var backupEnabled = false
    @Published private(set) var backupMessage = ""
    var hasSource: Bool { source != nil }

    private var checkpointURL: URL? {
        guard let source, !subject.isEmpty, drive else { return nil }
        let identity = SHA256.hash(data: Data(subject.utf8)).map { String(format: "%02x", $0) }.joined()
        return URL.applicationSupportDirectory.appending(path: "Drive-\(identity)-\(source.id).plist")
    }

    func configureSync(id: UUID, title: String, export: @escaping () throws -> Data) {
        stopBackup()
        source = Source(id: id, title: title, export: export)
        restoreBackup()
    }

    private func stopBackup() {
        task?.cancel()
        task = nil
        dirty = false
        backupEnabled = false
        backupMessage = ""
    }

    private func restoreBackup() {
        guard let url = checkpointURL, FileManager.default.fileExists(atPath: url.path) else { return }
        backupEnabled = true
        didSave()
    }

    private func persist(_ checkpoint: CloudCheckpoint, url: URL) throws {
        guard checkpointURL == url, !Task.isCancelled else { throw CancellationError() }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(checkpoint).write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
    }

    func enableBackup(_ enabled: Bool) {
        guard let url = checkpointURL, enabled != backupEnabled else { return }
        do {
            if enabled {
                if !FileManager.default.fileExists(atPath: url.path) { try persist(CloudCheckpoint(), url: url) }
                restoreBackup()
            } else {
                try FileManager.default.removeItem(at: url)
                stopBackup()
            }
        } catch { backupMessage = error.localizedDescription }
    }

    func didSave() {
        guard backupEnabled, let url = checkpointURL, let source else { return }
        dirty = true
        guard task == nil else { return }
        backupMessage = "等待备份"
        task = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.task = nil } }
            var delay = 2
            while self.dirty && !Task.isCancelled {
                do {
                    // Wait for a quiet window before asking PencilKit for an
                    // export. A save during this wait postpones the snapshot.
                    self.dirty = false
                    try await Task.sleep(for: .seconds(delay))
                    try Task.checkCancellation()
                    if self.dirty { continue }
                    let snapshot = try source.export()
                    let stored = try Data(contentsOf: url)
                    let (staged, packs) = try await CloudAccount.prepare(stored, source.title, snapshot)
                    try Task.checkCancellation()
                    if !packs.isEmpty {
                        self.backupMessage = "正在核对云端变更"
                        let client = try await self.driveClient()
                        var checkpoint = staged
                        checkpoint.cursor = try await client.checkedCursor(checkpoint)
                        // Reserve a monotonic revision and retry keys before any write.
                        try self.persist(checkpoint, url: url)
                        self.backupMessage = "正在备份到 Drive"
                        try await client.upload(packs)
                        checkpoint.pending.removeAll()
                        try self.persist(checkpoint, url: url)
                    }
                    delay = 2
                    self.backupMessage = packs.isEmpty ? "本机没有新改动" : "已备份到 Drive"
                } catch {
                    if Task.isCancelled { return }
                    self.backupMessage = error.localizedDescription
                    guard error is URLError else { return }
                    self.dirty = true
                    delay = min(120, delay * 2)
                }
            }
        }
    }

    private nonisolated static func prepare(_ data: Data, _ title: String, _ snapshot: Data)
        async throws -> (CloudCheckpoint, [Data]) {
        var checkpoint = try PropertyListDecoder().decode(CloudCheckpoint.self, from: data)
        guard UUID(uuidString: checkpoint.board) != nil, UUID(uuidString: checkpoint.writer) != nil,
              (0..<9_007_199_254_740_990).contains(checkpoint.clock),
              checkpoint.clock == 0 || checkpoint.cursor != nil else { throw CloudFailure.invalid }
        let packs = try CloudArchive.delta(title: title, board: snapshot, checkpoint: &checkpoint)
        return (checkpoint, packs)
    }
}
