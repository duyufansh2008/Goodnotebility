import Darwin
import PDFKit
import PencilKit
import SwiftUI
#if DEBUG
import os

/// Opt-in, scoped to a single measured call. No notebook, path or content.
struct ShelfThumbnailMetrics: Encodable, Sendable {
    @TaskLocal static var meter: OSAllocatedUnfairLock<ShelfThumbnailMetrics>?
    enum Lookup: String, Encodable, Sendable { case miss, exact, carried, invalidated }
    var lookup: Lookup = .miss
    var baseReadBytes = 0, journalReadBytes = 0
    var baseDecodes = 0, journalDecodes = 0, encodedInkBytes = 0
}
#endif

/// The grid owns this worker, never the account, editor, or a process-wide singleton.
/// Replacing the grid on a workspace, lock or scene transition drops its cache.
actor ShelfThumbnailWorker {
    private final class Entry {
        let version: BoardFileVersion
        let image: UIImage?
        let pagedCover: CGRect?
        init(_ version: BoardFileVersion, _ image: UIImage?, pagedCover: CGRect?) {
            self.pagedCover = pagedCover
            self.version = version
            self.image = image
        }
    }
    private let entries = NSCache<NSString, Entry>()

    init() {
        entries.countLimit = 32
        entries.totalCostLimit = 6 * 1024 * 1024
    }

    // No suspension between decoding and rendering: at most one cover in flight per shelf.
    func image(for book: Notebook, dark: Bool) throws -> UIImage? {
        try Task.checkCancellation()
        let version = try BoardFileVersion(book)
        let key = (book.store.url.path + "/" + book.id.uuidString + (dark ? "/dark" : "/light")) as NSString
        if let entry = entries.object(forKey: key) {
            if entry.version == version {
                #if DEBUG
                ShelfThumbnailMetrics.meter?.withLock { $0.lookup = .exact }
                #endif
                return entry.image
            }
            // A renamed notebook has a new sync title digest, not a new cover.
            // Only a witnessed page projection (including a proven blank) may
            // cross versions; a failed render is not proof of an empty page.
            if let cover = entry.pagedCover, ShelfCheckpoint.withinBudget(version),
               (entry.version.journalFiles == version.journalFiles ||
                NotebookChangeSet.Ledger.shared.unchanged(.pagedCover(cover), book: book,
                    from: entry.version.journalFiles, through: version.journalFiles)),
               try BoardFileVersion(book) == version {
                let cost = entry.image?.cgImage.map { $0.bytesPerRow * $0.height } ?? 1
                entries.setObject(Entry(version, entry.image, pagedCover: cover), forKey: key, cost: cost)
                #if DEBUG
                ShelfThumbnailMetrics.meter?.withLock { $0.lookup = .carried }
                #endif
                return entry.image
            }
            #if DEBUG
            ShelfThumbnailMetrics.meter?.withLock { $0.lookup = .invalidated }
            #endif
        }
        var cover: CGRect?
        let image = try autoreleasepool {
            try ShelfCheckpoint.image(book.store, version: version, dark: dark) { cover = $0 }
        }
        try Task.checkCancellation()
        guard try BoardFileVersion(book) == version else { throw CancellationError() }
        let cost = (image?.cgImage).map { $0.bytesPerRow * $0.height } ?? 1
        entries.setObject(Entry(version, image, pagedCover: cover), forKey: key, cost: cost)
        return image
    }

    // Atomic checkpoint/journal replacement updates the directory. One cancellable
    // observer for visible cells; never poll, touch every notebook, or watch the editor.
    func changes(in directory: URL) -> AsyncStream<Bool> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let fd = open(directory.path, O_EVTONLY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { continuation.finish(); return }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .global(qos: .utility))
            source.setEventHandler { _ = continuation.yield(true) }
            source.setCancelHandler { _ = close(fd) }
            continuation.onTermination = { _ in source.cancel() }
            source.resume()
        }
    }
}

struct ShelfPreviewGrid<Content: View>: View {
    let directory: URL?
    let content: (ShelfThumbnailWorker, UInt) -> Content
    @State private var worker = ShelfThumbnailWorker()
    @State private var revision: UInt = 0

    init(directory: URL?, @ViewBuilder content: @escaping (ShelfThumbnailWorker, UInt) -> Content) {
        self.directory = directory
        self.content = content
    }

    var body: some View {
        content(worker, revision)
            .task {
                guard let directory else { return }
                let changes = await worker.changes(in: directory)
                for await _ in changes {
                    do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
                    revision &+= 1
                }
            }
    }
}

struct ShelfThumbnailTile: View {
    let book: Notebook
    let dark: Bool
    let worker: ShelfThumbnailWorker
    let revision: UInt
    let allowed: @MainActor () -> Bool
    @State private var image: UIImage?

    var body: some View {
        Color.clear.overlay {
            if let image {
                // The page is the cover. Show its full width and, for a tall
                // document, its heading rather than a tiny letterboxed page.
                GeometryReader { bounds in
                    let height = bounds.size.width * image.size.height / max(1, image.size.width)
                    Image(uiImage: image).resizable().interpolation(.medium)
                        .frame(width: bounds.size.width, height: height)
                        .frame(width: bounds.size.width, height: bounds.size.height,
                               alignment: height > bounds.size.height ? .top : .center)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .clipped()
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: revision, priority: .utility) {
            guard allowed() else { image = nil; return }
            do {
                try await LocalWorkScheduler.shared.checkpoint(.shelf)
                guard allowed() else { image = nil; return }
                let next = try await worker.image(for: book, dark: dark)
                guard !Task.isCancelled, allowed() else { return }
                image = next
            } catch {
                if !Task.isCancelled { image = nil }
            }
        }
        .onDisappear { image = nil }
    }
}

/// Read-only projection of the native archive. In particular it does not decode
/// Recording, invoke editor migrations, expand office packages, or resolve all PDFs.
enum ShelfCheckpoint {
    static let baseLimit = 32 * 1024 * 1024
    private static let journalLimit = 4 * 1024 * 1024
    private static let mediaLimit = 8 * 1024 * 1024

    private struct Header: Decodable {
        let version: Int
        let strokes: Data
        let zoom: CGFloat
        let center: CGPoint
        let baseline: UUID?
        let pages: NotePages?
    }

    /// The normal shelf accepts large trusted notebooks. For an external file
    /// check the serialized page count *before* synthesised array decoding.
    private struct PortableHeader: Decodable {
        let value: Header
        enum Keys: String, CodingKey { case version, strokes, zoom, center, baseline, assets, pages }
        enum PageKeys: String, CodingKey { case sheets }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            let version = try c.decode(Int.self, forKey: .version)
            guard [2, 4].contains(version), !c.contains(.baseline), !c.contains(.assets),
                  c.contains(.pages) == (version == 4) else { throw DocumentError.unsupported }
            if version == 4 {
                let p = try c.nestedContainer(keyedBy: PageKeys.self, forKey: .pages)
                let sheets = try p.nestedUnkeyedContainer(forKey: .sheets)
                guard let count = sheets.count, (1...512).contains(count) else { throw DocumentError.unsupported }
            }
            value = Header(version: version, strokes: try c.decode(Data.self, forKey: .strokes),
                           zoom: try c.decode(CGFloat.self, forKey: .zoom),
                           center: try c.decode(CGPoint.self, forKey: .center), baseline: nil,
                           pages: try c.decodeIfPresent(NotePages.self, forKey: .pages))
        }
    }

    private static let viewportKey = CodingUserInfoKey(rawValue: "shelf.viewport")!

    private static let portableKey = CodingUserInfoKey(rawValue: "preview.portable")!

    private struct Content: Decodable {
        let paper: Paper?
        let assets: [String: String]?
        var objects: [BoardBlock] = []
        var noStoredBlocks = false

        enum Fields: String, CodingKey { case paper, assets, blocks }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Fields.self)
            paper = try c.decodeIfPresent(Paper.self, forKey: .paper)
            let portable = decoder.userInfo[ShelfCheckpoint.portableKey] as? Bool == true
            guard !portable || !c.contains(.assets) else { throw DocumentError.unsupported }
            assets = try c.decodeIfPresent([String: String].self, forKey: .assets)
            guard let viewport = decoder.userInfo[ShelfCheckpoint.viewportKey] as? CGRect,
                  c.contains(.blocks) else { return }
            var list = try c.nestedUnkeyedContainer(forKey: .blocks)
            guard let count = list.count, count <= (portable ? 512 : 10_000) else { throw CocoaError(.fileReadCorruptFile) }
            noStoredBlocks = count == 0
            while !list.isAtEnd && (portable || objects.count < 12) {
                try Task.checkCancellation()
                if let b = try Self.object(list.superDecoder(), in: viewport, portable: portable) {
                    guard !portable || objects.count < 12 else { throw DocumentError.unsupported }
                    objects.append(b)
                }
            }
        }

        enum Keys: String, CodingKey { case kind, id, frame, rotation, text, color, size, rows, data, page, mode, pageInk, pdfSizes, thumbnail, recording }
        private static func object(_ decoder: Decoder, in world: CGRect, portable: Bool) throws -> BoardBlock? {
            let c = try decoder.container(keyedBy: Keys.self)
            let kind = try c.decode(BlockKind.self, forKey: .kind)
            if portable && (c.contains(.recording) || (kind != .text && kind != .sheet)) {
                // Do not read attachment data or recording metadata. Don't reveal writing
                // beneath a skipped object: refuse the preview if it could cover the excerpt.
                // Multi-page PDF strips can extend beyond the stored frame.
                guard kind != .pdf || !c.contains(.pdfSizes) else { throw DocumentError.unsupported }
                let box = try c.decode(CGRect.self, forKey: .frame)
                let angle = try c.decode(CGFloat.self, forKey: .rotation)
                guard !box.isNull, !box.isInfinite, box.midX.isFinite, box.midY.isFinite,
                      box.width > 0, box.height > 0, angle.isFinite else { throw DocumentError.invalid }
                let centered = CGRect(x: -box.width / 2, y: -box.height / 2, width: box.width, height: box.height)
                let bounds = centered.applying(.init(rotationAngle: angle)).offsetBy(dx: box.midX, dy: box.midY)
                guard !world.intersects(bounds) else { throw DocumentError.unsupported }
                return nil
            }
            guard [.image, .text, .sheet, .pdf, .video, .word, .presentation].contains(kind),
                  !c.contains(.recording) else { return nil }
            var b = BoardBlock(id: try c.decode(String.self, forKey: .id), kind: kind,
                               frame: try c.decode(CGRect.self, forKey: .frame),
                               rotation: try c.decode(CGFloat.self, forKey: .rotation))
            if kind == .pdf {
                b.page = try c.decode(Int.self, forKey: .page)
                b.mode = try c.decode(String.self, forKey: .mode)
                b.pdfSizes = try c.decodeIfPresent([CGSize].self, forKey: .pdfSizes)
            }
            // Validate the strip before traversing it. Skip media/markup payloads
            // completely for objects outside the cover and unsupported attachments.
            guard b.valid, b.isVisible(in: world) else { return nil }
            switch kind {
            case .text:
                b.text = String(try c.decode(String.self, forKey: .text).prefix(1000))
                b.color = try c.decode(String.self, forKey: .color)
                b.size = try c.decode(CGFloat.self, forKey: .size)
                guard !b.text.isEmpty else { return nil }
            case .sheet:
                // Use the normal table geometry for small sheets. Never flatten a
                // large table into a handful of misleadingly enlarged cells.
                var rows = try c.nestedUnkeyedContainer(forKey: .rows)
                guard let lineCount = rows.count, lineCount <= 12 else {
                    if portable { throw DocumentError.unsupported }
                    return nil
                }
                while !rows.isAtEnd {
                    var cells = try rows.nestedUnkeyedContainer()
                    guard let columnCount = cells.count, columnCount <= 8 else {
                        if portable { throw DocumentError.unsupported }
                        return nil
                    }
                    var row: [String] = []
                    while !cells.isAtEnd {
                        row.append(String(try cells.decode(String.self).prefix(48)))
                    }
                    b.rows.append(row)
                }
                guard b.rows.contains(where: { $0.contains(where: { !$0.isEmpty }) }) else { return nil }
            case .image, .pdf:
                b.data = try c.decodeIfPresent(Data.self, forKey: .data)
                if kind == .pdf { b.pageInk = try c.decodeIfPresent([Int: Data].self, forKey: .pageInk) }
            default:
                // Only a genuine saved first-page preview or poster, never a
                // video, reader or package decoder launched from the shelf.
                if kind != .video, try c.decode(Int.self, forKey: .page) != 0 { return nil }
                b.thumbnail = try c.decodeIfPresent(Data.self, forKey: .thumbnail)
                guard b.thumbnail != nil else { return nil }
            }
            return b.valid ? b : nil
        }
    }

    // Open a specific, non-symlink inode and enforce the byte budget even if
    // a concurrent writer swaps the file between the stat and the read.
    private static func read(_ url: URL, bytes: UInt64, limit: Int, localOnly: Bool = false) throws -> Data {
        guard bytes > 0, bytes <= UInt64(limit) else { throw CocoaError(.fileReadTooLarge) }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            // In the portable preview, a disappeared/replaced path is not
            // proof that the user refused permission. Keep the shelf's
            // established error contract for its own files.
            if localOnly, errno != EACCES && errno != EPERM { throw DocumentError.unsupported }
            throw CocoaError(.fileReadNoPermission)
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              (!localOnly || (info.st_flags & UInt32(SF_DATALESS)) == 0),
              info.st_size == Int64(bytes),
              let data = try handle.read(upToCount: Int(bytes) + 1), data.count == Int(bytes) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return data
    }

    static func withinBudget(_ version: BoardFileVersion) -> Bool {
        version.base.size <= UInt64(baseLimit) && (version.suffix?.size ?? 0) <= UInt64(journalLimit)
    }

    static func image(_ store: BoardStore, version: BoardFileVersion, dark: Bool,
                      pagedCover: (CGRect) -> Void = { _ in }) throws -> UIImage? {
        guard withinBudget(version) else { return nil }
        let data = try read(store.url, bytes: version.base.size, limit: baseLimit)
        #if DEBUG
        ShelfThumbnailMetrics.meter?.withLock { $0.baseReadBytes += data.count }
        #endif
        let decoder = PropertyListDecoder()
        let base = try decoder.decode(Header.self, from: data)
        guard (1...5).contains(base.version) else { return nil }
        var drawings = [try PKDrawing(data: base.strokes)]
        #if DEBUG
        ShelfThumbnailMetrics.meter?.withLock {
            $0.baseDecodes += 1
            $0.encodedInkBytes += base.strokes.count
        }
        #endif
        var zoom = base.zoom, center = base.center
        var matchingJournal = version.suffix == nil
        if let id = base.baseline, let suffix = version.suffix {
            let bytes = try read(store.url.appendingPathExtension("ink"), bytes: suffix.size, limit: journalLimit)
            #if DEBUG
            ShelfThumbnailMetrics.meter?.withLock { $0.journalReadBytes += bytes.count }
            #endif
            let prefix = Data(id.uuidString.utf8)
            guard bytes.count >= prefix.count,
                  UUID(uuidString: String(decoding: bytes.prefix(prefix.count), as: UTF8.self)) != nil
            else { throw CocoaError(.fileReadCorruptFile) }
            // A valid suffix from a replaced baseline is purposely ignored.
            if bytes.starts(with: prefix) {
                let delta = try decoder.decode(Header.self, from: Data(bytes.dropFirst(prefix.count)))
                guard delta.version == 2 else { return nil }
                drawings.append(try PKDrawing(data: delta.strokes))
                #if DEBUG
                ShelfThumbnailMetrics.meter?.withLock {
                    $0.journalDecodes += 1
                    $0.encodedInkBytes += delta.strokes.count
                }
                #endif
                matchingJournal = true
                center = delta.center
                zoom = delta.zoom
            }
        }
        return try render(base, drawings: drawings, zoom: zoom, center: center, data: data,
                          dark: dark, localAssetFolder: store.assetFolder) { cover in
            if matchingJournal { pagedCover(cover) }
        }
    }

    /// Portable archive only. No BoardStore.load, journal replay, asset folder,
    /// model calls, or full backup decode. This branch never runs on shelf scroll.
    enum PortableCoverError: Error, Equatable {
        case emptyFile, exceedsPreviewLimit
    }

    static func portableCover(_ url: URL) throws -> Data {
        guard url.isFileURL, url.pathExtension.lowercased() == "mwpk" else { throw DocumentError.unsupported }
        let limit = 8 * 1024 * 1024
        func localSize(_ source: URL) throws -> UInt64 {
            var info = stat()
            guard lstat(source.path, &info) == 0 else {
                if errno == EACCES || errno == EPERM { throw CocoaError(.fileReadNoPermission) }
                throw DocumentError.unsupported
            }
            guard (info.st_mode & S_IFMT) == S_IFREG,
                  (info.st_flags & UInt32(SF_DATALESS)) == 0 else { throw DocumentError.unsupported }
            if info.st_size == 0 { throw PortableCoverError.emptyFile }
            guard info.st_size > 0 else { throw DocumentError.unsupported }
            guard info.st_size <= Int64(limit) else { throw PortableCoverError.exceedsPreviewLimit }
            return UInt64(info.st_size)
        }
        _ = try localSize(url) // Do not request materialization of an offline file.
        var coordination: NSError?
        var outcome: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordination) { source in
            outcome = Result { try read(source, bytes: localSize(source), limit: limit, localOnly: true) }
        }
        if let coordination { throw coordination }
        guard let outcome else { throw DocumentError.invalid }
        let bytes = try outcome.get()
        try Task.checkCancellation()
        // Only the app's native binary plist. Bound the serialized object count as
        // well as the bytes before invoking the Foundation/PencilKit decoders.
        guard bytes.count >= 40, bytes.starts(with: Data("bplist00".utf8)) else { throw DocumentError.invalid }
        let trailer = bytes.suffix(32)
        let count = trailer.dropFirst(8).prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard (1...65_536).contains(count) else { throw DocumentError.unsupported }
        let base = try PropertyListDecoder().decode(PortableHeader.self, from: bytes).value
        guard base.strokes.count <= 1_048_576 else {
            throw DocumentError.unsupported
        }
        let drawing = try PKDrawing(data: base.strokes)
        let strokes = drawing.strokes
        guard strokes.count <= 2_048 else { throw DocumentError.unsupported }
        var remaining = 64_000
        for stroke in strokes {
            try Task.checkCancellation()
            guard stroke.path.count <= remaining else { throw DocumentError.unsupported }
            remaining -= stroke.path.count
        }
        guard let image = try render(base, drawings: [drawing], zoom: base.zoom, center: base.center,
                                     data: bytes, dark: false, localAssetFolder: nil),
              let png = image.pngData() else { throw DocumentError.unsupported }
        return png
    }

    private static func render(_ base: Header, drawings: [PKDrawing], zoom: CGFloat, center: CGPoint,
                               data: Data, dark: Bool, localAssetFolder: URL?,
                               pagedCover: (CGRect) -> Void = { _ in }) throws -> UIImage? {
        let decoder = PropertyListDecoder()
        let portable = localAssetFolder == nil
        decoder.userInfo[portableKey] = portable
        try Task.checkCancellation()
        guard base.pages?.valid != false, (base.pages != nil) == (base.version >= 4),
              Board.magnification.contains(zoom),
              abs(center.x) < 1e8, abs(center.y) < 1e8 else { return nil }
        let world = base.pages?.frame(0) ?? CGRect(x: center.x - 480 / zoom, y: center.y - 320 / zoom,
                                                      width: 960 / zoom, height: 640 / zoom)
        decoder.userInfo[viewportKey] = world
        let content = try decoder.decode(Content.self, from: data)
        let pixels = Documents.fit(world.size, in: portable ? CGSize(width: 768, height: 1086) : CGSize(width: 432, height: 336))
        let scale = pixels.width / world.width
        let paper = content.paper ?? .plain
        let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        var hasContent = false
        let image = UIGraphicsImageRenderer(size: pixels, format: format).image { out in
            let g = out.cgContext
            g.scaleBy(x: scale, y: scale)
            g.translateBy(x: -world.minX, y: -world.minY)
            if let pages = base.pages {
                NotePages.paint(Paper(pattern: pages.pattern(0), tone: paper.tone), in: world, context: g, traits: traits)
            } else {
                // Match the native desk's adaptive 24-point paper pitch, anchored
                // in world coordinates rather than in the thumbnail's top corner.
                g.setFillColor(paper.background.resolvedColor(with: traits).cgColor)
                g.fill(world)
                if paper.pattern != .blank {
                    var step: CGFloat = 24
                    while step * zoom < 12 { step *= 2 }
                    let shift: CGFloat = paper.pattern == .dots ? step / 2 : 0
                    let x0 = floor((world.minX - shift) / step) * step + shift
                    let y0 = floor((world.minY - shift) / step) * step + shift
                    let color = paper.marks.resolvedColor(with: traits).cgColor
                    g.setStrokeColor(color)
                    g.setFillColor(color)
                    g.setLineWidth(1.1 / zoom)
                    for y in stride(from: y0, through: world.maxY, by: step) {
                        if paper.pattern == .dots {
                            let radius = 1 / zoom
                            for x in stride(from: x0, through: world.maxX, by: step) {
                                g.addEllipse(in: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius))
                            }
                        } else {
                            g.move(to: CGPoint(x: world.minX, y: y)); g.addLine(to: CGPoint(x: world.maxX, y: y))
                        }
                    }
                    if paper.pattern == .grid {
                        for x in stride(from: x0, through: world.maxX, by: step) {
                            g.move(to: CGPoint(x: x, y: world.minY)); g.addLine(to: CGPoint(x: x, y: world.maxY))
                        }
                    }
                    if paper.pattern == .dots { g.fillPath() } else { g.strokePath() }
                }
            }
            var pdfsLeft = 2
            for b in content.objects {
                guard !Task.isCancelled else { break }
                g.saveGState()
                defer { g.restoreGState() }
                g.concatenate(b.worldToPDF.inverted())
                switch b.kind {
                case .text where !b.text.isEmpty:
                    let color = Paper.displayInk(UIColor(inkHex: b.color), dark: paper.isDark(in: traits))
                    (b.text as NSString).draw(in: b.frame, withAttributes: [.font: UIFont.systemFont(ofSize: b.size), .foregroundColor: color])
                    hasContent = true
                case .sheet:
                    g.saveGState()
                    g.clip(to: b.frame)
                    let layout = BoardTableLayout(rows: b.rows, frame: b.frame)
                    for (row, cells) in b.rows.enumerated() {
                        let font = UIFont.systemFont(ofSize: layout.fontSize, weight: row == 0 ? .semibold : .regular)
                        for col in 0..<layout.columns {
                            let cell = layout.cell(row, col)
                            g.setFillColor(BoardTableLayout.background(row).cgColor)
                            g.fill(cell)
                            g.setStrokeColor(UIColor.gray.withAlphaComponent(0.36).cgColor)
                            g.stroke(cell, width: 0.55)
                            if cells.indices.contains(col) {
                                (cells[col] as NSString).draw(in: layout.content(cell), withAttributes: [.font: font, .foregroundColor: UIColor.black])
                            }
                        }
                    }
                    g.restoreGState()
                    hasContent = true
                case .pdf where pdfsLeft > 0:
                    pdfsLeft -= 1
                    let shared = content.assets?[b.id]
                    let bytes = b.data ?? localAssetFolder.flatMap { folder in
                        shared.flatMap { try? BoardStore.readShared(folder, key: $0, limit: mediaLimit) }
                    }
                    guard let bytes, bytes.count <= mediaLimit, let pdf = try? Documents.extractionPDF(bytes) else { continue }
                    let leaves: [PDFPageStrip.Page] = b.pdfSizes == nil ? [(b.page, b.frame)] :
                        PDFPageStrip(b).visible(in: world.applying(b.worldToPDF))
                    for leaf in leaves.prefix(2) where !Task.isCancelled {
                        guard (0..<pdf.pageCount).contains(leaf.index) else { continue }
                        var single = b
                        single.page = leaf.index
                        if b.pdfSizes != nil { single.mode = "single" }
                        if let page = Documents.preview(single, maxSize: pixels, cachedPDF: pdf) {
                            page.draw(in: leaf.rect)
                            hasContent = true
                        }
                    }
                default:
                    guard let bytes = b.kind == .image ? b.data : b.thumbnail,
                          bytes.count <= mediaLimit, let img = Documents.thumbnail(bytes, maxPixel: 432) else { continue }
                    img.draw(in: b.frame)
                    hasContent = true
                }
            }
            for drawing in drawings where !Task.isCancelled && drawing.bounds.intersects(world) {
                let visible = drawing.strokes.filter { $0.renderBounds.intersects(world) }
                guard !visible.isEmpty else { continue }
                let layer = Paper.displayDrawing(PKDrawing(strokes: visible), dark: paper.isDark(in: traits))
                traits.performAsCurrent { layer.image(from: world, scale: scale).draw(in: world) }
                hasContent = true
            }
        }
        try Task.checkCancellation()
        // Valid, self-contained paged archives alone can certify a cover.
        // Only an explicitly empty block list and no rendered ink can certify
        // the placeholder. Failed/unsupported media or a skipped object cannot.
        if !portable, base.version == 4, base.baseline != nil, content.assets == nil,
           hasContent || content.noStoredBlocks {
            pagedCover(world)
        }
        return hasContent ? image : nil
    }
}
