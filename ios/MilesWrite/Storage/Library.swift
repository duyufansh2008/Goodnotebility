import Combine
import Foundation
import CryptoKit
import Darwin
import PencilKit

struct Notebook: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var filename: String
    var archived = false
    var waitingForName: Bool? = nil
    var category: String? = nil
    var notabilitySource: String? = nil
    // Never honor a path supplied by the decoded index.
    var directory: URL = .applicationSupportDirectory
    private enum CodingKeys: String, CodingKey { case id, name, filename, archived, waitingForName, category, notabilitySource }
    var store: BoardStore {
        // UUID notebooks are written before they enter the library. Only the
        // legacy default is allowed to be indexed before its first write.
        BoardStore(url: directory.appending(path: filename), bookID: id,
                   requiresCheckpointOnOpen: filename == id.uuidString + ".mwpk")
    }
}

// Directory-bound index access. Reads never bootstrap missing workspaces;
// only activation can create the first entry after ruling out orphaned data.
private struct NotebookIndex {
    let directory: URL
    var url: URL { directory.appending(path: "Library.json") }

    @MainActor func open() throws -> [Notebook] {
        var next: [Notebook]
        do {
            next = try read()
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            // The original single-notebook installation can have Notebook.mwpk
            // and no index. UUID-named notes/history indicate a real library,
            // not a fresh install. Do not invent new IDs or overwrite that
            // workspace's only index path before it can be recovered.
            try requireFreshWorkspace()
            let first = Notebook(id: UUID(), name: String(localized: "画板") + " 1",
                                 filename: "Notebook.mwpk",
                                 waitingForName: !FileManager.default.fileExists(atPath: directory.appending(path: "Notebook.mwpk").path),
                                 directory: directory)
            next = [first]
            try write(next)
        }
        return next
    }

    private func requireFreshWorkspace() throws {
        let contents: [URL]
        do {
            contents = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return
        }
        for file in contents {
            let name = file.lastPathComponent
            let parts = name.split(separator: ".", omittingEmptySubsequences: false)
            if name == "History" ||
                (parts.count >= 2 && parts[1] == "mwpk" && UUID(uuidString: String(parts[0])) != nil) {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
    }

    func read() throws -> [Notebook] {
        let data = try Data(contentsOf: url)
        var result = try JSONDecoder().decode([Notebook].self, from: data)
        guard Set(result.map(\.id)).count == result.count,
              Set(result.map(\.filename)).count == result.count,
              result.allSatisfy({ $0.filename == "Notebook.mwpk" || $0.filename == $0.id.uuidString + ".mwpk" })
        else { throw CocoaError(.fileReadCorruptFile) }
        for i in result.indices { result[i].directory = directory }
        return result
    }

    @MainActor func write(_ next: [Notebook]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
    }
}

struct RecordingDraftNotice: Equatable, Identifiable {
    let take: String
    let book: UUID
    let workspace: String
    let message: String
    var id: String { take + book.uuidString + workspace }
}

@MainActor
final class Library: ObservableObject {
    @Published private(set) var books: [Notebook]
    @Published private(set) var current: Notebook
    @Published var problem: String?
    @Published var recordingDraftNotice: RecordingDraftNotice?
    @Published private(set) var workspace = ""
    // A failed switch never rebinds the editor's active directory. This separate
    // key is solely for the recovery sheet, gated by the account's intended owner.
    @Published private(set) var failedWorkspace: String?
    @Published private var reload = UUID()
    var canvasID: String { current.id.uuidString + "-" + reload.uuidString }
    private let root: URL
    private var directory: URL
    private var locked = false
    #if DEBUG
    // Instance-scoped fault just before replacing the shelf index.
    var beforeIndexWrite: (([Notebook]) throws -> Void)?
    #endif
    var workspaceIsReadable: Bool { !locked }

    func noteRecordingDraft(take: String, failure: String, book: Notebook) {
        guard !locked, !take.isEmpty, book.directory == directory,
              books.contains(where: { $0.id == book.id && $0.filename == book.filename && !$0.archived }) else { return }
        let message = String(format: String(localized: "录音草稿仍保留在「%@」。%@", table: "Recording"),
                             book.name, failure)
        let notice = RecordingDraftNotice(take: take, book: book.id, workspace: workspace, message: message)
        if recordingDraftNotice != notice { recordingDraftNotice = notice }
    }

    static func key(_ subject: String) -> String {
        guard !subject.isEmpty else { return "" }
        return SHA256.hash(data: Data(subject.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    init(root: URL = .applicationSupportDirectory) {
        self.root = root
        directory = root
        let id = UUID()
        // This placeholder never points at a real notebook. A corrupt index
        // must not allow the hidden canvas to save over Notebook.mwpk.
        let first = Notebook(id: id, name: "", filename: id.uuidString + ".mwpk", directory: root)
        current = first
        books = []
        do { try activate(subject: "") }
        catch {
            locked = true
            problem = "无法读取画板目录，已保留文件。请检查可用空间和文件权限。"
        }
    }

    func activate(subject: String) throws {
        let key = Self.key(subject)
        if key == workspace, !locked, !books.isEmpty { failedWorkspace = nil; return }
        var opened = false
        defer { failedWorkspace = opened ? nil : key }
        let destination = key.isEmpty ? root :
            root.appending(path: "Workspaces", directoryHint: .isDirectory).appending(path: key, directoryHint: .isDirectory)
        let next = try NotebookIndex(directory: destination).open()
        guard let active = next.first(where: { !$0.archived }) else { throw CocoaError(.fileReadCorruptFile) }
        // Commit only after successful validation. All paths on pre-existing
        // controllers remain bound to the previous account's own directory.
        locked = false
        problem = nil
        recordingDraftNotice = nil
        directory = destination
        books = next
        current = active
        workspace = key
        opened = true
        Task { await BoardSearchIndex.shared.closeWorkspace() }
    }

    nonisolated static func index(at directory: URL) throws -> [Notebook] {
        try NotebookIndex(directory: directory).read()
    }

    // Only offer saved, non-archived guest notebooks. Do not create a missing
    // guest library or mistake the unsaved default blank page for user data.
    func guestCandidates() throws -> [Notebook] {
        guard !workspace.isEmpty, !locked else { throw CocoaError(.fileReadNoPermission) }
        return try Self.index(at: root).filter {
            !$0.archived && FileManager.default.fileExists(atPath: $0.store.url.path)
        }
    }

    private nonisolated static func stageGuest(_ original: Notebook, as copy: Notebook) async throws {
        try Task.checkCancellation()
        let url = original.store.url
        let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard properties.isRegularFile == true, properties.isSymbolicLink != true else {
            throw CocoaError(.fileReadNoPermission)
        }
        let raw = try Data(contentsOf: url, options: .mappedIfSafe)
        let snapshot = try original.store.load()
        if try BoardStore.hasSharedAssets(raw) || !original.store.journalStamp.isEmpty || snapshot.blocks.contains(where: { $0.recording != nil }) {
            try BoardStore.encode(snapshot).write(to: copy.store.url, options: [.withoutOverwriting, .completeFileProtectionUnlessOpen])
            return
        }
        try Task.checkCancellation()
        // Preserve unknown fields, native ink, groups and embedded files
        // byte-for-byte. No index entry exists until all copies are ready.
        try raw.write(to: copy.store.url, options: [.withoutOverwriting, .completeFileProtectionUnlessOpen])
    }

    @discardableResult
    func copyGuests(_ ids: Set<UUID>, into expected: String, stillCurrent: () -> Bool) async throws -> [Notebook] {
        guard !ids.isEmpty, !expected.isEmpty, workspace == expected, stillCurrent() else {
            throw CancellationError()
        }
        let originals = try guestCandidates().filter { ids.contains($0.id) }
        guard originals.count == ids.count else { throw CocoaError(.fileReadNoSuchFile) }
        var staged: [Notebook] = []
        do {
            for original in originals {
                try Task.checkCancellation()
                guard workspace == expected, stillCurrent() else { throw CancellationError() }
                let id = UUID()
                let copy = Notebook(id: id, name: original.name, filename: id.uuidString + ".mwpk", directory: directory)
                try await Self.stageGuest(original, as: copy)
                staged.append(copy)
            }
            try Task.checkCancellation()
            guard workspace == expected, stillCurrent() else { throw CancellationError() }
            try persist(books + staged)
            return staged
        } catch {
            for copy in staged { try? FileManager.default.removeItem(at: copy.store.url) }
            throw error
        }
    }

    private func persist(_ next: [Notebook], preservingCurrent: Bool = false) throws {
        guard !locked, let active = next.first(where: { !$0.archived }),
              next.allSatisfy({ $0.directory == directory }),
              !preservingCurrent || active == current else { throw CocoaError(.fileWriteUnknown) }
        #if DEBUG
        try beforeIndexWrite?(next)
        #endif
        try NotebookIndex(directory: directory).write(next)
        books = next
        if !preservingCurrent { current = active }
    }

    @discardableResult
    func appendRemote(_ board: Board, title: String, id: UUID = UUID()) throws -> Notebook {
        try add(board, title: title, activate: false, id: id)
    }

    /// Explicitly opens the new notebook only after its file and the atomic
    /// library index are written; the old writer/receipt is never adopted.
    func openRecoveryCopy(_ board: Board, of source: Notebook, workspace expected: String) throws -> Notebook {
        guard workspaceIsReadable, workspace == expected, current.id == source.id,
              current.directory == source.directory, current.filename == source.filename,
              !current.archived else { throw CocoaError(.fileWriteNoPermission) }
        let suffix = String(localized: "恢复副本")
        let title = String(current.name.prefix(max(0, 96 - suffix.count))) + " · " + suffix
        let digests = Set(board.blocks.compactMap(\.recording).flatMap { $0.clips.map(\.digest) })
        guard !digests.isEmpty else { return try add(board, title: title, activate: true) }
        let id = UUID(), name = id.uuidString + ".mwpk"
        let copy = Notebook(id: id, name: title, filename: name, directory: directory)
        return try copy.store.publishRecoveryCopy(board, clipDigests: digests) {
            try persist([copy] + books)
            return copy
        }
    }

    func create(_ board: Board, title: String, id: UUID = UUID(), category: String? = nil) throws {
        guard !locked else { throw CocoaError(.fileWriteNoPermission) }
        if let category, category.isEmpty || !books.contains(where: { !$0.archived && $0.category == category }) {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        _ = try add(board, title: title, activate: true, id: id, category: category)
    }

    func importNote(_ board: Board, title: String, source: String, category: String? = nil) throws {
        guard !books.contains(where: { $0.notabilitySource == source }) else { return }
        guard !locked else { throw CocoaError(.fileWriteNoPermission) }
        if let category, category.isEmpty || !categories.contains(category) {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        _ = try add(board, title: title, activate: false, source: source, category: category)
    }

    private func add(_ board: Board, title: String, activate: Bool, source: String? = nil,
                     id: UUID = UUID(), category: String? = nil) throws -> Notebook {
        var book = Notebook(id: id, name: title.isEmpty ? String(localized: "画板") + " \(books.count + 1)" : String(title.prefix(100)),
                            filename: id.uuidString + ".mwpk", directory: directory)
        book.notabilitySource = source
        book.category = category
        book.waitingForName = activate && title.isEmpty && board.blocks.isEmpty && board.drawing.strokes.isEmpty
        try book.store.save(board)
        do { try persist(activate ? [book] + books : books + [book]) }
        catch {
            try? FileManager.default.removeItem(at: book.store.url)
            throw error
        }
        return book
    }

    func historyFolder(for book: Notebook) -> URL {
        directory.appending(path: "History", directoryHint: .isDirectory)
            .appending(path: book.id.uuidString, directoryHint: .isDirectory)
    }

    func recoveryRoot(_ key: String) throws -> URL {
        guard failedWorkspace == key else { throw CocoaError(.fileReadNoPermission) }
        // key comes from an activation, not from a filename or a decoded index.
        try Self.checkRecoveryDirectory(root)
        if key.isEmpty { return root }
        let spaces = root.appending(path: "Workspaces")
        try Self.checkRecoveryDirectory(spaces)
        let destination = spaces.appending(path: key)
        try Self.checkRecoveryDirectory(destination)
        return destination
    }

    func recoverPrevious(_ book: Notebook) throws {
        guard !locked, current == book, book.directory == directory else { throw CocoaError(.fileReadNoPermission) }
        let restored = try book.store.loadPrevious()
        try create(restored, title: String(localized: "恢复副本") + " · " + book.name)
        problem = String(localized: "已恢复副本，损坏的原文件仍保留在本机。")
    }

    func installSync(_ changed: Board, title: String, expected: Notebook, reason: String, active: Bool = true,
                     replacing observed: BoardStore.JournalFiles? = nil) throws {
        guard !locked, !workspace.isEmpty, (current.id == expected.id) == active, !title.isEmpty,
              let index = books.firstIndex(of: expected) else { throw CocoaError(.fileWriteNoPermission) }
        let files = try expected.store.journalFiles()
        if let observed, observed != files { throw BoardStore.SaveConflict() }
        let checkpoint = try BoardStore.SyncCheckpoint(changed, target: expected.store, replacing: files)
        try snapshotHistory(reason: reason, book: expected)
        let old = books
        var updated = books
        updated[index].name = String(title.prefix(100))
        updated[index].waitingForName = false
        var published = false
        defer {
            if published {
                if old != updated {
                    books = updated
                    if active { current = updated[index] }
                }
                if active { reload = UUID() }
            }
        }
        guard old != updated else {
            try BoardStore.install(checkpoint) { published = true }
            return
        }

        // Stage the proposed title away from readers. A swap keeps the original
        // index available for rollback even when no space remains to encode it.
        let shelf = NotebookIndex(directory: directory)
        let original = try BoardFileVersion.File(shelf.url)
        let properties = try shelf.url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard properties.isRegularFile == true, properties.isSymbolicLink == false,
              try shelf.read() == old else { throw BoardStore.SaveConflict() }
        let fm = FileManager.default
        let folder = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                appropriateFor: directory, create: true)
        defer { try? fm.removeItem(at: folder) }
        let staged = NotebookIndex(directory: folder)
        #if DEBUG
        try beforeIndexWrite?(updated)
        #endif
        try staged.write(updated)
        let proposal = try BoardFileVersion.File(staged.url)
        guard try BoardFileVersion.File(shelf.url) == original else { throw BoardStore.SaveConflict() }
        guard Darwin.renameatx_np(AT_FDCWD, staged.url.path, AT_FDCWD, shelf.url.path, UInt32(RENAME_SWAP)) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        do {
            try BoardStore.install(checkpoint) { published = true }
        } catch {
            // A receipt read can fail after the checkpoint rename. In that
            // case the new title belongs to the live document. Keep both and
            // leave the remote cursor unacknowledged for the next sync.
            guard !published else { throw error }
            try restoreSyncIndex(shelf, proposal: proposal, staged: staged, original: original)
            throw error
        }
    }

    private func restoreSyncIndex(_ shelf: NotebookIndex, proposal: BoardFileVersion.File,
                                  staged: NotebookIndex, original: BoardFileVersion.File) throws {
        func requirePair() throws {
            guard try BoardFileVersion.File(shelf.url) == proposal,
                  try BoardFileVersion.File(staged.url) == original else { throw BoardStore.SaveConflict() }
        }
        do {
            #if DEBUG
            try beforeIndexWrite?(books)
            #endif
            try requirePair()
            guard Darwin.renameatx_np(AT_FDCWD, staged.url.path, AT_FDCWD, shelf.url.path, UInt32(RENAME_SWAP)) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        } catch {
            // A failed exchange (e.g. ENOSPC) leaves the proposal intact. A
            // one-way rename needs no copy and preserves unknown index fields.
            try requirePair()
            guard Darwin.rename(staged.url.path, shelf.url.path) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
    }

    func open(_ item: Notebook) throws {
        guard item.directory == directory,
              var book = books.first(where: { $0.id == item.id }) else { throw CocoaError(.fileReadNoSuchFile) }
        book.archived = false
        try persist([book] + books.filter { $0.id != item.id })
    }

    func archive(_ item: Notebook) throws {
        guard item.directory == directory, let index = books.firstIndex(of: item) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        var next = books
        next[index].archived.toggle()
        if !item.archived && !next.contains(where: { !$0.archived }) {
            try archiveWithReplacement(next)
        } else {
            try persist(next)
        }
        if !item.archived { NotebookShortcutAccess.shared.retire(item.id, workspace: workspace) }
    }

    private func archiveWithReplacement(_ archived: [Notebook]) throws {
        guard !locked else { throw CocoaError(.fileWriteNoPermission) }
        let target = directory
        let id = UUID()
        let filename = id.uuidString + ".mwpk"
        func namesReplacement(_ item: Notebook) -> Bool { item.id == id || item.filename == filename }
        guard !books.contains(where: namesReplacement) else { throw CocoaError(.fileWriteFileExists) }
        let replacement = Notebook(id: id, name: String(localized: "画板") + " \(books.count + 1)",
                                   filename: filename, waitingForName: true, directory: target)
        let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW
        // A terminal slash can make POSIX follow a final symlink.
        var targetPath = target.path
        while targetPath.count > 1 && targetPath.hasSuffix("/") { targetPath.removeLast() }
        let parent = Darwin.open(targetPath, flags)
        guard parent >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { _ = Darwin.close(parent) }

        let fm = FileManager.default
        let staging = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                 appropriateFor: target, create: true)
        defer { try? fm.removeItem(at: staging) } // Only this system-created staging directory.
        let staged = BoardStore(url: staging.appending(path: filename), bookID: id)
        try staged.save(Board())

        // Retain the original inode in private staging. The exclusive hard link
        // cannot replace any pre-existing file, including a symlink.
        let source = Darwin.open(staged.url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard source >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { _ = Darwin.close(source) }
        var owned = stat()
        guard Darwin.fstat(source, &owned) == 0, owned.st_mode & S_IFMT == S_IFREG else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard Darwin.linkat(AT_FDCWD, staged.url.path, parent, filename, 0) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        func ownsLink() -> Bool {
            var live = stat()
            return Darwin.fstatat(parent, filename, &live, AT_SYMLINK_NOFOLLOW) == 0 &&
                live.st_mode & S_IFMT == S_IFREG && live.st_dev == owned.st_dev && live.st_ino == owned.st_ino
        }
        do {
            guard ownsLink() else { throw CocoaError(.fileWriteNoPermission) }
            // The blank replacement and archived original become visible in
            // the same atomic index write; there is no intermediate shelf.
            try persist([replacement] + archived)
        } catch {
            // Under the Library's synchronous, app-owned writer, remove only
            // the observed unpublished link. Keep an unverified name or index.
            if directory == target, !books.contains(where: namesReplacement),
               let disk = try? Self.index(at: target), !disk.contains(where: namesReplacement), ownsLink() {
                _ = Darwin.unlinkat(parent, filename, 0)
            }
            throw error
        }
    }

    /// Restoring to the shelf is not opening the notebook. The persisted first
    /// active item also selects the editor on the next cold launch.
    func restoreToShelf(_ item: Notebook) throws {
        guard !locked, item.archived, item.directory == directory,
              let index = books.firstIndex(of: item),
              let activeIndex = books.firstIndex(where: { !$0.archived }),
              books[activeIndex] == current else { throw CocoaError(.fileReadNoPermission) }
        var next = books
        var restored = next[index]
        restored.archived = false
        if index < activeIndex {
            next.remove(at: index)
            // Removing an earlier entry moved current one slot up.
            next.insert(restored, at: activeIndex)
        } else {
            next[index] = restored
        }
        try persist(next, preservingCurrent: true)
    }

    var categories: [String] {
        Set(books.compactMap { $0.archived ? nil : $0.category }).sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
    }

    /// One index commit for the whole proposal. Ignore neither an intervening
    /// rename nor a change made from another view, including during undo.
    @discardableResult
    func applyLiveCategories(_ edits: [LiveCategory], undo: Bool = false) throws -> Int {
        guard !locked, !edits.isEmpty else { throw CocoaError(.fileWriteNoPermission) }
        var next = books
        let indices = Dictionary(uniqueKeysWithValues: next.enumerated().map { ($1.id, $0) })
        var changed = 0
        for edit in edits {
            var expected = edit.book
            if undo { expected.category = edit.label }
            guard expected.directory == directory, !expected.archived, !edit.label.isEmpty,
                  edit.label.count <= 32, !edit.label.contains(where: \.isNewline) else { throw CocoaError(.fileWriteUnknown) }
            guard let i = indices[expected.id], next[i] == expected else {
                if undo { continue }
                throw CocoaError(.fileWriteUnknown)
            }
            next[i].category = undo ? edit.book.category : edit.label
            changed += 1
        }
        if changed > 0 { try persist(next) }
        return changed
    }

    func categorizeTogether(_ selected: [Notebook], as label: String) throws {
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Set(selected.map(\.id)).count == selected.count else { throw CocoaError(.fileWriteUnknown) }
        // Reuse the all-or-nothing directory, identity and snapshot checks.
        // The student chose each book here. No automatic classification runs.
        _ = try applyLiveCategories(selected.map { LiveCategory(book: $0, label: name) })
    }

    func categorize(_ book: Notebook, as label: String?) throws {
        guard book.directory == directory,
              let index = books.firstIndex(where: { $0.id == book.id && !$0.archived }) else {
            throw CocoaError(.fileReadNoPermission)
        }
        let name = (label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.count <= 32, !name.contains(where: \.isNewline) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        var next = books
        next[index].category = name.isEmpty ? nil : name
        try persist(next)
    }

    func nameIfNeeded(_ blocks: [BoardBlock], id: UUID) throws {
        guard current.id == id, current.waitingForName == true, let first = blocks.first(where: { $0.recording == nil }) else { return }
        let source = first.kind == .text ? first.text : first.title
        let text = source.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        try rename(String(title.prefix(38)))
    }

    func rename(_ name: String) throws {
        try rename(current, to: name)
    }

    /// A shelf action must never change the active board or follow a workspace switch.
    func rename(_ book: Notebook, to name: String) throws {
        guard book.directory == directory,
              let index = books.firstIndex(where: { $0.id == book.id && !$0.archived }) else {
            throw CocoaError(.fileReadNoPermission)
        }
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        var next = books
        next[index].name = String(title.prefix(100))
        next[index].waitingForName = false
        try persist(next)
    }
}

extension BoardStore {
    /// Only the library can authorize a sync install. Bind both the destination
    /// and its observed revision before history or display names can change.
    struct SyncCheckpoint {
        let target: BoardStore
        let replacing: JournalFiles
        let bytes: Data

        @MainActor fileprivate init(_ board: Board, target: BoardStore, replacing: JournalFiles) throws {
            let data = try BoardStore.encode(board)
            _ = try BoardStore.decode(data)
            self.target = target
            self.replacing = replacing
            bytes = data
        }
    }
}
