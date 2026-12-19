import Foundation

struct NotebookBackupTicket: Equatable {
    let book: UUID
    let workspace: String
    let generation: UInt64
}

/// Portable notebook archive helpers. Files access is scoped to user-selected locations.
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

    /// Count embedded sidecars before encoding. The caller owns its cap and its error;
    /// this calculation neither opens files nor changes the portable archive.
    static func checkAttachmentBudget(_ blocks: [BoardBlock], limit: Int, oversized: any Error) throws {
        var remaining = limit
        func charge(_ size: Int) throws {
            guard size <= remaining else { throw oversized }
            remaining -= size
        }
        for item in blocks {
            try Task.checkCancellation()
            try charge(item.data?.count ?? 0)
            try charge(item.thumbnail?.count ?? 0)
            try charge(item.milesPaper?.count ?? 0)
            for clip in item.recording?.clips ?? [] { try charge(clip.audio.count) }
            for preview in item.webPages ?? [] { try charge(preview.image.count) }
            if let ink = item.pageInk { for data in ink.values { try charge(data.count) } }
            if let ink = item.documentInk { for data in ink.values { try charge(data.count) } }
        }
    }

    static func archive(_ board: Board, limit: Int = NotebookBackup.limit,
                        oversized: any Error = CocoaError(.fileReadTooLarge)) throws -> Data {
        try Task.checkCancellation()
        if limit < Self.limit {
            try checkAttachmentBudget(board.blocks, limit: limit, oversized: oversized)
        }
        let data = try BoardStore.encode(board) // embedded audio, PDFs and PencilKit ink; not the private store
        guard data.count <= limit else { throw oversized }
        _ = try BoardStore.readBackup(data)
        try Task.checkCancellation()
        return data
    }

    /// Caller holds the selected folder's security scope for the entire operation.
    /// Stage on the destination volume and move (never replace) after a successful write.
    static func write(_ data: Data, to folder: URL, title: String, date: Date = Date(), id: UUID = UUID(),
                      stageWrite: @escaping (Data, URL) throws -> Void = { try $0.write(to: $1, options: .withoutOverwriting) }) throws -> URL {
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
                try stageWrite(data, stage)
                try Task.checkCancellation()
                try fm.moveItem(at: stage, to: target)
                return target
            }
        }
        if let coordination { throw coordination }
        guard let outcome else { throw CocoaError(.fileWriteUnknown) }
        return try outcome.get()
    }

    /// Caller holds the grant. Release the coordinated provider read before decoding the private snapshot.
    static func read(_ url: URL) throws -> Board {
        guard url.isFileURL, url.pathExtension.lowercased() == "mwpk" else { throw DocumentError.unsupported }
        let copy = try CoordinatedImportSnapshot.make(url, limit: limit, oversized: CocoaError(.fileReadTooLarge))
        defer { copy.discard() }
        let data = try Data(contentsOf: copy.file, options: .mappedIfSafe)
        try Task.checkCancellation()
        return try BoardStore.readBackup(data)
    }

    /// Cancellation is observed at the file-operation checkpoints, including when a delayed accessor starts.
    static func background<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        let worker = Task.detached(priority: .userInitiated) { try operation() }
        return try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
    }
}
