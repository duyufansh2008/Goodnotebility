import XCTest
import UIKit
@testable import MilesWrite

extension DeskLifetimeTests {
    @MainActor
    func testExternalPDFBusyDeliveryKeepsFirstAndCanRetrySecondWithoutReplay() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        func source(_ title: String) throws -> (URL, Data) {
            let url = root.appending(path: title + ".pdf")
            let bytes = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 240, height: 320)).pdfData {
                $0.beginPage()
                (title as NSString).draw(at: CGPoint(x: 20, y: 20), withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
            }
            try bytes.write(to: url)
            return (url, bytes)
        }
        let (a, aBytes) = try source("First handout")
        let (b, bBytes) = try source("Second handout")
        let library = Library(root: root.appending(path: "Notes", directoryHint: .isDirectory))
        let original = library.current
        let navigation = ShelfNavigation()
        let scope = ShelfNavigation.Scope(workspace: library.workspace, generation: 1)
        navigation.transition(to: scope)
        var offer: IncomingNotebookPDF?
        var building = false
        func receive(_ url: URL) {
            guard navigation.admitPDF(url, ready: true, scope: scope, busy: offer != nil || building) else { return }
            offer = IncomingNotebookPDF(url: url, context: .init(book: library.current.id, workspace: scope.workspace,
                                                                generation: scope.generation), onShelf: true, category: nil)
        }

        receive(a)
        let first = try XCTUnwrap(offer)
        XCTAssertNil(navigation.pdfRetryNotice(in: scope))
        receive(b)
        let firstNotice = try XCTUnwrap(navigation.pdfRetryNotice(in: scope))
        XCTAssertEqual(offer?.id, first.id)
        XCTAssertEqual(offer?.url, a)
        XCTAssertEqual(library.current.id, original.id)
        XCTAssertNil(navigation.startupPDF)

        // First offer is now confirmed; the same refusal applies while preparing it.
        offer = nil
        building = true
        receive(b)
        let secondNotice = try XCTUnwrap(navigation.pdfRetryNotice(in: scope))
        XCTAssertNotEqual(firstNotice, secondNotice)
        navigation.dismissPDFRetryNotice(firstNotice, in: scope)
        XCTAssertEqual(navigation.pdfRetryNotice(in: scope), secondNotice)
        XCTAssertNil(offer)
        let (sceneA, titleA) = try await IncomingNotebookPDF.prepare(first.url)
        try library.create(sceneA, title: titleA)
        building = false
        let savedA = library.current
        XCTAssertNotEqual(savedA.id, original.id)
        XCTAssertEqual(savedA.name, "First handout")
        XCTAssertEqual(try savedA.store.load().blocks.first?.data, aBytes)
        XCTAssertEqual(navigation.pdfRetryNotice(in: scope), secondNotice)
        XCTAssertEqual(library.books.count, 2)
        navigation.dismissPDFRetryNotice(secondNotice, in: scope)

        // The rejected source was not queued. Only a fresh Files delivery opens it.
        XCTAssertNil(offer)
        XCTAssertNil(navigation.startupPDF)
        receive(b)
        let second = try XCTUnwrap(offer)
        XCTAssertEqual(second.url, b)
        XCTAssertNil(navigation.pdfRetryNotice(in: scope))
        let (sceneB, titleB) = try await IncomingNotebookPDF.prepare(second.url)
        try library.create(sceneB, title: titleB)
        let savedB = library.current
        let cold = Library(root: library.current.directory)
        XCTAssertEqual(savedB.name, "Second handout")
        XCTAssertNotEqual(savedB.id, savedA.id)
        XCTAssertEqual(cold.books.count, 3)
        XCTAssertEqual(try savedB.store.load().blocks.first?.data, bBytes)
        XCTAssertEqual(try savedA.store.load().blocks.first?.data, aBytes)
        XCTAssertEqual(try Data(contentsOf: a), aBytes)
        XCTAssertEqual(try Data(contentsOf: b), bBytes)
    }

    @MainActor
    func testExternalPDFBusyNoticeDoesNotCrossSceneOrWorkspaceAndStartupKeepsFirst() throws {
        let scope = ShelfNavigation.Scope(workspace: "guest", generation: 1)
        let next = ShelfNavigation.Scope(workspace: "other", generation: 2)
        let navigation = ShelfNavigation(), otherWindow = ShelfNavigation()
        navigation.transition(to: scope)
        otherWindow.transition(to: scope)
        let a = URL(fileURLWithPath: "/synthetic/First.pdf")
        let b = URL(fileURLWithPath: "/synthetic/Second.PDF")
        let notPDF = URL(fileURLWithPath: "/synthetic/NotPDF.mwpk")
        let remote = try XCTUnwrap(URL(string: "https://example.invalid/no.pdf"))
        XCTAssertFalse(navigation.admitPDF(notPDF, ready: true, scope: scope, busy: true))
        XCTAssertFalse(navigation.admitPDF(remote, ready: true, scope: scope, busy: true))
        XCTAssertFalse(navigation.admitPDF(a, ready: true, scope: nil, busy: true))
        XCTAssertNil(navigation.pdfRetryNotice(in: scope))
        XCTAssertFalse(navigation.admitPDF(a, ready: false, scope: nil, busy: false))
        XCTAssertFalse(navigation.admitPDF(b, ready: false, scope: nil, busy: false))
        XCTAssertEqual(navigation.startupPDF, a)
        XCTAssertNil(navigation.pdfRetryNotice(in: scope))

        XCTAssertFalse(navigation.admitPDF(b, ready: true, scope: scope, busy: false))
        let notice = try XCTUnwrap(navigation.pdfRetryNotice(in: scope))
        XCTAssertEqual(navigation.startupPDF, a)
        XCTAssertNil(navigation.pdfRetryNotice(in: next))
        XCTAssertNil(otherWindow.pdfRetryNotice(in: scope))
        navigation.startupPDF = nil
        XCTAssertTrue(navigation.admitPDF(a, ready: true, scope: scope, busy: false))
        XCTAssertEqual(navigation.pdfRetryNotice(in: scope), notice)
        navigation.transition(to: nil) // Data protection or locked account
        XCTAssertNil(navigation.pdfRetryNotice(in: scope))
        navigation.transition(to: scope)
        XCTAssertNil(navigation.pdfRetryNotice(in: scope))
        XCTAssertFalse(navigation.admitPDF(b, ready: true, scope: scope, busy: true))
        XCTAssertNotNil(navigation.pdfRetryNotice(in: scope))
        navigation.transition(to: next)
        XCTAssertNil(navigation.pdfRetryNotice(in: next))
        XCTAssertFalse(navigation.admitPDF(b, ready: true, scope: scope, busy: true))
        navigation.transition(to: scope)
        XCTAssertNil(navigation.pdfRetryNotice(in: scope))
    }
}
