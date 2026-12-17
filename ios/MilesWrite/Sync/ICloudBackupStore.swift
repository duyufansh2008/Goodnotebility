import CloudKit
import CryptoKit
import Foundation

struct ICloudBackupOwner: Equatable, Sendable {
    let id: String
    var fingerprint: String { ICloudBackupSnapshot.digest(Data(id.utf8)) }
}

enum ICloudBackupFailure: Error, Equatable {
    case unconfigured, noAccount, restricted, temporarilyUnavailable, accountChanged
    case offline, quota, tooLarge, localChanged, invalid, retry(Int)
}

struct ICloudBackupEntry: Identifiable, Equatable, Sendable {
    let id: String
    let book: UUID
    let title: String
    let date: Date
    let digest: String
    let bytes: Int
}

struct ICloudBackupSnapshot: Sendable {
    // Product limit to bound one in-memory archive; manual Files exports retain their existing limit.
    static let limit = 128 * 1024 * 1024
    let book: UUID
    let title: String
    let stamp: Stamp
    let data: Data
    let digest: String
    // The title is part of the revision identity, separate from the hash of the archive bytes.
    var id: String { Self.digest(Data((book.uuidString + "\n" + digest + "\n" + title).utf8)) }

    struct Stamp: Codable, Equatable, Sendable {
        struct Part: Codable, Equatable, Sendable {
            let inode: UInt64
            let bytes: UInt64
            let date: Date
        }
        let checkpoint: Part
        let journal: Part?
        let title: String
    }

    static func stamp(_ book: Notebook) throws -> Stamp? {
        func part(_ url: URL) throws -> Stamp.Part? {
            let a: [FileAttributeKey: Any]
            do { a = try FileManager.default.attributesOfItem(atPath: url.path) }
            catch CocoaError.fileReadNoSuchFile { return nil }
            catch CocoaError.fileNoSuchFile { return nil }
            guard a[.type] as? FileAttributeType == .typeRegular,
                  let n = a[.systemFileNumber] as? NSNumber, let size = a[.size] as? NSNumber,
                  let date = a[.modificationDate] as? Date else { throw ICloudBackupFailure.invalid }
            return .init(inode: n.uint64Value, bytes: size.uint64Value, date: date)
        }
        let file = book.store.url
        guard let checkpoint = try part(file) else { return nil }
        return try Stamp(checkpoint: checkpoint, journal: part(file.appendingPathExtension("ink")),
                         title: String(book.name.prefix(100)))
    }

    static func fromDisk(_ book: Notebook, stamp: Stamp) throws -> Self {
        try Task.checkCancellation()
        guard stamp.checkpoint.bytes <= UInt64(limit), (stamp.journal?.bytes ?? 0) <= UInt64(limit) else { throw ICloudBackupFailure.tooLarge }
        guard try Self.stamp(book) == stamp else { throw ICloudBackupFailure.localChanged }
        let board = try book.store.load()
        guard try Self.stamp(book) == stamp else { throw ICloudBackupFailure.localChanged }
        // Sidecars do not count toward the checkpoint length. Reject over-budget media
        // before materializing another full encoded copy in memory.
        var remaining = limit
        func charge(_ count: Int) throws {
            guard count <= remaining else { throw ICloudBackupFailure.tooLarge }
            remaining -= count
        }
        for block in board.blocks {
            try Task.checkCancellation()
            try charge(block.data?.count ?? 0)
            try charge(block.thumbnail?.count ?? 0)
            try charge(block.milesPaper?.count ?? 0)
            for clip in block.recording?.clips ?? [] { try charge(clip.audio.count) }
            for preview in block.webPages ?? [] { try charge(preview.image.count) }
            if let ink = block.pageInk { for value in ink.values { try charge(value.count) } }
            if let ink = block.documentInk { for value in ink.values { try charge(value.count) } }
        }
        let data = try BoardStore.encode(board)
        guard data.count <= limit else { throw ICloudBackupFailure.tooLarge }
        _ = try BoardStore.readBackup(data)
        try Task.checkCancellation()
        guard try Self.stamp(book) == stamp else { throw ICloudBackupFailure.localChanged }
        return Self(book: book.id, title: stamp.title, stamp: stamp, data: data, digest: digest(data))
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func name(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

protocol ICloudBackupBackend: Sendable {
    func currentOwner() async throws -> ICloudBackupOwner
    func upload(_ snapshot: ICloudBackupSnapshot, owner: ICloudBackupOwner, scope: String) async throws -> Date
    func list(owner: ICloudBackupOwner, scope: String) async throws -> [ICloudBackupEntry]
    func load(_ entry: ICloudBackupEntry, owner: ICloudBackupOwner, scope: String) async throws -> Board
}

actor CloudKitBackupStore: ICloudBackupBackend {
    private let identifier: String
    private lazy var container = CKContainer(identifier: identifier)
    private var db: CKDatabase { container.privateCloudDatabase }
    private let fields = ["book", "title", "digest", "bytes"]
    private let type = "NotebookBackupV1"

    init(identifier: String) { self.identifier = identifier }

    static func configured(_ bundle: Bundle = .main) -> CloudKitBackupStore? {
        guard let id = bundle.object(forInfoDictionaryKey: "GoodnotebilityBackupContainer") as? String,
              id == "iCloud.bar.miles.MilesWrite" else { return nil }
        return CloudKitBackupStore(identifier: id)
    }

    func currentOwner() async throws -> ICloudBackupOwner {
        try await translate {
            switch try await self.container.accountStatus() {
            case .available: break
            case .noAccount: throw ICloudBackupFailure.noAccount
            case .restricted: throw ICloudBackupFailure.restricted
            case .temporarilyUnavailable, .couldNotDetermine: throw ICloudBackupFailure.temporarilyUnavailable
            @unknown default: throw ICloudBackupFailure.temporarilyUnavailable
            }
            let record: CKRecord.ID = try await withCheckedThrowingContinuation { continuation in
                self.container.fetchUserRecordID { record, error in
                    if let error { continuation.resume(throwing: error) }
                    else if let record { continuation.resume(returning: record) }
                    else { continuation.resume(throwing: ICloudBackupFailure.temporarilyUnavailable) }
                }
            }
            try Task.checkCancellation()
            guard !record.recordName.isEmpty, record.recordName != CKCurrentUserDefaultName else {
                throw ICloudBackupFailure.temporarilyUnavailable
            }
            return ICloudBackupOwner(id: record.recordName)
        }
    }

    private func zone(_ owner: ICloudBackupOwner, _ scope: String) -> CKRecordZone.ID {
        // An explicit owner ID is essential: CKCurrentUserDefaultName could
        // resolve to a different user if the system account changes during an operation.
        CKRecordZone.ID(zoneName: "notebooks-v1-" + ICloudBackupSnapshot.digest(Data(scope.utf8)), ownerName: owner.id)
    }

    private func verify(_ owner: ICloudBackupOwner) async throws {
        guard try await currentOwner() == owner else { throw ICloudBackupFailure.accountChanged }
        try Task.checkCancellation()
    }

    func upload(_ snapshot: ICloudBackupSnapshot, owner: ICloudBackupOwner, scope: String) async throws -> Date {
        try await translate {
            try await self.verify(owner)
            let zoneID = self.zone(owner, scope)
            do { _ = try await self.db.recordZone(for: zoneID) }
            catch let error as CKError where error.code == .zoneNotFound || error.code == .unknownItem {
                try Task.checkCancellation()
                _ = try await self.db.save(CKRecordZone(zoneID: zoneID))
            }

            let id = CKRecord.ID(recordName: snapshot.id, zoneID: zoneID)
            // Avoid re-uploading after app death or an ambiguous acknowledgement.
            let existing = try await self.db.records(for: [id], desiredKeys: self.fields)
            if let result = existing[id] {
                switch result {
                case .success(let record):
                    try await self.verify(owner)
                    return try self.confirm(record, snapshot: snapshot)
                case .failure(let error) where (error as? CKError)?.code == .unknownItem: break
                case .failure(let error): throw error
                }
            }
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: root) }
            let file = root.appendingPathComponent("snapshot.mwpk")
            try snapshot.data.write(to: file, options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication])
            try await self.verify(owner)
            let record = CKRecord(recordType: self.type, recordID: id)
            record["book"] = snapshot.book.uuidString as NSString
            record["title"] = snapshot.title as NSString
            record["bytes"] = NSNumber(value: snapshot.data.count)
            record["digest"] = snapshot.digest as NSString
            record["archive"] = CKAsset(fileURL: file)
            let saved: CKRecord
            do { saved = try await self.db.save(record) }
            catch let error as CKError where error.code == .serverRecordChanged {
                guard let result = try await self.db.records(for: [id], desiredKeys: self.fields)[id] else {
                    throw ICloudBackupFailure.invalid
                }
                saved = try result.get()
            }
            try await self.verify(owner)
            return try self.confirm(saved, snapshot: snapshot)
        }
    }

    func list(owner: ICloudBackupOwner, scope: String) async throws -> [ICloudBackupEntry] {
        try await translate {
            try await self.verify(owner)
            let zoneID = self.zone(owner, scope)
            var token: CKServerChangeToken?
            var entries: [CKRecord.ID: ICloudBackupEntry] = [:]
            repeat {
                try Task.checkCancellation()
                let result: (modificationResultsByID: [CKRecord.ID: Result<CKDatabase.RecordZoneChange.Modification, any Error>],
                             deletions: [CKDatabase.RecordZoneChange.Deletion], changeToken: CKServerChangeToken, moreComing: Bool)
                do {
                    result = try await self.db.recordZoneChanges(inZoneWith: zoneID, since: token, desiredKeys: self.fields, resultsLimit: 250)
                } catch let error as CKError where token == nil && error.code == .zoneNotFound {
                    try await self.verify(owner)
                    return []
                }
                for deletion in result.deletions { entries[deletion.recordID] = nil }
                for (id, change) in result.modificationResultsByID {
                    let record = try change.get().record
                    if record.recordType == self.type { entries[id] = try self.entry(record) }
                }
                token = result.changeToken
                if !result.moreComing { break }
            } while true
            try await self.verify(owner)
            return entries.values.sorted { $0.date > $1.date }
        }
    }

    func load(_ entry: ICloudBackupEntry, owner: ICloudBackupOwner, scope: String) async throws -> Board {
        try await translate {
            try await self.verify(owner)
            let id = CKRecord.ID(recordName: entry.id, zoneID: self.zone(owner, scope))
            let record = try await self.db.record(for: id)
            guard try self.entry(record) == entry, let url = (record["archive"] as? CKAsset)?.fileURL else {
                throw ICloudBackupFailure.invalid
            }
            let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true, info.fileSize == entry.bytes else {
                throw ICloudBackupFailure.invalid
            }
            let data = try Data(contentsOf: url)
            guard data.count == entry.bytes, ICloudBackupSnapshot.digest(data) == entry.digest else {
                throw ICloudBackupFailure.invalid
            }
            let board = try BoardStore.readBackup(data)
            try await self.verify(owner)
            return board
        }
    }

    private func confirm(_ record: CKRecord, snapshot: ICloudBackupSnapshot) throws -> Date {
        let observed = try entry(record)
        guard observed.id == snapshot.id, observed.book == snapshot.book, observed.digest == snapshot.digest,
              observed.title == snapshot.title, observed.bytes == snapshot.data.count else { throw ICloudBackupFailure.invalid }
        return observed.date
    }

    private func entry(_ record: CKRecord) throws -> ICloudBackupEntry {
        guard record.recordType == type, ICloudBackupSnapshot.name(record.recordID.recordName),
              let raw = record["book"] as? String, let book = UUID(uuidString: raw),
              let title = record["title"] as? String, title.count <= 100,
              let hash = record["digest"] as? String, ICloudBackupSnapshot.name(hash),
              let size = (record["bytes"] as? NSNumber)?.intValue, (1...ICloudBackupSnapshot.limit).contains(size),
              let date = record.modificationDate, record.recordChangeTag != nil else { throw ICloudBackupFailure.invalid }
        return ICloudBackupEntry(id: record.recordID.recordName, book: book, title: title, date: date, digest: hash, bytes: size)
    }

    private func translate<T: Sendable>(_ operation: () async throws -> T) async throws -> T {
        do { return try await operation() }
        catch let error as CKError {
            switch error.code {
            case .networkUnavailable, .networkFailure: throw ICloudBackupFailure.offline
            case .quotaExceeded: throw ICloudBackupFailure.quota
            case .notAuthenticated: throw ICloudBackupFailure.noAccount
            case .permissionFailure, .managedAccountRestricted: throw ICloudBackupFailure.restricted
            case .badContainer, .missingEntitlement: throw ICloudBackupFailure.unconfigured
            case .accountTemporarilyUnavailable: throw ICloudBackupFailure.temporarilyUnavailable
            case .requestRateLimited, .serviceUnavailable, .zoneBusy:
                let retry = error.retryAfterSeconds ?? 60
                throw ICloudBackupFailure.retry(retry.isFinite ? Int(min(3600, max(30, retry))) : 60)
            default: throw error
            }
        }
    }
}
