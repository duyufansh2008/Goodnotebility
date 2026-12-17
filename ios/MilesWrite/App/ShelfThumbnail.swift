import Darwin
import PDFKit
import PencilKit
import SwiftUI

/// The grid owns this worker, never the account, editor, or a process-wide singleton.
/// Replacing the grid on a workspace, lock or scene transition drops its cache.
actor ShelfThumbnailWorker {
    private final class Entry {
        let version: BoardFileVersion
        let image: UIImage?
        init(_ version: BoardFileVersion, _ image: UIImage?) {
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
        let key = (book.store.url.path + (dark ? "/dark" : "/light")) as NSString
        if let entry = entries.object(forKey: key), entry.version == version { return entry.image }
        let image = try autoreleasepool {
            try ShelfCheckpoint.image(book.store, version: version, dark: dark)
        }
        try Task.checkCancellation()
        guard try BoardFileVersion(book) == version else { throw CancellationError() }
        let cost = (image?.cgImage).map { $0.bytesPerRow * $0.height } ?? 1
        entries.setObject(Entry(version, image), forKey: key, cost: cost)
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
                Image(uiImage: image).resizable().interpolation(.medium).scaledToFit()
                    .shadow(color: .black.opacity(0.17), radius: 2, y: 1)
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

    private static let viewportKey = CodingUserInfoKey(rawValue: "shelf.viewport")!

    private struct Content: Decodable {
        let paper: Paper?
        let assets: [String: String]?
        var objects: [BoardBlock] = []

        enum Fields: String, CodingKey { case paper, assets, blocks }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Fields.self)
            paper = try c.decodeIfPresent(Paper.self, forKey: .paper)
            assets = try c.decodeIfPresent([String: String].self, forKey: .assets)
            guard let viewport = decoder.userInfo[ShelfCheckpoint.viewportKey] as? CGRect,
                  c.contains(.blocks) else { return }
            var list = try c.nestedUnkeyedContainer(forKey: .blocks)
            guard let count = list.count, count <= 10_000 else { throw CocoaError(.fileReadCorruptFile) }
            while !list.isAtEnd && objects.count < 12 {
                try Task.checkCancellation()
                if let b = try Self.object(list.superDecoder(), in: viewport) { objects.append(b) }
            }
        }

        enum Keys: String, CodingKey { case kind, id, frame, rotation, text, color, size, rows, data, page, mode, pageInk, pdfSizes, thumbnail, recording }
        private static func object(_ decoder: Decoder, in world: CGRect) throws -> BoardBlock? {
            let c = try decoder.container(keyedBy: Keys.self)
            let kind = try c.decode(BlockKind.self, forKey: .kind)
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
                guard let lineCount = rows.count, lineCount <= 12 else { return nil }
                while !rows.isAtEnd {
                    var cells = try rows.nestedUnkeyedContainer()
                    guard let columnCount = cells.count, columnCount <= 8 else { return nil }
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
    private static func read(_ url: URL, bytes: UInt64, limit: Int) throws -> Data {
        guard bytes > 0, bytes <= UInt64(limit) else { throw CocoaError(.fileReadTooLarge) }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size == Int64(bytes),
              let data = try handle.read(upToCount: Int(bytes) + 1), data.count == Int(bytes) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return data
    }

    static func image(_ store: BoardStore, version: BoardFileVersion, dark: Bool) throws -> UIImage? {
        guard version.base.size <= UInt64(baseLimit), (version.suffix?.size ?? 0) <= UInt64(journalLimit) else { return nil }
        let data = try read(store.url, bytes: version.base.size, limit: baseLimit)
        let decoder = PropertyListDecoder()
        let base = try decoder.decode(Header.self, from: data)
        guard (1...5).contains(base.version) else { return nil }
        var drawings = [try PKDrawing(data: base.strokes)]
        var zoom = base.zoom, center = base.center
        if let id = base.baseline, let suffix = version.suffix {
            let bytes = try read(store.url.appendingPathExtension("ink"), bytes: suffix.size, limit: journalLimit)
            let prefix = Data(id.uuidString.utf8)
            guard bytes.count >= prefix.count,
                  UUID(uuidString: String(decoding: bytes.prefix(prefix.count), as: UTF8.self)) != nil
            else { throw CocoaError(.fileReadCorruptFile) }
            // A valid suffix from a replaced baseline is purposely ignored.
            if bytes.starts(with: prefix) {
                let delta = try decoder.decode(Header.self, from: Data(bytes.dropFirst(prefix.count)))
                guard delta.version == 2 else { return nil }
                drawings.append(try PKDrawing(data: delta.strokes))
                center = delta.center
                zoom = delta.zoom
            }
        }
        try Task.checkCancellation()
        guard base.pages?.valid != false, (base.pages != nil) == (base.version >= 4),
              Board.magnification.contains(zoom),
              abs(center.x) < 1e8, abs(center.y) < 1e8 else { return nil }
        let world = base.pages?.frame(0) ?? CGRect(x: center.x - 480 / zoom, y: center.y - 320 / zoom,
                                                      width: 960 / zoom, height: 640 / zoom)
        decoder.userInfo[viewportKey] = world
        let content = try decoder.decode(Content.self, from: data)
        let pixels = Documents.fit(world.size, in: CGSize(width: 432, height: 336))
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
                    let bytes = b.data ?? shared.flatMap { try? BoardStore.readShared(store.assetFolder, key: $0, limit: mediaLimit) }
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
        return hasContent ? image : nil
    }
}
