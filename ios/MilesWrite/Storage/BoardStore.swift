import Foundation
import Darwin
import PencilKit
#if DEBUG
import os
#endif

struct BoardStore {
    let url: URL
    var bookID: UUID?
    // Only the local practice document has many lightweight, geometry-only faces.
    // Keep imported files and ordinary documents on their original validation path.
    var practiceLayout = false
    // Only a library notebook whose manifest entry requires a published file sets this.
    var requiresCheckpointOnOpen = false
    #if DEBUG
    // Instance-scoped interruption point. No global state or production fault switch.
    enum WritePoint: Sendable { case checkpoint, journal }
    var beforeWrite: (@Sendable (WritePoint) throws -> Void)?

    // Opt-in per test store. Count complete Data.write calls, including a staged
    // checkpoint that loses the final CAS. Only receipted commits count as saves.
    // No paths, notebook IDs, content or filesystem traffic estimates.
    struct SaveMetrics: Codable, Sendable {
        var checkpoints = 0, journals = 0, reusedInkArchives = 0
        var encodedBytes = 0, writtenBytes = 0, recoveryPointerBytes = 0
        var snapshots = 0
        var mainPreparationMS = 0.0, writerQueueMS = 0.0, writerMS = 0.0, callbackQueueMS = 0.0
    }
    var saveMeter: OSAllocatedUnfairLock<SaveMetrics>?
    #endif
    #if DEBUG && targetEnvironment(simulator)
    var verifiedLocalAudioReadProbe: Recording.Clip.VerifiedLocalReadProbe?
    #endif
    var blockLimit: Int { practiceLayout ? 250_000 : 10_000 }

    var audioFolder: URL { url.appendingPathExtension("audio") }

    // A scheduling hint only: this says nothing about actual references, size,
    // or file integrity. The normal loader still validates the complete board.
    var hasLocalAudioDirectoryHint: Bool {
        guard url.isFileURL, let id = bookID,
              url.lastPathComponent == id.uuidString + ".mwpk" || url.lastPathComponent == "Notebook.mwpk"
        else { return false }
        var path = audioFolder.path
        // A terminal slash would make POSIX follow even a final symlink.
        while path.hasSuffix("/") { path.removeLast() }
        var metadata = stat()
        return Darwin.lstat(path, &metadata) == 0 && metadata.st_mode & S_IFMT == S_IFDIR
    }

    // A bounded redo log is a cumulative suffix, atomically replaced. The UUID
    // binds it to exactly one checkpoint even after a crash between two renames.
    private var journal: URL { url.appendingPathExtension("ink") }

    /// The exact checkpoint and redo log seen by the single board writer.
    /// Do not acknowledge writes to a replaced base or discard a newer suffix.
    struct JournalFiles: Equatable, Sendable {
        let base: BoardFileVersion.File?
        let suffix: BoardFileVersion.File?

        // Use the same inline budget for synchronous opening and the iPad
        // reader seed. Compare the parts without overflowing a combined size.
        var fitsInlineBudget: Bool {
            let limit: UInt64 = 8 * 1024 * 1024
            guard let base, base.size <= limit else { return false }
            return (suffix?.size ?? 0) <= limit - base.size
        }
    }

    struct SaveConflict: Error {}

    // All app-owned writers of an existing board use the same gate. Bound the
    // number of locks independently of library size. Expensive PencilKit/PDF
    // encoding runs outside the lock; pointer publication and CAS do not.
    private static let writerGates = (0..<64).map { _ in NSLock() }

    private func withWriter<T>(_ operation: () throws -> T) rethrows -> T {
        let index = UInt(bitPattern: url.standardizedFileURL.path.hashValue) % UInt(Self.writerGates.count)
        let lock = Self.writerGates[Int(index)]
        lock.lock()
        defer { lock.unlock() }
        return try operation()
    }

    func journalFiles() throws -> JournalFiles {
        try JournalFiles(base: BoardFileVersion.File.optional(url), suffix: BoardFileVersion.File.optional(journal))
    }

    private func requireJournalFiles(_ expected: JournalFiles?) throws {
        if let expected, try journalFiles() != expected { throw SaveConflict() }
    }

    var previousURL: URL { url.appendingPathExtension("previous") }

    // The pre-transaction .previous/.previous.ink pair remains readable. New backups
    // publish both immutable file links as one generation by switching a one-byte slot.
    private var recoveryPointer: URL { previousURL.appendingPathExtension("slot") }
    var hasPrevious: Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: recoveryPointer.path) || fm.fileExists(atPath: previousURL.path)
    }

    private func recoverySlot() throws -> (slot: UInt8, hasTail: Bool)? {
        guard let file = try BoardFileVersion.File.optional(recoveryPointer) else { return nil }
        let attributes = try FileManager.default.attributesOfItem(atPath: recoveryPointer.path)
        guard file.size == 1, attributes[.type] as? FileAttributeType == .typeRegular else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let value = try Data(contentsOf: recoveryPointer)
        guard value.count == 1, let bits = value.first, bits <= 3 else { throw CocoaError(.fileReadCorruptFile) }
        return (bits & 1, (bits & 2) != 0)
    }

    private func recoveryBase(_ slot: UInt8) -> URL {
        previousURL.appendingPathExtension(String(slot))
    }

    private struct RevisionBytes {
        let checkpoint: Data
        // Checkpoint-only legacy/portable files must not depend on an unrelated journal.
        let tail: Result<Data?, Error>
    }

    private func capture(_ base: URL, journal: URL, requiredTail: Bool? = nil) throws -> RevisionBytes {
        let bytes = try Data(contentsOf: base, options: .mappedIfSafe)
        let tail = Result<Data?, Error> {
            if requiredTail == false { return nil }
            do { return try Data(contentsOf: journal, options: .mappedIfSafe) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                if requiredTail == true { throw CocoaError(.fileReadCorruptFile) }
                return nil
            }
        }
        return RevisionBytes(checkpoint: bytes, tail: tail)
    }

    func loadPrevious() throws -> Board {
        let bytes = try withWriter {
            if let published = try recoverySlot() {
                let base = recoveryBase(published.slot)
                return try capture(base, journal: base.appendingPathExtension("ink"), requiredTail: published.hasTail)
            }
            return try capture(previousURL, journal: previousURL.appendingPathExtension("ink"))
        }
        return try replay(bytes)
    }

    func load() throws -> Board {
        let bytes: RevisionBytes? = try withWriter {
            do { return try capture(url, journal: journal) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                // A missing base with surviving data is not a brand new notebook.
                if hasPrevious || FileManager.default.fileExists(atPath: journal.path) {
                    throw CocoaError(.fileReadCorruptFile)
                }
                if requiresCheckpointOnOpen { throw error }
                return nil
            }
        }
        guard let bytes else { return Board() }
        return try replay(bytes)
    }

    private func replay(_ bytes: RevisionBytes) throws -> Board {
        var board = try decodeLocal(bytes.checkpoint)
        if let base = board.baseline, let raw = try bytes.tail.get() {
            let header = Data(base.uuidString.utf8)
            guard raw.count >= header.count,
                  UUID(uuidString: String(decoding: raw.prefix(header.count), as: UTF8.self)) != nil else {
                throw CocoaError(.fileReadCorruptFile)
            }
            guard raw.starts(with: header) else { return board }
            let extra = try decodeLocalRevision(Data(raw.dropFirst(header.count)))
            board.drawing.strokes.append(contentsOf: extra.board.drawing.strokes)
            board.zoom = extra.board.zoom
            board.center = extra.board.center
            if let pages = extra.readingPages {
                try applyReadingPages(pages, to: &board)
            }
            // On reopening, consolidate the recovered suffix before starting another one.
            board.baseline = nil
        }
        return board
    }

    func commitJournal(_ update: JournalUpdate) throws -> JournalFiles {
        #if DEBUG
        saveMeter?.withLock { $0.encodedBytes += update.bytes.count }
        #endif
        return try withWriter {
            try requireJournalFiles(update.expected)
            #if DEBUG
            try beforeWrite?(.journal)
            #endif
            try update.bytes.write(to: journal, options: [.atomic, .completeFileProtectionUnlessOpen])
            #if DEBUG
            saveMeter?.withLock { $0.writtenBytes += update.bytes.count }
            #endif
            let files = try journalFiles()
            #if DEBUG
            saveMeter?.withLock { $0.journals += 1 }
            #endif
            return files
        }
    }

    static func install(_ checkpoint: SyncCheckpoint, stagingIn folder: URL? = nil,
                        exchangeIndex: (URL) throws -> Void = { _ in }, didPublish: () -> Void) throws {
        _ = try checkpoint.target.publishCheckpoint(checkpoint.bytes, expected: checkpoint.replacing,
            stagingIn: folder, exchangeIndex: exchangeIndex, didPublish: didPublish)
    }

    /// The staged checkpoint and its attachments remain private until the
    /// exclusive links and the caller's atomic shelf write both succeed.
    func publishRecoveryCopy<T>(_ board: Board, clipDigests: Set<String>, commitIndex: () throws -> T) throws -> T {
        let directory = url.deletingLastPathComponent()
        let fm = FileManager.default
        let staging = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                 appropriateFor: directory, create: true)
        defer { try? fm.removeItem(at: staging) } // only our system-created transaction directory
        let staged = BoardStore(url: staging.appending(path: url.lastPathComponent), bookID: bookID)
        _ = try staged.writeRevision(board, sharePDF: UserDefaults.standard.bool(forKey: "shareLocalPDF"),
                                     expected: nil, sharedRoot: assetFolder)
        return try publishFreshRecovery(from: staged, clipDigests: clipDigests, commitIndex: commitIndex)
    }

    var journalStamp: String {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: journal.path) else { return "" }
        let inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        let date = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(inode)-\(date)"
    }

    @discardableResult
    func save(_ board: Board, sharePDF: Bool = UserDefaults.standard.bool(forKey: "shareLocalPDF"),
              expected: JournalFiles? = nil) throws -> UUID {
        try saveRevision(board, sharePDF: sharePDF, expected: expected).checkpoint
    }

    func saveRevision(_ board: Board, sharePDF: Bool = UserDefaults.standard.bool(forKey: "shareLocalPDF"),
                      expected: JournalFiles? = nil) throws -> (checkpoint: UUID, files: JournalFiles) {
        try writeRevision(board, sharePDF: sharePDF, expected: expected, sharedRoot: assetFolder)
    }

    /// Recovery can build a complete checkpoint in system-owned staging while
    /// retaining exactly the same workspace-scoped shared-PDF semantics.
    private func writeRevision(_ board: Board, sharePDF: Bool, expected: JournalFiles?,
                               sharedRoot: URL) throws -> (checkpoint: UUID, files: JournalFiles) {
        guard Board.magnification.contains(board.zoom), abs(board.center.x) < 1e8,
              abs(board.center.y) < 1e8, board.blocks.count <= blockLimit, board.blocks.allSatisfy(\.valid),
              board.tools.valid else { throw CocoaError(.fileWriteUnknown) }
        try requireJournalFiles(expected)
        let base = UUID()
        let opening = PagedOpening.enabled && bookID != nil && !practiceLayout
            ? try? PagedOpening.capture(board) : nil
        let data = try encodeCheckpoint(board, baseline: base,
                                        shared: sharePDF && bookID != nil && !practiceLayout ? sharedRoot : nil, opening: opening)
        #if DEBUG
        saveMeter?.withLock { $0.encodedBytes += data.count }
        try beforeWrite?(.checkpoint)
        #endif
        let files = try publishCheckpoint(data, expected: expected)
        if opening != nil { PagedOpening.remember(store: self, checkpoint: base, files: files) }
        return (base, files)
    }

    /// One commit point for editor checkpoints and remote merges. The captured
    /// receipt belongs to these bytes, not to a later, independently installed file.
    private func publishCheckpoint(_ bytes: Data, expected: JournalFiles?, stagingIn folder: URL? = nil,
                                   exchangeIndex: (URL) throws -> Void = { _ in },
                                   didPublish: () -> Void = {}) throws -> JournalFiles {
        let fm = FileManager.default
        let parent = url.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        // Keep large byte writes outside the short reader/writer gate. A killed
        // process can leave a temporary replacement, never a half-visible board.
        // A sync rename already owns a same-volume directory for its proposed
        // index. Prepare even a small body there before exposing the new name.
        var stagingDirectory: URL?, stagedFile: URL?
        defer { if let stagingDirectory { try? fm.removeItem(at: stagingDirectory) } }
        if folder != nil || bytes.count >= 1_048_576 {
            let directory = try folder ?? fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                 appropriateFor: parent, create: true)
            if folder == nil { stagingDirectory = directory }
            let file = directory.appendingPathComponent("checkpoint")
            try bytes.write(to: file, options: [.withoutOverwriting, .completeFileProtectionUnlessOpen])
            #if DEBUG
            saveMeter?.withLock { $0.writtenBytes += bytes.count }
            #endif
            stagedFile = file
        }
        return try withWriter {
            // No waiting for the writer or writing checkpoint bytes while the
            // proposed title is live. Preserve the final CAS and rollback.
            if let stagedFile, folder != nil { try exchangeIndex(stagedFile) }
            let before = try journalFiles()
            if let expected, expected != before { throw SaveConflict() }
            let predecessor = try before.base.map { _ in try stagePredecessor(hasJournal: before.suffix != nil) }
            defer {
                if let predecessor { try? fm.removeItem(at: predecessor.pointer) }
            }
            if let stagedFile {
                // Both paths are on the same volume. rename(2) replaces the
                // name atomically, including the first save with no destination.
                guard Darwin.rename(stagedFile.path, url.path) == 0 else {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
            } else {
                try bytes.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
                #if DEBUG
                saveMeter?.withLock { $0.writtenBytes += bytes.count }
                #endif
            }
            didPublish()
            if let predecessor {
                // Only advance rollback history after the live checkpoint commits.
                // If stopped between the two renames, both the new checkpoint and
                // the older published recovery pair remain whole and readable.
                if Darwin.rename(predecessor.pointer.path, recoveryPointer.path) == 0 {
                    try? unlinkRecoveryFile(predecessor.retired.appendingPathExtension("ink"))
                    try? unlinkRecoveryFile(predecessor.retired)
                }
            }
            // An old journal that survives process termination cannot apply to
            // the new checkpoint UUID (or to a standalone remote snapshot).
            if before.suffix != nil { try? FileManager.default.removeItem(at: journal) }
            let files = try journalFiles()
            #if DEBUG
            saveMeter?.withLock { $0.checkpoints += 1 }
            #endif
            return files
        }
    }

    private func unlinkRecoveryFile(_ item: URL) throws {
        let fm = FileManager.default
        do {
            let attributes = try fm.attributesOfItem(atPath: item.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else {
                throw CocoaError(.fileWriteUnknown)
            }
            try fm.removeItem(at: item)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile { }
    }

    private func stagePredecessor(hasJournal: Bool) throws -> (pointer: URL, retired: URL) {
        let fm = FileManager.default
        let old = try recoverySlot()
        let slot: UInt8 = old?.slot == 0 ? 1 : 0
        let base = recoveryBase(slot), tail = base.appendingPathExtension("ink")
        // Before publication only the inactive slot is touched. Even if staging
        // succeeds and installing the new checkpoint fails, the published pair
        // remains the recovery version. Use a bounded staging filename.
        try unlinkRecoveryFile(base)
        try unlinkRecoveryFile(tail)
        func linkFile(_ source: URL, _ destination: URL) throws {
            let attributes = try fm.attributesOfItem(atPath: source.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try fm.linkItem(at: source, to: destination)
        }
        try linkFile(url, base)
        if hasJournal { try linkFile(journal, tail) }
        let pointer = recoveryPointer.appendingPathExtension("stage")
        try unlinkRecoveryFile(pointer)
        try Data([slot | (hasJournal ? 2 : 0)]).write(to: pointer, options: [.atomic, .completeFileProtectionUnlessOpen])
        #if DEBUG
        saveMeter?.withLock { $0.recoveryPointerBytes += 1 }
        #endif
        return (pointer, old.map { recoveryBase($0.slot) } ?? previousURL)
    }

    // Automatic history shares immutable audio blobs with its own notebook.
    // Manual, sync and conflict snapshots keep separate retention policies.
    func archiveAutosave(now: Date = Date(), expected: JournalFiles? = nil) throws {
        guard let bookID else { return }
        let folder = url.deletingLastPathComponent().appending(path: "History").appending(path: bookID.uuidString)
        let fm = FileManager.default
        let destination = try Library.openHistoryDirectory(folder)
        defer { _ = Darwin.close(destination) }
        // Only regular files in the held directory can postpone a new snapshot
        // or consume a retention slot. A link or directory may look like one.
        func regularSize(_ name: String) throws -> Int? {
            var info = stat()
            guard Darwin.fstatat(destination, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                if errno == ENOENT { return nil }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            return info.st_mode & S_IFMT == S_IFREG ? Int(info.st_size) : nil
        }
        let names = try fm.contentsOfDirectory(atPath: folder.path)
        try Library.recheckHistoryDirectory(folder, descriptor: destination)
        let time = Int64(now.timeIntervalSince1970 * 1000)
        var old: [(name: String, stamp: Int64)] = []
        for name in names where name.hasSuffix(".mwpk") {
            let fields = name.dropLast(5).split(separator: "_", omittingEmptySubsequences: false)
            guard fields.count == 3, fields[1] == "auto", let stamp = Int64(fields[0]), stamp >= 0,
                  String(stamp) == fields[0], UUID(uuidString: String(fields[2])) != nil else { continue }
            // Avoid sorting or statting the whole directory on throttled saves.
            if time >= stamp, time - stamp < 300_000, try regularSize(name) != nil { return }
            old.append((name, stamp))
        }
        let target = "\(time)_auto_\(UUID().uuidString).mwpk"
        // A delayed history callback must not label a newer checkpoint (or
        // only its base when it now has ink in the journal) as this revision.
        try withWriter {
            let current = try journalFiles()
            guard current.base != nil, current.suffix == nil,
                  expected == nil || expected == current else { throw SaveConflict() }
            try Library.recheckHistoryDirectory(folder, descriptor: destination)
            guard Darwin.linkat(AT_FDCWD, url.path, destination, target, 0) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
        // Use the same directory for accounting and expiry. A replacement at
        // the original path must never receive a link or lose one of its files.
        guard let size = try regularSize(target) else { throw CocoaError(.fileReadNoPermission) }
        var remaining = 256 * 1024 * 1024 - size
        var kept = 1
        for item in old.sorted(by: { $0.stamp > $1.stamp }) {
            guard let bytes = try regularSize(item.name) else { continue }
            if kept >= 12 || bytes > remaining {
                remaining = -1 // Keep only the newest consecutive versions.
                try Library.recheckHistoryDirectory(folder, descriptor: destination)
                _ = Darwin.unlinkat(destination, item.name, 0)
            } else {
                remaining -= bytes
                kept += 1
            }
        }
    }
}
