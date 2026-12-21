import Foundation
import Darwin
import CryptoKit
import PencilKit

// Immutable snapshots cross from the canvas to background save/backup work.
struct Board: Sendable {
    // Keep the original origin for 0.1 notebooks. Expand to the right and down as needed.
    static let size = CGSize(width: 8192, height: 8192)
    static let magnification: ClosedRange<CGFloat> = 0.125...8

    var drawing = PKDrawing()
    var zoom: CGFloat = 1
    var center = CGPoint(x: size.width / 2, y: size.height / 2)
    var blocks: [BoardBlock] = []
    var paper = Paper.dots
    var pages: NotePages?
    var tools: ToolSettings = ToolSettings()
    var inkGroups: [String: String] = [:]

    // Used only by local autosave. Portable exports always contain a complete board.
    var baseline: UUID?
    // Runtime dependency only, never serialized by the native or portable codec.
    var hasSharedAssets = false
    var isSelfContained: Bool { !hasSharedAssets && !blocks.contains { $0.kind == .recording } }

    func offset(in viewport: CGSize) -> CGPoint {
        func axis(_ point: CGFloat, _ available: CGFloat, _ extent: CGFloat) -> CGFloat {
            min(max(0, extent * zoom - available), max(0, point * zoom - available / 2))
        }
        return CGPoint(x: axis(center.x, viewport.width, Self.size.width),
                       y: axis(center.y, viewport.height, Self.size.height))
    }
}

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
    #endif
    #if DEBUG && targetEnvironment(simulator)
    var verifiedLocalAudioReadProbe: Recording.Clip.VerifiedLocalReadProbe?
    #endif
    var blockLimit: Int { practiceLayout ? 250_000 : 10_000 }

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

    fileprivate static func hasSharedAssets(_ data: Data) throws -> Bool {
        struct Header: Decodable { let version: Int }
        return try [3, 5].contains(PropertyListDecoder().decode(Header.self, from: data).version)
    }

    private var audioFolder: URL { url.appendingPathExtension("audio") }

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
    /// Publish already-encoded recovery files without overwriting any name. A
    /// staging hard link stays alive until the shelf index has actually committed;
    /// it proves which exact files can be removed on an ordinary failure.
    func publishFreshRecovery<T>(from staged: BoardStore, clipDigests: Set<String>,
                                 commitIndex: () throws -> T) throws -> T {
        guard let bookID, staged.bookID == bookID, staged.url != url,
              url.lastPathComponent == bookID.uuidString + ".mwpk",
              staged.url.lastPathComponent == url.lastPathComponent, !clipDigests.isEmpty,
              clipDigests.allSatisfy({ $0.utf8.count == 64 && $0.allSatisfy({ $0.isASCII && $0.isHexDigit }) }) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW
        let parent = Darwin.open(url.deletingLastPathComponent().path, flags)
        guard parent >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { _ = Darwin.close(parent) }
        let folder = audioFolder.lastPathComponent
        // Pin the empty directory while it is still inside private staging.
        // An open/stat failure cannot strand even an empty folder in the library.
        let claim = staged.url.deletingLastPathComponent().appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: claim, withIntermediateDirectories: false, attributes: [
            .posixPermissions: 0o700, .protectionKey: FileProtectionType.completeUnlessOpen
        ])
        let audio = Darwin.open(claim.path, flags)
        guard audio >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { _ = Darwin.close(audio) }
        var claimed = stat()
        guard Darwin.fstat(audio, &claimed) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        // POSIX rename would replace an existing empty directory. Refuse every
        // existing name (including symlinks), or fail without publishing it.
        guard Darwin.renameatx_np(AT_FDCWD, claim.path, parent, folder, UInt32(RENAME_EXCL)) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        func ownsFolder() -> Bool {
            var current = stat()
            return Darwin.fstatat(parent, folder, &current, AT_SYMLINK_NOFOLLOW) == 0 &&
                current.st_mode & S_IFMT == S_IFDIR && current.st_dev == claimed.st_dev && current.st_ino == claimed.st_ino
        }
        var linked: [(source: URL, directory: Int32, name: String)] = []
        func install(_ source: URL, at directory: Int32, name: String) throws {
            var file = stat()
            guard Darwin.lstat(source.path, &file) == 0, file.st_mode & S_IFMT == S_IFREG else {
                throw CocoaError(.fileReadUnknown)
            }
            guard Darwin.linkat(AT_FDCWD, source.path, directory, name, 0) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            linked.append((source, directory, name))
        }
        do {
            for digest in clipDigests {
                let name = digest + ".m4a"
                try install(staged.audioFolder.appending(path: name), at: audio, name: name)
            }
            try install(staged.url, at: parent, name: url.lastPathComponent)
            guard ownsFolder() else { throw CocoaError(.fileWriteNoPermission) }
            return try commitIndex()
        } catch {
            for item in linked.reversed() {
                var ours = stat(), current = stat()
                if Darwin.lstat(item.source.path, &ours) == 0,
                   Darwin.fstatat(item.directory, item.name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                   current.st_mode & S_IFMT == S_IFREG, ours.st_dev == current.st_dev, ours.st_ino == current.st_ino {
                    _ = Darwin.unlinkat(item.directory, item.name, 0)
                }
            }
            // Never recursively delete app data. Unknown items or a replaced
            // folder remain untouched; the original error is always preserved.
            if ownsFolder() { _ = Darwin.unlinkat(parent, folder, AT_REMOVEDIR) }
            throw error
        }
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

    fileprivate func loadPrevious() throws -> Board {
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
            let extra = try Self.decode(Data(raw.dropFirst(header.count)))
            board.drawing.strokes.append(contentsOf: extra.drawing.strokes)
            board.zoom = extra.zoom
            board.center = extra.center
            // On reopening, consolidate the recovered suffix before starting another one.
            board.baseline = nil
        }
        return board
    }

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

    fileprivate func decodeLocal(_ data: Data) throws -> Board {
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

    // A bounded redo log is a cumulative suffix, atomically replaced. The UUID
    // binds it to exactly one checkpoint even after a crash between two renames.
    private var journal: URL { url.appendingPathExtension("ink") }

    // PencilKit gives a reconstructed PKDrawing its own identity. Compare
    // actual stroke contents, taking the cheap path for shared immutable
    // PencilKit storage. Changed transforms, masks or corrections reject append.
    static func hasPrefix(_ strokes: [PKStroke], _ prefix: PKDrawing) -> Bool {
        let prior = prefix.strokes
        guard prior.count <= strokes.count else { return false }
        for i in prior.indices.reversed() {
            let a = prior[i], b = strokes[i]
            if (a as AnyObject) === (b as AnyObject) { continue }
            guard a.transform == b.transform, a.randomSeed == b.randomSeed,
                  a.ink.inkType == b.ink.inkType, a.ink.color.isEqual(b.ink.color),
                  a.mask?.cgPath == b.mask?.cgPath,
                  a.mask?.usesEvenOddFillRule == b.mask?.usesEvenOddFillRule else { return false }
            if #available(iOS 27, *), a.renderState != b.renderState || a.renderGroupID != b.renderGroupID { return false }
            let first = a.path, second = b.path
            if (first as AnyObject) === (second as AnyObject) { continue }
            guard first.creationDate == second.creationDate, first.count == second.count else { return false }
            for j in first.indices {
                let x = first[j], y = second[j]
                guard x.location == y.location, x.timeOffset == y.timeOffset,
                      x.size == y.size, x.opacity == y.opacity, x.force == y.force,
                      x.azimuth == y.azimuth, x.altitude == y.altitude,
                      x.secondaryScale == y.secondaryScale else { return false }
                if #available(iOS 26, *), x.threshold != y.threshold { return false }
                if #available(iOS 27, *), x.lateralJitter != y.lateralJitter { return false }
            }
        }
        return true
    }

    // PencilKit may report edits after the gesture ends. Verify the complete
    // stored prefix on the writer queue before journaling any native strokes.
    static func verifiedAppend(_ drawing: PKDrawing, after prefix: PKDrawing) -> [PKStroke]? {
        let count = prefix.strokes.count
        let strokes = drawing.strokes
        guard (1...128).contains(strokes.count - count),
              hasPrefix(strokes, prefix) else { return nil }
        return Array(strokes.dropFirst(count))
    }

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

    /// Verify against the entire last saved drawing, not just the checkpoint.
    /// An undo or a late correction to a previously journaled stroke must
    /// cause a full replacement even if the unchanged checkpoint still matches.
    static func cumulativeSuffix(_ drawing: PKDrawing, after savedNative: PKDrawing,
                                 keeping suffix: [PKStroke], origin: CGPoint) -> [PKStroke]? {
        let remaining = 128 - suffix.count
        guard remaining > 0, let additions = verifiedAppend(drawing, after: savedNative),
              additions.count <= remaining else { return nil }
        if origin == .zero { return suffix + additions }
        let tail = PKDrawing(strokes: additions).transformed(
            using: CGAffineTransform(translationX: -origin.x, y: -origin.y)).strokes
        guard tail.count == additions.count else { return nil }
        return suffix + tail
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
        let after = try withWriter {
            try requireJournalFiles(expected)
            #if DEBUG
            try beforeWrite?(.journal)
            #endif
            try bytes.write(to: journal, options: [.atomic, .completeFileProtectionUnlessOpen])
            return try journalFiles()
        }
        var committed = suffix
        // At most one bounded archive per editor. Large tails still use the original encoder.
        committed.archive = file.strokes.count <= 1_048_576 && after.base != nil && after.suffix != nil
            ? SuffixArchive(url: url, bookID: bookID, base: base, files: after, file: file) : nil
        return (after, committed)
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
    fileprivate func writeRevision(_ board: Board, sharePDF: Bool, expected: JournalFiles?,
                                   sharedRoot: URL) throws -> (checkpoint: UUID, files: JournalFiles) {
        guard Board.magnification.contains(board.zoom), abs(board.center.x) < 1e8,
              abs(board.center.y) < 1e8, board.blocks.count <= blockLimit, board.blocks.allSatisfy(\.valid),
              board.tools.valid else { throw CocoaError(.fileWriteUnknown) }
        try requireJournalFiles(expected)
        let base = UUID()
        let opening = PagedOpening.enabled && bookID != nil && !practiceLayout
            ? try? PagedOpening.capture(board) : nil
        let data = try Self.encode(board, audioFolder: audioFolder, baseline: base,
                                   shared: sharePDF && bookID != nil && !practiceLayout ? sharedRoot : nil, opening: opening)
        #if DEBUG
        try beforeWrite?(.checkpoint)
        #endif
        let files = try publishCheckpoint(data, expected: expected)
        if opening != nil { PagedOpening.remember(store: self, checkpoint: base, files: files) }
        return (base, files)
    }

    /// One commit point for editor checkpoints and remote merges. The captured
    /// receipt belongs to these bytes, not to a later, independently installed file.
    fileprivate func publishCheckpoint(_ bytes: Data, expected: JournalFiles?) throws -> JournalFiles {
        let fm = FileManager.default
        let parent = url.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        // Keep large byte writes outside the short reader/writer gate. A killed
        // process can leave a temporary replacement, never a half-visible board.
        var stagingDirectory: URL?, largeFile: URL?
        defer { if let stagingDirectory { try? fm.removeItem(at: stagingDirectory) } }
        if bytes.count >= 1_048_576 {
            let directory = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                       appropriateFor: parent, create: true)
            stagingDirectory = directory
            let file = directory.appendingPathComponent("checkpoint")
            try bytes.write(to: file, options: [.withoutOverwriting, .completeFileProtectionUnlessOpen])
            largeFile = file
        }
        return try withWriter {
            let before = try journalFiles()
            if let expected, expected != before { throw SaveConflict() }
            let predecessor = try before.base.map { _ in try stagePredecessor(hasJournal: before.suffix != nil) }
            defer {
                if let predecessor { try? fm.removeItem(at: predecessor.pointer) }
            }
            if let largeFile {
                // Both paths are on the same volume. rename(2) replaces the
                // name atomically, including the first save with no destination.
                guard Darwin.rename(largeFile.path, url.path) == 0 else {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
            } else {
                try bytes.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
            }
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
            return try journalFiles()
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
        return (pointer, old.map { recoveryBase($0.slot) } ?? previousURL)
    }

    // Automatic history shares immutable audio blobs with its own notebook.
    // Manual, sync and conflict snapshots keep separate retention policies.
    func archiveAutosave(now: Date = Date(), expected: JournalFiles? = nil) throws {
        guard let bookID else { return }
        let folder = url.deletingLastPathComponent().appending(path: "History").appending(path: bookID.uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])
            .filter { $0.lastPathComponent.contains("_auto_") && $0.pathExtension == "mwpk" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        let time = Int64(now.timeIntervalSince1970 * 1000)
        if let last = old.first?.lastPathComponent.split(separator: "_").first, let date = Int64(last),
           time >= date && time - date < 300_000 { return }
        let target = folder.appending(path: "\(time)_auto_\(UUID().uuidString).mwpk")
        // A delayed history callback must not label a newer checkpoint (or
        // only its base when it now has ink in the journal) as this revision.
        try withWriter {
            let current = try journalFiles()
            guard current.base != nil, current.suffix == nil,
                  expected == nil || expected == current else { throw SaveConflict() }
            try fm.linkItem(at: url, to: target)
        }
        var size = try target.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        for (index, item) in old.enumerated() {
            size += try item.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            if index >= 11 || size > 256 * 1024 * 1024 { try? fm.removeItem(at: item) }
        }
    }
}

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

@MainActor
final class Library: ObservableObject {
    @Published private(set) var books: [Notebook]
    @Published private(set) var current: Notebook
    @Published var problem: String?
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
        var next: [Notebook]
        do {
            next = try Self.index(at: destination)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            // The original single-notebook installation can have Notebook.mwpk
            // and no index. UUID-named notes/history indicate a real library,
            // not a fresh install. Do not invent new IDs or overwrite that
            // workspace's only index path before it can be recovered.
            try Self.requireFreshWorkspace(at: destination)
            let first = Notebook(id: UUID(), name: String(localized: "画板") + " 1",
                                 filename: "Notebook.mwpk",
                                 waitingForName: !FileManager.default.fileExists(atPath: destination.appending(path: "Notebook.mwpk").path),
                                 directory: destination)
            next = [first]
            try Self.write(next, to: destination)
        }
        guard let active = next.first(where: { !$0.archived }) else { throw CocoaError(.fileReadCorruptFile) }
        // Commit only after successful validation. All paths on pre-existing
        // controllers remain bound to the previous account's own directory.
        locked = false
        problem = nil
        directory = destination
        books = next
        current = active
        workspace = key
        opened = true
        Task { await BoardSearchIndex.shared.closeWorkspace() }
    }

    nonisolated private static func requireFreshWorkspace(at directory: URL) throws {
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

    nonisolated static func index(at directory: URL) throws -> [Notebook] {
        let data = try Data(contentsOf: directory.appending(path: "Library.json"))
        var result = try JSONDecoder().decode([Notebook].self, from: data)
        guard Set(result.map(\.id)).count == result.count,
              Set(result.map(\.filename)).count == result.count,
              result.allSatisfy({ $0.filename == "Notebook.mwpk" || $0.filename == $0.id.uuidString + ".mwpk" })
        else { throw CocoaError(.fileReadCorruptFile) }
        for i in result.indices { result[i].directory = directory }
        return result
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

    private static func write(_ next: [Notebook], to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let index = directory.appending(path: "Library.json")
        try JSONEncoder().encode(next).write(to: index, options: [.atomic, .completeFileProtectionUnlessOpen])
    }

    private func persist(_ next: [Notebook], preservingCurrent: Bool = false) throws {
        guard !locked, let active = next.first(where: { !$0.archived }),
              next.allSatisfy({ $0.directory == directory }),
              !preservingCurrent || active == current else { throw CocoaError(.fileWriteUnknown) }
        #if DEBUG
        try beforeIndexWrite?(next)
        #endif
        try Self.write(next, to: directory)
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
        let fm = FileManager.default
        let staging = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                 appropriateFor: directory, create: true)
        defer { try? fm.removeItem(at: staging) } // only our system-created transaction directory
        let staged = BoardStore(url: staging.appending(path: name), bookID: id)
        _ = try staged.writeRevision(board, sharePDF: UserDefaults.standard.bool(forKey: "shareLocalPDF"),
                                     expected: nil, sharedRoot: copy.store.assetFolder)
        return try copy.store.publishFreshRecovery(from: staged, clipDigests: digests) {
            try persist([copy] + books)
            return copy
        }
    }

    func create(_ board: Board, title: String, id: UUID = UUID()) throws {
        _ = try add(board, title: title, activate: true, id: id)
    }

    func importNote(_ board: Board, title: String, source: String) throws {
        guard !books.contains(where: { $0.notabilitySource == source }) else { return }
        _ = try add(board, title: title, activate: false, source: source)
    }

    private func add(_ board: Board, title: String, activate: Bool, source: String? = nil, id: UUID = UUID()) throws -> Notebook {
        var book = Notebook(id: id, name: title.isEmpty ? String(localized: "画板") + " \(books.count + 1)" : String(title.prefix(100)),
                            filename: id.uuidString + ".mwpk", directory: directory)
        book.notabilitySource = source
        book.waitingForName = activate && title.isEmpty && board.blocks.isEmpty && board.drawing.strokes.isEmpty
        try book.store.save(board)
        do { try persist(activate ? [book] + books : books + [book]) }
        catch {
            try? FileManager.default.removeItem(at: book.store.url)
            throw error
        }
        return book
    }

    struct History: Identifiable {
        let id: String
        let created: Date
        let size: Int
        let reason: String
        fileprivate let boardID: UUID
        fileprivate let folder: URL
    }

    private func historyFolder(for book: Notebook) -> URL {
        directory.appending(path: "History", directoryHint: .isDirectory)
            .appending(path: book.id.uuidString, directoryHint: .isDirectory)
    }

    func revisions() throws -> [History] {
        let folder = historyFolder(for: current)
        guard !locked else { throw CocoaError(.fileReadNoPermission) }
        // An unreadable history directory is not an empty history. Only ENOENT
        // means absent; do not follow a history-directory link or hide ENOTDIR.
        for directory in [folder.deletingLastPathComponent(), folder] {
            var metadata = stat()
            var path = directory.path
            // The URL has a directory hint; a trailing slash makes POSIX follow
            // even the final component of lstat. These are both non-root child paths.
            if path.hasSuffix("/") { path.removeLast() }
            let result = path.withCString { Darwin.lstat($0, &metadata) == 0 ? Int32(0) : errno }
            if result == ENOENT { return [] }
            guard result == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(result)) }
            guard metadata.st_mode & S_IFMT == S_IFDIR else { throw CocoaError(.fileReadNoPermission) }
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

    /// History never moves across workspace directories or inherits Drive consent.
    func snapshotHistory(reason: String, scene: Board? = nil, book: Notebook? = nil) throws {
        let target = book ?? current
        guard !locked, books.contains(target), ["manual", "merge", "conflict", "removed", "cloud"].contains(reason) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let storage = target.store
        let original = storage.url
        let requiresSavedSource = reason == "manual" && storage.requiresCheckpointOnOpen
        if requiresSavedSource, case nil = scene, try BoardFileVersion.File.optional(original) == nil {
            throw CocoaError(.fileReadNoSuchFile)
        }
        let folder = historyFolder(for: target)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let time = Int64(Date().timeIntervalSince1970 * 1000)
        let path = folder.appending(path: "\(time)_\(reason)_\(UUID().uuidString).mwpk")
        if let scene {
            try BoardStore.encode(scene).write(to: path, options: [.atomic, .completeFileProtectionUnlessOpen])
        } else if requiresSavedSource || FileManager.default.fileExists(atPath: original.path) {
            // If the source disappears after the required-file check, reading it
            // still fails below rather than synthesizing an empty manual entry.
            let shared = FileManager.default.fileExists(atPath: storage.assetFolder.path)
            if shared || !target.store.journalStamp.isEmpty || FileManager.default.fileExists(atPath: original.appendingPathExtension("audio").path) {
                try BoardStore.encode(target.store.load()).write(to: path, options: [.atomic, .completeFileProtectionUnlessOpen])
                return
            }
            // APFS clones avoid copying unchanged attachment bytes.
            try FileManager.default.copyItem(at: original, to: path)
        } else {
            try BoardStore(url: path).save(Board())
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
        let encoded = try BoardStore.encode(changed)
        _ = try BoardStore.decode(encoded)
        try snapshotHistory(reason: reason, book: expected)
        let old = books
        var updated = books
        updated[index].name = String(title.prefix(100))
        updated[index].waitingForName = false
        // The existing file always remains intact on failed atomic writes.
        // If saving fails, put the previous display name back, too.
        if old != updated { try persist(updated) }
        do {
            _ = try expected.store.publishCheckpoint(encoded, expected: files)
        } catch {
            if old != updated { try? persist(old) }
            throw error
        }
        if active { reload = UUID() }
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

    private func recoveryRoot(_ key: String) throws -> URL {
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

    nonisolated private static func checkRecoveryDirectory(_ url: URL) throws {
        let meta = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard meta.isSymbolicLink == false, meta.isDirectory == true else { throw CocoaError(.fileReadNoPermission) }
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

#if DEBUG && targetEnvironment(simulator)
// XCTest creates its own temporary library; only exact synthetic files inside
// that root can take part. The environment is never used as an arbitrary path.
struct OpeningUITestFixture {
    let a: UUID
    let b: UUID
    let root: URL
    let holdA: Bool

    private static let keys = ["MW_UI_OPENING_A", "MW_UI_OPENING_B", "MW_UI_OPENING_MODE"]
    static var isRequested: Bool {
        let env = ProcessInfo.processInfo.environment
        return keys.contains { env[$0] != nil }
    }

    static let active: Self? = {
        let env = ProcessInfo.processInfo.environment
        guard let rawA = env["MW_UI_OPENING_A"], let rawB = env["MW_UI_OPENING_B"],
              let a = UUID(uuidString: rawA), let b = UUID(uuidString: rawB),
              a.uuidString == rawA, b.uuidString == rawB, a != b,
              let mode = env["MW_UI_OPENING_MODE"], mode == "hold" || mode == "reopen" else { return nil }
        let root = FileManager.default.temporaryDirectory.appending(path: "MW-UI-Opening-" + rawA + "-" + rawB,
                                                                   directoryHint: .isDirectory)
        return .init(a: a, b: b, root: root, holdA: mode == "hold")
    }()

    func url(_ id: UUID) -> URL { root.appending(path: id.uuidString + ".mwpk") }
    func matches(_ store: BoardStore, book: UUID) -> Bool {
        store.bookID == book && store.url.standardizedFileURL == url(book).standardizedFileURL
    }
}
#endif

// Opt-in, bounded opening projection. The canonical archive still contains
// every original stroke and every object; no save API accepts ProjectedPages.
enum PagedOpening {
    static let flag = "PagedNotebookOpeningWindow"
    static var enabled: Bool { UserDefaults.standard.bool(forKey: flag) }
    static let budget = 2 * 1024 * 1024
    private static let inkLimit = 768 * 1024
    private struct Slot: Codable { let i: Int; let id: String }
    private struct Manifest: Codable {
        let version: Int
        let first: Int
        let sheets: [UUID]
        let slots: [Slot]
        let ink: Data
    }

    private static func supported(_ item: BoardBlock) -> Bool {
        guard item.webPages == nil, item.recording == nil, item.milesPaper == nil,
              item.documentInk?.isEmpty != false, item.rows.isEmpty else { return false }
        switch item.kind {
        case .text: return item.text.utf8.count <= 8192 && item.data == nil
        case .image: return item.milesPaper == nil && item.mathArchive == nil && item.diagram == nil
        case .pdf: return item.pdfSizes?.count == 1 && item.page == 0 && item.mode == "single"
            && item.pageInk?.isEmpty != false && item.notes.isEmpty
        default: return false
        }
    }

    static func capture(_ board: Board) throws -> Data? {
        guard let pages = board.pages, (24...1024).contains(pages.sheets.count),
              pages.valid, board.blocks.count <= 2048 else { return nil }
        let strokes = board.drawing.strokes
        guard strokes.count <= 32768, strokes.count >= 128 || board.blocks.count >= 24 else { return nil }
        let page = pages.index(board.center.y)
        guard pages.sheets.indices.contains(page) else { return nil } // virtual trailing sheet
        let range = max(0, page-1)...min(pages.sheets.count-1, page+1)
        let area = pages.frame(range.lowerBound).union(pages.frame(range.upperBound))
        var ink = [PKStroke](), points = 0
        for stroke in strokes where stroke.renderBounds.intersects(area) {
            let box = stroke.renderBounds
            guard let sheet = pages.ownedSheetIndex(for: box), range.contains(sheet),
                  ink.count < 384, stroke.path.count <= 8192 - points else { return nil }
            ink.append(stroke)
            points += stroke.path.count
        }
        var slots = [Slot](), bytes = 0
        for (i, b) in board.blocks.enumerated() {
            // Legacy multi-leaf strips can grow far beyond their stored frame.
            // Never enumerate thousands of PDF pages just to create a fast-open hint.
            guard (b.pdfSizes?.count ?? 0) <= 1 else { return nil }
            guard b.canvasBounds.intersects(area) else { continue }
            let cost = (b.data?.count ?? 0) + (b.thumbnail?.count ?? 0)
            guard let sheet = pages.ownedSheetIndex(for: b.canvasBounds), range.contains(sheet),
                  pages.index(b.frame.midY) == sheet,
                  supported(b), slots.count < 16, cost <= budget - bytes else { return nil }
            slots.append(Slot(i: i, id: b.id))
            bytes += cost
        }
        // Empty paper would not tell the reader anything while opening.
        guard !slots.isEmpty || !ink.isEmpty else { return nil }
        let bytesOfInk = try BoardStore.encode(Board(drawing: PKDrawing(strokes: ink)))
        guard bytesOfInk.count <= inkLimit else { return nil }
        let value = Manifest(version: 1, first: range.lowerBound, sheets: pages.sheets[range].map(\.id),
                             slots: slots, ink: bytesOfInk)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(value)
        return data.count <= inkLimit + 8192 ? data : nil
    }

    // Just a bounded admission hint. It contains no titles, paths or notebook
    // content. Never probe a legacy archive or a whiteboard on a cache miss.
    struct Ticket: Codable {
        let owner: String
        let checkpoint: UUID
        let file: BoardFileVersion.File
    }
    private static func identity(_ store: BoardStore) -> (key: String, owner: String)? {
        guard let id = store.bookID, !store.practiceLayout else { return nil }
        let owner = SHA256.hash(data: Data((store.url.standardizedFileURL.path + "/" + id.uuidString).utf8))
            .map { String(format: "%02x", $0) }.joined()
        return ("MWPagedOpeningHint1." + String(id.uuid.0 % 8), owner)
    }
    static func remember(store: BoardStore, checkpoint: UUID, files: BoardStore.JournalFiles) {
        guard let id = identity(store), files.suffix == nil, let file = files.base,
              let data = try? PropertyListEncoder().encode(Ticket(owner: id.owner, checkpoint: checkpoint, file: file))
        else { return }
        UserDefaults.standard.set(data, forKey: id.key)
    }
    static func ticket(store: BoardStore, files: BoardStore.JournalFiles) -> Ticket? {
        guard enabled, let id = identity(store), files.suffix == nil, let file = files.base,
              file.size <= 512 * 1024 * 1024,
              let data = UserDefaults.standard.data(forKey: id.key), data.count <= 2048,
              let ticket = try? PropertyListDecoder().decode(Ticket.self, from: data),
              ticket.owner == id.owner, ticket.file == file else { return nil }
        return ticket
    }

    private struct Envelope: Decodable {
        let version: Int
        let baseline: UUID
        let center: CGPoint
        let zoom: CGFloat
        let pages: NotePages
        let paper: Paper
        let openingPageWindow: Data
    }
    private static let checkpointKey = CodingUserInfoKey(rawValue: "MWPagedOpeningCheckpoint.v1")!

    // Decode the header and selected slots from the SAME root decoder. Asking
    // PropertyListDecoder to decode the entire mapped plist twice creates two
    // independent parser passes even if only a few blocks are instantiated.
    private struct OpeningArchive: Decodable {
        let header: Envelope
        let range: ClosedRange<Int>
        let window: Manifest
        let assets: [String: String]?
        var blocks = [BoardBlock]()
        enum Key: String, CodingKey { case blocks, assets }

        init(from decoder: Decoder) throws {
            let head = try Envelope(from: decoder)
            guard let expected = decoder.userInfo[PagedOpening.checkpointKey] as? UUID,
                  [4, 5].contains(head.version), head.baseline == expected,
                  Board.magnification.contains(head.zoom), head.center.x.isFinite, head.center.y.isFinite,
                  abs(head.center.x) < 1e8, abs(head.center.y) < 1e8,
                  (24...1024).contains(head.pages.sheets.count), head.pages.valid,
                  head.openingPageWindow.count <= PagedOpening.inkLimit + 8192 else { throw DocumentError.invalid }
            let m = try PropertyListDecoder().decode(Manifest.self, from: head.openingPageWindow)
            guard m.version == 1, m.ink.count <= PagedOpening.inkLimit, m.slots.count <= 16,
                  (1...3).contains(m.sheets.count), m.first >= 0,
                  m.first <= head.pages.sheets.count - m.sheets.count else { throw DocumentError.invalid }
            let selected = m.first...(m.first + m.sheets.count - 1)
            guard selected.contains(head.pages.index(head.center.y)),
                  head.pages.sheets[selected].map(\.id) == m.sheets else { throw DocumentError.invalid }
            header = head
            range = selected
            window = m
            let c = try decoder.container(keyedBy: Key.self)
            assets = try c.decodeIfPresent([String: String].self, forKey: .assets)
            guard (assets?.count ?? 0) <= 2048 else { throw DocumentError.invalid }
            if m.slots.isEmpty { return }
            var list = try c.nestedUnkeyedContainer(forKey: .blocks)
            guard let count = list.count, count <= 2048 else { throw DocumentError.invalid }
            for slot in m.slots {
                try Task.checkCancellation()
                guard slot.i >= list.currentIndex, slot.i < count else { throw DocumentError.invalid }
                while list.currentIndex < slot.i { _ = try list.superDecoder() }
                let b = try BoardBlock(from: list.superDecoder())
                guard b.id == slot.id, PagedOpening.supported(b) else { throw DocumentError.invalid }
                blocks.append(b)
            }
        }
    }

    struct CompleteReadBudget {
        private var retries = 2
        mutating func retry(after error: Error) -> Bool {
            guard error is BoardStore.SaveConflict, retries > 0 else { return false }
            retries -= 1
            return true
        }
    }

    /// A revision that moved during decode is not evidence of corruption. But
    /// any error from a stable revision, including missing/corrupt content, is
    /// returned unchanged. The caller still rechecks the receipt at admission.
    static func stableSnapshot<Revision: Equatable, Snapshot>(
        initial: Revision? = nil, observe: () throws -> Revision, read: () throws -> Snapshot
    ) throws -> (Snapshot, Revision) {
        try Task.checkCancellation()
        let revision = try initial ?? observe()
        let candidate = Result(catching: read)
        try Task.checkCancellation()
        guard try observe() == revision else { throw BoardStore.SaveConflict() }
        return (try candidate.get(), revision)
    }

    static func complete(_ store: BoardStore, initial: BoardStore.JournalFiles? = nil) throws -> (Board, BoardStore.JournalFiles) {
        try stableSnapshot(initial: initial, observe: store.journalFiles, read: store.load)
    }

    // Actor work executes off the editor's actor. Fast A→B navigation cannot
    // queue several simultaneous full PencilKit decodes under memory pressure.
    actor Loader {
        static let shared = Loader()
        #if DEBUG && targetEnvironment(simulator)
        private enum FixtureState: Equatable { case unused, held, returned, expired }
        private var fixtureState: FixtureState = .unused
        private var hold: CheckedContinuation<Bool, Never>?
        private var receipt: CheckedContinuation<Bool, Never>?
        private var awaitingHold: AsyncStream<Bool>.Continuation?
        private var deadline: Task<Void, Never>?

        // Only the seeded test notebook has a controlled late result. This suspension
        // follows the real decode and leaves the loader actor available to every other read.
        func complete(_ store: BoardStore) async throws -> (Board, BoardStore.JournalFiles) {
            let result = try PagedOpening.complete(store)
            guard let fixture = OpeningUITestFixture.active, fixture.holdA,
                  fixture.matches(store, book: fixture.a), fixtureState == .unused else { return result }
            fixtureState = .held
            let released = await withCheckedContinuation { continuation in
                hold = continuation
                awaitingHold?.yield(true)
                awaitingHold?.finish()
                awaitingHold = nil
                deadline = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(45)) } catch { return }
                    await self?.expireFixtureHold()
                }
            }
            deadline?.cancel()
            deadline = nil
            fixtureState = released ? .returned : .expired
            receipt?.resume(returning: released)
            receipt = nil
            // Return the captured result even when A's UI task was cancelled. The
            // normal caller must still reject it using its cancellation/owner checks.
            return result
        }

        func testFixtureHasHeldResult(_ store: BoardStore) async -> Bool {
            guard let fixture = OpeningUITestFixture.active, fixture.holdA,
                  fixture.matches(store, book: fixture.a) else { return false }
            if fixtureState == .held { return hold != nil }
            guard fixtureState == .unused, awaitingHold == nil else { return false }
            let (stream, continuation) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
            awaitingHold = continuation
            for await entered in stream { return entered }
            awaitingHold = nil
            return false
        }

        private func expireFixtureHold() {
            guard let waiting = hold else { return }
            hold = nil
            waiting.resume(returning: false)
        }

        func releaseFixtureAfterSaving(_ store: BoardStore) async -> Bool {
            guard let fixture = OpeningUITestFixture.active, fixture.holdA,
                  fixture.matches(store, book: fixture.b),
                  fixtureState == .held, let waiting = hold, receipt == nil else { return false }
            hold = nil
            return await withCheckedContinuation { continuation in
                receipt = continuation
                waiting.resume(returning: true)
            }
        }
        #else
        func complete(_ store: BoardStore) throws -> (Board, BoardStore.JournalFiles) {
            try PagedOpening.complete(store)
        }
        #endif
        func project(_ store: BoardStore, ticket: Ticket, files: BoardStore.JournalFiles) throws -> ProjectedPages {
            try Task.checkCancellation()
            return try PagedOpening.read(store: store, ticket: ticket, files: files)
        }
    }

    struct ProjectedPages {
        fileprivate let content: Board
        let range: ClosedRange<Int>
        @MainActor func renderer() -> NoteRenderer? {
            content.pages.map { NoteRenderer(content, pages: $0) }
        }
        var zoom: CGFloat { content.zoom }
        var center: CGPoint { content.center }
    }

    static func read(store: BoardStore, ticket: Ticket, files: BoardStore.JournalFiles) throws -> ProjectedPages {
        // Inode/mtime/size are content provenance, not workspace authority:
        // account copies or migrated notebooks can be hard-linked on disk.
        guard identity(store)?.owner == ticket.owner,
              files.base == ticket.file, files.suffix == nil, try store.journalFiles() == files else {
            throw BoardStore.SaveConflict()
        }
        try Task.checkCancellation()
        let source = try Data(contentsOf: store.url, options: .mappedIfSafe)
        let d = PropertyListDecoder()
        d.userInfo[checkpointKey] = ticket.checkpoint
        let selected = try d.decode(OpeningArchive.self, from: source)
        let head = selected.header, window = selected.window
        var blocks = selected.blocks, remaining = budget
        for i in blocks.indices {
            try Task.checkCancellation()
            if let key = selected.assets?[blocks[i].id] {
                guard blocks[i].kind == .pdf, blocks[i].data == nil else { throw DocumentError.invalid }
                blocks[i].data = try BoardStore.readShared(store.assetFolder, key: key, limit: remaining)
            }
            let cost = (blocks[i].data?.count ?? 0) + (blocks[i].thumbnail?.count ?? 0)
            guard cost <= remaining, blocks[i].valid,
                  let sheet = head.pages.ownedSheetIndex(for: blocks[i].canvasBounds),
                  selected.range.contains(sheet), head.pages.index(blocks[i].frame.midY) == sheet else { throw DocumentError.invalid }
            remaining -= cost
        }
        let ink = try BoardStore.readBackup(window.ink)
        let strokes = ink.drawing.strokes
        guard ink.pages == nil, ink.blocks.isEmpty, strokes.count <= 384,
              !strokes.isEmpty || !blocks.isEmpty else { throw DocumentError.invalid }
        var points = 8192
        for stroke in strokes {
            guard let sheet = head.pages.ownedSheetIndex(for: stroke.renderBounds),
                  selected.range.contains(sheet), stroke.path.count <= points else { throw DocumentError.invalid }
            points -= stroke.path.count
        }
        guard try store.journalFiles() == files else { throw DocumentError.invalid }
        return ProjectedPages(content: Board(drawing: ink.drawing, zoom: head.zoom, center: head.center,
                                             blocks: blocks, paper: head.paper, pages: head.pages), range: selected.range)
    }
}
