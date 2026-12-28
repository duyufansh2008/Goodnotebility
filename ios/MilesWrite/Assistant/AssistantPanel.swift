import SwiftUI
import PencilKit
import AVFoundation
import PhotosUI
import UniformTypeIdentifiers

/// Only a matching, quiet, collapsed Tutor may yield *tool-selection* keys to its own canvas.
struct TutorCanvasShortcutScope: Equatable {
    let generation: UInt64
    let workspace: String
    let book: UUID
    let canvas: String

    static func mayHandleKey(activeWindow: Bool, presentedSurface: Bool, recordingSurface: Bool, competingInput: Bool) -> Bool {
        activeWindow && !presentedSurface && !recordingSurface && !competingInput
    }

    static func permits(_ current: Self, collapsedAt: Self?, idleAt: Self?, canvasSafe: Bool) -> Bool {
        canvasSafe && collapsedAt == current && idleAt == current
    }
}

/// Input to the one native preview. This does not grant placement or write permission.
struct TutorPDFPlacementRequest {
    let source: BoardBlock
    let leaf: Int
    let literalAnswer: String
    let stillShowsAcceptedAnswer: @MainActor () -> Bool
}

struct AssistantPanel: View {
    @ObservedObject var account: CloudAccount
    @ObservedObject var library: Library
    let boardID: String
    let shelfVisible: Bool
    let snapshot: () -> UIImage?
    let blocks: () -> [BoardBlock]
    let apply: (BoardBlock) -> Void
    @Binding var focus: TutorFocus?
    let inkContext: () -> String
    let insert: (BoardBlock, CGRect?) -> Void
    let annotate: (BoardBlock, CGRect) throws -> Void
    let drawing: () -> PKDrawing
    let viewport: () -> CGRect?
    let insertHandout: ([BoardBlock], CGRect?, CGRect?) throws -> Void
    let studySurface: () -> TutorStudySurface?
    var summoned = false
    var close: (() -> Void)?
    var search: (() -> Void)?
    var locate: ((String, Int, Double?) -> Void)?
    var visible: CGRect?
    var selectedID: String?
    var locateSearch: ((SearchHit) -> Void)? = nil
    var openQuestions: (() -> Void)? = nil
    var openGraph: ((GraphLaunch) -> Void)? = nil
    var controller: CanvasController? = nil
    var pdfDeskOwner: @MainActor () -> TutorPDFQuestion.DeskOwner? = { nil }
    var openPDFPlacement: (@MainActor (TutorPDFPlacementRequest) -> Bool)? = nil
    var collapse: (() -> Void)? = nil
    var expand: (() -> Void)? = nil
    var expanded = false
    var startLive: ((CGPoint,Bool) -> Void)?
    @State private var plan: TutorDraft?
    @State private var writingOffer: TutorWritingPlan?
    @State private var progressCount = 1
    // Reopening a conversation restores a local undo option only. Do not
    // automatically restore prior drawing references to a new request.
    @State private var plannerEditID: UUID?
    private struct CopyReceipt: Equatable {
        let turnID: UUID
        let event = UUID()
    }
    @State private var copyReceipt: CopyReceipt?
    @State private var course = TutorNotebookStyle()
    @State private var styleSheet = false
    @State private var canvasCapture: TutorCanvasCapture?
    @State private var attachments = TutorAttachments()
    @State private var conversations = TutorConversations()
    private var thread: TutorThread { conversations.current }
    @State private var showLearningTools = false
    @State private var modelSettings = false
    @State private var destination = ""
    @State private var appleSelected = false
    private var providerScope: String { TutorVault.scope(subject: account.subject, personal: account.inAccountWorkspace) }
    private var provider: TutorModelChoice { TutorModelChoice.read(providerScope) }
    @State private var source: BoardBlock?
    @StateObject private var speech = TutorSpeech()
    @StateObject private var dictation = TutorDictation()
    var minimized = false
    var reportIdle: (TutorCanvasShortcutScope?) -> Void = { _ in }
    @State private var didSummon = false

    @Environment(\.dismiss) private var dismiss
    @State private var message = ""
    @State private var request = TutorRequestState()
    @State private var edit: TutorEdit?
    @State private var errorText = ""
    @State private var ready = false
    @State private var share: TutorShare?
    @AppStorage("tutorSearchWorkspace") private var inspect = false
    @AppStorage("localOCR") private var localOCR = false
    @AppStorage("imageOCR") private var imageOCR = false
    @State private var reviewedSelection: UUID?
    @State private var includeReading = false
    @State private var selectionText = ""
    @State private var readingSelection = false
    @AppStorage("lowPower") private var lowPower = false
    @State private var draftID = ""
    @State private var activeWorkspace = ""
    @State private var activeBook: UUID?
    @State private var added = Set<UUID>()
    @State private var noteProvider: String?
    @State private var noteDraft = ""
    @State private var showCapture = false
    @State private var practiceSheet: TutorPracticeSheet?
    @State private var memoryKey: String?
    private struct HandoutDraft: Identifiable {
        let id = UUID()
        let turn: TutorTurn
        let board: String
        let book: UUID
        let workspace: String
        let generation: UInt64
    }
    @State private var handout: HandoutDraft?
    @State private var pdfReview: TutorPDFReviewEntry?
    @State private var pdfQuestion: TutorPDFQuestion?
    @State private var pdfVisit = TutorPDFQuestion.Visit()

    /// A live answer fact only. It cannot authorize PDF writes and never comes from the transcript.
    struct AcceptedPDFLeafOrigin: Equatable {
        let threadID: UUID
        let turnID: UUID
        let attemptID: UUID
        let source: TutorSources.PDFLeaf.OriginIdentity
        let answer: TutorSources.PDFOriginBytes

        fileprivate init(threadID: UUID, turnID: UUID, attemptID: UUID,
                         source: TutorSources.PDFLeaf.OriginIdentity, answer: TutorSources.PDFOriginBytes) {
            self.threadID = threadID
            self.turnID = turnID
            self.attemptID = attemptID
            self.source = source
            self.answer = answer
        }
    }

    private struct PDFOriginCustody: Equatable {
        let board: TutorHistoryTicket.Scope
        let canvas: String
        let panelVisit: UUID
        let deskVisit: UUID
        let configurationRevision: String?
        let permissionEpoch: String?
    }

    private final class PDFOriginWindow {
        weak var value: UIWindow?

        init(_ window: UIWindow) { value = window }
    }

    private struct PDFPlacementStamp {
        let editor: ObjectIdentifier
        let revision: Int
        let index: Int
        let frame: CGRect
    }

    private struct PDFOriginRecord {
        let origin: AcceptedPDFLeafOrigin
        let custody: PDFOriginCustody
        let window: PDFOriginWindow
        let expires: TimeInterval
        let placement: PDFPlacementStamp?
    }
    @State private var acceptedPDFOrigin: PDFOriginRecord?
    @State private var pdfOriginPendingAttempt: UUID?
    @State private var pdfOriginPreparation: Task<Void, Never>?
    @State private var pdfPlacementOpenAttempt: UUID?

    private func retirePDFOrigin() {
        pdfPlacementOpenAttempt = nil
        acceptedPDFOrigin = nil
        pdfOriginPendingAttempt = nil
        pdfOriginPreparation?.cancel()
        pdfOriginPreparation = nil
    }
    @State private var textOnly = false
    @State private var relayEnabled = false
    @State private var sendAccess = TutorSendPlan.Access()
    @State private var explicitWeb = false
    @State private var contextRequested = false
    @State private var includeBoard = true
    @State private var includeHistory = true
    @State private var includeMemory = true
    @State private var includePractice = true
    @State private var pinScreenshot = false
    @State private var confirmFormula = false
    @State private var formulaProposal: UUID?
    @State private var following = true
    @State private var mediaSeconds: Double?
    @State private var studySession: TutorStudySession?
    @State private var offline = false
    @AppStorage("semanticSearch") private var semanticSearch = false

    private var activePDFQuestion: TutorPDFQuestion? { request.pending?.pdfQuestion ?? pdfQuestion }
    private var pdfQuestionPending: Bool { request.pending?.pdfQuestion != nil }
    private var canChangeConversation: Bool { activePDFQuestion == nil && pdfReview == nil }

    private var collapsedIdleScope: TutorCanvasShortcutScope? {
        // Don't scan input, transcripts or the canvas while the panel is expanded.
        guard minimized, hasActiveBoard, controller?.tutorWriting.presented != true else { return nil }
        guard message.isEmpty, attachments.pages.isEmpty, attachments.name.isEmpty, attachments.item == nil, focus == nil,
              !explicitWeb, !contextRequested, !pinScreenshot, !request.isRunning,
              request.pending == nil, request.retry == nil, request.interrupted.isEmpty, request.partial.isEmpty,
              edit == nil, plan == nil, !confirmFormula, !dictation.active, speech.current == nil else { return nil }
        guard !attachments.picking, share == nil, source == nil, !modelSettings, conversations.ticket == nil, !attachments.showingPages,
              !showCapture, !styleSheet, practiceSheet == nil, handout == nil, studySession == nil,
              !offline, memoryKey == nil, noteProvider == nil, request.status.isEmpty, errorText.isEmpty else { return nil }
        return .init(generation: account.generation, workspace: library.workspace,
                     book: library.current.id, canvas: library.canvasID)
    }

    private var panel: some View {
        let draft = composerInput
        let sendPlan = makeSendPlan(draft, canvas: false, access: sendAccess)
        @Bindable var picker = attachments
        return VStack(spacing: 0) {
            header(sendPlan)
                .padding(.bottom,4)
            if focus != nil && !appleSelected {
                focusActions
                if localOCR && !textOnly { selectionReview }
            }
            transcript
                .safeAreaInset(edge: .bottom, spacing: 0) { composer(draft, plan: sendPlan) }
                .fileImporter(isPresented: $picker.picking, allowedContentTypes: [.pdf, .image, .plainText, .commaSeparatedText,
                    UTType(filenameExtension: "xlsx") ?? .data, UTType(filenameExtension: "docx") ?? .data,
                    UTType(filenameExtension: "pptx") ?? .data]) { [owner = attachments] result in
                    guard owner.consumeFile(attachments, in: activeScope),
                          activePDFQuestion == nil, pdfReview == nil else { return }
                    switch result {
                    case .success(let url): attach(url, to: owner)
                    case .failure(let error): errorText = error.localizedDescription
                    }
                }
                .sheet(item: $share) { item in TutorShareSheet(url: item.url) }
                .sheet(item: $source) { block in
                    if block.kind == .video {
                        DocumentReader(block: .constant(block), initialSeconds: mediaSeconds)
                    } else { DocumentView(block: block).padding().presentationDragIndicator(.visible) }
                }
                .sheet(isPresented: $modelSettings, onDismiss: refreshDestination) { TutorModelSettings(account: account) }
                .sheet(item: $conversations.ticket, onDismiss: conversations.clearExport) { ticket in
                    TutorHistory(conversations: conversations, ticket: ticket, activeScope: { historyScope }, choose: select)
                }
                .sheet(isPresented: $attachments.showingPages) {
                    TutorAttachmentReview(attachments: attachments)
                }
                .sheet(item: $pdfReview) { entry in
                    TutorPDFLeafReview(entry: entry, current: { pdfQuestionScope() },
                                       blocks: blocks) { preview in
                        let question = TutorPDFQuestion(scope: entry.scope, preview: preview)
                        guard pdfReview?.id == entry.id, activePDFQuestion == nil, conversations.ticket == nil, !showCapture,
                              let scope = activeScope, !attachments.picking, !attachments.showingPages,
                              attachments.photo == nil, attachments.pages.isEmpty, attachments.item == nil, focus == nil, !explicitWeb,
                              question.isCurrent(pdfQuestionScope(), blocks: blocks()) else {
                            errorText = String(localized: "选中的 PDF 或问答范围已改变，请重新选页。", table: "TutorSinglePDF")
                            return
                        }
                        // A dismissed file picker may still owe its callback. Retire its composer
                        // before this page is adopted, so the old result cannot enter a later draft.
                        attachments = TutorAttachments(scope: scope)
                        pdfQuestion = question
                    }
                }
                .onChange(of: picker.photo) { [owner = attachments] _, item in
                    guard let item, owner.isCurrent(attachments, in: activeScope) else { return }
                    guard activePDFQuestion == nil, pdfReview == nil else {
                        if owner.photo == item { owner.photo = nil }
                        return
                    }
                    attachPhoto(item, to: owner)
                }
        }
        .background(Color(uiColor:.systemBackground),in:RoundedRectangle(cornerRadius:28,style:.continuous))
        .overlay { RoundedRectangle(cornerRadius:28).stroke(.primary.opacity(0.08)).allowsHitTesting(false) }
        .tint(.primary)
        .task(id: copyReceipt) { [copyReceipt] in
            guard let receipt = copyReceipt else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard !Task.isCancelled, self.copyReceipt == receipt else { return }
            self.copyReceipt = nil
        }
        .onDisappear { copyReceipt = nil }
    }

    private var presentedPanel: some View {
        // A minimized panel keeps its session and requests, but no hidden
        // controls, keyboard or transcript need to remain in the view tree.
        ZStack {
            if !minimized {
                if let job = writingOffer {
                    TutorWritingConsent(job:job,prior:thread.writingProgress,
                        approve:{ all,resume,local in startWriting(job,all:all,resume:resume,local:local) },
                        chat:{ chatOnly(job) },cancel:{ writingOffer = nil })
                    .id(job.id)
                    .transition(.scale(scale:0.24,anchor:.trailing).combined(with:.opacity))
                } else { panel }
            }
        }
        .onChange(of: collapsedIdleScope, initial: true) { _, scope in reportIdle(scope) }
        .onChange(of:minimized) { _,hidden in
            if hidden { dictation.cancel(); writingOffer = nil }
            else { controller?.tutorWriting.pause() }
        }
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.didEnterBackgroundNotification)) { _ in
            copyReceipt = nil
            dictation.cancel()
            writingOffer = nil
            controller?.tutorWriting.pause()
            suspendScopedPDFQuestion()
        }
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            suspendScopedPDFQuestion()
        }
        .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.interruptionNotification)) { _ in dictation.cancel() }
        .onChange(of:focus?.id) { _,_ in
            clearPreview()
            pinScreenshot = false
            canvasCapture = nil
            if showCapture { refreshCapture() }
        }
        .onChange(of:progressCount) { _,_ in showPreview() }
        .sheet(isPresented:$styleSheet) {
            TutorStyle(key:boardID,selection:focus?.ink,style:course) { course = $0 }
        }
        .sheet(isPresented: $showCapture) {
            if activePDFQuestion == nil && pdfReview == nil { captureSheet }
        }
        .sheet(item: $practiceSheet) { page in
            TutorMistakeBook(page: page, library: library, account: account, locate: locateSearch, compose: { message = $0 })
        }
        .sheet(item: $handout) { draft in
            TutorStudio(answer: draft.turn.answer, output: draft.turn.output, diagram: draft.turn.diagram) { items in
                guard ready, !account.workspaceLocked, draft.generation == account.generation,
                      draft.board == boardID, draft.board == draftID, draft.workspace == library.workspace,
                      draft.book == library.current.id else { throw CloudFailure.identity }
                try insertHandout(items, draft.turn.anchor, nil)
                added.insert(draft.turn.id)
            }
        }
        .sheet(item: $studySession) { session in
            TutorStudyPlan(session: session, current: { studyCurrent(session) }, blocks: blocks,
                mayUseApple: { studyCurrent(session) && provider == .apple && OnDeviceTutor.status() == .ready },
                openSource: locate.map { jump -> (String) -> Void in { id in jump(id, 0, nil) } },
                place: { item in
                    guard studyCurrent(session) else { throw CloudFailure.identity }
                    try insertHandout([item], nil, session.surface.paper)
                })
        }
        .sheet(isPresented: $offline) {
            TutorOfflineDesk(initial: message) { item in insert(item, nil) }
        }
        .sheet(isPresented: Binding(get: { memoryKey != nil }, set: { if !$0 { memoryKey = nil } })) {
            if let memoryKey { TutorMemoryEditor(key: memoryKey, destination: destination, workspace: library.workspace) }
        }
    }

    var body: some View {
        presentedPanel
        .confirmationDialog("要将公式替换为固定值吗？", isPresented: $confirmFormula, presenting: formulaProposal) { id in
            Button("替换公式", role: .destructive) { accept(id, confirmed: true) }
            Button("取消", role: .cancel) { formulaProposal = nil }
        }
        .sheet(isPresented: Binding(get: { noteProvider != nil }, set: { if !$0 { noteProvider = nil } })) {
            if let provider = noteProvider {
                TutorNotesView(provider: provider, thread: thread, draft: noteDraft) { value in
                    guard hasActiveBoard,
                          value.id == thread.id, (try? TutorRoute(account: account).providerID) == provider else { return }
                    do { try conversations.updateNotes(value, boardID: boardID) }
                    catch { errorText = String(localized: "本机对话未能保存，请检查可用空间。", table: "Assistant") }
                }
            }
        }
        .task(id: boardID) { loadConversation() }
        .onChange(of: shelfVisible) { _, visible in
            // The shelf covers this mounted conversation. Collapsing it to keep writing does not leave the desk.
            if visible { speech.stop() }
        }
        .onReceive(NotificationCenter.default.publisher(for: TutorModelChoice.changed)) { change in
            guard (change.object as? String) == providerScope, (provider == .apple) != appleSelected else { return }
            studySession = nil
            endWriting()
            cancel()
            request.reset()
            refreshDestination()
        }
        .onReceive(NotificationCenter.default.publisher(for: TutorRelayWeb.changed)) { change in
            guard (change.object as? String) == providerScope else { return }
            cancel()
            refreshDestination()
        }
        .onReceive(NotificationCenter.default.publisher(for: TutorPermissions.revoked)) { change in
            guard (change.object as? String) == providerScope else { return }
            endWriting()
            retirePDFOrigin()
            explicitWeb = false
            if request.pending?.publicLookup != nil || (provider == .custom && request.isRunning) {
                cancel()
                errorText = String(localized: "已撤回外部 AI 授权。已停止新的发送。", table: "Assistant")
            }
            refreshDestination()
        }
        .onReceive(NotificationCenter.default.publisher(for: TutorRelayWeb.searchGrantChanged)) { change in
            guard (change.object as? String) == providerScope else { return }
            if let outgoing = request.pending, outgoing.publicLookup != nil,
               (try? outgoing.checkedLookup(lookupIntent)) == nil { cancel() }
            refreshDestination()
        }
        .onReceive(NotificationCenter.default.publisher(for: TutorRelayWeb.appleChanged)) { change in
            guard (change.object as? String) == providerScope else { return }
            if request.pending?.publicLookup != nil { cancel() }
            refreshDestination()
        }
        .onChange(of: library.canvasID) { _, _ in
            studySession = nil
            endWriting()
        }
        .onChange(of: library.workspace) { _, _ in
            studySession = nil
            endWriting()
        }
        .onChange(of: account.workspaceLocked) { _, locked in
            if locked {
                endWriting()
                observePDFDesk(false)
                studySession = nil
                conversations.dismiss()
            }
        }
        .onChange(of: account.generation) { _, _ in
            controller?.tutorUndo.clear()
            studySession = nil
            pdfReview = nil
            pdfQuestion = nil
            pdfVisit.observe(false)
            pdfVisit.observe(pdfDeskOwner()?.generation == account.generation && !minimized)
            cancel()
            explicitWeb = false
            contextRequested = false
            resetTools()
            noteDraft = ""
            focus = nil
            noteProvider = nil
            showCapture = false
            TutorDraftCache.clear()
            request.reset()
            speech.stop()
            refreshDestination()
            edit = nil
            message = ""
            modelSettings = false
        }
        .onChange(of: inspect) { _, enabled in
            if !enabled && request.pending != nil { cancel() }
        }
        .onChange(of: pdfDeskOwner(), initial: true) { old, owner in
            if old != owner { observePDFDesk(false) }
            observePDFDesk(owner?.generation == account.generation && !minimized)
        }
        .onDisappear {
            leaveConversation()
            pdfVisit.observe(false)
            pdfReview = nil
            pdfQuestion = nil
        }
    }

    private func loadConversation() {
        if let ticket = conversations.ticket, ticket.scope == activeScope { return }
        studySession = nil
        ready = false
        cancel()
        pdfReview = nil
        pdfQuestion = nil
        pdfVisit.observe(pdfDeskOwner()?.generation == account.generation && !minimized)
        resetTools()
        errorText = ""
        edit = nil
        source = nil
        message = ""
        request.reset()
        activeWorkspace = library.workspace
        activeBook = library.current.id
        course = TutorNotebookStyle.load(boardID)
        refreshDestination()
        do {
            try conversations.restore(boardID)
            draftID = boardID
            if focus == nil, let cached = TutorDraftCache.takeState(boardID) {
                if let draft = cached.draft {
                    message = draft.text
                    attachments.restore(draft)
                    contextRequested = draft.forbidsWebSearch
                }
                conversations.restoreFirstQuestion(cached.routedRetry) { sendIdentity(sendAccess.target, threadID: $0) }
                request.restoreRetry(cached.routedRetry)
            }
            // drawHierarchy(afterScreenUpdates: true) forces another
            // layout during history restoration. Capture only on demand.
            ready = true
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("--fixture-tutor-speech"),
               let fixture = OpeningUITestFixture.active, fixture.holdA, library.workspace.isEmpty,
               library.current.id == fixture.b, fixture.matches(library.current.store, book: fixture.b),
               !account.inAccountWorkspace, blocks().isEmpty, thread.turns.isEmpty, !summoned, focus == nil {
                let turn = TutorTurn(question: "Local exercise", answer: "Local explanation", sources: [], output: nil)
                speech.heldTurn = turn.id
                conversations.select(TutorThread(turns: [turn]))
            }
            if ProcessInfo.processInfo.arguments.contains("--fixture-formula"), !account.inAccountWorkspace,
               blocks().isEmpty, !summoned, focus == nil {
                var sheet = BoardBlock(kind: .sheet, rows: [["1", "2"]])
                sheet.numberCells = [0: 1, 1: 2]
                sheet.formulaCells = [1: "=A1*2"]
                apply(sheet)
                if let inserted = blocks().first(where: { $0.id == sheet.id }) {
                    edit = try Tutor.edit(inserted, change: ["action": "cells",
                        "cells": [["row": 1, "column": 2, "value": 9]]])
                }
            }
            #endif
            if focus != nil { conversations.select(TutorThread()) }
            if summoned && !didSummon {
                didSummon = true
                conversations.select(TutorThread())
                send(input: TutorInput(text: String(localized: "请帮我理解当前画布上的内容")), canvasRequest: true)
            }
        } catch { errorText = String(localized: "无法读取此画板的对话，原记录已保留。", table: "Assistant") }
    }

    private func leaveConversation() {
        endWriting()
        // A compact sheet may cover the panel. Its own dismissal ends sharing.
        conversations.dismissIfStale(in: activeScope)
        dictation.cancel()
        clearPreview()
        cancel()
        let wasFocused = focus != nil
        focus = nil
        speech.stop()
        if !wasFocused, ready, draftID == boardID, activeWorkspace == library.workspace,
           activeBook == library.current.id {
            let composer = TutorInput(text: message, name: attachments.name, pages: attachments.pages)
            let draft = contextRequested ? composer.withoutWebSearch() : composer
            let routedRetry: TutorInput? = request.retry?.keepsRetryMode == true ? request.retry : nil
            if let pdf = pdfQuestion {
                // Never restore a question intended for one PDF leaf as an ordinary draft.
                let isolated = TutorInput(text: message).forPDFQuestion(pdf)
                TutorDraftCache.put(nil, boardID: draftID, routedRetry: isolated.isEmpty ? routedRetry : isolated)
                return
            }
            let canSearch = draft.canStartWebLookup(privateContextRequested: contextRequested)
            let notYetSent: TutorLookupIntent? = canSearch && (explicitWeb || TutorWeb.command(draft.text) != nil) &&
                !draft.isEmpty ? lookupIntent(query: TutorWeb.command(draft.text) ?? draft.question, forced: true) : nil
            if let notYetSent {
                TutorDraftCache.put(nil, boardID: draftID, routedRetry: routedRetry ?? draft.forPublicLookup(notYetSent))
            } else if canSearch && explicitWeb && !draft.isEmpty {
                // Preserve the typed text, but never restore it as a normal canvas question.
                let blocked = TutorLookupIntent(query: draft.question, forced: true, destination: .unavailable,
                                                scope: providerScope, generation: account.generation,
                                                providerRevision: TutorModelChoice.revision(providerScope))
                TutorDraftCache.put(nil, boardID: draftID, routedRetry: routedRetry ?? draft.forPublicLookup(blocked))
            } else {
                let composer = draft.isEmpty && routedRetry == nil ? request.retry : draft
                TutorDraftCache.put(composer, boardID: draftID, routedRetry: routedRetry)
            }
        }
    }

    private func resetTools() {
        endWriting()
        copyReceipt = nil
        dictation.cancel()
        clearPreview()
        plannerEditID = nil
        course = TutorNotebookStyle()
        styleSheet = false
        canvasCapture = nil
        memoryKey = nil
        practiceSheet = nil
        handout = nil
        attachments = TutorAttachments(scope: boardScope)
        conversations.dismiss()
        showLearningTools = false
        textOnly = false
        explicitWeb = false
        contextRequested = false
        includeBoard = true
        includeHistory = true
        includeMemory = true
        includePractice = true
        pinScreenshot = false
        offline = false
        source = nil
        added = []
    }

    private func openCapture() {
        guard activePDFQuestion == nil, pdfReview == nil else { return }
        if !pinScreenshot || canvasCapture == nil { refreshCapture() }
        showCapture = true
    }

    private func refreshCapture() {
        guard activePDFQuestion == nil, pdfReview == nil else { return }
        guard provider != .apple else { canvasCapture = nil; return }
        canvasCapture = TutorCanvasCapture(focus: focus, blocks: blocks, viewport: viewport,
                                           snapshot: snapshot, inkContext: inkContext, board: { controller?.scene })
    }

    private var captureSheet: some View {
        NavigationStack {
            Form {
                if appleSelected {
                    Text(LocalizedStringKey(composerSendPlan.lookup != nil
                        ? "Apple 本机 · 可通过 miles.bar 查询公开资料，仅发送这次输入的文字。"
                        : "Apple 本机 · 只处理文字，不外发"))
                    if focus != nil { Button("移除圈选") { focus = nil } }
                } else {
                    if !textOnly, let preview = canvasCapture?.image {
                        Image(uiImage: preview).resizable().scaledToFit().frame(maxHeight: 230)
                            .frame(maxWidth: .infinity)
                            .accessibilityLabel("本次画面").accessibilityIdentifier("chat-review-image")
                    }
                    Section {
                        if focus == nil {
                            if relayEnabled {
                                Toggle("这次使用私人资料（不做网页搜索）", isOn: Binding(get: { contextRequested }, set: {
                                    contextRequested = $0
                                    if $0 { explicitWeb = false }
                                }))
                            }
                            Toggle("仅文字", isOn: $textOnly).disabled(!attachments.pages.isEmpty)
                            if !textOnly {
                                Toggle("固定当前截图", isOn: $pinScreenshot)
                                Button("刷新当前画面") { refreshCapture() }
                                Toggle("按需查看本画板资料", isOn: $includeBoard)
                                Toggle("检索工作区资料", isOn: $inspect).disabled(!includeBoard)
                            }
                        } else {
                            Button("切换到整个画面") { focus = nil }
                        }
                        Toggle("附带对话历史", isOn: $includeHistory)
                        Toggle("附带个人记忆和笔记", isOn: $includeMemory)
                        if QuestionIntake.enabled(library.workspace) {
                            Toggle("收录到题目本", isOn: $includePractice)
                            if includePractice { Text("题目、解答和相关图片仅保存在本机题目本。", tableName: "Assistant").font(.footnote).foregroundStyle(.secondary) }
                        }
                    } footer: {
                        Text("允许查阅画板资料时，助教可收到目录及所需片段。原文件与音频留在本机。", tableName: "Assistant")
                        if case .relay(_, let endpoint) = sendAccess.target {
                            Text("发送给：\(endpoint.absoluteString)")
                        } else if !destination.isEmpty { Text("发送给：\(destination)") }
                        Text("外发前会核对接收方和资料范围，未获授权不会发送。", tableName: "Assistant")
                    }
                    if includeBoard && !textOnly && focus == nil {
                        Section("本画板资料") {
                            let directory = TutorCatalog(TutorSources.catalog(blocks(), question: message, selected: selectedID,
                                                                              video: nil, visible: viewport()), adaptive: true)
                            ForEach(Array(directory.items.enumerated()), id: \.element.id) { index, item in
                                HStack {
                                    Text(verbatim: directory.name(at: index)).lineLimit(2)
                                    Spacer()
                                    if item.supportsMarkup {
                                        Text("\(Documents.pageCount(item)) 页").foregroundStyle(.secondary)
                                    } else if item.kind == .recording { Image(systemName: "waveform") }
                                }
                            }
                        }
                    }
                }
                Section {
                    Button("联网查公开资料（仅发送查询）", systemImage: "globe") {
                        guard activePDFQuestion == nil, pdfReview == nil else { return }
                        contextRequested = false
                        explicitWeb = true
                        showCapture = false
                    }.disabled(!attachments.pages.isEmpty || request.isRunning || !ready)
                }
            }.navigationTitle("本次提问").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { showCapture = false }.accessibilityIdentifier("chat-review-done") }
        }
    }

    private var selectionReview: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if readingSelection { ProgressView().controlSize(.small) }
                Toggle("附上校对后的文字", isOn: $includeReading).font(.subheadline)
                    .disabled(readingSelection)
            }
            if includeReading {
                TextField("核对圈选文字", text: $selectionText, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(1...4).autocorrectionDisabled()
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .disabled(request.isRunning)
        .task(id: focus?.id) {
            guard let selection = focus, selection.id != reviewedSelection else { return }
            reviewedSelection = selection.id
            selectionText = ""
            includeReading = false
            readingSelection = false
            guard !lowPower, !selection.ink.strokes.isEmpty else { return }
            readingSelection = true
            let workspace = library.workspace, book = library.current.id, generation = account.generation
            defer { if reviewedSelection == selection.id { readingSelection = false } }
            let worker = BoardSearchIndex.shared
            if let text = try? await worker.transcribe(selection.ink, rect: selection.ink.bounds, book: library.current),
               !account.workspaceLocked, generation == account.generation, workspace == library.workspace,
               book == library.current.id, draftID == boardID,
               !Task.isCancelled, focus?.id == selection.id, !text.isEmpty, TutorWorkspace.safe(text) {
                selectionText = text.tutorLimit(1600)
                includeReading = true
            }
        }
    }

    private var focusActions: some View {
        TutorPracticeBar(focus: $focus, snapshot: {
            TutorSources.permitsCanvasCapture(blocks(), in: viewport()) ? snapshot() : nil
        }, drawing: drawing, viewport: viewport,
                         changed: { refreshCapture() }, ask: { send(input: TutorInput(text: $0)) })
            .disabled(!ready || request.isRunning)
    }

    private func openNotes(_ value: String) {
        do {
            let route = try TutorRoute(account: account)
            noteDraft = value.tutorLimit(360)
            noteProvider = route.providerID
        } catch { errorText = error.localizedDescription }
    }

    private func readSendAccess() -> TutorSendPlan.Access {
        guard !account.workspaceLocked else { return .init() }
        let scope = providerScope
        let permissions = TutorPermissions.shared
        if provider == .apple {
            guard TutorRelayWeb.appleEnabled(scope) else { return .init(target: .apple) }
            return .init(target: .apple, lookup: .apple(consent: TutorRelayWeb.appleRevision(scope)),
                         permit: permissions.confirmedWeb(scope: scope, receiver: TutorPermissions.appleWebReceiver))
        }
        if account.inAccountWorkspace && account.isAdmin {
            return .init(target: .managed, lookup: .managed,
                         permit: permissions.confirmedWeb(scope: scope, receiver: TutorPermissions.managedWebReceiver))
        }
        guard let profile = try? TutorVault.read(scope) else { return .init() }
        let target = TutorSendPlan.Target.relay(profile.id, profile.base)
        guard TutorRelayWeb.ready(profile), (try? TutorRelayWeb.endpoint(profile.base)) != nil else {
            return .init(target: target)
        }
        return .init(target: target,
                     lookup: .relay(profile: profile.id, protocolVersion: profile.searchAccess?.verification.method,
                                    consent: profile.searchAccess?.revision),
                     permit: permissions.confirmedWeb(scope: scope, receiver: TutorPermissions.relayWebReceiver(profile.base)))
    }

    private func refreshDestination() {
        let access = readSendAccess()
        sendAccess = access
        appleSelected = access.target == .apple
        relayEnabled = false
        switch access.target {
        case .apple:
            canvasCapture = nil
            destination = ""
        case .managed:
            destination = String(localized: "App 的助教服务", table: "Assistant")
        case .relay(_, let endpoint):
            if let host = endpoint.host {
                destination = host + (endpoint.port.map { ":\($0)" } ?? "")
            } else { destination = "" }
            relayEnabled = access.permit != nil
        case .unconfigured: destination = ""
        }
    }

    private func studyCurrent(_ session: TutorStudySession) -> Bool {
        studySession?.id == session.id && ready && !request.isRunning && !account.workspaceLocked && account.generation == session.generation &&
        library.workspace == session.workspace && activeWorkspace == session.workspace &&
        activeBook == session.book && library.current.id == session.book && !library.current.archived &&
        draftID == boardID && studySurface() == session.surface
    }

    private func openStudyPlan() {
        guard hasActiveBoard, !request.isRunning, !library.current.archived,
              let surface = studySurface(), let area = viewport() else { return }
        let options = TutorStudySource.choices(in: blocks(), visible: area, paper: surface.paper)
        studySession = TutorStudySession(generation: account.generation, workspace: library.workspace,
                                        book: library.current.id, surface: surface, sources: options)
    }

    private func header(_ plan: TutorSendPlan) -> some View {
        let displaysPicture = plan.fields.contains(.picture)
        let isTextScope = !displaysPicture && plan.fields.intersection([.history, .memory, .attachments]).isEmpty
        return HStack(spacing:2) {
            if activePDFQuestion != nil {
                Text("只问一页 PDF", tableName: "TutorSinglePDF").font(.subheadline.weight(.medium))
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("chat-pdf-scope-summary")
            } else {
                Button(action: openCapture) {
                    HStack(spacing:6) {
                        if displaysPicture {
                            if let preview = canvasCapture?.image ?? focus?.selectionImage {
                                Image(uiImage:preview).resizable().scaledToFill().frame(width:36,height:28)
                                    .clipShape(RoundedRectangle(cornerRadius:6)).accessibilityHidden(true)
                            } else {
                                Image(systemName: "viewfinder").frame(width: 28, height: 28).accessibilityHidden(true)
                            }
                        }
                        Text(LocalizedStringKey(isTextScope && !plan.isBlocked ? "仅文字" : !displaysPicture ? "本次提问" : focus == nil ? "本次画面" : "圈选笔迹"))
                            .font(.subheadline.weight(.medium)).lineLimit(1)
                    }
                    .frame(minHeight:44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(request.isRunning || !ready)
                .accessibilityHint(Text("查看或调整本次提问的资料范围", tableName: "Assistant"))
                .accessibilityIdentifier("chat-scope-summary")
            }
            Spacer(minLength:0)
            historyMenu.disabled(!canChangeConversation || request.isRunning || !ready)
            if let expand {
                Button(action:expand) {
                    Image(systemName:expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .frame(width:44,height:44)
                }.accessibilityLabel(LocalizedStringKey(expanded ? "恢复宽度" : "加宽助教"))
            }
            if let collapse {
                Button(action: collapse) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            Image(systemName: "minus").accessibilityHidden(true)
                            Text("收起助教").font(.subheadline.weight(.medium))
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 8)
                        Image(systemName: "minus")
                            .frame(width: 44, height: 44)
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("收起助教").accessibilityIdentifier("chat-minimize")
            }
            Button {
                if let close { close() } else { dismiss() }
            } label: { DeskIcon("close",size:17).frame(width:44,height:44).contentShape(Rectangle()) }
                .accessibilityLabel(Text("关闭画布助教", tableName: "Assistant")).accessibilityIdentifier("chat-close")
        }.padding(.horizontal,12).padding(.top,6).foregroundStyle(.primary)
            .buttonStyle(LivePressStyle())
    }

    private func clearPreview() {
        controller?.tutorGhost.clear()
        plan = nil
    }

    private func showPreview() {
        guard let controller, let plan else { return }
        controller.tutorGhost.show(Array(plan.parts.prefix(progressCount)),in:controller)
    }

    private func locateStep() {
        guard let controller, let box = plan?.parts.prefix(progressCount).last?.bounds else { return }
        controller.go(to:CGPoint(x:box.midX,y:box.midY))
        collapse?()
    }

    private var editOwner: TutorUndo.Owner {
        .init(scope: boardScope, canvas: library.canvasID, thread: thread.id)
    }

    private var lastTutorEdit: TutorUndo.Edit? {
        guard hasActiveBoard else { return nil }
        return controller?.tutorUndo.edit(for: editOwner, in: thread)
    }

    private var receipt: TutorReceipt? {
        guard let current = lastTutorEdit, current.id == plannerEditID else { return nil }
        return current.receipt
    }

    private func commit() {
        guard let plan, let controller, hasActiveBoard, thread.turns.last?.id == plan.id else { return }
        do {
            let applied = try controller.applyTutor(plan, count: progressCount, owner: editOwner)
            plannerEditID = applied.id
            added.insert(plan.id)
            clearPreview()
            if applied.receipt.parts.contains(where: \.changesOriginal) { focus = nil }
            if !pinScreenshot { refreshCapture() }
        } catch { errorText = error.localizedDescription }
    }

    private func undoPlan(_ id: UUID) {
        guard let controller, hasActiveBoard, !request.isRunning else { return }
        do {
            try controller.undoTutor(id, owner: editOwner, thread: thread)
            plannerEditID = nil
            clearPreview()
            if !pinScreenshot { refreshCapture() }
        } catch { errorText = error.localizedDescription }
    }

    private var historyMenu: some View {
        Menu {
            Button("新对话", systemImage: "square.and.pencil") { select(TutorThread()) }
            Button("历史对话", systemImage: "clock.arrow.circlepath") {
                guard let scope = historyScope else { return }
                conversations.present(in: scope)
            }
        } label: { Image(systemName:"ellipsis").font(.headline).frame(width:44,height:44) }
            .accessibilityLabel(Text("更多助教操作", tableName: "Assistant")).accessibilityIdentifier("chat-more")
    }

    /// Keep low-frequency notebook work out of the conversation menu and the input row.
    /// Construct the secondary controls only while their labelled disclosure is open.
    private var learningTools: some View {
        DisclosureGroup(isExpanded: $showLearningTools) {
            if showLearningTools {
                VStack(alignment: .leading, spacing: 4) {
                    Text("学习资料", tableName: "Assistant").font(.caption).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
                    if let search { Button("搜索画板", systemImage: "magnifyingglass", action: search) }
                    Button("学习笔记", systemImage: "bookmark") { openNotes("") }
                    Button("本机学习", systemImage: "iphone") { offline = true }
                    Text("练习与复习", tableName: "Assistant").font(.caption).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
                    Button("用笔记做自测", systemImage: "list.clipboard", action: openStudyPlan)
                        .disabled(studySurface() == nil || account.workspaceLocked)
                    if let openQuestions { Button("打开题目本", systemImage: "rectangle.and.pencil.and.ellipsis", action: openQuestions) }
                    Button("按复习顺序练错题", systemImage: "book.closed") { practiceSheet = .library }
                    Text("本笔记的助教设置", tableName: "Assistant").font(.caption).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
                    Button("助教偏好", systemImage: "slider.horizontal.3") { styleSheet = true }
                        .accessibilityIdentifier("chat-preferences")
                    Button("个人记忆", systemImage: "person.crop.circle") {
                        do { memoryKey = try TutorRoute(account: account).memoryKey }
                        catch { errorText = error.localizedDescription; retirePDFOrigin(); modelSettings = true }
                    }
                }
                .labelStyle(.titleAndIcon)
                .buttonStyle(TutorShelfRowStyle())
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } label: {
            Label("学习工具与偏好", systemImage: "books.vertical").frame(minHeight: 44)
        }
        .disabled(request.isRunning || !ready)
    }

    private struct TutorShelfRowStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle()).foregroundStyle(.tint)
                .opacity(configuration.isPressed ? 0.65 : 1)
        }
    }

    private var hasActiveBoard: Bool {
        ready && !account.workspaceLocked && draftID == boardID &&
            controller?.editorOwnerGeneration == account.generation &&
            activeWorkspace == library.workspace && activeBook == library.current.id
    }

    private var historyScope: TutorHistoryTicket.Scope? {
        canChangeConversation && !request.isRunning ? activeScope : nil
    }

    private var activeScope: TutorHistoryTicket.Scope? {
        hasActiveBoard ? boardScope : nil
    }

    private var boardScope: TutorHistoryTicket.Scope {
        .init(generation: account.generation, workspace: library.workspace, book: library.current.id, board: boardID)
    }

    private func select(_ item: TutorThread) {
        guard canChangeConversation else { return }
        endWriting()
        retirePDFOrigin()
        copyReceipt = nil
        clearPreview()
        plannerEditID = nil
        speech.stop()
        dictation.cancel()
        conversations.select(item)
        following = true
        request.reset()
        errorText = ""
        edit = nil
    }

    private func finish(_ turn: TutorTurn) {
        request.complete(turn.id)
        do { try conversations.append(turn, boardID: boardID) }
        catch { errorText = String(localized: "本机对话未能保存，请检查可用空间。", table: "Assistant") }
    }

    private var transcript: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    if activePDFQuestion == nil && thread.turns.isEmpty && !request.isRunning && request.retry == nil {
                        VStack(spacing:14) {
                            Text("想从哪里开始？",tableName:"Assistant")
                                .font(.title2.weight(.semibold)).tracking(-0.6)
                            if !appleSelected {
                                Button {
                                    send(input:TutorInput(text:String(localized:"请帮我理解当前画布上的内容")),canvasRequest:true)
                                } label: {
                                    Label("讲解当前画面",systemImage:"arrow.up.right")
                                        .frame(minHeight:44).padding(.horizontal,18)
                                        .background(.quaternary,in:Capsule())
                                }.buttonStyle(.plain).disabled(!ready)
                                if destination.isEmpty { Button("设置 AI 接口和模型") { retirePDFOrigin(); modelSettings = true } }
                            }
                        }.frame(maxWidth:.infinity).padding(.vertical,24)
                    }
                    ForEach(thread.turns) { turn in
                        Text(verbatim:turn.question).liveQuestion()
                            .frame(maxWidth: .infinity, alignment: .trailing)
                        citations(turn)
                        if turn.isEdit == true {
                            GroupBox("预览修改") { Text(turn.answer).textSelection(.enabled) }
                        } else if turn.publicEvidence != nil || turn.providerID == "relay-web-v1" {
                            Text(verbatim: turn.answer).textSelection(.enabled)
                        } else if let literal = offeredPDFPlacementAnswer(turn) {
                            Text(verbatim: literal).textSelection(.enabled)
                            Button {
                                previewPDFPlacement(turn, literal: literal)
                            } label: {
                                Label(String(localized: "预览写入这一页", table: "TutorSinglePDF"),
                                      systemImage: "pencil.and.outline").frame(minHeight: 44)
                            }
                            .disabled(pdfPlacementOpenAttempt != nil)
                            .accessibilityIdentifier("chat-pdf-preview-placement")
                        } else { TutorAnswer(text: turn.answer) }
                        if let block = turn.output {
                            if block.kind == .sheet {
                                BlockContent(block: block).frame(height: CGFloat(min(280, block.rows.count * 32)))
                            } else if let bytes = block.data, let image = UIImage(data: bytes) {
                                Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 270)
                            }
                        }
                        if let math = turn.output?.mathGraph, let openGraph {
                            Button("打开图形编辑器",systemImage:"chart.xyaxis.line") {
                                openGraph(GraphLaunch(initial:math))
                            }.disabled(request.isRunning)
                        }
                        if let report = turn.localizedReport {
                            Label(report,systemImage:"hammer").font(.caption).foregroundStyle(.secondary)
                        }
                        if let plan, plan.id == turn.id {
                            TutorPreview(draft:plan,count:$progressCount,apply:commit,dismiss:clearPreview,locate:locateStep,
                                read:{ speech.read($0,id:turn.id) })
                        }
                        actions(turn)
                    }
                    if let id = lastTutorEdit?.id {
                        Button("撤销助教操作", systemImage: "arrow.uturn.backward") { undoPlan(id) }
                            .disabled(request.isRunning)
                    }
                    TutorReplyFeedback(request: request, copiedTurn: copyReceipt?.turnID, canCopy: canCopyRetryQuestion,
                        canRetry: { input in input.pdfQuestion.map { $0.isCurrent(pdfQuestionScope(), blocks: blocks()) } ?? true },
                        copied: { copyReceipt = CopyReceipt(turnID: $0) },
                        resend: { send(input: $0) }, discarded: { errorText = "" })
                    if let edit {
                        GroupBox("待确认的修改") {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(edit.summary)
                                HStack {
                                    Button("放弃") { self.edit = nil }
                                    Button("应用修改") {
                                        if edit.overwritesFormula {
                                            formulaProposal = edit.id
                                            confirmFormula = true
                                        } else { accept(edit.id, confirmed: false) }
                                    }.buttonStyle(.borderedProminent)
                                }
                            }
                        }
                    }
                    if !errorText.isEmpty {
                        Text(errorText).foregroundStyle(.red).font(.callout)
                            .accessibilityIdentifier("chat-send-feedback")
                    }
                    learningTools
                    Color.clear.frame(height: 1).id("latest")
                }.padding()
            }
            .modifier(TutorTranscriptTracking(reader: reader, request: request, errorText: errorText,
                turnCount: thread.turns.count, threadID: thread.id, following: $following))
        }
    }

    @ViewBuilder
    private func citations(_ turn: TutorTurn) -> some View {
        if let web = turn.publicEvidence, !web.sources.isEmpty {
            Text(LocalizedStringKey(web.scope == .wikipedia ? "公开来源：维基百科" : "公开来源：网页搜索")).font(.caption)
            ForEach(Array(web.sources.enumerated()), id: \.offset) { i, row in
                if row.verifiedLink {
                    VStack(alignment: .leading, spacing: 2) {
                        Link(destination: row.url) {
                            Text(verbatim: "[\(i+1)] " + row.title + " · " + (row.url.host ?? ""))
                        }
                        if !row.excerpt.isEmpty { Text(verbatim: row.excerpt).lineLimit(4).textSelection(.enabled) }
                    }.font(.caption)
                }
            }
        }
        let refs = turn.references ?? []
        let files = turn.sources.filter { label in !refs.contains { $0.label == label } }
        if !files.isEmpty {
            Label(files.joined(separator: "、"), systemImage: "doc.text").font(.caption).foregroundStyle(.secondary)
        }
        ForEach(turn.snippets ?? []) { excerpt in
            Button {
                guard hasActiveBoard, let hit = excerpt.hit(in: library.books) else {
                    errorText = String(localized: "资料已改变，请重新提问")
                    return
                }
                locateSearch?(hit)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Label(excerpt.label, systemImage: "arrow.up.right.square").lineLimit(1)
                    Text(verbatim: excerpt.text).lineLimit(2).foregroundStyle(.secondary)
                }
            }.font(.caption).disabled(request.isRunning || locateSearch == nil)
        }
        ForEach(Array(refs.enumerated()), id: \.element.id) { index, ref in
            Button {
                guard var item = blocks().first(where: { $0.id == ref.blockID }),
                      ref.page >= 0, ref.page < Documents.pageCount(item) else {
                    errorText = String(localized: "资料已改变，请重新提问")
                    return
                }
                if item.kind == .video { mediaSeconds = ref.seconds; source = item }
                else if let locate { locate(ref.blockID, ref.page, ref.seconds) }
                else { item.page = ref.page; item.mode = "single"; source = item }
            } label: { Label("〔\(index + 1)〕" + ref.label, systemImage: "arrow.up.right.square").lineLimit(1) }
            .font(.caption).disabled(request.isRunning)
        }
    }

    private func actions(_ turn: TutorTurn) -> some View {
        let body = TutorAnswer.split(turn.answer).body
        let speaking = speech.current == turn.id
        return HStack(spacing: 8) {
            if turn.isEdit != true && plan?.id != turn.id && (turn.nativeSteps == nil || turn.output != nil) {
                Button(LocalizedStringKey(added.contains(turn.id) ? "已加入" : "加入画板"), systemImage: "plus.square.on.square") {
                    do {
                        let item = try turn.boardItem()
                        insert(item, turn.anchor)
                        added.insert(turn.id)
                    } catch { errorText = error.localizedDescription }
                }.disabled(added.contains(turn.id) || request.isRunning)
            }
            if turn.toolName == "live_writing", thread.writingProgress?.reportID == turn.id,
               thread.writingProgress?.written.isEmpty == false {
                Menu {
                    Menu {
                        ForEach(thread.writingProgress?.written ?? []) { record in
                            Button { revealWriting(record,report:turn.id) } label: { Text(verbatim:record.label) }
                        }
                    } label: { Text("已写入的题目",tableName:"Assistant") }
                    Button { retractWriting(turn.id,all:false) } label: { Text("撤回上题",tableName:"Assistant") }
                    Button(role:.destructive) { retractWriting(turn.id,all:true) } label: {
                        Text("撤回本次书写",tableName:"Assistant")
                    }
                } label: { Image(systemName:"arrow.uturn.backward.circle").frame(width:44,height:44) }
                    .accessibilityLabel(Text("查看或撤回批注",tableName:"Assistant"))
                    .disabled(request.isRunning)
            }
            if turn.id == thread.turns.last?.id, turn.toolName != "live_writing",
               turn.isEdit != true, !appleSelected, !textOnly, includeHistory, focus == nil,
               turn.providerID?.hasPrefix("pdf-leaf:") == false, controller?.tutorWriting.presented == false,
               !turn.answer.isEmpty, turn.publicEvidence == nil, message.isEmpty, !explicitWeb,
               activePDFQuestion == nil, plan == nil, attachments.pages.isEmpty {
                Button {
                    let input = TutorInput(text:String(localized:"写到原题旁",table:"Assistant"))
                    let policy = makeSendPlan(input,canvas:false,access:readSendAccess())
                    if case .ordinary = policy.mode { _ = offerWriting(input,policy:policy) }
                } label: {
                    ViewThatFits {
                        Text("写到原题旁",tableName:"Assistant").fixedSize()
                        Image(systemName:"pencil.and.outline")
                    }
                }.disabled(request.isRunning).accessibilityLabel(Text("写到原题旁",tableName:"Assistant"))
            }
            Spacer(minLength: 0)
            Button {
                if speaking { speech.stop() }
                else { speech.read(body, id: turn.id) }
            } label: {
                Label(speaking ? String(localized: "停止朗读", table: "Assistant") : String(localized: "朗读回答", table: "Assistant"),
                      systemImage: speaking ? "stop.fill" : "speaker.wave.2").labelStyle(.iconOnly)
            }.disabled(body.isEmpty)
            #if DEBUG && targetEnvironment(simulator)
            .accessibilityValue(Text(verbatim: speech.heldTurn == turn.id ? "\(turn.id.uuidString):\(speech.stopCount)" : ""))
            #endif
            Menu {
                Button("复制", systemImage: "doc.on.doc") { copyAnswer(turn.id) }
                    .disabled(body.isEmpty)
                Button("再次提问", systemImage: "arrow.uturn.backward") { message = turn.question }.disabled(request.isRunning)
                ShareLink(item: body) { Label("分享回答", systemImage: "square.and.arrow.up") }
                Divider()
                if turn.isEdit != true {
                    Button("加入错题本", systemImage: "book.closed") {
                        practiceSheet = .save(turn, turn.sourceFocusID == focus?.id ? focus : nil)
                    }.disabled(request.isRunning)
                    if let openGraph {
                        Button("转为可编辑图形",systemImage:"chart.xyaxis.line") {
                            if let graph = turn.output?.mathGraph {
                                openGraph(GraphLaunch(initial:graph))
                            } else if let plot = TutorPlot.detect(in:turn.answer) {
                                var graph = MathGraph()
                                for text in [plot.first,plot.second] where !text.isEmpty && (try? GraphRule(text)) != nil {
                                    graph.layers.append(GraphLayer(kind: .formula, text: text))
                                }
                                graph.reconcile()
                                if !graph.layers.isEmpty { openGraph(GraphLaunch(initial:graph)) }
                                else { openGraph(GraphLaunch(prompt:turn.answer.tutorLimit(600),assistant:true)) }
                            } else { openGraph(GraphLaunch(prompt:turn.answer.tutorLimit(600),assistant:true)) }
                        }
                    }
                    Button("讲义与函数图", systemImage: "doc.richtext") {
                        guard hasActiveBoard else { return }
                        handout = HandoutDraft(turn: turn, board: boardID, book: library.current.id,
                                               workspace: library.workspace, generation: account.generation)
                    }.disabled(request.isRunning)
                }
                Button("记入学习笔记", systemImage: "bookmark") { openNotes(body) }.disabled(request.isRunning)
                if let anchor = turn.anchor, turn.isEdit != true, turn.diagram == nil, turn.output?.kind != .sheet {
                    Button("圈注并加入讲解", systemImage: "pencil.and.outline") {
                        do {
                            guard hasActiveBoard else { throw CloudFailure.identity }
                            var block = try turn.output ?? Tutor.lessonBlock(turn.answer)
                            block.id = UUID().uuidString
                            if turn.sourceFocusID != nil {
                                guard let focus, focus.id == turn.sourceFocusID, focus.matches(drawing(), row: anchor) else {
                                    throw TutorError("圈选内容已移走，请重新圈选", table: "Assistant")
                                }
                            }
                            try annotate(block, anchor)
                            added.insert(turn.id)
                        } catch { errorText = error.localizedDescription }
                    }.disabled(added.contains(turn.id) || request.isRunning)
                }
                if turn.diagram != nil, let block = turn.output {
                    Button("作为图片加入", systemImage: "photo") {
                        var image = block
                        image.id = UUID().uuidString
                        insert(image, turn.anchor)
                    }.disabled(request.isRunning)
                }
                if let block = turn.output, block.kind == .sheet {
                    Button("Excel", systemImage: "tablecells") { shareWorkbook(block, excel: true) }
                    Button("CSV", systemImage: "doc.plaintext") { shareWorkbook(block, excel: false) }
                }
                if let data = turn.output?.data, turn.output?.kind == .image {
                    Button("导出图片", systemImage: "photo") {
                        do {
                            let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".png")
                            try data.write(to: file, options: [.atomic, .completeFileProtection])
                            share = TutorShare(url: file)
                        } catch { errorText = error.localizedDescription }
                    }
                }
                if let ms = turn.elapsedMS, let count = turn.requests {
                    Menu(settingText("答复详情")) {
                        Text("耗时 \(ms) ms · \(count) 次请求")
                        if let first = turn.firstTextMS { Text("首字 \(first) ms") }
                        if let bytes = turn.inputBytes {
                            Text("累计发送 \(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))")
                        }
                    }
                }
            } label: { AnswerMenuLabel(copied: copyReceipt?.turnID == turn.id) }
        }.font(.subheadline).foregroundStyle(.secondary).buttonStyle(LivePressStyle())
            .frame(minHeight:44)
    }

    private func copyAnswer(_ turnID: UUID) {
        guard hasActiveBoard,
              let current = thread.turns.first(where: { $0.id == turnID }) else { return }
        let answer = TutorAnswer.split(current.answer).body
        guard !answer.isEmpty else { return }
        UIPasteboard.general.string = answer
        copyReceipt = CopyReceipt(turnID: turnID)
        if UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .announcement, argument: String(localized: "已复制回答", table: "Assistant"))
        }
    }

    private struct AnswerMenuLabel: View {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        let copied: Bool

        var body: some View {
            Label("更多", systemImage: "ellipsis").labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                .overlay(alignment: .topTrailing) {
                    Image(systemName: "checkmark.circle.fill").font(.caption)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .foregroundStyle(Color.accentColor).padding(3)
                        .opacity(copied ? 1 : 0)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: copied)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                .accessibilityValue(copied ? Text("已复制回答", tableName: "Assistant") : Text(""))
        }
    }

    private func shareWorkbook(_ block: BoardBlock, excel: Bool) {
        do { share = TutorShare(url: try TutorWorkbook.write(block, excel: excel)) }
        catch { errorText = error.localizedDescription }
    }

    private func canCopyRetryQuestion(_ input: TutorInput) -> Bool {
        guard ready, !account.workspaceLocked, !input.text.tutorTrim.isEmpty,
              let owner = input.pdfQuestion?.scope.identity ?? input.frozenPlan?.identity else { return false }
        return owner.permitsLocalQuestionRecovery(in: sendIdentity(sendAccess.target))
    }

    private func sendIdentity(_ target: TutorSendPlan.Target, threadID: UUID? = nil) -> TutorSendPlan.Identity {
        let scope = providerScope
        return .init(workspace: library.workspace, book: library.current.id, thread: threadID ?? thread.id, board: boardID,
                     scope: scope, generation: account.generation, revision: TutorModelChoice.revision(scope),
                     permissionEpoch: TutorPermissions.shared.epoch(scope), target: target)
    }

    private func questionSource(_ plan: TutorSendPlan) -> TutorInput.FirstQuestionSource? {
        guard let controller, controller.ready else { return nil }
        return .init(canvas: library.canvasID, revision: controller.contentRevision,
                     viewport: plan.fields.contains(.picture) ? viewport() : nil)
    }

    private var composerInput: TutorInput {
        attachments.compose(message)
    }

    private var composerSendPlan: TutorSendPlan {
        makeSendPlan(composerInput, canvas: false, access: sendAccess)
    }

    private func makeSendPlan(_ input: TutorInput, canvas: Bool, access: TutorSendPlan.Access) -> TutorSendPlan {
        let canConsiderPublic =
            !canvas && !input.forbidsWebSearch && !contextRequested && access.permit != nil &&
            (TutorPublicTopic.asksForSources(input.text) || TutorPublicTopic.canonical(input.text) != nil)
        let permitsPublic = canConsiderPublic && TutorIntent(input.text,
            continuing: includeHistory && thread.turns.last?.output?.mathGraph != nil).permitsPublicOnlyRoute
        return TutorSendPlan(identity: sendIdentity(access.target), access: access, input: input, forced: explicitWeb,
                            canvas: canvas, privateContext: contextRequested, pendingEdit: edit != nil,
                            selection: focus?.id, selectedObject: selectedID, hasAttachment: attachments.item != nil,
                            pinned: pinScreenshot, textOnly: textOnly, includeBoard: includeBoard, inspect: inspect,
                            includeHistory: includeHistory, includeMemory: includeMemory, permitsPublicRoute: permitsPublic)
    }

    private func sharingSummary(_ plan: TutorSendPlan) -> [String] {
        if plan.lookup != nil { return [String(localized: "仅文字")] }
        let fields = plan.fields
        var items = [String(localized: "提问文字", table: "Assistant")]
        if fields.contains(.picture) {
            items.append(plan.selection != nil ? String(localized: "圈选笔迹") : String(localized: "画面"))
        }
        if fields.contains(.board) { items.append(String(localized: "允许查阅画板资料", table: "Assistant")) }
        if fields.contains(.workspace) { items.append(String(localized: "检索工作区资料")) }
        if fields.contains(.attachments) { items.append(String(localized: "所选附件", table: "Assistant")) }
        if fields.contains(.history), !thread.turns.isEmpty { items.append(String(localized: "对话历史", table: "Assistant")) }
        if fields.contains(.memory) { items.append(String(localized: "可用记忆与笔记", table: "Assistant")) }
        return items
    }

    private func paperActions(_ draft: TutorInput, plan: TutorSendPlan) -> some View {
        let input = TutorWritingIntent.manualInput(draft: draft, retry: request.retry, policy: plan)
        return TutorPaperActions(
            canRead: request.retry == nil && !textOnly,
            canWrite: input != nil && collapse != nil && ready && pdfReview == nil && edit == nil,
            read: openPDFQuestion,
            write: {
                guard let input else { return }
                send(input: input, displayed: input.frozenPlan == nil ? plan : nil, manualWriting: true)
            }
        ).disabled(request.isRunning || dictation.active)
    }

    private func composer(_ draft: TutorInput, plan: TutorSendPlan) -> some View {
        @Bindable var picker = attachments
        return VStack(alignment: .leading, spacing: 8) {
            if activePDFQuestion != nil {
                // The separate leaf receipt below is the only send scope in this mode.
                EmptyView()
            } else if appleSelected {
                Button(action: openCapture) {
                    Label(LocalizedStringKey(plan.lookup != nil ? "Apple 本机 · 可通过 miles.bar 查询公开资料，仅发送这次输入的文字。" : "Apple 本机 · 只处理文字，不外发"), systemImage: "iphone")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(request.isRunning)
            } else if !destination.isEmpty, !plan.isBlocked {
                Button(action: openCapture) {
                    HStack(spacing:6) {
                        Image(systemName:"globe")
                        Text(verbatim:destination).fontWeight(.medium)
                        Text(verbatim:sharingSummary(plan).joined(separator:" · ")).lineLimit(1)
                        Image(systemName:"chevron.down").font(.caption2)
                    }.font(.caption).foregroundStyle(.secondary)
                        .frame(minHeight:32,alignment:.leading).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(request.isRunning)
                 .accessibilityHint(Text("查看或调整本次提问的资料范围", tableName: "Assistant"))
            }
            if let pdf = activePDFQuestion {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: pdf.preview.leaf.caption).font(.caption.weight(.semibold))
                    Text("只发送问题和这一页 PDF，不会写入试卷。", tableName: "TutorSinglePDF").font(.caption)
                    if case .relay(_, let endpoint) = pdf.scope.identity.target {
                        Text("本页将发送给：\(endpoint.absoluteString)", tableName: "TutorSinglePDF").font(.caption)
                    }
                    if pdfQuestion != nil && !request.isRunning {
                        Button {
                            // Dropping this route must not turn its unsent private question into an ordinary one.
                            let isolated = TutorInput(text: message).forPDFQuestion(pdf)
                            if !isolated.isEmpty { request.restoreRetry(isolated); message = "" }
                            pdfQuestion = nil
                        } label: { Text("移除单页 PDF", tableName: "TutorSinglePDF") }
                        .font(.caption)
                    }
                }.foregroundStyle(.secondary).accessibilityIdentifier("chat-pdf-scope")

            } else if controller != nil && attachments.pages.isEmpty && attachments.item == nil && focus == nil {
                paperActions(draft, plan: plan)
            }
            if !attachments.pages.isEmpty {
                HStack {
                    Button { attachments.showingPages = true } label: {
                        Label("\(attachments.name) · \(attachments.pages.count) 页", systemImage: "eye")
                            .font(.caption).lineLimit(1)
                    }
                    Button { attachments.clear() } label: { Image(systemName: "xmark.circle.fill") }
                        .accessibilityLabel(Text("移除附件", tableName: "Assistant"))
                }.disabled(request.isRunning)
            }
            if activePDFQuestion == nil {
                if let lookup = plan.lookup {
                    VStack(alignment: .leading, spacing: 2) {
                        if lookup.permit?.originalAuthorized == true {
                            Text("只使用本次问题原文搜索，不附带画面、附件或历史。", tableName: "Assistant")
                        } else {
                            Text("公开检索词：\(lookup.query)")
                        }
                        if explicitWeb { Button("取消") { explicitWeb = false } }
                    }.font(.caption).foregroundStyle(.secondary)
                } else if case .blocked(let reason) = plan.mode {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: blockedSend(reason))
                            .accessibilityIdentifier("chat-blocked-preview")
                        if explicitWeb { Button("取消") { explicitWeb = false } }
                    }.font(.caption).foregroundStyle(.secondary)
                } else if !contextRequested && TutorPublicTopic.asksForSources(message) {
                    Text("本次不搜索网页，实时信息无法核实。", tableName: "Assistant").font(.caption).foregroundStyle(.secondary)
                }
            }
            if dictation.active {
                HStack {
                    if dictation.listening { Image(systemName:"waveform").foregroundStyle(.red) }
                    else { ProgressView().controlSize(.small) }
                    Text(dictation.caption.isEmpty ? String(localized:"本机语音输入") : dictation.caption)
                        .font(.caption).lineLimit(3)
                    Spacer()
                    Button("取消") { dictation.cancel() }
                }
            }
            HStack(alignment: .bottom) {
                if activePDFQuestion == nil {
                    Menu {
                        Button("选择附件", systemImage: "folder") { picker.pickFile(in: activeScope) }
                        PhotosPicker(selection: $picker.photo, matching: .images) { Label("从照片选择", systemImage: "photo") }
                            .id(ObjectIdentifier(picker))
                        Button("粘贴图片或 PDF", systemImage: "doc.on.clipboard") { paste() }
                    } label: { Image(systemName:"plus").font(.title3).frame(width:40,height:44) }
                    .accessibilityLabel("选择附件").disabled(request.isRunning || textOnly || appleSelected)
                }
                TextField(text: Binding(get: { message }, set: {
                    if !pdfQuestionPending { message = $0 }
                }), prompt: nil, axis: .vertical) {
                    if activePDFQuestion != nil { Text("输入这一页的问题", tableName: "TutorSinglePDF") }
                    else {
                        Text(LocalizedStringKey(appleSelected || explicitWeb || plan.lookup != nil ? "输入文字问题" : textOnly ? "输入问题" :
                            focus == nil ? "询问笔记或输入问题" : "询问圈选内容"))
                    }
                }
                    .disabled(pdfQuestionPending)
                    .lineLimit(1...5).padding(.vertical,11)
                    .accessibilityIdentifier("chat-input")
                    .onChange(of: message) { _, value in
                        if value.utf16.count > 2_000 { message = value.tutorLimit(2_000) }
                    }
                if let controller, !request.isRunning {
                    voiceButton(controller)
                }
                if request.isRunning {
                    Button { cancel() } label: { Image(systemName: "stop.circle.fill").font(.title).frame(width: 40, height: 44) }
                        .accessibilityLabel("停止").accessibilityIdentifier("chat-stop")
                } else {
                    Button {
                        if let pdf = pdfQuestion {
                            sendPDFQuestion(TutorInput(text: message).forPDFQuestion(pdf), fromComposer: true)
                        } else { send(input: draft, displayed: plan) }
                    } label: { Image(systemName: "arrow.up.circle.fill").font(.title).frame(width: 40, height: 44) }
                        .accessibilityLabel("发送").accessibilityIdentifier("chat-send").disabled(dictation.active || !ready || (message.tutorTrim.isEmpty && attachments.pages.isEmpty))
                }
            }
        }
        .padding(.horizontal,12).padding(.vertical,8)
        .background(Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:26,style:.continuous))
        .overlay { RoundedRectangle(cornerRadius:26).stroke(.primary.opacity(0.06)).allowsHitTesting(false) }
        .padding([.horizontal,.bottom],12)
    }

    @ViewBuilder private func voiceButton(_ controller: CanvasController) -> some View {
        let dictate: () -> Void = {
            speech.stop()
            dictation.begin(controller.voice,completion:{ text in
                message = (message + (message.isEmpty ? "" : " ") + text).tutorLimit(2000)
            },failed:{ errorText = $0 })
        }
        if let startLive, !dictation.active, activePDFQuestion == nil, focus == nil, !textOnly, !pinScreenshot,
           attachments.pages.isEmpty, !attachments.picking, !explicitWeb {
            LiveLaunch(start:{ point,typing in
                speech.stop()
                retirePDFOrigin()
                startLive(point,typing)
            },mic:true,dictate:dictate)
        } else {
            Button { if dictation.listening { dictation.finish() } else { dictate() } } label: {
                Image(systemName:dictation.listening ? "stop.fill":"mic").frame(width:44,height:44)
            }.disabled(dictation.active && !dictation.listening)
            .accessibilityLabel(LocalizedStringKey(dictation.listening ? "停止":"本机语音输入"))
        }
    }

    private func paste() {
        guard activePDFQuestion == nil, pdfReview == nil else { return }
        do {
            try attachments.paste(question: message)
            errorText = ""
        } catch { errorText = error.localizedDescription }
    }

    private func attachPhoto(_ item: PhotosPickerItem, to owner: TutorAttachments) {
        guard activePDFQuestion == nil, pdfReview == nil else { return }
        start("准备附件") {
            defer { if !Task.isCancelled, owner.photo == item { owner.photo = nil } }
            let payload = try await item.loadTransferable(type: Data.self)
            try Task.checkCancellation()
            guard owner.isCurrent(attachments, in: activeScope) else { throw CloudFailure.identity }
            guard let data = payload, data.count <= Documents.maxBytes,
                  let image = Documents.thumbnail(data, maxPixel: 1200) else { throw DocumentError.invalid }
            try owner.selectImage(image, name: String(localized: "照片"))
        }
    }

    private func attach(_ url: URL, to owner: TutorAttachments) {
        guard activePDFQuestion == nil, pdfReview == nil else { return }
        start("准备附件") {
            let item = try await Documents.load(url)
            try Task.checkCancellation()
            guard owner.isCurrent(attachments, in: activeScope) else { throw CloudFailure.identity }
            try owner.select(item, name: url.lastPathComponent, question: message)
        }
    }

    private func accept(_ proposal: UUID, confirmed: Bool) {
        guard hasActiveBoard else { return }
        do {
            if let result = try TutorEdit.consume(&edit, proposal: proposal, confirmed: confirmed, current: blocks()) {
                apply(result)
            }
        } catch { errorText = String(localized: "画板内容已变化，未应用修改。", table: "Assistant") }
    }

    private func cancel() {
        retirePDFOrigin()
        attachments.photo = nil
        if let restored = request.cancel(hasDraft: !message.isEmpty || !attachments.pages.isEmpty) {
            message = restored.text
            attachments.restore(restored)
        }
    }

    private func start(_ title: String, action: @escaping @MainActor () async throws -> Void) {
        guard !request.isRunning, let scope = activeScope else { return }
        let threadID = thread.id
        retirePDFOrigin()
        errorText = ""
        request.start(title, active: { activeScope == scope && thread.id == threadID }, action: action) { error in
            errorText = error.localizedDescription
        }
    }

    private func blockedSend(_ reason: TutorSendPlan.Block) -> String {
        switch reason {
        case .pendingEdit: return String(localized: "请先应用或放弃上次修改，再发送新问题。", table: "Assistant")
        case .privateContext: return String(localized: "联网查询不发送附件或历史。请移除资料后重试。", table: "Assistant")
        case .searchUnavailable:
            return String(localized: "这次没有发送联网查询。可以直接普通提问；若要搜索，请在设置中开启并验证网页搜索。")
        }
    }

    private func lookupIntent(query: String, forced: Bool) -> TutorLookupIntent? {
        let access = readSendAccess()
        return TutorSendPlan.intent(query, forced: forced, identity: sendIdentity(access.target), access: access)
    }

    private func checkLookup(_ outgoing: TutorInput, plan: TutorSendPlan) throws {
        try plan.checkSource(in: controller, focus: focus?.id)
        guard hasActiveBoard,
              sendIdentity(plan.identity.target) == plan.identity, !contextRequested,
              pinScreenshot == plan.pinned,
              request.pending?.id == outgoing.id, let intent = try outgoing.checkedLookup(lookupIntent),
              let permit = intent.permit else { throw CloudFailure.identity }
        try TutorPermissions.shared.checkWeb(permit)
    }

    private func send(input: TutorInput? = nil, canvasRequest: Bool = false, displayed: TutorSendPlan? = nil,
                      manualWriting: Bool = false) {
        guard !dictation.active, !account.workspaceLocked else { return }
        if let input, input.pdfQuestion != nil {
            guard !manualWriting else { return }
            sendPDFQuestion(input, fromComposer: false)
            return
        }
        guard activePDFQuestion == nil, pdfReview == nil else { return }
        let fromComposer = displayed != nil || input == nil
        let outgoing = input ?? composerInput
        let currentDraft = composerInput
        let access = readSendAccess()
        let current = makeSendPlan(outgoing, canvas: canvasRequest, access: access)
        if let displayed {
            guard displayed == current, outgoing.text == currentDraft.text, outgoing.name == currentDraft.name,
                  outgoing.pages == currentDraft.pages else {
                refreshDestination()
                errorText = String(localized: "发送范围已变化。请查看当前范围后再发送。", table: "Assistant")
                return
            }
        }
        if manualWriting, currentDraft.isEmpty, !request.isRunning,
           let fresh = TutorWritingIntent.reviewText(outgoing, retry:request.retry, policy:current,
                                                      source:questionSource(current)),
           makeSendPlan(fresh, canvas:false, access:access) == current {
            // Restore just the user's words to the visible composer. No
            // retry, selection or interrupted response is silently replayed.
            message = fresh.text
            _ = offerWriting(fresh, policy:current, manual:true)
            return
        }
        guard outgoing.permitsRetry(current, source: questionSource(current)) else {
            errorText = String(localized: "发送范围已变化。请查看当前范围后再发送。", table: "Assistant")
            return
        }
        let sendPlan = displayed ?? current
        if manualWriting {
            // A manual action must never fall through to chat, local, or public search.
            guard let live = TutorWritingIntent.manualInput(draft: currentDraft, retry: request.retry, policy: sendPlan),
                  live.text == outgoing.text, live.frozenPlan == outgoing.frozenPlan else {
                errorText = String(localized: "发送范围已变化。请查看当前范围后再发送。", table: "Assistant")
                return
            }
            if !offerWriting(outgoing, policy: sendPlan, manual: true) {
                errorText = String(localized: "请明确说明要写在卷面上的内容。", table: "Assistant")
            }
            return
        }
        switch sendPlan.mode {
        case .blocked(let reason): errorText = blockedSend(reason)
        case .publicLookup(let intent):
            sendLookup(outgoing, intent: intent, fromComposer: fromComposer, plan: sendPlan)
        case .local:
            sendApple(outgoing, canvas: canvasRequest, fromComposer: fromComposer, proposal: nil, plan: sendPlan)
        case .ordinary:
            if !canvasRequest && (fromComposer || outgoing.frozenPlan != nil),
               offerWriting(outgoing,policy:sendPlan) { return }
            sendCustom(outgoing, fromComposer: fromComposer, plan: sendPlan)
        }
    }

    private func pdfQuestionScope() -> TutorPDFQuestion.Scope? {
        guard hasActiveBoard, library.workspaceIsReadable,
              UIApplication.shared.isProtectedDataAvailable, pdfVisit.visible, !minimized, !textOnly,
              let owner = pdfDeskOwner(), owner.generation == account.generation, controller?.ready == true,
              controller?.viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive,
              !library.current.archived else { return nil }
        let scope = TutorPDFQuestion.Scope(identity: sendIdentity(readSendAccess().target),
                                           canvas: library.canvasID, directory: library.current.directory,
                                           visit: pdfVisit.id, deskVisit: owner.visit)
        return scope.permitsCustomProvider ? scope : nil
    }

    private func observePDFDesk(_ active: Bool) {
        pdfVisit.observe(active)
        guard !active else { return }
        retirePDFOrigin()
        pdfReview = nil
        if request.pending?.pdfQuestion != nil { cancel() }
        if let pdf = pdfQuestion {
            if !message.tutorTrim.isEmpty {
                request.restoreRetry(TutorInput(text: message).forPDFQuestion(pdf))
                message = ""
            }
            pdfQuestion = nil
        }
    }

    private func suspendScopedPDFQuestion() {
        guard pdfReview != nil || activePDFQuestion != nil || acceptedPDFOrigin != nil ||
                pdfOriginPendingAttempt != nil else { return }
        observePDFDesk(false)
    }

    private func openPDFQuestion() {
        guard !request.isRunning, activePDFQuestion == nil, pdfReview == nil, conversations.ticket == nil, request.retry == nil,
              !dictation.active, !textOnly, !showCapture, !attachments.picking, attachments.photo == nil, !attachments.showingPages,
              focus == nil, attachments.item == nil, attachments.pages.isEmpty, edit == nil, !explicitWeb else { return }
        // An explicit new selection is the only path that may resume after local protection loss.
        observePDFDesk(pdfDeskOwner()?.generation == account.generation && !minimized)
        guard let scope = pdfQuestionScope() else {
            errorText = String(localized: "单页 PDF 问答目前只支持已配置的自定义图像模型。", table: "TutorSinglePDF")
            return
        }
        let items = blocks().filter { $0.kind == .pdf }
        let counts = Dictionary(grouping: items, by: \.id)
        let unique = items.filter { counts[$0.id]?.count == 1 }
        guard !unique.isEmpty else {
            errorText = String(localized: "本画板没有可选择的 PDF。", table: "TutorSinglePDF")
            return
        }
        pdfReview = TutorPDFReviewEntry(scope: scope, files: unique)
    }

    private func pdfOriginScene() -> (PDFOriginCustody, UIWindow)? {
        guard let boardScope = activeScope, library.workspaceIsReadable, pdfVisit.visible, !minimized,
              !modelSettings, conversations.ticket == nil, !library.current.archived,
              UIApplication.shared.isProtectedDataAvailable,
              let owner = pdfDeskOwner(), owner.generation == account.generation,
              let controller, controller.ready, let window = controller.viewIfLoaded?.window,
              controller.canvas.window === window, window.isKeyWindow,
              window.windowScene?.activationState == .foregroundActive else { return nil }
        let scope = providerScope
        let custody = PDFOriginCustody(board: boardScope, canvas: library.canvasID, panelVisit: pdfVisit.id,
                                      deskVisit: owner.visit, configurationRevision: TutorModelChoice.revision(scope),
                                      permissionEpoch: TutorPermissions.shared.epoch(scope))
        return (custody, window)
    }

    private func showsPDFOrigin(_ record: PDFOriginRecord, threadID: UUID, turnID: UUID) -> Bool {
        guard !request.isRunning, activePDFQuestion == nil, pdfReview == nil, !showCapture,
              !attachments.picking, attachments.photo == nil, !attachments.showingPages,
              let (custody, window) = pdfOriginScene(),
              custody == record.custody, record.window.value === window,
              ProcessInfo.processInfo.systemUptime < record.expires,
              threadID == record.origin.threadID, threadID == thread.id, turnID == record.origin.turnID,
              let last = thread.turns.last, last.id == turnID else { return false }
        return TutorSources.PDFOriginBytes(Data(last.answer.utf8)) == record.origin.answer
    }

    /// Resolve only on an explicit local action, never while laying out a bubble.
    /// The caller still owns native visibility/placement and must obtain a new local confirmation.
    func resolveLiveOrigin(threadID: UUID, turnID: UUID, visibleBlockID: String,
                           physicalPage: Int) async -> AcceptedPDFLeafOrigin? {
        guard !Task.isCancelled, let record = acceptedPDFOrigin,
              record.origin.source.blockID == visibleBlockID, record.origin.source.physicalPage == physicalPage,
              showsPDFOrigin(record, threadID: threadID, turnID: turnID) else { return nil }
        let matches = blocks().filter { $0.id == visibleBlockID }
        guard matches.count == 1, let document = matches.first,
              (0..<Int.max).contains(physicalPage) else { return nil }
        let leaf = TutorSources.PDFLeaf(document: document, page: physicalPage + 1)
        guard let actual = try? await leaf.originIdentity(), actual == record.origin.source, !Task.isCancelled,
              acceptedPDFOrigin?.origin == record.origin, leaf.isCurrent(in: blocks()),
              showsPDFOrigin(record, threadID: threadID, turnID: turnID) else { return nil }
        return record.origin
    }

    /// The native preview can compare the same answer again synchronously. This does not
    /// certify current PDF bytes or selection: that separate check belongs to the Canvas commit.
    func stillShowsAcceptedAnswer(_ origin: AcceptedPDFLeafOrigin) -> Bool {
        guard let record = acceptedPDFOrigin, origin == record.origin else { return false }
        return showsPDFOrigin(record, threadID: origin.threadID, turnID: origin.turnID)
    }

    // Only the verbatim presentation below participates; the standard Markdown,
    // interactive cards and ordinary Tutor answers remain untouched.
    private static func literalPDFPlacementAnswer(_ text: String) -> String? {
        guard !text.isEmpty, text.utf8.count <= 1_024,
              text.unicodeScalars.allSatisfy({ $0.value == 10 || !CharacterSet.controlCharacters.contains($0) }),
              text.rangeOfCharacter(from: CharacterSet(charactersIn: "*_~`#$[]<>\\")) == nil,
              !text.localizedStandardContains("https:"), !text.localizedStandardContains("http:") else { return nil }
        let markupList = #"^[ \t]*(?:[-+][ \t]|[0-9]+[.)][ \t])"#
        return text.split(separator: "\n").contains { $0.range(of: markupList, options: .regularExpression) != nil } ? nil : text
    }

    private func placementStamp(for leaf: TutorSources.PDFLeaf) -> PDFPlacementStamp? {
        guard let editor = controller, !editor.isFocused,
              let index = editor.blocks.firstIndex(where: { $0.id == leaf.document.id }),
              leaf.isCurrent(in: editor.blocks), leaf.document.page == leaf.page - 1,
              leaf.document.rotation == 0, let frame = PDFPageStrip.currentPlacement(in: leaf.document)?.page,
              !frame.isEmpty, !frame.isInfinite,
              [frame.minX, frame.minY, frame.maxX, frame.maxY].allSatisfy(\.isFinite),
              !editor.blocks.dropFirst(index + 1).contains(where: { item in
                  (item.kind == .pdf && item.pdfSizes != nil) || item.canvasBounds.intersects(frame)
              }) else { return nil }
        return PDFPlacementStamp(editor: ObjectIdentifier(editor), revision: editor.contentRevision,
                                 index: index, frame: frame)
    }

    private func placementSource(_ record: PDFOriginRecord, checkingInk: Bool = false) -> BoardBlock? {
        guard let stamp = record.placement, let editor = controller, ObjectIdentifier(editor) == stamp.editor,
              editor.contentRevision == stamp.revision, editor.savedContentRevision == stamp.revision,
              editor.status == .saved, !editor.isFocused, !editor.inkBusy,
              (!checkingInk || !editor.hasUnreportedInk),
              editor.visible.intersects(stamp.frame), editor.blocks.indices.contains(stamp.index) else { return nil }
        // Reuse the unique slot verified at this exact revision for SwiftUI layout;
        // the tapped resolver separately rechecks uniqueness and original bytes.
        let source = editor.blocks[stamp.index]
        guard source.id == record.origin.source.blockID, source.kind == .pdf,
              source.page == record.origin.source.physicalPage else { return nil }
        return source
    }

    private func offeredPDFPlacementAnswer(_ turn: TutorTurn) -> String? {
        guard openPDFPlacement != nil, !UIAccessibility.isVoiceOverRunning, let record = acceptedPDFOrigin,
              record.origin.turnID == turn.id, let literal = Self.literalPDFPlacementAnswer(turn.answer),
              showsPDFOrigin(record, threadID: thread.id, turnID: turn.id),
              placementSource(record) != nil else { return nil }
        return literal
    }

    private func previewPDFPlacement(_ turn: TutorTurn, literal: String) {
        // A fast viewport change can arrive after a rendered button. Read the real
        // editor again at tap, after hashing and before calling the only native host.
        guard pdfPlacementOpenAttempt == nil, let opening = openPDFPlacement,
              let record = acceptedPDFOrigin,
              let eligible = offeredPDFPlacementAnswer(turn), eligible.utf8.elementsEqual(literal.utf8),
              placementSource(record, checkingInk: true) != nil else { return }
        let openingID = UUID()
        pdfPlacementOpenAttempt = openingID
        let origin = record.origin
        Task { @MainActor in
            defer { if pdfPlacementOpenAttempt == openingID { pdfPlacementOpenAttempt = nil } }
            guard let resolved = await resolveLiveOrigin(threadID: origin.threadID, turnID: origin.turnID,
                                                         visibleBlockID: origin.source.blockID,
                                                         physicalPage: origin.source.physicalPage),
                  resolved == origin, pdfPlacementOpenAttempt == openingID,
                  let eligible = offeredPDFPlacementAnswer(turn), eligible.utf8.elementsEqual(literal.utf8),
                  let source = placementSource(record, checkingInk: true) else { return }
            let opened = opening(TutorPDFPlacementRequest(source: source, leaf: origin.source.physicalPage,
                literalAnswer: literal, stillShowsAcceptedAnswer: {
                    guard stillShowsAcceptedAnswer(origin), let current = thread.turns.last,
                          let visibleLiteral = Self.literalPDFPlacementAnswer(current.answer)
                    else { return false }
                    return visibleLiteral.utf8.elementsEqual(literal.utf8)
                }))
            if !opened && stillShowsAcceptedAnswer(origin) {
                errorText = String(localized: "暂时无法打开写入预览。答案仍保留。", table: "TutorSinglePDF")
            }
        }
    }

    private func preparePDFOrigin(_ turn: TutorTurn, leaf: TutorSources.PDFLeaf, attempt: UUID,
                                  threadID: UUID, admitted: (PDFOriginCustody, PDFOriginWindow)?) {
        guard let (custody, admittedWindow) = admitted, let (current, window) = pdfOriginScene(),
              custody == current, admittedWindow.value === window, request.id == attempt,
              thread.id == threadID, thread.turns.last?.id == turn.id else { return }
        let archive = TutorThread.location(boardID)
        pdfOriginPendingAttempt = attempt

        // This optional local work neither holds the request open nor delays/discards the answer.
        // It owns its own retireable attempt, separate from the reused input/turn ID.
        pdfOriginPreparation = Task { @MainActor in
            defer {
                if pdfOriginPendingAttempt == attempt {
                    pdfOriginPendingAttempt = nil
                    pdfOriginPreparation = nil
                }
            }
            @MainActor func stillAdmitted() -> Bool {
                guard !Task.isCancelled, pdfOriginPendingAttempt == attempt,
                      (request.id == nil || request.id == attempt), request.pending == nil,
                      thread.id == threadID, let last = thread.turns.last, last.id == turn.id,
                      last.answer.utf8.elementsEqual(turn.answer.utf8),
                      thread.turns.lazy.filter({ $0.id == turn.id }).count == 1,
                      let (current, window) = pdfOriginScene(), custody == current,
                      admittedWindow.value === window, leaf.isCurrent(in: blocks()) else { return false }
                return true
            }
            guard stillAdmitted(), let source = try? await leaf.originIdentity(), stillAdmitted(),
                  await TutorSources.PDFLeaf.archiveContains(turn, source: source, at: archive),
                  stillAdmitted() else { return }
            let accepted = AcceptedPDFLeafOrigin(threadID: threadID, turnID: turn.id, attemptID: attempt,
                                                source: source, answer: TutorSources.PDFOriginBytes(Data(turn.answer.utf8)))
            let placement = openPDFPlacement != nil && Self.literalPDFPlacementAnswer(turn.answer) != nil
                ? placementStamp(for: leaf) : nil
            acceptedPDFOrigin = PDFOriginRecord(origin: accepted, custody: custody, window: admittedWindow,
                                               expires: ProcessInfo.processInfo.systemUptime + 600, placement: placement)
        }
    }

    private func sendPDFQuestion(_ input: TutorInput, fromComposer: Bool) {
        guard !request.isRunning, !dictation.active, let pinned = input.pdfQuestion,
              !input.text.tutorTrim.isEmpty, edit == nil, pdfReview == nil, !showCapture, !attachments.picking,
              attachments.photo == nil, !attachments.showingPages, focus == nil, attachments.item == nil, attachments.pages.isEmpty, !explicitWeb,
              (fromComposer ? pdfQuestion == pinned : request.retry?.id == input.id) else { return }
        guard pinned.isCurrent(pdfQuestionScope(), blocks: blocks()) else {
            errorText = String(localized: "选中的 PDF 或问答范围已改变，请重新选页。", table: "TutorSinglePDF")
            return
        }
        let route: TutorRoute
        let profile: TutorProfile
        do {
            route = try TutorRoute(account: account)
            guard let receiver = route.personal,
                  pinned.scope.identity.target == .relay(receiver.id, receiver.base),
                  pinned.scope.identity.scope == route.scope, pinned.scope.identity.generation == route.generation else {
                throw CloudFailure.identity
            }
            profile = receiver
        } catch {
            errorText = error.localizedDescription
            return
        }
        guard request.begin(input) else { return }
        if fromComposer { message = ""; pdfQuestion = nil }
        start("正在查看资料") {
            guard let ownTask = request.id else { throw CancellationError() }
            let admitted = pdfOriginScene().map { ($0.0, PDFOriginWindow($0.1)) }
            let validate: @MainActor () throws -> Void = {
                try Task.checkCancellation()
                guard request.id == ownTask, request.pending?.id == input.id, edit == nil,
                      pinned.isCurrent(pdfQuestionScope(), blocks: blocks()) else { throw CloudFailure.identity }
                try route.check(account)
            }
            try validate()
            let body = try pinned.preview.body(question: input.question, language: Tutor.language)
            let authorized = try await route.approve(body, naming: false, account: account, currentSource: validate)
            let verify: @MainActor () throws -> Void = {
                try validate()
                try authorized()
            }
            try verify()
            let response = try await TutorProvider.respond(profile, naming: false, body: body,
                                                          verify: verify, update: { _ in })
            try verify()
            // No catalog refs were sent on this route; untrusted model citation tokens cannot name a local source.
            let answer = response.answer.replacingOccurrences(of: #"\[\[cite:[0-9]+:[0-9]+\]\]"#,
                                                              with: "", options: .regularExpression).tutorTrim
            guard response.proposal == nil, !answer.isEmpty, answer.utf16.count <= 64_000 else { throw TutorError() }
            let leaf = pinned.preview.leaf
            // The one shipped leaf is provenance, not a promise of a model inline citation.
            let origin = TutorReference(blockID: leaf.document.id, page: leaf.page - 1,
                                        label: String(localized: "本次发送的页面 · \(leaf.caption)", table: "TutorSinglePDF"))
            let turn = TutorTurn(id: input.id, question: input.question, answer: answer, sources: [], output: nil,
                                 references: [origin], providerID: "pdf-leaf:" + route.providerID, excludeFromPractice: true)
            request.complete(turn.id)
            do { try conversations.append(turn, boardID: boardID) }
            catch {
                errorText = String(localized: "本机对话未能保存，请检查可用空间。", table: "Assistant")
                return
            }
            // Preserve the original terminal timing: verify/complete/append all run
            // synchronously. A failed append can leave a visible memory row, but cannot schedule proof.
            preparePDFOrigin(turn, leaf: leaf, attempt: ownTask, threadID: pinned.scope.identity.thread, admitted: admitted)
        }
    }

    private func sendLookup(_ outgoing: TutorInput, intent: TutorLookupIntent, fromComposer: Bool, plan: TutorSendPlan) {
        guard !outgoing.forbidsWebSearch else { return }
        switch intent.destination {
        case .relay:
            sendRelay(outgoing, intent: intent, fromComposer: fromComposer, plan: plan)
        case .apple where !intent.forced:
            // An automatic Apple retry retains its opt-in and does not become an ungrounded offline reply.
            sendApple(outgoing, canvas: false, fromComposer: fromComposer, proposal: intent, plan: plan)
        case .apple, .managed:
            sendWeb(outgoing, intent: intent, fromComposer: fromComposer, plan: plan)
        case .unavailable:
            return
        }
    }

    private func sendRelay(_ draft: TutorInput, intent: TutorLookupIntent, fromComposer: Bool, plan: TutorSendPlan) {
        let query = intent.query
        guard hasActiveBoard, !request.isRunning else { return }
        guard TutorRelayWeb.acceptsPlainTurn(draft, canvas: false, selection: focus != nil,
                                             attached: attachments.item != nil || pinScreenshot || (selectedID != nil && !textOnly)),
              !query.tutorTrim.isEmpty else {
            errorText = String(localized: "网页搜索只接受本次文字。请移除私人资料、圈选或未完成的回答。", table: "Assistant")
            return
        }
        guard let route = try? TutorRoute(account: account), let profile = route.personal,
              TutorRelayWeb.ready(profile) else {
            errorText = String(localized: "这次没有发送。请检查搜索开关；若需用问题原文搜索，请在 AI 模型设置中允许。", table: "Assistant")
            return
        }
        let sent = draft.forPublicLookup(intent).frozenForRetry(plan)
        guard request.begin(sent) else { return }
        if fromComposer { message = "" }
        explicitWeb = false
        let validate: TutorWeb.DispatchCheck = {
            try route.check(account)
            try checkLookup(sent, plan: plan)
        }
        start("正在查找公开资料") {
            let response = try await TutorSendPlan.relayReply(intent, profile: profile, language: Tutor.language,
                validate: validate, permitsTextFallback: { body in
                    TutorPermissions.shared.permits(TutorDisclosure.content(body, naming: false), scope: route.scope,
                                                    receiver: route.disclosureReceiver)
                }, textFallback: { body in
                    request.status = "回答中"
                    let reply = try await Tutor.stream(account: account, route: route, body: body, webDispatch: validate) { _ in }
                    return reply.answer
                })
            try validate()
            let turn = TutorTurn(id: sent.id, question: sent.question, answer: response.answer, sources: [], output: nil,
                                 providerID: "relay-web-v1", excludeFromPractice: true, publicEvidence: response.evidence)
            finish(turn)
        }
    }

    private func sendWeb(_ draft: TutorInput, intent: TutorLookupIntent, fromComposer: Bool, plan: TutorSendPlan) {
        guard hasActiveBoard, !request.isRunning else { return }
        guard draft.pages.isEmpty, draft.previousAnswer.isEmpty else {
            errorText = String(localized: "联网查询不发送附件或历史。请移除资料后重试。", table: "Assistant"); return
        }
        let query = intent.query, outgoing = draft.forPublicLookup(intent).frozenForRetry(plan)
        let req: URLRequest
        do { req = try TutorWeb.request(query: query, language: Tutor.language, authenticated: intent.permit?.originalAuthorized == true && account.inAccountWorkspace) }
        catch { errorText = error.localizedDescription; return }
        guard request.begin(outgoing) else { return }
        let choice = provider
        let validate: TutorWeb.DispatchCheck = { try checkLookup(outgoing, plan: plan) }
        if fromComposer { message = "" }
        explicitWeb = false
        start("正在查找公开资料") {
            let result: TutorWeb.Result
            do { result = try await TutorWeb.lookup(req, session: account.session, validate: validate) }
            catch {
                try validate()
                result = .init(scope: .web, sources: [])
            }
            try validate()
            var answer = TutorWeb.noLiveEvidence
            if !result.sources.isEmpty {
                request.status = "正在整理公开资料"
                do { answer = try await TutorWeb.summarize(query: query, result: result, choice: choice, account: account, validate: validate) }
                catch {
                    try validate()
                    answer = choice == .apple
                        ? String(localized: "Apple 本机模型未能完成讲解。仅列出公开摘录，未改用云端模型。", table: "Assistant")
                        : String(localized: "当前模型未能完成讲解。仅列出公开摘录。", table: "Assistant")
                }
            }
            try validate()
            let turn = TutorTurn(id: outgoing.id, question: outgoing.question, answer: answer, sources: [], output: nil,
                                 providerID: "public-research-v1", excludeFromPractice: true, publicEvidence: result.sources.isEmpty ? nil : result)
            finish(turn)
        }
    }

    private func sendApple(_ draft: TutorInput, canvas: Bool, fromComposer: Bool, proposal: TutorLookupIntent?, plan: TutorSendPlan) {
        guard hasActiveBoard, !request.isRunning else { return }
        let lookupRequest: URLRequest?
        do {
            try OnDeviceTutor.checkInput(draft, canvas: canvas, selection: focus != nil)
            lookupRequest = try proposal.map { intent in
                guard case .apple = intent.destination, !intent.forced else { throw CloudFailure.identity }
                return try TutorWeb.request(query: intent.query, language: Tutor.language,
                                            authenticated: intent.permit?.originalAuthorized == true && account.inAccountWorkspace)
            }
        } catch { errorText = error.localizedDescription; return }
        let outgoing = (proposal.map { draft.forPublicLookup($0) } ?? draft.withoutWebSearch()).frozenForRetry(plan)
        guard request.begin(outgoing) else { return }
        let scope = providerScope, book = library.current.id, generation = account.generation, threadID = thread.id
        let choiceRevision = TutorModelChoice.revision(scope)
        if fromComposer { message = ""; explicitWeb = false }
        start("正在本机回答") {
            let answer: String
            let evidence: TutorWeb.Result?
            if proposal != nil, let req = lookupRequest {
                guard let runID = request.id else { throw CancellationError() }
                (answer, evidence) = try await OnDeviceTutor.withPublicSearch(
                    draft.question, request: req, session: account.session,
                    onLookup: { searching in
                        guard request.id == runID else { return }
                        request.status = searching ? "正在查找公开资料" : "正在本机回答"
                    }
                ) {
                    guard request.id == runID else { throw CancellationError() }
                    try checkLookup(outgoing, plan: plan)
                }
            } else {
                answer = try await OnDeviceTutor.askScoped(TutorWeb.offlinePrompt(outgoing.text)) {
                    guard hasActiveBoard, generation == account.generation, scope == providerScope,
                          provider == .apple, TutorModelChoice.revision(scope) == choiceRevision,
                          book == library.current.id, thread.id == threadID, draftID == boardID,
                          request.pending?.id == outgoing.id else { throw CloudFailure.identity }
                }
                evidence = nil
            }
            try Task.checkCancellation()
            if outgoing.publicLookup != nil { try checkLookup(outgoing, plan: plan) }
            guard hasActiveBoard, generation == account.generation, scope == providerScope,
                  provider == .apple, TutorModelChoice.revision(scope) == choiceRevision,
                  book == library.current.id, thread.id == threadID, draftID == boardID,
                  request.pending?.id == outgoing.id else {
                throw CloudFailure.identity
            }
            let turn = TutorTurn(id: outgoing.id, question: outgoing.question, answer: answer,
                                 sources: [], output: nil, providerID: OnDeviceTutor.providerID, excludeFromPractice: true,
                                 publicEvidence: evidence)
            finish(turn)
        }
    }

    private func revealWriting(_ record:TutorWritingReceipt, report:UUID) {
        guard hasActiveBoard, let board = controller, !request.isRunning,
              let progress = conversations.current.writingProgress, progress.reportID == report,
              progress.written.contains(record) else { return }
        do {
            board.tutorWriting.pause()
            try board.revealWriting(record)
            collapse?()
        } catch { errorText = error.localizedDescription }
    }

    private func retractWriting(_ report:UUID, all:Bool) {
        guard hasActiveBoard, let board = controller, !request.isRunning, !account.workspaceLocked,
              board.editorOwnerGeneration == account.generation, board.acceptsTutorWriting,
              var progress = conversations.current.writingProgress, progress.reportID == report else { return }
        let requested = all ? progress.written : Array(progress.written.suffix(1))
        do {
            board.tutorWriting.close()
            let removed = try board.retractWriting(requested)
            progress.forget(removed)
            var updated = conversations.current
            updated.writingProgress = progress
            try conversations.updateNotes(updated,boardID:boardID)
            errorText = removed.count == requested.count ? "" : String(localized:"已保留你修改过的批注",table:"Assistant")
        } catch { errorText = error.localizedDescription }
    }

    private func endWriting() {
        writingOffer = nil
        controller?.tutorWriting.close()
    }

    private func offerWriting(_ input:TutorInput, policy:TutorSendPlan, manual:Bool = false) -> Bool {
        do {
            guard let intent = try TutorWritingIntent.offer(for: input, policy: policy, retry: request.retry,
                                                            source: questionSource(policy), manual: manual) else { return false }
            guard attachments.item == nil, attachments.pages.isEmpty, focus == nil else {
                throw TutorError("请回到当前画面，关闭仅文字、固定画面或圈选，并移除附件后再书写。", table: "Assistant")
            }
            guard let board = controller, hasActiveBoard, collapse != nil, !request.isRunning,
                  edit == nil, activePDFQuestion == nil, pdfReview == nil,
                  !board.tutorWriting.running, board.acceptsTutorWriting else { throw TutorError("请结束当前编辑后继续",table:"Assistant") }
            let route = try TutorRoute(account:account)
            let target = route.personal.map { TutorSendPlan.Target.relay($0.id,$0.base) } ?? .managed
            guard policy.identity == sendIdentity(target) else { throw CloudFailure.identity }
            try policy.checkSource(in:board,focus:focus?.id)
            let job = try TutorWritingPlan(input:input,intent:intent,policy:policy,route:route,editor:board,
                                           canvas:library.canvasID,previous:thread.turns.last(where:{ $0.toolName != "live_writing" }))
            if intent.followUp && job.history.isEmpty && !thread.turns.isEmpty {
                throw TutorError("请允许使用上一轮回答，或重新说明书写内容。",table:"Assistant")
            }
            speech.stop()
            writingOffer = job
            errorText = ""
        } catch { errorText = error.localizedDescription }
        return true
    }

    private func currentWritingOffer(_ job:TutorWritingPlan) -> Bool {
        let editor = controller
        guard job.id == writingOffer?.id, !minimized, hasActiveBoard, !request.isRunning,
              job.canvas == library.canvasID, editor?.contentRevision == job.revision,
              activePDFQuestion == nil, pdfReview == nil, edit == nil, focus == nil,
              attachments.item == nil, attachments.pages.isEmpty,
              job.input.frozenPlan == nil || request.retry?.id == job.input.id,
              job.input.permitsRetry(job.policy, source: questionSource(job.policy)),
              makeSendPlan(job.input,canvas:false,access:readSendAccess()) == job.policy else {
            writingOffer = nil
            errorText = String(localized:"发送范围已变化。请查看当前范围后再发送。",table:"Assistant")
            return false
        }
        return true
    }

    private func startWriting(_ job:TutorWritingPlan, all:Bool, resume:Bool, local:Bool) {
        guard currentWritingOffer(job), let board = controller, let collapse else { return }
        do {
            try board.tutorWriting.begin(job,all:all,on:board,account:account,library:library,
                conversations:conversations,style:course,recognize:imageOCR && !lowPower,resume:resume,local:local)
            clearPreview()
            plannerEditID = nil
            if job.input.frozenPlan == nil { message = "" }
            request.reset()
            contextRequested = false
            withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : .easeOut(duration:0.24)) {
                collapse()
                writingOffer = nil
            }
        } catch {
            writingOffer = nil
            errorText = error.localizedDescription
        }
    }

    private func chatOnly(_ job:TutorWritingPlan) {
        guard currentWritingOffer(job) else { return }
        writingOffer = nil
        let fromComposer = job.input.frozenPlan == nil
        if fromComposer && job.intent.followUp && !job.history.isEmpty { message = ""; return }
        sendCustom(job.input,fromComposer:fromComposer,plan:job.policy,explainOnly:true)
    }

    private func sendCustom(_ draft: TutorInput, fromComposer: Bool, plan sendPlan: TutorSendPlan, explainOnly:Bool = false) {
        guard hasActiveBoard, !request.isRunning else { return }
        if fromComposer, let item = attachments.item, !draft.pages.isEmpty {
            let requested = TutorSources.requestedPages(draft.text)
            if !requested.isEmpty && requested != attachments.numbers {
                let count = Documents.pageCount(item)
                guard requested.allSatisfy({ $0 > 0 && $0 <= count }) else {
                    errorText = String(localized: "指定的页码超出范围，请检查页码。", table: "Assistant")
                    return
                }
                do {
                    try attachments.preview(item, selection: requested)
                    attachments.showingPages = true
                    errorText = String(localized: "已按问题更新附件页码，核对后再发送。", table: "Assistant")
                } catch { errorText = error.localizedDescription }
                return
            }
        }
        let fields = sendPlan.fields
        // A retry of an ordinary turn is never reclassified as public.
        let outgoing = conversations.freezeOrdinary(draft, plan: sendPlan, source: questionSource(sendPlan))
        if !fields.contains(.picture) && !outgoing.pages.isEmpty {
            errorText = String(localized: "请关闭仅文字模式后再发送附件", table: "Assistant")
            return
        }
        let route: TutorRoute
        do { route = try TutorRoute(account: account) }
        catch {
            // No recipient was configured; there is no request to retry. Keep the composer
            // intact so the user can review a fresh scope after choosing a recipient.
            errorText = error.localizedDescription
            if !account.workspaceLocked { retirePDFOrigin(); modelSettings = true }
            return
        }
        let connected = route.personal.map { TutorSendPlan.Target.relay($0.id, $0.base) } ?? .managed
        guard connected == sendPlan.identity.target, route.scope == sendPlan.identity.scope,
              route.generation == sendPlan.identity.generation else {
            refreshDestination()
            errorText = String(localized: "发送范围已变化。请查看当前范围后再发送。", table: "Assistant")
            return
        }
        guard request.begin(outgoing) else { return }
        let question = outgoing.question
        contextRequested = false
        if fromComposer { explicitWeb = false }
        let selection = fields.contains(.picture) ? focus : nil
        clearPreview()
        let reviewed = includeReading && selection?.id == reviewedSelection && fields.contains(.picture) && localOCR
            ? selectionText.tutorTrim.tutorLimit(1600) : ""
        let searchEnabled = fields.contains(.board)
        let materials = TutorCatalog.Source(controller, plan: sendPlan)
        let available = materials?.items ?? []
        let workspaceSearch = fields.contains(.workspace)
        let useHistory = fields.contains(.history)
        let useMemory = fields.contains(.memory)
        let object = sendPlan.selectedObject
        let retained = outgoing.previousAnswer.isEmpty ? TutorCitationHistory() : request.citations
        request.citations = retained
        request.partial = outgoing.previousAnswer
        if fromComposer {
            message = ""
            attachments.clear()
        }
        let context = library.workspace
        let current = library.current
        let books = library.books
        let startTime = ProcessInfo.processInfo.systemUptime
        let previousGraph = useHistory ? thread.turns.last.flatMap {
            $0.providerID == route.providerID ? $0.output?.mathGraph : nil
        } : nil
        let selected = available.first { $0.id == object && $0.mathGraph != nil }
        let applied = useHistory && searchEnabled ? receipt?.parts.flatMap(\.objects).last { $0.mathGraph != nil } : nil
        let liveGraph = applied.flatMap { item in available.first { $0 == item && item.id == thread.turns.last?.output?.id } }
        let sourceGraph = selected ?? liveGraph
        let intent = TutorIntent(question,continuing:previousGraph != nil || sourceGraph != nil)
        let chosen: TutorIntent.Route = outgoing.previousAnswer.isEmpty && !explainOnly ? intent.route : .explain
        let drawingRequest = chosen == .graph
        let wantsTool = drawingRequest || chosen == .plan
        let seed = sourceGraph?.mathGraph ?? previousGraph ?? MathGraph()
        let canReviseGraph = sourceGraph != nil && !["新画","另画","另外画","新图","另一张","another graph","new graph"]
            .contains(where:{ question.lowercased().contains($0) })
        let collect = includePractice && !drawingRequest && QuestionIntake.enabled(context)
        let previousID = thread.turns.last.flatMap { $0.providerID == route.providerID ? $0.id : nil }
        let validate: TutorWeb.DispatchCheck = {
            try route.check(account)
            try sendPlan.checkSource(in: controller, focus: focus?.id)
            try materials?.check()
            guard sendIdentity(sendPlan.identity.target) == sendPlan.identity,
                  request.pending?.id == outgoing.id, hasActiveBoard,
                  draft.permitsRetry(sendPlan, source: questionSource(sendPlan)),
                  focus?.id == sendPlan.selection, selectedID == object,
                  !workspaceSearch || inspect else { throw CloudFailure.identity }
        }
        start("正在读取当前画面") {
            guard let runID = request.id, let scope = activeScope else { throw CloudFailure.identity }
            // A retry can reuse the input ID. Check this task and session separately
            // from the full authorization check performed before dispatch.
            let checkSession: @MainActor () throws -> Void = {
                try Task.checkCancellation()
                guard request.id == runID, activeScope == scope, thread.id == sendPlan.identity.thread else {
                    throw CloudFailure.identity
                }
                if request.pending?.id == outgoing.id {
                    try sendPlan.checkSource(in: controller, focus: focus?.id)
                    try materials?.check()
                }
            }
            // Let the sent message render before encoding the reviewed capture.
            await Task.yield()
            try Task.checkCancellation()
            try validate()
            if collect && selection == nil && outgoing.pages.isEmpty {
                let draft = TutorTurn(id: outgoing.id, question: question, answer: "", sources: [], output: nil)
                do { try await TutorMistakeStore.shared.pending(draft, in: context, book: current.id, prior: previousID) }
                catch is CancellationError { throw CancellationError() }
                catch {
                    try checkSession()
                    errorText = error.localizedDescription
                }
                try checkSession()
            }
            if fields.contains(.picture) {
                if !sendPlan.pinned || canvasCapture == nil { refreshCapture() }
            }
            // The preview can change while the image is being encoded. Use one
            // snapshot for the bytes, coordinates, board and ink description.
            let reviewedCapture = fields.contains(.picture) ? canvasCapture : nil
            var picture: String?
            if let reviewedCapture { picture = try await Tutor.encodedCapture(reviewedCapture.image) }
            try checkSession()
            let original = picture == nil ? controller?.scene : reviewedCapture?.board
            let capture = reviewedCapture?.area
            let recognition = !reviewed.isEmpty && TutorWorkspace.safe(reviewed) ? "圈选识别（请核对）" + reviewed : ""
            let memory = try TutorMemory.load(route.memoryKey)
            let early = useHistory && memory.recall ? thread.recall(question, provider: route.providerID) : ""
            let notes = useMemory ? thread.study(provider: route.providerID, question: question, ink: "", recognized: "") : ""
            let remember = collect && useMemory && memory.enabled && memory.automatic != false
            let practice = TutorMistakeStore.shared
            var summary = ""
            if remember {
                let patterns = try? await practice.patterns(context, provider: route.providerID, since: memory.cleared, includeBoard: searchEnabled)
                try checkSession()
                summary = memory.guidance(patterns ?? [], question: question)
            }
            let contextNotes = [useMemory ? memory.prompt : "", summary, notes].filter { !$0.isEmpty }.joined(separator: "\n")
            try retained.validate(blocks())
            let area = viewport()
            let files = TutorSources.catalog(available, question: question, selected: object, video: nil, visible: area)
            let currentPage = collect && !pinScreenshot && outgoing.pages.isEmpty ? files.last(where: {
                ($0.kind == .pdf || $0.kind == .image) && area?.intersects($0.canvasBounds) == true
            }) : nil
            var catalog = TutorCatalog(files, question: question, visible: viewport(), selectedID: object, adaptive: true)
            catalog.attachmentBytes = outgoing.pages.reduce(picture?.utf8.count ?? 0) { $0 + $1.utf8.count }
            catalog.recognize = imageOCR && !lowPower
            catalog.semantic = semanticSearch && !lowPower
            if outgoing.pages.isEmpty && !files.isEmpty {
                request.status = "正在查看资料"
                try await catalog.prefetch(question: question, current: blocks())
                try checkSession()
            }
            if workspaceSearch && TutorSources.requestedPages(question).isEmpty {
                request.status = "正在查看资料"
                let snippets = try await TutorWorkspace.lookup(question, books: books, current: current, blocks: available,
                    recognize: (localOCR || imageOCR) && !lowPower, limit: 2, semantic: semanticSearch && !lowPower, includeCurrent: false)
                try checkSession()
                try route.check(account)
                catalog.include(snippets)
            }
            let excerpts = catalog.excerpts
            let dispatch: TutorWeb.DispatchCheck = {
                try validate()
                guard excerpts.allSatisfy({ $0.hit(in: library.books) != nil }) else {
                    throw TutorError("资料已改变，请重新提问")
                }
            }
            let attachmentHint = outgoing.pages.isEmpty ? "" : "附件与原页码 · " + outgoing.name.tutorLimit(180)
            let graphContext = !seed.layers.isEmpty && (drawingRequest || chosen == .auto) ? GraphTutor.context(seed) : ""
            let goals = useMemory && memory.enabled ? course.course : ""
            let study = [graphContext, reviewedCapture?.context ?? "", recognition, attachmentHint, goals, useHistory ? early : "", contextNotes]
                .filter { !$0.isEmpty }.joined(separator: "\n").tutorLimit(6000)
            var calls = 0, sentBytes = 0
            var retriedPhotos = false
            var answerFromReads = false
            var retryTools = false
            var rounds = 0
            while true {
                try checkSession()
                try route.check(account)
                guard context == library.workspace, library.current.id == current.id,
                      !workspaceSearch || inspect else { throw CloudFailure.identity }
                rounds += 1
                guard rounds <= 5 else { throw TutorError("资料已读取，请换一个问题或指定其他页。", table: "Assistant") }
                request.status = drawingRequest ? "数学作图" : chosen == .plan ? "正在准备板书" : catalog.reads.isEmpty ? "思考中" : "正在查看资料"
                var first: Int?
                let summarize = collect && (QuestionIntake.problem(question) || selection != nil ||
                    !outgoing.pages.isEmpty || currentPage != nil || !catalog.references.isEmpty)
                var body: TutorJSON = ["question": TutorWeb.offlinePrompt(outgoing.prompt), "language": Tutor.language,
                    "nativeTutor":2, "intent":chosen.rawValue,"interactive":intent.interactive,"collect":summarize,
                    "tutorMode":intent.style.rawValue, "retryTools":retryTools,
                    "history": useHistory ? thread.history(for: route.providerID) : [], "protocol": "chatkit", "threadId": thread.id.uuidString.lowercased(),
                    "pages": outgoing.pages, "canvasActions": true]
                if route.personal != nil, let subject = intent.subject { body["tutorSubject"] = subject }
                if let picture { body["image"] = picture }
                else if !outgoing.pages.isEmpty || !catalog.items.isEmpty || !catalog.excerpts.isEmpty { body["omitCapture"] = true }
                else { body["textOnly"] = true }
                if !study.isEmpty { body["study"] = study }
                if !catalog.items.isEmpty || !catalog.excerpts.isEmpty { body["board"] = catalog.json }
                if answerFromReads { body["answerFromReads"] = true }
                var combined = retained
                let labels = try combined.merge(catalog)
                let citations = combined
                var reply = try await Tutor.stream(account: account, route: route, body: body, webDispatch: dispatch) { progress in
                    if !wantsTool && !progress.tutorTrim.hasPrefix("{") && request.pending?.id == outgoing.id,
                       materials?.unchanged != false,
                       (try? checkSession()) != nil {
                        if first == nil { first = Int((ProcessInfo.processInfo.systemUptime - startTime) * 1000) }
                        let visible = catalog.citedAnswer(TutorFocus.clean(progress), labels: labels)
                        request.citations = citations
                        request.partial = outgoing.joined(visible).tutorLimit(64_000)
                        request.status = "回答中"
                    }
                }
                try checkSession()
                guard request.pending?.id == outgoing.id, context == library.workspace,
                      current.id == library.current.id, !workspaceSearch || inspect else { throw CloudFailure.identity }
                calls += reply.requestCount
                sentBytes += reply.requestBytes
                if !catalog.references.isEmpty { try catalog.check(current: blocks()) }
                if reply.proposal == nil, !answerFromReads, !retriedPhotos, outgoing.pages.isEmpty,
                   TutorSources.requestedPages(question).isEmpty, TutorPhotos.insufficient(reply.answer) {
                    retriedPhotos = true
                    let found = try await catalog.readPhotos(current: blocks(), missingEvidence: true)
                    try checkSession()
                    if found {
                        request.partial = outgoing.previousAnswer
                        request.status = "正在查看资料"
                        continue
                    }
                }
                if drawingRequest && reply.proposal == nil, let local = GraphTutor.literal(question) {
                    reply = try TutorStream.external(text:"",proposal:["kind":"plot_graph","graph":local])
                }
                if wantsTool && reply.proposal == nil && !retryTools && rounds < 5 {
                    retryTools = true
                    request.partial = ""
                    continue
                }
                var answer = reply.answer
                var staged: TutorDraft?
                var output: BoardBlock?
                if let value = reply.proposal {
                    guard !answerFromReads else { throw TutorError("资料已读取，请换一个问题或指定其他页。", table: "Assistant") }
                    // A provider (including plain JSON fallback) may return a tool we did not offer.
                    guard let kind = value["kind"] as? String, chosen.permits(kind) else { throw TutorError() }
                    switch kind {
                    case "plot_graph", "canvas_plan":
                        guard chosen != .explain, let original else { throw TutorError() }
                        let steps: [TutorStep]
                        let isPlot = value["kind"] as? String == "plot_graph"
                        if isPlot, let raw = value["graph"] as? String, chosen != .plan {
                            steps = [TutorStep(action:.graph,target:"new",value:raw)]
                        } else {
                            guard chosen != .graph, let operations = value["operations"] as? [TutorJSON],
                                  (1...24).contains(operations.count) else { throw TutorError() }
                            let bytes = try JSONSerialization.data(withJSONObject:operations)
                            steps = try JSONDecoder().decode([TutorStep].self,from:bytes)
                        }
                        var planner = TutorPlanner(base:original,focus:selection,catalog:catalog,capture:capture,
                            previous:useHistory && searchEnabled ? receipt : nil,
                            source:sourceGraph,alphabet:course.alphabet,accent:course.accent)
                        if catalog.recognize && imageOCR && !lowPower {
                            try await planner.readScans(for:steps)
                            try checkSession()
                            try route.check(account)
                            guard request.pending?.id == outgoing.id, context == library.workspace,
                                  current.id == library.current.id else { throw CloudFailure.identity }
                        }
                        let proposal = try planner.build(id:outgoing.id,steps:steps,seed:seed,revise:isPlot && canReviseGraph)
                        staged = proposal
                        output = proposal.graph
                        var notes = proposal.parts.map(\.note).filter { !$0.isEmpty }
                        if let text = value["answer"] as? String, !text.tutorTrim.isEmpty { notes.insert(text,at:0) }
                        answer = catalog.citedAnswer(notes.joined(separator:"\n"),labels:labels)
                        if answer.isEmpty { answer = output?.title ?? steps.map { $0.action.title }.joined(separator:" · ") }
                    case "search":
                        request.status = "正在检索相关页"
                        try await catalog.searchRequested(value, current: blocks())
                        try checkSession()
                        try catalog.check(current: blocks())
                        request.partial = outgoing.previousAnswer
                        continue
                    case "inspect", "read_pages":
                        request.status = "正在查看资料"
                        let added = try await catalog.inspectBatch([value] + reply.additionalReads, current: blocks())
                        try checkSession()
                        try catalog.check(current: blocks())
                        // A previous group read can already satisfy the entire request.
                        // Finish with the same evidence and no tools, at most once.
                        if !added {
                            if wantsTool && !retryTools { retryTools = true }
                            else if !wantsTool { answerFromReads = true }
                            else { throw TutorError("资料已读取，请换一个问题或指定其他页。", table: "Assistant") }
                        }
                        request.partial = outgoing.previousAnswer
                        continue
                    case "edit":
                        edit = try catalog.edit(value, current: blocks())
                        answer = edit?.summary ?? answer
                    default:
                        if !useHistory && value["kind"] as? String == "previous" { throw TutorError() }
                        let prior = thread.turns.last.flatMap { $0.providerID == route.providerID ? $0 : nil }
                        output = try Tutor.output(value, previous: prior)
                        if reply.proposal?["kind"] as? String == "text" || answer.isEmpty {
                            if let output, output.kind == .text {
                                answer = value["text"] as? String ?? prior?.answer ?? output.text
                            } else { answer = output?.title ?? "" }
                        }
                    }
                }
                try retained.validate(blocks())
                if reply.proposal == nil { answer = catalog.citedAnswer(answer, labels: labels) }
                let marked = selection?.correction(in: answer)
                if selection != nil { answer = TutorFocus.clean(answer) }
                guard !answer.isEmpty else { throw TutorError("回答为空，请重试", table: "Assistant") }
                if reply.proposal == nil {
                    answer = outgoing.joined(answer)
                    guard answer.utf16.count <= 64_000 else { throw TutorError("接口返回的内容过大。", table: "Assistant") }
                }
                var diagram: TutorDiagram?
                if let paths = reply.proposal?["diagram"] as? TutorJSON, output?.kind == .image {
                    diagram = try JSONDecoder().decode(TutorDiagram.self, from: JSONSerialization.data(withJSONObject: paths))
                } else if reply.proposal?["kind"] as? String == "previous" { diagram = thread.turns.last?.diagram }
                var turn = TutorTurn(id: outgoing.id, question: question, answer: answer,
                                     sources: (outgoing.pages.isEmpty ? [] : [outgoing.name]) + citations.references.map(\.label), output: output,
                                     references: citations.references, isEdit: edit != nil, providerID: route.providerID,
                                     snippets: catalog.excerpts, anchor: marked ?? selection?.ink.bounds, diagram: diagram,
                                     sourceFocusID: selection?.id,
                                     elapsedMS: Int((ProcessInfo.processInfo.systemUptime - startTime) * 1000),
                                     firstTextMS: first, requests: calls, inputBytes: sentBytes, excludeFromPractice: !collect)
                turn.toolName = reply.proposal?["kind"] as? String
                if let staged {
                    turn.nativeSteps = staged.parts.map(\.step)
                    progressCount = intent.style == .boardSteps ? 1 : staged.parts.count
                    plan = staged
                    showPreview()
                }
                // A proposal is always a preview. Only the local Add or Apply buttons commit changes.
                finish(turn)
                request.partial = ""
                if collect {
                    do {
                        let reads = QuestionIntake.readImages(catalog.reads, items: catalog.items)
                        let pictures = await QuestionIntake.materials(pages: outgoing.pages, name: outgoing.name,
                            capture: picture, selection: selection != nil, reads: reads, visible: currentPage)
                        try checkSession()
                        guard context == library.workspace, !account.workspaceLocked else { throw CloudFailure.identity }
                        try await practice.intake(turn, in: context, book: current.id, prior: previousID, useMemory: remember,
                                                  pictures: pictures, visible: currentPage)
                        try checkSession()
                        if remember && route.isCurrent(account) && context == library.workspace {
                            var latest = try TutorMemory.load(route.memoryKey)
                            let before = latest
                            latest.learn(question)
                            if latest != before { try latest.save(route.memoryKey) }
                        }
                    } catch is CancellationError {}
                    catch {
                        try checkSession()
                        errorText = error.localizedDescription
                    }
                }
                break
            }
        }
    }
}

private struct TutorPDFReviewEntry: Identifiable {
    let id = UUID()
    let scope: TutorPDFQuestion.Scope
    let files: [BoardBlock]
}

@MainActor private struct TutorPDFLeafReview: View {
    let entry: TutorPDFReviewEntry
    let current: () -> TutorPDFQuestion.Scope?
    let blocks: () -> [BoardBlock]
    let use: (TutorSources.PDFLeafPreview) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: String?
    @State private var page = 1
    @State private var error = ""
    @State private var preview: TutorSources.PDFLeafPreview?
    @State private var loading: Review?
    private struct Review: Identifiable {
        let id = UUID()
        let leaf: TutorSources.PDFLeaf
    }

    private var file: BoardBlock? { entry.files.first { $0.id == selected } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("只发送问题和这一页 PDF，不会写入试卷。", tableName: "TutorSinglePDF")
                    if case .relay(_, let endpoint) = entry.scope.identity.target {
                        Text("本页将发送给：\(endpoint.absoluteString)", tableName: "TutorSinglePDF").font(.caption)
                    }
                    Picker(selection: Binding(get: { selected }, set: { next in
                        selected = next
                        page = 1
                        resetReview()
                    })) {
                        Text("选择画板上的 PDF", tableName: "TutorSinglePDF").tag(String?.none)
                        ForEach(Array(entry.files.enumerated()), id: \.element.id) { index, item in
                            Text(verbatim: String(index + 1) + " · " + TutorSources.displayName(item)).tag(Optional(item.id))
                        }
                    } label: { Text("画板 PDF 文件", tableName: "TutorSinglePDF") }
                    .accessibilityIdentifier("chat-pdf-file")
                    if let file {
                        Stepper(value: Binding(get: { page }, set: { next in
                            page = next
                            resetReview()
                        }), in: 1...max(1, Documents.pageCount(file))) {
                            Text("PDF 第 \(page) 页", tableName: "TutorSinglePDF")
                        }.accessibilityIdentifier("chat-pdf-page")
                        Button {
                            error = ""
                            preview = nil
                            loading = Review(leaf: TutorSources.PDFLeaf(document: file, page: page))
                        } label: { Text("预览此页", tableName: "TutorSinglePDF") }
                        .disabled(loading != nil).accessibilityIdentifier("chat-pdf-preview")
                    }
                    if loading != nil {
                        ProgressView { Text("正在准备单页 PDF 预览", tableName: "TutorSinglePDF") }
                    }
                    if !error.isEmpty { Text(verbatim: error).foregroundStyle(.red) }
                    if let preview, let comma = preview.image.firstIndex(of: ","),
                       let bytes = Data(base64Encoded: String(preview.image[preview.image.index(after: comma)...])),
                       let image = UIImage(data: bytes) {
                        Text(verbatim: preview.leaf.caption).font(.headline)
                        Image(uiImage: image).resizable().scaledToFit().accessibilityLabel(Text(verbatim: preview.leaf.caption))
                        Button {
                            guard stillCurrent(preview.leaf) else {
                                error = String(localized: "选中的 PDF 或问答范围已改变，请重新选页。", table: "TutorSinglePDF")
                                return
                            }
                            use(preview)
                            dismiss()
                        } label: { Text("使用此页", tableName: "TutorSinglePDF") }
                        .accessibilityIdentifier("chat-pdf-use")
                    }
                }.padding()
            }
            .navigationTitle(Text("只问一页 PDF", tableName: "TutorSinglePDF")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
        .task(id: loading?.id) {
            guard let request = loading else { return }
            defer { if loading?.id == request.id { loading = nil } }
            do {
                let exact = try await TutorSources.PDFLeafPreview.prepare(request.leaf) {
                    loading?.id == request.id && stillCurrent(request.leaf)
                }
                guard loading?.id == request.id, !Task.isCancelled else { return }
                preview = exact
            } catch {
                guard loading?.id == request.id, !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
        }
    }

    private func resetReview() { loading = nil; preview = nil; error = "" }

    private func stillCurrent(_ leaf: TutorSources.PDFLeaf) -> Bool {
        current() == entry.scope && selected == leaf.document.id &&
            page == leaf.page && leaf.isCurrent(in: blocks())
    }
}
