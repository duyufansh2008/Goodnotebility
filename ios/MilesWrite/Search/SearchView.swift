import SwiftUI

struct BoardSearch: View {
    let books: [Notebook]
    let navigate: (Notebook, Destination) -> Void
    var ask: (() -> Void)? = nil
    var initialQuery: String = ""
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage("semanticSearch") private var semantic = false
    @AppStorage("localOCR") private var recognize = false
    @ObservedObject private var documents = DocumentOCR.shared
    @ObservedObject private var scheduler = LocalWorkScheduler.shared
    @AppStorage("lowPower") private var lowPower = false
    @State private var restricted = BoardSearch.restrictedByOS
    @State private var confirmRemoval = false
    @State private var engineError: String?
    @State private var query = ""
    @State private var hits: [SearchHit] = []
    @State private var progress = ""
    @State private var incomplete = false
    @State private var opening: UUID?
    @State private var revision = 0

    private static var restrictedByOS: Bool {
        let process = ProcessInfo.processInfo
        return process.isLowPowerModeEnabled || [.serious, .critical].contains(process.thermalState)
    }

    private struct Request: Equatable {
        let text: String
        let semantic: Bool
        let recognize: Bool
        let active: Bool
        let paused: Bool
        let revision: Int
        let ready: Bool
    }
    private var request: Request {
        Request(text: query, semantic: semantic, recognize: recognize, active: phase == .active,
                paused: restricted || lowPower || scheduler.busy, revision: revision, ready: recognize && documents.ready)
    }
    private var enabled: Bool { recognize && !restricted && !lowPower }

    var body: some View {
        NavigationStack {
            List {
                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    actions
                }
                if !progress.isEmpty {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(progress).font(.subheadline).lineLimit(2)
                    }
                    .accessibilityElement(children: .combine)
                }
                if !hits.isEmpty {
                    Section {
                        ForEach(hits) { row in
                            SearchResultRow(row: row, opening: row.id == opening) {
                                opening = row.id
                            }
                        }
                    } header: {
                        Text(hits.count >= BoardSearchIndex.resultLimit ? searchText("仅显示前 100 条结果") : searchText("找到 %d 条", hits.count))
                    }
                } else if progress.isEmpty && !incomplete {
                    if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ContentUnavailableView("搜索所有未归档画板", systemImage: "doc.text.magnifyingglass",
                                               description: Text("可查找名称、文字、表格、笔记和文档内容。"))
                    } else {
                        ContentUnavailableView.search(text: query)
                    }
                }
                if incomplete {
                    Button("部分资料未能读取，重新搜索") { revision += 1 }
                }
                if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    actions
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("搜索画板")
            .onAppear { if query.isEmpty { query = initialQuery } }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "输入关键词")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
                restricted = Self.restrictedByOS
            }
            .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
                restricted = Self.restrictedByOS
            }
            .task(id: opening) {
                guard let opening, let row = hits.first(where: { $0.id == opening }) else { return }
                let key = request
                var bounds = row.bounds
                if #available(iOS 27.0, *), row.relevance == nil, bounds != nil {
                    bounds = await BoardSearchIndex.refine(row, query: query) ?? bounds
                }
                guard !Task.isCancelled, self.opening == opening, key == request else { return }
                let point = bounds.map { CGPoint(x: $0.midX, y: $0.midY) } ?? row.point
                navigate(row.book, Destination(point: point, block: row.block, page: row.page,
                                               bounds: bounds, recording: row.recording))
                dismiss()
            }
            .task(id: request) { await run(request) }
        }
    }

    @ViewBuilder private var actions: some View {
        if let ask {
            Button {
                dismiss()
                ask()
            } label: {
                Label(searchText("询问画布助教"), systemImage: "sparkles")
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
        }
        controls
    }

    private var controls: some View {
        Section {
            Toggle(isOn: $semantic) {
                Label("本机语义搜索", systemImage: "text.magnifyingglass")
            }
            .onChange(of: semantic) { _, enabled in
                if !enabled { Task { await BoardSearchIndex.shared.clearRelated() } }
            }
            if semantic {
                Text("精确结果优先。相关内容只在本机匹配，系统缺少对应语言模型时使用关键词。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Toggle(isOn: $recognize) {
                Label("本机手写与图片识别", systemImage: "text.viewfinder")
            }
            if recognize {
                DocumentOCRStatus()
                Button(searchText("清除已下载的模型与识别缓存"), role: .destructive) {
                    confirmRemoval = true
                }
                .confirmationDialog(searchText("删除识别文件？"), isPresented: $confirmRemoval, titleVisibility: .visible) {
                    Button(searchText("清除已下载的模型与识别缓存"), role: .destructive) {
                        recognize = false
                        Task {
                            do { try await BoardSearchIndex.shared.removeModels() }
                            catch { engineError = error.localizedDescription }
                        }
                    }
                }
            }
        } footer: {
            if !recognize {
                Text(searchText("当前只搜索已有文字。识别关闭时不会下载模型。"))
                if let issue = documents.error { Text(issue) }
            } else if scheduler.busy {
                Text("录音转写或内存紧张时暂停识别。仍可搜索已有文字。")
            } else if !enabled {
                Text("低电量、省电模式或设备过热时暂停识别。仍可搜索画板中的文字。")
            } else {
                Text(searchText("手写由系统在本机识别。开启后下载 PaddleOCR 识别图片和扫描件，索引仅保存在这台设备上。"))
            }
            if let engineError { Text(engineError) }
        }
    }

    @MainActor
    private func run(_ key: Request) async {
        guard !Task.isCancelled, key == request else { return }
        opening = nil
        hits.removeAll()
        incomplete = false
        engineError = nil
        progress = ""
        let text = String(key.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(96))
        guard !text.isEmpty, key.active else { return }
        progress = searchText("正在搜索")
        do { try await Task.sleep(for: .milliseconds(240)) } catch { return }
        let active = books.filter { !$0.archived }
        let term = BoardSearchIndex.fold(text)
        let modes = SearchModel.passes(enabled: key.recognize, paused: key.paused)
        let worker = BoardSearchIndex.shared
        for ink in modes {
            for (index, book) in active.enumerated() {
                guard !Task.isCancelled else { return }
                let limit = BoardSearchIndex.resultLimit - hits.lazy.filter { !$0.approximate }.count
                if limit == 0 { break }
                let title = ink ? searchText("正在本机识别") : searchText("正在搜索")
                progress = "\(title) · \(index + 1)/\(active.count)  \(book.name)"
                do {
                    let rows = try await worker.search(book, query: term, recognize: ink, limit: limit)
                    guard !Task.isCancelled else { return }
                    if !rows.isEmpty {
                        hits = SearchHit.ranked(hits, adding: rows, limit: BoardSearchIndex.resultLimit)
                    }
                } catch is CancellationError {
                    if !Task.isCancelled {
                        restricted = Self.restrictedByOS
                        incomplete = true
                        progress = ""
                    }
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    incomplete = true
                }
            }
        }
        if key.semantic && !key.paused && text.count >= 2 && hits.count < BoardSearchIndex.resultLimit {
            progress = String(localized: "正在查找相关内容")
            for ink in modes {
                for book in active {
                    guard !Task.isCancelled, key == request else { return }
                    guard let rows = try? await worker.related(book, query: text, ink: ink) else { continue }
                    guard !Task.isCancelled, key == request else { return }
                    let novel = rows.filter { row in
                        !hits.contains { $0.book.id == row.book.id && $0.snippet == row.snippet && $0.point == row.point }
                    }
                    hits = SearchHit.ranked(hits, adding: novel, limit: BoardSearchIndex.resultLimit)
                }
            }
        }
        if !Task.isCancelled { progress = "" }
    }
}

private struct SearchResultRow: View {
    let row: SearchHit
    let opening: Bool
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(row.book.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Spacer(minLength: 6)
                    if opening { ProgressView().controlSize(.small) }
                }
                Text(row.snippet).font(.body).lineLimit(3)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { details }.fixedSize()
                    VStack(alignment: .leading, spacing: 4) { details }
                }.font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.vertical, 5).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    @ViewBuilder private var details: some View {
        if row.relevance != nil { Text("相关").fontWeight(.semibold) }
        else if row.approximate { Text(searchText("近似")).fontWeight(.semibold) }
        Text(row.label)
        if let cue = row.recording {
            Label(Recording.clock(cue.time), systemImage: "waveform").monospacedDigit()
        } else if let page = row.page {
            Text(searchText("第 %d 页", page + 1))
        }
    }
}
