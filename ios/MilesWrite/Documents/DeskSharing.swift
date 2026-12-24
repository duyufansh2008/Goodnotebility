import SwiftUI

/// The native controller completes this presentation, not whichever URL
/// happens to be on the desk when its callback is delivered.
struct DeskShareSession: Equatable {
    let id = UUID()
    let url: URL
    let ownedDirectory: URL?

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
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.protectionKey: FileProtectionType.completeUnlessOpen])
        let url = root.appending(path: String(name.prefix(50)) + "." + ext)
        let session = DeskShareSession(url: url, ownedDirectory: root)
        do {
            try write(url)
            try showDeskShare(session)
        } catch {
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
