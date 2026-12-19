import CloudKit
import Foundation

/// Foreground-only, latest-head transfer. No global cloud account, live writer or backup subscription.
enum MirrorFailure: Error, Equatable { case conflict, invalid, tooLarge, unavailable }

struct MirrorHead: Identifiable, Equatable, Sendable {
    let id: UUID
    let name: String
    let hash: String
    let bytes: Int
    let tag: String
    let date: Date
}

struct MirrorScope: Sendable {
    let owner: ICloudBackupOwner
    let workspace: String
    // Only opaque, well-formed names reach disk or CloudKit.
    init(owner: ICloudBackupOwner, workspace: String) throws {
        guard ICloudBackupSnapshot.name(workspace), !owner.id.isEmpty,
              owner.id != CKCurrentUserDefaultName else { throw MirrorFailure.unavailable }
        self.owner = owner
        self.workspace = workspace
    }
    var fingerprint: String {
        ICloudBackupSnapshot.digest(Data(("mirror-v1/" + owner.fingerprint + "/" + workspace).utf8))
    }
    var zone: CKRecordZone.ID { .init(zoneName: "mirror-v1-" + fingerprint, ownerName: owner.id) }
}

/// A scoped local receipt contains no title, archive, notebook text or raw account identifier.
/// A missing receipt never authorizes an overwrite; a known but deleted head is not resurrected.
struct MirrorReceipt: Codable {
    let version: Int
    let scope: String
    let book: UUID
    let tag: String

    static func allow(previous: String?, remote: String?) -> Bool { previous == remote }

    /// A server acknowledgement can outlive a crash before the receipt write.
    /// Re-check identity before adopting the remote tag. Never re-upload a match.
    static func reconcile(_ remote: MirrorHead?, previous: String?, snapshot: ICloudBackupSnapshot,
                          isolation: isolated (any Actor)? = #isolation,
                          verify: () async throws -> Void, persist: (MirrorHead) throws -> Void) async throws -> Bool {
        if let remote, remote.id == snapshot.book, remote.hash == snapshot.digest,
           remote.name == snapshot.title, remote.bytes == snapshot.data.count {
            try await verify()
            try persist(remote)
            return true
        }
        guard allow(previous: previous, remote: remote?.tag) else { throw MirrorFailure.conflict }
        return false
    }

    static func requireCurrent(_ wanted: MirrorHead, latest: MirrorHead?) throws {
        guard latest == wanted else { throw MirrorFailure.conflict }
    }

    static func file(for scope: MirrorScope, book: UUID) throws -> URL {
        var root = URL.applicationSupportDirectory.appendingPathComponent("NotebookMirrorReceipts", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        return root.appendingPathComponent(ICloudBackupSnapshot.digest(Data((scope.fingerprint + "/" + book.uuidString).utf8)))
    }
    static func read(_ scope: MirrorScope, book: UUID) throws -> String? {
        let url = try file(for: scope, book: book)
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        let value = try JSONDecoder().decode(Self.self, from: data)
        guard value.version == 1, value.scope == scope.fingerprint,
              value.book == book, !value.tag.isEmpty else { throw MirrorFailure.invalid }
        return value.tag
    }
    static func save(_ scope: MirrorScope, head: MirrorHead) throws {
        try JSONEncoder().encode(Self(version: 1, scope: scope.fingerprint, book: head.id, tag: head.tag))
            .write(to: file(for: scope, book: head.id), options: [.atomic, .completeFileProtection])
    }
}

actor NotebookMirror {
    typealias Lease = @MainActor @Sendable () throws -> Void
    static let identifier = "iCloud.bar.miles.MilesWrite"
    static var configured: Bool {
        Bundle.main.object(forInfoDictionaryKey: "GoodnotebilityMirrorContainer") as? String == identifier
    }
    static let limit = 32 * 1024 * 1024
    private let identity = CloudKitBackupStore(identifier: NotebookMirror.identifier)
    private lazy var database = CKContainer(identifier: Self.identifier).privateCloudDatabase
    private let type = "NotebookMirrorHeadV1"
    private let fields = ["format", "title", "digest", "bytes"]

    func open(workspace: String, lease: Lease) async throws -> MirrorScope {
        guard Self.configured else { throw MirrorFailure.unavailable }
        try await lease()
        let owner = try await identity.currentOwner()
        try await lease()
        return try MirrorScope(owner: owner, workspace: workspace)
    }

    private func verify(_ scope: MirrorScope, _ lease: Lease) async throws {
        guard Self.configured else { throw MirrorFailure.unavailable }
        try await lease()
        guard try await identity.currentOwner() == scope.owner else { throw MirrorFailure.unavailable }
        try Task.checkCancellation()
        try await lease()
    }

    private func head(_ record: CKRecord, scope: MirrorScope) throws -> MirrorHead {
        guard record.recordType == type, record.recordID.zoneID == scope.zone,
              let book = UUID(uuidString: record.recordID.recordName), book.uuidString == record.recordID.recordName,
              let date = record.modificationDate, let tag = record.recordChangeTag, !tag.isEmpty,
              (record["format"] as? NSNumber)?.intValue == 1,
              let title = record["title"] as? String, title.count <= 100,
              let hash = record["digest"] as? String, ICloudBackupSnapshot.name(hash),
              let size = (record["bytes"] as? NSNumber)?.intValue, (1...Self.limit).contains(size)
        else { throw MirrorFailure.invalid }
        return MirrorHead(id: book, name: title, hash: hash, bytes: size, tag: tag, date: date)
    }

    // Fetch only metadata unless explicitly receiving one selected head.
    private func load(_ id: CKRecord.ID, includeAsset: Bool = false) async throws -> CKRecord? {
        let result = try await database.records(for: [id], desiredKeys: includeAsset ? fields + ["archive"] : fields)
        guard let value = result[id] else { throw MirrorFailure.invalid }
        switch value {
        case .success(let record): return record
        case .failure(let error) where (error as? CKError)?.code == .unknownItem: return nil
        case .failure(let error): throw error
        }
    }

    func list(_ scope: MirrorScope, lease: Lease) async throws -> [MirrorHead] {
        var token: CKServerChangeToken?
        var found: [UUID: MirrorHead] = [:]
        for _ in 0..<64 {
            try await verify(scope, lease)
            do {
                let page = try await database.recordZoneChanges(inZoneWith: scope.zone, since: token,
                                                                desiredKeys: fields, resultsLimit: 100)
                for (_, change) in page.modificationResultsByID {
                    let record = try change.get().record
                    guard record.recordType == type else { continue }
                    let item = try head(record, scope: scope)
                    found[item.id] = item
                }
                for deleted in page.deletions where deleted.recordID.zoneID == scope.zone {
                    if let book = UUID(uuidString: deleted.recordID.recordName) { found[book] = nil }
                }
                guard found.count <= 100 else { throw MirrorFailure.tooLarge }
                if !page.moreComing {
                    try await verify(scope, lease)
                    return found.values.sorted { $0.date > $1.date }
                }
                token = page.changeToken
            } catch let error as CKError where token == nil && error.code == .zoneNotFound {
                try await verify(scope, lease)
                return []
            }
        }
        throw MirrorFailure.tooLarge // Never return a partial list as complete.
    }

    func publish(_ book: Notebook, scope: MirrorScope, lease: Lease) async throws {
        try await verify(scope, lease)
        guard let stamp = try ICloudBackupSnapshot.stamp(book) else { throw MirrorFailure.invalid }
        guard stamp.checkpoint.bytes <= UInt64(Self.limit), (stamp.journal?.bytes ?? 0) <= UInt64(Self.limit)
        else { throw MirrorFailure.tooLarge }
        let snap = try ICloudBackupSnapshot.fromDisk(book, stamp: stamp)
        guard (1...Self.limit).contains(snap.data.count) else { throw MirrorFailure.tooLarge }
        let previous = try MirrorReceipt.read(scope, book: book.id)
        try await verify(scope, lease)
        do { _ = try await database.recordZone(for: scope.zone) }
        catch let error as CKError where error.code == .zoneNotFound || error.code == .unknownItem {
            guard previous == nil else { throw MirrorFailure.conflict }
            try await verify(scope, lease)
            _ = try await database.save(CKRecordZone(zoneID: scope.zone))
        }
        let id = CKRecord.ID(recordName: book.id.uuidString, zoneID: scope.zone)
        let existing = try await load(id)
        let remote = try existing.map { try head($0, scope: scope) }
        if try await MirrorReceipt.reconcile(remote, previous: previous, snapshot: snap,
            verify: { try await self.verify(scope, lease) },
            persist: { try MirrorReceipt.save(scope, head: $0) }) { return }
        let record = existing ?? CKRecord(recordType: type, recordID: id)
        record["format"] = NSNumber(value: 1)
        record["title"] = snap.title as NSString
        record["digest"] = snap.digest as NSString
        record["bytes"] = NSNumber(value: snap.data.count)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try snap.data.write(to: file, options: [.withoutOverwriting, .completeFileProtection])
        defer { try? FileManager.default.removeItem(at: file) }
        record["archive"] = CKAsset(fileURL: file)
        try await verify(scope, lease)
        guard try ICloudBackupSnapshot.stamp(book) == stamp else { throw MirrorFailure.conflict }
        let result = try await database.modifyRecords(saving: [record], deleting: [],
                                                      savePolicy: .ifServerRecordUnchanged, atomically: true)
        guard let value = result.saveResults[id] else { throw MirrorFailure.invalid }
        let saved = try head(value.get(), scope: scope)
        guard saved.id == book.id, saved.hash == snap.digest, saved.name == snap.title,
              saved.bytes == snap.data.count else { throw MirrorFailure.invalid }
        try await verify(scope, lease)
        try MirrorReceipt.save(scope, head: saved)
    }

    // The package exists only in private memory while the receiver reviews its provenance.
    // No staged content is searchable, exported, cached in the library or installed automatically.
    func stage(_ wanted: MirrorHead, scope: MirrorScope, lease: Lease) async throws -> Board {
        try await verify(scope, lease)
        let id = CKRecord.ID(recordName: wanted.id.uuidString, zoneID: scope.zone)
        guard let record = try await load(id, includeAsset: true), try head(record, scope: scope) == wanted,
              let file = (record["archive"] as? CKAsset)?.fileURL else { throw MirrorFailure.conflict }
        let attrs = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard attrs.isRegularFile == true, attrs.isSymbolicLink != true, attrs.fileSize == wanted.bytes
        else { throw MirrorFailure.invalid }
        let reader = try FileHandle(forReadingFrom: file)
        defer { try? reader.close() }
        var data = Data()
        while data.count < wanted.bytes {
            try Task.checkCancellation()
            guard let chunk = try reader.read(upToCount: min(1 << 20, wanted.bytes - data.count)),
                  !chunk.isEmpty else { throw MirrorFailure.invalid }
            data.append(chunk)
        }
        guard (try reader.read(upToCount: 1))?.isEmpty != false,
              ICloudBackupSnapshot.digest(data) == wanted.hash else { throw MirrorFailure.invalid }
        let board = try BoardStore.readBackup(data)
        try await verify(scope, lease)
        return board
    }

    func confirm(_ wanted: MirrorHead, scope: MirrorScope, lease: Lease) async throws {
        try await verify(scope, lease)
        let id = CKRecord.ID(recordName: wanted.id.uuidString, zoneID: scope.zone)
        let latest = try await load(id)
        try MirrorReceipt.requireCurrent(wanted, latest: try latest.map { try head($0, scope: scope) })
        try await verify(scope, lease)
    }
}
