import SwiftUI

func settingText(_ key: String) -> String {
    NSLocalizedString(key, tableName: "Settings", comment: "")
}

extension WritingDesk {
    var webSettings: some View { settings(startingAt: accountSettings ? .account : .paper) }

    private func settings(startingAt page: PreferencePage) -> some View {
        NativeSettings(board: board, account: account, library: library, section: page,
                       save: saveCurrent,
                       open: { target in panel = target },
                       suggest: nameFromContent,
                       exportBoard: { (book.name, try exportWeb()) },
                       importBoard: { name, data in
                           let copy = try WebBoard.read(data, viewport: board.canvas.bounds.size)
                           try create(copy, name)
                       })
    }
}

private enum PreferencePage: String, CaseIterable {
    case paper = "纸张", performance = "性能", boards = "画板", search = "搜索", account = "账户"
    var symbol: String {
        switch self {
        case .paper: return "circle.lefthalf.filled"
        case .performance: return "gauge.with.dots.needle.67percent"
        case .boards: return "book.closed"
        case .search: return "magnifyingglass"
        case .account: return "person"
        }
    }
}

struct SettingsCard<Items: View>: View {
    let title: String?
    let content: Items
    @Environment(\.colorScheme) private var scheme

    init(_ title: String? = nil, @ViewBuilder items: () -> Items) {
        self.title = title
        self.content = items()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Text(settingText(title)).font(.headline).accessibilityAddTraits(.isHeader)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(19)
        .background(scheme == .dark ? Color(white: 0.14) : Color.white, in: RoundedRectangle(cornerRadius: 22))
        .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(.primary.opacity(0.06)) }
    }
}

private struct NativeSettings: View {
    @ObservedObject var board: CanvasController
    @ObservedObject var account: CloudAccount
    @ObservedObject var library: Library
    @State var section = PreferencePage.paper
    let save: () -> Bool
    let open: (DeskPanel) -> Void
    let suggest: () -> Void
    let exportBoard: () throws -> (String, Data)
    let importBoard: (String, Data) throws -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("writeAppearance") private var appearance = "system"
    @AppStorage("pencilTap") private var pencilTap = PencilChoice.system
    @AppStorage("pencilSqueeze") private var pencilSqueeze = PencilChoice.system
    @AppStorage("pencilPressure") private var pressure = PencilPressure.standard
    @AppStorage("fingerDrawing") private var fingerDrawing = false
    @AppStorage("shapeAssist") private var shapes = true
    @AppStorage("lowPower") private var lowPower = false
    @AppStorage("hover") private var hover = true
    @AppStorage("prediction") private var prediction = true
    @AppStorage("localOCR") private var ocr = false
    @AppStorage("meter") private var meter = false
    @AppStorage("holdToSendScreenshot") private var gesture = false
    @AppStorage("summonAssistant") private var summon = true
    @AppStorage("metalInk") private var metal = false
    @AppStorage("autoName") private var autoName = true
    @State private var error = ""
    @State private var rename = false
    @State private var pendingName = ""
    @State private var removing: Notebook?
    @State private var showModelSettings = false
    @State private var clearSamples = false
    @State private var clearingSamples = false
    @State private var samplesCleared = false
    @State private var journal = false
    @State private var tutorial = false
    @State private var measuring = false
    @AppStorage("searchOCRModel") private var model = SearchModel.temporal
    @State private var rebuilding: Task<Void, Never>?
    @State private var scanProgress: Double = 0
    @State private var transfer: SearchTransfer?
    @State private var scanStatus = ""
    @State private var energyRestricted = false
    @State private var confirmRemoval = false
    @AppStorage("focusMode") private var focusMode = false
    @AppStorage("tutorSearchWorkspace") private var tutorSearchWorkspace = false
    @AppStorage("inkSampling") private var inkSampling = true
    @State private var showTrace = false
    @State private var navigateAfterDismiss: DeskPanel?

    private var dark: Bool { scheme == .dark }
    private var accent: Color { Color(uiColor: UIColor(inkHex: dark ? "#9ec3ff" : "#2455ac")) }
    private var canvasColor: Color { Color(uiColor: UIColor(inkHex: dark ? "#17181a" : "#f5f6f7")) }
    private var ink: Color { Color(uiColor: UIColor(inkHex: dark ? "#f5f7fc" : "#26313c")) }
    private var candidates: [Notebook] { library.books.filter { !$0.archived } }
    private var archived: [Notebook] { library.books.filter(\.archived) }
    private var appearanceOptions: [String] { ["system", "light", "dark"] }
    private var appearanceLabel: String {
        switch appearance {
        case "dark": return "深色"
        case "light": return "浅色"
        default: return "跟随系统"
        }
    }

    var body: some View {
        GeometryReader { space in
            let wide = space.size.width >= 720 && !typeSize.isAccessibilitySize
            let margin: CGFloat = wide ? 36 : 16
            VStack(spacing: wide ? 22 : 14) {
                header.disabled(account.workspaceLocked)
                if wide {
                    HStack(alignment: .top, spacing: min(28, space.size.width * 0.03)) {
                        sideNavigation
                        sectionContent
                    }
                } else {
                    topNavigation
                    sectionContent
                }
            }
            .padding(.top, wide ? 34 : 16)
            .frame(maxWidth: 980, maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, margin)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .font(.body)
            .foregroundStyle(ink)
            .background(canvasColor.ignoresSafeArea())
            .tint(accent)
        }
        .preferredColorScheme(Paper.appearanceScheme(appearance))
        .onAppear { checkEnergy() }
        .interactiveDismissDisabled(account.workspaceLocked)
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in checkEnergy() }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in checkEnergy() }
        .onChange(of: lowPower) { _, enabled in if enabled { stopRebuilding() } }
        .onChange(of: section) { _, page in if page != .search { stopRebuilding() } }
        .onDisappear {
            stopRebuilding()
            guard let target = navigateAfterDismiss else { return }
            navigateAfterDismiss = nil
            open(target)
        }
        .fullScreenCover(isPresented: $journal) {
            WebJournal(account: account, notebooks: candidates)
        }
        .sheet(isPresented: $tutorial) {
            SettingsTutorial().presentationDetents([.large]).presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showModelSettings) {
            TutorModelSettings(account: account)
        }
        .sheet(isPresented: $showTrace) {
            NavigationStack {
                TraceDetails(board: board).navigationTitle(settingText("采样与笔迹追踪"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button(settingText("完成")) { showTrace = false } }
            }
        }
        .alert(settingText("重命名画板"), isPresented: $rename) {
            TextField(settingText("名称"), text: $pendingName)
            Button(settingText("取消"), role: .cancel) {}
            Button(settingText("保存")) { attempt { try library.rename(pendingName) } }
                .disabled(pendingName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert(settingText("移除画板"), isPresented: Binding(get: { removing != nil },
               set: { if !$0 { removing = nil } }), presenting: removing) { item in
            Button(settingText("取消"), role: .cancel) {}
            Button(settingText("移除"), role: .destructive) {
                attempt {
                    let current = item.id == library.current.id
                    if current { try persist() }
                    try library.archive(item)
                    if current { dismiss() }
                }
            }
        } message: { item in
            Text(item.name + "\n" + settingText("可以在「最近移除」中恢复。"))
        }
        .alert(settingText("无法完成操作"), isPresented: Binding(get: { !error.isEmpty },
               set: { if !$0 { error = "" } })) {
            Button(settingText("好")) { error = "" }
        } message: { Text(error) }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button {
                guard save() else { error = board.issue ?? settingText("保存失败"); return }
                if account.canCancel { account.cancelOperation() }
                dismiss()
            } label: {
                Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold))
                    .frame(width: 44, height: 44).settingsGlass(lowPower: lowPower)
            }
            .accessibilityLabel(settingText("返回"))
            .accessibilityIdentifier("settings-close")
            Text(settingText("设置")).font(.system(size: 31, weight: .bold)).accessibilityAddTraits(.isHeader)
            Spacer()
        }.buttonStyle(.plain)
    }

    private var sideNavigation: some View {
        ScrollView {
            VStack(spacing: 4) {
                ForEach(PreferencePage.allCases, id: \.self) { page in
                    pageButton(page, expanded: true)
                }
            }.padding(6)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: 200)
    }

    private var topNavigation: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing: 5) {
                    ForEach(PreferencePage.allCases, id: \.self) { page in
                        pageButton(page, expanded: false).id(page)
                    }
                }
                .padding(.horizontal, 4).padding(.vertical, 4)
            }
            .scrollIndicators(.hidden)
            .onChange(of: section, initial: true) { _, page in
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.24)) { reader.scrollTo(page, anchor: .center) }
            }
        }
    }

    private func pageButton(_ page: PreferencePage, expanded: Bool) -> some View {
        let selected = page == section
        return Button {
            withAnimation(reduceMotion || lowPower ? nil : .easeOut(duration: 0.18)) { section = page }
        } label: {
            HStack(spacing: 10) {
                if expanded { Image(systemName: page.symbol).frame(width: 19) }
                Text(settingText(page.rawValue)).font(.system(size: 15, weight: selected ? .semibold : .medium))
                if expanded { Spacer(minLength: 8) }
            }
            .padding(.horizontal, expanded ? 15 : 13)
            .frame(minHeight: 44)
            .foregroundStyle(selected ? accent : ink)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: expanded ? 15 : 23)
                        .fill(accent.opacity(dark ? 0.19 : 0.11))
                }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            .disabled(account.working || account.workspaceLocked)
            .accessibilityIdentifier("settings-page-" + page.symbol)
    }

    private var sectionContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                switch section {
                case .paper: paperSettings
                case .performance: performanceSettings
                case .boards: boardSettings
                case .search: searchSettings
                case .account:
                    AccountPanel(account: account, exportBoard: exportBoard, importBoard: importBoard)
                }
            }
            .padding(3)
            .padding(.bottom, 28)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .scrollIndicators(.hidden)
        .id(section)
    }

    @ViewBuilder private var paperSettings: some View {
        card("纸张") {
            selection("外观", appearanceLabel) {
                ForEach(appearanceOptions, id: \.self) { option in
                    let label = option == "system" ? "跟随系统" : (option == "light" ? "浅色" : "深色")
                    choice(label, active: option == appearance) { appearance = option }
                }
            }
            selection("画板纹理", board.paper.pattern.rawValue) {
                ForEach(Paper.Pattern.allCases, id: \.self) { option in
                    choice(option.rawValue, active: board.paper.pattern == option) {
                        board.paper = Paper(pattern: option, tone: board.paper.tone)
                    }
                }
            }
            selection("画板底色", board.paper.tone.rawValue) {
                ForEach(Paper.Tone.allCases, id: \.self) { option in
                    choice(option.rawValue, active: board.paper.tone == option) {
                        board.paper = Paper(pattern: board.paper.pattern, tone: option)
                    }
                }
            }
            SettingsPaperPreview(paper: board.paper, scheme: scheme).frame(height: 90)
        }
        card("书写与移动") {
            selection("压感曲线", pressure.rawValue) {
                ForEach(PencilPressure.allCases, id: \.self) { item in
                    Button(settingText(item.rawValue)) { pressure = item }
                }
            }
            selection("双击笔身", pencilTap.rawValue) {
                ForEach(PencilChoice.allCases, id: \.self) { item in
                    Button(settingText(item.rawValue)) { pencilTap = item }
                }
            }
            selection("挤压笔身", pencilSqueeze.rawValue) {
                ForEach(PencilChoice.allCases, id: \.self) { item in
                    Button(settingText(item.rawValue)) { pencilSqueeze = item }
                }
            }
            toggle("单指书写", $fingerDrawing).accessibilityIdentifier("finger-input")
            toggle("停笔整形", $shapes)
        }
        card("专注模式") {
            toggle("专注阅读", $focusMode).accessibilityIdentifier("settings-focus")
            note("文件居中停留 20 秒后，轻点「专注」即可单独阅读。双指大幅捏合即可退出。")
        }
        card("使用帮助") {
            row("在这里可以重新打开使用教程。", action: "查看使用教程", id: "settings-tutorial") { tutorial = true }
        }
        card("最新更新") {
            row("查看最近更新和功能变化。", action: "查看更新日志", id: "settings-journal") { journal = true }
        }
    }

    @ViewBuilder private var performanceSettings: some View {
        card("性能") {
            toggle("省电模式", $lowPower)
            note("开启后暂停额外的笔尖预测、悬停和本机识别，保留系统书写。")
            Divider()
            toggle("悬停笔尖", $hover).disabled(lowPower)
            toggle("预测轨迹预览", $prediction).disabled(lowPower)
            note("双击和挤压按系统偏好执行，具体功能取决于 Apple Pencil 和 iPad 型号。")
            note("笔迹追踪只用本机采样预测短暂的笔尖位置，不会修改已保存的笔迹。")
            toggle("Metal 实时笔迹", $metal).disabled(lowPower)
            note("设备不支持时自动使用系统图层。省电模式下暂停 Metal。")
            action("采样与笔迹追踪") { showTrace = true }
        }
        card("屏幕刷新率采样") {
            note("返回画板书写、平移或缩放，再来这里查看。刷新回调间隔不等于笔尖到屏幕的延迟。")
            HStack {
                action(meter ? "停止采样" : "开始采样", primary: !meter) {
                    if meter { meter = false; board.meter.stop() }
                    else { board.meter.reset(); meter = true; board.meter.enabled = true; dismiss() }
                }
                if !board.meter.intervals.isEmpty {
                    action("清除记录") { board.meter.reset(); measuring.toggle() }
                }
            }
            let report = SettingsSample(board.meter.intervals)
            if report.frames > 0 {
                VStack(spacing: 10) {
                    LabeledContent(settingText("采样点"), value: String(report.frames))
                    LabeledContent(settingText("平均刷新率"), value: "\(report.fps) fps")
                    ForEach(FrameMonitor.Activity.allCases, id: \.self) { activity in
                        let sample = SettingsSample(board.meter.history(for: activity))
                        if sample.frames > 0 {
                            LabeledContent(settingText(activity.rawValue),
                                value: "\(sample.fps) fps · P95 " + String(format: "%.1f ms", sample.p95 * 1000))
                        }
                    }
                    ForEach(board.meter.distribution, id: \.label) { bin in
                        HStack {
                            Text(verbatim: bin.label).font(.caption.monospacedDigit()).frame(width: 80, alignment: .leading)
                            ProgressView(value: Double(bin.count), total: Double(report.frames))
                            Text(verbatim: String(bin.count)).font(.caption.monospacedDigit())
                        }
                    }
                    LabeledContent(settingText("第 95 百分位帧间隔"), value: String(format: "%.1f ms", report.p95 * 1000))
                }
                .id(measuring)
                ShareLink(item: board.meter.summary) { Label(settingText("分享帧间隔统计"), systemImage: "square.and.arrow.up") }
                .font(.subheadline.monospacedDigit())
            } else { note("暂无采样") }
        }
    }

    @ViewBuilder private var boardSettings: some View {
        card("画板") {
            toggle("自动命名", $autoName)
            note("新画板用第一段文字或文件名命名。自己改过的名字会保留。")
        }
        card("AI 与画布助教") {
            action("AI 模型") { showModelSettings = true }
                .accessibilityIdentifier("settings-ai-models")
            Divider()
            toggle("允许助教按需检索画板", $tutorSearchWorkspace)
            note("在当前工作区本机检索，发送前可核对摘录和按需查看的文件。圈选提问只使用选中笔迹，不检索其他画板。")
            note("只检索当前空间，按需发送相关摘录或页面。关闭后仍可主动提问和附加文件。")
            Divider()
            action("根据当前画面建议名称") { dismiss(); suggest() }
            toggle("画小团团打开助教", $summon).onChange(of: summon) { _, on in
                if !on { gesture = false }
            }
            toggle("继续按住，发送画布截图", $gesture).disabled(!summon)
            note("开启后，画小团团并持续按住会将当前画布截图发送给助教。提示出现后松手即可取消。")
        }
        card("画板列表") {
            ForEach(candidates) { item in
                Divider()
                boardRow(item)
            }
        }
        if !archived.isEmpty {
            card("最近移除") {
                ForEach(archived) { item in
                    HStack {
                        Text(item.name).lineLimit(2)
                        Spacer()
                        action("恢复") { attempt { try library.archive(item) } }
                    }
                }
            }
        }
    }

    private func boardRow(_ item: Notebook) -> some View {
        let current = item.id == library.current.id
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(item.name).font(.headline).lineLimit(2)
                if current {
                    Text(settingText("当前画板")).font(.caption.weight(.medium)).foregroundStyle(accent)
                }
                Spacer()
            }
            HStack(spacing: 9) {
                if current {
                    action("重命名") { pendingName = item.name; rename = true }
                } else {
                    action("打开") { attempt { try persist(); try library.open(item); dismiss() } }
                }
                Spacer()
                Button(settingText("移除"), role: .destructive) { removing = item }.frame(minHeight: 44)
            }
        }
    }

    @ViewBuilder private var searchSettings: some View {
        card("手写识别与全局搜索") {
            toggle("识别手写和图片", $ocr)
                .onChange(of: ocr) { _, enabled in
                    stopRebuilding()
                    scanStatus = ""
                    if !enabled { Task { await BoardSearchIndex.shared.clear() } }
                }
            if !ocr { note("关闭后仍能搜画板名、输入的文字和文件名。") }
            if ocr {
                RecognitionChoice(model: $model)
                    .onChange(of: model) { _, _ in
                        stopRebuilding()
                        scanStatus = ""
                    }
                if lowPower || energyRestricted { note("省电模式或设备过热时仅搜索文字内容。") }
                if rebuilding != nil {
                    if let transfer {
                        SearchTransferView(transfer: transfer)
                    } else {
                        ProgressView(value: scanProgress)
                    }
                    action("停止") { stopRebuilding() }
                } else {
                    HStack {
                        action("重建索引", primary: true) { rebuild() }.disabled(lowPower || energyRestricted)
                        action("清除缓存") {
                            Task { await BoardSearchIndex.shared.clear(); scanStatus = settingText("缓存已清除，下次查询会重新识别。") }
                        }
                    }
                }
                if !scanStatus.isEmpty { Text(scanStatus).font(.footnote).foregroundStyle(.secondary) }
            } else {
                note("关闭后仍可查找画板名称、文字和文档内容。")
            }
            action("搜索画板") { leave(.search) }.disabled(rebuilding != nil)
            if SearchModel.allCases.flatMap(SearchAsset.suite).contains(where: { FileManager.default.fileExists(atPath: $0.url.path) }) {
                Button(settingText("删除识别文件"), role: .destructive) { confirmRemoval = true }
                    .disabled(rebuilding != nil)
                    .confirmationDialog(settingText("删除已下载的模型和识别缓存？"), isPresented: $confirmRemoval, titleVisibility: .visible) {
                        Button(settingText("删除识别文件"), role: .destructive) {
                            Task {
                                do {
                                    try await BoardSearchIndex.shared.removeModels()
                                    ocr = false
                                    model = .temporal
                                } catch { self.error = error.localizedDescription }
                            }
                        }
                    }
            }
        }
        card("本机笔迹采样") {
            toggle("自动学习手写样本", $inkSampling)
                .accessibilityIdentifier("settings-ink-sampling")
            note("仅本机保存书写节奏和纠正过的字。关闭后停止新增，清除样本不影响原笔迹。")
            Button(settingText("清除本机手写样本"), role: .destructive) { clearSamples = true }
                .frame(minHeight: 44)
                .disabled(clearingSamples || rebuilding != nil)
                .accessibilityIdentifier("settings-clear-ink-samples")
                .confirmationDialog(settingText("清除当前空间的自动学习样本和手动纠错记录？"),
                                    isPresented: $clearSamples, titleVisibility: .visible) {
                    Button(settingText("清除本机手写样本"), role: .destructive) { resetInkSamples() }
                    Button(settingText("取消"), role: .cancel) {}
                }
            if clearingSamples { ProgressView() }
            else if samplesCleared { note("已清除本机手写样本，画板内容保持不变。") }
        }
    }

    private func checkEnergy() {
        let info = ProcessInfo.processInfo
        energyRestricted = info.isLowPowerModeEnabled || [.serious, .critical].contains(info.thermalState)
        if energyRestricted { stopRebuilding() }
    }

    private func stopRebuilding() {
        guard let task = rebuilding else { return }
        task.cancel()
        rebuilding = nil
        transfer = nil
        scanStatus = ""
    }

    private func rebuild() {
        guard save() else { error = board.issue ?? settingText("保存失败"); return }
        guard ocr, !lowPower, !energyRestricted, rebuilding == nil else { return }
        let items = candidates
        let chosen = model
        scanProgress = 0
        transfer = chosen == .vision ? nil : SearchTransfer(phase: .checking)
        scanStatus = ""
        rebuilding = Task { @MainActor in
            defer { if !Task.isCancelled { rebuilding = nil; transfer = nil } }
            let worker = BoardSearchIndex.shared
            do {
                await worker.clear()
                try await worker.prepare(chosen) { value in
                    Task { @MainActor in
                        if rebuilding != nil && model == chosen && transfer != nil { transfer = value }
                    }
                }
                try Task.checkCancellation()
                transfer = nil
                for (i, book) in items.enumerated() {
                    try Task.checkCancellation()
                    scanStatus = settingText("正在建立索引") + " · " + String(i + 1) + "/" + String(items.count)
                    try await worker.rebuild(book, model: chosen)
                    try Task.checkCancellation()
                    scanProgress = Double(i + 1) / Double(items.count)
                }
                scanStatus = settingText("索引已更新")
            } catch {
                guard !Task.isCancelled else { return }
                scanStatus = ""
                if !(error is CancellationError) { self.error = error.localizedDescription }
            }
        }
    }

    private func resetInkSamples() {
        guard !clearingSamples else { return }
        let workspace = library.workspace
        clearingSamples = true
        samplesCleared = false
        Task { @MainActor in
            defer { clearingSamples = false }
            do {
                try await BoardSearchIndex.shared.resetCorrections(workspace: workspace)
                if workspace == library.workspace { samplesCleared = true }
            } catch { self.error = error.localizedDescription }
        }
    }

    private func persist() throws {
        guard save() else { throw CocoaError(.fileWriteUnknown) }
    }
    private func attempt(_ task: () throws -> Void) {
        do { try task() } catch { self.error = error.localizedDescription }
    }
    private func leave(_ target: DeskPanel) {
        guard save() else { error = board.issue ?? settingText("保存失败"); return }
        navigateAfterDismiss = target
        dismiss()
    }

    private func card<Items: View>(_ title: String, @ViewBuilder items: () -> Items) -> some View {
        SettingsCard(title, items: items)
    }

    private func note(_ key: String) -> some View {
        Text(settingText(key)).font(.footnote).foregroundStyle(.secondary).lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func toggle(_ label: String, _ value: Binding<Bool>) -> some View {
        Toggle(settingText(label), isOn: value).toggleStyle(.switch).frame(minHeight: 44)
    }

    private func choice(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if active { Label(settingText(title), systemImage: "checkmark") }
            else { Text(settingText(title)) }
        }
    }

    private func row(_ text: String, action label: String, id: String, execute: @escaping () -> Void) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                note(text).fixedSize()
                Spacer()
                action(label, execute: execute).accessibilityIdentifier(id)
            }
            VStack(alignment: .leading, spacing: 12) { note(text); action(label, execute: execute).accessibilityIdentifier(id) }
        }
    }

    private func action(_ title: String, primary: Bool = false, execute: @escaping () -> Void) -> some View {
        Button(action: execute) {
            if primary {
                Text(settingText(title)).font(.subheadline.weight(.semibold)).padding(.horizontal, 15)
                    .frame(minHeight: 44).foregroundStyle(.white)
                    .settingsGlass(lowPower: lowPower, tinted: true)
            } else {
                Text(settingText(title)).foregroundStyle(accent).frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
        }.buttonStyle(.plain)
    }

    private func selection<Items: View>(_ label: String, _ current: String, @ViewBuilder items: () -> Items) -> some View {
        HStack(spacing: 12) {
            Text(settingText(label))
            Spacer()
            Menu(content: items) {
                HStack(spacing: 10) {
                    Text(settingText(current)).font(.subheadline.weight(.medium))
                    Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold))
                }
                .padding(.horizontal, 15)
                .frame(minWidth: 135, minHeight: 44)
                .settingsGlass(lowPower: lowPower)
            }
            .accessibilityLabel(settingText(label))
            .accessibilityValue(settingText(current))
            .menuIndicator(.hidden)
        }
    }
}

struct SettingsSample {
    let frames: Int
    let fps: Int
    let p95: TimeInterval
    init(_ intervals: [TimeInterval]) {
        let valid = intervals.filter { $0.isFinite && $0 > 0 }.sorted()
        frames = valid.count
        fps = valid.isEmpty ? 0 : Int((Double(valid.count) / valid.reduce(0, +)).rounded())
        p95 = valid.isEmpty ? 0 : valid[Int(ceil(Double(valid.count) * 0.95)) - 1]
    }
}

extension View {
    @ViewBuilder func settingsGlass(lowPower: Bool, tinted: Bool = false) -> some View {
        let tint = Color(red: 0.14, green: 0.33, blue: 0.67)
        #if compiler(>=6.2)
        if #available(iOS 26, *), !lowPower {
            if tinted { glassEffect(.regular.tint(tint).interactive(), in: .capsule) }
            else { glassEffect(.regular.interactive(), in: .capsule) }
        } else {
            background(tinted ? tint : Color.secondary.opacity(0.09), in: Capsule())
        }
        #else
        background(tinted ? tint : Color.secondary.opacity(0.09), in: Capsule())
        #endif
    }
}

private struct SettingsPaper: UIViewRepresentable {
    let paper: Paper
    let scheme: ColorScheme
    func makeUIView(context: Context) -> PaperView { PaperView(frame: .zero) }
    func updateUIView(_ view: PaperView, context: Context) {
        view.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
        view.paper = paper
    }
}

private struct SettingsPaperPreview: View {
    let paper: Paper
    let scheme: ColorScheme
    var body: some View {
        ZStack(alignment: .leading) {
            SettingsPaper(paper: paper, scheme: scheme)
            Text("Miles-write").font(.system(size: 24, weight: .medium, design: .rounded))
                .italic().foregroundStyle(Color(uiColor: paper.foreground)).padding(.horizontal, 20)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.1)) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(settingText("液态玻璃 · 书写预览"))
        .accessibilityValue(settingText(paper.pattern.rawValue) + " · " + settingText(paper.tone.rawValue))
    }
}


/// Two presentation choices over the existing engines. Legacy selections
/// remain active until the user explicitly switches.
struct RecognitionChoice: View {
    @Binding var model: SearchModel
    @State private var help = false

    var body: some View {
        HStack(spacing: 8) {
            Button { help = true } label: {
                HStack(spacing: 6) {
                    Text(settingText("识别方式")).foregroundStyle(.primary)
                    Image(systemName: "questionmark.circle").foregroundStyle(Color.accentColor)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(settingText("两种识别方式有什么区别？"))
            .accessibilityIdentifier("recognition-help")
            .popover(isPresented: $help) {
                VStack(alignment: .leading, spacing: 14) {
                    Text(settingText("轻量版 · 27.5 MB")).font(.headline)
                    Text(settingText("适合手写笔记。结合笔顺和字形，支持本机纠错。"))
                    Text(settingText("增强版 · 160 MB")).font(.headline)
                    Text(settingText("适合截图和扫描件。两个图像模型交叉识别，处理更慢，不使用笔顺。"))
                    Text(settingText("只影响搜索和转文字，不改变笔迹或书写速度。")).foregroundStyle(.secondary)
                }.font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    .padding(20).frame(idealWidth: 320, maxWidth: 350)
            }
            Spacer(minLength: 0)
            if model == .temporal || model == .quality {
                Picker(settingText("识别方式"), selection: $model) {
                    Text(settingText("轻量版")).tag(SearchModel.temporal)
                    Text(settingText("增强版")).tag(SearchModel.quality)
                }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 210)
            } else {
                Menu {
                    Button(settingText("轻量版")) { model = .temporal }
                    Button(settingText("增强版")) { model = .quality }
                } label: {
                    Text(model.title).font(.subheadline)
                    Image(systemName: "chevron.up.chevron.down").font(.caption)
                }
            }
        }
    }
}
