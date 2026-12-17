import Foundation

struct NotebookBackupTicket: Equatable {
    let book: UUID
    let workspace: String
    let generation: UInt64
}

/// Only a user-selected Files location, never an app-owned ubiquity container.
enum NotebookBackup {
    static let limit = 2 * 1024 * 1024 * 1024 // matches native notebook import
    static func withGrant<T>(_ url: URL,
                             start: (URL) -> Bool = { $0.startAccessingSecurityScopedResource() },
                             stop: (URL) -> Void = { $0.stopAccessingSecurityScopedResource() },
                             _ work: () throws -> T) throws -> T {
        guard url.isFileURL, start(url) else { throw CocoaError(.fileReadNoPermission) }
        defer { stop(url) }
        return try work()
    }

    static func name(_ title: String, at date: Date = Date(), id: UUID = UUID()) -> String {
        var stem = ""
        for scalar in title.unicodeScalars.prefix(60) {
            let part = CharacterSet.alphanumerics.contains(scalar) ? String(scalar) : "-"
            if stem.isEmpty && part == "-" || part == "-" && stem.last == "-" { continue }
            guard stem.utf8.count + part.utf8.count <= 80 else { break }
            stem += part
        }
        if stem.isEmpty { stem = "Goodnotebility" }
        let time = date.ISO8601Format().replacingOccurrences(of: ":", with: "-")
        return "\(stem)-\(time)-\(id.uuidString).mwpk"
    }

    static func archive(_ board: Board) throws -> Data {
        try Task.checkCancellation()
        let data = try BoardStore.encode(board) // embedded audio, PDFs and PencilKit ink; not the private store
        guard data.count <= limit else { throw CocoaError(.fileReadTooLarge) }
        _ = try BoardStore.readBackup(data)
        try Task.checkCancellation()
        return data
    }

    /// Caller holds the selected folder's security scope for the entire operation.
    /// Stage on the destination volume and move (never replace) after a successful write.
    static func write(_ data: Data, to folder: URL, title: String, date: Date = Date(), id: UUID = UUID()) throws -> URL {
        try Task.checkCancellation()
        let attributes = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard attributes.isDirectory == true, attributes.isSymbolicLink != true else { throw CocoaError(.fileWriteNoPermission) }
        let destination = folder.appendingPathComponent(name(title, at: date, id: id))
        var coordination: NSError?
        var outcome: Result<URL, Error>?
        NSFileCoordinator().coordinate(writingItemAt: destination, options: [], error: &coordination) { target in
            outcome = Result {
                try Task.checkCancellation()
                let fm = FileManager.default
                guard !fm.fileExists(atPath: target.path) else { throw CocoaError(.fileWriteFileExists) }
                // Own the staging directory before any bytes are written. On ENOSPC a partial
                // file can still exist; clean it up without touching pre-existing provider files.
                let scratch = target.deletingLastPathComponent().appendingPathComponent(".mwbackup-" + UUID().uuidString, isDirectory: true)
                try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
                defer { try? fm.removeItem(at: scratch) }
                let stage = scratch.appendingPathComponent("snapshot.tmp")
                try data.write(to: stage, options: .withoutOverwriting)
                try Task.checkCancellation()
                try fm.moveItem(at: stage, to: target)
                return target
            }
        }
        if let coordination { throw coordination }
        guard let outcome else { throw CocoaError(.fileWriteUnknown) }
        return try outcome.get()
    }

    /// Make an owned byte snapshot while coordinated; never retain a live provider mapping.
    static func read(_ url: URL) throws -> Board {
        guard url.isFileURL, url.pathExtension.lowercased() == "mwpk" else { throw DocumentError.unsupported }
        var coordination: NSError?
        var outcome: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordination) { source in
            outcome = Result {
                try Task.checkCancellation()
                let props = try source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
                guard props.isRegularFile == true, props.isSymbolicLink != true,
                      let bytes = props.fileSize, bytes > 0 else { throw DocumentError.invalid }
                guard bytes <= limit else { throw CocoaError(.fileReadTooLarge) }
                let file = try FileHandle(forReadingFrom: source)
                defer { try? file.close() }
                var snapshot = Data()
                while snapshot.count < bytes {
                    try Task.checkCancellation()
                    guard let chunk = try file.read(upToCount: min(1 << 20, bytes - snapshot.count)), !chunk.isEmpty
                    else { throw DocumentError.invalid }
                    snapshot.append(chunk)
                }
                guard (try file.read(upToCount: 1))?.isEmpty != false else { throw DocumentError.invalid }
                return snapshot
            }
        }
        if let coordination { throw coordination }
        guard let outcome else { throw DocumentError.invalid }
        try Task.checkCancellation()
        return try BoardStore.readBackup(outcome.get())
    }

    /// Cancellation is observed at the file-operation checkpoints, including when a delayed accessor starts.
    static func background<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        let worker = Task.detached(priority: .userInitiated) { try operation() }
        return try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
    }
}
