import SwiftUI

/// The native controller completes this presentation, not whichever URL
/// happens to be on the desk when its callback is delivered.
struct DeskShareSession: Equatable {
    let id = UUID()
    let url: URL
    let ownedDirectory: URL?

    /// Use the exported object (not the notebook containing it) as the visible title.
    /// Keep a single PDF extension and a single safe path component, even for old
    /// imported titles with separators, control characters or no usable name.
    static func annotatedPDFFileName(_ title: String) -> String {
        let trim = CharacterSet.whitespacesAndNewlines
        let separators = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:"))
        var stem = title.components(separatedBy: separators).joined(separator: "-")
            .trimmingCharacters(in: trim)
        while stem.last == "." || stem.lowercased().hasSuffix(".pdf") {
            let count = stem.last == "." ? 1 : 4
            stem = String(stem.dropLast(count)).trimmingCharacters(in: trim)
        }
        let edges = trim.union(CharacterSet(charactersIn: "."))
        stem = stem.trimmingCharacters(in: edges)
        var bounded = ""
        for character in stem.prefix(50) {
            // A grapheme can contain many scalars. Leave room for the suffix
            // within an ordinary filesystem's 255-byte component limit.
            let next = String(character)
            guard bounded.utf8.count + next.utf8.count <= 240 else { break }
            bounded.append(character)
        }
        bounded = bounded.trimmingCharacters(in: edges)
        // Truncation can itself leave a .pdf suffix at the 50-character boundary.
        while bounded.lowercased().hasSuffix(".pdf") {
            bounded = String(bounded.dropLast(4)).trimmingCharacters(in: edges)
        }
        if !bounded.contains(where: { $0 != "-" && $0 != "." && !$0.isWhitespace }) {
            bounded = "PDF"
        }
        return bounded + ".pdf"
    }

    /// An optional, synchronous record of the actual native operations
    /// after they succeed. It cannot provide an implementation or a result.
    /// On simulators without data-protection metadata, this keeps the
    /// requested contract testable independently of physical enforcement.
    enum ProtectionRequest {
        case directory(URL, withIntermediateDirectories: Bool, attributes: [FileAttributeKey: Any])
        case file(URL, options: Data.WritingOptions)
    }

    fileprivate static func prepare(filename: String,
                                    parent: URL = FileManager.default.temporaryDirectory,
                                    observeProtection: ((ProtectionRequest) -> Void)? = nil,
                                    write: (URL) throws -> Void) throws -> Self {
        let root = parent.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let withIntermediateDirectories = false
        let attributes: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUnlessOpen]
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: withIntermediateDirectories,
                                                attributes: attributes)
        observeProtection?(.directory(root, withIntermediateDirectories: withIntermediateDirectories, attributes: attributes))
        let url = root.appending(path: filename)
        let session = Self(url: url, ownedDirectory: root)
        do {
            try write(url)
            return session
        } catch {
            session.discardOwnedDirectory(temporaryRoot: parent)
            throw error
        }
    }

    @MainActor
    static func prepareAnnotatedPDF(_ item: BoardBlock, in scene: Board,
                                    parent: URL = FileManager.default.temporaryDirectory,
                                    observeProtection: ((ProtectionRequest) -> Void)? = nil) throws -> Self {
        try prepare(filename: annotatedPDFFileName(item.title), parent: parent, observeProtection: observeProtection) { url in
            let data = try Documents.annotatedPDF(item, drawing: scene.drawing,
                                                  above: Documents.blocksAbove(item.id, in: scene.blocks))
            let options: Data.WritingOptions = [.atomic, .completeFileProtectionUnlessOpen]
            try data.write(to: url, options: options)
            observeProtection?(.file(url, options: options))
        }
    }

    @discardableResult
    static func finish(_ ended: DeskShareSession, active: inout DeskShareSession?, nativeCompleted: Bool,
                       temporaryRoot: URL = FileManager.default.temporaryDirectory) -> Bool {
        let matched = active?.id == ended.id
        if matched { active = nil }
        // Removal of the SwiftUI host only releases state. Native completion
        // is the point where an activity no longer needs the outgoing file.
        if nativeCompleted {
            ended.discardOwnedDirectory(protecting: active?.url, temporaryRoot: temporaryRoot)
        }
        return matched
    }

    func discardOwnedDirectory(protecting current: URL? = nil,
                               temporaryRoot: URL = FileManager.default.temporaryDirectory) {
        guard let directory = ownedDirectory?.standardizedFileURL,
              directory.path == url.standardizedFileURL.deletingLastPathComponent().path,
              directory.path != current?.standardizedFileURL.deletingLastPathComponent().path,
              directory.deletingLastPathComponent().path == temporaryRoot.standardizedFileURL.path,
              UUID(uuidString: directory.lastPathComponent)?.uuidString == directory.lastPathComponent,
              let info = try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              info.isDirectory == true, info.isSymbolicLink == false else { return }
        try? FileManager.default.removeItem(at: directory)
    }
}

extension WritingDesk {
    func share(_ ext: String, _ create: () throws -> Data) {
        guard board.ready else { return }
        perform {
            let data = try create()
            try shareFile(ext) { try data.write(to: $0, options: [.atomic, .completeFileProtectionUnlessOpen]) }
        }
    }
    func showDeskShare(_ session: DeskShareSession) throws {
        guard sharing == nil else { throw DocumentError.invalid }
        sharing = session
        panel = .share
    }

    func shareFile(_ ext: String, write: (URL) throws -> Void) throws {
        let name = book.name.components(separatedBy: CharacterSet(charactersIn: "/\\:")).joined(separator: "-")
        let session = try DeskShareSession.prepare(filename: String(name.prefix(50)) + "." + ext, write: write)
        try presentPreparedShare(session)
    }

    func shareAnnotatedPDF(_ item: BoardBlock) {
        guard board.ready else { return }
        perform {
            try presentAnnotatedPDF(item, in: board.scene)
        }
    }

    func presentAnnotatedPDF(_ item: BoardBlock, in scene: Board) throws {
        try presentPreparedShare(DeskShareSession.prepareAnnotatedPDF(item, in: scene))
    }

    private func presentPreparedShare(_ session: DeskShareSession) throws {
        do { try showDeskShare(session) }
        catch {
            session.discardOwnedDirectory()
            throw error
        }
    }

    func finishDeskShare(_ session: DeskShareSession, nativeCompleted: Bool) {
        if DeskShareSession.finish(session, active: &sharing, nativeCompleted: nativeCompleted), panel == .share {
            panel = nil
        }
    }
}

// Retire the presentation immediately, but let the writer close its own file
// before removing anything. The system owns an already handed-off share.
@MainActor
final class DeskLessonExport {
    private var active: (id: UUID, task: Task<Void, Never>, finished: @MainActor () -> Void)?

    func cancel() {
        guard let active else { return }
        active.task.cancel()
        finish(active.id)
    }

    private func finish(_ id: UUID) {
        guard let active, active.id == id else { return }
        self.active = nil
        active.finished()
    }

    func start(name: String, owner: @escaping @MainActor () -> UInt64?,
               write: @escaping @Sendable (URL) async throws -> Void,
               share: @escaping @MainActor (DeskShareSession) throws -> Void,
               failed: @escaping @MainActor (Error) -> Void,
               finished: @escaping @MainActor () -> Void) -> Task<Void, Never>? {
        guard active == nil, let generation = owner() else { return nil }
        let stem = name.components(separatedBy: CharacterSet(charactersIn: "/\\:")).joined(separator: "-")
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let file = folder.appending(path: String(stem.prefix(50)) + ".html")
        let session = DeskShareSession(url: file, ownedDirectory: folder)
        let task = Task { @MainActor in
            @MainActor func current() -> Bool {
                !Task.isCancelled && self.active?.id == session.id && owner() == generation
            }
            defer { self.finish(session.id) }
            guard current() else { return }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                    attributes: [.protectionKey: FileProtectionType.completeUnlessOpen, .posixPermissions: 0o700])
                var handedOff = false
                defer { if !handedOff { session.discardOwnedDirectory() } }
                let worker = Task.detached(priority: .userInitiated) {
                    try Task.checkCancellation()
                    try await write(file)
                }
                try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
                guard current() else { return }
                try share(session)
                handedOff = true
            } catch is CancellationError {
                // No share or error should appear for a retired export.
            } catch {
                if current() { failed(error) }
            }
        }
        active = (session.id, task, finished)
        return task
    }
}

extension WritingDesk {
    func cancelLessonExport() {
        confirmLessonExport = false
        exportUI.lesson.cancel()
    }

    private var lessonExportOwner: UInt64? {
        guard !board.voice.capturing, panel == nil, sharing == nil else { return nil }
        return inlineSheetOwnerGeneration
    }

    func exportLesson() {
        guard !busy, lessonExportOwner != nil else { return }
        let name = book.name, scene = board.scene
        let task = exportUI.lesson.start(name: name, owner: { lessonExportOwner },
            write: { try ClassroomExport.write(scene, name: name, to: $0) },
            share: { try showDeskShare($0) }, failed: { board.issue = $0.localizedDescription },
            finished: { busy = false })
        if task != nil { busy = true }
    }
}
