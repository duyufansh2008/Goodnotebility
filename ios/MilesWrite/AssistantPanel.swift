import SwiftUI
import PencilKit
import AVFoundation
import PhotosUI
import UniformTypeIdentifiers

struct AssistantPanel: View {
    @ObservedObject var account: CloudAccount
    @ObservedObject var library: Library
    let boardID: String
    let snapshot: () -> UIImage
    let blocks: () -> [BoardBlock]
    let apply: (BoardBlock) -> Void
    @Binding var focus: TutorFocus?
    let inkContext: () -> String
    let insert: (BoardBlock, CGRect?) -> Void
    let addInk: (TutorDiagram, CGRect?) throws -> Void
    let annotate: (BoardBlock, CGRect) throws -> Void
    var summoned = false
    var close: (() -> Void)?
    var search: (() -> Void)?
    var locate: ((String, Int) -> Void)?
    var visible: CGRect?
    var selectedID: String?
    var locateSearch: ((SearchHit) -> Void)? = nil
    @State private var preview: UIImage?
    @State private var photo: PhotosPickerItem?
    @State private var showHistory = false
    @State private var modelSettings = false
    @State private var destination = ""
    @State private var showingPages = false
    @State private var source: BoardBlock?
    @StateObject private var speech = TutorSpeech()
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
    @AppStorage("searchOCRModel") private var ocrModel = SearchModel.temporal
    @AppStorage("lowPower") private var lowPower = false
    @State private var delivery = TutorDelivery()
    @State private var draftID = ""
    @State private var activeWorkspace = ""
    @State private var activeBook: UUID?
    @State private var allowedVideo: BoardBlock?
    @State private var added = Set<UUID>()
    @State private var review: TutorReview?
    @State private var noteProvider: String?
    @State private var noteDraft = ""
    @State private var canvasDescription = ""
    @State private var showCapture = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { showCapture = true } label: {
                    HStack(spacing: 6) {
                        if let preview {
                            Image(uiImage: preview).resizable().scaledToFill().frame(width: 40, height: 30)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        Text(LocalizedStringKey(focus == nil ? "本次画面" : "圈选笔迹")).font(.subheadline).lineLimit(1)
                    }
                }.accessibilityLabel("检查本次画面").disabled(request != nil)
                Spacer(minLength: 0)
                if let search {
                    Button { search() } label: { DeskIcon("search", size: 18).frame(width: 36, height: 44).contentShape(Rectangle()) }
                        .accessibilityIdentifier("chat-search").accessibilityLabel("搜索画板")
                }
                Button {
                    modelSettings = true
                } label: {
                    Image(systemName: "cpu").frame(width: 38, height: 44)
                }.accessibilityLabel("AI 模型").disabled(request != nil)
                historyMenu.disabled(request != nil || !ready)
                Button {
                    if let close { close() } else { dismiss() }
                } label: { DeskIcon("close", size: 18).frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .accessibilityLabel("关闭画布助教").accessibilityIdentifier("chat-close")
            }.padding(.horizontal, 14).padding(.top, 6).foregroundStyle(.primary)
            Divider()
            if focus != nil { focusActions }
            transcript
                .safeAreaInset(edge: .bottom, spacing: 0) { composer }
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
                    DocumentView(block: block).padding().presentationDragIndicator(.visible)
                }
                .sheet(isPresented: $modelSettings, onDismiss: refreshDestination) { TutorModelSettings(account: account) }
                .sheet(isPresented: $showHistory) {
                    TutorHistory(threads: $history, selected: thread.id, boardID: boardID, choose: select)
                }
                .sheet(isPresented: $showingPages) {
                    TutorAttachmentReview(name: fileName, pages: $pages)
                }
                .onChange(of: photo) { _, item in
                    if let item { attachPhoto(item) }
                }
        }
        .deskGlass(radius: 26)
        .sheet(item: $review) { value in
            TutorReviewView(review: value, finish: finishReview).interactiveDismissDisabled()
        }
        .sheet(isPresented: $showCapture) { captureSheet }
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
        .task(id: boardID) {
            ready = false
            cancel()
            history = []
            thread = TutorThread()
            partial = ""
            errorText = ""
            edit = nil
            allowedVideo = nil
            preview = nil
            source = nil
            message = ""
            pages = []
            delivery = TutorDelivery()
            activeWorkspace = library.workspace
            activeBook = library.current.id
            refreshDestination()
            do {
                history = try TutorThread.load(boardID)
                thread = history.first ?? TutorThread()
                draftID = boardID
                if focus == nil, let draft = TutorDraftCache.take(boardID) {
                    message = draft.text
                    fileName = draft.name
                    pages = draft.pages
                }
                ready = true
                refreshCapture()
                if focus != nil { thread = TutorThread() }
                if summoned && !didSummon {
                    didSummon = true
                    thread = TutorThread()
                    send(input: TutorInput(text: String(localized: "请帮我理解当前画布上的内容")))
                }
            } catch { errorText = "无法读取此画板的对话，原记录已保留。" }
        }
        .onChange(of: account.generation) { _, _ in
            cancel()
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
            allowedVideo = nil
            message = ""
            preview = nil
            modelSettings = false
        }
        .onChange(of: inspect) { _, enabled in
            if !enabled { allowedVideo = nil; if delivery.pending != nil { cancel() } }
        }
        .onDisappear {
            cancel()
            let wasFocused = focus != nil
            focus = nil
            speech.stop()
            if !wasFocused, ready, draftID == boardID, activeWorkspace == library.workspace,
               activeBook == library.current.id {
                let draft = TutorInput(text: message, name: fileName, pages: pages)
                TutorDraftCache.put(draft.isEmpty ? delivery.retry : draft, boardID: draftID)
            }
        }
    }

    private func refreshCapture() {
        preview = focus?.image ?? snapshot()
        if let focus {
            canvasDescription = "仅圈选笔迹。" + TutorFocus.describe(focus.ink, within: focus.ink.bounds)
        } else { canvasDescription = inkContext() }
    }

    private var captureSheet: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if let preview { Image(uiImage: preview).resizable().scaledToFit() }
                Text(verbatim: destination).font(.caption).foregroundStyle(.secondary)
                if focus == nil {
                    Button("刷新当前画面") { refreshCapture() }
                } else {
                    Button("切换到整个画面") { focus = nil; refreshCapture() }
                }
            }.padding().navigationTitle("发送画面").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { showCapture = false } }
        }
    }

    private var focusActions: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                Button("讲解") { send(input: TutorInput(text: String(localized: "请逐步讲解圈选内容"))) }
                Button("批改") { send(input: TutorInput(text: String(localized: "逐步检查圈选解答，标出第一处错误并给出订正"))) }
                Button("提示") { send(input: TutorInput(text: String(localized: "只提示下一步，先不揭晓答案"))) }
                Button("练习") { send(input: TutorInput(text: String(localized: "根据圈选内容出一道可交互的练习题"))) }
            }.buttonStyle(.bordered).controlSize(.regular).padding(.horizontal).frame(minHeight: 44)
        }.fixedSize(horizontal: false, vertical: true).disabled(!ready || request != nil)
    }

    private func openNotes(_ value: String) {
        do {
            let route = try TutorRoute(account: account)
            noteDraft = value.tutorLimit(360)
            noteProvider = route.providerID
        } catch { errorText = error.localizedDescription }
    }

    private func finishReview(_ excluded: Set<String>?) {
        guard let pending = review else { return }
        review = nil
        pending.resume.resume(returning: excluded)
    }

    private func refreshDestination() {
        if account.inAccountWorkspace && account.isAdmin { destination = String(localized: "管理员默认模型") }
        else if let profile = try? TutorVault.read(TutorVault.scope(subject: account.subject, personal: account.inAccountWorkspace)) {
            destination = (profile.base.host ?? "") + " · " + profile.assistant
        } else { destination = "" }
    }

    private var historyMenu: some View {
        Menu {
            Button("学习笔记", systemImage: "bookmark") { openNotes("") }
            Toggle("检索工作区资料", isOn: $inspect).disabled(focus != nil)
            Button("开始新对话", systemImage: "square.and.pencil") { select(TutorThread()) }
            Button("浏览历史对话", systemImage: "clock.arrow.circlepath") { showHistory = true }
            if !thread.turns.isEmpty {
                Button("导出对话", systemImage: "square.and.arrow.up") {
                    do { share = TutorShare(url: try thread.export()) }
                    catch { errorText = error.localizedDescription }
                }
            }
        } label: { Text("历史对话").lineLimit(1).font(.subheadline).frame(minHeight: 44) }
    }

    private func select(_ item: TutorThread) {
        speech.stop()
        allowedVideo = nil
        thread = item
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
                        Button {
                            send(input: TutorInput(text: String(localized: "请帮我理解当前画布上的内容")))
                        } label: {
                            Label("讲解当前画面", systemImage: "arrow.up.right")
                                .font(.body.weight(.medium)).frame(minHeight: 44)
                        }.disabled(!ready)
                        if destination.isEmpty {
                            Button("设置 AI 接口和模型") { modelSettings = true }
                        }
                        Text("发送问题会附上当前画面。选择附件时只上传预览，PDF 最多取前两页。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(thread.turns) { turn in
                        Text(verbatim: turn.question).padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 16))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                        citations(turn)
                        if turn.isEdit == true {
                            GroupBox("预览修改") { Text(turn.answer).textSelection(.enabled) }
                        } else { TutorAnswer(text: turn.answer) }
                        if let block = turn.output {
                            if block.kind == .sheet {
                                BlockContent(block: block).frame(height: CGFloat(min(280, block.rows.count * 32)))
                            } else if let bytes = block.data, let image = UIImage(data: bytes) {
                                Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 270)
                            }
                        }
                        actions(turn)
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
                                    Button("放弃") { delivery.retry = nil; errorText = "" }
                                    Button("重试", systemImage: "arrow.clockwise") {
                                        send(input: outgoing)
                                    }.accessibilityIdentifier("chat-retry")
                                }.buttonStyle(.bordered).controlSize(.small)
                            }
                        }.frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    if !partial.isEmpty { Text(verbatim: partial).textSelection(.enabled) }
                    if !status.isEmpty { HStack { ProgressView(); Text(LocalizedStringKey(status)).foregroundStyle(.secondary) } }
                    if let edit {
                        GroupBox("待确认的修改") {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(edit.summary)
                                HStack {
                                    Button("放弃") { self.edit = nil }
                                    Button("应用修改") { accept(edit) }.buttonStyle(.borderedProminent)
                                }
                            }
                        }
                    }
                    if !errorText.isEmpty { Text(errorText).foregroundStyle(.red).font(.callout) }
                    Color.clear.frame(height: 1).id("latest")
                }.padding()
            }
            .onChange(of: delivery.pending?.id) { _, _ in reader.scrollTo("latest") }
            .onChange(of: errorText) { _, _ in reader.scrollTo("latest") }
            .onChange(of: partial) { _, _ in reader.scrollTo("latest") }
            .onChange(of: thread.turns.count, initial: true) { _, _ in reader.scrollTo("latest") }
            .onChange(of: thread.id) { _, _ in reader.scrollTo("latest") }
        }
    }

    @ViewBuilder
    private func citations(_ turn: TutorTurn) -> some View {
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
        ForEach(refs) { ref in
            Button {
                guard var item = blocks().first(where: { $0.id == ref.blockID }),
                      ref.page >= 0, ref.page < Documents.pageCount(item) else {
                    errorText = String(localized: "资料已改变，请重新提问")
                    return
                }
                if let locate { locate(ref.blockID, ref.page) }
                else { item.page = ref.page; item.mode = "single"; source = item }
            } label: { Label(ref.label, systemImage: "arrow.up.right.square").lineLimit(1) }
            .font(.caption).disabled(request != nil)
        }
    }

    private func actions(_ turn: TutorTurn) -> some View {
        let body = TutorAnswer.split(turn.answer).body
        let speaking = speech.current == turn.id
        return HStack(spacing: 8) {
            if turn.isEdit != true {
                Button(LocalizedStringKey(added.contains(turn.id) ? "已加入" : "加入画板"), systemImage: "plus.square.on.square") {
                    do {
                        if let diagram = turn.diagram {
                            try addInk(diagram, turn.anchor)
                            added.insert(turn.id)
                            return
                        }
                        var item = try turn.output ?? Tutor.lessonBlock(turn.answer)
                        item.id = UUID().uuidString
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
                Label(speaking ? String(localized: "停止朗读") : String(localized: "朗读回答"),
                      systemImage: speaking ? "stop.fill" : "speaker.wave.2").labelStyle(.iconOnly)
            }.disabled(body.isEmpty)
            Menu {
                Button("记入学习笔记", systemImage: "bookmark") { openNotes(body) }.disabled(request != nil)
                if let anchor = turn.anchor, turn.isEdit != true, turn.diagram == nil, turn.output?.kind != .sheet {
                    Button("圈注并加入讲解", systemImage: "pencil.and.outline") {
                        do {
                            var block = try turn.output ?? Tutor.lessonBlock(turn.answer)
                            block.id = UUID().uuidString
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
                Button("复制", systemImage: "doc.on.doc") { UIPasteboard.general.string = body }
                Button("再次提问", systemImage: "arrow.uturn.backward") { message = turn.question }.disabled(request != nil)
                ShareLink(item: body) { Label("分享回答", systemImage: "square.and.arrow.up") }
            } label: { Label("更多", systemImage: "ellipsis").labelStyle(.iconOnly).frame(minWidth: 24, minHeight: 20) }
        }.font(.subheadline).buttonStyle(.bordered)
    }

    private func shareWorkbook(_ block: BoardBlock, excel: Bool) {
        do { share = TutorShare(url: try TutorWorkbook.write(block, excel: excel)) }
        catch { errorText = error.localizedDescription }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !destination.isEmpty {
                Text(verbatim: destination).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            if inspect && focus == nil {
                let videos = blocks().filter { $0.kind == .video }
                if !videos.isEmpty {
                    Menu {
                        Button("不发送视频帧") { allowedVideo = nil }
                        ForEach(videos) { video in
                            Button(video.title) { allowedVideo = video }
                        }
                    } label: {
                        Label(allowedVideo?.title ?? String(localized: "仅本次允许截取视频画面（最多两帧）"), systemImage: "film")
                            .font(.caption).lineLimit(1)
                    }.disabled(request != nil)
                }
            }
            if !pages.isEmpty {
                HStack {
                    Button { showingPages = true } label: {
                        Label("\(fileName) · \(pages.count) 页", systemImage: "eye")
                            .font(.caption).lineLimit(1)
                    }
                    Button { pages = []; fileName = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .accessibilityLabel("移除附件")
                }.disabled(request != nil)
            }
            HStack(alignment: .bottom) {
                Menu {
                    Button("选择附件", systemImage: "folder") { picking = true }
                    PhotosPicker(selection: $photo, matching: .images) { Label("从照片选择", systemImage: "photo") }
                    Button("粘贴图片或 PDF", systemImage: "doc.on.clipboard") { paste() }
                } label: { Image(systemName: "paperclip").frame(width: 40, height: 44) }
                .accessibilityLabel("选择附件").disabled(request != nil)
                TextField("询问当前画面", text: $message, axis: .vertical)
                    .lineLimit(1...5).padding(10).background(.background, in: RoundedRectangle(cornerRadius: 18))
                    .accessibilityIdentifier("chat-input")
                    .onChange(of: message) { _, value in
                        if value.utf16.count > 2_000 { message = value.tutorLimit(2_000) }
                    }
                if request != nil {
                    Button { cancel() } label: { Image(systemName: "stop.circle.fill").font(.title).frame(width: 40, height: 44) }
                        .accessibilityLabel("停止").accessibilityIdentifier("chat-stop")
                } else {
                    Button { send() } label: { Image(systemName: "arrow.up.circle.fill").font(.title).frame(width: 40, height: 44) }
                        .accessibilityLabel("发送").accessibilityIdentifier("chat-send").disabled(!ready || (message.tutorTrim.isEmpty && pages.isEmpty))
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
                pages = try Tutor.previews(item)
                fileName = String(localized: "粘贴的 PDF")
            } else if let image = clipboard.image {
                pages = [try Tutor.image(image)]
                fileName = String(localized: "粘贴的图片")
            } else { throw TutorError(String(localized: "剪贴板中没有图片或 PDF。")) }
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
            fileName = String(localized: "照片")
        }
    }

    private func attach(_ url: URL) {
        start("准备附件") {
            let screens = try await Tutor.attachment(url)
            try Task.checkCancellation()
            pages = screens
            fileName = url.lastPathComponent
        }
    }

    private func accept(_ edit: TutorEdit) {
        defer { self.edit = nil }
        guard blocks().contains(edit.original) else {
            errorText = "画板内容已变化，未应用修改。"
            return
        }
        apply(edit.result)
    }

    private func cancel() {
        finishReview(nil)
        taskID = nil
        request?.cancel()
        request = nil
        status = ""
        partial = ""
        if let restored = delivery.cancel(hasDraft: !message.isEmpty || !pages.isEmpty) {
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
                partial = ""
                errorText = error.localizedDescription
            }
        }
    }

    private func send(input: TutorInput? = nil) {
        guard ready, request == nil, activeBook == library.current.id,
              activeWorkspace == library.workspace, draftID == boardID else { return }
        let outgoing = input ?? TutorInput(text: message, name: fileName, pages: pages)
        guard delivery.begin(outgoing) else { return }
        let question = outgoing.question
        let selection = focus
        let searchEnabled = inspect && selection == nil
        let video = searchEnabled ? allowedVideo : nil
        allowedVideo = nil
        partial = ""
        edit = nil
        if input == nil {
            message = ""
            pages = []
            fileName = ""
        }
        let route: TutorRoute
        do { route = try TutorRoute(account: account) }
        catch {
            delivery.fail()
            errorText = error.localizedDescription
            if !account.workspaceLocked { modelSettings = true }
            return
        }
        let context = library.workspace
        let current = library.current
        let books = library.books
        start("正在读取当前画面") {
            // Let the sent message render before encoding the reviewed capture.
            await Task.yield()
            try Task.checkCancellation()
            guard taskID != nil, delivery.pending?.id == outgoing.id else { throw CancellationError() }
            if preview == nil { refreshCapture() }
            guard let capture = preview else { throw TutorError() }
            let picture = try await Tutor.encodedCapture(capture)
            try Task.checkCancellation()
            var recognition = ""
            if let selection, localOCR, !lowPower {
                do {
                    let worker = BoardSearchIndex.shared
                    let chosen = try await worker.prepareForTutor(ocrModel)
                    let text = try await worker.transcript(selection.ink, rect: selection.ink.bounds, model: chosen,
                                                           mode: .mixed, workspace: context).text
                    if !text.isEmpty && TutorWorkspace.safe(text) { recognition = "圈选识别（请核对）" + text.tutorLimit(1600) }
                } catch is CancellationError { throw CancellationError() }
                catch { errorText = String(localized: "本机识别暂不可用，本次仅使用圈选图像。") }
            }
            let study = thread.study(provider: route.providerID, question: question,
                                     ink: canvasDescription, recognized: recognition)
            let available = searchEnabled ? blocks() : []
            let limit = max(0, 2 - outgoing.pages.count)
            let eligible = limit > 0 ? TutorWorkspace.eligible(available, question: question, selected: selectedID, video: video) : []
            var catalog = TutorCatalog(eligible, question: question, visible: visible, selectedID: selectedID)
            catalog.limit = limit
            if searchEnabled && limit > 0 {
                status = "正在查看资料"
                let budget = eligible.isEmpty ? limit : 0
                let snippets = try await TutorWorkspace.lookup(question, books: books, current: current, blocks: available,
                                                               recognize: localOCR && !lowPower, model: ocrModel, limit: budget)
                try Task.checkCancellation()
                try route.check(account)
                if !snippets.isEmpty || !catalog.items.isEmpty {
                    let files = catalog.items
                    let excluded: Set<String>? = await withCheckedContinuation { continuation in
                        review = TutorReview(destination: destination, excerpts: snippets, items: files, resume: continuation)
                    }
                    try Task.checkCancellation()
                    guard delivery.pending?.id == outgoing.id else { throw CancellationError() }
                    guard let excluded else { cancel(); return }
                    catalog = TutorCatalog(files.filter { !excluded.contains($0.id) }, question: question,
                                           visible: visible, selectedID: selectedID)
                    catalog.limit = limit
                    catalog.include(snippets.filter { !excluded.contains($0.id) })
                }
            }
            while true {
                try Task.checkCancellation()
                try route.check(account)
                guard context == library.workspace, library.current.id == current.id,
                      !searchEnabled || inspect,
                      catalog.excerpts.allSatisfy({ $0.hit(in: library.books) != nil }),
                      catalog.items.allSatisfy({ item in blocks().contains(item) }) else { throw CloudFailure.identity }
                status = catalog.reads.isEmpty ? "思考中" : "正在查看资料"
                var body: TutorJSON = ["question": question, "image": picture, "language": Tutor.language,
                    "history": thread.history(for: route.providerID), "protocol": "chatkit", "threadId": thread.id.uuidString.lowercased(),
                    "pages": outgoing.pages, "canvasActions": true]
                if !study.isEmpty { body["study"] = study }
                if !catalog.items.isEmpty || !catalog.excerpts.isEmpty { body["board"] = catalog.json }
                let reply = try await Tutor.stream(account: account, route: route, body: body) { progress in
                    if !Task.isCancelled && delivery.pending?.id == outgoing.id { partial = progress; status = "回答中" }
                }
                try Task.checkCancellation()
                guard delivery.pending?.id == outgoing.id, context == library.workspace,
                      current.id == library.current.id, !searchEnabled || inspect else { throw CloudFailure.identity }
                if !catalog.references.isEmpty { try catalog.check(current: blocks()) }
                var answer = reply.answer
                var output: BoardBlock?
                if let value = reply.proposal {
                    switch value["kind"] as? String {
                    case "inspect":
                        try await catalog.inspectRequested(value, current: blocks(), allowedVideo: video)
                        try catalog.check(current: blocks())
                        continue
                    case "edit":
                        edit = try catalog.edit(value, current: blocks())
                        answer = edit?.summary ?? answer
                    default:
                        let prior = thread.turns.last.flatMap { $0.providerID == route.providerID ? $0 : nil }
                        output = try Tutor.output(value, previous: prior)
                        if reply.proposal?["kind"] as? String == "text" || answer.isEmpty {
                            answer = output?.kind == .text ? (output?.text ?? "") : (output?.title ?? "")
                        }
                    }
                }
                guard !answer.isEmpty else { throw TutorError("回答为空，请重试") }
                var diagram: TutorDiagram?
                if let paths = reply.proposal?["diagram"] as? TutorJSON, output?.kind == .image {
                    diagram = try JSONDecoder().decode(TutorDiagram.self, from: JSONSerialization.data(withJSONObject: paths))
                } else if reply.proposal?["kind"] as? String == "previous" { diagram = thread.turns.last?.diagram }
                let turn = TutorTurn(id: outgoing.id, question: question, answer: answer,
                                     sources: (outgoing.pages.isEmpty ? [] : [outgoing.name]) + catalog.sources, output: output,
                                     references: catalog.references, isEdit: edit != nil, providerID: route.providerID,
                                     snippets: catalog.excerpts, anchor: selection?.ink.bounds, diagram: diagram)
                if let output, reply.proposal?["place"] as? Bool == true, !outgoing.text.tutorTrim.isEmpty {
                    let prior = reply.proposal?["kind"] as? String == "previous" ? thread.turns.last : nil
                    if prior.map({ !added.contains($0.id) }) ?? true {
                        if let diagram { try addInk(diagram, turn.anchor) }
                        else { insert(output, turn.anchor) }
                        if let prior { added.insert(prior.id) }
                    }
                    added.insert(turn.id)
                }
                delivery.complete(outgoing.id)
                thread.turns.append(turn)
                thread.updated = Date()
                history.removeAll { $0.id == thread.id }
                history.insert(thread, at: 0)
                save()
                partial = ""
                break
            }
        }
    }
}

/// Speech is local and opt-in. A completed utterance can arrive after the
/// user has already tapped another answer, so compare the original instance.
private final class TutorSpeech: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var current: UUID?
    private let synthesizer = AVSpeechSynthesizer()
    private var active: AVSpeechUtterance?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func read(_ text: String, id: UUID) {
        stop()
        let utterance = AVSpeechUtterance(string: text)
        let language = Tutor.language == "en" ? "en-US" : (Tutor.language == "zh-Hant" ? "zh-TW" : "zh-CN")
        utterance.voice = AVSpeechSynthesisVoice(language: language)
        active = utterance
        current = id
        synthesizer.speak(utterance)
    }

    func stop() {
        active = nil
        current = nil
        synthesizer.stopSpeaking(at: .immediate)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        completed(utterance)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        completed(utterance)
    }

    private func completed(_ utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in
            if self?.active === utterance {
                self?.active = nil
                self?.current = nil
            }
        }
    }
}

private struct TutorAttachmentReview: View {
    let name: String
    @Binding var pages: [String]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    ForEach(Array(pages.enumerated()), id: \.offset) { index, page in
                        if let separator = page.firstIndex(of: ","),
                           let data = Data(base64Encoded: String(page[page.index(after: separator)...])),
                           let image = UIImage(data: data) {
                            VStack {
                                Image(uiImage: image).resizable().scaledToFit()
                                Button(role: .destructive) {
                                    guard pages.indices.contains(index) else { return }
                                    pages.remove(at: index)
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
    let selected: UUID
    let boardID: String
    let choose: (TutorThread) -> Void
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
                if threads.isEmpty && error.isEmpty {
                    ContentUnavailableView("暂无对话", systemImage: "bubble.left.and.bubble.right")
                } else if !threads.contains(where: { $0.matches(search) }) && error.isEmpty {
                    ContentUnavailableView.search(text: search)
                }
            }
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

struct TutorModelSettings: View {
    @ObservedObject var account: CloudAccount
    @Environment(\.dismiss) private var dismiss
    @State private var scope = ""
    @State private var endpoint = ""
    @State private var secret = ""
    @State private var selectedAssistant = ""
    @State private var selectedNaming = ""
    @State private var models: [String] = []
    @State private var errorText = ""
    @State private var removing = false
    @State private var saved = false
    @State private var originalAddress = ""
    @State private var discovery: Task<Void, Never>?

    private var admin: Bool { account.isAdmin && account.inAccountWorkspace }
    private var currentScope: String {
        TutorVault.scope(subject: account.subject, personal: account.inAccountWorkspace)
    }

    var body: some View {
        NavigationStack {
            Form {
                if admin {
                    Section {
                        Label("管理员默认模型", systemImage: "checkmark.shield")
                        Text("管理员登录后，助教和画板命名自动使用服务器现有模型。密钥不会发送到设备。")
                    }
                } else {
                    connection
                    if !models.isEmpty {
                        Section("选择模型") {
                            modelPicker("助教模型", id: "assistant-model", selection: $selectedAssistant)
                            modelPicker("命名模型", id: "naming-model", selection: $selectedNaming)
                        }
                    }
                    if !errorText.isEmpty {
                        Text(errorText).foregroundStyle(.red).accessibilityIdentifier("model-error")
                    }
                    Section {
                        Button("保存模型配置") { save() }
                            .disabled(discovery != nil || !models.contains(selectedAssistant) || !models.contains(selectedNaming)
                                      || account.workspaceLocked || currentScope != scope)
                            .accessibilityIdentifier("models-save")
                        if saved {
                            Button("移除接口和密钥", role: .destructive) { removing = true }
                        }
                    } footer: {
                        Text("提问和请求 AI 命名时，当前画面、输入内容和所选资料会直接发送到此接口。请使用支持图片输入的模型。")
                    }
                }
            }
            .navigationTitle("AI 模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .confirmationDialog("移除当前空间的接口和密钥？", isPresented: $removing, titleVisibility: .visible) {
                Button("移除", role: .destructive) {
                    guard currentScope == scope, !admin else { return }
                    do { try TutorVault.remove(scope); dismiss() }
                    catch { errorText = error.localizedDescription }
                }
                Button("取消", role: .cancel) {}
            }
        }
        .task {
            guard !admin, !account.workspaceLocked else { return }
            scope = currentScope
            do {
                if let profile = try TutorVault.read(scope) {
                    endpoint = profile.base.absoluteString
                    originalAddress = endpoint
                    saved = true
                    models = Array(Set([profile.assistant, profile.naming])).sorted()
                    selectedAssistant = profile.assistant
                    selectedNaming = profile.naming
                }
            } catch { errorText = error.localizedDescription }
        }
        .onDisappear { discovery?.cancel(); secret = "" }
        .onChange(of: account.generation) { _, _ in discovery?.cancel(); secret = ""; dismiss() }
        .onChange(of: currentScope) { _, _ in discovery?.cancel(); secret = ""; dismiss() }
    }

    private var connection: some View {
        Section {
            TextField("接口地址", text: Binding(get: { endpoint }, set: { newValue in
                guard newValue != endpoint else { return }
                endpoint = newValue
                secret = ""
                clearSelection()
            }))
            .textContentType(.URL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            .accessibilityIdentifier("model-endpoint")
            SecureField(LocalizedStringKey(saved && endpoint == originalAddress ? "已保存密钥，留空沿用" : "API 密钥"),
                        text: Binding(get: { secret }, set: { value in
                secret = value
                clearSelection()
            }))
            .textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
            .accessibilityIdentifier("model-api-key")
            Button(action: discover) {
                if discovery != nil { ProgressView() }
                else { Label("获取模型列表", systemImage: "arrow.clockwise") }
            }
            .disabled(endpoint.tutorTrim.isEmpty || (secret.isEmpty && !(saved && endpoint == originalAddress)))
            .accessibilityIdentifier("models-discover")
        } header: {
            Text("OpenAI 兼容接口")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("填写 HTTPS 接口根地址或版本路径。获取模型列表时只发送密钥，不发送画板。")
                if account.inAccountWorkspace {
                    Text("密钥仅保存在本机钥匙串，按账号隔离，不参与同步。")
                } else {
                    Text("此设备的游客共用同一配置。共享设备上请在使用后移除密钥。")
                }
            }
        }
        .disabled(discovery != nil || account.workspaceLocked || currentScope != scope)
    }

    private func modelPicker(_ title: LocalizedStringKey, id: String, selection: Binding<String>) -> some View {
        Picker(title, selection: selection) {
            Text("请选择").tag("")
            ForEach(models, id: \.self) { id in Text(verbatim: id).tag(id) }
        }.pickerStyle(.navigationLink).accessibilityIdentifier(id)
    }

    private func clearSelection() {
        models.removeAll()
        selectedAssistant = ""
        selectedNaming = ""
        errorText = ""
    }

    private func key() throws -> String {
        guard scope == currentScope, !account.workspaceLocked, !admin else { throw CloudFailure.identity }
        if !secret.isEmpty { return try TutorProvider.credential(secret) }
        guard saved, let profile = try TutorVault.read(scope), profile.base.absoluteString == endpoint
        else { throw TutorError("请输入有效的 API 密钥。") }
        return profile.token
    }

    private func discover() {
        guard discovery == nil else { return }
        errorText = ""
        discovery = Task { @MainActor in
            defer { discovery = nil }
            do {
                let fetched = try await TutorProvider.discover(endpoint: endpoint, key: key())
                try Task.checkCancellation()
                guard currentScope == scope, !admin else { return }
                models = fetched
                if !models.contains(selectedAssistant) { selectedAssistant = "" }
                if !models.contains(selectedNaming) { selectedNaming = "" }
            } catch is CancellationError {}
            catch { errorText = (error as? TutorError)?.localizedDescription ?? String(localized: "无法获取模型列表。") }
        }
    }

    private func save() {
        do {
            guard models.contains(selectedAssistant), models.contains(selectedNaming) else { return }
            let token = try key()
            let previous = try TutorVault.read(scope)
            let id = previous?.base.absoluteString == endpoint && previous?.token == token &&
                previous?.assistant == selectedAssistant ? previous?.id : nil
            let profile = try TutorProfile(endpoint: endpoint, key: token, assistant: selectedAssistant,
                                           naming: selectedNaming, id: id ?? UUID())
            try TutorVault.save(profile, scope: scope)
            secret = ""
            dismiss()
        } catch { errorText = error.localizedDescription }
    }
}

struct TutorInput: Identifiable, Equatable {
    let id = UUID()
    let text: String
    var name = ""
    var pages: [String] = []
    var isEmpty: Bool { text.tutorTrim.isEmpty && pages.isEmpty }
    var question: String { text.tutorTrim.isEmpty ? String(localized: "请总结附件内容") : text.tutorTrim }
}

struct TutorDelivery {
    private(set) var pending: TutorInput?
    var retry: TutorInput?

    mutating func begin(_ input: TutorInput) -> Bool {
        guard !input.isEmpty, pending == nil else { return false }
        pending = input
        retry = nil
        return true
    }

    mutating func complete(_ id: UUID) {
        if pending?.id == id { pending = nil }
    }

    mutating func fail() {
        if let pending { retry = pending }
        pending = nil
    }

    mutating func cancel(hasDraft: Bool) -> TutorInput? {
        if hasDraft { fail(); return nil }
        defer { pending = nil }
        return pending
    }
}

@MainActor
enum TutorDraftCache {
    private static var drafts: [(String, TutorInput)] = []
    static func take(_ boardID: String) -> TutorInput? {
        guard let index = drafts.firstIndex(where: { $0.0 == boardID }) else { return nil }
        return drafts.remove(at: index).1
    }
    static func put(_ draft: TutorInput?, boardID: String) {
        drafts.removeAll { $0.0 == boardID }
        guard let draft, !draft.isEmpty else { return }
        drafts.insert((boardID, draft), at: 0)
        if drafts.count > 4 { drafts.removeLast() }
    }
    static func clear() { drafts.removeAll() }
}
