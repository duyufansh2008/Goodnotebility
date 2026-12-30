import Combine
import PDFKit
import UIKit
import XCTest
@testable import MilesWrite

// This gate deliberately ignores Task.cancel, as a delayed provider result
// might. No time-based wait is used as evidence that the task is preparing.
@MainActor private final class ShelfPDFLateGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?

    func hold() async {
        await withCheckedContinuation { suspended in
            continuation = suspended
            observer?.resume()
            observer = nil
        }
    }

    func waitUntilHeld() async {
        if continuation != nil { return }
        await withCheckedContinuation { observer = $0 }
    }

    func release() {
        let suspended = continuation
        continuation = nil
        suspended?.resume()
    }
}

@MainActor private final class ShelfPDFTestState {
    var session = ShelfPDFCreationSession()
}

extension DocsTests {
    @MainActor
    private func shelfPDFSource(_ title: String, at root: URL) throws -> (URL, Data) {
        let url = root.appending(path: title + ".pdf")
        let bytes = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 240, height: 320)).pdfData {
            $0.beginPage()
            (title as NSString).draw(at: CGPoint(x: 10, y: 35),
                                     withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
        }
        try bytes.write(to: url, options: [.withoutOverwriting])
        return (url, bytes)
    }

    @MainActor
    func testRetiredShelfPDFCannotCommitOrClearTheFreshSelection() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        let (a, aBytes) = try shelfPDFSource("First handout", at: root)
        let (b, bBytes) = try shelfPDFSource("Second handout", at: root)
        let library = Library(root: root.appending(path: "Notes", directoryHint: .isDirectory))
        try library.create(.notebook(), title: "Existing notebook")
        try library.categorize(library.current, as: "Physics")
        let original = library.current
        let originalBytes = try Data(contentsOf: original.store.url)
        let count = library.books.count
        let context = ShelfPDFCreationSession.Context(scope: .init(workspace: library.workspace, generation: 10),
            directory: original.directory, current: original.id, filter: "Physics", category: "Physics")

        let state = ShelfPDFTestState()
        let pickerA = try XCTUnwrap(state.session.startPicker(context: context))
        XCTAssertTrue(state.session.receive(a, pickerID: pickerA.id, current: context))
        XCTAssertFalse(state.session.canOpenPicker)
        XCTAssertFalse(state.session.receive(b, pickerID: pickerA.id, current: context))
        XCTAssertNil(state.session.preparationID, "Must wait for actual sheet dismissal")
        state.session.pickerDismissed(pickerA.id)
        let requestA = try XCTUnwrap(state.session.beginPreparation(pickerA.id, current: context))
        XCTAssertEqual(requestA.source, a)
        XCTAssertNil(state.session.beginPreparation(pickerA.id, current: context))
        XCTAssertEqual(library.books.count, count)

        // The actual source reader has finished but its result is not granted
        // permission to create a note. The simulated late callback will run
        // even if cancellation is ignored; only the production session can
        // authorize commit.
        let gate = ShelfPDFLateGate()
        let late = Task { @MainActor in
            let result: Result<(Board, String), Error>
            do { result = .success(try await IncomingNotebookPDF.prepare(requestA.source)) }
            catch { result = .failure(error) }
            await gate.hold()
            let (scene, title) = try result.get()
            if state.session.consumeCommit(requestA.id, current: context) {
                try library.create(scene, title: title, category: requestA.context.category)
            }
        }
        await gate.waitUntilHeld()
        defer { gate.release() }
        state.session.sceneEnteredBackground(current: context)
        late.cancel()
        XCTAssertNil(state.session.selection)
        XCTAssertNil(state.session.picker)
        XCTAssertNil(state.session.preparationID)
        let interrupted = try XCTUnwrap(state.session.retryNotice(in: context))
        XCTAssertEqual(interrupted.context, context)
        XCTAssertNotEqual(interrupted.id, pickerA.id)
        XCTAssertEqual(library.books.count, count)
        state.session.sceneEnteredBackground(current: context)
        XCTAssertEqual(state.session.retryNotice(in: context), interrupted)

        // A fresh, user-selected source is required; the receipt is not a
        // file permission or the old URL. Delayed callbacks from A cannot
        // change the new pending selection, route or receipt.
        XCTAssertFalse(state.session.canOpenPicker)
        state.session.sceneBecameActive(current: context)
        let pickerB = try XCTUnwrap(state.session.startPicker(context: context, retryID: interrupted.id))
        XCTAssertNotEqual(pickerB.id, pickerA.id)
        XCTAssertNil(state.session.retryNotice(in: context))
        XCTAssertFalse(state.session.receive(a, pickerID: pickerA.id, current: context))
        state.session.hidePicker(pickerA.id)
        state.session.pickerDismissed(pickerA.id)
        XCTAssertEqual(state.session.picker?.id, pickerB.id)
        XCTAssertNil(state.session.presentedPicker(nil))
        XCTAssertNil(state.session.presentedPicker(pickerA.id))
        XCTAssertEqual(state.session.presentedPicker(pickerB.id)?.id, pickerB.id)
        XCTAssertTrue(state.session.receive(b, pickerID: pickerB.id, current: context))
        state.session.pickerDismissed(pickerB.id)
        // A previously scheduled task must use the ID it was given,
        // never substitute the now-current task identifier.
        XCTAssertNil(state.session.beginPreparation(pickerA.id, current: context))
        XCTAssertEqual(state.session.preparationID, pickerB.id)
        let requestB = try XCTUnwrap(state.session.beginPreparation(pickerB.id, current: context))
        gate.release()
        try await late.value
        state.session.preparationCancelled(pickerA.id, current: context)
        XCTAssertFalse(state.session.finishFailure(pickerA.id, current: context))
        XCTAssertEqual(library.books.count, count)
        XCTAssertEqual(state.session.selection?.id, pickerB.id)

        let (sceneB, titleB) = try await IncomingNotebookPDF.prepare(requestB.source)
        XCTAssertTrue(state.session.consumeCommit(requestB.id, current: context))
        try library.create(sceneB, title: titleB, category: requestB.context.category)
        XCTAssertFalse(state.session.consumeCommit(requestB.id, current: context))
        XCTAssertNil(state.session.selection)
        XCTAssertNil(state.session.retryNotice(in: context))
        XCTAssertEqual(library.books.count, count + 1)
        XCTAssertNotEqual(library.current.id, original.id)
        XCTAssertEqual(library.current.category, "Physics")
        XCTAssertEqual(library.current.name, "Second handout")
        XCTAssertEqual(try Data(contentsOf: a), aBytes)
        XCTAssertEqual(try Data(contentsOf: b), bBytes)
        XCTAssertEqual(try Data(contentsOf: original.store.url), originalBytes)

        let reopened = Library(root: library.current.directory)
        XCTAssertEqual(reopened.current.id, library.current.id)
        XCTAssertEqual(reopened.books.count, count + 1)
        let bytes = try XCTUnwrap(try reopened.current.store.load().blocks.first?.data)
        XCTAssertEqual(bytes, bBytes)
        let page = try XCTUnwrap(PDFDocument(data: bytes)?.page(at: 0))
        XCTAssertTrue(page.string?.contains("Second handout") == true)
        XCTAssertFalse(page.string?.contains("First handout") == true)
    }

    @MainActor
    func testShelfPDFPickerInactivityIsNotAStartedReadOrACancellation() throws {
        let context = ShelfPDFCreationSession.Context(scope: .init(workspace: "synthetic", generation: 1),
            directory: URL(fileURLWithPath: "/synthetic/notes", isDirectory: true), current: UUID(),
            filter: nil, category: nil)
        let source = URL(fileURLWithPath: "/synthetic/first.pdf")
        var session = ShelfPDFCreationSession()

        // System temporary inactivity may happen before or after the
        // document callback, without ever starting preparation.
        let picker = try XCTUnwrap(session.startPicker(context: context))
        session.sceneBecameInactive(current: context)
        XCTAssertEqual(session.picker?.id, picker.id)
        XCTAssertNil(session.retryNotice(in: context))
        session.hidePicker(picker.id) // Binding may precede delegate.
        XCTAssertNil(session.picker)
        XCTAssertFalse(session.canOpenPicker)
        XCTAssertTrue(session.receive(source, pickerID: picker.id, current: context))
        session.sceneBecameInactive(current: context)
        XCTAssertEqual(session.selection?.source, source)
        XCTAssertNil(session.preparationID)
        XCTAssertNil(session.retryNotice(in: context))
        session.pickerDismissed(picker.id)
        session.sceneBecameInactive(current: context)
        XCTAssertNil(session.preparationID)
        XCTAssertNil(session.beginPreparation(picker.id, current: context))
        XCTAssertNil(session.retryNotice(in: context))
        session.sceneBecameActive(current: context)
        XCTAssertEqual(session.preparationID, picker.id)
        let request = try XCTUnwrap(session.beginPreparation(picker.id, current: context))
        XCTAssertEqual(request.source, source)

        // A started task loses its active presentation. It cannot restart
        // from the old provider URL when the app returns to the foreground.
        session.sceneBecameInactive(current: context)
        let firstNotice = try XCTUnwrap(session.retryNotice(in: context))
        XCTAssertFalse(session.canOpenPicker)
        XCTAssertNil(session.preparationID)
        XCTAssertNil(session.selection)
        XCTAssertFalse(session.ownsPreparation(picker.id, current: context))
        XCTAssertFalse(session.consumeCommit(picker.id, current: context))
        session.preparationCancelled(picker.id, current: context)
        XCTAssertEqual(session.retryNotice(in: context), firstNotice)

        // Explicit cancellation is not an interruption and must not
        // resurrect the previous unfinished-import banner.
        session.sceneBecameActive(current: context)
        let cancelled = try XCTUnwrap(session.startPicker(context: context, retryID: firstNotice.id))
        XCTAssertTrue(session.receive(nil, pickerID: cancelled.id, current: context))
        XCTAssertNil(session.selection)
        XCTAssertNil(session.picker)
        XCTAssertFalse(session.canOpenPicker)
        XCTAssertFalse(session.receive(source, pickerID: cancelled.id, current: context))
        session.pickerDismissed(cancelled.id)
        XCTAssertTrue(session.canOpenPicker)
        XCTAssertNil(session.retryNotice(in: context))

        let next = try XCTUnwrap(session.startPicker(context: context))
        XCTAssertTrue(session.receive(source, pickerID: next.id, current: context))
        session.pickerDismissed(next.id)
        XCTAssertNotNil(session.beginPreparation(next.id, current: context))
        session.invalidate() // Explicit progress Cancel button.
        session.preparationCancelled(next.id, current: context)
        XCTAssertNil(session.retryNotice(in: context))
        XCTAssertNil(session.selection)
        XCTAssertFalse(session.consumeCommit(next.id, current: context))
    }

    @MainActor
    func testShelfPDFBackgroundRetiresAStillDismissingSheetAndOnlyAChoiceGetsAReceipt() throws {
        let context = ShelfPDFCreationSession.Context(scope: .init(workspace: "synthetic", generation: 1),
            directory: URL(fileURLWithPath: "/synthetic/notes", isDirectory: true), current: UUID(),
            filter: nil, category: nil)
        let source = URL(fileURLWithPath: "/synthetic/first.pdf")
        var session = ShelfPDFCreationSession()
        let open = try XCTUnwrap(session.startPicker(context: context))
        session.pickerAppeared(open.id) // Actually mounted; its dismissal is still pending.
        session.sceneEnteredBackground(current: context)
        XCTAssertNil(session.retryNotice(in: context))
        XCTAssertNil(session.picker)
        XCTAssertNil(session.selection)
        XCTAssertEqual(session.presentationID, open.id)
        XCTAssertFalse(session.receive(source, pickerID: open.id, current: context))
        XCTAssertFalse(session.canOpenPicker)
        session.pickerDismissed(open.id)
        XCTAssertFalse(session.canOpenPicker)
        session.sceneBecameActive(current: context)
        XCTAssertTrue(session.canOpenPicker)

        let selected = try XCTUnwrap(session.startPicker(context: context))
        XCTAssertTrue(session.receive(source, pickerID: selected.id, current: context))
        session.sceneEnteredBackground(current: context)
        let notice = try XCTUnwrap(session.retryNotice(in: context))
        XCTAssertNil(session.selection)
        XCTAssertNil(session.preparationID)
        XCTAssertFalse(session.canOpenPicker)
        XCTAssertNil(session.startPicker(context: context, retryID: notice.id))
        session.pickerDismissed(open.id)
        XCTAssertFalse(session.canOpenPicker)
        session.pickerDismissed(selected.id)
        session.sceneBecameActive(current: context)

        // A fresh receipt ID is required even if a previous banner's
        // button callback arrives with the very same workspace identity.
        session.dismissRetry(UUID(), current: context)
        XCTAssertEqual(session.retryNotice(in: context), notice)
        XCTAssertNil(session.startPicker(context: context, retryID: UUID()))
        session.dismissRetry(notice.id, current: context)
        XCTAssertNil(session.retryNotice(in: context))
        XCTAssertNil(session.startPicker(context: context, retryID: notice.id))
        let retry = try XCTUnwrap(session.startPicker(context: context))
        session.pickerDismissed(selected.id)
        XCTAssertEqual(session.picker?.id, retry.id)
        session.hidePicker(retry.id)
        session.pickerDismissed(retry.id) // No delegate choice (interactive cancel).
        XCTAssertNil(session.retryNotice(in: context))
        XCTAssertTrue(session.canOpenPicker)
    }

    @MainActor
    func testUnpresentedShelfPDFRequestCannotWaitForeverOrRetireTheNextPicker() throws {
        let folder = URL(fileURLWithPath: "/synthetic/notes", isDirectory: true)
        let scope = ShelfNavigation.Scope(workspace: "synthetic", generation: 1)
        let book = UUID()
        let context = ShelfPDFCreationSession.Context(scope: scope, directory: folder, current: book,
            filter: "Physics", category: "Physics", navigationEpoch: 1)
        let other = ShelfPDFCreationSession.Context(scope: scope, directory: folder, current: book,
            filter: "Physics", category: "Physics", navigationEpoch: 2)
        let source = URL(fileURLWithPath: "/synthetic/first.pdf")

        // Before SwiftUI mounts a sheet there is no real presenter that
        // owes an onDismiss. Background, lock, and navigation revocation
        // each retire that request without retaining a provider URL.
        for reason in 0..<3 {
            var session = ShelfPDFCreationSession()
            let old = try XCTUnwrap(session.startPicker(context: context))
            XCTAssertTrue(session.ownsPickerPresentation(old.id))
            switch reason {
            case 0: session.sceneEnteredBackground(current: context)
            case 1: session.invalidate() // Protected data or explicit revoke.
            default: session.contextChanged(other); session.contextChanged(context)
            }
            XCTAssertNil(session.presentationID)
            XCTAssertNil(session.picker)
            XCTAssertNil(session.selection)
            XCTAssertNil(session.retryNotice(in: context))
            XCTAssertFalse(session.ownsPickerPresentation(old.id))
            // Deliberately do NOT deliver the old onDismiss before retrying.
            session.sceneBecameActive(current: context)
            XCTAssertTrue(session.canOpenPicker)
            let fresh = try XCTUnwrap(session.startPicker(context: context))
            XCTAssertNotEqual(fresh.id, old.id)
            // A stale body, system nil setter, native delegate, or dismissal
            // can be delayed even after a new sheet has been requested.
            session.pickerAppeared(old.id)
            session.hidePicker(old.id)
            XCTAssertFalse(session.receive(source, pickerID: old.id, current: context))
            session.pickerDismissed(old.id)
            XCTAssertTrue(session.ownsPickerPresentation(fresh.id))
            XCTAssertEqual(session.picker?.id, fresh.id)
            XCTAssertNil(session.selection)
            XCTAssertNil(session.retryNotice(in: context))

            // This time the sheet really appears before going to background;
            // its own closing callback must retire the acknowledged route,
            // not a previous request's callback.
            session.pickerAppeared(fresh.id)
            session.pickerAppeared(fresh.id)
            session.sceneEnteredBackground(current: context)
            session.sceneBecameActive(current: context)
            XCTAssertEqual(session.presentationID, fresh.id)
            XCTAssertFalse(session.canOpenPicker)
            XCTAssertFalse(session.ownsPickerPresentation(fresh.id))
            session.pickerDismissed(old.id)
            XCTAssertFalse(session.canOpenPicker)
            session.pickerDismissed(fresh.id)
            XCTAssertTrue(session.canOpenPicker)
            XCTAssertNil(session.retryNotice(in: context))
        }

        // The binding itself may acknowledge an actual dismissal before
        // onAppear is delivered. It must reserve that exact route until
        // onDismiss, while neither permitting a second picker nor a read.
        var session = ShelfPDFCreationSession()
        let hidden = try XCTUnwrap(session.startPicker(context: context))
        session.hidePicker(hidden.id)
        session.invalidate()
        XCTAssertEqual(session.presentationID, hidden.id)
        XCTAssertFalse(session.canOpenPicker)
        XCTAssertFalse(session.receive(source, pickerID: hidden.id, current: context))
        session.pickerDismissed(hidden.id)
        XCTAssertTrue(session.canOpenPicker)
        XCTAssertNil(session.selection)
    }

    @MainActor
    func testShelfPDFCannotReuseSourceOrRetryAcrossAccountFilterAndProtectedData() throws {
        let item = UUID(), folder = URL(fileURLWithPath: "/synthetic/notes", isDirectory: true)
        let scope = ShelfNavigation.Scope(workspace: "synthetic", generation: 1)
        let context = ShelfPDFCreationSession.Context(scope: scope, directory: folder, current: item,
            filter: "Physics", category: "Physics")
        let contexts = [
            ShelfPDFCreationSession.Context(scope: .init(workspace: "other", generation: 1),
                directory: folder, current: item, filter: "Physics", category: "Physics"),
            .init(scope: .init(workspace: "synthetic", generation: 2),
                directory: folder, current: item, filter: "Physics", category: "Physics"),
            .init(scope: scope, directory: folder.appending(path: "changed"), current: item,
                filter: "Physics", category: "Physics"),
            .init(scope: scope, directory: folder, current: UUID(), filter: "Physics", category: "Physics"),
            .init(scope: scope, directory: folder, current: item, filter: nil, category: "Physics"),
            .init(scope: scope, directory: folder, current: item, filter: "Physics", category: nil),
            .init(scope: scope, directory: folder, current: item, filter: "Physics", category: "Physics", navigationEpoch: 1)
        ]
        let source = URL(fileURLWithPath: "/synthetic/first.pdf")
        for next in contexts {
            var session = ShelfPDFCreationSession()
            let picker = try XCTUnwrap(session.startPicker(context: context))
            XCTAssertTrue(session.receive(source, pickerID: picker.id, current: context))
            session.pickerDismissed(picker.id)
            XCTAssertNil(session.beginPreparation(picker.id, current: next))
            XCTAssertNotNil(session.beginPreparation(picker.id, current: context))
            XCTAssertFalse(session.consumeCommit(picker.id, current: next))
            session.sceneEnteredBackground(current: context)
            let receipt = try XCTUnwrap(session.retryNotice(in: context))
            XCTAssertNil(session.retryNotice(in: next))
            session.sceneBecameActive(current: context)
            XCTAssertNil(session.startPicker(context: next, retryID: receipt.id))
            session.contextChanged(next)
            session.contextChanged(context)
            XCTAssertNil(session.retryNotice(in: context), "A→B→A does not revive a receipt")
            XCTAssertNil(session.selection)
            XCTAssertFalse(session.consumeCommit(picker.id, current: context))
        }

        // A protected-data notification can arrive while the apparent
        // phase, account and filter still compare equal.
        var session = ShelfPDFCreationSession()
        let picker = try XCTUnwrap(session.startPicker(context: context))
        XCTAssertTrue(session.receive(source, pickerID: picker.id, current: context))
        session.invalidate()
        XCTAssertNil(session.selection)
        XCTAssertNil(session.retryNotice(in: context))
        XCTAssertFalse(session.receive(source, pickerID: picker.id, current: context))
        session.pickerDismissed(picker.id)
        let next = try XCTUnwrap(session.startPicker(context: context))
        XCTAssertTrue(session.receive(source, pickerID: next.id, current: context))
        session.pickerDismissed(next.id)
        XCTAssertNotNil(session.beginPreparation(next.id, current: context))
        session.sceneEnteredBackground(current: context)
        XCTAssertNotNil(session.retryNotice(in: context))
        session.invalidate()
        XCTAssertNil(session.retryNotice(in: context))
        XCTAssertFalse(session.consumeCommit(next.id, current: context))
    }

    @MainActor
    func testShelfPDFNavigationAndCurrentNotebookABACannotRestoreAnOldAttempt() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root)
        try library.create(.notebook(), title: "Other notebook")
        try library.categorize(library.current, as: "Other")
        let other = library.current
        try library.create(.notebook(), title: "Original notebook")
        let original = library.current
        try library.categorize(original, as: "Physics")
        let scope = ShelfNavigation.Scope(workspace: library.workspace, generation: 1)
        let navigation = ShelfNavigation()
        navigation.transition(to: scope)
        navigation.select("Physics", in: scope)
        func context() -> ShelfPDFCreationSession.Context {
            .init(scope: scope, directory: library.current.directory, current: library.current.id,
                  filter: navigation.filter(in: scope), category: navigation.filter(in: scope),
                  navigationEpoch: navigation.epoch)
        }

        let source = root.appending(path: "Only a selection.pdf")
        let state = ShelfPDFTestState()
        // The same Publisher used by the real shelf sees each change, not
        // just the final equality of a possibly coalesced SwiftUI render.
        let observed = library.$current.sink { item in
            if state.session.currentBookInvalidationRequired(item.id, directory: item.directory) {
                state.session.currentBookChanged(item.id, directory: item.directory)
            }
        }
        defer { observed.cancel() }

        let firstContext = context()
        let first = try XCTUnwrap(state.session.startPicker(context: firstContext))
        XCTAssertTrue(state.session.receive(source, pickerID: first.id, current: firstContext))
        state.session.pickerDismissed(first.id)
        XCTAssertNotNil(state.session.beginPreparation(first.id, current: firstContext))
        navigation.select("Other", in: scope)
        navigation.select("Physics", in: scope)
        let returned = context()
        XCTAssertEqual(firstContext.filter, returned.filter)
        XCTAssertNotEqual(firstContext.navigationEpoch, returned.navigationEpoch)
        XCTAssertFalse(state.session.consumeCommit(first.id, current: returned))
        state.session.contextChanged(returned)
        XCTAssertNil(state.session.selection)

        let second = try XCTUnwrap(state.session.startPicker(context: returned))
        XCTAssertTrue(state.session.receive(source, pickerID: second.id, current: returned))
        state.session.pickerDismissed(second.id)
        XCTAssertNotNil(state.session.beginPreparation(second.id, current: returned))
        state.session.sceneEnteredBackground(current: returned)
        XCTAssertNotNil(state.session.retryNotice(in: returned))
        try library.open(other)
        try library.open(original)
        XCTAssertEqual(library.current.id, original.id)
        XCTAssertNil(state.session.retryNotice(in: returned))
        XCTAssertNil(state.session.selection)
        state.session.sceneBecameActive(current: context())
        XCTAssertTrue(state.session.canOpenPicker)
    }

    @MainActor
    func testShelfPDFRealReadFailureRetiresOnlyItsOwnAttempt() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let invalid = root.appending(path: "Invalid.pdf")
        let bytes = Data([0, 1, 2, 3])
        try bytes.write(to: invalid, options: [.withoutOverwriting])
        let library = Library(root: root.appending(path: "Notes", directoryHint: .isDirectory))
        let original = library.current
        let count = library.books.count
        let context = ShelfPDFCreationSession.Context(scope: .init(workspace: library.workspace, generation: 1),
            directory: original.directory, current: original.id, filter: nil, category: nil)
        var session = ShelfPDFCreationSession()
        let picker = try XCTUnwrap(session.startPicker(context: context))
        XCTAssertTrue(session.receive(invalid, pickerID: picker.id, current: context))
        session.pickerDismissed(picker.id)
        let request = try XCTUnwrap(session.beginPreparation(picker.id, current: context))
        do {
            _ = try await IncomingNotebookPDF.prepare(request.source)
            XCTFail("Invalid source must not create a notebook")
        } catch {
            XCTAssertFalse(error is CancellationError)
            XCTAssertTrue(session.finishFailure(picker.id, current: context))
        }
        XCTAssertNil(session.retryNotice(in: context), "An actual read error is not a background interruption")
        XCTAssertNil(session.selection)
        XCTAssertFalse(session.consumeCommit(picker.id, current: context))
        XCTAssertEqual(library.current.id, original.id)
        XCTAssertEqual(library.books.count, count)
        XCTAssertEqual(try Data(contentsOf: invalid), bytes)
    }

    #if DEBUG
    @MainActor
    func testShelfPDFIndexFailureConsumesTheAttemptButPreservesTheSourceAndOldBook() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let (source, bytes) = try shelfPDFSource("Uncommitted handout", at: root)
        let library = Library(root: root.appending(path: "Notes", directoryHint: .isDirectory))
        try library.create(.notebook(), title: "Existing notebook")
        let existing = library.current, existingContents = try Data(contentsOf: existing.store.url)
        let beforeBooks = library.books
        let beforeFiles = Set(try FileManager.default.contentsOfDirectory(atPath: existing.directory.path)
            .filter { $0.hasSuffix(".mwpk") })
        let context = ShelfPDFCreationSession.Context(scope: .init(workspace: library.workspace, generation: 1),
            directory: existing.directory, current: existing.id, filter: nil, category: nil)
        var session = ShelfPDFCreationSession()
        let picker = try XCTUnwrap(session.startPicker(context: context))
        XCTAssertTrue(session.receive(source, pickerID: picker.id, current: context))
        session.pickerDismissed(picker.id)
        let request = try XCTUnwrap(session.beginPreparation(picker.id, current: context))
        let (scene, title) = try await IncomingNotebookPDF.prepare(request.source)
        var attemptedIndexWrites = 0
        library.beforeIndexWrite = { proposed in
            attemptedIndexWrites += 1
            XCTAssertEqual(proposed.count, beforeBooks.count + 1)
            XCTAssertTrue(proposed.contains { $0.id == existing.id })
            XCTAssertTrue(proposed.contains { $0.id != existing.id && $0.name == String(title.prefix(100)) })
            throw CocoaError(.fileWriteUnknown)
        }
        XCTAssertTrue(session.consumeCommit(request.id, current: context))
        XCTAssertThrowsError(try library.create(scene, title: title)) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileWriteUnknown)
        }
        library.beforeIndexWrite = nil
        XCTAssertEqual(attemptedIndexWrites, 1, "The injected index failure must actually execute once.")
        XCTAssertFalse(session.consumeCommit(request.id, current: context))
        XCTAssertNil(session.retryNotice(in: context))
        XCTAssertEqual(library.books, beforeBooks)
        XCTAssertEqual(library.current.id, existing.id)
        let afterFiles = Set(try FileManager.default.contentsOfDirectory(atPath: existing.directory.path)
            .filter { $0.hasSuffix(".mwpk") })
        XCTAssertEqual(afterFiles, beforeFiles)
        let reopened = Library(root: existing.directory)
        XCTAssertEqual(reopened.books, beforeBooks)
        XCTAssertEqual(try Data(contentsOf: source), bytes)
        XCTAssertEqual(try Data(contentsOf: existing.store.url), existingContents)
    }
    #endif
}
