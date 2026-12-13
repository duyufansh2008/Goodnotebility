import SwiftUI

struct BoardSearch: View {
    let books: [Notebook]
    let navigate: (Notebook, CGPoint, String?, Int?) -> Void
    var ask: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage("localOCR") private var recognize = false
    @AppStorage("searchOCRModel") private var model = SearchModel.initial
    @AppStorage("lowPower") private var lowPower = false
    @State private var restricted = BoardSearch.restrictedByOS
    @State private var confirmRemoval = false
    @State private var loading: SearchTransfer?
    @State private var engineError: String?
    @State private var query = ""
    @State private var hits: [SearchHit] = []
    @State private var progress = ""
    @State private var incomplete = false
    @State private var revision = 0

    private static var restrictedByOS: Bool {
        let process = ProcessInfo.processInfo
        return process.isLowPowerModeEnabled || [.serious, .critical].contains(process.thermalState)
    }

    private struct Request: Equatable {
        let text: String
        let recognize: Bool
        let paused: Bool
        let revision: Int
        let model: SearchModel
    }
    private var request: Request {
        Request(text: query, recognize: recognize, paused: restricted || lowPower || phase != .active, revision: revision, model: model)
    }
    private var enabled: Bool { recognize && !restricted && !lowPower }

    var body: some View {
        NavigationStack {
            List {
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
                            Button {
                                dismiss()
                                navigate(row.book, row.point, row.block, row.page)
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(row.snippet).font(.body).lineLimit(3).foregroundStyle(.primary)
                                    HStack {
                                        Text(row.book.name).lineLimit(1)
                                        Spacer()
                                        if row.approximate { Text(searchText("近似")).foregroundStyle(.orange) }
                                        Text(row.label)
                                        if let page = row.page { Text(searchText("第 %d 页", page + 1)) }
                                    }
                                    .font(.footnote).foregroundStyle(.secondary)
                                }.padding(.vertical, 3).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    } header: {
                        Text(hits.count >= BoardSearchIndex.resultLimit ? searchText("仅显示前 100 条结果") : searchText("找到 %d 条", hits.count))
                    }
                } else if progress.isEmpty && loading == nil {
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
            }
            .navigationTitle("搜索画板")
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "输入关键词")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
                restricted = Self.restrictedByOS
            }
            .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
                restricted = Self.restrictedByOS
            }
            .onChange(of: recognize) { _, newValue in
                if !newValue { Task { await BoardSearchIndex.shared.clear() } }
            }
            .task(id: request) { await run(request) }
        }
    }

    private var controls: some View {
        Section {
            Toggle(isOn: $recognize) {
                Label("本机手写与图片识别", systemImage: "text.viewfinder")
            }
            if recognize {
                Picker(searchText("识别模型"), selection: $model) {
                    ForEach(SearchModel.allCases, id: \.self) { option in
                        Text(option.title).tag(option)
                    }
                }
                if let loading {
                    SearchTransferView(transfer: loading)
                }
                if let engineError {
                    Text(engineError).foregroundStyle(.secondary)
                    Button(searchText("重新加载")) { revision += 1 }
                }
            }
            if recognize && model != .vision {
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
            } else if !enabled {
                Text("低电量、省电模式或设备过热时暂停识别。仍可搜索画板中的文字。")
            } else if model == .vision {
                Text("开启后，查询时使用设备上的 Vision 识别手写、图片和扫描件。识别结果只在内存中缓存，关闭开关可清除缓存。")
            } else if model == .quality {
                Text(searchText("增强模式使用 Medium 检测器和两套本机识别模型，耗时和内存占用更高。仅下载缺少的文件，画板不会上传。"))
            } else if model == .temporal {
                Text(searchText("笔迹融合结合笔顺、采样时间和图片识别。已下载 Small 时只需补充约 1.4 MB。识别与纠错仅在本机进行。"))
            } else {
                Text(searchText("首次搜索时下载与网页版相同的模型。识别在设备上进行，画板与附件不会上传。"))
            }
        }
    }

    @MainActor
    private func run(_ key: Request) async {
        hits.removeAll()
        incomplete = false
        loading = nil
        engineError = nil
        progress = ""
        let text = String(key.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(96))
        guard !text.isEmpty, phase == .active else { return }
        progress = searchText("正在搜索")
        do { try await Task.sleep(for: .milliseconds(240)) } catch { return }
        let active = books.filter { !$0.archived }
        let term = BoardSearchIndex.fold(text)
        let modes = SearchModel.passes(enabled: key.recognize, paused: key.paused)
        let worker = BoardSearchIndex.shared
        for ink in modes {
            if ink && !active.isEmpty {
                guard enabled, !Task.isCancelled, request == key else { return }
                progress = ""
                loading = key.model == .vision ? nil : SearchTransfer(phase: .checking)
                do {
                    try await worker.prepare(key.model) { value in
                        Task { @MainActor in
                            if key == request && loading != nil { loading = value }
                        }
                    }
                    try Task.checkCancellation()
                } catch {
                    guard !Task.isCancelled else { return }
                    engineError = error.localizedDescription
                    loading = nil
                    return
                }
                loading = nil
            }
            for (index, book) in active.enumerated() {
                guard !Task.isCancelled else { return }
                let limit = BoardSearchIndex.resultLimit - hits.count
                if limit == 0 { break }
                let title = ink ? searchText("正在本机识别") : searchText("正在搜索")
                progress = "\(title) · \(index + 1)/\(active.count)  \(book.name)"
                do {
                    let rows = try await worker.search(book, query: term, recognize: ink, limit: limit, model: key.model)
                    guard !Task.isCancelled else { return }
                    hits.append(contentsOf: rows)
                    if ink { hits = hits.filter { !$0.approximate } + hits.filter(\.approximate) }
                } catch is CancellationError {
                    if !Task.isCancelled {
                        restricted = Self.restrictedByOS
                        progress = ""
                    }
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    incomplete = true
                }
            }
        }
        if !Task.isCancelled { progress = "" }
    }
}
