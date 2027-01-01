import CloudKit
import SwiftUI
import UIKit

/// Only the local installation of a verified backup failed. Keep the original
/// error for diagnostics; this is not a cloud read or upload failure.
struct ICloudRestoreWriteFailure: Error {
    let underlying: any Error
}

/// These keys are deliberately unrelated to CloudAccount, Google grants and Drive preferences.
struct ICloudBackupPreferences {
    struct Receipt: Codable, Equatable {
        let stamp: ICloudBackupSnapshot.Stamp
        let date: Date
    }

    let defaults: UserDefaults
    init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }
    private func key(_ scope: String) -> String {
        "iCloud.autoBackup.v1.consent." + ICloudBackupSnapshot.digest(Data(scope.utf8))
    }
    func consent(_ scope: String) -> String? { defaults.string(forKey: key(scope)) }
    func authorize(_ owner: ICloudBackupOwner?, scope: String) {
        if let owner { defaults.set(owner.fingerprint, forKey: key(scope)) }
        else { defaults.removeObject(forKey: key(scope)) }
    }
    private func receiptKey(_ owner: ICloudBackupOwner, scope: String, book: UUID) -> String {
        "iCloud.autoBackup.v1.receipt." + ICloudBackupSnapshot.digest(Data((owner.fingerprint + "/" + scope + "/" + book.uuidString).utf8))
    }
    func receipt(_ owner: ICloudBackupOwner, scope: String, book: UUID) -> Receipt? {
        guard let data = defaults.data(forKey: receiptKey(owner, scope: scope, book: book)) else { return nil }
        return try? JSONDecoder().decode(Receipt.self, from: data)
    }
    func confirm(_ stamp: ICloudBackupSnapshot.Stamp, date: Date, owner: ICloudBackupOwner, scope: String, book: UUID) throws {
        let data = try JSONEncoder().encode(Receipt(stamp: stamp, date: date))
        defaults.set(data, forKey: receiptKey(owner, scope: scope, book: book))
    }
}

@MainActor
enum ICloudBackupPass {
    struct Problem: Identifiable, Equatable {
        enum Stage: Equatable { case tooLarge, localRead, upload(ICloudBackupFailure), receipt }
        let id: UUID
        let date: Date
        let stage: Stage
    }

    struct Result {
        var lastConfirmed: Date?
        var wait: TimeInterval?
        var oversized = 0
        var unreadable = 0
        mutating func retry(in seconds: TimeInterval) { wait = min(wait ?? seconds, seconds) }
        mutating func confirm(_ date: Date) { lastConfirmed = max(lastConfirmed ?? date, date) }
    }

    /// One pass over app-owned durable files, never the live drawing. It commits
    /// receipts only from confirmed writes and only while the original scope is current.
    static func run(library: Library, owner: ICloudBackupOwner, scope: String,
                    backend: any ICloudBackupBackend, preferences: ICloudBackupPreferences,
                    now: Date = .now, minimumInterval: TimeInterval = 300,
                    verify: () throws -> Void, progress: (Date) -> Void = { _ in },
                    report: (Problem) -> Void = { _ in }) async throws -> Result {
        var outcome = Result()
        // Snapshot the iteration order, not eligibility. A notebook can be archived,
        // renamed or removed while the snapshot worker or CloudKit is suspended.
        let candidates = library.books
        for (position, candidate) in candidates.enumerated() {
            @MainActor func activeBook() -> Notebook? {
                let live = library.books
                let row = live.indices.contains(position) && live[position].id == candidate.id
                    ? live[position] : live.first { $0.id == candidate.id }
                guard let row, !row.archived, row.store.url == candidate.store.url else { return nil }
                return row
            }
            try Task.checkCancellation()
            try verify()
            guard let book = activeBook() else { continue }
            let stamp: ICloudBackupSnapshot.Stamp
            do {
                guard let saved = try ICloudBackupSnapshot.stamp(book) else {
                    // Only a never-written default notebook may lack its file.
                    if book.store.requiresCheckpointOnOpen ||
                        preferences.receipt(owner, scope: scope, book: book.id) != nil {
                        throw ICloudBackupFailure.invalid
                    }
                    continue
                }
                stamp = saved
            } catch {
                outcome.unreadable += 1
                report(Problem(id: book.id, date: now, stage: .localRead))
                continue
            }
            if let previous = preferences.receipt(owner, scope: scope, book: book.id) {
                outcome.confirm(previous.date)
                if previous.stamp == stamp { continue }
                let remaining = minimumInterval - now.timeIntervalSince(min(now, previous.date))
                if remaining > 0 { outcome.retry(in: remaining); continue }
            }
            let snapshot: ICloudBackupSnapshot
            do {
                snapshot = try await NotebookBackup.background { try ICloudBackupSnapshot.fromDisk(book, stamp: stamp) }
            } catch is CancellationError { throw CancellationError() }
            catch ICloudBackupFailure.localChanged { outcome.retry(in: 15); continue }
            catch {
                try verify()
                guard activeBook() != nil else { continue }
                let tooLarge = (error as? ICloudBackupFailure) == .tooLarge
                if tooLarge { outcome.oversized += 1 } else { outcome.unreadable += 1 }
                report(Problem(id: book.id, date: now, stage: tooLarge ? .tooLarge : .localRead))
                continue
            }
            try verify()
            guard let beforeSend = activeBook() else { continue }
            guard String(beforeSend.name.prefix(100)) == stamp.title else { outcome.retry(in: 15); continue }
            let date: Date
            do { date = try await backend.upload(snapshot, owner: owner, scope: scope) }
            catch {
                try Task.checkCancellation()
                try verify()
                if activeBook() != nil {
                    let reason = (error as? ICloudBackupFailure) ?? .temporarilyUnavailable
                    report(Problem(id: book.id, date: now, stage: .upload(reason)))
                }
                throw error
            }
            try Task.checkCancellation()
            try verify()
            guard let afterReply = activeBook() else { continue }
            guard String(afterReply.name.prefix(100)) == stamp.title else { outcome.retry(in: 15); continue }
            do { try preferences.confirm(stamp, date: date, owner: owner, scope: scope, book: book.id) }
            catch {
                report(Problem(id: book.id, date: now, stage: .receipt))
                throw error
            }
            outcome.confirm(date)
            progress(date)
        }
        return outcome
    }
}

@MainActor
final class ICloudAutoBackup: ObservableObject {
    private struct Context: Equatable {
        let scope: String
        let generation: UInt64
    }

    @Published private(set) var enabled = false
    @Published private(set) var owner: ICloudBackupOwner?
    @Published private(set) var accountFailure: ICloudBackupFailure?
    @Published private(set) var uploadFailure: ICloudBackupFailure?
    @Published private(set) var lastConfirmed: Date?
    @Published private(set) var queued = false
    @Published private(set) var working = false
    @Published private(set) var oversized = 0
    @Published private(set) var unreadable = 0
    @Published private var problems = [ICloudBackupPass.Problem]()

    // The issue list only resolves names in the authorized workspace. It
    // adds no titles, paths or error descriptions to the existing receipts.
    var issues: [ICloudBackupPass.Problem] {
        guard enabled, let context, current == context, let owner,
              preferences.consent(context.scope) == owner.fingerprint, let library else { return [] }
        let currentIDs = Set(library.books.lazy.filter { !$0.archived }.map(\.id))
        return problems.filter { currentIDs.contains($0.id) }
    }
    func title(for problem: ICloudBackupPass.Problem) -> String? {
        guard let context, current == context else { return nil }
        return library?.books.first { $0.id == problem.id && !$0.archived }?.name
    }
    private func resetProblems() {
        problems = []
        oversized = 0
        unreadable = 0
    }
    @Published private(set) var identityVersion = UUID()

    private let backend: (any ICloudBackupBackend)?
    private let preferences: ICloudBackupPreferences
    private weak var library: Library?
    private weak var account: CloudAccount?
    private var context: Context?
    private var sleeper: Task<Void, Never>?
    private var job: Task<Void, Never>?
    private var probe: Task<Void, Never>?
    private var dirtySince: Date?
    private var revision = UUID()
    private var retryAt: Date?
    private var phase: ScenePhase = .inactive
    private var lease = UIBackgroundTaskIdentifier.invalid

    init(backend: (any ICloudBackupBackend)? = CloudKitBackupStore.configured(),
         preferences: ICloudBackupPreferences = ICloudBackupPreferences()) {
        self.backend = backend
        self.preferences = preferences
        if backend == nil { accountFailure = .unconfigured }
    }

    private var current: Context? {
        guard let library, let account, !account.workspaceLocked, !library.books.isEmpty,
              library.workspace.isEmpty || account.inAccountWorkspace else { return nil }
        return Context(scope: library.workspace, generation: account.generation)
    }

    func bind(_ library: Library, account: CloudAccount) {
        self.library = library
        self.account = account
        guard current != context else { return }
        cancelIdentity()
        context = current
        enabled = context.flatMap { preferences.consent($0.scope) } != nil
        if enabled { saved() }
    }

    func didChangeAppleAccount() {
        // First invalidate all old tasks and views. Never reuse an unchecked
        // owner: the next pass obtains a fresh ID and compares the consent.
        // A transient availability notification is not necessarily an account switch.
        cancelIdentity()
        enabled = context.flatMap { preferences.consent($0.scope) } != nil
        if enabled { saved(immediately: true) } else { refreshAccount() }
    }

    func refreshAccount() {
        guard let backend, let context, current == context, probe == nil, job == nil else { return }
        let tag = identityVersion
        probe = Task {
            defer { if tag == identityVersion { probe = nil } }
            do {
                let found = try await backend.currentOwner()
                try Task.checkCancellation()
                try check(context, tag)
                accept(found, context)
            } catch {
                guard !Task.isCancelled, current == context, tag == identityVersion else { return }
                identify(error, context)
            }
        }
    }

    func turnOn(_ expected: ICloudBackupOwner) {
        guard let context, current == context, owner == expected, accountFailure == nil, backend != nil else { return }
        preferences.authorize(expected, scope: context.scope)
        enabled = true
        retryAt = nil
        saved(immediately: true)
    }

    func turnOff() {
        guard let context, current == context else { return }
        preferences.authorize(nil, scope: context.scope)
        let oldOwner = owner
        cancelIdentity()
        owner = oldOwner
        enabled = false
    }

    func saved(immediately: Bool = false) {
        guard enabled, current == context else { return }
        revision = UUID()
        queued = true
        let now = Date.now
        if dirtySince == nil { dirtySince = now }
        let due = immediately ? now : min(now.addingTimeInterval(35), (dirtySince ?? now).addingTimeInterval(120))
        schedule(due)
    }

    func scene(_ phase: ScenePhase) {
        self.phase = phase
        switch phase {
        case .active:
            endLease()
            if enabled {
                if uploadFailure == .quota || uploadFailure == .temporarilyUnavailable {
                    uploadFailure = nil; retryAt = nil
                }
                saved(immediately: true)
            }
        case .background:
            guard enabled, queued || working else { return }
            if lease == .invalid {
                lease = UIApplication.shared.beginBackgroundTask(withName: "Goodnotebility iCloud backup") { [weak self] in
                    Task { @MainActor in self?.expireLease() }
                }
            }
            if lease != .invalid { schedule(.now.addingTimeInterval(1)) }
        default: break
        }
    }

    enum LocalReceipt: Equatable {
        case confirmed(Date), unconfirmed, unavailable
    }

    // The settings panel observes existing backup publications. This token also
    // changes for a second save while the same upload is still in progress.
    var receiptRevision: UUID { revision }

    /// Compare only local file metadata with the persisted, scoped CloudKit receipt.
    /// A workspace-wide success date (or an empty upload queue) is not proof for a book.
    private struct ReceiptScope: Equatable {
        let owner: ICloudBackupOwner
        let workspace: String
        let identity: UUID
        let revision: UUID
    }

    private func receiptScope(for book: Notebook) -> ReceiptScope? {
        guard enabled, let context, current == context, let owner, accountFailure == nil,
              preferences.consent(context.scope) == owner.fingerprint,
              let library, library.workspaceIsReadable, library.current == book,
              !book.archived, library.books.contains(book) else { return nil }
        return .init(owner: owner, workspace: context.scope, identity: identityVersion, revision: revision)
    }

    private func matchReceipt(_ stamp: ICloudBackupSnapshot.Stamp, for book: Notebook, scope: ReceiptScope) -> LocalReceipt {
        guard let receipt = preferences.receipt(scope.owner, scope: scope.workspace, book: book.id),
              receipt.stamp == stamp else { return .unconfirmed }
        return .confirmed(receipt.date)
    }

    func localReceipt(for book: Notebook) -> LocalReceipt {
        guard let scope = receiptScope(for: book),
              let stamp = try? ICloudBackupSnapshot.stamp(book) else { return .unavailable }
        return matchReceipt(stamp, for: book, scope: scope)
    }

    /// A visible, durably saved editor may check the two file metadata stamps.
    /// No file contents, network request, timer, new subscription or upload.
    func editorReceipt(for book: Notebook, read: @MainActor (Notebook) async throws -> ICloudBackupSnapshot.Stamp? = { book in
        try await NotebookBackup.background {
            try Task.checkCancellation()
            return try ICloudBackupSnapshot.stamp(book)
        }
    }) async -> LocalReceipt {
        guard !Task.isCancelled, let scope = receiptScope(for: book),
              let stamp = try? await read(book), !Task.isCancelled, scope == receiptScope(for: book) else { return .unavailable }
        return matchReceipt(stamp, for: book, scope: scope)
    }

    func retry() {
        if enabled {
            // CloudKit Retry-After applies even to manual retries.
            if case .retry? = uploadFailure {} else { uploadFailure = nil; retryAt = nil }
            saved(immediately: true)
        } else { refreshAccount() }
    }

    func backups(for expectedOwner: ICloudBackupOwner) async throws -> [ICloudBackupEntry] {
        guard let backend, let context, current == context else { throw ICloudBackupFailure.unconfigured }
        if let owner, owner != expectedOwner { throw ICloudBackupFailure.accountChanged }
        let tag = identityVersion
        let found = try await backend.currentOwner()
        try check(context, tag)
        // A lost network connection may briefly clear owner. Re-establish the account
        // that opened this sheet, never enumerate another account or modify its consent.
        guard found == expectedOwner, owner == nil || owner == found else { throw ICloudBackupFailure.accountChanged }
        accept(found, context)
        let entries = try await backend.list(owner: found, scope: context.scope)
        try Task.checkCancellation()
        try check(context, tag)
        guard owner == found else { throw ICloudBackupFailure.accountChanged }
        return entries
    }

    @discardableResult
    func restore(_ entry: ICloudBackupEntry) async throws -> Notebook {
        guard let backend, let context, current == context, let owner else { throw ICloudBackupFailure.accountChanged }
        let tag = identityVersion
        let restored = try await backend.load(entry, owner: owner, scope: context.scope)
        try Task.checkCancellation()
        try check(context, tag)
        guard self.owner == owner, let library else { throw ICloudBackupFailure.accountChanged }
        // The original note is never opened for writing by a cloud restore.
        let suffix = String(localized: "（iCloud 副本）", table: "Backup")
        do {
            return try library.appendRemote(restored, title: String(entry.title.prefix(max(0, 100 - suffix.count))) + suffix)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ICloudRestoreWriteFailure(underlying: error)
        }
    }

    private func schedule(_ due: Date) {
        sleeper?.cancel()
        guard phase == .active || lease != .invalid, job == nil else { return }
        guard uploadFailure != .quota, uploadFailure != .temporarilyUnavailable else { endLease(); return }
        let next = max(retryAt ?? due, due)
        let lag = max(0, next.timeIntervalSinceNow)
        if phase != .active && lag > 5 { endLease(); return }
        sleeper = Task {
            do { try await Task.sleep(for: .seconds(lag)) }
            catch { return }
            guard !Task.isCancelled else { return }
            self.start()
        }
    }

    private func start() {
        guard job == nil, enabled, let backend, let context,
              current == context, let library, phase == .active || lease != .invalid else { return }
        let tag = identityVersion, sourceRevision = revision
        job = Task {
            working = true
            dirtySince = nil
            defer {
                // Do not overlap uploads: a cancelled old task may still be
                // unwinding a CloudKit callback after the user switches workspace.
                working = false
                job = nil
                if enabled, revision != sourceRevision, current == self.context {
                    schedule(Date.now.addingTimeInterval(2))
                } else if phase != .active { endLease() }
            }
            do {
                let found: ICloudBackupOwner
                do { found = try await backend.currentOwner() }
                catch {
                    try check(context, tag)
                    identify(error, context)
                    throw error
                }
                try check(context, tag)
                accept(found, context)
                guard enabled else { return }
                uploadFailure = nil
                resetProblems()
                let result = try await ICloudBackupPass.run(library: library, owner: found, scope: context.scope,
                       backend: backend, preferences: preferences, verify: {
                    try self.check(context, tag)
                    guard self.enabled, self.owner == found,
                          self.preferences.consent(context.scope) == found.fingerprint else {
                        throw ICloudBackupFailure.accountChanged
                    }
                }, progress: { date in self.lastConfirmed = max(self.lastConfirmed ?? date, date) },
                   report: { problem in self.problems.append(problem) })
                try check(context, tag)
                lastConfirmed = result.lastConfirmed
                oversized = result.oversized
                unreadable = result.unreadable
                queued = result.wait != nil || revision != sourceRevision
                retryAt = result.wait.map { Date.now.addingTimeInterval($0) }
                if result.wait != nil, revision == sourceRevision { revision = UUID() }
            } catch {
                guard !Task.isCancelled, current == context, tag == identityVersion else { return }
                let failure = (error as? ICloudBackupFailure) ?? .temporarilyUnavailable
                uploadFailure = failure
                queued = enabled
                switch failure {
                case .noAccount, .restricted, .accountChanged, .unconfigured: identify(error, context)
                case .quota, .temporarilyUnavailable: break
                case .retry(let seconds):
                    retryAt = Date.now.addingTimeInterval(TimeInterval(seconds)); revision = UUID()
                default:
                    retryAt = Date.now.addingTimeInterval(60); revision = UUID()
                }
            }
        }
    }

    private func check(_ context: Context, _ tag: UUID) throws {
        try Task.checkCancellation()
        guard current == context, self.context == context, identityVersion == tag else { throw ICloudBackupFailure.accountChanged }
    }

    private func accept(_ found: ICloudBackupOwner, _ context: Context) {
        if let consent = preferences.consent(context.scope), consent != found.fingerprint {
            resetProblems()
            preferences.authorize(nil, scope: context.scope)
            enabled = false
            queued = false
            lastConfirmed = nil
        }
        owner = found
        accountFailure = nil
    }

    private func identify(_ error: Error, _ context: Context) {
        let failure = error as? ICloudBackupFailure ?? .temporarilyUnavailable
        owner = nil
        accountFailure = failure
        if failure == .noAccount || failure == .restricted || failure == .accountChanged {
            resetProblems()
            preferences.authorize(nil, scope: context.scope)
            enabled = false
            queued = false
            lastConfirmed = nil
        }
    }

    private func cancelIdentity() {
        identityVersion = UUID()
        revision = UUID()
        sleeper?.cancel(); sleeper = nil
        probe?.cancel(); probe = nil
        job?.cancel()
        dirtySince = nil; retryAt = nil
        owner = nil
        accountFailure = backend == nil ? .unconfigured : nil
        uploadFailure = nil
        lastConfirmed = nil
        queued = false
        resetProblems()
        endLease()
    }

    private func expireLease() {
        guard lease != .invalid else { return }
        sleeper?.cancel(); sleeper = nil
        job?.cancel()
        endLease()
    }

    private func endLease() {
        guard lease != .invalid else { return }
        UIApplication.shared.endBackgroundTask(lease)
        lease = .invalid
    }
}
