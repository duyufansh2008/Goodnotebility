import AuthenticationServices
import GoogleSignIn
import SwiftUI

@MainActor
final class CloudAccount: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    private typealias Identity = CloudLogin.Identity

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
    // A panel refresh resets transient messages. Keep the deletion result until
    // it is dismissed or another session opens, without storing an identity.
    @Published private(set) var googleDeletion: CloudLogin.GoogleDeletion?
    func dismissGoogleDeletion() { googleDeletion = nil }

    enum OperationPurpose: Equatable {
        case ordinary, notabilityImport
    }
    @Published private(set) var progress = ""
    @Published private(set) var canCancel = false
    // This describes the one currently running task. It grants no account
    // permission and must be reset even when that task throws or is cancelled.
    @Published private(set) var operationPurpose: OperationPurpose = .ordinary
    var canStopNotabilityImport: Bool { canCancel && operationPurpose == .notabilityImport }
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
        let started = generation
        let (request, timeout) = try CloudTransport.prepare(path: path, method: method, body: body, payload: payload,
                                                            native: nativeLogin != nil, subject: subject,
                                                            controlTimeout: controlTimeout)
        let data: Data, response: URLResponse
        if let timeout {
            (data, response) = try await CloudTransport.send(request, session: session, deadline: timeout)
        } else {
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
        if !subject.isEmpty { UserDefaults.standard.removeObject(forKey: syncScope.preferenceKey) }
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
        let next = try identity.validatedSubject(appleSubject: nativeApple?.subject)
        let changedUser = next != subject
        let switched = changedUser || (identity.drive ?? false) != drive || (identity.expires ?? 0) != sessionExpiry
        if changedUser && !subject.isEmpty { UserDefaults.standard.removeObject(forKey: syncScope.preferenceKey) }
        if switched {
            generation &+= 1
            stopBackup()
        }
        if googleDeletion != nil, switched { googleDeletion = nil }
        subject = next
        sessionExpiry = identity.expires ?? 0
        notability = !next.isEmpty && identity.notability == true
        drive = !next.isEmpty && next != "admin" && identity.drive == true
        isAdmin = identity.role == "admin"
        if changedUser {
            try changeWorkspace(guest: false)
        } else if switched { startAutomaticSync() }
    }

    func perform(purpose: OperationPurpose = .ordinary, _ action: @escaping @MainActor () async throws -> Void) async {
        guard !working else { return }
        operationPurpose = purpose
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
            operationPurpose = .ordinary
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
        if operationPurpose == .notabilityImport {
            message = String(localized: "已请求停止导入。已完成的笔记保留在书架；再次选择同一备份文件夹可继续，已导入的版本会跳过。", table: "Sync")
        } else {
            message = String(localized: "操作已取消。本机画板已保留，已上传的部分请在 Drive 中核对。", table: "Sync")
        }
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
        syncScope.disableAutomaticSync()
        UserDefaults.standard.removeObject(forKey: syncScope.preferenceKey)
        generation &+= 1
        drive = false
    }

    #if DEBUG
    // Replace only the system sheet in offline tests. The callback, identity
    // checks, one-time proof and HTTP request use the normal deletion path.
    var deletionSheetForTesting: (@MainActor (URL) throws -> URL)?
    #endif

    private func deletionResponse(to url: URL, attempt: CloudBrowserAuthorization) async throws -> URL {
        #if DEBUG
        if let deletionSheetForTesting { return try deletionSheetForTesting(url) }
        #endif
        return try await browserResponse(to: url, attempt: attempt)
    }

    // Only after a destructive confirmation, then re-verify the same Google
    // identity using a single-purpose browser flow. The app never asks for a password.
    func deleteGoogleAccount(expected owner: String, generation started: UInt64) async throws {
        guard !usesApple, started == generation else { throw CloudFailure.identity }
        guard !owner.isEmpty, owner != "admin", owner == subject, inAccountWorkspace, browser == nil else {
            throw CloudFailure.identity
        }
        let login = try CloudLogin()
        let url = login.start.appending(queryItems: [URLQueryItem(name: "mode", value: "delete")])
        let attempt = try beginBrowserAuthorization()
        stopBackup()
        defer {
            browser = nil
            if generation == started { startAutomaticSync() }
        }
        let response = try await deletionResponse(to: url, attempt: attempt)
        try Task.checkCancellation()
        guard owner == subject, started == generation, inAccountWorkspace else { throw CloudFailure.identity }
        var proof = try login.exchange(response)
        proof["subject"] = owner
        // A lost response can follow a committed deletion. Stop automatic
        // uploads before submitting, including legacy per-notebook opt-ins.
        // Cancelling the browser before this point leaves both choices intact.
        syncScope.disableAutomaticSync()
        // A save while the browser was open may have resumed the workers.
        stopBackup()
        let result: CloudLogin.GoogleDeletion
        do {
            let data = try await request("account/delete", method: "POST", body: proof)
            result = try JSONDecoder().decode(CloudLogin.GoogleDeletion.self, from: data)
        } catch {
            guard owner == subject, started == generation, inAccountWorkspace else { throw CloudFailure.identity }
            googleDeletion = .unknownOutcome
            return
        }
        guard owner == subject, started == generation, inAccountWorkspace else { throw CloudFailure.identity }
        // No local notebook files or Google Drive files are deleted.
        // Drop local authentication and explicit network authorizations for this workspace.
        let scope = TutorVault.scope(subject: owner, personal: true)
        TutorPermissions.shared.revoke(scope)
        if nativeLogin != nil { NativeGoogle.clear(); nativeLogin = nil }
        let cookies = session.configuration.httpCookieStorage
        for cookie in cookies?.cookies(for: CloudLogin.endpoint) ?? [] where cookie.name == "write_session" {
            cookies?.deleteCookie(cookie)
        }
        clear()
        googleDeletion = result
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
    private let reloadSignals = DriveReloadSignals()

    private func wakeReloadIfUnblocked() {
        reloadSignals.wakeIfAllowed(blocked: reloadBlocked)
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
    // A recent shared change feed can replace the two independent idle
    // polls. After failure or foregrounding, fall back to direct checks.
    private var changeFeed = DriveChangeFeed()
    private var feedIsFresh: Bool { allBoards && changeFeed.isFresh }
    #if DEBUG
    // Per-account inputs for offline tests. The loops still own all admission
    // decisions, freshness checks, network calls and cancellation.
    var pollingState: UIApplication.State?
    var pollingWait: (@MainActor (Duration) async throws -> Void)?
    var pollingInstant: ContinuousClock.Instant? {
        get { changeFeed.pollingInstant }
        set { changeFeed.pollingInstant = newValue }
    }
    #endif

    private var pollingInForeground: Bool {
        #if DEBUG
        if let pollingState { return pollingState == .active }
        #endif
        return UIApplication.shared.applicationState == .active
    }

    private var pausePoll: @MainActor (Duration) async throws -> Void {
        #if DEBUG
        if let pollingWait { return pollingWait }
        #endif
        return { try await Task.sleep(for: $0) }
    }
    private let snapshots = DriveSnapshotWorker()
    private var backgroundBoard: UUID?
    @Published private(set) var shelfIssue = ""
    @Published private(set) var preferenceIssue = ""
    @Published private(set) var remoteBoard: String?
    @Published private(set) var conflictImpact: CloudMerge.Impact?
    var conflictingItems: Int { conflictImpact?.total ?? 0 }
    private var conflict: CloudMerge.Decision?
    private var resolution: CloudMerge.Decision?
    @Published private(set) var syncing = false
    @Published private(set) var syncPaused = false
    private var dirty = false
    @Published private(set) var backupEnabled = false
    @Published private(set) var backupMessage = ""
    var hasSource: Bool { inAccountWorkspace && source != nil && source?.id == library?.current.id }
    var sourceTitle: String { source?.title ?? "" }

    private var syncScope: DriveSyncScope {
        DriveSyncScope(subject: subject, sessionExpiry: sessionExpiry, stateDirectory: stateDirectory)
    }

    func isEnabled(_ kind: SyncKind) -> Bool {
        guard inAccountWorkspace, drive else { return false }
        let setting = UserDefaults.standard.object(forKey: syncScope.syncKey(kind)) as? Bool
        if let setting { return setting }
        // Keep existing, explicitly approved notebooks syncing after upgrade.
        // Turning this switch off also suspends those associations.
        return kind == .boards && (library?.books.contains {
            !$0.archived && syncScope.hasLegacyConsent(for: $0.id)
        } ?? false)
    }

    var allBoards: Bool {
        inAccountWorkspace && drive && UserDefaults.standard.bool(forKey: syncScope.syncKey(.boards))
    }

    func setSync(_ kind: SyncKind, enabled: Bool) {
        guard inAccountWorkspace, drive else { return }
        objectWillChange.send()
        UserDefaults.standard.set(enabled, forKey: syncScope.syncKey(kind))
        switch kind {
        case .boards:
            stopActiveBackup()
            stopShelf()
        case .settings:
            stopPreferences()
            if !enabled { UserDefaults.standard.removeObject(forKey: syncScope.preferenceKey) }
        }
        startAutomaticSync()
    }

    var canResume: Bool {
        guard !backupEnabled, let url = checkpointURL,
              let data = try? Data(contentsOf: url), let checkpoint = try? DriveSyncRecords.validated(data) else { return false }
        return checkpoint.versions != nil && checkpoint.cursor != nil
    }

    func resumeSync() {
        guard canResume, let source else { return }
        UserDefaults.standard.removeObject(forKey: syncScope.exclusionKey(source.id))
        UserDefaults.standard.set(syncScope.consent(for: source.id), forKey: syncScope.consentKey(source.id))
        restoreBackup()
    }

    private var checkpointURL: URL? {
        guard hasSource, let source, drive, sessionExpiry > 0 else { return nil }
        return syncScope.checkpointURL(for: source.id)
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
        if inAccountWorkspace, !backupEnabled, !UserDefaults.standard.bool(forKey: syncScope.guestHintKey),
           (try? library.guestCandidates().isEmpty) == false {
            backupMessage = String(localized: "点按选择要复制到账号的游客画板", table: "Sync")
        }
    }

    func dismissGuestHint() {
        guard inAccountWorkspace else { return }
        UserDefaults.standard.set(true, forKey: syncScope.guestHintKey)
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
        changeFeed.invalidateActive()
        syncPaused = false
        dirty = false
        backupEnabled = false
        remoteBoard = nil
        conflict = nil
        conflictImpact = nil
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
              !UserDefaults.standard.bool(forKey: syncScope.exclusionKey(source.id)) else { return }
        let defaults = UserDefaults.standard
        let legacy = defaults.object(forKey: syncScope.syncKey(.boards)) == nil && syncScope.hasLegacyConsent(for: source.id)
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
        let pause = pausePoll
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await pause(.seconds(30)) } catch { return }
                guard let self, self.backupEnabled else { return }
                if self.pollingInForeground, self.task == nil, !self.working, self.remoteBoard == nil {
                    if self.feedIsFresh && self.changeFeed.cleanActiveID != nil && !self.dirty { continue }
                    do { try await LocalWorkScheduler.shared.checkpoint(.shelf) } catch { return }
                    if self.pollingInForeground { self.pollActiveBackup() }
                }
            }
        }
    }

    private func stopShelf() {
        shelfTask?.cancel()
        shelfTask = nil
        changeFeed.stopShelf()
        backgroundBoard = nil
        shelfIssue = ""
    }

    private func startShelf() {
        guard allBoards, shelfTask == nil else { return }
        shelfTask = Task { [weak self] in
            while let self, !Task.isCancelled, self.allBoards {
                if self.pollingInForeground, !self.working {
                    do {
                        try await LocalWorkScheduler.shared.checkpoint(.shelf)
                        if self.pollingInForeground { try await self.syncShelf() }
                    } catch {
                        if Task.isCancelled { return }
                        self.shelfIssue = error.localizedDescription
                    }
                }
                do { try await self.pausePoll(.seconds(20)) } catch { return }
            }
        }
    }

    private func syncShelf() async throws {
        let interval = BoardSignposts.begin("Drive changes")
        defer { BoardSignposts.end("Drive changes", interval) }
        guard let library else { return }
        let client = try await driveClient(interactive: false)
        let previousCursor = changeFeed.cursor
        var feed: (changes: CloudArchive, cursor: String)?
        var issue: String
        do {
            let (changes, cursor) = try await client.changes(after: previousCursor)
            try Task.checkCancellation()
            changeFeed.observe(changes, after: previousCursor, current: library.current.id)
            feed = (changes, cursor)
            issue = try await discoverRemoteBoards(in: library, client: client, incremental: changes, cursor: cursor)
        } catch {
            try Task.checkCancellation()
            // Discovery scans the shared archive. Its size limit or an
            // invalid remote board must not stall unrelated local sync.
            issue = error.localizedDescription
            // No successful feed means no proof that other boards are clean.
            if feed == nil { changeFeed.invalidate() }
        }
        try Task.checkCancellation()
        if !backupEnabled { restoreBackup() }
        for book in library.books where !book.archived {
            try Task.checkCancellation()
            let current = library.current.id
            guard book.id != current, !UserDefaults.standard.bool(forKey: syncScope.exclusionKey(book.id)),
                  FileManager.default.fileExists(atPath: book.store.url.path) else { continue }
            do {
                let url = syncScope.checkpointURL(for: book.id)
                let version = try BoardFileVersion(book)
                if changeFeed.inspections.canSkip(book, local: version, checkpoint: try BoardFileVersion.File.optional(url)) { continue }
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
        if changeFeed.cursor == nil || (!incremental.boardIDs.isEmpty && !incremental.boardIDs.isSubset(of: linkedBoards(in: library))) {
            // Read the cursor before listing so writes during discovery are
            // checked by both the next shelf scan and the new board workers.
            let index = try await client.recoveryIndex()
            // The active worker may have assigned a cloud ID during the list.
            for id in Set(index.keys).subtracting(linkedBoards(in: library)).sorted() {
                do {
                    try Task.checkCancellation()
                    guard let files = index[id], let copy = try await client.recoveryCopy(id: id, files: files) else { continue }
                    let scene = try await DriveSyncRecords.decode(copy.data)
                    let native = try WebBoard.export(scene, visible: .zero)
                    let checkpoint = try await DriveSyncRecords.makeLink(copy, native: native, cursor: cursor)
                    try Task.checkCancellation()
                    _ = try importRemote(scene, title: copy.title, checkpoint: checkpoint, into: library)
                } catch {
                    try Task.checkCancellation()
                    issue = error.localizedDescription
                }
            }
        }
        try Task.checkCancellation()
        if issue.isEmpty { changeFeed.cursor = cursor }
        return issue
    }

    func handoffKey(_ id: UUID) -> String? {
        guard inAccountWorkspace, drive,
              let data = try? Data(contentsOf: syncScope.checkpointURL(for: id)),
              let record = try? DriveSyncRecords.validated(data), record.cursor != nil else { return nil }
        return Library.key(subject + "|" + record.board)
    }

    private func linkedBoards(in library: Library) -> Set<String> {
        Set(library.books.compactMap { book in
            guard let data = try? Data(contentsOf: syncScope.checkpointURL(for: book.id)) else { return nil }
            return (try? DriveSyncRecords.validated(data))?.board
        })
    }

    private func syncInactive(_ book: Notebook, library: Library, client: CloudDrive, local: BoardFileVersion,
                              previousCursor: String?, feed: (changes: CloudArchive, cursor: String)?) async throws {
        let url = syncScope.checkpointURL(for: book.id)
        let exists = FileManager.default.fileExists(atPath: url.path)
        var checkpoint = exists ? try DriveSyncRecords.validated(Data(contentsOf: url)) : CloudCheckpoint()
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
            UserDefaults.standard.set(true, forKey: syncScope.exclusionKey(book.id))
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
                (checkpoint, packs) = try await DriveSyncRecords.prepare(checkpoint, book.name, snapshot)
            }
            // This is a local inspection marker, not a new clock or receipt.
            // The existing empty pending set and a fresh pull are required.
            checkpoint.exportedVersion = local
        }
        guard available(), try BoardFileVersion(book) == local else { return }
        if needsExport || oldCursor != checkpoint.cursor || !changes.acknowledged.isEmpty {
            try write(checkpoint, url: url)
        }
        try await DriveSyncRecords.upload(packs, checkpoint: checkpoint, client: client, persist: { saved in
            guard available() else { throw CancellationError() }
            try self.write(saved, url: url)
        })
        guard available(), feed != nil, try BoardFileVersion(book) == local else { return }
        changeFeed.inspections.remember(book, board: checkpoint.board, local: local, checkpoint: try BoardFileVersion.File(url))
    }

    private func stopPreferences() {
        preferenceTask?.cancel()
        preferenceTask = nil
        changeFeed.invalidatePreferences()
        preferenceIssue = ""
    }

    private func startPreferences() {
        guard isEnabled(.settings), preferenceTask == nil else { return }
        preferenceTask = Task { [weak self] in
            while let self, !Task.isCancelled, self.isEnabled(.settings) {
                if self.pollingInForeground, !self.working {
                    do {
                        try await LocalWorkScheduler.shared.checkpoint(.shelf)
                        if self.pollingInForeground { try await self.syncPreferences() }
                        try Task.checkCancellation()
                        if !self.preferenceIssue.isEmpty { self.preferenceIssue = "" }
                    } catch {
                        if Task.isCancelled { return }
                        self.preferenceIssue = error.localizedDescription
                    }
                }
                do { try await self.pausePoll(.seconds(15)) } catch { return }
            }
        }
    }

    private func syncPreferences() async throws {
        let key = syncScope.preferenceKey
        let local = DrivePreferences()
        let previous = UserDefaults.standard.data(forKey: key).flatMap {
            try? JSONDecoder().decode(DrivePreferences.self, from: $0)
        }
        if feedIsFresh && changeFeed.cleanPreferences && local == previous { return }
        changeFeed.invalidatePreferences()
        let stamp = changeFeed.generation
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
        changeFeed.confirmPreferences(observed: stamp)
        if confirmed != previous {
            UserDefaults.standard.set(try JSONEncoder().encode(confirmed), forKey: key)
        }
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
                UserDefaults.standard.removeObject(forKey: syncScope.exclusionKey(source.id))
                UserDefaults.standard.set(syncScope.consent(for: source.id), forKey: syncScope.consentKey(source.id))
                restoreBackup()
            } else {
                UserDefaults.standard.removeObject(forKey: syncScope.consentKey(source.id))
                stopActiveBackup()
                if allBoards {
                    UserDefaults.standard.set(true, forKey: syncScope.exclusionKey(source.id))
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
        let scene = try await DriveSyncRecords.decode(copy.data)
        let snapshot = try WebBoard.export(scene, visible: .zero)
        var checkpoint = try await DriveSyncRecords.makeLink(copy, native: snapshot, cursor: cursor)
        checkpoint.cursor = try await client.checkedCursor(checkpoint)
        try Task.checkCancellation()
        guard generation == started, active == checkpointURL, remoteBoard == id,
              backupEnabled, library.current.id == source.id else { throw CloudFailure.identity }
        let item = try importRemote(scene, title: copy.title, checkpoint: checkpoint, into: library)
        // Keep the old local board and its history, with only the new copy
        // allowed to sync to this cloud ID.
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: syncScope.exclusionKey(source.id))
        defaults.removeObject(forKey: syncScope.consentKey(source.id))
        defaults.set(syncScope.consent(for: item.id), forKey: syncScope.consentKey(item.id))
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
        let url = syncScope.checkpointURL(for: id)
        // Publish the association before the library index. A failed import
        // leaves no unlinked copy that a subsequent scan could duplicate.
        try write(checkpoint, url: url)
        do { return try library.appendRemote(scene, title: title, id: id) }
        catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func removeCloudBoard() async throws {
        guard let url = checkpointURL, let library, let source, source.id == library.current.id,
              backupEnabled, remoteBoard == nil, task == nil, source.save() else {
            throw CloudFailure.service(String(localized: "请先保存并完成同步，再删除云端画板。", table: "Sync"))
        }
        let checkpoint = try DriveSyncRecords.validated(Data(contentsOf: url))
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

    func resolve(preferRemote: Bool, expected: UUID) {
        guard let conflict, backupEnabled, hasSource, !workspaceLocked,
              expected == conflictImpact?.id else { return }
        resolution = CloudMerge.Decision(receipt: conflict.receipt, local: conflict.local, preferRemote: preferRemote)
        remoteBoard = nil
        conflictImpact = nil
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
                    self.changeFeed.invalidateActive()
                    if export && !immediate && source.savedView != nil {
                        try await LocalWorkScheduler.shared.checkpoint(.shelf)
                        try Task.checkCancellation()
                    }
                    self.syncing = true
                    let stored = try Data(contentsOf: url)
                    var checkpoint = try DriveSyncRecords.validated(stored)
                    let previousCursor = checkpoint.cursor
                    let previousVersion = checkpoint.exportedVersion
                    checking = checkpoint.board
                    self.backupMessage = String(localized: "正在验证 Drive 授权…", table: "Sync")
                    let client = try await self.driveClient(interactive: false)
                    try Task.checkCancellation()
                    self.backupMessage = String(localized: "正在检查 Drive 更改…", table: "Sync")
                    let stamp = self.changeFeed.generation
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
                                if self.reloadBlocked {
                                    try await self.reloadSignals.wait { self.reloadBlocked }
                                } else { try await Task.sleep(for: self.retryInterval) }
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
                                (checkpoint, packs) = try await DriveSyncRecords.prepare(checkpoint, book.name, snapshot)
                            }
                            checkpoint.exportedVersion = version
                        }
                    } else {
                        // With no durable file stamp, validate the source on
                        // every pass rather than certify a read-only poll.
                        let snapshot = try source.export()
                        (checkpoint, packs) = try await DriveSyncRecords.prepare(checkpoint, book.name, snapshot)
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
                    let receipt = try await DriveSyncRecords.upload(
                        packs, checkpoint: checkpoint, client: client,
                        progress: { self.backupMessage = $0 }
                    ) { saved in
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
                    self.changeFeed.confirmActive(receipt.board, observed: stamp)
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
                conflictImpact = merge.impact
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
}
