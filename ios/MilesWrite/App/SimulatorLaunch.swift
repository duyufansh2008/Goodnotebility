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
            try library.create(pagedExport ? Board.notebook() : Board(), title: "Opening fixture B", id: b)
        }
        guard [a, b].allSatisfy({ id in
            library.books.contains(where: { $0.id == id && !$0.archived && matches($0.store, book: id) })
        }) else { throw CocoaError(.fileReadCorruptFile) }
        return library
    }
}
enum SimulatorLaunch {
    @MainActor static func libraryIfRequested() -> Library? {
        let pdfExportUI = NotebookPDFExportUITestGate.isRequested
        if OpeningUITestFixture.isRequested || pdfExportUI {
            guard let fixture = OpeningUITestFixture.active,
                  !pdfExportUI || NotebookPDFExportUITestGate.matches(fixture),
                  let seeded = try? fixture.library(pagedExport: pdfExportUI) else {
                fatalError("Cannot prepare the isolated opening UI test fixture.")
            }
            return seeded
        }
        return nil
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
