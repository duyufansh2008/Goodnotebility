import AuthenticationServices
import CryptoKit
import GoogleSignIn
import Security
import SwiftUI

enum CloudFailure: LocalizedError {
    case service(String), invalid, exceeded, identity, conflict, transient, unmappable
    var errorDescription: String? {
        switch self {
        case .service(let message): return NSLocalizedString(message, comment: "")
        case .invalid: return String(localized: "无法验证服务器响应", table: "Sync")
        case .exceeded: return String(localized: "资料超过本机处理范围，请在网页中分批导出", table: "Sync")
        case .identity: return String(localized: "账号已变更，请重新打开", table: "Sync")
        case .conflict: return String(localized: "云端记录已变化，上传已暂停。请核对远端版本，本机编辑已保留。", table: "Sync")
        case .transient: return String(localized: "Google Drive 暂不可用，请稍后重试。", table: "Sync")
        case .unmappable: return String(localized: "此画板有无法安全对应的笔迹或文档。请另存本机副本，原云端画板不会被修改。", table: "Sync")
        }
    }
}

// Reject redirects on requests that can carry authenticated data.
final class CloudTransport: NSObject, URLSessionTaskDelegate {
    // URLSession's request timeout is an idle timeout. A response that
    // trickles in can keep resetting it. Bound each exchange independently
    // and cancel the actual request before reporting failure to the caller.
    static func send(_ request: URLRequest, session: URLSession, deadline: Duration) async throws -> (Data, URLResponse) {
        try Task.checkCancellation()
        return try await withThrowingTaskGroup(of: (Data, URLResponse).self) { group in
            group.addTask { try await session.data(for: request) }
            group.addTask {
                try await Task.sleep(for: deadline)
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw CancellationError() }
            return result
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct CloudLogin: Sendable {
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
            throw CloudFailure.service(String(localized: "Google 授权未完成，请重新登录", table: "Sync"))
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
        var notability: Bool?
        var expires: Int64?
    }
    @Published private(set) var subject = ""
    @Published private(set) var workspaceLocked = false
    @Published private(set) var visitingGuest = false
    private var pendingGuest = false
    // Never reveal the previous workspace's history behind a failed switch.
    var intendedWorkspaceKey: String { Library.key((workspaceLocked ? pendingGuest : visitingGuest) ? "" : subject) }
    var inAccountWorkspace: Bool {
        !workspaceLocked && !visitingGuest && !subject.isEmpty && library?.workspace == Library.key(subject)
    }
    @Published private(set) var notability = false
    @Published private(set) var drive = false
    @Published private(set) var isAdmin = false
    @Published private(set) var working = false {
        didSet { if oldValue && !working { wakeReloadIfUnblocked() } }
    }
    @Published var message = ""
    @Published private(set) var progress = ""
    @Published private(set) var canCancel = false
    private var operation: Task<Void, Error>?
    private var browser: CloudBrowserAuthorization?
    private var sessionExpiry: Int64 = 0
    private var nativeLogin: NativeGoogle?
    private var nativeApple: NativeApple.Account?
    @Published private(set) var appleAvailable = false
    var usesApple: Bool { nativeApple != nil }
    var offersSignIn: Bool { Self.cloudAccountsEnabled && (!NativeApple.enabledInBuild || appleAvailable) }

    func checkAppleAvailability() async {
        guard Self.cloudAccountsEnabled, NativeApple.enabledInBuild else { return }
        // No Apple lookups/credentials or notebook data needed for capability discovery.
        let capability: NativeApple.Capability? = try? await NativeApple.call(.capability)
        if !Task.isCancelled { appleAvailable = capability?.available == true }
    }

    func apple(anchor: UIWindow) async throws {
        guard appleAvailable, Self.cloudAccountsEnabled, subject.isEmpty,
              nativeApple == nil, nativeLogin == nil, NativeGoogle.saved == nil else { throw CloudFailure.identity }
        let started = generation
        let proof = try await NativeApple.authorize(purpose: "login", expected: nil, anchor: anchor)
        guard generation == started, subject.isEmpty, let user = proof["user"] else { throw CloudFailure.identity }
        let result: NativeApple.Result = try await NativeApple.call(.complete, proof)
        try Task.checkCancellation()
        guard generation == started, subject.isEmpty, NativeApple.validOpaque(result.workspace), NativeApple.validOpaque(result.receipt) else { throw CloudFailure.identity }
        let owner = NativeApple.Account(user: user, workspace: result.workspace, receipt: result.receipt)
        nativeApple = owner
        try accept(Identity(subject: owner.subject, role: "user", drive: false, notability: false, expires: 0))
    }

    func validateAppleCredential() async {
        guard let owner = nativeApple else { return }
        let unavailable = String(localized: "暂时无法验证 Apple 登录，已返回访客。笔记仍在本机；联网后可重新登录。", table: "Sync")
        let invalid = String(localized: "Apple 登录已失效，已返回访客。笔记仍在本机。", table: "Sync")
        let issue: String?
        do {
            let state = try await ASAuthorizationAppleIDProvider().credentialState(forUserID: owner.user)
            switch state {
            case .authorized:
                let status: NativeApple.Status = try await NativeApple.call(.status, owner.body)
                issue = status.valid ? nil : invalid
            case .revoked, .notFound, .transferred:
                issue = invalid
            @unknown default:
                issue = unavailable
            }
        } catch { issue = unavailable }
        guard !Task.isCancelled, nativeApple?.receipt == owner.receipt, let issue else { return }
        // Fail closed in both cases without removing the user's stored notebook files.
        clear()
        message = issue
    }

    func deleteAppleAccount(expected subjectToDelete: String, anchor: UIWindow?) async throws {
        guard let owner = nativeApple, owner.subject == subjectToDelete, inAccountWorkspace,
              let anchor, anchor.windowScene?.activationState == .foregroundActive
        else { throw CloudFailure.identity }
        let started = generation
        let proof = try await NativeApple.authorize(purpose: "delete", expected: owner, anchor: anchor)
        guard subject == owner.subject, generation == started, inAccountWorkspace else { throw CloudFailure.identity }
        let result: NativeApple.Deletion = try await NativeApple.call(.complete, proof)
        guard result.deleted else { throw CloudFailure.invalid }
        let scope = TutorVault.scope(subject: owner.subject, personal: true)
        TutorPermissions.shared.revoke(scope)
        if nativeApple?.workspace == owner.workspace { clear() }
        do { try TutorVault.remove(scope) }
        catch { throw CloudFailure.service(String(localized: "账户已删除，但这台设备未能移除关联的本机模型密钥。", table: "Sync")) }
        message = String(localized: "Apple 登录账户已删除，Apple 授权已提交撤销。", table: "Sync")
    }
    static var cloudAccountsEnabled: Bool {
        #if STORE_LOCAL_FIRST
        false
        #else
        true
        #endif
    }
    var usesNativeGoogle: Bool { nativeLogin != nil }
    // Only a website session can load or edit the shared journal. Native sign-in
    // keeps the public release feed and never starts cookie-based journal polling.
    var journalSubject: String { (usesNativeGoogle || usesApple) ? "" : subject }
    private(set) var generation: UInt64 = 0 {
        didSet {
            driveBatchRoutes = DriveBatchRoutes()
            browser?.cancel()
        }
    }
    // Metadata only, main-actor isolated; cleared on every identity transition.
    var driveBatchRoutes = DriveBatchRoutes()

    func acceptsDrive(subject owner: String, generation requestGeneration: UInt64, notes: Bool = false) -> Bool {
        (notes ? notability : drive) && inAccountWorkspace && subject == owner && generation == requestGeneration
    }
    let session: URLSession
    private let stateDirectory: URL
    private let retryInterval: Duration
    nonisolated let controlTimeout: Duration

    init(configuration: URLSessionConfiguration = .default, stateDirectory: URL = .applicationSupportDirectory,
         retryInterval: Duration = .seconds(1), controlTimeout: Duration = .seconds(20)) {
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 95
        self.stateDirectory = stateDirectory
        self.retryInterval = retryInterval
        self.controlTimeout = controlTimeout
        session = URLSession(configuration: configuration, delegate: CloudTransport(), delegateQueue: nil)
        super.init()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?.keyWindow ?? ASPresentationAnchor()
    }

    func request(_ path: String, method: String = "GET", body: [String: String]? = nil, payload: Data? = nil) async throws -> Data {
        guard !usesApple else { throw CloudFailure.identity }
        guard let url = URL(string: "https://miles.bar/write/api/" + path),
              url.host == "miles.bar", url.path.hasPrefix("/write/api/") else { throw CloudFailure.invalid }
        let started = generation
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("https://miles.bar", forHTTPHeaderField: "Origin")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if nativeLogin != nil {
            request.httpShouldHandleCookies = false
        } else if !subject.isEmpty { request.setValue(subject, forHTTPHeaderField: "X-Write-Subject") }
        if let body { request.httpBody = try JSONEncoder().encode(body) }
        if let payload { request.httpBody = payload }
        if request.httpBody != nil {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data, response: URLResponse
        if ["session", "drive-token", "notability-token", "admin-session", "auth/google/ios", "account/delete"].contains(path) {
            let timeout = path == "session" ? min(controlTimeout, .seconds(8)) : controlTimeout
            request.timeoutInterval = path == "session" ? 8 : 20
            (data, response) = try await CloudTransport.send(request, session: session, deadline: timeout)
        } else {
            // Journal requests may contain large documents.
            (data, response) = try await session.data(for: request)
        }
        try Task.checkCancellation()
        guard generation == started else { throw CloudFailure.identity }
        guard let http = response as? HTTPURLResponse else { throw CloudFailure.invalid }
        guard http.statusCode == 200 else {
            if http.statusCode == 401 && nativeLogin == nil { clear() }
            if path == "drive-token" {
                if http.statusCode == 401 || http.statusCode == 403 {
                    // An invalid refresh grant can coexist with a valid app
                    // session. Preserve its local workspace and checkpoint.
                    if http.statusCode == 403 {
                        generation &+= 1
                        stopBackup()
                        drive = false
                    }
                    message = String(localized: "Google Drive 授权失效，请重新登录。", table: "Sync")
                    throw CloudFailure.service(message)
                }
                if http.statusCode == 408 || http.statusCode == 429 || http.statusCode >= 500 { throw CloudFailure.transient }
            }
            let detail = (try? JSONDecoder().decode([String: String].self, from: data))?["error"]
            throw CloudFailure.service(detail ?? String(localized: "服务暂时不可用", table: "Sync"))
        }
        return data
    }

    private func clear() {
        if !subject.isEmpty { UserDefaults.standard.removeObject(forKey: preferenceKey) }
        generation &+= 1
        sessionExpiry = 0
        stopBackup()
        nativeApple = nil
        subject = ""
        drive = false
        isAdmin = false
        notability = false
        try? changeWorkspace(guest: false)
    }

    private func accept(_ data: Data) throws {
        try accept(JSONDecoder().decode(Identity.self, from: data))
    }

    private func accept(_ identity: Identity) throws {
        let next = identity.subject ?? ""
        let appleOwner = nativeApple.map { $0.subject == next } ?? false
        guard appleOwner || next.isEmpty || next.range(of: "^[a-zA-Z0-9_-]{1,128}$", options: .regularExpression) != nil else {
            throw CloudFailure.invalid
        }
        let changedUser = next != subject
        let switched = changedUser || (identity.drive ?? false) != drive || (identity.expires ?? 0) != sessionExpiry
        if changedUser && !subject.isEmpty { UserDefaults.standard.removeObject(forKey: preferenceKey) }
        if switched {
            generation &+= 1
            stopBackup()
        }
        subject = next
        sessionExpiry = identity.expires ?? 0
        notability = !next.isEmpty && identity.notability == true
        drive = !next.isEmpty && next != "admin" && identity.drive == true
        isAdmin = identity.role == "admin"
        if changedUser {
            try changeWorkspace(guest: false)
        } else if switched { startAutomaticSync() }
    }

    func perform(_ action: @escaping @MainActor () async throws -> Void) async {
        guard !working else { return }
        progress = String(localized: "正在连接…", table: "Sync")
        working = true
        message = ""
        let running = Task { @MainActor in
            try Task.checkCancellation()
            try await action()
        }
        operation = running
        defer {
            operation = nil
            canCancel = false
            working = false
            progress = ""
        }
        do {
            try await withTaskCancellationHandler {
                try await running.value
            } onCancel: { running.cancel() }
        } catch {
            if running.isCancelled || error is CancellationError { return }
            if (error as? URLError)?.code == .timedOut {
                message = String(localized: "连接超时，请检查网络后重试。", table: "Sync")
            } else { message = error.localizedDescription }
        }
    }

    func driveProgress(_ text: String) {
        guard working, operation != nil, !Task.isCancelled else { return }
        progress = text
        canCancel = true
    }

    func cancelOperation() {
        guard canCancel, let operation else { return }
        canCancel = false
        operation.cancel()
        message = String(localized: "操作已取消。本机画板已保留，已上传的部分请在 Drive 中核对。", table: "Sync")
    }

    func refresh() async throws {
        guard Self.cloudAccountsEnabled else { return }
        if usesApple { await validateAppleCredential(); return }
        if let receipt = nativeLogin ?? NativeGoogle.saved {
            let started = generation
            do {
                let user = try await NativeGoogle.restore()
                guard !Task.isCancelled, generation == started,
                      NativeGoogle.saved?.session == receipt.session else { throw CancellationError() }
                try activateNative(user, receipt: receipt)
            } catch is CancellationError { throw CancellationError() }
            catch { throw CloudFailure.service(String(localized: "无法恢复 Google 登录，请检查网络或重新登录。", table: "Sync")) }
            return
        }
        // First launch and offline use need no network round trip for sign-in.
        if subject.isEmpty {
            let cookies = session.configuration.httpCookieStorage?.cookies(for: CloudLogin.endpoint) ?? []
            guard cookies.contains(where: { $0.name == "write_session" }) else { return }
        }
        let data = try await request("session")
        try accept(data)
    }

    func admin(_ username: String, _ password: String) async throws {
        guard !usesApple else { throw CloudFailure.identity }
        guard Self.cloudAccountsEnabled else { return }
        let data = try await request("admin-session", method: "POST",
                                     body: ["username": username, "password": password])
        try accept(data)
    }

    private func activateNative(_ user: GIDGoogleUser, receipt: NativeGoogle) throws {
        let owner = try NativeGoogle.identity(user)
        guard receipt.workspace == Library.key(owner) else { throw CloudFailure.identity }
        let scopes = Set(user.grantedScopes ?? [])
        var actual = receipt
        actual.drive = receipt.drive && scopes.contains(NativeGoogle.appData)
        actual.notes = receipt.notes && scopes.contains(NativeGoogle.readOnly)
        try actual.persist()
        nativeLogin = actual
        try accept(Identity(subject: owner, role: "user", drive: actual.drive, notability: actual.notes, expires: actual.session))
    }

    func google(notes: Bool = false) async throws {
        guard !usesApple else { throw CloudFailure.identity }
        guard Self.cloudAccountsEnabled else { return }
        if !subject.isEmpty && nativeLogin == nil { try await webGoogle(notes: notes); return }
        let owner = subject, started = generation
        guard !notes || inAccountWorkspace, var presenter = UIApplication.shared.connectedScenes.lazy.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive })?.keyWindow?.rootViewController
            else { throw CloudFailure.identity }
        while let next = presenter.presentedViewController { presenter = next }
        do {
            let user = try await NativeGoogle.authorize(owner: owner, notes: notes, presenting: presenter)
            guard started == generation, owner == subject, !Task.isCancelled else { throw CancellationError() }
            let id = try NativeGoogle.identity(user)
            var receipt = nativeLogin ?? NativeGoogle(workspace: Library.key(id), session: Int64.random(in: 1...Int64.max))
            if !owner.isEmpty {
                guard id == owner, inAccountWorkspace else { throw CloudFailure.identity }
                if notes { receipt.notes = true } else { receipt.drive = true }
            }
            try activateNative(user, receipt: receipt)
        } catch is CancellationError { throw CancellationError() }
        catch let error as CloudFailure { throw error }
        catch {
            if (error as NSError).code == -5 { throw CancellationError() }
            throw CloudFailure.service(String(localized: "Google 登录未完成，请重试或使用网站授权登录。", table: "Sync"))
        }
    }

    func googleGrant(notes: Bool) async throws -> CloudDrive.Grant? {
        let started = generation, owner = subject
        guard inAccountWorkspace, notes ? notability : drive else { return nil }
        let grant: CloudDrive.Grant?
        if let nativeLogin {
            grant = try await nativeLogin.grant(owner: owner, forNotes: notes)
        } else {
            let data = try await request(notes ? "notability-token" : "drive-token", method: "POST")
            grant = try? JSONDecoder().decode(CloudDrive.Grant.self, from: data)
        }
        guard acceptsDrive(subject: owner, generation: started, notes: notes),
              grant == nil || grant?.subject == owner else { throw CloudFailure.identity }
        return grant
    }

    private func beginBrowserAuthorization() throws -> CloudBrowserAuthorization {
        try Task.checkCancellation()
        guard browser == nil else { throw CloudFailure.identity }
        let attempt = CloudBrowserAuthorization()
        browser = attempt
        return attempt
    }

    private func browserResponse(to start: URL, attempt: CloudBrowserAuthorization) async throws -> URL {
        try await attempt.response { reply in
            let auth = ASWebAuthenticationSession(url: start, callbackURLScheme: "mileswrite") { url, _ in reply(url) }
            auth.presentationContextProvider = self
            auth.prefersEphemeralWebBrowserSession = true
            guard auth.start() else { throw CloudFailure.service(String(localized: "无法打开登录窗口", table: "Sync")) }
            return { auth.cancel() }
        }
    }

    func webGoogle(notes: Bool = false) async throws {
        guard !usesApple else { throw CloudFailure.identity }
        guard Self.cloudAccountsEnabled else { return }
        let owner = subject, started = generation
        if notes && !inAccountWorkspace { throw CloudFailure.identity }
        let login = try CloudLogin()
        let attempt = try beginBrowserAuthorization()
        defer { browser = nil }
        let start = notes ? login.start.appending(queryItems: [URLQueryItem(name: "mode", value: "notability")]) : login.start
        let response = try await browserResponse(to: start, attempt: attempt)
        try Task.checkCancellation()
        guard owner == subject, started == generation, !notes || inAccountWorkspace else { throw CloudFailure.identity }
        let data = try await request("auth/google/ios", method: "POST", body: login.exchange(response))
        try Task.checkCancellation()
        guard owner == subject, started == generation, !notes || inAccountWorkspace else { throw CloudFailure.identity }
        if NativeGoogle.saved != nil { NativeGoogle.clear(); nativeLogin = nil }
        try accept(data)
    }

    func disconnectNotes() async throws {
        if var receipt = nativeLogin {
            receipt.notes = false
            try receipt.persist()
            nativeLogin = receipt
        } else { _ = try await request("notability-token", method: "DELETE") }
        notability = false
    }

    func disconnect() async throws {
        stopBackup()
        do {
            if var receipt = nativeLogin {
                receipt.drive = false
                try receipt.persist()
                nativeLogin = receipt
            } else { _ = try await request("drive-token", method: "DELETE") }
        }
        catch { startAutomaticSync(); throw error }
        UserDefaults.standard.set(false, forKey: syncKey(.boards))
        UserDefaults.standard.set(false, forKey: syncKey(.settings))
        UserDefaults.standard.removeObject(forKey: preferenceKey)
        generation &+= 1
        drive = false
    }

    // Only after a destructive confirmation, then re-verify the same Google
    // identity using a single-purpose browser flow. The app never asks for a password.
    func deleteGoogleAccount(expected owner: String) async throws {
        guard !usesApple else { throw CloudFailure.identity }
        guard !owner.isEmpty, owner != "admin", owner == subject, inAccountWorkspace, browser == nil else {
            throw CloudFailure.identity
        }
        let started = generation
        let login = try CloudLogin()
        let url = login.start.appending(queryItems: [URLQueryItem(name: "mode", value: "delete")])
        let attempt = try beginBrowserAuthorization()
        stopBackup()
        defer {
            browser = nil
            if generation == started { startAutomaticSync() }
        }
        let response = try await browserResponse(to: url, attempt: attempt)
        try Task.checkCancellation()
        guard owner == subject, started == generation, inAccountWorkspace else { throw CloudFailure.identity }
        var proof = try login.exchange(response)
        proof["subject"] = owner
        let data = try await request("account/delete", method: "POST", body: proof)
        guard owner == subject, started == generation, inAccountWorkspace else { throw CloudFailure.identity }
        guard (try? JSONDecoder().decode([String: Bool].self, from: data)["deleted"]) == true else {
            throw CloudFailure.invalid
        }
        // No local notebook files or Google Drive files are deleted.
        // Drop local authentication and explicit network authorizations for this workspace.
        let scope = TutorVault.scope(subject: owner, personal: true)
        TutorPermissions.shared.revoke(scope)
        UserDefaults.standard.set(false, forKey: syncKey(.boards))
        UserDefaults.standard.set(false, forKey: syncKey(.settings))
        if nativeLogin != nil { NativeGoogle.clear(); nativeLogin = nil }
        let cookies = session.configuration.httpCookieStorage
        for cookie in cookies?.cookies(for: CloudLogin.endpoint) ?? [] where cookie.name == "write_session" {
            cookies?.deleteCookie(cookie)
        }
        clear()
        message = String(localized: "服务端账户数据已删除。本机和 Google Drive 的笔记未删除。", table: "Sync")
    }

    func logout() async throws {
        if let owner = nativeApple {
            clear()  // Leave the local workspace even when offline.
            let _: NativeApple.Status? = try? await NativeApple.call(.logout, owner.body)
            return
        }
        stopBackup()
        defer {
            let cookies = session.configuration.httpCookieStorage
            for cookie in cookies?.cookies(for: CloudLogin.endpoint) ?? [] where cookie.name == "write_session" {
                cookies?.deleteCookie(cookie)
            }
            clear()
        }
        if nativeLogin != nil {
            NativeGoogle.clear()
            nativeLogin = nil
        } else { _ = try await request("session", method: "DELETE") }
    }

    var editingSuspended = false {
        didSet { if oldValue && !editingSuspended { wakeReloadIfUnblocked() } }
    }
    // The shelf presents AccountPanel independently of WritingDesk.panel.
    // Refreshing the controller while it is visible would drop its dialogs.
    var accountPanelVisible = false {
        didSet { if oldValue && !accountPanelVisible { wakeReloadIfUnblocked() } }
    }

    // These blockers have MainActor setters. Native canvas gestures exposed only
    // through Source.mayReload still use the existing bounded retry interval.
    private var reloadBlocked: Bool { editingSuspended || accountPanelVisible || working }
    private var reloadWaiters = [UUID: AsyncStream<Void>.Continuation]()

    private func wakeReloadIfUnblocked() {
        guard !reloadWaiters.isEmpty, !reloadBlocked else { return }
        for wake in reloadWaiters.values { wake.finish() }
    }

    private func waitForReloadSignal() async throws {
        try Task.checkCancellation()
        // No suspension between the predicate and registration. A release before
        // the iterator starts is recorded by finish(), and cancellation wakes it.
        guard reloadBlocked else { return }
        let id = UUID()
        let (stream, wake) = AsyncStream<Void>.makeStream()
        reloadWaiters[id] = wake
        defer { reloadWaiters[id] = nil }
        for await _ in stream {}
        try Task.checkCancellation()
    }

    private struct Source {
        let id: UUID
        let title: String
        let save: () -> Bool
        let mayReload: () -> Bool
        let savedView: (() -> CGRect?)?
        let export: () throws -> Data
    }
    private var source: Source?
    private weak var library: Library?
    private var task: Task<Void, Never>?
    private var monitor: Task<Void, Never>?
    private var shelfTask: Task<Void, Never>?
    private var preferenceTask: Task<Void, Never>?
    private var shelfCursor: String?
    private var inspections = ShelfInspection()
    // A recent shared change feed can replace the two independent idle
    // polls. After failure or foregrounding, fall back to direct checks.
    private var feedGeneration: UInt64 = 0
    private var lastFeed: ContinuousClock.Instant?
    private var cleanActiveID: String?
    private var cleanPreferences = false
    private var feedIsFresh: Bool {
        guard allBoards, let lastFeed else { return false }
        return lastFeed.duration(to: .now) < .seconds(35)
    }
    private let snapshots = DriveSnapshotWorker()
    private var backgroundBoard: UUID?
    @Published private(set) var shelfIssue = ""
    @Published private(set) var preferenceIssue = ""
    @Published private(set) var remoteBoard: String?
    @Published private(set) var conflictingItems = 0
    private var conflict: CloudMerge.Decision?
    private var resolution: CloudMerge.Decision?
    @Published private(set) var syncing = false
    @Published private(set) var syncPaused = false
    private var dirty = false
    @Published private(set) var backupEnabled = false
    @Published private(set) var backupMessage = ""
    var hasSource: Bool { inAccountWorkspace && source != nil && source?.id == library?.current.id }
    var sourceTitle: String { source?.title ?? "" }

    enum SyncKind: String {
        case boards, settings
    }

    private func syncKey(_ kind: SyncKind) -> String {
        "Drive.sync." + kind.rawValue + "." + Library.key(subject)
    }

    func isEnabled(_ kind: SyncKind) -> Bool {
        guard inAccountWorkspace, drive else { return false }
        let setting = UserDefaults.standard.object(forKey: syncKey(kind)) as? Bool
        if let setting { return setting }
        // Keep existing, explicitly approved notebooks syncing after upgrade.
        // Turning this switch off also suspends those associations.
        return kind == .boards && (library?.books.contains {
            !$0.archived && hasLegacyConsent(for: $0.id)
        } ?? false)
    }

    var allBoards: Bool {
        inAccountWorkspace && drive && UserDefaults.standard.bool(forKey: syncKey(.boards))
    }

    func setSync(_ kind: SyncKind, enabled: Bool) {
        guard inAccountWorkspace, drive else { return }
        objectWillChange.send()
        UserDefaults.standard.set(enabled, forKey: syncKey(kind))
        switch kind {
        case .boards:
            stopActiveBackup()
            stopShelf()
        case .settings:
            stopPreferences()
            if !enabled { UserDefaults.standard.removeObject(forKey: preferenceKey) }
        }
        startAutomaticSync()
    }

    private func hasLegacyConsent(for id: UUID) -> Bool {
        sessionExpiry > 0 && UserDefaults.standard.data(forKey: consentKey(id)) == consent(for: id)
    }

    private func exclusionKey(_ id: UUID) -> String {
        "Drive.deleted." + Library.key(subject) + "." + id.uuidString
    }

    // A consent only belongs to this Google login and notebook. Signing in
    // again cannot resume upload of edits made under another user's session.
    static func consent(subject: String, expires: Int64, id: UUID) -> Data {
        Data(SHA256.hash(data: Data("\(subject):\(expires):\(id)".utf8)))
    }

    // A prior one-way backup opt-in is not approval to install remote edits.
    private func consentKey(_ id: UUID) -> String { "Drive.bidirectional." + id.uuidString }
    var canResume: Bool {
        guard !backupEnabled, let url = checkpointURL,
              let data = try? Data(contentsOf: url), let checkpoint = try? Self.validated(data) else { return false }
        return checkpoint.versions != nil && checkpoint.cursor != nil
    }

    func resumeSync() {
        guard canResume, let source else { return }
        UserDefaults.standard.removeObject(forKey: exclusionKey(source.id))
        UserDefaults.standard.set(consent(for: source.id), forKey: consentKey(source.id))
        restoreBackup()
    }
    private func consent(for id: UUID) -> Data { Self.consent(subject: subject, expires: sessionExpiry, id: id) }

    private func checkpointURL(for id: UUID) -> URL {
        let identity = Library.key(subject)
        return stateDirectory.appending(path: "Drive-\(identity)-\(id).plist")
    }

    private var checkpointURL: URL? {
        guard hasSource, let source, drive, sessionExpiry > 0 else { return nil }
        return checkpointURL(for: source.id)
    }

    func configureSync(id: UUID, title: String, library: Library, save: @escaping () -> Bool,
                       mayReload: @escaping () -> Bool = { false },
                       savedView: (() -> CGRect?)? = nil,
                       export: @escaping () throws -> Data) {
        guard library.current.id == id else { return }
        stopActiveBackup()
        self.library = library
        source = Source(id: id, title: title, save: save, mayReload: mayReload, savedView: savedView, export: export)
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
                    throw CloudFailure.service(String(localized: "请先保存当前画板，然后重试切换。", table: "Sync"))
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
        startAutomaticSync()
        if inAccountWorkspace, !backupEnabled, !UserDefaults.standard.bool(forKey: guestHintKey),
           (try? library.guestCandidates().isEmpty) == false {
            backupMessage = String(localized: "点按选择要复制到账号的游客画板", table: "Sync")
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
        dismissGuestHint()
        message = String(localized: "已复制 \(ids.count) 块画板到账号书架。游客原件已保留。")
    }

    private func stopBackup() {
        stopActiveBackup()
        stopShelf()
        stopPreferences()
    }

    private func stopActiveBackup() {
        task?.cancel()
        monitor?.cancel()
        task = nil
        monitor = nil
        cleanActiveID = nil
        syncPaused = false
        dirty = false
        backupEnabled = false
        remoteBoard = nil
        conflict = nil
        conflictingItems = 0
        resolution = nil
        syncing = false
        backupMessage = ""
    }

    private func startAutomaticSync() {
        if !backupEnabled { restoreBackup() }
        startShelf()
        startPreferences()
    }

    private func restoreBackup() {
        guard let source, let url = checkpointURL, source.id != backgroundBoard,
              !UserDefaults.standard.bool(forKey: exclusionKey(source.id)) else { return }
        let defaults = UserDefaults.standard
        let legacy = defaults.object(forKey: syncKey(.boards)) == nil && hasLegacyConsent(for: source.id)
        let exists = FileManager.default.fileExists(atPath: url.path)
        guard (legacy && exists) || allBoards else { return }
        if !exists {
            if let book = library?.current, book.waitingForName == true,
               let saved = try? book.store.load(), saved.drawing.strokes.isEmpty, saved.blocks.isEmpty { return }
            do { try write(CloudCheckpoint(), url: url) }
            catch { backupMessage = error.localizedDescription; return }
        }
        backupEnabled = true
        schedule(checkOnly: false)
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                guard let self, self.backupEnabled else { return }
                if UIApplication.shared.applicationState == .active, self.task == nil, !self.working, self.remoteBoard == nil {
                    if self.feedIsFresh && self.cleanActiveID != nil && !self.dirty { continue }
                    do { try await LocalWorkScheduler.shared.checkpoint(.shelf) } catch { return }
                    if UIApplication.shared.applicationState == .active { self.pollActiveBackup() }
                }
            }
        }
    }

    private func stopShelf() {
        shelfTask?.cancel()
        shelfTask = nil
        shelfCursor = nil
        lastFeed = nil
        inspections = ShelfInspection()
        backgroundBoard = nil
        shelfIssue = ""
    }

    private func startShelf() {
        guard allBoards, shelfTask == nil else { return }
        shelfTask = Task { [weak self] in
            while let self, !Task.isCancelled, self.allBoards {
                if UIApplication.shared.applicationState == .active, !self.working {
                    do {
                        try await LocalWorkScheduler.shared.checkpoint(.shelf)
                        if UIApplication.shared.applicationState == .active { try await self.syncShelf() }
                    } catch {
                        if Task.isCancelled { return }
                        self.shelfIssue = error.localizedDescription
                    }
                }
                do { try await Task.sleep(for: .seconds(20)) } catch { return }
            }
        }
    }

    private func syncShelf() async throws {
        let interval = BoardSignposts.begin("Drive changes")
        defer { BoardSignposts.end("Drive changes", interval) }
        guard let library else { return }
        let client = try await driveClient(interactive: false)
        let previousCursor = shelfCursor
        var feed: (changes: CloudArchive, cursor: String)?
        var issue: String
        do {
            let (changes, cursor) = try await client.changes(after: previousCursor)
            try Task.checkCancellation()
            feedGeneration &+= 1
            let affected = changes.affectedIDs
            if previousCursor == nil || cleanActiveID.map(affected.contains) == true { cleanActiveID = nil }
            if previousCursor == nil || changes.preferencesChanged { cleanPreferences = false }
            lastFeed = .now
            inspections.advance(changed: affected, current: library.current.id)
            feed = (changes, cursor)
            issue = try await discoverRemoteBoards(in: library, client: client, incremental: changes, cursor: cursor)
        } catch {
            try Task.checkCancellation()
            // Discovery scans the shared archive. Its size limit or an
            // invalid remote board must not stall unrelated local sync.
            issue = error.localizedDescription
            // No successful feed means no proof that other boards are clean.
            if feed == nil { lastFeed = nil; inspections = ShelfInspection() }
        }
        try Task.checkCancellation()
        if !backupEnabled { restoreBackup() }
        for book in library.books where !book.archived {
            try Task.checkCancellation()
            let current = library.current.id
            guard book.id != current, !UserDefaults.standard.bool(forKey: exclusionKey(book.id)),
                  FileManager.default.fileExists(atPath: book.store.url.path) else { continue }
            do {
                let url = checkpointURL(for: book.id)
                let version = try BoardFileVersion(book)
                if inspections.canSkip(book, local: version, checkpoint: try BoardFileVersion.File.optional(url)) { continue }
                try await LocalWorkScheduler.shared.checkpoint(.shelf)
                guard library.current.id != book.id, library.books.contains(book) else { continue }
                backgroundBoard = book.id
                defer {
                    if !Task.isCancelled {
                        backgroundBoard = nil
                        if !backupEnabled && library.current.id == book.id { restoreBackup() }
                    }
                }
                try await syncInactive(book, library: library, client: client, local: version,
                                       previousCursor: previousCursor, feed: feed)
            } catch {
                try Task.checkCancellation()
                issue = book.name + " · " + error.localizedDescription
            }
        }
        try Task.checkCancellation()
        if shelfIssue != issue { shelfIssue = issue }
    }

    private func discoverRemoteBoards(in library: Library, client: CloudDrive, incremental: CloudArchive,
                                      cursor: String) async throws -> String {
        try Task.checkCancellation()
        var issue = ""
        if shelfCursor == nil || (!incremental.boardIDs.isEmpty && !incremental.boardIDs.isSubset(of: linkedBoards(in: library))) {
            // Read the cursor before listing so writes during discovery are
            // checked by both the next shelf scan and the new board workers.
            let index = try await client.recoveryIndex()
            // The active worker may have assigned a cloud ID during the list.
            for id in Set(index.keys).subtracting(linkedBoards(in: library)).sorted() {
                do {
                    try Task.checkCancellation()
                    guard let files = index[id], let copy = try await client.recoveryCopy(id: id, files: files) else { continue }
                    let scene = try await Self.decode(copy.data)
                    let native = try WebBoard.export(scene, visible: .zero)
                    let checkpoint = try await Self.makeLink(copy, native: native, cursor: cursor)
                    try Task.checkCancellation()
                    _ = try importRemote(scene, title: copy.title, checkpoint: checkpoint, into: library)
                } catch {
                    try Task.checkCancellation()
                    issue = error.localizedDescription
                }
            }
        }
        try Task.checkCancellation()
        if issue.isEmpty { shelfCursor = cursor }
        return issue
    }

    func handoffKey(_ id: UUID) -> String? {
        guard inAccountWorkspace, drive,
              let data = try? Data(contentsOf: checkpointURL(for: id)),
              let record = try? Self.validated(data), record.cursor != nil else { return nil }
        return Library.key(subject + "|" + record.board)
    }

    private func linkedBoards(in library: Library) -> Set<String> {
        Set(library.books.compactMap { book in
            guard let data = try? Data(contentsOf: checkpointURL(for: book.id)) else { return nil }
            return (try? Self.validated(data))?.board
        })
    }

    private func syncInactive(_ book: Notebook, library: Library, client: CloudDrive, local: BoardFileVersion,
                              previousCursor: String?, feed: (changes: CloudArchive, cursor: String)?) async throws {
        let url = checkpointURL(for: book.id)
        let exists = FileManager.default.fileExists(atPath: url.path)
        var checkpoint = exists ? try Self.validated(Data(contentsOf: url)) : CloudCheckpoint()
        func available() -> Bool {
            !Task.isCancelled && library.current.id != book.id && library.books.contains(book)
        }
        let oldCursor = checkpoint.cursor
        let changes: CloudPull
        if let feed, let previousCursor, oldCursor == previousCursor {
            changes = try feed.changes.incoming(checkpoint, cursor: feed.cursor)
        } else {
            // A new link, retry or different starting cursor needs its own history.
            changes = try await client.changesSince(checkpoint)
        }
        guard available(), try BoardFileVersion(book) == local else { return }
        if changes.deleted {
            try library.snapshotHistory(reason: "removed", book: book)
            UserDefaults.standard.set(true, forKey: exclusionKey(book.id))
            return
        }
        checkpoint.pending.subtract(changes.acknowledged)
        if !changes.received.isEmpty {
            let original = try book.store.load()
            let snapshot = try WebBoard.export(original, visible: .zero)
            let merge = try CloudMerge(pull: changes, base: checkpoint, title: book.name, snapshot: snapshot)
            let (board, title, next) = try merge.apply(to: original, choice: nil)
            try library.installSync(board, title: title, expected: book, reason: "merge", active: false,
                                    replacing: .init(base: local.base, suffix: local.suffix))
            try write(next, url: url)
            return
        }
        checkpoint.cursor = changes.cursor
        let needsExport = checkpoint.exportedVersion != local || !checkpoint.pending.isEmpty
        var packs: [Data] = []
        if needsExport {
            let sameRecords = oldCursor != nil && checkpoint.clock > 0 &&
                checkpoint.hashes[""] != nil && checkpoint.pending.isEmpty
                ? try await snapshots.hasSameDriveRecords(book, previouslyExported: checkpoint.exportedVersion, current: local)
                : false
            guard available() else { return }
            if !sameRecords {
                guard let snapshot = try await snapshots.export(book, version: local) else { return }
                guard available() else { return }
                if !exists, book.waitingForName == true {
                    let original = try book.store.load()
                    if original.drawing.strokes.isEmpty && original.blocks.isEmpty { return }
                }
                (checkpoint, packs) = try await Self.prepare(checkpoint, book.name, snapshot)
            }
            // This is a local inspection marker, not a new clock or receipt.
            // The existing empty pending set and a fresh pull are required.
            checkpoint.exportedVersion = local
        }
        guard available(), try BoardFileVersion(book) == local else { return }
        if needsExport || oldCursor != checkpoint.cursor || !changes.acknowledged.isEmpty {
            try write(checkpoint, url: url)
        }
        try await upload(packs, checkpoint: checkpoint, client: client) { saved in
            guard available() else { throw CancellationError() }
            try self.write(saved, url: url)
        }
        guard available(), feed != nil, try BoardFileVersion(book) == local else { return }
        inspections.remember(book, board: checkpoint.board, local: local, checkpoint: try BoardFileVersion.File(url))
    }

    private var preferenceKey: String { "Drive.settings.snapshot." + Library.key(subject) }

    private func stopPreferences() {
        preferenceTask?.cancel()
        preferenceTask = nil
        cleanPreferences = false
        preferenceIssue = ""
    }

    private func startPreferences() {
        guard isEnabled(.settings), preferenceTask == nil else { return }
        preferenceTask = Task { [weak self] in
            while let self, !Task.isCancelled, self.isEnabled(.settings) {
                if UIApplication.shared.applicationState == .active, !self.working {
                    do {
                        try await LocalWorkScheduler.shared.checkpoint(.shelf)
                        if UIApplication.shared.applicationState == .active { try await self.syncPreferences() }
                        try Task.checkCancellation()
                        if !self.preferenceIssue.isEmpty { self.preferenceIssue = "" }
                    } catch {
                        if Task.isCancelled { return }
                        self.preferenceIssue = error.localizedDescription
                    }
                }
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
            }
        }
    }

    private func syncPreferences() async throws {
        let key = preferenceKey
        let local = DrivePreferences()
        let previous = UserDefaults.standard.data(forKey: key).flatMap {
            try? JSONDecoder().decode(DrivePreferences.self, from: $0)
        }
        if feedIsFresh && cleanPreferences && local == previous { return }
        cleanPreferences = false
        let stamp = feedGeneration
        let client = try await driveClient(interactive: false)
        let remote = try await client.preferences()
        try Task.checkCancellation()
        guard DrivePreferences() == local else { return }
        let confirmed: DrivePreferences
        if var remote, previous == nil || local == previous {
            let needsMigration = remote.writing == nil
            if needsMigration { remote.writing = local.writing }
            if local != remote { try remote.install() }
            if needsMigration { try await client.uploadPreferences(remote) }
            confirmed = remote
        } else {
            if remote != local { try await client.uploadPreferences(local) }
            confirmed = local
        }
        try Task.checkCancellation()
        // A settings change made during upload remains different from the
        // confirmed snapshot and will be published on the next pass.
        cleanPreferences = stamp == feedGeneration
        if confirmed != previous {
            UserDefaults.standard.set(try JSONEncoder().encode(confirmed), forKey: key)
        }
    }

    @discardableResult
    private func upload(_ packs: [Data], checkpoint original: CloudCheckpoint, client: CloudDrive,
                        showProgress: Bool = false, persist: (CloudCheckpoint) throws -> Void) async throws -> CloudCheckpoint {
        var checkpoint = original
        for (index, pack) in packs.enumerated() {
            try Task.checkCancellation()
            let label = String(localized: "正在同步到 Drive · \(index + 1) / \(packs.count)")
            if showProgress { backupMessage = label }
            let keys = try await Self.receipts(in: pack, board: checkpoint.board)
            try await client.upload([pack]) { percent in
                if showProgress && !Task.isCancelled { self.backupMessage = label + " · \(percent)%" }
            }
            try Task.checkCancellation()
            checkpoint.pending.subtract(keys)
            // Large attachments should never have to be sent again. Batch
            // small receipts to avoid rewriting the index after each stroke.
            if checkpoint.pending.isEmpty || pack.count >= 96 * 1024 || (index + 1) % 16 == 0 {
                try persist(checkpoint)
            }
        }
        return checkpoint
    }

    private func write(_ checkpoint: CloudCheckpoint, url: URL) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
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
                UserDefaults.standard.removeObject(forKey: exclusionKey(source.id))
                UserDefaults.standard.set(consent(for: source.id), forKey: consentKey(source.id))
                restoreBackup()
            } else {
                UserDefaults.standard.removeObject(forKey: consentKey(source.id))
                stopActiveBackup()
                if allBoards {
                    UserDefaults.standard.set(true, forKey: exclusionKey(source.id))
                } else {
                    try FileManager.default.removeItem(at: url)
                }
            }
        } catch { backupMessage = error.localizedDescription }
    }

    func recoverRemoteBoard(_ id: String) async throws {
        guard remoteBoard == id, conflictingItems == 0, backupEnabled,
              let library, let source, let active = checkpointURL else {
            throw CloudFailure.identity
        }
        let started = generation
        let client = try await driveClient()
        let (_, cursor) = try await client.changes(after: nil)
        let copy = try await client.archive(only: id).copy(id: id)
        // Use a native round trip so simply opening the copy is never an edit.
        let scene = try await Self.decode(copy.data)
        let snapshot = try WebBoard.export(scene, visible: .zero)
        var checkpoint = try await Self.makeLink(copy, native: snapshot, cursor: cursor)
        checkpoint.cursor = try await client.checkedCursor(checkpoint)
        try Task.checkCancellation()
        guard generation == started, active == checkpointURL, remoteBoard == id,
              backupEnabled, library.current.id == source.id else { throw CloudFailure.identity }
        let item = try importRemote(scene, title: copy.title, checkpoint: checkpoint, into: library)
        // Keep the old local board and its history, with only the new copy
        // allowed to sync to this cloud ID.
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: exclusionKey(source.id))
        defaults.removeObject(forKey: consentKey(source.id))
        defaults.set(consent(for: item.id), forKey: consentKey(item.id))
        stopActiveBackup()
        message = String(localized: "已另存到“我的画板”。打开新副本即可同步，原画板已保留。", table: "Sync")
    }

    /// Only a deliberate future per-notebook opt-in can send a restored
    /// legacy file, even if the existing shelf-wide toggle is on.
    func restoreLegacyBackup(_ scene: Board, title: String, to library: Library) throws {
        guard self.library === library, !workspaceLocked else { throw CloudFailure.identity }
        let id = UUID()
        let key = "Drive.deleted." + library.workspace + "." + id.uuidString
        UserDefaults.standard.set(true, forKey: key)
        do { try library.create(scene, title: title, id: id) }
        catch {
            UserDefaults.standard.removeObject(forKey: key)
            throw error
        }
    }

    private func importRemote(_ scene: Board, title: String, checkpoint: CloudCheckpoint, into library: Library) throws -> Notebook {
        let id = UUID()
        let url = checkpointURL(for: id)
        // Publish the association before the library index. A failed import
        // leaves no unlinked copy that a subsequent scan could duplicate.
        try write(checkpoint, url: url)
        do { return try library.appendRemote(scene, title: title, id: id) }
        catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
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

    func removeCloudBoard() async throws {
        guard let url = checkpointURL, let library, let source, source.id == library.current.id,
              backupEnabled, remoteBoard == nil, task == nil, source.save() else {
            throw CloudFailure.service(String(localized: "请先保存并完成同步，再删除云端画板。", table: "Sync"))
        }
        let checkpoint = try Self.validated(Data(contentsOf: url))
        let deletion = try checkpoint.tombstone()
        var preview = checkpoint
        let changes = try CloudArchive.delta(title: source.title, board: source.export(), checkpoint: &preview)
        guard changes.isEmpty else { throw CloudFailure.service(String(localized: "本机有新编辑，请先同步再删除。", table: "Sync")) }
        let client = try await driveClient(interactive: false)
        _ = try await client.checkedCursor(checkpoint)
        try Task.checkCancellation()
        guard checkpointURL == url, backupEnabled, task == nil, library.current.id == source.id else {
            throw CloudFailure.conflict
        }
        try library.snapshotHistory(reason: "removed")
        // Disable before sending. A missing HTTP acknowledgement must never
        // resurrect the board or queue another remote delete automatically.
        enableBackup(false)
        guard !backupEnabled else { throw CloudFailure.conflict }
        do {
            try await client.upload([deletion])
            message = String(localized: "云端画板已移除。本机原件和历史版本已保留。", table: "Sync")
        } catch {
            throw CloudFailure.service(String(localized: "无法确认云端删除结果。同步已关闭，本机原件已保留，请重新读取云端列表核对。", table: "Sync"))
        }
    }

    func history() throws -> [Library.History] {
        guard !workspaceLocked, let library else { throw CloudFailure.identity }
        return try library.revisions()
    }

    func preview(_ entry: Library.History) async throws -> Library.Preview {
        guard !workspaceLocked, let library else { throw CloudFailure.identity }
        let owner = generation
        let result = try await library.preview(entry)
        guard !workspaceLocked, owner == generation, self.library === library else { throw CloudFailure.identity }
        return result
    }

    func captureHistory() throws {
        guard !workspaceLocked, let library, let source,
              library.current.id == source.id, source.save() else { throw CloudFailure.invalid }
        try library.snapshotHistory(reason: "manual")
    }

    func restore(_ entry: Library.History) throws {
        guard !workspaceLocked, let library else { throw CloudFailure.identity }
        try library.restore(entry)
        message = String(localized: "已另存为本机恢复副本。当前画板保持不变。")
    }

    func resolve(preferRemote: Bool) {
        guard let conflict, backupEnabled, hasSource else { return }
        resolution = CloudMerge.Decision(receipt: conflict.receipt, local: conflict.local, preferRemote: preferRemote)
        remoteBoard = nil
        conflictingItems = 0
        self.conflict = nil
        didSave()
    }

    func didSave() {
        if !backupEnabled && allBoards { restoreBackup() }
        else { schedule(checkOnly: false) }
    }

    // Pause the worker, not the Drive association. Pending receipts stay
    // on disk so the next check can reconcile an ambiguous upload result.
    func cancelSync() {
        guard backupEnabled, remoteBoard == nil else { return }
        task?.cancel()
        task = nil
        syncing = false
        syncPaused = true
        backupMessage = String(localized: "同步已暂停，点按重试可继续。", table: "Sync")
    }

    func retrySync() {
        guard backupEnabled, !syncing, remoteBoard == nil else { return }
        // An explicit retry wakes an offline backoff immediately.
        task?.cancel()
        task = nil
        syncPaused = false
        schedule(checkOnly: false, immediate: true)
    }

    func pollActiveBackup() { schedule(checkOnly: true) }

    private func schedule(checkOnly: Bool, immediate: Bool = false) {
        guard backupEnabled, !syncPaused, remoteBoard == nil, let url = checkpointURL, let source else { return }
        if !checkOnly { dirty = true }
        guard task == nil else { return }
        if !checkOnly { backupMessage = String(localized: "等待同步", table: "Sync") }
        task = Task { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled {
                    self.task = nil
                    self.syncing = false
                }
            }
            var delay = immediate ? 0 : 2
            var poll = checkOnly
            var checking: String?
            var firstEdit = ContinuousClock.now
            while (self.dirty || poll) && !Task.isCancelled {
                do {
                    let export = self.dirty
                    self.dirty = false
                    poll = false
                    if export {
                        try await Task.sleep(for: self.retryInterval * delay)
                        try Task.checkCancellation()
                        if self.dirty, firstEdit.duration(to: .now) < .seconds(6) { continue }
                        firstEdit = .now
                    }
                    guard self.checkpointURL == url, self.backupEnabled else { return }
                    self.cleanActiveID = nil
                    if export && !immediate && source.savedView != nil {
                        try await LocalWorkScheduler.shared.checkpoint(.shelf)
                        try Task.checkCancellation()
                    }
                    self.syncing = true
                    let stored = try Data(contentsOf: url)
                    var checkpoint = try Self.validated(stored)
                    let previousCursor = checkpoint.cursor
                    let previousVersion = checkpoint.exportedVersion
                    checking = checkpoint.board
                    self.backupMessage = String(localized: "正在验证 Drive 授权…", table: "Sync")
                    let client = try await self.driveClient(interactive: false)
                    try Task.checkCancellation()
                    self.backupMessage = String(localized: "正在检查 Drive 更改…", table: "Sync")
                    let stamp = self.feedGeneration
                    let changes = try await client.changesSince(checkpoint)
                    try Task.checkCancellation()
                    guard self.checkpointURL == url else { return }
                    checkpoint.pending.subtract(changes.acknowledged)
                    if changes.deleted {
                        // The v1 tombstone wins permanently, including over
                        // unuploaded changes. Never delete the local original.
                        if let library = self.library, source.save() {
                            try? library.snapshotHistory(reason: "removed")
                        }
                        self.enableBackup(false)
                        self.backupMessage = self.allBoards
                            ? String(localized: "云端已删除，本机原件已保留。", table: "Sync")
                            : String(localized: "云端已删除，已停止同步。本机原件已保留，重新开启会创建新画板。", table: "Sync")
                        return
                    }
                    if !changes.received.isEmpty {
                        if self.reloadBlocked || !source.mayReload() {
                            // Never retain a stale snapshot across a drag, pencil
                            // gesture, open editor, account switch or modal.
                            self.syncing = false
                            self.backupMessage = String(localized: "有远端更改，结束编辑后合并")
                            while self.reloadBlocked || !source.mayReload() {
                                if self.reloadBlocked { try await self.waitForReloadSignal() }
                                else { try await Task.sleep(for: self.retryInterval) }
                                try Task.checkCancellation()
                                if self.checkpointURL != url { return }
                            }
                            self.dirty = true
                            delay = 1
                            continue
                        }
                        try self.merge(changes, checkpoint: checkpoint, url: url, source: source)
                        return
                    }
                    checkpoint.cursor = changes.cursor
                    var packs: [Data] = []
                    guard let book = self.library?.current, book.id == source.id else { return }
                    if let savedView = source.savedView {
                        // A poll is not proof of an unchanged file. In particular,
                        // an unsupported previous export leaves no pending packs.
                        guard let visible = savedView() else {
                            // The next successful save or poll wakes the exporter.
                            if self.dirty { delay = 2; continue }
                            self.dirty = true
                            self.backupMessage = String(localized: "等待同步", table: "Sync")
                            return
                        }
                        let version = try BoardFileVersion(book)
                        if checkpoint.exportedVersion != version || !checkpoint.pending.isEmpty {
                            let sameRecords = previousCursor != nil && checkpoint.clock > 0 &&
                                checkpoint.hashes[""] != nil && checkpoint.pending.isEmpty
                                ? try await self.snapshots.hasSameDriveRecords(book,
                                    previouslyExported: checkpoint.exportedVersion, current: version)
                                : false
                            if !sameRecords {
                                guard let snapshot = try await self.snapshots.export(book, visible: visible, version: version) else {
                                    self.dirty = true
                                    self.syncing = false
                                    delay = 2
                                    continue
                                }
                                (checkpoint, packs) = try await Self.prepare(checkpoint, book.name, snapshot)
                            }
                            checkpoint.exportedVersion = version
                        }
                    } else {
                        // With no durable file stamp, validate the source on
                        // every pass rather than certify a read-only poll.
                        let snapshot = try source.export()
                        (checkpoint, packs) = try await Self.prepare(checkpoint, book.name, snapshot)
                        checkpoint.exportedVersion = nil
                    }
                    // Preparation can suspend. Don't send a superseded revision.
                    guard self.checkpointURL == url, let latest = self.library?.current, latest.id == book.id else { return }
                    let preparedVersion = try source.savedView.map { _ in try BoardFileVersion(latest) }
                    guard !self.dirty, latest.name == book.name, checkpoint.exportedVersion == preparedVersion else {
                        self.dirty = true
                        delay = 2
                        continue
                    }
                    guard source.savedView.map({ $0() != nil }) ?? true else {
                        self.dirty = true
                        self.backupMessage = String(localized: "等待同步", table: "Sync")
                        return
                    }
                    try Task.checkCancellation()
                    // Reserve all stamps before uploading. A retry reconciles
                    // their immutable records against Drive before resending.
                    // Avoid rewriting a full large index on idle polls.
                    if !packs.isEmpty || checkpoint.cursor != previousCursor || checkpoint.exportedVersion != previousVersion ||
                        !changes.acknowledged.isEmpty {
                        try self.persist(checkpoint, url: url)
                    }
                    let receipt = try await self.upload(packs, checkpoint: checkpoint, client: client, showProgress: true) { saved in
                        try self.persist(saved, url: url)
                    }
                    delay = 2
                    self.syncing = false
                    try Task.checkCancellation()
                    guard self.checkpointURL == url, let current = self.library?.current, current.id == source.id else { return }
                    let currentVersion = try source.savedView.map { _ in try BoardFileVersion(current) }
                    guard receipt.pending.isEmpty, !self.dirty, receipt.exportedVersion == currentVersion,
                          source.savedView.map({ $0() != nil }) ?? true else {
                        self.dirty = true
                        self.backupMessage = String(localized: "等待同步", table: "Sync")
                        continue
                    }
                    if stamp == self.feedGeneration { self.cleanActiveID = receipt.board }
                    self.backupMessage = String(localized: "已同步到 Drive")
                } catch {
                    if Task.isCancelled { return }
                    self.syncing = false
                    self.backupMessage = error.localizedDescription
                    if error is WebBoardError {
                        // Unsupported local objects stay local; a later poll
                        // must prove a new saved version before restoring green.
                        self.backupMessage = String(localized: "内容未同步到 Drive · ", table: "Sync") + error.localizedDescription
                    }
                    if let failure = error as? CloudFailure {
                        switch failure {
                        case .conflict, .unmappable: self.remoteBoard = checking; return
                        case .transient: break
                        default: return
                        }
                    } else if !(error is URLError) { return }
                    self.dirty = true
                    delay = min(120, max(2, delay * 2))
                    self.backupMessage = String(localized: "等待网络 · \(delay) 秒后重试，改动保存在本机")
                }
            }
        }
    }

    /// Main actor from final re-validation through atomic save. A concurrently
    /// edited canvas must never be replaced by data prepared before an await.
    private func merge(_ changes: CloudPull, checkpoint: CloudCheckpoint, url: URL, source: Source) throws {
        guard let library, source.id == library.current.id, source.title == library.current.name,
              source.mayReload(), !editingSuspended, !accountPanelVisible, checkpointURL == url, !Task.isCancelled else {
            throw CloudFailure.conflict
        }
        let snapshot = try source.export()
        let files = try library.current.store.journalFiles()
        let original = try library.current.store.load()
        let merge = try CloudMerge(pull: changes, base: checkpoint, title: source.title, snapshot: snapshot)
        // Compare item hashes, not the viewport. A pending save, failed write
        // or an out-of-date controller must not clobber a newer native board.
        let saved = try WebBoard.export(original, visible: .zero)
        guard try merge.matchesSaved(saved) else {
            throw CloudFailure.service(String(localized: "本机文件与当前编辑不一致，已暂停合并。请先保存本机版本。", table: "Sync"))
        }
        let choice = resolution
        resolution = nil
        if !merge.conflicts.isEmpty {
            guard let choice, choice == merge.decision(preferRemote: choice.preferRemote) else {
                conflict = merge.decision(preferRemote: false)
                conflictingItems = merge.conflicts.count
                throw CloudFailure.conflict
            }
            // Preserve the alternative result locally, with syncing disabled.
            let cloud = try merge.merged(merge.decision(preferRemote: true)).0
            let alternate = try WebBoard.read(cloud.data, viewport: .zero)
            try library.snapshotHistory(reason: "cloud", scene: alternate)
        }
        let (scene, title, next) = try merge.apply(to: original, choice: choice)
        try library.installSync(scene, title: title, expected: library.current,
                                reason: merge.conflicts.isEmpty ? "merge" : "conflict", replacing: files)
        // The new controller reloads the installed native snapshot before
        // re-binding sync. A checkpoint failure replays the old cursor safely.
        try persist(next, url: url)
        self.source = nil
        backupMessage = String(localized: "已合并远端修改，原件可从历史版本恢复", table: "Sync")
    }

    private static func validated(_ data: Data) throws -> CloudCheckpoint {
        let checkpoint = try PropertyListDecoder().decode(CloudCheckpoint.self, from: data)
        guard (checkpoint.board == "home" || UUID(uuidString: checkpoint.board) != nil),
              UUID(uuidString: checkpoint.writer) != nil,
              (0..<9_007_199_254_740_990).contains(checkpoint.clock),
              checkpoint.clock == 0 || checkpoint.cursor != nil else { throw CloudFailure.invalid }
        return checkpoint
    }

    // Decoding the receipt keys still scans an entire attachment. Keep
    // this scan off the main actor so the user can cancel during it.
    private nonisolated static func receipts(in pack: Data, board: String) async throws -> Set<String> {
        try Task.checkCancellation()
        return try CloudCheckpoint.keys(in: pack, board: board)
    }

    private nonisolated static func prepare(_ original: CloudCheckpoint, _ title: String,
                                            _ snapshot: Data) async throws -> (CloudCheckpoint, [Data]) {
        var checkpoint = original
        let packs = try CloudArchive.delta(title: title, board: snapshot, checkpoint: &checkpoint)
        return (checkpoint, packs)
    }
}
