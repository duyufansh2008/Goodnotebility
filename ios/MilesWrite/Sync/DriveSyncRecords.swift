import Foundation

// Pure checkpoint conversion runs off the account actor. Only the account
// supplies the commit action, which rechecks the intended destination.
@MainActor
enum DriveSyncRecords {
    static func validated(_ data: Data) throws -> CloudCheckpoint {
        let checkpoint = try PropertyListDecoder().decode(CloudCheckpoint.self, from: data)
        guard (checkpoint.board == "home" || UUID(uuidString: checkpoint.board) != nil),
              UUID(uuidString: checkpoint.writer) != nil,
              (0..<9_007_199_254_740_990).contains(checkpoint.clock),
              checkpoint.clock == 0 || checkpoint.cursor != nil else { throw CloudFailure.invalid }
        return checkpoint
    }

    nonisolated static func decode(_ data: Data) async throws -> Board {
        // PencilKit quantizes serialized points. Hash the same values that
        // the reopened notebook will produce, not the pre-save doubles.
        let scene = try WebBoard.read(data, viewport: .zero)
        return try BoardStore.decode(BoardStore.encode(scene))
    }

    nonisolated static func makeLink(_ copy: CloudCopy, native: Data, cursor: String) async throws -> CloudCheckpoint {
        try CloudCheckpoint.linked(copy, native: native, cursor: cursor)
    }

    nonisolated static func prepare(_ original: CloudCheckpoint, _ title: String,
                                    _ snapshot: Data) async throws -> (CloudCheckpoint, [Data]) {
        var checkpoint = original
        let packs = try CloudArchive.delta(title: title, board: snapshot, checkpoint: &checkpoint)
        return (checkpoint, packs)
    }

    // Decoding the receipt keys still scans an entire attachment. Keep
    // this scan off the main actor so the user can cancel during it.
    private nonisolated static func receipts(in pack: Data, board: String) async throws -> Set<String> {
        try Task.checkCancellation()
        return try CloudCheckpoint.keys(in: pack, board: board)
    }

    @discardableResult
    static func upload(_ packs: [Data], checkpoint original: CloudCheckpoint, client: CloudDrive,
                       progress: (@MainActor (String) -> Void)? = nil,
                       persist: (CloudCheckpoint) throws -> Void) async throws -> CloudCheckpoint {
        var checkpoint = original
        for (index, pack) in packs.enumerated() {
            try Task.checkCancellation()
            let label = String(localized: "正在同步到 Drive · \(index + 1) / \(packs.count)")
            progress?(label)
            let keys = try await Self.receipts(in: pack, board: checkpoint.board)
            try await client.upload([pack]) { percent in
                if !Task.isCancelled { progress?(label + " · \(percent)%") }
            }
            try Task.checkCancellation()
            checkpoint.pending.subtract(keys)
            // Large attachments should never have to be sent again. Batch
            // small receipts to avoid rewriting the index after each stroke.
            if checkpoint.pending.isEmpty || pack.count >= 96 * 1024 || (index + 1) % 16 == 0 {
                try persist(checkpoint)
            }
        }
        return checkpoint
    }
}
