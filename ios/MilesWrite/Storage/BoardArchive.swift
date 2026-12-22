import Foundation
import CryptoKit
import PencilKit

// The private plist schema is shared by local checkpoints, journal tails and
// portable snapshots. Only local reads can resolve workspace attachments.

extension BoardStore {
    fileprivate struct File: Codable, Sendable {
        let version: Int
        let strokes: Data
        var zoom: CGFloat
        var center: CGPoint
        var blocks: [BoardBlock]?
        var paper: Paper?
        var pages: NotePages?
        var tools: ToolSettings?
        var inkGroups: [String: String]?
        // PencilKit can discard randomSeed on non-textured strokes. Keep the
        // classification outside its archive, alongside the original drawing.
        var solidIndices: [Int]?
        var baseline: UUID?
        // Private snapshots can refer to local blobs. Shared files are self-contained.
        var assets: [String: String]?
    }

    var assetFolder: URL { url.deletingLastPathComponent().appending(path: "SharedPDF", directoryHint: .isDirectory) }

    private static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private static func sharedFile(_ folder: URL, key: String) throws -> URL {
        guard key.utf8.count == 64, key.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return folder.appending(path: key)
    }

    static func readShared(_ folder: URL, key: String, limit: Int = Documents.maxBytes) throws -> Data {
        let file = try sharedFile(folder, key: key)
        let props = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
        guard props.isSymbolicLink == false, props.isRegularFile == true,
              let count = props.fileSize, count <= min(limit, Documents.maxBytes) else { throw CocoaError(.fileReadCorruptFile) }
        let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
        guard bytes.count == count, digest(bytes) == key else { throw CocoaError(.fileReadCorruptFile) }
        return bytes
    }

    private static func storeShared(_ bytes: Data, in folder: URL) throws -> String {
        let key = digest(bytes)
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = try sharedFile(folder, key: key)
        if !fm.fileExists(atPath: file.path) {
            let staged = folder.appending(path: UUID().uuidString + ".tmp")
            defer { try? fm.removeItem(at: staged) }
            try bytes.write(to: staged, options: [.atomic, .completeFileProtectionUnlessOpen])
            do { try fm.linkItem(at: staged, to: file) }
            catch { if !fm.fileExists(atPath: file.path) { throw error } }
        }
        // Verify existing data, including concurrent writers, before committing any reference.
        let attributes = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink == false,
              attributes.fileSize == bytes.count, try Data(contentsOf: file, options: .mappedIfSafe) == bytes else {
            throw CocoaError(.fileWriteUnknown)
        }
        return key
    }

    static func hasSharedAssets(_ data: Data) throws -> Bool {
        struct Header: Decodable { let version: Int }
        return try [3, 5].contains(PropertyListDecoder().decode(Header.self, from: data).version)
    }

    func decodeLocal(_ data: Data) throws -> Board {
        let decoder = PropertyListDecoder()
        decoder.userInfo[Recording.Clip.folderKey] = audioFolder
        #if DEBUG && targetEnvironment(simulator)
        if let verifiedLocalAudioReadProbe {
            decoder.userInfo[Recording.Clip.verifiedLocalReadProbeKey] = verifiedLocalAudioReadProbe
        }
        #endif
        return try Self.decode(data, decoder: decoder, blockLimit: blockLimit, assetRoot: assetFolder)
    }

    // External notebook imports are limited to current native archives. Older
    // on-device files still open in place so upgrading cannot orphan a library.
    static func readBackup(_ data: Data) throws -> Board {
        struct Header: Decodable { let version: Int }
        let version = try PropertyListDecoder().decode(Header.self, from: data).version
        guard version == 2 || version == 4 else { throw DocumentError.unsupported }
        return try decode(data)
    }

    static func decode(_ data: Data) throws -> Board {
        try decode(data, decoder: PropertyListDecoder())
    }

    private static func decode(_ data: Data, decoder: PropertyListDecoder, blockLimit: Int = 10_000, assetRoot: URL? = nil) throws -> Board {
        let file = try decoder.decode(File.self, from: data)
        guard file.pages?.valid != false, (file.pages != nil) == (file.version >= 4) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        guard ([1, 2, 4].contains(file.version) && file.assets == nil) ||
              ([3, 5].contains(file.version) && assetRoot != nil && file.assets?.isEmpty == false),
              Board.magnification.contains(file.zoom),
              file.center.x.isFinite, file.center.y.isFinite,
              abs(file.center.x) < 1e8, abs(file.center.y) < 1e8 else { throw CocoaError(.fileReadCorruptFile) }
        var blocks = file.blocks ?? []
        if let refs = file.assets, let assetRoot {
            guard refs.count <= blocks.count, blocks.count <= blockLimit else { throw CocoaError(.fileReadCorruptFile) }
            var resolved = 0
            var loaded = [String: Data]()
            for i in blocks.indices {
                guard let key = refs[blocks[i].id] else { continue }
                guard blocks[i].kind == .pdf, blocks[i].data == nil else { throw CocoaError(.fileReadCorruptFile) }
                if loaded[key] == nil { loaded[key] = try readShared(assetRoot, key: key) }
                blocks[i].data = loaded[key]
                resolved += 1
            }
            guard resolved == refs.count else { throw CocoaError(.fileReadCorruptFile) }
        }
        let groups = file.inkGroups ?? [:]
        guard groups.count <= 500_000, groups.allSatisfy({ $0.key.utf8.count <= 128 && $0.value.utf8.count <= 128 }),
              Set(blocks.map(\.id)).count == blocks.count, blocks.count <= blockLimit,
              blocks.allSatisfy(\.valid), file.tools?.valid != false else { throw CocoaError(.fileReadCorruptFile) }
        var drawing = try PKDrawing(data: file.strokes)
        if let indices = file.solidIndices {
            var strokes = drawing.strokes
            var previous = -1
            for index in indices {
                guard index > previous, strokes.indices.contains(index) else { throw CocoaError(.fileReadCorruptFile) }
                previous = index
                let stroke = strokes[index]
                if !stroke.hasMilesFootprint, let mask = stroke.mask,
                   stroke.ink.inkType == .marker || stroke.ink.inkType == .monoline || stroke.ink.inkType == .pen {
                    strokes[index] = PKStroke(ink: stroke.ink, path: stroke.path, transform: stroke.transform,
                                              mask: mask, randomSeed: PKStroke.milesSolidSeed)
                }
            }
            drawing = PKDrawing(strokes: strokes)
        }
        for index in blocks.indices.reversed() where blocks[index].kind == .pdf && blocks[index].pdfSizes == nil {
            // A missing or unreadable source must not lock the entire legacy notebook.
            // expandPDF stages both values and leaves the old spread intact on failure.
            let above = Documents.blocksAbove(blocks[index].id, in: blocks)
            try? Documents.expandPDF(&blocks[index], drawing: &drawing, above: above)
        }
        return Board(drawing: drawing, zoom: file.zoom, center: file.center,
                     blocks: blocks, paper: file.paper ?? .plain, pages: file.pages, tools: file.tools ?? ToolSettings(),
                     inkGroups: groups, baseline: file.baseline, hasSharedAssets: file.assets != nil)
    }

    static func encode(_ board: Board) throws -> Data {
        try encode(board, audioFolder: nil)
    }

    func encodeCheckpoint(_ board: Board, baseline: UUID, shared: URL?, opening: Data?) throws -> Data {
        try Self.encode(board, audioFolder: audioFolder, baseline: baseline, shared: shared, opening: opening)
    }

    private static func encode(_ board: Board, audioFolder: URL?, baseline: UUID? = nil,
                               shared: URL? = nil, opening: Data? = nil) throws -> Data {
        let file = try makeFile(board, baseline: baseline, shared: shared, validateInk: baseline != nil)
        return try encode(file, audioFolder: audioFolder, opening: opening)
    }

    private static func makeFile(_ board: Board, baseline: UUID?, shared: URL?, validateInk: Bool) throws -> File {
        guard board.pages?.valid != false else { throw CocoaError(.fileWriteUnknown) }
        let indices = board.drawing.strokes.enumerated().compactMap { $0.element.hasMilesFootprint ? $0.offset : nil }
        var blocks = board.blocks
        var refs = [String: String]()
        if let shared {
            for i in blocks.indices where blocks[i].kind == .pdf {
                guard let bytes = blocks[i].data, bytes.count >= 1024 * 1024, bytes.count <= Documents.maxBytes,
                      let key = try? storeShared(bytes, in: shared) else { continue }
                refs[blocks[i].id] = key
                blocks[i].data = nil
            }
        }
        let inkData = board.drawing.dataRepresentation()
        // Never replace a good checkpoint with an unreadable or incomplete
        // PencilKit payload. Do this on the writer queue, before committing.
        if validateInk {
            let decoded = try PKDrawing(data: inkData)
            guard decoded.strokes.count == board.drawing.strokes.count,
                  zip(decoded.strokes, board.drawing.strokes).allSatisfy({ saved, source in
                      source.path.isEmpty || !saved.path.isEmpty
                  }) else { throw CocoaError(.fileWriteUnknown) }
        }
        // Older apps must fail closed instead of silently flattening pagination.
        let version = (board.pages == nil ? 2 : 4) + (refs.isEmpty ? 0 : 1)
        return File(version: version, strokes: inkData, zoom: board.zoom,
                        center: board.center, blocks: blocks, paper: board.paper, pages: board.pages, tools: board.tools, inkGroups: board.inkGroups.isEmpty ? nil : board.inkGroups,
                        solidIndices: indices.isEmpty ? nil : indices, baseline: baseline, assets: refs.isEmpty ? nil : refs)
    }

    private static func encode(_ file: File, audioFolder: URL?, opening: Data? = nil) throws -> Data {
        let encoder = PropertyListEncoder()
        if let audioFolder { encoder.userInfo[Recording.Clip.folderKey] = audioFolder }
        encoder.outputFormat = .binary
        // This optional private key is absent from exports and ignored by all
        // authoritative reads (including older versions of the app).
        if let opening {
            return try encoder.encode(PagedOpeningFile(file: file, opening: opening))
        }
        return try encoder.encode(file)
    }

    private struct PagedOpeningFile: Encodable {
        let file: File
        let opening: Data
        enum Keys: String, CodingKey { case openingPageWindow }
        func encode(to encoder: Encoder) throws {
            try file.encode(to: encoder)
            var extra = encoder.container(keyedBy: Keys.self)
            try extra.encode(opening, forKey: .openingPageWindow)
        }
    }

    // A journal update can only be created by the validated ink encoder below.
    // The writer receives the observed file pair together with the encoded bytes.
    struct JournalUpdate {
        let bytes: Data
        let expected: JournalFiles?

        fileprivate init(bytes: Data, expected: JournalFiles?) {
            self.bytes = bytes
            self.expected = expected
        }
    }

    // The editor carries this value only within its current journal generation.
    // New or corrected ink cannot acquire a previously committed envelope.
    struct InkSuffix: Sendable {
        let strokes: [PKStroke]
        fileprivate var archive: SuffixArchive?
        init(_ strokes: [PKStroke]) { self.strokes = strokes }
    }

    fileprivate struct SuffixArchive: Sendable {
        let url: URL
        let bookID: UUID?
        let base: UUID
        let files: JournalFiles
        let file: File
    }

    @discardableResult
    func saveSuffix(_ strokes: [PKStroke], zoom: CGFloat, center: CGPoint, base: UUID,
                    expected: JournalFiles? = nil) throws -> JournalFiles {
        try saveInkSuffix(InkSuffix(strokes), zoom: zoom, center: center, base: base, expected: expected).files
    }

    func saveInkSuffix(_ suffix: InkSuffix, zoom: CGFloat, center: CGPoint, base: UUID,
                       expected: JournalFiles?) throws -> (files: JournalFiles, suffix: InkSuffix) {
        guard suffix.strokes.count <= 128, Board.magnification.contains(zoom),
              abs(center.x) < 1e8, abs(center.y) < 1e8 else { throw CocoaError(.fileWriteUnknown) }
        var file: File
        if let archive = suffix.archive {
            // A stale receipt is a conflict, never a reason to overwrite the new tail.
            guard archive.url == url, archive.bookID == bookID, archive.base == base,
                  let expected, archive.files == expected else { throw SaveConflict() }
            file = archive.file
            file.zoom = zoom
            file.center = center
        } else {
            let delta = Board(drawing: PKDrawing(strokes: suffix.strokes), zoom: zoom, center: center)
            file = try Self.makeFile(delta, baseline: nil, shared: nil, validateInk: true)
        }
        let bytes = try Data(base.uuidString.utf8) + Self.encode(file, audioFolder: nil)
        let after = try commitJournal(JournalUpdate(bytes: bytes, expected: expected))
        var committed = suffix
        // At most one bounded archive per editor. Large tails still use the original encoder.
        committed.archive = file.strokes.count <= 1_048_576 && after.base != nil && after.suffix != nil
            ? SuffixArchive(url: url, bookID: bookID, base: base, files: after, file: file) : nil
        return (after, committed)
    }
}
