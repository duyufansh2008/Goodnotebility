import SwiftUI
import Observation
import PencilKit

@MainActor @Observable
final class DeskTutorState {
    var visible = false
    var pdfDeskVisit = UUID()
    var collapsed = false
    var auto = false
    @ObservationIgnored var namingTask: Task<Void, Never>?
    var focus: TutorFocus?
    var collapsedAt: TutorCanvasShortcutScope?
    var idleAt: TutorCanvasShortcutScope?
}

extension WritingDesk {
    var tutorCanvasScope: TutorCanvasShortcutScope {
        .init(generation: account.generation, workspace: library.workspace, book: library.current.id, canvas: library.canvasID)
    }

    var permitsCollapsedTutorToolKeys: Bool {
        guard tutorUI.visible, tutorUI.collapsed, library.current.id == book.id else { return false }
        // Keep editorBusy (system navigation and workspace switching) unchanged. These
        // are only local instrument keys, never paste, delete, Return or a notebook switch.
        let safe = phase == .active && !account.workspaceLocked && !showLibrary && !showQuestions &&
            panel == nil && imports.selection == nil && !reading && !showSettings && !pickingPhoto && !rename && !busy &&
            graphLaunch == nil && staged == nil && imports.choice == nil && imports.pages == nil && sheetInPlace == nil && sharing == nil &&
            !filesOpen && board.ready && !board.typingOnCanvas && !board.isFocused && !board.inkBusy && !board.voice.locked &&
            !board.voice.settings && !board.voice.expanded && board.voice.error.isEmpty &&
            board.status == .saved && board.issue == nil && library.problem == nil && board.selected == nil &&
            board.inkSelection == nil && !board.hasLassoLabels && board.pencilMenu == nil && !board.palette
        return TutorCanvasShortcutScope.permits(tutorCanvasScope, collapsedAt: tutorUI.collapsedAt, idleAt: tutorUI.idleAt, canvasSafe: safe)
    }

    func collapseTutor() {
        // Removing the Tutor's own input relinquishes its responder. Never broadcast a
        // resignation to the key window: another canvas or scene may own its keyboard.
        tutorUI.collapsedAt = tutorCanvasScope
        tutorUI.collapsed = true
    }

    func showTutor(auto: Bool, focus: TutorFocus? = nil) {
        board.tutorWriting.pause()
        if !tutorUI.visible || focus != nil { tutorUI.focus = focus }
        if focus != nil && board.instrument == .lasso { board.instrument = .pen }
        tutorUI.collapsedAt = nil
        tutorUI.idleAt = nil
        tutorUI.auto = auto
        board.summonCenter = nil
        tutorUI.collapsed = false
        tutorUI.visible = true
    }

    func tutor(in layout: DeskLayout) -> some View {
        TutorFrame(layout:layout, collapsed:tutorUI.collapsed, wide:tutorWide) {
            AssistantPanel(account: account, library: library, boardID: (account.inAccountWorkspace ? account.subject : "") + ":" + book.id.uuidString,
                              shelfVisible: showLibrary, snapshot: { board.tutorSnapshot() }, blocks: { board.allBlocks }, apply: { item in
                                  if board.isFocused, !board.blocks.contains(where: { $0.id == item.id }),
                                     board.allBlocks.contains(where: { $0.id == item.id }) { board.exitFocus() }
                                  board.apply(item)
                              },
                              focus: $tutorUI.focus, inkContext: { TutorFocus.describe(board.drawing, within: board.visible) },
                              insert: { item, box in board.addLesson(item, beside: box) },
                              annotate: { item, box in try board.annotateLesson(item, around: box) },
                              drawing: { board.drawing }, viewport: { board.visible },
                              insertHandout: { items, anchor, paper in
                                  try board.addHandout(items, beside: anchor, within: paper)
                              },
                              studySurface: {
                                  guard board.ready, !board.isFocused, !board.voice.locked, !board.inkBusy else { return nil }
                                  if let pages = board.pages {
                                      let page = board.currentPage
                                      guard (0..<pages.count).contains(page) else { return nil }
                                      let id = pages.sheets.indices.contains(page) ? pages.sheets[page].id : nil
                                      return TutorStudySurface(canvas: library.canvasID, pageID: id,
                                                              paper: pages.frame(page))
                                  }
                                  return TutorStudySurface(canvas: library.canvasID, pageID: nil, paper: nil)
                              },
                              summoned: tutorUI.auto, close: {
                                  tutorUI.pdfDeskVisit = UUID()
                                  tutorUI.visible = false
                              },
                              search: { openSearchForInspection() },
                              locate: { id, page, seconds in
                                  guard let block = board.allBlocks.first(where: { $0.id == id }) else { return }
                                  openResult(book, Destination(point: CGPoint(x: block.frame.midX, y: block.frame.midY),
                                                       block: id, page: page, recording: seconds.map { RecordingLocation(time: $0, summary: false) })) {
                                      tutorUI.visible = false
                                  }
                              }, visible: board.visible, selectedID: board.selected, locateSearch: { hit in
                                  openResult(hit.book, Destination(point: hit.point, block: hit.block, page: hit.page, bounds: hit.bounds,
                                                                    recording: hit.recording, graphFormula: hit.graphFormula,
                                                                    questionSheet: hit.questionSheet)) {
                                      tutorUI.visible = false
                                  }
                              }, openQuestions: {
                                  openFullQuestions { tutorUI.visible = false; showQuestions = true }
                              }, openGraph: { launch in
                                  tutorUI.visible = false
                                  graphLaunch = launch
                              }, controller: board, pdfDeskOwner: {
                                  guard tutorUI.visible, !tutorUI.collapsed, let generation = inlineSheetOwnerGeneration else { return nil }
                                  return TutorPDFQuestion.DeskOwner(generation: generation, visit: tutorUI.pdfDeskVisit)
                              }, openPDFPlacement: { request in
                                  openTutorPDFPlacement(source: request.source, leaf: request.leaf,
                                                        acceptedAnswer: request.literalAnswer,
                                                        stillShowsAcceptedAnswer: request.stillShowsAcceptedAnswer)
                              }, collapse: { collapseTutor() },
                              expand: layout.work.width >= 720 ? { tutorWide.toggle() } : nil,
                              expanded: tutorWide, startLive:{ point,typing in startLive(at:point,typing:typing) }, minimized:tutorUI.collapsed,
                              reportIdle: { scope in tutorUI.idleAt = scope })
        }.id(account.subject)
    }

    func nameFromContent() {
        guard !busy, let owner = openingOwner() else { return }
        busy = true
        tutorUI.namingTask = Task {
            defer { busy = false; tutorUI.namingTask = nil }
            guard ownsDeskWork(owner) else { return }
            do {
                guard TutorSources.permitsCanvasCapture(board.allBlocks, in: board.visible) else {
                    throw DocumentError.pdfExtraction
                }
                let title = try await Tutor.name(account: account,
                    context: "",
                    snapshot: board.snapshot())
                guard ownsDeskWork(owner) else { return }
                self.title = title
                rename = true
            } catch {
                if ownsDeskWork(owner) { board.issue = error.localizedDescription }
            }
        }
    }
}
