import UIKit
import XCTest
@testable import MilesWrite

extension TutorSourcesTests {
    @MainActor
    func testReviewedSinglePDFLeafSendsOnlyThatLeafAndRejectsStaleScope() async throws {
        let bounds = CGRect(x: 0, y: 0, width: 180, height: 240)
        func fixture(_ colors: [UIColor], markers: [String] = [], format: UIGraphicsPDFRendererFormat = .init()) -> Data {
            UIGraphicsPDFRenderer(bounds: bounds, format: format).pdfData { output in
                for (index, color) in colors.enumerated() {
                    output.beginPage()
                    color.setFill()
                    UIRectFill(bounds)
                    if markers.indices.contains(index) {
                        (markers[index] as NSString).draw(at: CGPoint(x: 12, y: 16),
                            withAttributes: [.font: UIFont.systemFont(ofSize: 14), .foregroundColor: UIColor.white])
                    }
                }
            }
        }
        let source = fixture([.red, .green], markers: ["A1-IRIS", "A2-MAPLE"])
        let other = fixture([.blue, .purple], markers: ["B1-MOSS", "B2-KITE"])
        let a = BoardBlock(kind: .pdf, title: "Practice.pdf", frame: bounds, data: source,
                           mode: "single", pdfSizes: [bounds.size, bounds.size])
        let b = BoardBlock(kind: .pdf, title: "Practice.pdf", frame: bounds, data: other,
                           mode: "single", pdfSizes: [bounds.size, bounds.size])
        let leaf = TutorSources.PDFLeaf(document: a, page: 2)
        let book = UUID(), thread = UUID(), providerID = UUID()
        let profile = try TutorProfile(endpoint: "https://example.invalid/v1", key: "synthetic-test-key",
                                       assistant: "vision-test", naming: "vision-test", id: providerID)
        var visit = TutorPDFQuestion.Visit()
        visit.observe(true)
        let admittedVisit = visit.id
        let admittedDeskVisit = UUID()
        func owner(epoch: String = "current", canvas: String = "desk",
                   visit: UUID? = nil, deskVisit: UUID? = nil) -> TutorPDFQuestion.Scope {
            let identity = TutorSendPlan.Identity(workspace: "guest", book: book, thread: thread,
                                                  board: "board", scope: "scope", generation: 1,
                                                  revision: "current", permissionEpoch: epoch,
                                                  target: .relay(providerID, profile.base))
            return .init(identity: identity, canvas: canvas, directory: URL.temporaryDirectory,
                         visit: visit ?? admittedVisit, deskVisit: deskVisit ?? admittedDeskVisit)
        }
        let scope = owner()

        // A file importer may lower its presentation binding before it returns. Adopting
        // a reviewed page replaces the empty attachment owner without changing the board.
        let attachmentScope = TutorHistoryTicket.Scope(generation: scope.identity.generation,
            workspace: scope.identity.workspace, book: book, board: scope.identity.board)
        let priorAttachments = TutorAttachments(scope: attachmentScope)
        priorAttachments.pickFile(in: attachmentScope)
        XCTAssertTrue(priorAttachments.picking)
        priorAttachments.picking = false
        let nextAttachments = TutorAttachments(scope: attachmentScope)
        XCTAssertTrue(nextAttachments.compose("").isEmpty)
        // Even if the next ordinary picker is armed, the old result cannot consume its ticket.
        nextAttachments.pickFile(in: attachmentScope)
        nextAttachments.picking = false
        XCTAssertFalse(priorAttachments.consumeFile(nextAttachments, in: attachmentScope))
        XCTAssertTrue(nextAttachments.consumeFile(nextAttachments, in: attachmentScope))

        let preview = try await TutorSources.PDFLeafPreview.prepare(leaf) { leaf.isCurrent(in: [a, b]) }
        let pinned = TutorPDFQuestion(scope: scope, preview: preview)
        XCTAssertEqual(preview.leaf.document.id, a.id)
        XCTAssertNotEqual(preview.leaf.document.id, b.id)
        XCTAssertEqual(preview.leaf.page, 2)
        let extracted = try await TutorSources.preparedPage(a, page: 2)
        let text = try XCTUnwrap(extracted.text)
        XCTAssertTrue(text.contains("A2-MAPLE"))
        XCTAssertFalse(text.contains("A1-IRIS") || text.contains("B2-KITE"))
        var namedOther = b
        namedOther.title = "Chemistry.pdf"
        XCTAssertEqual(TutorSources.target(in: [a, namedOther], question: "Chemistry page 2", selected: a.id)?.id, b.id)
        let base64 = String(preview.image.dropFirst("data:image/jpeg;base64,".count))
        let data = try XCTUnwrap(Data(base64Encoded: base64))
        let cg = try XCTUnwrap(UIImage(data: data)?.cgImage)
        let centre = CGRect(x: CGFloat(cg.width / 2), y: CGFloat(cg.height / 2), width: 1, height: 1)
        let pixel = try XCTUnwrap(cg.cropping(to: centre))
        var values = [UInt8](repeating: 0, count: 4)
        try values.withUnsafeMutableBytes { rgba in
            let context = try XCTUnwrap(CGContext(data: rgba.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        XCTAssertGreaterThan(values[1], 170) // Only A's second page is green.
        XCTAssertLessThan(values[0], 70)
        XCTAssertLessThan(values[2], 70)

        let input = TutorInput(text: "Explain the selected page only").forPDFQuestion(pinned)
        XCTAssertTrue(input.keepsRetryMode && input.forbidsWebSearch)
        XCTAssertTrue(input.pages.isEmpty)
        var status = TutorDelivery()
        XCTAssertNil(status.activePDF(staged: nil))
        XCTAssertEqual(status.activePDF(staged: pinned), pinned)
        XCTAssertTrue(status.begin(input))
        XCTAssertEqual(status.activePDF(staged: nil), pinned, "Clearing the form must not display the ordinary scope while this PDF is sending")
        status.complete(input.id)
        XCTAssertNil(status.activePDF(staged: nil))
        let ordinary = TutorInput(text: "ordinary")
        XCTAssertTrue(status.begin(ordinary))
        XCTAssertNil(status.activePDF(staged: nil))
        status.complete(ordinary.id)
        XCTAssertTrue(status.begin(input))
        status.fail()
        XCTAssertNil(status.activePDF(staged: nil))
        XCTAssertEqual(status.retry?.pdfQuestion, pinned)
        let body = try preview.body(question: input.question, language: "en")
        XCTAssertEqual(Set(body.keys), Set(["question", "language", "nativeTutor", "intent", "canvasActions", "omitCapture", "pages"]))
        XCTAssertEqual(TutorDisclosure.content(body, naming: false), [.question, .materials])
        let payload = try TutorProvider.payload(profile, naming: false, body: body)
        XCTAssertNil(payload["tools"])
        XCTAssertNil(payload["tool_choice"])
        let messages = try XCTUnwrap(payload["messages"] as? [TutorJSON])
        XCTAssertEqual(messages.compactMap { $0["role"] as? String }, ["system", "user"])
        let contents = try XCTUnwrap(messages.last?["content"] as? [TutorJSON])
        XCTAssertEqual(contents.compactMap { $0["type"] as? String }, ["text", "image_url"])
        XCTAssertEqual((contents.last?["image_url"] as? TutorJSON)?["url"] as? String, preview.image)

        var calls = 0
        var liveScope: TutorPDFQuestion.Scope? = scope
        var liveBlocks = [a, b]
        func askFixture(_ requestBody: TutorJSON? = nil, onDispatch: @escaping @MainActor () async -> Void = {}) async throws -> TutorStream {
            let verify: @MainActor () throws -> Void = {
                try Task.checkCancellation()
                guard pinned.isCurrent(liveScope, blocks: liveBlocks) else { throw CloudFailure.identity }
            }
            let response = try await TutorProvider.respond(profile, naming: false, body: requestBody ?? body, verify: verify,
                transport: { request in
                    calls += 1
                    XCTAssertEqual(request.url?.host, "example.invalid")
                    let bytes = try XCTUnwrap(request.httpBody)
                    let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? TutorJSON)
                    let sentTurns = try XCTUnwrap(sent["messages"] as? [TutorJSON])
                    let sentContent = try XCTUnwrap(sentTurns.last?["content"] as? [TutorJSON])
                    XCTAssertEqual(sentContent.count, 2)
                    XCTAssertEqual((sentContent.last?["image_url"] as? TutorJSON)?["url"] as? String, preview.image)
                    XCTAssertNil(sent["tools"])
                    let response = Data(#"{"choices":[{"message":{"content":"Only the green page."}}]}"#.utf8)
                    await onDispatch()
                    await Task.yield()
                    return response
                }, update: { _ in })
            try verify() // The production dedicated sender also validates after the response.
            return response
        }
        let response = try await askFixture()
        XCTAssertEqual(response.answer, "Only the green page.")
        XCTAssertNil(response.proposal)

        func mustReject() async {
            let before = calls
            do { _ = try await askFixture(); XCTFail("A stale reviewed page reached the mock sender") }
            catch { XCTAssertEqual(calls, before) }
        }
        liveScope = owner(epoch: "revoked"); await mustReject()
        liveScope = owner(canvas: "different desk"); await mustReject()
        visit.observe(false)
        XCTAssertFalse(visit.visible)
        liveScope = nil; await mustReject()
        visit.observe(true)
        XCTAssertTrue(visit.visible)
        XCTAssertNotEqual(visit.id, admittedVisit)
        liveScope = owner(visit: visit.id); await mustReject()
        // Synchronous owner receipt changes before an authorized response resumes,
        // even when no SwiftUI visibility observer has seen an intermediate Home.
        XCTAssertNil(TutorPDFQuestion.DeskOwner.newVisit(succeeded: false, leavesDesk: true))
        XCTAssertNil(TutorPDFQuestion.DeskOwner.newVisit(succeeded: true, leavesDesk: false))
        let returnedDesk = try XCTUnwrap(TutorPDFQuestion.DeskOwner.newVisit(succeeded: true, leavesDesk: true))
        let returnedAfterChangingBook = try XCTUnwrap(TutorPDFQuestion.DeskOwner.newVisit(succeeded: true, leavesDesk: true))
        XCTAssertNotEqual(returnedDesk, admittedDeskVisit)
        XCTAssertNotEqual(returnedAfterChangingBook, returnedDesk)

        // Exercise the existing grant commit with a changing source during the permission prompt.
        let isolatedDomain = "TutorReviewedPDF." + UUID().uuidString
        let settings = try XCTUnwrap(UserDefaults(suiteName: isolatedDomain))
        defer { settings.removePersistentDomain(forName: isolatedDomain) }
        let permissions = TutorPermissions(defaults: settings)
        let fields: TutorDisclosure = [.question, .materials]
        let receiver = profile.base.absoluteString
        var approvalScope: TutorPDFQuestion.Scope? = scope
        var approvalPrompts = 0
        do {
            _ = try await permissions.approve(fields, scope: scope.identity.scope, receiver: receiver,
                                              label: "Synthetic PDF review", validate: {
                guard pinned.isCurrent(approvalScope, blocks: [a, b]) else { throw CloudFailure.identity }
            }, prompt: { _, asked in
                approvalPrompts += 1
                XCTAssertEqual(asked, fields)
                approvalScope = owner(deskVisit: returnedDesk)
                return true
            })
            XCTFail("A stale PDF selection received a standing disclosure grant")
        } catch {
            XCTAssertEqual(approvalPrompts, 1)
            XCTAssertFalse(permissions.permits(fields, scope: scope.identity.scope, receiver: receiver))
            XCTAssertEqual(calls, 1)
        }

        liveScope = owner(deskVisit: returnedDesk); await mustReject()
        liveScope = owner(deskVisit: returnedAfterChangingBook); await mustReject()
        liveScope = scope
        liveBlocks = [b]; await mustReject()
        var replaced = a
        replaced.data = other
        liveBlocks = [replaced, b]; await mustReject()
        liveBlocks = [a, a, b]; await mustReject()
        liveBlocks = [a, b]
        do {
            _ = try await askFixture { liveScope = owner(deskVisit: returnedAfterChangingBook) }
            XCTFail("A reply from before departure remained eligible for display")
        } catch { XCTAssertEqual(calls, 2) }

        var reads = 0
        do {
            _ = try await TutorSources.PDFLeafPreview.prepare(leaf) {
                reads += 1
                return reads == 1
            }
            XCTFail("A page completed after its review was invalidated")
        } catch { XCTAssertEqual(reads, 2) }
        let restricted = UIGraphicsPDFRendererFormat()
        restricted.documentInfo = [kCGPDFContextOwnerPassword as String: "synthetic-owner",
                                   kCGPDFContextAllowsCopying as String: false]
        let protected = fixture([.green], format: restricted)
        var privateCopy = a
        privateCopy.data = protected
        XCTAssertFalse(try Documents.document(protected).allowsCopying)
        do {
            _ = try await TutorSources.PDFLeafPreview.prepare(.init(document: privateCopy, page: 1)) { true }
            XCTFail("An author-restricted leaf yielded a sendable preview")
        } catch { XCTAssertEqual(error as? DocumentError, .pdfExtraction) }
        // Keep the same page, permission and desk across Stop and the explicit retry.
        // Only the response task is cancelled; the routed input's ID intentionally survives.
        liveScope = scope
        var delivery = TutorDelivery()
        XCTAssertTrue(delivery.begin(input))
        let beforeStop = calls
        let (dispatches, dispatch) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        var release: CheckedContinuation<Void, Never>?
        let stopped = Task { @MainActor () -> String in
            defer { dispatch.finish() }
            do {
                _ = try await askFixture {
                    // Unlike a cancellable sleep, this deliberately allows a reply after Stop.
                    await withCheckedContinuation { continuation in
                        release = continuation
                        dispatch.yield(())
                    }
                }
                return "response accepted"
            } catch is CancellationError {
                return "cancelled"
            } catch {
                return "unexpected fixture error"
            }
        }
        defer {
            stopped.cancel()
            release?.resume()
            dispatch.finish()
        }
        var dispatchIterator = dispatches.makeAsyncIterator()
        let firstDispatch = await dispatchIterator.next()
        XCTAssertNotNil(firstDispatch)
        XCTAssertEqual(calls, beforeStop + 1)
        stopped.cancel()
        XCTAssertNil(delivery.cancel(hasDraft: false), "Stop must not restore a single-page question into the ordinary composer")
        XCTAssertNil(delivery.pending)
        XCTAssertNil(delivery.activePDF(staged: nil))
        let retry = try XCTUnwrap(delivery.retry)
        let retryPage = try XCTUnwrap(retry.pdfQuestion)
        XCTAssertEqual(retryPage, pinned)
        XCTAssertEqual(retry.question, input.question)
        XCTAssertEqual(retry.id, input.id, "A routed input ID is not a task attempt ID")
        XCTAssertTrue(retry.forbidsWebSearch && retry.pages.isEmpty)
        XCTAssertEqual(calls, beforeStop + 1, "Cancelling must not resend")
        XCTAssertTrue(delivery.begin(retry)) // An explicit retry, never a response-triggered resubmit.
        let heldResponse = try XCTUnwrap(release)
        release = nil
        heldResponse.resume()
        let oldOutcome = await stopped.value
        XCTAssertEqual(oldOutcome, "cancelled", "A late response from the stopped task must not be accepted")
        XCTAssertEqual(delivery.activePDF(staged: nil), pinned)
        XCTAssertEqual(calls, beforeStop + 1)
        let retryBody = try retryPage.preview.body(question: retry.question, language: "en")
        let retried = try await askFixture(retryBody)
        XCTAssertEqual(retried.answer, "Only the green page.")
        XCTAssertNil(retried.proposal)
        XCTAssertEqual(calls, beforeStop + 2)
        delivery.complete(retry.id)
        XCTAssertNil(delivery.activePDF(staged: nil))
        XCTAssertNil(delivery.retry)
        XCTAssertEqual(a.data, source)
        XCTAssertEqual(b.data, other)
    }

    @MainActor
    func testPDFOriginRequiresExactStoredAnswerAndPhysicalLeaf() async throws {
        let bounds = CGRect(x: 0, y: 0, width: 96, height: 128)
        func fixture(_ text: String) -> Data {
            UIGraphicsPDFRenderer(bounds: bounds).pdfData { output in
                for page in 1...2 {
                    output.beginPage()
                    ("\(text)\(page)" as NSString).draw(at: CGPoint(x: 8, y: 12), withAttributes: nil)
                }
            }
        }
        let original = BoardBlock(kind: .pdf, title: "Same", data: fixture("A"))
        let leaf = TutorSources.PDFLeaf(document: original, page: 2)
        let checked = try await leaf.originIdentity()
        let source = try XCTUnwrap(checked)
        XCTAssertEqual(source.physicalPage, 1)
        var replacement = original
        replacement.data = fixture("B")
        let changedBytes = try await TutorSources.PDFLeaf(document: replacement, page: 2).originIdentity()
        XCTAssertNotEqual(changedBytes, source)
        let differentPage = try await TutorSources.PDFLeaf(document: original, page: 1).originIdentity()
        XCTAssertNotEqual(differentPage, source)
        replacement = original
        replacement.pageInk = [1: Data()]
        let emptyInk = try await TutorSources.PDFLeaf(document: replacement, page: 2).originIdentity()
        XCTAssertNotEqual(emptyInk, source, "Nil differs from an explicit empty page-ink record")

        let fileManager = FileManager.default
        let board = "synthetic-pdf-origin-" + UUID().uuidString
        let archive = TutorThread.location(board)
        let folder = archive.appendingPathExtension("turns")
        try fileManager.createDirectory(at: archive.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer {
            try? fileManager.removeItem(at: archive)
            try? fileManager.removeItem(at: folder)
        }
        let proofReference = TutorReference(blockID: original.id, page: 1, label: "Synthetic A2")
        let turn = TutorTurn(question: "Question", answer: "Answer A2", sources: [], output: nil, references: [proofReference])
        let conversations = TutorConversations()

        // Fail the real save after append mutates the current in-memory thread.
        try Data("synthetic blocker".utf8).write(to: folder, options: .withoutOverwriting)
        XCTAssertThrowsError(try conversations.append(turn, boardID: board))
        XCTAssertEqual(conversations.current.turns.last?.id, turn.id)
        let afterFailure = await TutorSources.PDFLeaf.archiveContains(turn, source: source, at: archive)
        XCTAssertFalse(afterFailure)

        try fileManager.removeItem(at: folder)
        conversations.select(TutorThread())
        try conversations.append(turn, boardID: board)
        let afterSuccess = await TutorSources.PDFLeaf.archiveContains(turn, source: source, at: archive)
        XCTAssertTrue(afterSuccess)
        XCTAssertEqual(try TutorThread.load(board).first?.turns.last?.id, turn.id)
        let a1 = try XCTUnwrap(differentPage)
        let wrongPage = await TutorSources.PDFLeaf.archiveContains(turn, source: a1, at: archive)
        XCTAssertFalse(wrongPage)

        // The archive intentionally keeps an already-existing payload file for the same ID.
        // A different thread can append successfully yet expose a different in-memory answer.
        let wrongAnswer = TutorTurn(id: turn.id, question: turn.question, answer: "Different answer", sources: [],
                                    output: nil, references: [proofReference])
        conversations.select(TutorThread())
        try conversations.append(wrongAnswer, boardID: board)
        XCTAssertEqual(conversations.current.turns.last?.answer, wrongAnswer.answer)
        XCTAssertEqual(try TutorThread.load(board).first?.turns.last?.answer, turn.answer)
        let reused = await TutorSources.PDFLeaf.archiveContains(wrongAnswer, source: source, at: archive)
        XCTAssertFalse(reused, "A reused ID does not verify the actual saved answer")
    }
}
