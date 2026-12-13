import SwiftUI
import UniformTypeIdentifiers

struct AssistantPanel: View {
    let session: URLSession
    let boardID: String
    let snapshot: () -> UIImage
    let blocks: () -> [BoardBlock]
    let apply: (BoardBlock) -> Void
    var summoned = false
    var close: (() -> Void)?
    var search: (() -> Void)?
    @State private var preview: UIImage?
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
    @State private var inspect = false
    @State private var added = Set<UUID>()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { preview = snapshot() } label: {
                    HStack(spacing: 6) {
                        if let preview {
                            Image(uiImage: preview).resizable().scaledToFill().frame(width: 40, height: 30)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        Text("本次画面").font(.subheadline).lineLimit(1)
                    }
                }.accessibilityLabel("刷新当前画面").disabled(request != nil)
                Spacer(minLength: 0)
                if let search {
                    Button { search() } label: { DeskIcon("search", size: 18).frame(width: 36, height: 44).contentShape(Rectangle()) }
                        .accessibilityIdentifier("chat-search").accessibilityLabel("搜索画板")
                }
                historyMenu.disabled(request != nil || !ready)
                Button {
                    if let close { close() } else { dismiss() }
                } label: { DeskIcon("close", size: 18).frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .accessibilityLabel("关闭画布助教").accessibilityIdentifier("chat-close")
            }.padding(.horizontal, 14).padding(.top, 6).foregroundStyle(.primary)
            Divider()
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
        }
        .deskGlass(radius: 26)
        .task(id: boardID) {
            do {
                history = try TutorThread.load(boardID)
                thread = history.first ?? TutorThread()
                ready = true
                preview = snapshot()
                if summoned && !didSummon {
                    didSummon = true
                    thread = TutorThread()
                    message = String(localized: "请帮我理解当前画布上的内容")
                    send()
                }
            } catch { errorText = "无法读取此画板的对话，原记录已保留。" }
        }
        .onDisappear { cancel() }
    }

    private var historyMenu: some View {
        Menu {
            Button("开始新对话", systemImage: "square.and.pencil") { select(TutorThread()) }
            if !history.isEmpty {
                Section("本机历史") {
                    ForEach(history) { item in Button(item.title) { select(item) } }
                }
                Button("删除这段对话", systemImage: "trash", role: .destructive) {
                    history.removeAll { $0.id == thread.id }
                    select(history.first ?? TutorThread())
                    save()
                }
            }
        } label: { Text("历史对话").lineLimit(1).font(.subheadline).frame(minHeight: 44) }
    }

    private func select(_ item: TutorThread) {
        thread = item
        message = ""
        partial = ""
        errorText = ""
        pages = []
        fileName = ""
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
                    if thread.turns.isEmpty && request == nil {
                        Button {
                            message = String(localized: "请帮我理解当前画布上的内容")
                            send()
                        } label: {
                            Label("讲解当前画面", systemImage: "arrow.up.right")
                                .font(.body.weight(.medium)).frame(minHeight: 44)
                        }.disabled(!ready)
                        Text("发送问题会附上当前画面。选择附件时只上传预览，PDF 最多取前两页。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(thread.turns) { turn in
                        Text(turn.question).padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 16))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                        if !turn.sources.isEmpty {
                            Label(turn.sources.joined(separator: "、"), systemImage: "doc.text").font(.caption).foregroundStyle(.secondary)
                        }
                        TutorAnswer(text: turn.answer)
                        if let block = turn.output {
                            if block.kind == .sheet {
                                BlockContent(block: block).frame(height: CGFloat(min(280, block.rows.count * 32)))
                            } else if let bytes = block.data, let image = UIImage(data: bytes) {
                                Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 270)
                            }
                        }
                        actions(turn)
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
            .onChange(of: partial) { _, _ in reader.scrollTo("latest") }
            .onChange(of: thread.turns.count, initial: true) { _, _ in reader.scrollTo("latest") }
            .onChange(of: thread.id) { _, _ in reader.scrollTo("latest") }
        }
    }

    private func actions(_ turn: TutorTurn) -> some View {
        HStack {
            Button(LocalizedStringKey(added.contains(turn.id) ? "已加入" : "加入画板"), systemImage: "plus.square.on.square") {
                do {
                    var item = try turn.output ?? Tutor.textBlock(TutorAnswer.split(turn.answer).body)
                    item.id = UUID().uuidString
                    apply(item)
                    added.insert(turn.id)
                } catch { errorText = error.localizedDescription }
            }.disabled(added.contains(turn.id))
            if let block = turn.output, block.kind == .sheet {
                Button("Excel", systemImage: "square.and.arrow.up") {
                    do { share = TutorShare(url: try TutorWorkbook.write(block, excel: true)) }
                    catch { errorText = error.localizedDescription }
                }
            }
            Spacer()
            Button { UIPasteboard.general.string = turn.answer } label: { Label("复制", systemImage: "doc.on.doc").labelStyle(.iconOnly) }
            Button { message = turn.question } label: { Label("再次提问", systemImage: "arrow.uturn.backward").labelStyle(.iconOnly) }
        }.font(.subheadline).buttonStyle(.bordered)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("允许助教检索此画板中的资料", isOn: $inspect)
                .font(.footnote).disabled(request != nil)
            if inspect {
                Text("会发送资料目录，按需读取最多两处内容。修改现有资料前会请你确认。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !pages.isEmpty {
                Button { pages = []; fileName = "" } label: {
                    Label("\(fileName) · \(pages.count) 页", systemImage: "xmark.circle.fill")
                        .font(.caption).lineLimit(1)
                }.disabled(request != nil)
            }
            HStack(alignment: .bottom) {
                Menu {
                    Button("选择附件", systemImage: "folder") { picking = true }
                    Button("粘贴图片或 PDF", systemImage: "doc.on.clipboard") { paste() }
                } label: { Image(systemName: "paperclip").frame(width: 40, height: 44) }
                .accessibilityLabel("选择附件").disabled(request != nil)
                TextField("询问当前画面", text: $message, axis: .vertical)
                    .lineLimit(1...5).padding(10).background(.background, in: RoundedRectangle(cornerRadius: 18))
                    .disabled(request != nil).onChange(of: message) { _, value in
                        if value.utf16.count > 2_000 { message = value.tutorLimit(2_000) }
                    }
                if request != nil {
                    Button { cancel() } label: { Image(systemName: "stop.circle.fill").font(.title).frame(width: 40, height: 44) }
                        .accessibilityLabel("停止")
                } else {
                    Button { send() } label: { Image(systemName: "arrow.up.circle.fill").font(.title).frame(width: 40, height: 44) }
                        .accessibilityLabel("发送").disabled(!ready || (message.tutorTrim.isEmpty && pages.isEmpty))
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
        taskID = nil
        request?.cancel()
        request = nil
        status = ""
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
            catch { if !Task.isCancelled { errorText = error.localizedDescription } }
        }
    }

    private func send() {
        let question = message.tutorTrim.isEmpty ? String(localized: "请总结附件内容") : message.tutorTrim
        partial = ""
        edit = nil
        start("正在读取当前画面") {
            let capture = snapshot()
            preview = capture
            let picture = try Tutor.image(capture)
            var catalog = TutorCatalog(inspect ? blocks() : [])
            while true {
                try Task.checkCancellation()
                status = catalog.reads.isEmpty ? "思考中" : "正在查看资料"
                var body: TutorJSON = ["question": question, "image": picture, "language": Tutor.language,
                    "history": thread.history, "protocol": "chatkit", "threadId": thread.id.uuidString.lowercased(),
                    "pages": pages, "canvasActions": true]
                if !catalog.items.isEmpty { body["board"] = catalog.json }
                let reply = try await Tutor.stream(session: session, body: body) { progress in
                    if !Task.isCancelled { partial = progress; status = "回答中" }
                }
                try Task.checkCancellation()
                var answer = reply.answer
                var output: BoardBlock?
                if let value = reply.proposal {
                    switch value["kind"] as? String {
                    case "inspect":
                        try catalog.inspect(value, current: blocks())
                        continue
                    case "edit":
                        edit = try catalog.edit(value, current: blocks())
                        if answer.isEmpty { answer = "请预览下方修改。" }
                    default:
                        output = try Tutor.output(value, previous: thread.turns.last)
                        if answer.isEmpty { answer = output?.kind == .text ? (output?.text ?? "") : (output?.title ?? "") }
                    }
                }
                guard !answer.isEmpty else { throw TutorError("回答为空，请重试") }
                let turn = TutorTurn(question: question, answer: answer,
                                     sources: (pages.isEmpty ? [] : [fileName]) + catalog.sources, output: output)
                if let output, reply.proposal?["place"] as? Bool == true {
                    apply(output)
                    added.insert(turn.id)
                }
                thread.turns.append(turn)
                history.removeAll { $0.id == thread.id }
                history.insert(thread, at: 0)
                save()
                partial = ""
                message = ""
                pages = []
                fileName = ""
                break
            }
        }
    }
}
