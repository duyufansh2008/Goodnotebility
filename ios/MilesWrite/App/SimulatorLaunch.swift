import SwiftUI
import PencilKit
import PDFKit

#if DEBUG && targetEnvironment(simulator)
private extension OpeningUITestFixture {
    @MainActor func library(pagedExport: Bool) throws -> Library {
        let fm = FileManager.default
        if holdA {
            // UUID-pair directory must not exist; never rewrite an older fixture.
            if pagedExport, fm.fileExists(atPath: root.path) { throw CocoaError(.fileWriteFileExists) }
            try fm.createDirectory(at: root, withIntermediateDirectories: false)
        } else {
            let rootInfo = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard rootInfo.isDirectory == true, rootInfo.isSymbolicLink != true else {
                throw CocoaError(.fileReadNoPermission)
            }
            for member in [url(a), url(b), root.appending(path: "Library.json")] {
                let info = try member.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard info.isRegularFile == true, info.isSymbolicLink != true else {
                    throw CocoaError(.fileReadNoPermission)
                }
            }
        }
        let library = Library(root: root)
        guard library.workspace.isEmpty, library.workspaceIsReadable else { throw CocoaError(.fileReadNoPermission) }
        if holdA {
            let courses = !pagedExport && ProcessInfo.processInfo.environment["MW_UI_COURSE_B"] == b.uuidString
            if courses {
                let groupCategories = ProcessInfo.processInfo.environment["MW_UI_GROUP_CATEGORIES"] == b.uuidString
                for n in 1...12 {
                    try library.create(Board(), title: "自习 \(n)")
                    if groupCategories && n <= 7 {
                        try library.categorize(library.current, as: "Audit subject \(n)")
                    }
                }
            }
            let points = [CGPoint(x: 95, y: 142), CGPoint(x: 120, y: 166)].enumerated().map { index, location in
                PKStrokePoint(location: location, timeOffset: Double(index) / 120, size: CGSize(width: 3, height: 3),
                              opacity: 1, force: 0.6, azimuth: 1, altitude: .pi / 2)
            }
            let ink = PKStroke(ink: PKInk(.pen, color: .black),
                               path: PKStrokePath(controlPoints: points, creationDate: Date()))
            try library.create(Board(drawing: PKDrawing(strokes: [ink])), title: "Opening fixture A", id: a)
            if courses {
                try library.rename("课堂笔记")
                try library.categorize(library.current, as: "大学物理")
            }
            // Same opaque padding as the large-open component fixture. No app format
            // flags or timing changes; this legitimately reaches the real async reader.
            let archive = try PropertyListSerialization.propertyList(from: Data(contentsOf: url(a)),
                                                                       options: [], format: nil)
            guard var fields = archive as? [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
            fields["opaque"] = Data(repeating: 0xAD, count: 8 * 1024 * 1024)
            let bytes = try PropertyListSerialization.data(fromPropertyList: fields, format: .binary, options: 0)
            try bytes.write(to: url(a), options: .atomic)
            var scene = pagedExport ? Board.notebook() : Board()
            if let spread = ProcessInfo.processInfo.environment["MW_UI_SPREAD_B"] {
                guard !pagedExport, spread == b.uuidString else { throw CocoaError(.fileReadNoPermission) }
                scene.blocks = [try Self.spreadPDF()]
            }
            if let picture = ProcessInfo.processInfo.environment["MW_UI_PICTURE_B"] {
                guard !pagedExport, !courses, picture == b.uuidString, scene.blocks.isEmpty else {
                    throw CocoaError(.fileReadNoPermission)
                }
                let size = CGSize(width: 320, height: 240)
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                let data = UIGraphicsImageRenderer(size: size, format: format).pngData { renderer in
                    UIColor.white.setFill()
                    renderer.fill(CGRect(origin: .zero, size: size))
                    UIColor.systemBlue.setFill()
                    renderer.fill(CGRect(x: 30, y: 40, width: 160, height: 24))
                }
                var image = BoardBlock(kind: .image, title: "课堂样图.png",
                                       frame: CGRect(origin: .zero, size: size), data: data)
                image.center(at: CGPoint(x: 4096, y: 4096))
                guard image.valid else { throw CocoaError(.fileReadCorruptFile) }
                scene.blocks = [image]
            }
            try library.create(scene, title: "Opening fixture B", id: b)
            if ProcessInfo.processInfo.environment["MW_UI_LIVE_READ_REPORT"] == b.uuidString {
                guard !pagedExport, scene.pages == nil, scene.blocks.isEmpty else { throw CocoaError(.fileReadNoPermission) }
                let page = LiveDraftPage(workspace:library.workspace,book:b,sheet:nil,document:nil,page:nil,root:root)
                let entry = LiveDraftPage.Entry(id:UUID(),date:.now,text:"Recovered fixture 7",equation:"",table:nil)
                try page.save(entry)
                try Data([0xFF]).write(to:page.folder.appending(path:UUID().uuidString+".json"),options:.atomic)
            }
            if courses {
                try library.rename("课堂笔记")
                try library.categorize(library.current, as: "高等数学")
            }
        }
        guard [a, b].allSatisfy({ id in
            library.books.contains(where: { $0.id == id && !$0.archived && matches($0.store, book: id) })
        }) else { throw CocoaError(.fileReadCorruptFile) }
        return library
    }

    @MainActor private static func spreadPDF() throws -> BoardBlock {
        let bounds = CGRect(x: 0, y: 0, width: 480, height: 640)
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            for (index, text) in ["位移   Δx = x₂ − x₁", "速度   v = Δx / Δt", "加速度   a = Δv / Δt"].enumerated() {
                context.beginPage()
                ("运动学     /     0\(index + 1)" as NSString).draw(at: CGPoint(x: 38, y: 36), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 19, weight: .semibold), .foregroundColor: UIColor.systemBlue
                ])
                (text as NSString).draw(at: CGPoint(x: 38, y: 105), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 30, weight: .medium), .foregroundColor: UIColor.black
                ])
            }
        }
        var file = try Documents.pdfForPlacement(named: "运动学.pdf", data: data).block
        file.mode = ProcessInfo.processInfo.environment["MW_UI_SPREAD_WINDOW"] == "continuous" ? "double" : "flip"
        file.updatePDFFrame()
        file.center(at: CGPoint(x: 4096, y: 4096))
        return file
    }
}

private struct LastNotebookRemovalUITestFixture {
    private enum Mode: String { case fresh, reopen }
    private enum Fault: LocalizedError {
        case unexpectedProposal, beforeIndexWrite

        var errorDescription: String? {
            switch self {
            case .unexpectedProposal: "Unexpected last-notebook removal fixture proposal."
            case .beforeIndexWrite: "Last notebook fixture: index write failed."
            }
        }
    }

    private static let modeKey = "MW_UI_LAST_REMOVAL_MODE"
    private static let archivedKey = "MW_UI_LAST_REMOVAL_ARCHIVED"
    private static let currentKey = "MW_UI_LAST_REMOVAL_CURRENT"

    static var isRequested: Bool {
        let env = ProcessInfo.processInfo.environment
        return [modeKey, archivedKey, currentKey].contains { env[$0] != nil }
    }

    private static func canonicalID(_ value: String?) -> UUID? {
        guard let value, let id = UUID(uuidString: value), value == id.uuidString else { return nil }
        return id
    }

    private static func requireType(_ url: URL, _ type: FileAttributeType) throws {
        // Using the path without a trailing separator lets attributes reject symlinks.
        var path = url.path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        guard attributes[.type] as? FileAttributeType == type else {
            throw CocoaError(.fileReadNoPermission)
        }
    }

    private static func validateFiles(at root: URL, archived: Notebook, current: Notebook) throws {
        let fm = FileManager.default
        try requireType(root, .typeDirectory)
        let required = Set(["Library.json", archived.filename, current.filename])
        let currentSidecars = Set([
            ".ink", ".previous.slot", ".previous.0", ".previous.1",
            ".previous.0.ink", ".previous.1.ink"
        ].map { current.filename + $0 })
        let files = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        guard required.isSubset(of: Set(files.map(\.lastPathComponent))) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        for file in files {
            let name = file.lastPathComponent
            if required.contains(name) || currentSidecars.contains(name) {
                try requireType(file, .typeRegular)
            } else if name == "History" {
                // An ordinary save may create only this fixture notebook's autosave history.
                try requireType(file, .typeDirectory)
                for folder in try fm.contentsOfDirectory(at: file, includingPropertiesForKeys: nil) {
                    guard folder.lastPathComponent == current.id.uuidString else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    try requireType(folder, .typeDirectory)
                    for snapshot in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                        let name = snapshot.deletingPathExtension().lastPathComponent
                        let parts = name.split(separator: "_", omittingEmptySubsequences: false)
                        guard snapshot.pathExtension == "mwpk", parts.count == 3,
                              let time = Int64(parts[0]), time > 0, parts[1] == "auto",
                              canonicalID(String(parts[2])) != nil else { throw CocoaError(.fileReadCorruptFile) }
                        try requireType(snapshot, .typeRegular)
                    }
                }
            } else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
    }

    @MainActor static func library() throws -> Library {
        let env = ProcessInfo.processInfo.environment
        guard let rawMode = env[modeKey], let mode = Mode(rawValue: rawMode),
              let a = canonicalID(env[archivedKey]), let b = canonicalID(env[currentKey]), a != b else {
            throw CocoaError(.fileReadNoPermission)
        }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "LastNotebookRemovalUI-\(a.uuidString)-\(b.uuidString)", directoryHint: .isDirectory)
        let archived = Notebook(id: a, name: "Removal fixture A", filename: a.uuidString + ".mwpk",
                                archived: true, directory: root)
        let current = Notebook(id: b, name: "Removal fixture B", filename: b.uuidString + ".mwpk", directory: root)
        let initial = [current, archived]
        if mode == .fresh {
            // mkdir must succeed exclusively; nothing may be replaced in an existing fixture.
            try fm.createDirectory(at: root, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
            try requireType(root, .typeDirectory)
            let points = [CGPoint(x: 95, y: 142), CGPoint(x: 120, y: 166)].enumerated().map { index, location in
                PKStrokePoint(location: location, timeOffset: Double(index) / 120, size: CGSize(width: 3, height: 3),
                              opacity: 1, force: 0.6, azimuth: 1, altitude: .pi / 2)
            }
            let ink = PKStroke(ink: PKInk(.pen, color: .black),
                               path: PKStrokePath(controlPoints: points, creationDate: Date()))
            try archived.store.save(Board(), sharePDF: false)
            try current.store.save(Board(drawing: PKDrawing(strokes: [ink])), sharePDF: false)
            // Sole initial synthetic index. The test's removal still calls the real Library.
            try JSONEncoder().encode(initial).write(to: root.appending(path: "Library.json"),
                                                    options: [.atomic, .completeFileProtectionUnlessOpen])
        }
        try validateFiles(at: root, archived: archived, current: current)
        guard try Library.index(at: root) == initial,
              try archived.store.load().drawing.strokes.isEmpty,
              try current.store.load().drawing.strokes.count == 1 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let library = Library(root: root)
        guard library.workspace.isEmpty, library.workspaceIsReadable,
              library.books == initial, library.current == current else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if mode == .fresh {
            var removed = current
            removed.archived = true
            let finalTail = [removed, archived]
            library.beforeIndexWrite = { [weak library] next in
                // Other paths (including cancellation and ordinary saving) cannot consume the fault.
                guard next.contains(where: { $0.id == b && $0.archived }) else { return }
                guard let library, library.workspace.isEmpty, library.workspaceIsReadable,
                      library.current == current, library.books == initial, try Library.index(at: root) == initial,
                      let replacement = next.first, Array(next.dropFirst()) == finalTail,
                      !replacement.archived, replacement.directory == root, replacement.id != a, replacement.id != b,
                      replacement.filename == replacement.id.uuidString + ".mwpk" else { throw Fault.unexpectedProposal }
                try requireType(replacement.store.url, .typeRegular)
                let blank = try replacement.store.load()
                guard blank.drawing.strokes.isEmpty, blank.blocks.isEmpty, blank.pages == nil else {
                    throw Fault.unexpectedProposal
                }
                library.beforeIndexWrite = nil
                throw Fault.beforeIndexWrite
            }
        }
        return library
    }
}

enum SimulatorLaunch {
    @MainActor private static func performanceShelf(first: UUID, last: UUID) throws -> Library {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let library = Library(root: root)
        guard library.workspaceIsReadable, library.books.count == 1 else { throw CocoaError(.fileReadUnknown) }
        for i in 1...119 {
            let id = i == 119 ? first : (i == 1 ? last : UUID())
            let card = BoardBlock(kind: .text, frame: CGRect(x: 3920, y: 4020, width: 350, height: 150),
                                  text: "Example lesson \(i)")
            try library.create(Board(blocks: [card]), title: "Lesson \(i)", id: id)
        }
        return library
    }

    @MainActor static func libraryIfRequested() -> Library? {
        let env = ProcessInfo.processInfo.environment
        if env["MW_UI_SHELF_FIRST"] != nil || env["MW_UI_SHELF_LAST"] != nil {
            guard let raw = env["MW_UI_SHELF_FIRST"], let first = UUID(uuidString: raw),
                  let second = env["MW_UI_SHELF_LAST"],
                  let last = UUID(uuidString: second), first != last,
                  !OpeningUITestFixture.isRequested, !NotebookPDFExportUITestGate.isRequested,
                  !LastNotebookRemovalUITestFixture.isRequested,
                  let library = try? performanceShelf(first: first, last: last) else {
                fatalError("Cannot prepare isolated shelf benchmark.")
            }
            return library
        }
        if LastNotebookRemovalUITestFixture.isRequested {
            guard !OpeningUITestFixture.isRequested, !NotebookPDFExportUITestGate.isRequested,
                  let seeded = try? LastNotebookRemovalUITestFixture.library() else {
                fatalError("Cannot prepare the isolated last-notebook removal UI test fixture.")
            }
            return seeded
        }
        let pdfExportUI = NotebookPDFExportUITestGate.isRequested
        if OpeningUITestFixture.isRequested || pdfExportUI {
            guard let fixture = OpeningUITestFixture.active,
                  !pdfExportUI || NotebookPDFExportUITestGate.matches(fixture),
                  let seeded = try? fixture.library(pagedExport: pdfExportUI) else {
                fatalError("Cannot prepare the isolated opening UI test fixture.")
            }
            return seeded
        }
        guard ShelfWindowFixture.requested != nil else { return nil }
        do {
            let fm = FileManager.default
            let root = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let library = Library(root: root)
            guard library.workspaceIsReadable, library.workspace.isEmpty, library.books.count == 1 else {
                throw CocoaError(.fileReadUnknown)
            }
            try library.create(.notebook(), title: "Geometry", id: UUID())
            return library
        } catch {
            fatalError("Cannot prepare an isolated narrow shelf.")
        }
    }
}

// Constrain the actual shelf, including its scroll view. Do not resize the editor
// or claim this emulates a phone, system sheets, or a physical split-view window.
struct ShelfWindowFixture: ViewModifier {
    enum Size: String { case compact, accessible }
    static var requested: Size? {
        ProcessInfo.processInfo.environment["MW_UI_SHELF_WINDOW"].flatMap(Size.init(rawValue:))
    }

    func body(content: Content) -> some View {
        if let size = Self.requested {
            content
                .environment(\.horizontalSizeClass, .compact)
                .dynamicTypeSize(size == .compact ? .large : .accessibility2)
                .frame(width: size == .compact ? 320 : 375, height: 568)
                .clipped()
        } else {
            content
        }
    }
}

/// One first-page gate, only for the UUID bound to a newly seeded UI-test library.
@MainActor
enum NotebookPDFExportUITestGate {
    private static let key = "MW_UI_PDF_EXPORT_B"
    private static var firstTicket: UUID?

    static var isRequested: Bool { ProcessInfo.processInfo.environment[key] != nil }

    static func matches(_ fixture: OpeningUITestFixture) -> Bool {
        fixture.holdA && ProcessInfo.processInfo.environment[key] == fixture.b.uuidString
    }

    static func claim(_ ticket: UUID, book: Notebook, workspace: String) throws -> Bool {
        guard isRequested else { return false }
        guard let fixture = OpeningUITestFixture.active, matches(fixture), workspace.isEmpty,
              book.id == fixture.b, fixture.matches(book.store, book: fixture.b) else {
            throw CocoaError(.fileReadNoPermission)
        }
        guard firstTicket == nil else { return false }
        firstTicket = ticket
        return true
    }

    private struct Deadline: LocalizedError {
        nonisolated var errorDescription: String? { "PDF UI fixture timed out before cancellation." }
    }

    static func waitForCancel(_ ticket: UUID) async throws {
        guard firstTicket == ticket else { throw CocoaError(.fileReadNoPermission) }
        let (event, signal) = AsyncThrowingStream<Void, Error>.makeStream()
        let expired = Deadline()
        let watchdog = Timer(timeInterval: 20, repeats: false) { _ in
            signal.finish(throwing: expired)
        }
        RunLoop.main.add(watchdog, forMode: .common)
        defer {
            watchdog.invalidate()
            signal.finish()
        }
        // No success on elapsed time. The waiting iterator exits on Cancel,
        // or throws its bounded failure and leaves through normal cleanup.
        for try await _ in event {}
        try Task.checkCancellation()
    }
}

extension WritingDesk {
    func releaseOpeningFixture() {
        if let fixture = OpeningUITestFixture.active, fixture.holdA,
           fixture.matches(book.store, book: fixture.b), board.status == .saved,
           openingOwner() != nil, !showLibrary {
            Task {
                if await PagedOpening.Loader.shared.releaseFixtureAfterSaving(book.store) {
                    openingFixtureReturned = true
                }
            }
        }
    }
}

struct OpeningFixtureOverlay: ViewModifier {
    let book: Notebook
    let opening: Bool
    let shelf: Bool
    let returned: Bool
    @State private var held = false

    func body(content: Content) -> some View {
        content
            .task(id: opening) {
                if opening, let fixture = OpeningUITestFixture.active, fixture.holdA,
                   fixture.matches(book.store, book: fixture.a) {
                    held = await PagedOpening.Loader.shared.testFixtureHasHeldResult(book.store)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !shelf && (returned || (opening && held)) {
                    let phase = returned ? "returned" : "held"
                    Text(verbatim: phase)
                        .font(.system(size: 1))
                        .foregroundStyle(.clear)
                        .accessibilityIdentifier("opening-fixture-" + phase)
                        .allowsHitTesting(false)
                }
            }
    }
}
#endif
