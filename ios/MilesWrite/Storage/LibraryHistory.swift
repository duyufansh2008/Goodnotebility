import Foundation
import Darwin
import PencilKit

extension Library {
    struct History: Identifiable {
        let id: String
        let created: Date
        let size: Int
        let reason: String
        fileprivate let boardID: UUID
        fileprivate let folder: URL
    }

    func revisions() throws -> [History] {
        let folder = historyFolder(for: current)
        guard workspaceIsReadable else { throw CocoaError(.fileReadNoPermission) }
        // An unreadable history directory is not an empty history. Only ENOENT
        // means absent; do not follow a history-directory link or hide ENOTDIR.
        for directory in [folder.deletingLastPathComponent(), folder] {
            do { try Self.checkRecoveryDirectory(directory) }
            catch CocoaError.fileReadNoSuchFile { return [] }
        }
        // If a directory/row disappears while listing, let the user retry. Never
        // turn a partially-read listing into "no versions".
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])
        return try files.compactMap { url -> History? in
            let parts = url.deletingPathExtension().lastPathComponent.components(separatedBy: "_")
            guard url.pathExtension == "mwpk", parts.count == 3,
                  let time = Double(parts[0]), time.isFinite, UUID(uuidString: parts[2]) != nil else { return nil }
            let properties = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
            guard properties.isSymbolicLink != true, properties.isRegularFile == true else { return nil }
            return History(id: url.lastPathComponent, created: Date(timeIntervalSince1970: time / 1000),
                           size: properties.fileSize ?? 0, reason: parts[1], boardID: current.id, folder: folder)
        }.sorted { $0.created > $1.created }
    }

    // Each child is opened relative to the verified parent. Keep the returned
    // descriptor open until the last write so a later symlink cannot redirect it.
    nonisolated static func openHistoryDirectory(_ folder: URL) throws -> Int32 {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let history = folder.deletingLastPathComponent()
        var root = history.deletingLastPathComponent().path
        while root.count > 1 && root.hasSuffix("/") { root.removeLast() }
        let workspace = Darwin.open(root, flags)
        guard workspace >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { _ = Darwin.close(workspace) }
        func openChild(_ directory: URL, under parent: Int32) throws -> Int32 {
            let name = directory.lastPathComponent
            if Darwin.mkdirat(parent, name, 0o700) != 0 && errno != EEXIST {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            try Self.checkRecoveryDirectory(directory)
            let descriptor = openat(parent, name, flags)
            guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            return descriptor
        }
        let parent = try openChild(history, under: workspace)
        defer { _ = Darwin.close(parent) }
        return try openChild(folder, under: parent)
    }

    nonisolated static func recheckHistoryDirectory(_ folder: URL, descriptor: Int32) throws {
        try checkRecoveryDirectory(folder.deletingLastPathComponent())
        try checkRecoveryDirectory(folder, matching: descriptor)
    }

    // A cloud alternative can be encodable but invalid on restore. Read the
    // exact new bytes without the workspace's attachment folders.
    private static func historyArchive(_ snapshot: Board) throws -> Data {
        let bytes = try BoardStore.encode(snapshot)
        let restored = try BoardStore.readBackup(bytes)
        // Legacy PDF migration may move ink between a page and the canvas.
        // Account for just the annotations changed by that migration.
        var expected = snapshot.drawing.strokes.count
        for (original, decoded) in zip(snapshot.blocks, restored.blocks)
            where original.kind == .pdf && original.pdfSizes == nil && decoded.pdfSizes != nil {
            for (page, data) in original.pageInk ?? [:] where data != decoded.pageInk?[page] {
                expected += try PKDrawing(data: data).strokes.count
            }
            for (page, data) in decoded.pageInk ?? [:] where data != original.pageInk?[page] {
                expected -= try PKDrawing(data: data).strokes.count
            }
        }
        guard expected == restored.drawing.strokes.count else { throw CocoaError(.fileWriteUnknown) }
        return bytes
    }

    /// History never moves across workspace directories or inherits Drive consent.
    func snapshotHistory(reason: String, scene: Board? = nil, book: Notebook? = nil) throws {
        let target = book ?? current
        guard workspaceIsReadable, books.contains(target), ["manual", "merge", "conflict", "removed", "cloud"].contains(reason) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let storage = target.store
        let files: BoardStore.JournalFiles?
        let snapshot: Board
        if let scene {
            files = nil
            snapshot = scene
        } else {
            // A missing attachment directory can mean lost media. Only the
            // notebook's own loader can establish what this revision needs.
            let observed = try storage.journalFiles()
            if observed.base != nil {
                let attrs = try FileManager.default.attributesOfItem(atPath: storage.url.path)
                guard attrs[.type] as? FileAttributeType == .typeRegular else { throw CocoaError(.fileReadNoPermission) }
            }
            snapshot = try storage.load()
            files = observed
        }
        let fm = FileManager.default
        let folder = historyFolder(for: target)
        let destination = try Self.openHistoryDirectory(folder)
        defer { _ = Darwin.close(destination) }
        let time = Int64(Date().timeIntervalSince1970 * 1000)
        let name = "\(time)_\(reason)_\(UUID().uuidString).mwpk"
        // Keep a clone private until the source pair is rechecked. A writer
        // may have replaced the path with a different checkpoint since load().
        let staging = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                 appropriateFor: target.directory, create: true)
        defer { try? fm.removeItem(at: staging) }
        let staged = staging.appending(path: name)
        if let files, files.base != nil, files.suffix == nil,
           snapshot.sourceSupportsBackup, snapshot.isSelfContained {
            try fm.copyItem(at: storage.url, to: staged)
        } else {
            try Self.historyArchive(snapshot).write(to: staged, options: [.withoutOverwriting, .completeFileProtectionUnlessOpen])
        }
        if let files, try storage.journalFiles() != files { throw BoardStore.SaveConflict() }
        try Self.recheckHistoryDirectory(folder, descriptor: destination)
        guard Darwin.renameatx_np(AT_FDCWD, staged.path, destination, name, UInt32(RENAME_EXCL)) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    private func checkedHistoryURL(_ entry: History) throws -> URL {
        guard entry.boardID == current.id, entry.folder == historyFolder(for: current),
              try revisions().contains(where: { $0.id == entry.id }) else { throw CocoaError(.fileReadNoPermission) }
        return entry.folder.appending(path: entry.id)
    }

    struct Preview {
        let image: UIImage
        let ink, objects: Int
        let savedInk, savedObjects: Int?
    }

    func preview(_ entry: History) async throws -> Preview {
        let url = try checkedHistoryURL(entry)
        let book = current
        let store = book.store
        let read = Task.detached(priority: .userInitiated) { () throws -> Preview in
            let interval = BoardSignposts.begin("History preview")
            defer { BoardSignposts.end("History preview", interval) }
            // Only automatic snapshots are hard links to an immutable base.
            let archived = entry.reason == "auto" ? try? BoardFileVersion.File(url) : nil
            let scene = try store.snapshot(at: url, automatic: entry.reason == "auto")
            try Task.checkCancellation()
            let image = try BoardStore.thumbnail(scene)
            try Task.checkCancellation()
            let counts: (Int, Int)?
            if let archived, let files = try? store.journalFiles(), files.base == archived,
               (files.suffix == nil || NotebookChangeSet.Ledger.shared.unchanged(.strokeAndObjectCounts,
                    book: book, from: .init(base: archived, suffix: nil), through: files)),
               (try? BoardFileVersion.File(url)) == archived, (try? store.journalFiles()) == files {
                counts = (scene.drawing.strokes.count, scene.blocks.count)
            } else {
                counts = try? store.savedCounts()
            }
            return Preview(image: image, ink: scene.drawing.strokes.count, objects: scene.blocks.count,
                           savedInk: counts?.0, savedObjects: counts?.1)
        }
        let result = try await withTaskCancellationHandler { try await read.value } onCancel: { read.cancel() }
        try Task.checkCancellation()
        guard try checkedHistoryURL(entry) == url else { throw CocoaError(.fileReadNoPermission) }
        return result
    }

    @discardableResult
    func restore(_ entry: History) throws -> Notebook {
        let url = try checkedHistoryURL(entry)
        let restored = try current.store.snapshot(at: url, automatic: entry.reason == "auto")
        return try appendRemote(restored, title: "恢复副本 · " + current.name)
    }
}

// Index-less rescue must not derive notebook titles, cloud links or ownership
// from stray files. Only the history writer's fixed layout is eligible. Keep
// the broken shelf locked; saving a copy to Files never enrolls it in sync.
extension Library {
    struct RecoveryEntry: Identifiable, Hashable {
        let workspace: String
        let book: UUID
        fileprivate let name: String
        let reason: String
        let date: Date
        var id: String { book.uuidString + "/" + name }
    }

    nonisolated static func checkRecoveryDirectory(_ url: URL, matching descriptor: Int32? = nil) throws {
        // Re-read the path on every check. A trailing slash makes lstat follow
        // even the final symlink, and URL resource values may have been cached.
        var path = url.path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        var current = stat()
        let result = path.withCString { Darwin.lstat($0, &current) == 0 ? Int32(0) : errno }
        if result == ENOENT { throw CocoaError(.fileReadNoSuchFile) }
        guard result == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(result)) }
        guard current.st_mode & S_IFMT == S_IFDIR else { throw CocoaError(.fileReadNoPermission) }
        if let descriptor {
            var held = stat()
            guard Darwin.fstat(descriptor, &held) == 0, held.st_dev == current.st_dev,
                  held.st_ino == current.st_ino else { throw CocoaError(.fileWriteNoPermission) }
        }
    }

    nonisolated private static func recoveryEntry(_ url: URL, book: UUID, key: String) throws -> RecoveryEntry? {
        let parts = url.deletingPathExtension().lastPathComponent.components(separatedBy: "_")
        guard url.pathExtension == "mwpk", parts.count == 3, let ms = Int64(parts[0]),
              ms >= 0, String(ms) == parts[0],
              ["manual", "merge", "conflict", "removed", "cloud", "auto"].contains(parts[1]),
              UUID(uuidString: parts[2])?.uuidString == parts[2] else { return nil }
        let meta = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
        guard meta.isSymbolicLink == false, meta.isRegularFile == true, let size = meta.fileSize,
              (1...Documents.maxBytes).contains(size) else { return nil }
        return RecoveryEntry(workspace: key, book: book, name: url.lastPathComponent, reason: parts[1],
                             date: Date(timeIntervalSince1970: Double(ms) / 1000))
    }

    // Metadata only. Never decode every drawing just to show a list.
    func recoveryEntries(for key: String) async throws -> [RecoveryEntry] {
        try Task.checkCancellation()
        let folder = try recoveryRoot(key).appending(path: "History")
        let read = Task.detached(priority: .userInitiated) { () throws -> [RecoveryEntry] in
            do { try Self.checkRecoveryDirectory(folder) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return [] }
            let fm = FileManager.default
            var entries: [RecoveryEntry] = []
            for directory in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) {
                try Task.checkCancellation()
                let name = directory.lastPathComponent
                guard let id = UUID(uuidString: name), id.uuidString == name,
                      (try? Self.checkRecoveryDirectory(directory)) != nil else { continue }
                for file in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]) {
                    try Task.checkCancellation()
                    if let entry = try? Self.recoveryEntry(file, book: id, key: key) { entries.append(entry) }
                }
            }
            return entries.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
        }
        let result = try await withTaskCancellationHandler { try await read.value } onCancel: { read.cancel() }
        try Task.checkCancellation()
        _ = try recoveryRoot(key)
        return result
    }

    func recoveryCopy(_ entry: RecoveryEntry, for key: String) async throws -> Data {
        try Task.checkCancellation()
        guard entry.workspace == key else { throw CocoaError(.fileReadNoPermission) }
        let history = try recoveryRoot(key).appending(path: "History")
        let read = Task.detached(priority: .userInitiated) { () throws -> Data in
            try Task.checkCancellation()
            try Self.checkRecoveryDirectory(history)
            let folder = history.appending(path: entry.book.uuidString)
            try Self.checkRecoveryDirectory(folder)
            let url = folder.appending(path: entry.name)
            guard try Self.recoveryEntry(url, book: entry.book, key: key) == entry else { throw CocoaError(.fileReadNoPermission) }
            let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
            guard !bytes.isEmpty, bytes.count <= Documents.maxBytes else { throw DocumentError.large }
            // No local decoder, journal or guessed audio/blob directory here.
            // Only independently readable native backups can leave this route.
            _ = try BoardStore.readBackup(bytes)
            return bytes
        }
        let bytes = try await withTaskCancellationHandler { try await read.value } onCancel: { read.cancel() }
        try Task.checkCancellation()
        _ = try recoveryRoot(key)
        return bytes
    }
}

extension BoardStore {
    fileprivate func snapshot(at url: URL, automatic: Bool) throws -> Board {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return try automatic ? decodeLocal(data) : BoardStore.decode(data)
    }

    fileprivate func savedCounts() throws -> (Int, Int) {
        let scene = try load()
        return (scene.drawing.strokes.count, scene.blocks.count)
    }

    /// Render a bounded, read-only excerpt around the saved center without opening
    /// a second editor. Never materialize a world-sized bitmap or start playback.
    static func thumbnail(_ scene: Board) throws -> UIImage {
        let size = CGSize(width: 960, height: 640)
        let scale = min(4, max(0.125, scene.zoom))
        let world = CGRect(x: scene.center.x - size.width / (2 * scale),
                           y: scene.center.y - size.height / (2 * scale),
                           width: size.width / scale, height: size.height / scale)
        guard world.minX.isFinite, world.minY.isFinite else { throw CocoaError(.fileReadCorruptFile) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { output in
            let context = output.cgContext
            let traits = UITraitCollection(userInterfaceStyle: .light)
            context.setFillColor(scene.paper.background.resolvedColor(with: traits).cgColor)
            context.fill(CGRect(origin: .zero, size: size))
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -world.minX, y: -world.minY)
            var remaining = 8
            for block in scene.blocks where !Task.isCancelled && block.canvasBounds.intersects(world) {
                context.saveGState()
                context.translateBy(x: block.frame.midX, y: block.frame.midY)
                context.rotate(by: block.rotation)
                context.translateBy(x: -block.frame.midX, y: -block.frame.midY)
                if block.pdfSizes != nil {
                    for page in PDFPageStrip(block).visible(in: world.applying(block.worldToPDF)) where remaining > 0 {
                        var leaf = block
                        leaf.page = page.index
                        leaf.mode = "single"
                        Documents.preview(leaf, maxSize: size)?.draw(in: page.rect)
                        remaining -= 1
                    }
                } else {
                    context.setFillColor(UIColor(white: 0.94, alpha: 1).cgColor)
                    context.fill(block.frame)
                    if remaining > 0 && block.kind != .recording {
                        if block.kind == .text {
                            String(block.text.prefix(500)).draw(in: block.frame, withAttributes: [
                                .font: UIFont.systemFont(ofSize: min(72, max(10, block.size))),
                                .foregroundColor: UIColor.black])
                        } else { Documents.preview(block, maxSize: size)?.draw(in: block.frame) }
                        remaining -= 1
                    }
                }
                context.restoreGState()
            }
            if !Task.isCancelled {
                let drawing = Paper.displayDrawing(scene.drawing, dark: scene.paper.isDark(in: traits))
                drawing.image(from: world, scale: scale).draw(in: world)
            }
        }
    }
}
