#if DEBUG && targetEnvironment(simulator)
import UIKit

// Only a freshly seeded, paged B can receive the synthetic attachment.
// A second appearance or a cold reopen must use whatever was actually saved.
@MainActor
private enum PlacementUITestFixture {
    static var offered = false
    static var paletteTarget: String?
}

extension WritingDesk {
    func stagePlacementFixtureIfRequested() {
        guard !PlacementUITestFixture.offered, let fixture = OpeningUITestFixture.active,
              ProcessInfo.processInfo.environment["MW_UI_PLACEMENT_B"] == fixture.b.uuidString,
              NotebookPDFExportUITestGate.matches(fixture), library.workspace.isEmpty,
              book.id == fixture.b, fixture.matches(book.store, book: fixture.b),
              fixture.matches(board.store, book: fixture.b), openingOwner() != nil,
              board.ready, board.pages != nil, board.blocks.isEmpty, !showLibrary, !editorBusy else { return }
        PlacementUITestFixture.offered = true
        let destination = captureImportDestination()

        let bounds = CGRect(x: 0, y: 0, width: 188, height: 118)
        let pdf = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            for (index, equation) in ["F = ma", "p = mv"].enumerated() {
                context.beginPage()
                ("力学    /    0\(index + 1)" as NSString).draw(at: CGPoint(x: 16, y: 12), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: UIColor.systemBlue
                ])
                (equation as NSString).draw(at: CGPoint(x: 16, y: 44), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 23, weight: .medium), .foregroundColor: UIColor.black
                ])
            }
        }
        perform {
            let handout = try Documents.pdfForPlacement(named: "力学公式.pdf", data: pdf)
            try stageDocument(handout, destination: destination)
            PlacementUITestFixture.paletteTarget = handout.block.id
        }
    }
    // Exercise the same callback as a Pencil double tap, once, and only
    // for the exact synthetic document just offered to this temporary desk.
    func openPlacementFixturePalette(_ id: String?) {
        guard let id, id == PlacementUITestFixture.paletteTarget,
              imports.offer?.id == id, staged?.id == id, !showLibrary,
              book.id == OpeningUITestFixture.active?.b, openingOwner() != nil else { return }
        PlacementUITestFixture.paletteTarget = nil
        board.cursor.onAction?(.showColorPalette, nil, false)
    }
}
#endif
