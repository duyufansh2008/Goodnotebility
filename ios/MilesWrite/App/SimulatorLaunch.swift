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
            let points = [CGPoint(x: 95, y: 142), CGPoint(x: 120, y: 166)].enumerated().map { index, location in
                PKStrokePoint(location: location, timeOffset: Double(index) / 120, size: CGSize(width: 3, height: 3),
                              opacity: 1, force: 0.6, azimuth: 1, altitude: .pi / 2)
            }
            let ink = PKStroke(ink: PKInk(.pen, color: .black),
                               path: PKStrokePath(controlPoints: points, creationDate: Date()))
            try library.create(Board(drawing: PKDrawing(strokes: [ink])), title: "Opening fixture A", id: a)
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
            try library.create(scene, title: "Opening fixture B", id: b)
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

/// Synthetic scanned paper. Page 1 is a cover, pages 2–7 contain 30
/// multiple-choice questions and the remaining pages have written answers.
enum ExamUIData {
    static let question = "帮我把这张 PDF 所有的呢卷子里面所有的答案都给我用铅笔写在题号下面，然后在每段题下面呢去给我来一段小小的讲解吧，要中文的讲解，然后呢就是大概讲一下这道题为什么选这个包括怎么判断 然后做一些笔记吧，题上面你也可以做一些荧光笔的圈划什么的。"

    static func questions(on page: Int) -> [Int] {
        if page == 1 { return [] }
        if page > 7 { return [page + 23] }
        let start = 1 + (page - 2) * 5
        return Array(start..<(start + 5))
    }

    static func rows(_ page: Int) -> [[String: Any]] {
        questions(on: page).enumerated().map { index, id in
            let y = 44 + 181 * index
            let answer = id > 30 ? "Net profit increases" : (id == 15 ? "D" : "A")
            var row: [String:Any] = ["id":id, "quote":id, "target":[110,y,35,22], "answer":answer,
                    "reason":"利息计入其他收入", "answerSpace":[188,y+125,100,49],
                    "space":[560,y+103,354,60]]
            // Questions 14/15 already have blue choices and 14 has a highlighted stem.
            if id <= 30 && id != 14 && id != 15 { row["choiceBox"] = [173,y+44,23,17] }
            if id != 14 { row["highlightBox"] = [352,y+1,153,15] }
            else { row["highlightBox"] = "none"; row["choiceBox"] = "already marked" }
            return row
        }
    }

    @MainActor static func notebook() -> Board {
        var scene = Board.notebook()
        var pages = NotePages()
        pages.sheets = (0..<11).map { _ in NotePages.Sheet() }
        scene.pages = pages
        scene.zoom = 1.56
        scene.center = CGPoint(x:pages.frame(3).midX,y:pages.frame(3).maxY-255)
        let bounds = pages.frame(0)
        scene.blocks = (1...11).map { page in
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let scan = UIGraphicsImageRenderer(bounds:bounds,format:format).image { c in
                UIColor(white:0.91,alpha:1).setFill()
                c.fill(bounds)
                func printLine(_ text:String, _ x:CGFloat, _ y:CGFloat) {
                    (text as NSString).draw(at:CGPoint(x:x,y:y),withAttributes:[
                        .font:UIFont.systemFont(ofSize:15,weight:.medium),.foregroundColor:UIColor.black])
                }
                printLine("Accounting   /   Practice paper     \(page)",80,14)
                for (i,id) in questions(on:page).enumerated() {
                    let y = CGFloat(44+i*181)*bounds.height/1000
                    if id == 14 {
                        UIColor.yellow.setFill()
                        c.fill(CGRect(x:221,y:y,width:129,height:19))
                    }
                    printLine("\(id).",85,y)
                    printLine("What effect does interest income have on profit?",133,y)
                    if id <= 30 {
                        printLine("Gross profit                 Net profit",178,y+25)
                        for (j,letter) in ["A","B","C","D"].enumerated() {
                            let line = y + 48 + CGFloat(j)*21
                            let gross = j < 2 ? "unchanged" : "increases"
                            let net = j % 2 == 0 ? "increases" : "unchanged"
                            printLine(letter+".",134,line)
                            printLine(gross,178,line)
                            printLine(net,314,line)
                            if (id == 14 && j == 0) || (id == 15 && j == 3) {
                                UIColor.systemBlue.setStroke()
                                UIBezierPath(ovalIn:CGRect(x:125,y:line-1,width:31,height:21)).stroke()
                            }
                        }
                    }
                }
            }
            let bytes = UIGraphicsPDFRenderer(bounds:bounds).pdfData { c in
                c.beginPage()
                scan.draw(in:bounds)
            }
            return BoardBlock(kind:.pdf,title:"Accounting.pdf · \(page)",frame:pages.frame(page-1),
                              data:bytes,pdfSizes:[bounds.size])
        }
        return scene
    }
}

final class PaperUIRelay: URLProtocol, @unchecked Sendable {
    static let book = ProcessInfo.processInfo.environment["MW_UI_SCAN_BOOK"].flatMap(UUID.init(uuidString:))
    static let profile = try? TutorProfile(endpoint:"https://exam.invalid",key:UUID().uuidString,
                                           assistant:"fixture",naming:"fixture")
    override class func canInit(with request:URLRequest) -> Bool { true }
    override class func canonicalRequest(for request:URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        do {
            guard let url = request.url, url.host == "exam.invalid",
                  let token = request.value(forHTTPHeaderField:"X-Synthetic-Page"),
                  let page = Int(token), (1...11).contains(page) else { throw URLError(.unsupportedURL) }
            let json = try JSONSerialization.data(withJSONObject:ExamUIData.rows(page))
            let frame = try JSONSerialization.data(withJSONObject:["choices":[["delta":["content":String(decoding:json,as:UTF8.self)]]]])
            // Force page 4 to cross the previous 1 MiB wire threshold.
            let padding = page == 4 ? String(repeating:":" + String(repeating:" ",count:1024) + "\n",count:1024) : ""
            var data = Data((padding+"data: ").utf8)
            data.append(frame)
            data.append(Data("\n\ndata: [DONE]\n\n".utf8))
            let headers = ["Content-Type":"text/event-stream","Content-Length":String(data.count)]
            guard let reply = HTTPURLResponse(url:url,statusCode:200,httpVersion:"HTTP/1.1",headerFields:headers)
            else { throw URLError(.badServerResponse) }
            client?.urlProtocol(self,didReceive:reply,cacheStoragePolicy:.notAllowed)
            client?.urlProtocol(self,didLoad:data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self,didFailWithError:error) }
    }
}

enum SimulatorLaunch {
    @MainActor static func libraryIfRequested() -> Library? {
        if let id = PaperUIRelay.book {
            let root = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
            let library = Library(root:root)
            do { try library.create(ExamUIData.notebook(),title:"Accounting practice",id:id) }
            catch { fatalError("Unable to create synthetic paper") }
            UIPasteboard.general.string = ExamUIData.question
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
