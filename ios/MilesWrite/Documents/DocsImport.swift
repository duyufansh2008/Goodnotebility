import AVFoundation
import CoreGraphics
import CoreTransferable
import Darwin
import Foundation
import ImageIO
import PDFKit
import QuickLook
import QuickLookThumbnailing
import UIKit
import UniformTypeIdentifiers

enum DocumentError: String, CaseIterable, LocalizedError {
    case invalid = "文件损坏、加密或格式不匹配。"
    case large = "文件超过 128 MB 或解压后超过 192 MB，请拆分后导入。"
    case unsupported = "设备无法打开此格式，请转换文件格式后再试。"
    case goodnotesFormat = "不能直接导入 .goodnotes。请在 Goodnotes 导出 PDF 后重新导入。原有笔迹不能单独编辑，请保留原笔记。"
    case notabilityFormat = "不能直接导入 .note。请在 Notability 导出 PDF 后重新导入。原有笔迹不能单独编辑，录音不会随 PDF 导入。请保留原备份。"
    case spreadsheet = "可编辑表格支持 60 行、12 列，每格最多 240 个字符。"
    case residualInk = "局部擦除后的残留笔迹无法转换为 PDF 线条，请保留 .mwpk 原生备份。"
    case pdf = "请使用未锁定、最多 1000 页且页面尺寸正常的 PDF。"
    case pdfExtraction = "此 PDF 不允许复制内容。原件仍可阅读，但不能提取或发送页面。"
    case pdfPageInsertion = "此 PDF 不能拆页，但可以保留整份讲义。"
    case text = "请使用 UTF-8 或 UTF-16 编码的文本，每个文件最多 1.2 MB。"
    case slides = "演示文稿超过 120 页，请拆分后导入。"
    var errorDescription: String? { message(in: .main) }

    func message(in bundle: Bundle, notabilityDriveAvailable: Bool = false) -> String {
        let text = bundle.localizedString(forKey: rawValue, value: rawValue, table: nil)
        guard self == .notabilityFormat, notabilityDriveAvailable else { return text }
        let hint = "如果备份在已连接的 Google Drive，可在「设置 > 账户 > 从 Notability 备份导入」尝试读取可编辑笔迹。"
        return text + "\n\n" + bundle.localizedString(forKey: hint, value: hint, table: nil)
    }
}

/// An operation-scoped snapshot, independent of a document provider after the accessor returns.
struct CoordinatedImportSnapshot: Sendable {
    let file: URL
    private let directory: URL
    let providerDeclaresPDF: Bool

    func discard() { try? FileManager.default.removeItem(at: directory) }

    /// Caller owns any security scope. Never derive content from the original URL inside the accessor.
    static func make(_ selected: URL, limit: Int, oversized: Error, textLimit: Int? = nil) throws -> Self {
        try Task.checkCancellation()
        let name = selected.lastPathComponent
        guard selected.isFileURL, !name.isEmpty, name != ".", name != "..", !name.contains("/") else {
            throw DocumentError.invalid
        }
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [
            .posixPermissions: 0o700, .protectionKey: FileProtectionType.completeUnlessOpen
        ])
        let file = directory.appendingPathComponent(name, isDirectory: false)
        do {
            var error: NSError?
            var result: Result<Bool, Error>?
            NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: selected, options: .withoutChanges,
                                                            error: &error) { currentURL in
                result = Result {
                    try stream(currentURL, into: file, limit: limit, oversized: oversized, textLimit: textLimit)
                    // The private copy does not inherit the provider's type metadata.
                    guard selected.pathExtension.isEmpty else { return false }
                    let values = try? currentURL.resourceValues(forKeys: [.contentTypeKey])
                    return values?.contentType?.conforms(to: .pdf) == true
                }
            }
            if let error { throw error }
            guard let result else { throw DocumentError.invalid }
            let providerDeclaresPDF = try result.get()
            try Task.checkCancellation()
            return Self(file: file, directory: directory, providerDeclaresPDF: providerDeclaresPDF)
        } catch {
            try? fm.removeItem(at: directory)
            throw error
        }
    }

    // Inspect the inode that will actually be read, including when the caller already owns a temporary copy.
    fileprivate static func input(_ source: URL) throws -> (handle: FileHandle, size: Int64) {
        let fd = source.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              info.st_size > 0 else {
            try? input.close()
            throw DocumentError.invalid
        }
        return (input, info.st_size)
    }

    private static func stream(_ source: URL, into target: URL, limit: Int, oversized: Error, textLimit: Int?) throws {
        try Task.checkCancellation()
        let (input, size) = try Self.input(source)
        defer { try? input.close() }
        guard size <= Int64(limit) else { throw oversized }
        if let textLimit, size > Int64(textLimit) { throw DocumentError.text }
        try Data().write(to: target, options: [.withoutOverwriting, .completeFileProtectionUnlessOpen])
        let output = try FileHandle(forWritingTo: target)
        do {
            var remaining = Int(size)
            while remaining > 0 {
                try Task.checkCancellation()
                let count = min(1 << 20, remaining)
                let written = try autoreleasepool {
                    guard let bytes = try input.read(upToCount: count), !bytes.isEmpty
                    else { throw DocumentError.invalid }
                    try output.write(contentsOf: bytes)
                    return bytes.count
                }
                remaining -= written
            }
            // File providers can publish incomplete contents; never accept truncation or a longer file.
            guard try input.read(upToCount: 1)?.isEmpty != false else { throw DocumentError.invalid }
            try output.close()
        } catch {
            try? output.close()
            throw error
        }
    }
}

enum Documents {
    static let maxBytes = 128 * 1024 * 1024
    static let maxTextBytes = 1_200_000

    // Only reuse a copy with known provenance inside our temporary directory.
    // An open-in-place URL or a SwiftUI fileImporter selection always takes the coordinated path.
    static func importCopy(_ url: URL, limit: Int, ownedTemporaryCopy: Bool = false,
                           textLimit: Int? = nil) throws -> CoordinatedImportSnapshot? {
        guard url.isFileURL else { throw DocumentError.unsupported }
        if ownedTemporaryCopy {
            let temp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path
            if url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(temp + "/") { return nil }
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let oversized: Error = limit == maxBytes ? DocumentError.large : CocoaError(.fileReadTooLarge)
        return try CoordinatedImportSnapshot.make(url, limit: limit, oversized: oversized, textLimit: textLimit)
    }

    enum PDFPageInsertion: Equatable, Sendable {
        case allowed, unavailable, keepEncryptedOriginal
    }

    /// Presentation-only permissions, read from the same bytes as the block.
    /// The extra information is not part of the notebook's stored format.
    struct ImportCandidate: Sendable {
        let block: BoardBlock
        let pdfPageInsertion: PDFPageInsertion
        var allowsPDFPageInsertion: Bool { pdfPageInsertion == .allowed }

        // Build the entire notebook before the library publishes anything.
        // Preserve single-page bytes. Never split a protected multi-page file.
        func notebookFromPDF() throws -> Board {
            try Task.checkCancellation()
            guard block.kind == .pdf, let count = block.pdfSizes?.count,
                  (1...NotePages.limit).contains(count) else { throw DocumentError.pdf }
            var files: [BoardBlock]
            if count == 1 { files = [NotePages.singleImportPage(block)] }
            else {
                guard allowsPDFPageInsertion else { throw DocumentError.pdfPageInsertion }
                files = try NotePages.splitPDF(block)
            }
            guard files.count == count else { throw DocumentError.pdf }
            let pages = NotePages(sheets: files.map { _ in NotePages.Sheet() })
            for index in files.indices {
                try Task.checkCancellation()
                let box = pages.frame(index)
                files[index].center(at: CGPoint(x: box.midX, y: box.midY))
                guard files[index].valid else { throw DocumentError.pdf }
            }
            var notebook = Board.notebook()
            notebook.pages = pages
            notebook.blocks = files
            return notebook
        }

        fileprivate init(block: BoardBlock, pdfPageInsertion: PDFPageInsertion = .unavailable) {
            self.block = block
            self.pdfPageInsertion = pdfPageInsertion
        }
    }

    static func load(_ original: URL, ownedTemporaryCopy: Bool = false) async throws -> BoardBlock {
        try await loadForPlacement(original, ownedTemporaryCopy: ownedTemporaryCopy).block
    }

    static func loadForPlacement(_ original: URL, ownedTemporaryCopy: Bool = false) async throws -> ImportCandidate {
        let ext = original.pathExtension.lowercased()
        let textLimit = ["txt", "md", "csv", "tsv"].contains(ext) ? maxTextBytes : nil
        let copy = try await NotebookBackup.background {
            // Even picker-owned extensionless files need the provider type while coordinated.
            try importCopy(original, limit: maxBytes, ownedTemporaryCopy: ownedTemporaryCopy && !ext.isEmpty, textLimit: textLimit)
        }
        defer { copy?.discard() }
        try Task.checkCancellation()
        let url = copy?.file ?? original
        let handle: FileHandle, size: Int64
        do { (handle, size) = try CoordinatedImportSnapshot.input(url) }
        catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ELOOP) {
            throw DocumentError.invalid
        }
        defer { try? handle.close() }
        guard size <= Int64(maxBytes) else { throw DocumentError.large }
        if let textLimit, size > Int64(textLimit) { throw DocumentError.text }
        guard let data = try handle.read(upToCount: Int(size)), data.count == Int(size),
              try handle.read(upToCount: 1)?.isEmpty != false else { throw DocumentError.invalid }
        try Task.checkCancellation()
        let title = String(url.lastPathComponent.prefix(255))
        if let pdf = try importedPDFCandidate(named: title, ext: ext, providerDeclaresPDF: copy?.providerDeclaresPDF == true, data: data) {
            return pdf
        }
        var block = BoardBlock(kind: .image, title: title, data: data)
        var dimensions = CGSize(width: 540, height: 740)
        switch ext {
        case "txt", "md":
            block.kind = .text
            guard data.count <= maxTextBytes else { throw DocumentError.text }
            let encoding: String.Encoding = data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) ? .utf16 : .utf8
            guard let value = String(data: data, encoding: encoding), !value.contains("\0") else { throw DocumentError.text }
            block.text = value
            block.data = nil
            dimensions = CGSize(width: 500, height: min(800, max(120, 35 * CGFloat(value.count / 23 + 1))))
        case "xlsx", "csv", "tsv":
            block.kind = .sheet
            if ext == "xlsx" {
                let sheet = try DocumentPackage(data).workbook()
                block.rows = sheet.rows
                block.formulaCells = sheet.formulaCells
                block.numberCells = sheet.numberCells
            } else {
                block.rows = try delimited(data, separator: ext == "csv" ? "," : "\t")
            }
            dimensions = CGSize(width: max(280, CGFloat(block.rows.map(\.count).max() ?? 1) * 120),
                                height: max(100, CGFloat(block.rows.count + 1) * 40))
        case "epub":
            block.kind = .epub
            let book = try DocumentPackage(data).book()
            block.text = book.pages.joined(separator: "\u{c}")
            block.thumbnail = book.cover
            block.chapterNames = book.chapters
        case "ppt", "pptx", "doc", "docx":
            block.kind = ext.hasPrefix("ppt") ? .presentation : .word
            if ext.hasSuffix("x") {
                let package = try DocumentPackage(data)
                try package.validateOffice(slides: block.kind == .presentation)
                if let layout = try? package.officePages(slides: block.kind == .presentation) {
                    block.webPages = layout.map(\.preview)
                    block.text = layout.map(\.text).joined(separator: "\u{c}")
                    if let first = layout.first { dimensions = CGSize(width: first.preview.width, height: first.preview.height) }
                } else if let pages = try? package.officeText(slides: block.kind == .presentation) {
                    block.text = pages.joined(separator: "\u{c}")
                }
            } else if !data.starts(with: [0xd0,0xcf,0x11,0xe0,0xa1,0xb1,0x1a,0xe1]) {
                throw DocumentError.invalid
            }
            if block.webPages != nil { break }
            if block.kind == .presentation { dimensions = CGSize(width: 800, height: 450) }
            let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 1080, height: 1440),
                                                       scale: 1, representationTypes: .thumbnail)
            if let thumbnail = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
                block.thumbnail = thumbnail.uiImage.pngData()
            }
        case "mp4", "m4v", "mov", "webm", "ogv":
            block.kind = .video
            block.videoType = ["webm": "video/webm", "mov": "video/quicktime", "ogv": "video/ogg"][ext] ?? "video/mp4"
            let asset = AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
            let tracks = try await asset.loadTracks(withMediaType: .video)
            guard !tracks.isEmpty, try await asset.load(.isPlayable) else { throw DocumentError.unsupported }
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 1080, height: 1080)
            dimensions = CGSize(width: 800, height: 450)
            if let picture = try? await generator.image(at: .zero).image {
                let image = UIImage(cgImage: picture)
                dimensions = image.size
                block.thumbnail = image.jpegData(compressionQuality: 0.86)
            }
        case "jpg","jpeg","png","gif","heic","heif","avif","bmp","webp","tif","tiff":
            guard let image = thumbnail(data, maxPixel: 1800) else { throw DocumentError.invalid }
            dimensions = image.size
        case "goodnotes": throw DocumentError.goodnotesFormat
        case "note": throw DocumentError.notabilityFormat
        default: throw DocumentError.unsupported
        }
        try Task.checkCancellation()
        let scale = min(1, 900 / dimensions.width, 1280 / dimensions.height)
        block.frame.size = CGSize(width: max(1, dimensions.width * scale), height: max(1, dimensions.height * scale))
        return ImportCandidate(block: block)
    }

    static func importedPDF(named title: String, ext: String, providerDeclaresPDF: Bool, data: Data) throws -> BoardBlock? {
        try importedPDFCandidate(named: title, ext: ext, providerDeclaresPDF: providerDeclaresPDF, data: data)?.block
    }

    /// Do not reinterpret mismatched extensions, generic data or a type claim without PDF bytes.
    private static func importedPDFCandidate(named title: String, ext: String, providerDeclaresPDF: Bool, data: Data) throws -> ImportCandidate? {
        guard ext == "pdf" || (ext.isEmpty && providerDeclaresPDF) else { return nil }
        if ext.isEmpty && !DroppedAttachment.hasPDFHeader(data) { throw DocumentError.pdf }
        return try pdfForPlacement(named: title, data: data)
    }

    static func pdfForPlacement(named title: String, data: Data) throws -> ImportCandidate {
        let pdf = try document(data)
        var block = BoardBlock(kind: .pdf, title: title, data: data, pdfSizes: try pageSizes(pdf))
        block.updatePDFFrame()
        return ImportCandidate(block: block, pdfPageInsertion: pageInsertion(for: pdf))
    }

    /// Quoted fields may contain line breaks, doubled quotes or the delimiter itself.
    static func delimited(_ data: Data, separator: Character) throws -> [[String]] {
        guard data.count <= maxTextBytes, var text = String(data: data, encoding: .utf8), !text.contains("\0") else {
            throw DocumentError.text
        }
        if text.first == "\u{feff}" { text.removeFirst() }
        var rows = [[String]](), row = [String](), field = ""
        var quoted = false, ended = false
        func closeField() throws {
            guard row.count < 12, field.utf16.count <= 240 else { throw DocumentError.spreadsheet }
            row.append(field)
            field = ""
            ended = false
        }
        func closeRow() throws {
            try closeField()
            guard rows.count < 60 else { throw DocumentError.spreadsheet }
            rows.append(row)
            row = []
        }
        for c in text {
            if quoted {
                if c == "\"" { quoted = false; ended = true }
                else { field.append(c) }
            } else if c == separator {
                try closeField()
            } else if c.isNewline {
                try closeRow()
            } else if c == "\"" {
                guard field.isEmpty || ended else { throw DocumentError.invalid }
                if ended { field.append(c) }
                quoted = true
                ended = false
            } else {
                guard !ended else { throw DocumentError.invalid }
                field.append(c)
            }
        }
        guard !quoted else { throw DocumentError.invalid }
        if !row.isEmpty || !field.isEmpty || ended { try closeRow() }
        guard let width = rows.map(\.count).max() else { throw DocumentError.invalid }
        return rows.map { $0 + Array(repeating: "", count: width - $0.count) }
    }

    // One synchronous import can inspect the type and preview the same immutable bytes.
    static func imageSource(for data: Data) -> CGImageSource? {
        CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
    }

    static func thumbnail(_ data: Data, maxPixel: Int) -> UIImage? {
        guard let source = imageSource(for: data) else { return nil }
        return thumbnail(from: source, maxPixel: maxPixel)
    }

    static func thumbnail(from source: CGImageSource, maxPixel: Int) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, min(maxPixel, 4096)),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    static func document(_ data: Data?) throws -> PDFDocument {
        guard let data else { throw DocumentError.pdf }
        return try validatedPDF(PDFDocument(data: data))
    }

    /// Only pass the reader's own protected snapshot, never a mutable provider URL.
    static func readerPDF(snapshot: URL?, fallback data: Data?) throws -> PDFDocument {
        if let snapshot, let valid = try? validatedPDF(PDFDocument(url: snapshot)) { return valid }
        // The OS may purge temporary files; an already-open note still owns its original bytes.
        return try document(data)
    }

    private static func validatedPDF(_ candidate: PDFDocument?) throws -> PDFDocument {
        guard let pdf = candidate, !pdf.isLocked, (1...1000).contains(pdf.pageCount) else {
            throw DocumentError.pdf
        }
        return pdf
    }

    // Display and PDFView accessibility are independent of content extraction.
    // App search, OCR and online tutor attachments share the author's copy policy.
    static func permitsPDFExtraction(_ pdf: PDFDocument) -> Bool {
        !pdf.isLocked && pdf.allowsCopying
    }

    static func permitsPDFPageInsertion(_ pdf: PDFDocument) -> Bool {
        pageInsertion(for: pdf) == .allowed
    }

    static func pageInsertion(for pdf: PDFDocument) -> PDFPageInsertion {
        let quartz = pdf.documentRef
        // Splitting rewrites pages without the original encryption. PDFKit and
        // Core Graphics can both report assembly allowed for a restricted PDF.
        // Preserve the original instead; reading and copy policy are independent.
        if pdf.isEncrypted || quartz?.isEncrypted == true { return .keepEncryptedOriginal }
        guard quartz != nil, permitsPDFExtraction(pdf), pdf.allowsDocumentAssembly else { return .unavailable }
        return .allowed
    }

    static func extractionPDF(_ data: Data?) throws -> PDFDocument {
        let pdf = try document(data)
        guard permitsPDFExtraction(pdf) else { throw DocumentError.pdfExtraction }
        return pdf
    }

    // Sample the vertical bands occupied by embedded text. Checking only for
    // an empty string misses scans with a real-text header, footer or page number.
    static func needsPDFPageOCR(_ page: PDFPage) -> Bool {
        let count = page.numberOfCharacters
        guard count >= 96 else { return true }
        let paper = page.bounds(for: .cropBox)
        guard paper.height.isFinite, paper.height > 0 else { return false }
        var bands = Set<Int>()
        for index in stride(from: 0, to: count, by: max(1, count / 256)) {
            let box = page.characterBounds(at: index).intersection(paper)
            guard !box.isEmpty, !box.isNull else { continue }
            bands.insert(min(7, Int((box.midY - paper.minY) / paper.height * 8)))
            if bands.count >= 4 { return false }
        }
        return true
    }

    static func pageSize(_ page: PDFPage) -> CGSize {
        let size = page.bounds(for: .cropBox).size
        return page.rotation % 180 == 0 ? size : CGSize(width: size.height, height: size.width)
    }

    static func pageSizes(_ pdf: PDFDocument) throws -> [CGSize] {
        try (0..<pdf.pageCount).map { index in
            try Task.checkCancellation()
            guard let page = pdf.page(at: index) else { throw DocumentError.pdf }
            let size = pageSize(page)
            guard (0.01...32768).contains(size.width), (0.01...32768).contains(size.height)
            else { throw DocumentError.pdf }
            return size
        }
    }

    static func pageCount(_ block: BoardBlock) -> Int {
        switch block.kind {
        case .pdf: return block.pdfSizes?.count ?? (try? document(block.data).pageCount) ?? 0
        case .word, .presentation, .epub:
            if let pages = block.webPages { return pages.count }
            return block.text.utf8.reduce(1) { $1 == 12 ? $0 + 1 : $0 }
        default: return 1
        }
    }
}

// An elected, typed drop, not an editable notebook or a URL to open later.
// Core Transferable's received URL can disappear when the importing closure returns.
struct DroppedAttachment: Transferable {
    enum Contents: Sendable {
        case pdf([CGSize], Documents.PDFPageInsertion)
        case image(CGSize, String)
    }
    let data: Data
    let contents: Contents

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .pdf, shouldAttemptToOpenInPlace: false) { file in
            try receive(file.file, as: .pdf)
        }
        FileRepresentation(importedContentType: .image, shouldAttemptToOpenInPlace: false) { file in
            try receive(file.file, as: .image)
        }
    }

    static func receive(_ url: URL, as type: UTType) throws -> Self {
        guard url.isFileURL, type == .pdf || type == .image else { throw DocumentError.unsupported }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let descriptor = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        guard descriptor >= 0 else { throw DocumentError.invalid }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              info.st_size > 0 else { throw DocumentError.invalid }
        guard info.st_size <= Int64(Documents.maxBytes) else { throw DocumentError.large }
        // Even a source that grows after fstat cannot bypass the read limit.
        var bytes = Data()
        let expected = Int(info.st_size)
        while bytes.count < expected {
            try Task.checkCancellation()
            guard let chunk = try handle.read(upToCount: min(1 << 20, expected - bytes.count)), !chunk.isEmpty
            else { throw DocumentError.invalid }
            bytes.append(chunk)
        }
        guard try handle.read(upToCount: 1)?.isEmpty != false else { throw DocumentError.invalid }
        try Task.checkCancellation()
        if type == .pdf {
            guard hasPDFHeader(bytes) else { throw DocumentError.pdf }
            let pdf = try Documents.document(bytes)
            return Self(data: bytes, contents: .pdf(try Documents.pageSizes(pdf), Documents.pageInsertion(for: pdf)))
        }
        // Inspect dimensions without caching a decoded full-size image.
        let metadataOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = Documents.imageSource(for: bytes),
              let identifier = CGImageSourceGetType(source),
              let actual = UTType(identifier as String), actual.conforms(to: .image),
              let ext = actual.preferredFilenameExtension,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, metadataOptions) as? [CFString: Any],
              let w = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let h = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              (1...65536).contains(w.int64Value), (1...65536).contains(h.int64Value),
              w.int64Value * h.int64Value <= 120_000_000,
              let preview = Documents.thumbnail(from: source, maxPixel: 1800)
        else { throw DocumentError.invalid }
        return Self(data: bytes, contents: .image(preview.size, ext))
    }

    static func hasPDFHeader(_ data: Data) -> Bool {
        data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil
    }

    static func filename(_ suggestion: String?, ext: String) -> String {
        // The provider supplies a display suggestion, never a path or content type.
        let leaf = (suggestion ?? "").components(separatedBy: CharacterSet(charactersIn: "/\\:")).last ?? ""
        let stem = (leaf as NSString).deletingPathExtension.components(separatedBy: .controlCharacters).joined()
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return (stem.isEmpty ? (ext == "pdf" ? "PDF" : "Image") : String(stem.prefix(80))) + "." + ext
    }

    func block(named suggestion: String?) -> BoardBlock {
        importCandidate(named: suggestion).block
    }

    func importCandidate(named suggestion: String?) -> Documents.ImportCandidate {
        switch contents {
        case let .pdf(sizes, pageInsertion):
            var item = BoardBlock(kind: .pdf, title: Self.filename(suggestion, ext: "pdf"), data: data, pdfSizes: sizes)
            item.updatePDFFrame()
            return Documents.ImportCandidate(block: item, pdfPageInsertion: pageInsertion)
        case let .image(size, ext):
            let fit = Documents.fit(size, in: CGSize(width: 520, height: 620))
            let item = BoardBlock(kind: .image, title: Self.filename(suggestion, ext: ext),
                                  frame: CGRect(origin: .zero, size: fit), data: data)
            return Documents.ImportCandidate(block: item)
        }
    }
}

// Only the explicitly elected original PDF. Data is already the app's in-memory
// storage format: no temp export, mutable original URL or archive is transferred.
struct OriginalHandoutTransfer: Transferable {
    let filename: String
    let read: @MainActor @Sendable () throws -> Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .pdf) { (item: Self) in try await item.read() }
            .suggestedFileName { $0.filename }
    }
}
