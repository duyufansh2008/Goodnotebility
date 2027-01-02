import Combine
import PDFKit
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

final class TutorPlacementUIKitLifetimeTests: XCTestCase {
    @MainActor
    private func ticket(window: NSObject, presenter: NSObject, destination: NSObject) -> TutorPlacementUIKitHost.Ticket {
        let owner = TutorPlacementUIKitHost.Owner(visit: UUID(), generation: 1, workspace: "synthetic",
                                                  book: UUID(), directory: URL(fileURLWithPath: "/fixture"),
                                                  canvas: "fixture editor", editor: ObjectIdentifier(presenter))
        return .init(owner: owner, window: ObjectIdentifier(window), presenter: ObjectIdentifier(presenter),
                     destination: ObjectIdentifier(destination))
    }

    @MainActor
    func testUnsubmittedOfferDoesNotDisableTheDeskOrBlockFreshReservation() {
        let window = NSObject(), presenter = NSObject(), first = NSObject(), next = NSObject()
        let a = ticket(window: window, presenter: presenter, destination: first)
        let b = ticket(window: window, presenter: presenter, destination: next)
        var state = TutorPlacementUIKitHost.Lifetime()
        XCTAssertTrue(state.reserve(a))
        XCTAssertFalse(state.shielded)
        XCTAssertFalse(state.installedShield(a))
        XCTAssertTrue(state.reserve(b))
        XCTAssertFalse(state.didStart(a))
        XCTAssertFalse(state.withdrawUnsubmitted(a))
        XCTAssertTrue(state.withdrawUnsubmitted(b))
        XCTAssertNil(state.ticket)
    }

    @MainActor
    func testCancelledPresentationReleasesOnlyTheSameNativeAttempt() {
        let window = NSObject(), presenter = NSObject(), destination = NSObject()
        let a = ticket(window: window, presenter: presenter, destination: destination)
        let stale = ticket(window: NSObject(), presenter: presenter, destination: NSObject())
        var state = TutorPlacementUIKitHost.Lifetime()
        XCTAssertTrue(state.reserve(a))
        XCTAssertTrue(state.didStart(a))
        XCTAssertFalse(state.shielded, "Starting native animation does not claim that the physical input fence is installed")
        XCTAssertFalse(state.reserve(stale), "Synchronous responder work must not be allowed to replace a starting attempt")
        XCTAssertTrue(state.installedShield(a))
        XCTAssertFalse(state.presentationEnded(stale, completed: false))
        XCTAssertTrue(state.shielded)
        XCTAssertTrue(state.presentationEnded(a, completed: false))
        XCTAssertFalse(state.shielded)
        XCTAssertNil(state.ticket)
    }

    @MainActor
    func testCancelledDismissalAndWrongTicketDoNotOpenUnderlyingInput() {
        let window = NSObject(), presenter = NSObject(), destination = NSObject()
        let other = NSObject(), staleDestination = NSObject()
        let a = ticket(window: window, presenter: presenter, destination: destination)
        let b = ticket(window: other, presenter: presenter, destination: staleDestination)
        var state = TutorPlacementUIKitHost.Lifetime()
        XCTAssertTrue(state.reserve(a))
        XCTAssertTrue(state.didStart(a))
        XCTAssertTrue(state.installedShield(a))
        XCTAssertFalse(state.presentationEnded(a, completed: true), "A completed presentation retains its own fence")
        XCTAssertEqual(state.phase, .visible)
        XCTAssertFalse(state.dismissalEnded(a, completed: false))
        XCTAssertFalse(state.dismissalEnded(b, completed: true))
        XCTAssertTrue(state.shielded)
        XCTAssertTrue(state.dismissalEnded(a, completed: true))
        XCTAssertFalse(state.shielded)
        XCTAssertTrue(state.reserve(b))
        XCTAssertFalse(state.dismissalEnded(a, completed: true))
        XCTAssertEqual(state.ticket, b)
    }

    @MainActor
    func testOnlyTheAppearedOwnedBlankMayAbandonTheSoftReservation() {
        let window = NSObject(), foreignWindow = NSObject(), presenter = NSObject()
        let destination = NSObject(), foreignDestination = NSObject()
        let a = ticket(window: window, presenter: presenter, destination: destination)
        let matched = TutorPlacementUIKitHost.DestinationAppearance(
            destination: ObjectIdentifier(destination), activeChild: ObjectIdentifier(destination),
            window: ObjectIdentifier(window), presenterWindow: ObjectIdentifier(window))
        let unrelated = TutorPlacementUIKitHost.DestinationAppearance(
            destination: ObjectIdentifier(foreignDestination), activeChild: ObjectIdentifier(foreignDestination),
            window: ObjectIdentifier(window), presenterWindow: ObjectIdentifier(window))
        let unproven = TutorPlacementUIKitHost.DestinationAppearance(
            destination: ObjectIdentifier(destination), activeChild: ObjectIdentifier(destination),
            window: ObjectIdentifier(window), presenterWindow: ObjectIdentifier(foreignWindow))
        let detachedPresenter = TutorPlacementUIKitHost.DestinationAppearance(
            destination: ObjectIdentifier(destination), activeChild: ObjectIdentifier(destination),
            window: ObjectIdentifier(window), presenterWindow: nil)
        let detachedInOtherWindow = TutorPlacementUIKitHost.DestinationAppearance(
            destination: ObjectIdentifier(destination), activeChild: ObjectIdentifier(destination),
            window: ObjectIdentifier(foreignWindow), presenterWindow: nil)
        XCTAssertTrue(matched.ownsVisibleDestination(a))
        XCTAssertFalse(unrelated.ownsVisibleDestination(a))
        XCTAssertFalse(unproven.ownsVisibleDestination(a))
        XCTAssertTrue(detachedPresenter.ownsNeutralDestination(a))
        XCTAssertFalse(detachedPresenter.ownsVisibleDestination(a), "Detach is not evidence to admit actual content")
        XCTAssertFalse(detachedInOtherWindow.ownsNeutralDestination(a))
        XCTAssertFalse(unproven.ownsNeutralDestination(a))
        XCTAssertFalse(unrelated.ownsNeutralDestination(a))

        var state = TutorPlacementUIKitHost.Lifetime()
        XCTAssertTrue(state.reserve(a))
        XCTAssertTrue(state.withdrawUnsubmitted(a))
        XCTAssertTrue(state.reserve(a))
        XCTAssertTrue(state.didStart(a))
        XCTAssertTrue(state.installedShield(a))
        XCTAssertFalse(state.withdrawUnsubmitted(a), "Exact appearance for blank Close cannot release a hard gate")
        XCTAssertTrue(state.shielded)
    }

    @MainActor
    func testCurrentEditorAndWindowAreExplicitAndFactoryReentryCannotPublish() {
        let window = NSObject(), foreignWindow = NSObject(), editor = NSObject()
        let otherEditor = NSObject(), destination = NSObject()
        let a = ticket(window: window, presenter: editor, destination: destination)
        XCTAssertTrue(a.owner.ownsEditor(ObjectIdentifier(editor)))
        XCTAssertFalse(a.owner.ownsEditor(ObjectIdentifier(otherEditor)))
        XCTAssertTrue(a.permitsFocus(owner: a.owner, window: ObjectIdentifier(window), isForeground: true, continuous: true))
        XCTAssertFalse(a.permitsFocus(owner: a.owner, window: ObjectIdentifier(foreignWindow), isForeground: true, continuous: true))
        XCTAssertFalse(a.permitsFocus(owner: a.owner, window: ObjectIdentifier(window), isForeground: false, continuous: true))
        XCTAssertFalse(a.permitsFocus(owner: nil, window: ObjectIdentifier(window), isForeground: true, continuous: true))

        var currentWindow = ObjectIdentifier(window), produced = false
        let invalid = TutorPlacementUIKitHost.buildCurrentContent(
            isCurrent: { a.permitsFocus(owner: a.owner, window: currentWindow, isForeground: true, continuous: true) }
        ) {
            produced = true
            currentWindow = ObjectIdentifier(foreignWindow)
            return "synthetic view"
        }
        XCTAssertTrue(produced, "The factory really ran before the scope changed")
        XCTAssertNil(invalid, "Do not publish a factory result after its window changes")
        produced = false
        let wrongAtEntry = TutorPlacementUIKitHost.buildCurrentContent(
            isCurrent: { a.permitsFocus(owner: a.owner, window: currentWindow, isForeground: true, continuous: true) }
        ) {
            produced = true
            return "synthetic view"
        }
        XCTAssertFalse(produced)
        XCTAssertNil(wrongAtEntry)
    }

    @MainActor
    func testExactNativeLossCannotBeUndoneByReturningToTheSameWindow() {
        typealias Interval = TutorPlacementUIKitHost.NativeInterval
        let window = NSObject(), scene = NSObject(), anchor = NSObject(), unrelated = NSObject()
        let original = Interval.Identity(window: ObjectIdentifier(window), scene: ObjectIdentifier(scene),
                                         anchor: ObjectIdentifier(anchor))
        let foreign = ObjectIdentifier(unrelated)

        let losses: [Interval.Loss] = [.window(original.window), .scene(original.scene), .anchor(original.anchor)]
        for loss in losses {
            var interval = Interval(original)
            XCTAssertTrue(interval.permits(original))
            XCTAssertFalse(interval.interrupt(.window(foreign)))
            XCTAssertFalse(interval.interrupt(.scene(foreign)))
            XCTAssertFalse(interval.interrupt(.anchor(foreign)))
            XCTAssertTrue(interval.permits(original), "Another window, scene or mount must not revoke this one")
            XCTAssertTrue(interval.interrupt(loss))
            XCTAssertFalse(interval.permits(original), "The same identities returning cannot revive a lost interval")
            XCTAssertFalse(interval.interrupt(loss), "Cleanup is requested only once")
        }

        var active = Interval(original)
        let staleResult = TutorPlacementUIKitHost.buildCurrentContent(isCurrent: { active.permits(original) }) {
            XCTAssertTrue(active.interrupt(.scene(original.scene)))
            return "a synthetic view"
        }
        XCTAssertNil(staleResult, "Identical identities after synchronous native loss cannot publish content")
        XCTAssertTrue(Interval(original).permits(original), "Only a newly created attempt can start another interval")
    }

    @MainActor
    func testRevokedPresentationCannotRestoreFocusAfterItsOriginalWindowReturns() {
        typealias Interval = TutorPlacementUIKitHost.NativeInterval
        let window = NSObject(), scene = NSObject(), anchor = NSObject(), destination = NSObject()
        let a = ticket(window: window, presenter: anchor, destination: destination)
        let original = Interval.Identity(window: ObjectIdentifier(window), scene: ObjectIdentifier(scene),
                                         anchor: ObjectIdentifier(anchor))
        func canRestoreFocus(_ interval: Interval) -> Bool {
            a.permitsFocus(owner: a.owner, window: original.window, isForeground: true,
                           continuous: interval.permits(original))
        }

        // On ordinary Close, the same native observation can still affirm the
        // unchanged owner/window. Explicit revocation ends it before unsubscribing.
        let normalClose = Interval(original)
        XCTAssertTrue(canRestoreFocus(normalClose))
        var revoked = Interval(original)
        XCTAssertTrue(canRestoreFocus(revoked))
        revoked.revoke()
        XCTAssertFalse(canRestoreFocus(revoked), "An exact foreground return does not revive a revoked interval")

        var lifetime = TutorPlacementUIKitHost.Lifetime()
        XCTAssertTrue(lifetime.reserve(a))
        XCTAssertTrue(lifetime.didStart(a))
        XCTAssertTrue(lifetime.installedShield(a))
        XCTAssertFalse(lifetime.presentationEnded(a, completed: true))
        XCTAssertFalse(lifetime.dismissalEnded(a, completed: false))
        XCTAssertTrue(lifetime.shielded, "Revocation does not release the native input fence")
        XCTAssertTrue(lifetime.dismissalEnded(a, completed: true))
        XCTAssertFalse(canRestoreFocus(revoked), "The real terminal does not restore authority")
    }

    @MainActor
    func testMountedPDFPublicationAcceptsOnlyItsAcknowledgedSingleLeafUpdate() {
        let frame = CGRect(x: 0, y: 0, width: 100, height: 150)
        // Value snapshots for the publication gate, not a claim to verify PDF
        // parsing, user intent, or a real checkpoint in this UIKit test group.
        let a = BoardBlock(kind: .pdf, title: "same", frame: frame, data: Data([1]))
        let b = BoardBlock(kind: .pdf, title: "same", frame: frame, data: Data([2]))
        var annotated = a
        annotated.setReaderMarkup(Data([7]), at: 1)
        let before = [a, b], own = [annotated, b]

        func review() -> TutorPlacementUIKitHost.PDFPublication {
            .init(before: before, source: a.id, leaf: 1)
        }

        var ready = review()
        XCTAssertFalse(ready.observe(before))
        XCTAssertTrue(ready.begin())
        XCTAssertTrue(ready.canWrite)
        XCTAssertFalse(ready.observe(own), "The synchronous willSet must not dismiss the preview")
        XCTAssertFalse(ready.canWrite, "An emission before actual commit prevents a new admission")
        XCTAssertTrue(ready.finish(acknowledged: true, current: own))
        XCTAssertFalse(ready.begin(), "An acknowledged selection cannot be used twice")

        var old = review()
        XCTAssertTrue(old.observe(own), "Before confirmation this is a competing change")
        XCTAssertFalse(old.begin())

        var unknown = review()
        XCTAssertTrue(unknown.begin())
        XCTAssertFalse(unknown.observe(own))
        XCTAssertFalse(unknown.finish(acknowledged: false, current: own))
        XCTAssertFalse(unknown.begin())

        var extra = review()
        XCTAssertTrue(extra.begin())
        XCTAssertFalse(extra.observe(own))
        XCTAssertFalse(extra.observe(own))
        XCTAssertFalse(extra.finish(acknowledged: true, current: own), "An extra publication isn't our single update")

        var wrongPage = review()
        var otherLeaf = a
        otherLeaf.setReaderMarkup(Data([7]), at: 0)
        XCTAssertTrue(wrongPage.begin())
        XCTAssertFalse(wrongPage.observe([otherLeaf, b]))
        XCTAssertFalse(wrongPage.finish(acknowledged: true, current: [otherLeaf, b]))

        var foreign = review()
        var another = b
        another.title = "not the same live board"
        XCTAssertTrue(foreign.begin())
        XCTAssertFalse(foreign.observe([annotated, another]))
        XCTAssertFalse(foreign.finish(acknowledged: true, current: [annotated, another]))
    }

    @MainActor
    func testNativePDFConfirmControlIsSingleUseAndCannotBeBorrowed() {
        typealias Control = TutorPlacementUIKitHost.PDFConfirmControl
        let other = UIButton(type: .system)
        var fired = 0
        let actual = Control(title: "Confirm") { native in
            XCTAssertFalse(native === other)
            fired += 1
            native.sendActions(for: .primaryActionTriggered) // A reentrant activation cannot repeat.
        }
        XCTAssertFalse(actual.matches(other))
        other.sendActions(for: .primaryActionTriggered)
        XCTAssertEqual(fired, 0)
        actual.button.sendActions(for: .primaryActionTriggered)
        XCTAssertEqual(fired, 1)
        XCTAssertFalse(actual.button.isEnabled)
        actual.button.sendActions(for: .primaryActionTriggered)
        XCTAssertEqual(fired, 1)

        let retired = Control(title: "Confirm") { _ in XCTFail("An old native control cannot confirm") }
        retired.retire()
        XCTAssertFalse(retired.button.isEnabled)
        retired.button.sendActions(for: .primaryActionTriggered)
    }

    @MainActor
    func testVisiblePDFSelectionRequiresTheSameMountLayoutAndExactText() {
        typealias Selection = TutorPlacementUIKitHost.PDFDisplayedSelection
        let raster = NSObject()
        let oldLayout = UUID()
        let frame = CGRect(x: 0, y: 0, width: 120, height: 200)
        let area = CGRect(x: 15, y: 28, width: 80, height: 40)
        func selection(layout: UUID? = nil, selected: CGRect? = nil,
                       answer: String = "A B") -> Selection {
            .init(layout: layout ?? oldLayout, raster: ObjectIdentifier(raster), fittedPage: frame,
                  selectedInSurface: selected ?? area, selectedWorld: area, visibleAnswerUTF8: Data(answer.utf8))
        }
        let original = selection()
        XCTAssertEqual(original, selection())
        XCTAssertNotEqual(original, selection(layout: UUID()), "A new fit may have identical numeric bounds")
        XCTAssertNotEqual(original, selection(selected: area.offsetBy(dx: 1, dy: 0)))
        XCTAssertNotEqual(original, selection(answer: "A B"), "The visible answer is compared by its exact bytes")
    }

    @MainActor
    func testLocalPDFPreviewRendersOneExactLeafAndUsesTheSameNativeInkForExport() throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            var result: Result<Void, Error>?
            UITraitCollection(userInterfaceStyle: style).performAsCurrent {
                result = Result { try self.checkPDFPreviewAndExport() }
            }
            try XCTUnwrap(result).get()
        }
    }

    @MainActor
    private func checkPDFPreviewAndExport() throws {
        let rect = CGRect(x: 0, y: 0, width: 260, height: 330)
        let original = UIGraphicsPDFRenderer(bounds: rect).pdfData { context in
            for (index, title) in ["ORIGINAL FIRST", "ORIGINAL SECOND"].enumerated() {
                context.beginPage()
                (title as NSString).draw(at: CGPoint(x: 18, y: 30),
                                         withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
                context.cgContext.setFillColor((index == 0 ? UIColor.red : UIColor.green).cgColor)
                context.cgContext.fill(CGRect(x: 18, y: 147, width: 36, height: 36))
            }
        }
        var source = BoardBlock(kind: .pdf, title: "worksheet.pdf",
                                frame: rect.offsetBy(dx: 700, dy: 950), data: original,
                                pdfSizes: [rect.size, rect.size])
        source.mode = "single"
        source.page = 1
        let points = (0..<3).map { (i: Int) in
            PKStrokePoint(location: CGPoint(x: 44 + CGFloat(i * 5), y: 73), timeOffset: Double(i) / 60,
                          size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: 1)
        }
        let old = PKStroke(ink: PKInk(.pen, color: .blue),
                           path: PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: 2)))
        source.pageInk = [1: PKDrawing(strokes: [old]).dataRepresentation()]
        var board = Board()
        board.blocks = [source]
        let leaf = try XCTUnwrap(Documents.tutorPDFLayout(page: 1, in: source))
        let viewport = rect.applying(leaf.toWorld).insetBy(dx: -30, dy: -30)
        let page = try TutorNativePDFPlacementRenderer.page(source: source, leaf: 1, board: board, viewport: viewport)
        XCTAssertEqual(page.leaf, 1)
        XCTAssertEqual(page.source.data, original)
        XCTAssertEqual(page.display.size, rect.size)
        // A large flat green marker identifies only A2. Sample its centre,
        // clear of borders and at the same height under either PDF Y origin.
        let pixels = try XCTUnwrap(page.baseline.cgImage)
        let x = Int(Double(pixels.width) * 36 / 260)
        let y = pixels.height / 2
        let marker = try XCTUnwrap(pixels.cropping(to: CGRect(x: CGFloat(x), y: CGFloat(y), width: 1, height: 1)))
        var rgba = [UInt8](repeating: 0, count: 4)
        try rgba.withUnsafeMutableBytes { data in
            let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            let rgb = try XCTUnwrap(CGContext(data: data.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                             bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info))
            rgb.draw(marker, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        XCTAssertGreaterThan(Int(rgba[1]), Int(rgba[0]) + 80, "The baseline image must depict A2, not red A1")
        XCTAssertGreaterThan(Int(rgba[1]), Int(rgba[2]) + 80)

        let fitted = CGRect(x: 10, y: 20, width: 520, height: 660)
        let drag = CGRect(x: 230, y: 368, width: 196, height: 160)
        let chosen = try TutorNativePDFPlacementRenderer.displaySelection(drag, fitted: fitted, on: page)
        XCTAssertEqual(chosen, CGRect(x: 110, y: 174, width: 98, height: 80))
        let mark = try TutorNativePDFPlacementRenderer.mark("B", in: chosen, on: page)
        XCTAssertEqual(mark.answerUTF8, Data("B".utf8))
        XCTAssertEqual(mark.regionInWorld, chosen.applying(leaf.toWorld))
        XCTAssertEqual(mark.raster.size, page.baseline.size)
        XCTAssertNotEqual(try XCTUnwrap(mark.raster.pngData()), try XCTUnwrap(page.baseline.pngData()))
        XCTAssertFalse(mark.displayInk.strokes.isEmpty)
        // The existing 4 pt fully opaque stroke is an independent native
        // reference. Keep exact sample comparisons after PencilKit packs it.
        let nativePoint = try XCTUnwrap(old.path.first)
        XCTAssertEqual(nativePoint.size, CGSize(width: 4, height: 4))
        XCTAssertGreaterThan(nativePoint.opacity, 0.9999)
        XCTAssertTrue(mark.displayInk.strokes.allSatisfy {
            $0.ink.inkType == .pen && $0.mask == nil &&
            $0.path.allSatisfy { $0.size == nativePoint.size && $0.opacity == nativePoint.opacity }
        })

        // Replay production page ownership for the *same* immutable input.
        // Compare canonical paths, not image pixels or serialization timestamps.
        var delta = mark.displayInk.transformed(using: leaf.toWorld)
        var ownership = source
        ownership.pageInk = nil
        XCTAssertTrue(try Documents.collectPageInk(&ownership, drawing: &delta))
        XCTAssertTrue(delta.strokes.isEmpty)
        let produced = try PKDrawing(data: XCTUnwrap(ownership.pageInk?[1]))
        XCTAssertEqual(produced.strokes.count, mark.ownedInk.strokes.count)
        XCTAssertTrue(BoardStore.hasPrefix(produced.strokes, mark.ownedInk))
        let exported = try Documents.document(Documents.annotatedPDF(source, drawing: mark.displayInk.transformed(using: leaf.toWorld)))
        let first = try XCTUnwrap(exported.page(at: 0)), second = try XCTUnwrap(exported.page(at: 1))
        XCTAssertTrue(first.string?.contains("ORIGINAL FIRST") == true)
        XCTAssertTrue(second.string?.contains("ORIGINAL SECOND") == true)
        XCTAssertTrue(first.annotations.isEmpty)
        XCTAssertEqual(second.annotations.count, 1 + produced.strokes.count)
        XCTAssertTrue(second.annotations.allSatisfy { $0.type == "Ink" })
        let pdfRegion = CGRect(x: chosen.minX, y: rect.maxY - chosen.maxY, width: chosen.width, height: chosen.height)
        XCTAssertEqual(second.annotations.filter { pdfRegion.contains($0.bounds) }.count, produced.strokes.count)
        XCTAssertEqual(source.data, original) // Neither local preview nor annotated export overwrites the imported bytes.
        XCTAssertEqual(board.blocks, [source])

        XCTAssertThrowsError(try TutorNativePDFPlacementRenderer.mark("完整不支持", in: chosen, on: page))
        let tight = CGRect(x: 116, y: 178, width: 37, height: 49)
        for ambiguous in ["=", "!"] {
            XCTAssertThrowsError(try TutorNativePDFPlacementRenderer.mark(ambiguous, in: tight, on: page)) {
                XCTAssertEqual($0 as? TutorNativePDFPlacementRenderer.Refusal, .glyph)
            }
        }
        XCTAssertThrowsError(try TutorNativePDFPlacementRenderer.mark("B", in: tight, on: page)) {
            XCTAssertEqual($0 as? TutorNativePDFPlacementRenderer.Refusal, .selection)
        }
        XCTAssertThrowsError(try TutorNativePDFPlacementRenderer.mark("B", in: CGRect(x: 110, y: 220, width: 36, height: 36), on: page))
        XCTAssertThrowsError(try TutorNativePDFPlacementRenderer.mark("B", in: CGRect(x: 22, y: 52, width: 96, height: 80), on: page))
        XCTAssertThrowsError(try TutorNativePDFPlacementRenderer.page(source: source, leaf: 0, board: board, viewport: viewport))
    }

    @MainActor
    func testPreparedPDFPreviewIsClearedWhenTheMountedAdmissionHasRetired() {
        // State oracle for the exact before/after installer. This is not a
        // synthetic UIKit lifecycle claiming that a real window was tested.
        let raster = UIImage()
        var shown: UIImage? = UIImage()
        var mountStillCurrent = false // Identity became stale while finishing the render.
        var didInstall = false
        XCTAssertFalse(TutorPlacementUIKitHost.publishMountedPDFPreview(raster, current: { mountStillCurrent },
            install: { _ in didInstall = true }, erase: { shown = nil }))
        XCTAssertFalse(didInstall)
        XCTAssertNil(shown)

        mountStillCurrent = true
        XCTAssertFalse(TutorPlacementUIKitHost.publishMountedPDFPreview(raster, current: { mountStillCurrent },
            install: { image in shown = image; mountStillCurrent = false }, erase: { shown = nil }))
        XCTAssertNil(shown, "An invalidation during installation cannot leave the original page visible")
    }
}

extension TutorPlacementUIKitLifetimeTests {
    @MainActor
    func testPDFPlacementHasNoDefaultTextAndUsesTheUserSelectedLiteralUTF16Range() throws {
        let answer = "📘 答案 B12\n不要写这一行"
        let b = try XCTUnwrap(answer.range(of: "B12"))
        let range = NSRange(b, in: answer)
        let choose = { (source: String, visible: String, range: NSRange) in
            TutorNativePDFPlacementPreview.explicitlySelectedText(in: source, visibleText: visible, ranges: [range])
        }
        XCTAssertNil(choose(answer, answer, NSRange(location: 0, length: 0)),
                     "An accepted answer alone supplies no default text")
        XCTAssertEqual(choose(answer, answer, range), "B12")
        XCTAssertEqual(choose(answer, answer, NSRange(location: range.location + 1, length: 2)), "12")
        XCTAssertNil(choose(answer, "📘 答案 C12\n不要写这一行", range),
                     "A changed visible row must not supply text from the older answer")
        XCTAssertNil(choose(answer, answer, NSRange(location: 1, length: 1)),
                     "The middle of a surrogate pair is not a literal character slice")
        XCTAssertNil(choose(answer, answer, NSRange(location: Int.max - 1, length: 6)))
        XCTAssertNil(choose(answer, answer, NSRange(location: range.location, length: range.length + 1)),
                     "Do not trim a selected newline or silently substitute a smaller answer")
        XCTAssertNil(choose(answer, answer, NSRange(location: 0, length: answer.utf16.count)))
        let decorated = "e\u{301} B"
        XCTAssertNil(choose(decorated, "é B", NSRange(location: 0, length: 1)),
                     "Canonical equivalence is not literal displayed/source byte equality")
    }

    @MainActor
    func testPDFPlacementDoesNotJoinOrPickFromNaturalSelectionRanges() throws {
        typealias Preview = TutorNativePDFPlacementPreview
        let mixed = "B אבג 2"
        let b = NSRange(try XCTUnwrap(mixed.range(of: "B")), in: mixed)
        let two = NSRange(try XCTUnwrap(mixed.range(of: "2")), in: mixed)
        XCTAssertNil(Preview.explicitlySelectedText(in: mixed, visibleText: mixed, ranges: []))
        XCTAssertNil(Preview.explicitlySelectedText(in: mixed, visibleText: mixed, ranges: [b, two]))
        XCTAssertEqual(Preview.explicitlySelectedText(in: mixed, visibleText: mixed, ranges: [b]), "B")

        // Programmatic UIKit property readback, not a claim about a finger gesture.
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.text = mixed
        if #available(iOS 26.0, *) {
            view.selectedRanges = [b, two]
            let actual = Preview.answerSelectionRanges(in: view)
            XCTAssertEqual(actual, [b, two])
            XCTAssertNil(Preview.explicitlySelectedText(in: mixed, visibleText: view.text, ranges: actual))
            view.selectedRanges = [b]
        } else {
            view.selectedRange = b
        }
        let actual = Preview.answerSelectionRanges(in: view)
        XCTAssertEqual(actual, [b])
        XCTAssertEqual(Preview.explicitlySelectedText(in: mixed, visibleText: view.text, ranges: actual), "B")
    }
}

extension TutorPlacementUIKitLifetimeTests {
    @MainActor
    func testPreviewBlockObservationRejectsReentrantChangeAndRestoreBeforeHeldReview() throws {
        final class Blocks {
            @Published var values: [BoardBlock]
            init(_ values: [BoardBlock]) { self.values = values }
        }
        let original = [BoardBlock(kind: .text)]
        let changed = original + [BoardBlock(kind: .text)]
        let model = Blocks(original)
        typealias Host = TutorPlacementUIKitHost
        var retired = false, earlyValues = [[BoardBlock]](), lateValues = [[BoardBlock]]()
        let early = Host.watchPDFPreviewBlocks(model.$values) { emitted in
            earlyValues.append(emitted)
            retired = true
        }
        let rejected = Host.handOffPDFPreviewBlocks(model.$values, watching: early, isCurrent: {
            // Reenter the actual publisher as the production selection/owner
            // probes may. The final array is not evidence of continuity.
            model.values = changed
            model.values = original
            return model.values == original && !retired
        }, onHeldChange: { lateValues.append($0) })
        XCTAssertEqual(model.values, original)
        XCTAssertEqual(earlyValues, [changed, original])
        XCTAssertTrue(retired)
        XCTAssertNil(rejected, "A restored array must not re-enable the old confirm")
        XCTAssertTrue(lateValues.isEmpty)
        early.cancel()

        // Ordinary uninterrupted mount: an actual model change goes only to
        // the held observer after installation, never to both subscriptions.
        let next = Host.watchPDFPreviewBlocks(model.$values) { earlyValues.append($0) }
        let held = try XCTUnwrap(Host.handOffPDFPreviewBlocks(model.$values, watching: next, isCurrent: {
            model.values == original
        }, onHeldChange: { lateValues.append($0) }))
        withExtendedLifetime(held) { model.values = changed }
        XCTAssertEqual(earlyValues, [changed, original])
        XCTAssertEqual(lateValues, [changed])
    }
}
