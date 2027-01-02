import SwiftUI

struct QuestionPlaybackTarget: Equatable {
    let book: UUID
    let directory: URL
    let block: String?
    let page: Int?
    let bounds: CGRect?
    let pageCoordinates: Bool
    let sheet: QuestionSheetAnchor?

    init(_ destination: Destination, in notebook: Notebook) {
        book = notebook.id
        directory = notebook.directory
        block = destination.block
        page = destination.page
        bounds = destination.bounds
        pageCoordinates = destination.pageCoordinates
        sheet = destination.questionSheet
    }
}

struct QuestionPlaybackDestination {
    let id = UUID()
    let scope: QuestionPlaybackScope
    let target: QuestionPlaybackTarget
    let files: BoardStore.JournalFiles
    let liveSource: QuestionPlaybackLiveSource?

    @MainActor
    func stillAddresses(_ value: Destination, notebook: Notebook, board: CanvasController) -> Bool {
        guard value.reviewInk, value.recording == nil, value.graphFormula == nil,
              target == QuestionPlaybackTarget(value, in: notebook) else { return false }
        if let liveSource { return liveSource.matches(value, board: board) }
        return (try? notebook.store.journalFiles()) == files
    }
}

struct QuestionPlaybackDeparture {
    let notebook: Notebook
    let destination: Destination
    let card: UUID
    let cover: UUID
    let witness: QuestionPlaybackDestination
}

extension WritingDesk {
    var questionPlaybackScope: QuestionPlaybackScope? {
        guard let generation = openingOwner(), generation == account.generation,
              library.workspace == account.intendedWorkspaceKey, UIApplication.shared.isProtectedDataAvailable,
              library.books.contains(where: { $0.id == book.id && $0.directory == book.directory && !$0.archived })
        else { return nil }
        return .init(book: book.id, directory: book.directory, workspace: library.workspace,
                     generation: generation, canvas: openingCanvasID, editor: openingToken)
    }

    // Opening a notebook and dismissing the source question are not competing
    // intents. Deliberately keep them separate from opening anything else.
    var questionPlaybackCovered: Bool {
        panel != nil || imports.selection != nil || reading || showSettings || tutorUI.visible ||
            pickingPhoto || rename || busy || graphLaunch != nil || staged != nil || imports.choice != nil ||
            imports.pages != nil || sheetInPlace != nil || sharing != nil || filesOpen ||
            board.voice.expanded || board.voice.settings || !board.voice.error.isEmpty ||
            board.issue != nil || library.problem != nil || access.request != nil ||
            exportUI.progress != nil || board.palette || board.pencilMenu != nil
    }

    var acceptsQuestionPlayback: Bool {
        board.ready && !editorBusy && !showLibrary && !questionPlaybackCovered && questionPlaybackScope != nil &&
            !board.inkBusy && !board.committingNotebookEdit && !board.voice.locked
    }

    func abandonQuestionPlayback() {
        questionUI.cancelPlaybackDeparture()
        board.voice.cancelQuestionPlayback()
        // A retiring desk may still receive a lifecycle callback after the
        // new book gets its ticket. Never clear the newer desk's route.
        if let scope = destination?.questionPlayback?.scope, scope.book == book.id && scope.directory == book.directory &&
            scope.canvas == openingCanvasID && scope.editor == openingToken { destination = nil }
    }

    var canBeginQuestionPlaybackCover: Bool {
        // The Boolean binding can clear before the native dismissal callback.
        !showQuestions && questionUI.cover == nil
    }

    func beginQuestionPlaybackCover() -> Bool {
        guard canBeginQuestionPlaybackCover else { return false }
        abandonQuestionPlayback()
        questionUI.cover = UUID()
        return true
    }

    func stageQuestionPlayback(_ item: Notebook, _ target: Destination, card: UUID, cover: UUID?) {
        guard let cover, cover == questionUI.cover, showQuestions else { return }
        abandonQuestionPlayback()
        guard phase == .active, let owner = questionPlaybackScope,
              library.books.contains(where: { $0.id == item.id && $0.directory == item.directory && !$0.archived }),
              item.directory == owner.directory else { return }
        guard let files = try? item.store.journalFiles() else {
            board.issue = String(localized: "录音或位置已变化，请从题卡重新回听。", table: "Recording")
            return
        }
        let sameLoaded = item.id == book.id && board.ready
        let liveSource = sameLoaded ? QuestionPlaybackLiveSource.capture(target, board: board) : nil
        if sameLoaded && (target.pageCoordinates || target.questionSheet != nil) && liveSource == nil {
            board.issue = String(localized: "录音或位置已变化，请从题卡重新回听。", table: "Recording")
            return
        }
        questionUI.departure = .init(notebook: item, destination: target, card: card, cover: cover,
                                          witness: .init(scope: owner, target: .init(target, in: item),
                                                         files: files, liveSource: liveSource))
    }

    func finishQuestionDismissal(cover: UUID?) {
        guard let cover, cover == questionUI.cover else { return }
        questionUI.cover = nil
        questionUI.seed = nil
        questionUI.resume = nil
        guard let departure = questionUI.departure, departure.cover == cover else { return }
        questionUI.departure = nil
        guard phase == .active, !questionPlaybackCovered, questionPlaybackScope == departure.witness.scope else { return }
        openResult(departure.notebook, departure.destination, questionPlayback: departure.witness) {
            studyReturn = .question(departure.card)
        }
    }

    func chooseQuestionPlayback(_ offer: QuestionPlaybackOffer, _ option: QuestionPlaybackOffer.Candidate) {
        guard board.voice.questionPlaybackOffer?.id == offer.id else { return }
        guard acceptsQuestionPlayback, let scope = questionPlaybackScope, scope == offer.scope else {
            board.voice.cancelQuestionPlayback(nonce: offer.id)
            return
        }
        if !board.voice.chooseQuestionPlayback(nonce: offer.id, option: option, scope: scope) {
            board.issue = String(localized: "录音或位置已变化，请从题卡重新回听。", table: "Recording")
        }
    }
}

struct QuestionPlaybackChoices<Fallback: View>: View {
    @ObservedObject var voice: RecordingSession
    let pages: NotePages?
    let visible: Bool
    let work: CGRect
    let choose: (QuestionPlaybackOffer, QuestionPlaybackOffer.Candidate) -> Void
    let fallback: () -> Fallback

    init(voice: RecordingSession, pages: NotePages?, visible: Bool, work: CGRect,
         choose: @escaping (QuestionPlaybackOffer, QuestionPlaybackOffer.Candidate) -> Void,
         @ViewBuilder fallback: @escaping () -> Fallback) {
        self.voice = voice
        self.pages = pages
        self.visible = visible
        self.work = work
        self.choose = choose
        self.fallback = fallback
    }

    var body: some View {
        if visible, !voice.locked, !voice.expanded, !voice.settings, voice.error.isEmpty,
           let offer = voice.questionPlaybackOffer {
            let width = min(340, max(1, work.width - 12))
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) { title; Spacer(minLength: 0); cancel(offer.id) }
                        VStack(alignment: .leading, spacing: 2) { title; cancel(offer.id) }
                    }
                    ForEach(offer.options) { option in
                        Button { choose(offer, option) } label: {
                            rowLabel(option)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(option.title.isEmpty ? Text("录音") : Text(verbatim: option.title))
                        .accessibilityValue(accessiblePosition(option))
                        .accessibilityIdentifier("question-playback-" + option.id)
                    }
                }
                .padding(10)
            }
            .frame(width: width, height: min(244, max(44, work.height - 64)))
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .offset(x: work.midX - width / 2, y: work.minY + 48)
            .accessibilityIdentifier("question-playback-choices")
        } else { fallback() }
    }

    private var title: some View {
        Text("选择这道题的录音", tableName: "Recording").font(.headline).accessibilityAddTraits(.isHeader)
    }

    private func cancel(_ nonce: UUID) -> some View {
        Button("取消") { voice.cancelQuestionPlayback(nonce: nonce) }.frame(minWidth: 44, minHeight: 44)
    }

    private func accessiblePosition(_ option: QuestionPlaybackOffer.Candidate) -> Text {
        let ordinal = Text("画板第 \(option.ordinal) 段 · \(Recording.clock(option.anchorTime))")
        if let page = pages?.ownedSheetIndex(for: option.frame) {
            return ordinal + Text(verbatim: ", ") + Text("第 \(page + 1) 页")
        }
        return ordinal
    }

    @ViewBuilder private func rowLabel(_ option: QuestionPlaybackOffer.Candidate) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if option.title.isEmpty { Text("录音") }
            else { Text(verbatim: option.title) }
            Text("画板第 \(option.ordinal) 段 · \(Recording.clock(option.anchorTime))")
                .font(.caption).foregroundStyle(.secondary)
            if let page = pages?.ownedSheetIndex(for: option.frame) {
                Text("第 \(page + 1) 页").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
