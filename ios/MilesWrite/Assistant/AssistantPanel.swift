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

/// A previously presented row must not become authority in a new account session.
struct TutorHistoryTicket: Identifiable {
    struct Scope: Equatable {
        let generation: UInt64
        let workspace: String
        let book: UUID
        let board: String
    }
    let id = UUID()
    let scope: Scope
    let displayed: Set<UUID>

    func permits(_ conversation: UUID, in active: Scope?) -> Bool {
        active == scope && displayed.contains(conversation)
    }
}

struct AssistantPanel: View {
    @ObservedObject var account: CloudAccount
    @ObservedObject var library: Library
    let boardID: String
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
    var collapse: (() -> Void)? = nil
    var expand: (() -> Void)? = nil
    var expanded = false
    @State private var plan: TutorDraft?
    @State private var progressCount = 1
    @State private var receipt: TutorReceipt?
    private struct CopyReceipt: Equatable {
        let turnID: UUID
        let event = UUID()
    }
    @State private var copyReceipt: CopyReceipt?
    @State private var course = TutorNotebookStyle()
    @State private var styleSheet = false
    @State private var capturedArea: CGRect?
    @State private var capturedBoard: Board?
    @State private var preview: UIImage?
    @State private var photo: PhotosPickerItem?
    @State private var historyTicket: TutorHistoryTicket?
    @State private var exportedHistoryFile: URL?
    @State private var showLearningTools = false
    @State private var modelSettings = false
    @State private var destination = ""
    @State private var appleSelected = false
    private var providerScope: String { TutorVault.scope(subject: account.subject, personal: account.inAccountWorkspace) }
    private var provider: TutorModelChoice { TutorModelChoice.read(providerScope) }
    @State private var showingPages = false
    @State private var source: BoardBlock?
    @StateObject private var speech = TutorSpeech()
    @StateObject private var dictation = TutorDictation()
    var minimized = false
    var reportIdle: (TutorCanvasShortcutScope?) -> Void = { _ in }
    @State private var didSummon = false

    @Environment(\.dismiss) private var dismiss
    @State private var history: [TutorThread] = []
    @State private var thread = TutorThread()
    @State private var message = ""
    @State private var partial = ""
    @State private var status = ""
    @State private var request: Task<Void, Never>?
    @State private var taskID: UUID?
    @State private var edit: TutorEdit?
    @State private var errorText = ""
    @State private var ready = false
    @State private var picking = false
    @State private var fileName = ""
    @State private var pages: [String] = []
    @State private var share: TutorShare?
    @AppStorage("tutorSearchWorkspace") private var inspect = false
    @AppStorage("localOCR") private var localOCR = false
    @AppStorage("imageOCR") private var imageOCR = false
    @State private var reviewedSelection: UUID?
    @State private var includeReading = false
    @State private var selectionText = ""
    @State private var readingSelection = false
    @AppStorage("lowPower") private var lowPower = false
    @State private var delivery = TutorDelivery()
    @State private var draftID = ""
    @State private var activeWorkspace = ""
    @State private var activeBook: UUID?
    @State private var added = Set<UUID>()
    @State private var noteProvider: String?
    @State private var noteDraft = ""
    @State private var canvasDescription = ""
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
    @State private var attachment: BoardBlock?
    @State private var attachmentNumbers = [Int]()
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
    @State private var interrupted = ""
    @State private var partialCitations = TutorCitationHistory()
    @State private var mediaSeconds: Double?
    @State private var studySession: TutorStudySession?
    @State private var offline = false
    @AppStorage("semanticSearch") private var semanticSearch = false

    private var collapsedIdleScope: TutorCanvasShortcutScope? {
        // Don't scan input, transcripts or the canvas while the panel is expanded.
        guard minimized, ready, !account.workspaceLocked, activeWorkspace == library.workspace,
              activeBook == library.current.id, draftID == boardID else { return nil }
        guard message.isEmpty, pages.isEmpty, fileName.isEmpty, attachment == nil, focus == nil,
              !explicitWeb, !contextRequested, !pinScreenshot, request == nil, taskID == nil,
              delivery.pending == nil, delivery.retry == nil, interrupted.isEmpty, partial.isEmpty,
              edit == nil, plan == nil, !confirmFormula, !dictation.active, speech.current == nil else { return nil }
        guard !picking, share == nil, source == nil, !modelSettings, historyTicket == nil, !showingPages,
              !showCapture, !styleSheet, practiceSheet == nil, handout == nil, studySession == nil,
              !offline, memoryKey == nil, noteProvider == nil, status.isEmpty, errorText.isEmpty else { return nil }
        return .init(generation: account.generation, workspace: library.workspace,
                     book: library.current.id, canvas: library.canvasID)
    }

    private var panel: some View {
        let draft = composerInput
        let sendPlan = makeSendPlan(draft, canvas: false, access: sendAccess)
        return VStack(spacing: 0) {
            header(sendPlan)
            Divider()
            if focus != nil && !appleSelected {
                focusActions
                if localOCR && !textOnly { selectionReview }
            }
            transcript
                .safeAreaInset(edge: .bottom, spacing: 0) { composer(draft, plan: sendPlan) }
                .fileImporter(isPresented: $picking, allowedContentTypes: [.pdf, .image, .plainText, .commaSeparatedText,
                    UTType(filenameExtension: "xlsx") ?? .data, UTType(filenameExtension: "docx") ?? .data,
                    UTType(filenameExtension: "pptx") ?? .data]) { result in
                    switch result {
                    case .success(let url): attach(url)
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
                .sheet(item: $historyTicket, onDismiss: clearHistoryExport) { ticket in
                    TutorHistory(threads: $history, current: thread, boardID: ticket.scope.board,
                                 choose: select, export: { try exportThread($0, ticket: ticket) })
                }
                .sheet(isPresented: $showingPages) {
                    TutorAttachmentReview(name: fileName, pages: $pages, item: attachment, numbers: $attachmentNumbers)
                }
                .onChange(of: photo) { _, item in
                    if let item { attachPhoto(item) }
                }
        }
        .deskGlass(radius: 26)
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
            if !minimized { panel }
        }
        .onChange(of: collapsedIdleScope, initial: true) { _, scope in reportIdle(scope) }
        .onChange(of:minimized) { _,hidden in if hidden { dictation.cancel() } }
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.didEnterBackgroundNotification)) { _ in
            copyReceipt = nil
            dictation.cancel()
        }
        .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.interruptionNotification)) { _ in dictation.cancel() }
        .onChange(of:focus?.id) { _,_ in
            clearPreview()
            pinScreenshot = false
            preview = nil
            capturedArea = nil
            capturedBoard = nil
            canvasDescription = ""
            if showCapture { refreshCapture() }
        }
        .onChange(of:progressCount) { _,_ in showPreview() }
        .sheet(isPresented:$styleSheet) {
            TutorStyle(key:boardID,selection:focus?.ink,style:course) { course = $0 }
        }
        .sheet(isPresented: $showCapture) { captureSheet }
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
                    guard activeWorkspace == library.workspace, draftID == boardID,
                          value.id == thread.id, (try? TutorRoute(account: account).providerID) == provider else { return }
                    thread = value
                    history.removeAll { $0.id == value.id }
                    history.insert(value, at: 0)
                    save()
                }
            }
        }
        .task(id: boardID) { loadConversation() }
        .onReceive(NotificationCenter.default.publisher(for: TutorModelChoice.changed)) { change in
            guard (change.object as? String) == providerScope, (provider == .apple) != appleSelected else { return }
            studySession = nil
            cancel()
            delivery = TutorDelivery()
            interrupted = ""
            refreshDestination()
        }
        .onReceive(NotificationCenter.default.publisher(for: TutorRelayWeb.changed)) { change in
            guard (change.object as? String) == providerScope else { return }
            cancel()
            refreshDestination()
        }
        .onReceive(NotificationCenter.default.publisher(for: TutorPermissions.revoked)) { change in
            guard (change.object as? String) == providerScope else { return }
            explicitWeb = false
            if delivery.pending?.publicLookup != nil || (provider == .custom && request != nil) {
                cancel()
                errorText = String(localized: "已撤回外部 AI 授权。已停止新的发送。", table: "Assistant")
            }
            refreshDestination()
        }
        .onReceive(NotificationCenter.default.publisher(for: TutorRelayWeb.searchGrantChanged)) { change in
            guard (change.object as? String) == providerScope else { return }
            if let outgoing = delivery.pending, outgoing.publicLookup != nil,
               (try? outgoing.checkedLookup(lookupIntent)) == nil { cancel() }
            refreshDestination()
        }
        .onReceive(NotificationCenter.default.publisher(for: TutorRelayWeb.appleChanged)) { change in
            guard (change.object as? String) == providerScope else { return }
            if delivery.pending?.publicLookup != nil { cancel() }
            refreshDestination()
        }
        .onChange(of: library.canvasID) { _, _ in studySession = nil }
        .onChange(of: library.workspace) { _, _ in studySession = nil }
        .onChange(of: account.workspaceLocked) { _, locked in
            if locked {
                studySession = nil
                historyTicket = nil
                clearHistoryExport()
            }
        }
        .onChange(of: account.generation) { _, _ in
            studySession = nil
            cancel()
            explicitWeb = false
            contextRequested = false
            resetTools()
            preview = nil
            canvasDescription = ""
            noteDraft = ""
            focus = nil
            noteProvider = nil
            showCapture = false
            TutorDraftCache.clear()
            delivery = TutorDelivery()
            speech.stop()
            refreshDestination()
            edit = nil
            pages = []
            message = ""
            preview = nil
            modelSettings = false
        }
        .onChange(of: inspect) { _, enabled in
            if !enabled && delivery.pending != nil { cancel() }
        }
        .onDisappear { leaveConversation() }
    }

    private func loadConversation() {
        studySession = nil
        ready = false
        cancel()
        resetTools()
        history = []
        thread = TutorThread()
        partial = ""
        errorText = ""
        edit = nil
        preview = nil
        source = nil
        message = ""
        pages = []
        delivery = TutorDelivery()
        activeWorkspace = library.workspace
        activeBook = library.current.id
        course = TutorNotebookStyle.load(boardID)
        refreshDestination()
        do {
            history = try TutorThread.load(boardID)
            thread = history.first ?? TutorThread()
            draftID = boardID
            if focus == nil, let cached = TutorDraftCache.takeState(boardID) {
                if let draft = cached.draft {
                    message = draft.text
                    fileName = draft.name
                    pages = draft.pages
                    contextRequested = draft.forbidsWebSearch
                }
                delivery.retry = cached.routedRetry
            }
            // drawHierarchy(afterScreenUpdates: true) forces another
            // layout during history restoration. Capture only on demand.
            ready = true
            #if DEBUG && targetEnvironment(simulator)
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
            if focus != nil { thread = TutorThread() }
            if summoned && !didSummon {
                didSummon = true
                thread = TutorThread()
                send(input: TutorInput(text: String(localized: "请帮我理解当前画布上的内容")), canvasRequest: true)
            }
        } catch { errorText = "无法读取此画板的对话，原记录已保留。" }
    }

    private func leaveConversation() {
        dictation.cancel()
        clearPreview()
        cancel()
        let wasFocused = focus != nil
        focus = nil
        speech.stop()
        if !wasFocused, ready, draftID == boardID, activeWorkspace == library.workspace,
           activeBook == library.current.id {
            let composer = TutorInput(text: message, name: fileName, pages: pages)
            let draft = contextRequested ? composer.withoutWebSearch() : composer
            let routedRetry: TutorInput? = delivery.retry?.keepsRetryMode == true ? delivery.retry : nil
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
                let composer = draft.isEmpty && routedRetry == nil ? delivery.retry : draft
                TutorDraftCache.put(composer, boardID: draftID, routedRetry: routedRetry)
            }
        }
    }

    private func resetTools() {
        copyReceipt = nil
        dictation.cancel()
        clearPreview()
        receipt = nil
        course = TutorNotebookStyle()
        styleSheet = false
        capturedBoard = nil
        capturedArea = nil
        memoryKey = nil
        practiceSheet = nil
        handout = nil
        attachment = nil
        attachmentNumbers = []
        historyTicket = nil
        clearHistoryExport()
        showLearningTools = false
        showingPages = false
        interrupted = ""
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

    private func permittedFocusImage(_ focus: TutorFocus) -> UIImage {
        guard focus.includesPaper else { return focus.selectionImage }
        return TutorSources.permitsCanvasCapture(blocks(), in: focus.paperRect) ? focus.image : focus.selectionImage
    }

    private func openCapture() {
        if !pinScreenshot || preview == nil { refreshCapture() }
        showCapture = true
    }

    private func refreshCapture() {
        guard provider != .apple else { preview = nil; capturedArea = nil; capturedBoard = nil; canvasDescription = ""; return }
        if let focus {
            preview = permittedFocusImage(focus)
            canvasDescription = focus.context
        } else if TutorSources.permitsCanvasCapture(blocks(), in: viewport()) {
            preview = snapshot()
            canvasDescription = inkContext()
        } else {
            preview = nil
            canvasDescription = ""
        }
        if preview == nil { canvasDescription = "" }
        capturedArea = preview != nil && focus == nil ? viewport() : nil
        capturedBoard = preview == nil ? nil : controller?.scene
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
                    if !textOnly, let preview {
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
                            Toggle("仅文字", isOn: $textOnly).disabled(!pages.isEmpty)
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
                        contextRequested = false
                        explicitWeb = true
                        showCapture = false
                    }.disabled(!pages.isEmpty || request != nil || !ready)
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
        .disabled(request != nil)
        .task(id: focus?.id) {
            guard let selection = focus, selection.id != reviewedSelection else { return }
            reviewedSelection = selection.id
            selectionText = ""
            includeReading = false
            readingSelection = false
            guard !lowPower, !selection.ink.strokes.isEmpty else { return }
            readingSelection = true
            defer { if reviewedSelection == selection.id { readingSelection = false } }
            let worker = BoardSearchIndex.shared
            if let text = try? await worker.transcribe(selection.ink, rect: selection.ink.bounds, book: library.current),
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
            .disabled(!ready || request != nil)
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
            preview = nil
            canvasDescription = ""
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
        studySession?.id == session.id && ready && request == nil && !account.workspaceLocked && account.generation == session.generation &&
        library.workspace == session.workspace && activeWorkspace == session.workspace &&
        activeBook == session.book && library.current.id == session.book && !library.current.archived &&
        draftID == boardID && studySurface() == session.surface
    }

    private func openStudyPlan() {
        guard ready, request == nil, !account.workspaceLocked, activeWorkspace == library.workspace,
              activeBook == library.current.id, !library.current.archived, draftID == boardID,
              let surface = studySurface(), let area = viewport() else { return }
        let options = TutorStudySource.choices(in: blocks(), visible: area, paper: surface.paper)
        studySession = TutorStudySession(generation: account.generation, workspace: library.workspace,
                                        book: library.current.id, surface: surface, sources: options)
    }

    private func header(_ plan: TutorSendPlan) -> some View {
        let displaysPicture = plan.fields.contains(.picture)
        let isTextScope = !displaysPicture && plan.fields.intersection([.history, .memory, .attachments]).isEmpty
        return HStack(spacing:2) {
            Button(action: openCapture) {
                HStack(spacing:6) {
                    if displaysPicture {
                        if let preview = preview ?? focus?.selectionImage {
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
            .buttonStyle(.plain).disabled(request != nil || !ready)
            .accessibilityHint(Text("查看或调整本次提问的资料范围", tableName: "Assistant"))
            .accessibilityIdentifier("chat-scope-summary")
            Spacer(minLength:0)
            historyMenu.disabled(request != nil || !ready)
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

    private func commit() {
        guard let plan, let controller, activeWorkspace == library.workspace, !account.workspaceLocked,
              activeBook == library.current.id, draftID == boardID, thread.turns.last?.id == plan.id else { return }
        do {
            receipt = try controller.applyTutor(plan,count:progressCount)
            added.insert(plan.id)
            clearPreview()
            if receipt?.parts.contains(where:\.changesOriginal) == true { focus = nil }
            if !pinScreenshot { refreshCapture() }
        } catch { errorText = error.localizedDescription }
    }

    private func undoPlan() {
        guard let controller, let receipt, activeWorkspace == library.workspace,
              activeBook == library.current.id, !account.workspaceLocked else { return }
        do {
            try controller.undoTutor(receipt)
            self.receipt = nil
            clearPreview()
            if !pinScreenshot { refreshCapture() }
        } catch { errorText = error.localizedDescription }
    }

    private var historyMenu: some View {
        Menu {
            Button("新对话", systemImage: "square.and.pencil") { select(TutorThread()) }
            Button("历史对话", systemImage: "clock.arrow.circlepath") {
                guard let scope = historyScope else { return }
                historyTicket = TutorHistoryTicket(scope: scope, displayed: Set(history.map(\.id)).union([thread.id]))
            }
        } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }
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
                        catch { errorText = error.localizedDescription; modelSettings = true }
                    }
                }
                .labelStyle(.titleAndIcon)
                .buttonStyle(TutorShelfRowStyle())
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } label: {
            Label("学习工具与偏好", systemImage: "books.vertical").frame(minHeight: 44)
        }
        .disabled(request != nil || !ready)
    }

    private struct TutorShelfRowStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle()).foregroundStyle(.tint)
                .opacity(configuration.isPressed ? 0.65 : 1)
        }
    }

    private var historyScope: TutorHistoryTicket.Scope? {
        guard ready, request == nil, !account.workspaceLocked, draftID == boardID,
              activeWorkspace == library.workspace, activeBook == library.current.id else { return nil }
        return .init(generation: account.generation, workspace: library.workspace, book: library.current.id, board: boardID)
    }

    private func clearHistoryExport() {
        if let url = exportedHistoryFile { try? FileManager.default.removeItem(at: url) }
        exportedHistoryFile = nil
    }

    private func exportThread(_ id: UUID, ticket: TutorHistoryTicket) throws -> URL {
        guard historyTicket?.id == ticket.id, ticket.permits(id, in: historyScope),
              let item = id == thread.id ? thread : history.first(where: { $0.id == id }),
              !item.turns.isEmpty else { throw CloudFailure.identity }
        clearHistoryExport()
        let url = try item.export()
        exportedHistoryFile = url
        return url
    }

    private func select(_ item: TutorThread) {
        copyReceipt = nil
        clearPreview()
        receipt = nil
        speech.stop()
        dictation.cancel()
        thread = item
        interrupted = ""
        following = true
        delivery = TutorDelivery()
        partial = ""
        errorText = ""
        edit = nil
    }

    private func save() {
        do { try TutorThread.persist(history, boardID: boardID) }
        catch { errorText = "本机对话未能保存，请检查可用空间。" }
    }

    private var transcript: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if thread.turns.isEmpty && request == nil && delivery.retry == nil {
                        if !appleSelected {
                            Button {
                                send(input: TutorInput(text: String(localized: "请帮我理解当前画布上的内容")), canvasRequest: true)
                        } label: {
                            Label("讲解当前画面", systemImage: "arrow.up.right")
                                .font(.body.weight(.medium)).frame(minHeight: 44)
                            }.disabled(!ready)
                        }
                        if !appleSelected && destination.isEmpty {
                            Button("设置 AI 接口和模型") { modelSettings = true }
                        }
                        Text(LocalizedStringKey(appleSelected
                            ? "仅处理本次输入的文字，不读取画布、附件或历史。模型就绪后可离线使用，不会改用云端。"
                            : "直接提问即可。点左上角的提问范围，可以查看或调整这次使用的资料。"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(thread.turns) { turn in
                        Text(verbatim: turn.question).padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 16))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                        citations(turn)
                        if turn.isEdit == true {
                            GroupBox("预览修改") { Text(turn.answer).textSelection(.enabled) }
                        } else if turn.publicEvidence != nil || turn.providerID == "relay-web-v1" {
                            Text(verbatim: turn.answer).textSelection(.enabled)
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
                            }.disabled(request != nil)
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
                    if receipt != nil {
                        Button("撤销助教操作", systemImage: "arrow.uturn.backward", action: undoPlan)
                            .disabled(request != nil)
                    }
                    if let outgoing = delivery.pending ?? delivery.retry {
                        VStack(alignment: .trailing, spacing: 6) {
                            Text(verbatim: outgoing.question).textSelection(.enabled)
                                .padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 16))
                                .accessibilityIdentifier("chat-outgoing")
                            if !outgoing.pages.isEmpty {
                                Label(outgoing.name, systemImage: "paperclip").font(.caption).foregroundStyle(.secondary)
                            }
                            if delivery.retry != nil && request == nil {
                                HStack {
                                    Button("放弃") { delivery.retry = nil; interrupted = ""; errorText = "" }
                                    if canCopyRetryQuestion(outgoing) {
                                        Button(LocalizedStringKey(copyReceipt?.turnID == outgoing.id ? "已复制问题" : "复制问题"),
                                               systemImage: "doc.on.doc") {
                                            guard canCopyRetryQuestion(outgoing) else { return }
                                            UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: outgoing.text]],
                                                                          options: [.localOnly: true])
                                            copyReceipt = CopyReceipt(turnID: outgoing.id)
                                        }
                                    }
                                    Button("重试", systemImage: "arrow.clockwise") {
                                        send(input: outgoing)
                                    }.accessibilityIdentifier("chat-retry")
                                }.buttonStyle(.bordered).controlSize(.small)
                            }
                        }.frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    if !interrupted.isEmpty, let retry = delivery.retry {
                        GroupBox("未完成的回答") {
                            TutorMarkdown(source: interrupted, streaming: true)
                            Button("继续回答") {
                                send(input: retry.continuing(interrupted))
                            }.disabled(request != nil)
                        }
                    }
                    if !partial.isEmpty { TutorMarkdown(source: partial, streaming: true) }
                    if !status.isEmpty {
                        HStack {
                            ProgressView().accessibilityHidden(true)
                            Text(LocalizedStringKey(status)).foregroundStyle(.secondary)
                                .accessibilityIdentifier("chat-progress")
                        }
                    }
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
            .accessibilityIdentifier("chat-transcript")
            .simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { value in
                if value.translation.height > 8 { following = false }
            })
            .overlay(alignment: .bottomTrailing) {
                if !following {
                    Button { following = true; reader.scrollTo("latest") } label: {
                        Image(systemName: "arrow.down.circle.fill").font(.title).symbolRenderingMode(.hierarchical)
                    }.padding(10).accessibilityLabel(Text("查看新内容", tableName: "Assistant"))
                }
            }
            .onChange(of: delivery.pending?.id) { _, next in
                if next != nil { following = true; reader.scrollTo("latest") }
            }
            .onChange(of: errorText) { _, _ in if following { reader.scrollTo("latest") } }
            .onChange(of: partial) { _, _ in if following { reader.scrollTo("latest") } }
            .onChange(of: thread.turns.count, initial: true) { _, _ in if following { reader.scrollTo("latest") } }
            .onChange(of: thread.id) { _, _ in if following { reader.scrollTo("latest") } }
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
                guard activeWorkspace == library.workspace, let hit = excerpt.hit(in: library.books) else {
                    errorText = String(localized: "资料已改变，请重新提问")
                    return
                }
                locateSearch?(hit)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Label(excerpt.label, systemImage: "arrow.up.right.square").lineLimit(1)
                    Text(verbatim: excerpt.text).lineLimit(2).foregroundStyle(.secondary)
                }
            }.font(.caption).disabled(request != nil || locateSearch == nil)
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
            .font(.caption).disabled(request != nil)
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
                }.disabled(added.contains(turn.id) || request != nil)
            }
            Spacer(minLength: 0)
            Button {
                if speaking { speech.stop() }
                else { speech.read(body, id: turn.id) }
            } label: {
                Label(speaking ? String(localized: "停止朗读", table: "Assistant") : String(localized: "朗读回答", table: "Assistant"),
                      systemImage: speaking ? "stop.fill" : "speaker.wave.2").labelStyle(.iconOnly)
            }.disabled(body.isEmpty)
            Menu {
                if turn.isEdit != true {
                    Button("加入错题本", systemImage: "book.closed") {
                        practiceSheet = .save(turn, turn.sourceFocusID == focus?.id ? focus : nil)
                    }.disabled(request != nil)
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
                        guard ready, !account.workspaceLocked, activeWorkspace == library.workspace,
                              activeBook == library.current.id, draftID == boardID else { return }
                        handout = HandoutDraft(turn: turn, board: boardID, book: library.current.id,
                                               workspace: library.workspace, generation: account.generation)
                    }.disabled(request != nil)
                }
                if let ms = turn.elapsedMS, let count = turn.requests {
                    Text("耗时 \(ms) ms · \(count) 次请求")
                    if let first = turn.firstTextMS { Text("首字 \(first) ms") }
                    if let bytes = turn.inputBytes {
                        Text("累计发送 \(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))")
                    }
                }
                Button("记入学习笔记", systemImage: "bookmark") { openNotes(body) }.disabled(request != nil)
                if let anchor = turn.anchor, turn.isEdit != true, turn.diagram == nil, turn.output?.kind != .sheet {
                    Button("圈注并加入讲解", systemImage: "pencil.and.outline") {
                        do {
                            guard ready, !account.workspaceLocked, activeWorkspace == library.workspace,
                                  activeBook == library.current.id, draftID == boardID else { throw CloudFailure.identity }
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
                    }.disabled(added.contains(turn.id) || request != nil)
                }
                if turn.diagram != nil, let block = turn.output {
                    Button("作为图片加入", systemImage: "photo") {
                        var image = block
                        image.id = UUID().uuidString
                        insert(image, turn.anchor)
                    }.disabled(request != nil)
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
                Button("复制", systemImage: "doc.on.doc") { copyAnswer(turn.id) }
                    .disabled(body.isEmpty)
                Button("再次提问", systemImage: "arrow.uturn.backward") { message = turn.question }.disabled(request != nil)
                ShareLink(item: body) { Label("分享回答", systemImage: "square.and.arrow.up") }
            } label: { AnswerMenuLabel(copied: copyReceipt?.turnID == turn.id) }
        }.font(.subheadline).buttonStyle(.bordered)
    }

    private func copyAnswer(_ turnID: UUID) {
        guard ready, !account.workspaceLocked, activeWorkspace == library.workspace,
              activeBook == library.current.id, draftID == boardID,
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
              let frozen = input.frozenPlan else { return false }
        return frozen.identity.permitsLocalQuestionRecovery(in: sendIdentity(sendAccess.target))
    }

    private func sendIdentity(_ target: TutorSendPlan.Target) -> TutorSendPlan.Identity {
        let scope = providerScope
        return .init(workspace: library.workspace, book: library.current.id, thread: thread.id, board: boardID,
                     scope: scope, generation: account.generation, revision: TutorModelChoice.revision(scope),
                     permissionEpoch: TutorPermissions.shared.epoch(scope), target: target)
    }

    private var composerInput: TutorInput {
        let pageList = attachmentNumbers.map { String($0) }.joined(separator: ", ")
        let label = attachmentNumbers.isEmpty ? fileName : fileName + " · " + pageList
        return TutorInput(text: message, name: label, pages: pages)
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
                            selection: focus?.id, selectedObject: selectedID, hasAttachment: attachment != nil,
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

    private func composer(_ draft: TutorInput, plan: TutorSendPlan) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if appleSelected {
                Button(action: openCapture) {
                    Label(LocalizedStringKey(plan.lookup != nil ? "Apple 本机 · 可通过 miles.bar 查询公开资料，仅发送这次输入的文字。" : "Apple 本机 · 只处理文字，不外发"), systemImage: "iphone")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(request != nil)
            } else if !destination.isEmpty, !plan.isBlocked {
                Button(action: openCapture) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("发送给：\(destination)").font(.caption.weight(.semibold))
                        Text("可能包含：\(sharingSummary(plan).joined(separator: " · "))").font(.caption)
                        Text("外发前核对授权", tableName: "Assistant").font(.caption2)
                    }
                    .foregroundStyle(.secondary).multilineTextAlignment(.leading)
                    .frame(minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(request != nil)
                 .accessibilityHint(Text("查看或调整本次提问的资料范围", tableName: "Assistant"))
            }
            if !pages.isEmpty {
                HStack {
                    Button { showingPages = true } label: {
                        Label("\(fileName) · \(pages.count) 页", systemImage: "eye")
                            .font(.caption).lineLimit(1)
                    }
                    Button { pages = []; fileName = ""; attachment = nil; attachmentNumbers = [] } label: { Image(systemName: "xmark.circle.fill") }
                        .accessibilityLabel(Text("移除附件", tableName: "Assistant"))
                }.disabled(request != nil)
            }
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
                Menu {
                    Button("选择附件", systemImage: "folder") { picking = true }
                    PhotosPicker(selection: $photo, matching: .images) { Label("从照片选择", systemImage: "photo") }
                    Button("粘贴图片或 PDF", systemImage: "doc.on.clipboard") { paste() }
                } label: { Image(systemName: "paperclip").frame(width: 40, height: 44) }
                .accessibilityLabel("选择附件").disabled(request != nil || textOnly || appleSelected)
                TextField(LocalizedStringKey(appleSelected || explicitWeb || plan.lookup != nil ? "输入文字问题" : textOnly ? "输入问题" :
                    focus == nil ? "询问笔记或输入问题" : "询问圈选内容"), text: $message, axis: .vertical)
                    .lineLimit(1...5).padding(10).background(.background, in: RoundedRectangle(cornerRadius: 18))
                    .accessibilityIdentifier("chat-input")
                    .onChange(of: message) { _, value in
                        if value.utf16.count > 2_000 { message = value.tutorLimit(2_000) }
                    }
                if let controller, request == nil {
                    Button {
                        if dictation.listening { dictation.finish() }
                        else if !dictation.active {
                            speech.stop()
                            dictation.begin(controller.voice,completion:{ text in
                                message = (message + (message.isEmpty ? "" : " ") + text).tutorLimit(2000)
                            },failed:{ errorText = $0 })
                        }
                    } label: {
                        Image(systemName:dictation.listening ? "stop.fill" : "mic")
                            .foregroundStyle(dictation.listening ? Color.red : Color.accentColor).frame(width:36,height:44)
                    }.disabled(dictation.active && !dictation.listening)
                    .accessibilityLabel(LocalizedStringKey(dictation.listening ? "停止" : "本机语音输入"))
                }
                if request != nil {
                    Button { cancel() } label: { Image(systemName: "stop.circle.fill").font(.title).frame(width: 40, height: 44) }
                        .accessibilityLabel("停止").accessibilityIdentifier("chat-stop")
                } else {
                    Button { send(input: draft, displayed: plan) } label: { Image(systemName: "arrow.up.circle.fill").font(.title).frame(width: 40, height: 44) }
                        .accessibilityLabel("发送").accessibilityIdentifier("chat-send").disabled(dictation.active || !ready || (message.tutorTrim.isEmpty && pages.isEmpty))
                }
            }
        }
        .padding(14)
        .background {
            if #available(iOS 26, *) {
                Color.clear.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26))
            } else {
                RoundedRectangle(cornerRadius: 24).fill(.regularMaterial)
            }
        }
        .padding([.horizontal, .bottom], 8)
    }

    private func paste() {
        let clipboard = UIPasteboard.general
        do {
            if let data = clipboard.data(forPasteboardType: UTType.pdf.identifier) {
                guard data.count <= Documents.maxBytes else { throw DocumentError.large }
                let item = BoardBlock(kind: .pdf, data: data)
                try selectAttachment(item)
                fileName = String(localized: "粘贴的 PDF", table: "Assistant")
            } else if let image = clipboard.image {
                pages = [try Tutor.image(image)]
                attachment = nil; attachmentNumbers = []
                fileName = String(localized: "粘贴的图片")
            } else { throw TutorError(String(localized: "剪贴板中没有图片或 PDF。", table: "Assistant")) }
            errorText = ""
        } catch { errorText = error.localizedDescription }
    }

    private func attachPhoto(_ item: PhotosPickerItem) {
        start("准备附件") {
            defer { photo = nil }
            guard let data = try await item.loadTransferable(type: Data.self), data.count <= Documents.maxBytes,
                  let image = Documents.thumbnail(data, maxPixel: 1200) else { throw DocumentError.invalid }
            try Task.checkCancellation()
            pages = [try Tutor.image(image)]
            attachment = nil; attachmentNumbers = []
            fileName = String(localized: "照片")
        }
    }

    private func attach(_ url: URL) {
        start("准备附件") {
            let item = try await Documents.load(url)
            try Task.checkCancellation()
            try selectAttachment(item)
            fileName = url.lastPathComponent
        }
    }

    private func selectAttachment(_ item: BoardBlock) throws {
        let count = Documents.pageCount(item)
        let chosen = TutorSources.requestedPages(message).filter { $0 > 0 && $0 <= count }
        let numbers = chosen.isEmpty ? [1] : chosen
        pages = try Tutor.previews(item, pages: numbers)
        attachmentNumbers = numbers
        attachment = count > 1 ? item : nil
        if count > 1 { showingPages = true }
    }

    private func accept(_ proposal: UUID, confirmed: Bool) {
        guard activeWorkspace == library.workspace, activeBook == library.current.id,
              !account.workspaceLocked else { return }
        do {
            if let result = try TutorEdit.consume(&edit, proposal: proposal, confirmed: confirmed, current: blocks()) {
                apply(result)
            }
        } catch { errorText = "画板内容已变化，未应用修改。" }
    }

    private func cancel() {
        taskID = nil
        request?.cancel()
        request = nil
        status = ""
        if !partial.isEmpty { interrupted = partial }
        partial = ""
        if let restored = delivery.cancel(hasDraft: !message.isEmpty || !pages.isEmpty || !interrupted.isEmpty) {
            message = restored.text
            pages = restored.pages
            fileName = restored.name
        }
    }

    private func start(_ title: String, action: @escaping @MainActor () async throws -> Void) {
        guard request == nil else { return }
        let id = UUID()
        taskID = id
        status = title
        errorText = ""
        request = Task { @MainActor in
            defer { if taskID == id { request = nil; status = ""; taskID = nil } }
            do { try await action() }
            catch {
                guard taskID == id, !Task.isCancelled else { return }
                delivery.fail()
                if !partial.isEmpty { interrupted = partial }
                partial = ""
                errorText = error.localizedDescription
            }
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
        try Task.checkCancellation()
        guard activeWorkspace == library.workspace, activeBook == library.current.id, draftID == boardID,
              sendIdentity(plan.identity.target) == plan.identity, !contextRequested,
              focus?.id == plan.selection, selectedID == plan.selectedObject, pinScreenshot == plan.pinned,
              delivery.pending?.id == outgoing.id, let intent = try outgoing.checkedLookup(lookupIntent),
              let permit = intent.permit else { throw CloudFailure.identity }
        try TutorPermissions.shared.checkWeb(permit)
    }

    private func send(input: TutorInput? = nil, canvasRequest: Bool = false, displayed: TutorSendPlan? = nil) {
        guard !dictation.active, !account.workspaceLocked else { return }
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
        if let frozen = outgoing.frozenPlan, frozen != current {
            errorText = String(localized: "发送范围已变化。请查看当前范围后再发送。", table: "Assistant")
            return
        }
        let sendPlan = displayed ?? current
        switch sendPlan.mode {
        case .blocked(let reason): errorText = blockedSend(reason)
        case .publicLookup(let intent):
            sendLookup(outgoing, intent: intent, fromComposer: fromComposer, plan: sendPlan)
        case .local:
            sendApple(outgoing, canvas: canvasRequest, fromComposer: fromComposer, proposal: nil, plan: sendPlan)
        case .ordinary:
            sendCustom(outgoing, fromComposer: fromComposer, plan: sendPlan)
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
        guard ready, request == nil, activeBook == library.current.id, activeWorkspace == library.workspace,
              draftID == boardID, !account.workspaceLocked else { return }
        guard TutorRelayWeb.acceptsPlainTurn(draft, canvas: false, selection: focus != nil,
                                             attached: attachment != nil || pinScreenshot || (selectedID != nil && !textOnly)),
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
        guard delivery.begin(sent) else { return }
        if fromComposer { message = "" }
        explicitWeb = false
        partial = ""
        interrupted = ""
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
                    status = "回答中"
                    let reply = try await Tutor.stream(account: account, route: route, body: body, webDispatch: validate) { _ in }
                    return reply.answer
                })
            try validate()
            let turn = TutorTurn(id: sent.id, question: sent.question, answer: response.answer, sources: [], output: nil,
                                 providerID: "relay-web-v1", excludeFromPractice: true, publicEvidence: response.evidence)
            delivery.complete(sent.id)
            thread.turns.append(turn)
            thread.updated = Date()
            history.removeAll { $0.id == thread.id }
            history.insert(thread, at: 0)
            save()
        }
    }

    private func sendWeb(_ draft: TutorInput, intent: TutorLookupIntent, fromComposer: Bool, plan: TutorSendPlan) {
        guard ready, request == nil, activeBook == library.current.id, activeWorkspace == library.workspace,
              draftID == boardID, !account.workspaceLocked else { return }
        guard draft.pages.isEmpty, draft.previousAnswer.isEmpty else {
            errorText = String(localized: "联网查询不发送附件或历史。请移除资料后重试。", table: "Assistant"); return
        }
        let query = intent.query, outgoing = draft.forPublicLookup(intent).frozenForRetry(plan)
        let req: URLRequest
        do { req = try TutorWeb.request(query: query, language: Tutor.language, authenticated: intent.permit?.originalAuthorized == true && account.inAccountWorkspace) }
        catch { errorText = error.localizedDescription; return }
        guard delivery.begin(outgoing) else { return }
        let choice = provider
        let validate: TutorWeb.DispatchCheck = { try checkLookup(outgoing, plan: plan) }
        if fromComposer { message = "" }
        explicitWeb = false
        partial = ""; interrupted = ""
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
                status = "正在整理公开资料"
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
            delivery.complete(outgoing.id)
            thread.turns.append(turn)
            thread.updated = Date()
            history.removeAll { $0.id == thread.id }
            history.insert(thread, at: 0)
            save()
        }
    }

    private func sendApple(_ draft: TutorInput, canvas: Bool, fromComposer: Bool, proposal: TutorLookupIntent?, plan: TutorSendPlan) {
        guard ready, request == nil, activeBook == library.current.id, activeWorkspace == library.workspace,
              draftID == boardID, !account.workspaceLocked else { return }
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
        guard delivery.begin(outgoing) else { return }
        let scope = providerScope, book = library.current.id, generation = account.generation, threadID = thread.id
        let choiceRevision = TutorModelChoice.revision(scope)
        if fromComposer { message = ""; explicitWeb = false }
        partial = ""
        interrupted = ""
        start("正在本机回答") {
            let answer: String
            let evidence: TutorWeb.Result?
            if proposal != nil, let req = lookupRequest {
                guard let runID = taskID else { throw CancellationError() }
                (answer, evidence) = try await OnDeviceTutor.withPublicSearch(
                    draft.question, request: req, session: account.session,
                    onLookup: { searching in status = searching ? "正在查找公开资料" : "正在本机回答" }
                ) {
                    guard taskID == runID else { throw CancellationError() }
                    try checkLookup(outgoing, plan: plan)
                }
            } else {
                answer = try await OnDeviceTutor.askScoped(TutorWeb.offlinePrompt(outgoing.text)) {
                    guard !account.workspaceLocked, generation == account.generation, scope == providerScope,
                          provider == .apple, TutorModelChoice.revision(scope) == choiceRevision,
                          book == library.current.id, thread.id == threadID, draftID == boardID,
                          delivery.pending?.id == outgoing.id else { throw CloudFailure.identity }
                }
                evidence = nil
            }
            try Task.checkCancellation()
            if outgoing.publicLookup != nil { try checkLookup(outgoing, plan: plan) }
            guard !account.workspaceLocked, generation == account.generation, scope == providerScope,
                  provider == .apple, book == library.current.id, thread.id == threadID, draftID == boardID,
                  delivery.pending?.id == outgoing.id else {
                throw CloudFailure.identity
            }
            let turn = TutorTurn(id: outgoing.id, question: outgoing.question, answer: answer,
                                 sources: [], output: nil, providerID: OnDeviceTutor.providerID, excludeFromPractice: true,
                                 publicEvidence: evidence)
            delivery.complete(outgoing.id)
            thread.turns.append(turn)
            thread.updated = Date()
            history.removeAll { $0.id == thread.id }
            history.insert(thread, at: 0)
            save()
        }
    }

    private func sendCustom(_ draft: TutorInput, fromComposer: Bool, plan sendPlan: TutorSendPlan) {
        guard ready, request == nil, activeBook == library.current.id,
              activeWorkspace == library.workspace, draftID == boardID else { return }
        if fromComposer, let item = attachment, !draft.pages.isEmpty {
            let requested = TutorSources.requestedPages(draft.text)
            if !requested.isEmpty && requested != attachmentNumbers {
                let count = Documents.pageCount(item)
                guard requested.allSatisfy({ $0 > 0 && $0 <= count }) else {
                    errorText = String(localized: "指定的页码超出范围，请检查页码。", table: "Assistant")
                    return
                }
                do {
                    pages = try Tutor.previews(item, pages: requested)
                    attachmentNumbers = requested
                    showingPages = true
                    errorText = String(localized: "已按问题更新附件页码，核对后再发送。", table: "Assistant")
                } catch { errorText = error.localizedDescription }
                return
            }
        }
        let fields = sendPlan.fields
        // A retry of an ordinary turn is never reclassified as public.
        let outgoing = draft.withoutWebSearch().frozenForRetry(sendPlan)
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
            if !account.workspaceLocked { modelSettings = true }
            return
        }
        let connected = route.personal.map { TutorSendPlan.Target.relay($0.id, $0.base) } ?? .managed
        guard connected == sendPlan.identity.target, route.scope == sendPlan.identity.scope,
              route.generation == sendPlan.identity.generation else {
            refreshDestination()
            errorText = String(localized: "发送范围已变化。请查看当前范围后再发送。", table: "Assistant")
            return
        }
        guard delivery.begin(outgoing) else { return }
        let question = outgoing.question
        contextRequested = false
        if fromComposer { explicitWeb = false }
        let selection = fields.contains(.picture) ? focus : nil
        clearPreview()
        let reviewed = includeReading && selection?.id == reviewedSelection && fields.contains(.picture) && localOCR
            ? selectionText.tutorTrim.tutorLimit(1600) : ""
        let searchEnabled = fields.contains(.board)
        let workspaceSearch = fields.contains(.workspace)
        let useHistory = fields.contains(.history)
        let useMemory = fields.contains(.memory)
        let object = sendPlan.selectedObject
        interrupted = ""
        let retained = outgoing.previousAnswer.isEmpty ? TutorCitationHistory() : partialCitations
        partialCitations = retained
        partial = outgoing.previousAnswer
        if fromComposer {
            message = ""
            pages = []
            fileName = ""
            attachment = nil
            attachmentNumbers = []
        }
        let context = library.workspace
        let current = library.current
        let books = library.books
        let startTime = ProcessInfo.processInfo.systemUptime
        let previousGraph = useHistory ? thread.turns.last.flatMap {
            $0.providerID == route.providerID ? $0.output?.mathGraph : nil
        } : nil
        let selected = searchEnabled ? blocks().first { $0.id == object && $0.mathGraph != nil } : nil
        let applied = useHistory && searchEnabled ? receipt?.parts.flatMap(\.objects).last { $0.mathGraph != nil } : nil
        let liveGraph = applied.flatMap { item in blocks().first { $0 == item && item.id == thread.turns.last?.output?.id } }
        let sourceGraph = selected ?? liveGraph
        let intent = TutorIntent(question,continuing:previousGraph != nil || sourceGraph != nil)
        let chosen: TutorIntent.Route = outgoing.previousAnswer.isEmpty ? intent.route : .explain
        let drawingRequest = chosen == .graph
        let wantsTool = drawingRequest || chosen == .plan
        let seed = sourceGraph?.mathGraph ?? previousGraph ?? MathGraph()
        let canReviseGraph = sourceGraph != nil && !["新画","另画","另外画","新图","另一张","another graph","new graph"]
            .contains(where:{ question.lowercased().contains($0) })
        let collect = includePractice && !drawingRequest && QuestionIntake.enabled(context)
        let previousID = thread.turns.last.flatMap { $0.providerID == route.providerID ? $0.id : nil }
        let validate: TutorWeb.DispatchCheck = {
            try route.check(account)
            guard sendIdentity(sendPlan.identity.target) == sendPlan.identity,
                  delivery.pending?.id == outgoing.id, activeWorkspace == library.workspace,
                  activeBook == library.current.id, draftID == boardID,
                  focus?.id == sendPlan.selection, selectedID == object,
                  !workspaceSearch || inspect else { throw CloudFailure.identity }
        }
        start("正在读取当前画面") {
            // Let the sent message render before encoding the reviewed capture.
            await Task.yield()
            try Task.checkCancellation()
            try validate()
            if collect && selection == nil && outgoing.pages.isEmpty {
                let draft = TutorTurn(id: outgoing.id, question: question, answer: "", sources: [], output: nil)
                do { try await TutorMistakeStore.shared.pending(draft, in: context, book: current.id, prior: previousID) }
                catch is CancellationError { throw CancellationError() }
                catch { errorText = error.localizedDescription }
            }
            var picture: String?
            if fields.contains(.picture) {
                if !sendPlan.pinned || preview == nil { refreshCapture() }
                // A capture blocked by PDF permissions leaves a valid text question.
                if let capture = preview { picture = try await Tutor.encodedCapture(capture) }
            }
            try Task.checkCancellation()
            let original = picture == nil ? controller?.scene : capturedBoard
            let capture = picture == nil ? nil : capturedArea
            let recognition = !reviewed.isEmpty && TutorWorkspace.safe(reviewed) ? "圈选识别（请核对）" + reviewed : ""
            let memory = try TutorMemory.load(route.memoryKey)
            let early = useHistory && memory.recall ? thread.recall(question, provider: route.providerID) : ""
            let notes = useMemory ? thread.study(provider: route.providerID, question: question, ink: "", recognized: "") : ""
            let remember = collect && useMemory && memory.enabled && memory.automatic != false
            let practice = TutorMistakeStore.shared
            var summary = ""
            if remember {
                let patterns = try? await practice.patterns(context, provider: route.providerID, since: memory.cleared, includeBoard: searchEnabled)
                summary = memory.guidance(patterns ?? [], question: question)
            }
            let contextNotes = [useMemory ? memory.prompt : "", summary, notes].filter { !$0.isEmpty }.joined(separator: "\n")
            try retained.validate(blocks())
            let available = searchEnabled ? blocks() : []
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
                status = "正在查看资料"
                try await catalog.prefetch(question: question, current: blocks())
            }
            if workspaceSearch && TutorSources.requestedPages(question).isEmpty {
                status = "正在查看资料"
                let snippets = try await TutorWorkspace.lookup(question, books: books, current: current, blocks: available,
                    recognize: (localOCR || imageOCR) && !lowPower, limit: 2, semantic: semanticSearch && !lowPower, includeCurrent: false)
                try Task.checkCancellation()
                try route.check(account)
                catalog.include(snippets)
            }
            let attachmentHint = outgoing.pages.isEmpty ? "" : "附件与原页码 · " + outgoing.name.tutorLimit(180)
            let graphContext = !seed.layers.isEmpty && (drawingRequest || chosen == .auto) ? GraphTutor.context(seed) : ""
            let goals = useMemory && memory.enabled ? course.course : ""
            let study = [graphContext, picture == nil ? "" : canvasDescription, recognition, attachmentHint, goals, useHistory ? early : "", contextNotes]
                .filter { !$0.isEmpty }.joined(separator: "\n").tutorLimit(6000)
            var calls = 0, sentBytes = 0
            var retriedPhotos = false
            var answerFromReads = false
            var retryTools = false
            var rounds = 0
            while true {
                try Task.checkCancellation()
                try route.check(account)
                guard context == library.workspace, library.current.id == current.id,
                      !workspaceSearch || inspect,
                      catalog.excerpts.allSatisfy({ $0.hit(in: library.books) != nil }),
                      catalog.isCurrent(blocks()) else { throw CloudFailure.identity }
                rounds += 1
                guard rounds <= 5 else { throw TutorError("资料已读取，请换一个问题或指定其他页。", table: "Assistant") }
                status = drawingRequest ? "数学作图" : chosen == .plan ? "正在准备板书" : catalog.reads.isEmpty ? "思考中" : "正在查看资料"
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
                var reply = try await Tutor.stream(account: account, route: route, body: body, webDispatch: validate) { progress in
                    if !wantsTool && !progress.tutorTrim.hasPrefix("{") && !Task.isCancelled && delivery.pending?.id == outgoing.id {
                        if first == nil { first = Int((ProcessInfo.processInfo.systemUptime - startTime) * 1000) }
                        let visible = catalog.citedAnswer(TutorFocus.clean(progress), labels: labels)
                        partialCitations = citations
                        partial = outgoing.joined(visible).tutorLimit(64_000)
                        status = "回答中"
                    }
                }
                try Task.checkCancellation()
                guard delivery.pending?.id == outgoing.id, context == library.workspace,
                      current.id == library.current.id, !workspaceSearch || inspect else { throw CloudFailure.identity }
                calls += reply.requestCount
                sentBytes += reply.requestBytes
                if !catalog.references.isEmpty { try catalog.check(current: blocks()) }
                if reply.proposal == nil, !answerFromReads, !retriedPhotos, outgoing.pages.isEmpty,
                   TutorSources.requestedPages(question).isEmpty, TutorPhotos.insufficient(reply.answer) {
                    retriedPhotos = true
                    if try await catalog.readPhotos(current: blocks(), missingEvidence: true) {
                        partial = outgoing.previousAnswer
                        status = "正在查看资料"
                        continue
                    }
                }
                if drawingRequest && reply.proposal == nil, let local = GraphTutor.literal(question) {
                    reply = try TutorStream.external(text:"",proposal:["kind":"plot_graph","graph":local])
                }
                if wantsTool && reply.proposal == nil && !retryTools && rounds < 5 {
                    retryTools = true
                    partial = ""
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
                            try Task.checkCancellation()
                            try route.check(account)
                            guard delivery.pending?.id == outgoing.id, context == library.workspace,
                                  current.id == library.current.id, catalog.isCurrent(blocks()) else { throw CloudFailure.identity }
                        }
                        let proposal = try planner.build(id:outgoing.id,steps:steps,seed:seed,revise:isPlot && canReviseGraph)
                        staged = proposal
                        output = proposal.graph
                        var notes = proposal.parts.map(\.note).filter { !$0.isEmpty }
                        if let text = value["answer"] as? String, !text.tutorTrim.isEmpty { notes.insert(text,at:0) }
                        answer = catalog.citedAnswer(notes.joined(separator:"\n"),labels:labels)
                        if answer.isEmpty { answer = output?.title ?? steps.map { $0.action.title }.joined(separator:" · ") }
                    case "search":
                        status = "正在检索相关页"
                        try await catalog.searchRequested(value, current: blocks())
                        try catalog.check(current: blocks())
                        partial = outgoing.previousAnswer
                        continue
                    case "inspect", "read_pages":
                        status = "正在查看资料"
                        let added = try await catalog.inspectBatch([value] + reply.additionalReads, current: blocks())
                        try catalog.check(current: blocks())
                        // A previous group read can already satisfy the entire request.
                        // Finish with the same evidence and no tools, at most once.
                        if !added {
                            if wantsTool && !retryTools { retryTools = true }
                            else if !wantsTool { answerFromReads = true }
                            else { throw TutorError("资料已读取，请换一个问题或指定其他页。", table: "Assistant") }
                        }
                        partial = outgoing.previousAnswer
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
                delivery.complete(outgoing.id)
                thread.turns.append(turn)
                thread.updated = Date()
                history.removeAll { $0.id == thread.id }
                history.insert(thread, at: 0)
                save()
                partial = ""
                if collect {
                    do {
                        let reads = QuestionIntake.readImages(catalog.reads, items: catalog.items)
                        let pictures = await QuestionIntake.materials(pages: outgoing.pages, name: outgoing.name,
                            capture: picture, selection: selection != nil, reads: reads, visible: currentPage)
                        try Task.checkCancellation()
                        guard context == library.workspace, !account.workspaceLocked else { throw CloudFailure.identity }
                        try await practice.intake(turn, in: context, book: current.id, prior: previousID, useMemory: remember,
                                                  pictures: pictures, visible: currentPage)
                        if remember && route.isCurrent(account) && context == library.workspace {
                            var latest = try TutorMemory.load(route.memoryKey)
                            let before = latest
                            latest.learn(question)
                            if latest != before { try latest.save(route.memoryKey) }
                        }
                    } catch is CancellationError {}
                    catch { errorText = error.localizedDescription }
                }
                break
            }
        }
    }
}

/// Speech is local and opt-in. Only the view's actor owns playback and UI state.
@MainActor
private final class TutorSpeech: ObservableObject {
    private struct Playback {
        let token: UUID
        let utterance: AVSpeechUtterance
        // The synthesizer's delegate reference is weak.
        let delegate: TutorSpeechDelegate
    }

    @Published private(set) var current: UUID?
    private var synthesizer: AVSpeechSynthesizer?
    private var active: Playback?

    func read(_ text: String, id: UUID) {
        stop()
        let voice = synthesizer ?? AVSpeechSynthesizer()
        synthesizer = voice
        let utterance = AVSpeechUtterance(string: text)
        let language = Tutor.language == "en" ? "en-US" : (Tutor.language == "zh-Hant" ? "zh-TW" : "zh-CN")
        utterance.voice = AVSpeechSynthesisVoice(language: language)
        let token = UUID()
        let delegate = TutorSpeechDelegate(utterance: ObjectIdentifier(utterance)) { [weak self] in
            self?.completed(token)
        }
        active = Playback(token: token, utterance: utterance, delegate: delegate)
        voice.delegate = delegate
        current = id
        voice.speak(utterance)
    }

    func stop() {
        resetPlayback()
        synthesizer?.stopSpeaking(at: .immediate)
    }

    private func completed(_ token: UUID) {
        // A callback queued before a stop/restart must not clear the new utterance,
        // even when the user starts reading the very same answer again.
        guard active?.token == token else { return }
        resetPlayback()
    }

    private func resetPlayback() {
        synthesizer?.delegate = nil
        active = nil
        current = nil
    }
}

/// AVFoundation can call its Sendable delegate off the main actor. The
/// callback checks identity where the utterance is alive, then sends only the
/// immutable completion closure. It never transfers an AVFoundation object.
private final class TutorSpeechDelegate: NSObject, AVSpeechSynthesizerDelegate {
    private let utterance: ObjectIdentifier
    private let completion: @MainActor @Sendable () -> Void

    init(utterance: ObjectIdentifier, completion: @escaping @MainActor @Sendable () -> Void) {
        self.utterance = utterance
        self.completion = completion
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        completed(utterance)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        completed(utterance)
    }

    private func completed(_ utterance: AVSpeechUtterance) {
        guard ObjectIdentifier(utterance) == self.utterance else { return }
        Task { @MainActor [completion] in completion() }
    }
}

private struct TutorAttachmentReview: View {
    let name: String
    @Binding var pages: [String]
    let item: BoardBlock?
    @Binding var numbers: [Int]
    @State private var selection = ""
    @State private var error = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    if let item {
                        let total = Documents.pageCount(item)
                        Text("共 \(total) 页，输入要附加的页码").font(.headline)
                        HStack {
                            TextField("页码，例如 5, 32", text: $selection)
                                .textFieldStyle(.roundedBorder).keyboardType(.numbersAndPunctuation)
                            Button("预览") {
                                let parts = selection.split(whereSeparator: { ",，、 ".contains($0) })
                                let selected = parts.compactMap { Int($0) }
                                guard !parts.isEmpty, Set(selected).count == parts.count,
                                      selected.allSatisfy({ (1...total).contains($0) }) else {
                                    error = String(localized: "请检查页码", table: "Assistant")
                                    return
                                }
                                do {
                                    pages = try Tutor.previews(item, pages: selected)
                                    numbers = selected
                                    error = ""
                                } catch { self.error = error.localizedDescription }
                            }
                        }.onAppear { selection = numbers.map { String($0) }.joined(separator: ", ") }
                        if !error.isEmpty { Text(verbatim: error).foregroundStyle(.red) }
                    }
                    ForEach(Array(pages.enumerated()), id: \.offset) { index, page in
                        if let separator = page.firstIndex(of: ","),
                           let data = Data(base64Encoded: String(page[page.index(after: separator)...])),
                           let image = UIImage(data: data) {
                            VStack {
                                Image(uiImage: image).resizable().scaledToFit()
                                Button(role: .destructive) {
                                    guard pages.indices.contains(index) else { return }
                                    pages.remove(at: index)
                                    if numbers.indices.contains(index) { numbers.remove(at: index) }
                                    if pages.isEmpty { dismiss() }
                                } label: { Label("移除此页", systemImage: "minus.circle") }
                            }
                        }
                    }
                }.padding()
            }
            .navigationTitle(name).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}

private struct TutorHistory: View {
    @Binding var threads: [TutorThread]
    let current: TutorThread
    private var selected: UUID { current.id }
    let boardID: String
    let choose: (TutorThread) -> Void
    let export: (UUID) throws -> URL
    @State private var share: TutorShare?
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var renaming: TutorThread?
    @State private var deleting: TutorThread?
    @State private var title = ""
    @State private var error = ""

    var body: some View {
        NavigationStack {
            List {
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
                if !current.turns.isEmpty && !threads.contains(where: { $0.id == current.id }) {
                    Button("导出当前对话", systemImage: "square.and.arrow.up") { shareConversation(current.id) }
                }
                ForEach(threads.filter { $0.matches(search) }) { item in
                    HStack {
                        Button {
                            choose(item)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    if selected == item.id {
                                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                                    }
                                    Text(item.title).font(.headline).lineLimit(2)
                                }
                                Text(item.turns.last?.answer ?? "").lineLimit(2)
                                    .font(.subheadline).foregroundStyle(.secondary)
                                if let date = item.updated {
                                    Text(date, format: .dateTime.year().month().day().hour().minute())
                                        .font(.caption).foregroundStyle(.tertiary)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Menu {
                            Button("导出对话", systemImage: "square.and.arrow.up") { shareConversation(item.id) }
                                .disabled(item.turns.isEmpty)
                            Button("重命名", systemImage: "pencil") {
                                title = item.title
                                renaming = item
                            }
                            Button("删除对话", systemImage: "trash", role: .destructive) { deleting = item }
                        } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }
                        .accessibilityLabel("更多")
                    }
                    .swipeActions {
                        Button("删除对话", role: .destructive) { deleting = item }
                    }
                }
            }
            .overlay {
                if threads.isEmpty && current.turns.isEmpty && error.isEmpty {
                    ContentUnavailableView("暂无对话", systemImage: "bubble.left.and.bubble.right")
                } else if !threads.isEmpty && !threads.contains(where: { $0.matches(search) }) && error.isEmpty {
                    ContentUnavailableView.search(text: search)
                }
            }
            .sheet(item: $share) { item in TutorShareSheet(url: item.url) }
            .searchable(text: $search, prompt: "搜索提问、回答或资料")
            .navigationTitle("历史对话").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .alert("重命名", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("对话名称", text: $title)
                Button("取消", role: .cancel) {}
                Button("保存") {
                    guard let item = renaming, let index = threads.firstIndex(where: { $0.id == item.id }) else { return }
                    var next = threads
                    next[index].customTitle = title.tutorTrim.tutorLimit(80)
                    if persist(next), selected == item.id { choose(next[index]) }
                }.disabled(title.tutorTrim.isEmpty)
            }
            .confirmationDialog("删除这段对话？", isPresented: Binding(get: { deleting != nil },
                set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { item in
                Button("删除对话", role: .destructive) {
                    if persist(threads.filter { $0.id != item.id }), selected == item.id { choose(TutorThread()) }
                }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private func shareConversation(_ id: UUID) {
        do { share = TutorShare(url: try export(id)) }
        catch { self.error = error.localizedDescription }
    }

    private func persist(_ next: [TutorThread]) -> Bool {
        do {
            try TutorThread.persist(next, boardID: boardID)
            threads = next
            error = ""
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }
}
