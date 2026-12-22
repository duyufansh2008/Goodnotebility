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

extension WritingDesk {
    func exportLesson() {
        guard let generation = openingOwner(), board.ready, !busy, !board.voice.capturing, !account.workspaceLocked else { return }
        let name = book.name
        let stem = name.components(separatedBy: CharacterSet(charactersIn: "/\\:")).joined(separator: "-")
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let file = folder.appending(path: String(stem.prefix(50)) + ".html")
        let session = DeskShareSession(url: file, ownedDirectory: folder)
        let scene = board.scene, workspace = library.workspace
        busy = true
        exportUI.lessonTask = Task {
            defer {
                exportUI.lessonTask = nil
                busy = false
            }
            guard ownsDeskWork(generation) else { return }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                var handedOff = false
                defer { if !handedOff { session.discardOwnedDirectory() } }
                let worker = Task.detached(priority: .userInitiated) {
                    try Task.checkCancellation()
                    try ClassroomExport.write(scene, name: name, to: file)
                }
                try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
                guard ownsDeskWork(generation), book.id == library.current.id, workspace == library.workspace,
                      !account.workspaceLocked, panel == nil else { return }
                try showDeskShare(session)
                handedOff = true
            } catch {
                if ownsDeskWork(generation) { board.issue = error.localizedDescription }
            }
        }
    }
}
