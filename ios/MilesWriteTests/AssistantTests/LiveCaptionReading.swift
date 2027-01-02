import SwiftUI
import UIKit
import XCTest
@testable import MilesWrite

extension AssistantTests {
    private func longCaptionReading() -> String {
        "FIRST-CAPTION-SENTINEL " + String(repeating: "一段课程解释🙂", count: 90) + " LAST-CAPTION-SENTINEL"
    }

    func testLiveCaptionPreviewRetainsTailButLongReadingRetainsExactWholeSegment() {
        let words = longCaptionReading()
        XCTAssertGreaterThan(words.count, 600)
        XCTAssertFalse(LiveCaptionReading.isTruncated(String(repeating: "学", count: 440)))
        XCTAssertTrue(LiveCaptionReading.isTruncated(String(repeating: "学", count: 441)))
        let preview = LiveCaptionReading.preview(words)
        XCTAssertEqual(preview.count, 440)
        XCTAssertEqual(preview, String(words.suffix(440)))
        XCTAssertFalse(preview.contains("FIRST-CAPTION-SENTINEL"))
        XCTAssertTrue(preview.hasSuffix("LAST-CAPTION-SENTINEL"))
    }

    @MainActor
    func testFullCaptionReadingIsNotReplayAndDoesNotChangeSessionAudioOrPause() throws {
        let scope = TutorCanvasShortcutScope(generation: 2, workspace: "guest", book: UUID(), canvas: "note")
        let session = LiveSession(), voice = RecordingSession(), words = longCaptionReading()
        session.begin(at: nil, voice: voice, scope: scope, typing: true)
        defer { session.end() }
        session.keyboard = false
        session.phase = .speaking
        session.spoken = true
        session.turn = .init(text: "fixture question")
        let turn = session.turn?.id
        session.publishNarratedCaption(words)
        session.history = ["previous answer", words]
        let owns: @MainActor (TutorCanvasShortcutScope) -> Bool = { $0 == scope }
        let history = session.history
        #if DEBUG && targetEnvironment(simulator)
        // Use the existing held speech fixture: a real TutorSpeech playback
        // identity remains current without installing voices or making sound.
        let playback = UUID()
        session.speech.heldTurn = playback
        session.speech.read(words, id: playback)
        XCTAssertEqual(session.speech.current, playback)
        let stopCount = session.speech.stopCount
        #endif
        XCTAssertTrue(session.canOfferFullCaption)
        session.openCaptionReader(in: scope, words: words, ownedBy: owns)
        let first = try XCTUnwrap(session.captionReader)
        let visible = try XCTUnwrap(session.visibleCaption(in: first, ownedBy: owns))
        XCTAssertEqual(visible, words)
        session.openCaptionReader(in: scope, words: words, ownedBy: owns) // rapid repeated tap keeps the same sheet
        XCTAssertEqual(session.captionReader?.id, first.id)
        XCTAssertTrue(visible.hasPrefix("FIRST-CAPTION-SENTINEL"))
        XCTAssertTrue(visible.hasSuffix("LAST-CAPTION-SENTINEL"))
        XCTAssertEqual(session.phase, .speaking)
        XCTAssertEqual(session.turn?.id, turn)
        XCTAssertEqual(session.history, history)
        XCTAssertFalse(session.paused)
        XCTAssertFalse(session.input.active)
        XCTAssertFalse(session.showingHistory)
        XCTAssertFalse(session.resumeAfterHistory)
        XCTAssertFalse(session.wantsVoice)
        session.closeCaptionReader(id: first.id)
        XCTAssertNil(session.captionReader)
        XCTAssertNil(session.visibleCaption(in: first, ownedBy: owns))

        session.paused = true
        session.speech.pauseLive(true)
        session.openCaptionReader(in: scope, words: words, ownedBy: owns)
        let second = try XCTUnwrap(session.captionReader)
        XCTAssertNotEqual(second.id, first.id)
        session.closeCaptionReader(id: first.id) // a delayed Done cannot dismiss the fresh offer
        // These are the same read/dismiss operations used by the native sheet binding.
        XCTAssertNil(session.presentedCaptionReader(id: first.id))
        XCTAssertNil(session.presentedCaptionReader(id: nil))
        session.dismissPresentedCaptionReader(id: first.id)
        session.dismissPresentedCaptionReader(id: nil)
        XCTAssertEqual(session.presentedCaptionReader(id: second.id), second)
        XCTAssertEqual(session.captionReader?.id, second.id)
        XCTAssertEqual(session.visibleCaption(in: second, ownedBy: owns), words)
        XCTAssertTrue(session.paused)
        session.dismissPresentedCaptionReader(id: second.id)
        XCTAssertNil(session.captionReader)
        XCTAssertTrue(session.paused)
        XCTAssertEqual(session.phase, .speaking)
        XCTAssertEqual(session.turn?.id, turn)
        XCTAssertEqual(session.history, history)
        XCTAssertFalse(session.input.active)
        XCTAssertFalse(session.showingHistory)
        #if DEBUG && targetEnvironment(simulator)
        XCTAssertEqual(session.speech.current, playback)
        XCTAssertEqual(session.speech.stopCount, stopCount)
        #endif
    }

    @MainActor
    func testLiveCaptionReadingRejectsStaleOffersAndDoesNotCrossWorkspaceOrBook() throws {
        let scope = TutorCanvasShortcutScope(generation: 2, workspace: "a", book: UUID(), canvas: "first")
        let next = TutorCanvasShortcutScope(generation: 2, workspace: "a", book: UUID(), canvas: "second")
        let foreign = TutorCanvasShortcutScope(generation: 3, workspace: "b", book: UUID(), canvas: "other")
        let session = LiveSession(), voice = RecordingSession(), words = longCaptionReading()
        session.begin(at: nil, voice: voice, scope: scope, typing: true)
        defer { session.end() }
        var currentOwner = scope
        var unlocked = true
        let mountedVisit = UUID()
        var openingVisit = mountedVisit
        // Model the actual desk changing before the session's attach/onChange,
        // including a different opening token with the same logical scope.
        let owns: @MainActor (TutorCanvasShortcutScope) -> Bool = {
            unlocked && openingVisit == mountedVisit && currentOwner == $0
        }
        session.phase = .answering
        // A long progress sentence or system error does not publish a lecture.
        session.caption = words + " raw progress or error"
        XCTAssertFalse(session.canOfferFullCaption)
        session.openCaptionReader(in: scope, words: session.caption, ownedBy: owns)
        XCTAssertNil(session.captionReader)
        session.publishNarratedCaption(words + " updated")
        session.openCaptionReader(in: scope, words: words, ownedBy: owns)
        XCTAssertNil(session.captionReader)
        session.publishNarratedCaption(words)
        session.transcript = "pending user input"
        XCTAssertFalse(session.canOfferFullCaption)
        session.openCaptionReader(in: scope, words: words, ownedBy: owns)
        XCTAssertNil(session.captionReader)
        session.transcript = ""
        session.permission = "unapproved recipient"
        XCTAssertFalse(session.canOfferFullCaption)
        session.openCaptionReader(in: scope, words: words, ownedBy: owns)
        XCTAssertNil(session.captionReader)
        session.permission = nil
        session.openCaptionReader(in: scope, words: words, ownedBy: owns)
        let first = try XCTUnwrap(session.captionReader)
        session.permission = "unapproved recipient"
        XCTAssertNil(session.visibleCaption(in: first, ownedBy: owns)) // immediate, before the view's dismissal callback
        session.closeCaptionReader(id: first.id)
        session.permission = nil
        session.openCaptionReader(in: scope, words: words, ownedBy: owns)
        let second = try XCTUnwrap(session.captionReader)
        unlocked = false
        XCTAssertNil(session.visibleCaption(in: second, ownedBy: owns))
        unlocked = true
        openingVisit = UUID()
        XCTAssertNil(session.visibleCaption(in: second, ownedBy: owns)) // remounted editor, same logical scope
        session.closeCaptionReader(id: second.id)
        session.openCaptionReader(in: scope, words: words, ownedBy: owns)
        XCTAssertNil(session.captionReader)
        openingVisit = mountedVisit
        session.openCaptionReader(in: scope, words: words, ownedBy: owns)
        let currentVisitReader = try XCTUnwrap(session.captionReader)
        currentOwner = next
        XCTAssertNil(session.visibleCaption(in: currentVisitReader, ownedBy: owns)) // before attach
        session.closeCaptionReader(id: currentVisitReader.id)
        session.openCaptionReader(in: scope, words: words, ownedBy: owns)
        XCTAssertNil(session.captionReader) // actual desk already switched
        currentOwner = scope
        session.openCaptionReader(in: scope, words: words, ownedBy: owns)
        let inFlight = try XCTUnwrap(session.captionReader)
        currentOwner = next
        session.plannedBook = next.book
        session.attach(to: next, voice: voice)
        XCTAssertTrue(session.active)
        XCTAssertNil(session.captionReader)
        XCTAssertNil(session.visibleCaption(in: inFlight, ownedBy: owns))
        // The existing compact caption can briefly predate the planned switch.
        // A stale tap, or an offer in the new scope for that retained caption, is denied.
        XCTAssertEqual(session.caption, words)
        XCTAssertFalse(session.canOfferFullCaption)
        session.openCaptionReader(in: scope, words: words, ownedBy: owns)
        session.openCaptionReader(in: next, words: words, ownedBy: owns)
        XCTAssertNil(session.captionReader)
        // Even setting a long raw progress message from the new desk does not grant it.
        session.caption = words + " raw error for second book"
        XCTAssertFalse(session.canOfferFullCaption)
        session.openCaptionReader(in: next, words: session.caption, ownedBy: owns)
        XCTAssertNil(session.captionReader)
        session.publishNarratedCaption(words + " for second book")
        session.openCaptionReader(in: next, words: session.caption, ownedBy: owns)
        let current = try XCTUnwrap(session.captionReader)
        currentOwner = foreign
        XCTAssertNil(session.visibleCaption(in: current, ownedBy: owns))
        session.attach(to: foreign, voice: voice)
        XCTAssertFalse(session.active)
        XCTAssertNil(session.captionReader)
        XCTAssertNil(session.visibleCaption(in: current, ownedBy: owns))
        XCTAssertEqual(session.caption, "")
        XCTAssertFalse(session.input.active)
        session.begin(at: nil, voice: voice, scope: foreign, typing: true)
        session.publishNarratedCaption(words)
        session.openCaptionReader(in: foreign, words: words, ownedBy: owns)
        let last = try XCTUnwrap(session.captionReader)
        session.end()
        XCTAssertNil(session.captionReader)
        XCTAssertNil(session.visibleCaption(in: last, ownedBy: owns))
    }

    func testLiveCaptionReadingTranslationsAreInBothAppBundles() throws {
        for (language, full, expand, title) in [("en", "Full", "Read full caption", "This caption"),
                                                 ("zh-Hant", "全文", "展開本段字幕", "本段字幕")] {
            let url = try XCTUnwrap(Bundle.main.url(forResource: language, withExtension: "lproj"))
            let bundle = try XCTUnwrap(Bundle(url: url))
            XCTAssertEqual(bundle.localizedString(forKey: "全文", value: "MISSING", table: "Assistant"), full)
            XCTAssertEqual(bundle.localizedString(forKey: "展开本段字幕", value: "MISSING", table: "Assistant"), expand)
            XCTAssertEqual(bundle.localizedString(forKey: "本段字幕", value: "MISSING", table: "Assistant"), title)
        }
    }

    @MainActor
    func testLiveCaptionReadingUsesScrollableContentAtNarrowAccessibilitySize() {
        let words = longCaptionReading()
        // Mount the same content view used by the native sheet, not a mock View.
        // This verifies constrained SwiftUI layout; actual scroll/VoiceOver remain
        // part of the subsequent simulator UI / physical-device examination.
        for size in [DynamicTypeSize.large, .accessibility3] {
            let proposal = CGSize(width: 320, height: 480)
            let host = UIHostingController(rootView: LiveCaptionReadingContent(words: words,
                phaseLabel: "讲解中", monitoring: true).environment(\.dynamicTypeSize, size))
            host.loadViewIfNeeded()
            host.view.frame = CGRect(origin: .zero, size: proposal)
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            let fitted = host.sizeThatFits(in: proposal)
            XCTAssertTrue(fitted.width.isFinite && fitted.height.isFinite)
            XCTAssertGreaterThan(fitted.width, 0)
            XCTAssertGreaterThan(fitted.height, 0)
            XCTAssertLessThanOrEqual(fitted.width, proposal.width + 1)
            XCTAssertLessThanOrEqual(fitted.height, proposal.height + 1)
        }
    }
}
