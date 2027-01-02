import SwiftUI

func settingText(_ key: String) -> String {
    NSLocalizedString(key, tableName: "Settings", comment: "")
}

extension WritingDesk {
    var webSettings: some View { settings(startingAt: accountSettings ? .account : .paper) }

    private func settings(startingAt page: PreferencePage) -> some View {
        NativeSettings(board: board, account: account, library: library, section: page,
                       paperVisit: SettingsPaperVisit(fromShelf: showLibrary, book: book, account: account, library: library),
                       save: saveCurrent, returnToDesk: saveReturningFromSettings,
                       open: { target in panel = target },
                       showBoard: { showLibrary = false },
                       suggest: nameFromContent)
    }
}

private enum PreferencePage: String, CaseIterable {
    case paper = "纸张", writing = "书写", search = "识别与搜索", boards = "画板"
    case voice = "录音", performance = "性能", account = "账户", about = "关于"
    case tutor = "助教与隐私"
    var symbol: String {
        switch self {
        case .writing: return "pencil.tip"
        case .voice: return "waveform"
        case .about: return "info.circle"
        case .paper: return "circle.lefthalf.filled"
        case .performance: return "gauge.with.dots.needle.67percent"
        case .boards: return "book.closed"
        case .search: return "magnifyingglass"
        case .account: return "person"
        case .tutor: return "lock.bubble"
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
    @State private var section: PreferencePage
    @State private var paperVisit: SettingsPaperVisit
    let save: () -> Bool
    let returnToDesk: () -> Bool
    let open: (DeskPanel) -> Void
    let showBoard: () -> Void
    let suggest: () -> Void

    init(board: CanvasController, account: CloudAccount, library: Library, section: PreferencePage,
         paperVisit: SettingsPaperVisit, save: @escaping () -> Bool, returnToDesk: @escaping () -> Bool, open: @escaping (DeskPanel) -> Void,
         showBoard: @escaping () -> Void, suggest: @escaping () -> Void) {
        self.board = board
        self.account = account
        self.library = library
        // The entry point chooses only the initial page. Selection then belongs to settings.
        _section = State(initialValue: section)
        // Freeze whether the setting was opened from a real editor. A shelf
        // cover cannot gain permission when navigation changes underneath it.
        _paperVisit = State(initialValue: paperVisit)
        self.save = save
        self.returnToDesk = returnToDesk
        self.open = open
        self.showBoard = showBoard
        self.suggest = suggest
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("writeAppearance") private var appearance = "system"
    @AppStorage("pencilTap") private var pencilTap = PencilChoice.system
    @AppStorage("pencilFeedback") private var pencilFeedback = true
    @AppStorage("pencilSqueeze") private var pencilSqueeze = PencilChoice.system
    @AppStorage("fingerDrawing") private var fingerDrawing = false
    @AppStorage("shapeAssist") private var shapes = true
    @AppStorage("lowPower") private var lowPower = false
    @AppStorage("hover") private var hover = true
    @AppStorage("shareLocalPDF") private var shareLocalPDF = false
    @AppStorage("imageOCR") private var images = false
    @AppStorage("inkEngine") private var inkEngine = "pencil"
    @AppStorage("localOCR") private var ocr = false
    @ObservedObject private var documents = DocumentOCR.shared
    @State private var performanceExpanded = false
    @AppStorage("meter") private var meter = false
    @AppStorage("showPerformanceDiagnostics") private var showDiagnostics = false
    @AppStorage("holdToSendScreenshot") private var gesture = false
    @AppStorage("summonAssistant") private var summon = true
    @AppStorage("autoName") private var autoName = true
    @State private var error = ""
    @State private var rename = false
    @State private var pendingName = ""
    @State private var otherBoardsExpanded = false
    @State private var removing: Notebook?
    private struct RestoreReceipt: Equatable {
        let bookID: UUID
        let workspace: String
        let generation: UInt64
        let event = UUID()
    }
    @State private var restored: RestoreReceipt?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var showModelSettings = false
    @State private var clearSamples = false
    @State private var clearingSamples = false
    @State private var samplesCleared = false
    @State private var journal = false
    @State private var tutorial = false
    @State private var measuring = false
    @State private var rebuilding: Task<Void, Never>?
    @State private var scanProgress: Double = 0
    @State private var scanStatus = ""
    @State private var energyRestricted = false
    @State private var confirmRemoval = false
    @AppStorage("focusMode") private var focusMode = false
    @AppStorage("tutorSearchWorkspace") private var tutorSearchWorkspace = false
    @State private var showTrace = false
    @State private var navigateAfterDismiss: DeskPanel?

    private var dark: Bool { scheme == .dark }
    private var accent: Color { Color(uiColor: UIColor(inkHex: dark ? "#9ec3ff" : "#2455ac")) }
    private var canvasColor: Color { Color(uiColor: UIColor(inkHex: dark ? "#17181a" : "#f5f6f7")) }
    private var ink: Color { Color(uiColor: UIColor(inkHex: dark ? "#f5f7fc" : "#26313c")) }
    private var candidates: [Notebook] { library.books.filter { !$0.archived } }
    private var recentRows: [Notebook] {
        let id = !account.workspaceLocked && restored?.workspace == library.workspace
            && restored?.generation == account.generation ? restored?.bookID : nil
        return library.books.filter { $0.archived || $0.id == id }
    }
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
                    HStack(spacing: 6) {
                        topNavigation
                        Menu {
                            Picker(settingText("设置分类"), selection: $section) {
                                ForEach(PreferencePage.allCases, id: \.self) { page in
                                    Label(pageTitle(page), systemImage: page.symbol).tag(page)
                                }
                            }
                        } label: {
                            Image(systemName: "list.bullet").frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(settingText("设置分类"))
                        .accessibilityValue(pageTitle(section))
                        .accessibilityIdentifier("settings-categories")
                        .disabled(account.working || account.workspaceLocked)
                    }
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
        // The dependent send gesture must be disabled regardless of which
        // settings section is currently mounted when summon changes.
        .onChange(of: summon) { _, on in if !on { gesture = false } }
        .onChange(of: section) { _, page in if page != .search { stopRebuilding() } }
        .onChange(of: account.generation) { _, _ in otherBoardsExpanded = false }
        .onChange(of: library.workspace) { _, _ in otherBoardsExpanded = false }
        .onDisappear {
            stopRebuilding()
            guard let target = navigateAfterDismiss else { return }
            navigateAfterDismiss = nil
            open(target)
        }
        .fullScreenCover(isPresented: $journal) {
            WebJournal(account: account, library: library)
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
                .disabled(pendingName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || pendingName.count > 100)
        } message: {
            Text("画板名称最多 100 个字符")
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
        let stoppingImport = account.canStopNotabilityImport
        return HStack(spacing: 10) {
            Button {
                guard returnToDesk() else { error = board.issue ?? settingText("保存失败"); return }
                if account.canCancel { account.cancelOperation() }
                dismiss()
            } label: {
                if stoppingImport {
                    Label {
                        Text("停止导入并返回", tableName: "Sync")
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold))
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44).settingsGlass(lowPower: lowPower)
                } else {
                    Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold))
                        .frame(width: 44, height: 44).settingsGlass(lowPower: lowPower)
                }
            }
            .accessibilityLabel(stoppingImport ? String(localized: "停止导入并返回", table: "Sync") : settingText("返回"))
            .accessibilityIdentifier("settings-close")
            Text(settingText("设置")).font(.title.bold()).accessibilityAddTraits(.isHeader)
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
                withAnimation(reduceMotion || lowPower ? nil : .easeOut(duration: 0.24)) { reader.scrollTo(page, anchor: .center) }
            }
        }
    }

    private func pageTitle(_ page: PreferencePage) -> String {
        settingText(paperVisit.fromShelf && page == .paper ? "外观" : page.rawValue)
    }

    private func pageButton(_ page: PreferencePage, expanded: Bool) -> some View {
        let selected = page == section
        return Button {
            withAnimation(reduceMotion || lowPower ? nil : .easeOut(duration: 0.18)) { section = page }
        } label: {
            HStack(spacing: 10) {
                if expanded { Image(systemName: page.symbol).frame(width: 19) }
                Text(pageTitle(page)).font(.subheadline.weight(selected ? .semibold : .medium))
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
                case .writing: writingSettings
                case .voice: SettingsCard { VoicePreferences(voice: board.voice) }
                case .about: aboutSettings
                case .paper: paperSettings
                case .performance: performanceSettings
                case .boards: boardSettings
                case .tutor:
                    modelEntry
                    LiveVoiceSettings()
                    card("助教与隐私") {
                        note("在模型设置中核对接收方。提问前可点助教顶部的资料范围，查看将使用的画面或切换为仅文字。")
                    }
                    tutorControls
                case .search: searchSettings
                case .account:
                    AccountPanel(account: account, library: library) { copy in
                        guard !account.workspaceLocked, !account.working, library.workspaceIsReadable,
                              library.books.contains(copy), !copy.archived else { throw CloudFailure.identity }
                        try persist()
                        try library.open(copy)
                        showBoard()
                        dismiss()
                    }
                }
            }
            .padding(3)
            .padding(.bottom, 28)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .scrollIndicators(.hidden)
        .accessibilityIdentifier("settings-content-" + section.symbol)
        .id(section)
    }

    @ViewBuilder private var paperSettings: some View {
        card("应用外观") {
            selection("外观", appearanceLabel) {
                ForEach(appearanceOptions, id: \.self) { option in
                    let label = option == "system" ? "跟随系统" : (option == "light" ? "浅色" : "深色")
                    choice(label, active: option == appearance) { appearance = option }
                }
            }
            note("这是整个应用的外观设置。选择跟随外观底色的画板也会随外观显示。")
        }
        if paperVisit.fromShelf {
            note("要更改纸纹或底色，请先打开需要调整的画板，再进入设置。")
                .accessibilityIdentifier("settings-paper-open-board")
        } else if let target = paperVisit.target(board: board, account: account, library: library) {
            card("当前画板") {
                Text(verbatim: library.current.name).font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings-paper-book")
                if let page = target.pageIndex {
                    Text(String(format: settingText(target.isReserve ? "第 %lld 页（备用页）" : "第 %lld 页"), Int64(page + 1)))
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("settings-paper-page")
                    if target.isReserve {
                        note("更改这张备用页的纹理会将它加入笔记。")
                    }
                    note("纹理只改变本页，底色应用于整本笔记。")
                } else {
                    note("纹理和底色应用于当前无限白板。")
                }
                selection(target.pageIndex == nil ? "画板纹理" : "本页纹理", board.currentPaper.pattern.rawValue) {
                    ForEach(Paper.Pattern.allCases, id: \.self) { option in
                        choice(option.rawValue, active: board.currentPaper.pattern == option) {
                            paperVisit.setPattern(option, rendered: target, board: board, account: account, library: library)
                        }
                    }
                }
                selection(target.pageIndex == nil ? "画板底色" : "整本底色", board.paper.tone.rawValue) {
                    ForEach(Paper.Tone.allCases, id: \.self) { option in
                        choice(option.rawValue, active: board.paper.tone == option) {
                            paperVisit.setTone(option, rendered: target, board: board, account: account, library: library)
                        }
                    }
                }
                SettingsPaperPreview(paper: board.currentPaper, scheme: scheme).frame(height: 90)
            }
        } else {
            note("当前画板暂时无法更改纸张，请先返回画板。")
                .accessibilityIdentifier("settings-paper-unavailable")
        }
    }

    @ViewBuilder private var writingSettings: some View {
        card("书写与移动") {
            selection("双击笔身", pencilTap.rawValue) {
                ForEach(PencilChoice.allCases, id: \.self) { item in
                    Button(settingText(item.rawValue)) { pencilTap = item }
                }
            }
            if #available(iOS 17.5, *), UIDevice.current.userInterfaceIdiom == .pad {
                toggle("Apple Pencil 操作触觉反馈", $pencilFeedback)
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
            toggle("提示进入专注模式", $focusMode).accessibilityIdentifier("settings-focus")
            note("文件居中停留 20 秒后，轻点「专注」隐藏画板上的其他内容。画笔、橡皮和套索仍可使用。轻点「退出专注」或双指大幅捏合即可返回。")
        }
    }

    @ViewBuilder private var aboutSettings: some View {
        VersionSettings()
        card("使用帮助") {
            row("在这里可以重新打开使用教程。", action: "查看使用教程", id: "settings-tutorial") { tutorial = true }
        }
        card("最新更新") {
            row("查看最近更新和功能变化。", action: "查看更新日志", id: "settings-journal") { journal = true }
        }
        card("开发者选项") {
            // Sampling keeps its own saved state. A collapsed group must never
            // hide how to stop an active measurement.
            if meter && !performanceExpanded {
                action("停止采样") { meter = false; board.meter.enabled = false }
            }
            DisclosureGroup(settingText("性能诊断"), isExpanded: $performanceExpanded) {
                action("采样与笔迹追踪") { showTrace = true }
                toggle("显示性能诊断", $showDiagnostics)
                    .accessibilityIdentifier("performance-toggle")
                performanceDetails
            }
        }
    }

    @ViewBuilder private var performanceSettings: some View {
        card("性能") {
            toggle("省电模式", $lowPower)
            Divider()
            toggle("悬停笔尖", $hover).disabled(lowPower)
            note("双击和挤压按系统偏好执行，具体功能取决于 Apple Pencil 和 iPad 型号。")
            // Sampling keeps its own saved state. Keep how to stop an active
            // measurement visible even though diagnostics live on About.
            if meter {
                action("停止采样") { meter = false; board.meter.enabled = false }
            }
        }
        card("设备日志") {
            note("系统可能在下次启动后才提供崩溃摘要。报告仅在确认后发送。")
            DeviceReportButton(board: board)
        }
    }

    @ViewBuilder private var performanceDetails: some View {
        note("返回画板书写、平移或缩放，再来这里查看。刷新回调间隔不等于笔尖到屏幕的延迟。")
        HStack {
            action(meter ? "停止采样" : "开始采样", primary: !meter) {
                if meter { meter = false; board.meter.enabled = false }
                else { board.meter.reset(); meter = true; board.meter.enabled = true; dismiss() }
            }
            if !board.meter.intervals.isEmpty || !board.meter.inputSamples.isEmpty || PerformanceArchive.previous != nil {
                action("清除记录") { board.meter.reset(clearArchive: true); measuring.toggle() }
            }
        }
        if showDiagnostics {
            PerformanceDiagnostics(board: board, limited: lowPower).id(measuring)
            if NotebookChunkLab.enabled && !account.workspaceLocked && !library.books.isEmpty {
                ChunkLabPanel(book: library.current, scope: library.workspace)
                    .id(library.workspace + ":" + library.current.id.uuidString + ":" + String(account.generation))
            }
        }
        let report = SettingsSample(board.meter.intervals)
        if report.frames > 0 {
            VStack(spacing: 10) {
                LabeledContent(settingText("累计画板更新"), value: String(board.meter.changedFrameCount))
                LabeledContent(settingText("近期帧间隔样本"), value: String(report.frames))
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

    private var modelEntry: some View {
        SettingsCard {
            TutorModelSettingsEntry(account: account, presented: showModelSettings) {
                showModelSettings = true
            }
        }
    }

    private var tutorControls: some View {
        card("AI 与画布助教") {
            toggle("检索工作区资料", $tutorSearchWorkspace)
                .accessibilityIdentifier("settings-tutor-workspace-scope")
            note("普通提问默认提供当前画板目录，助教按需读取。开启此项还会从同一工作区的其他画板查找相关摘录。圈选和仅文字模式除外。")
            Divider()
            toggle("画小团团打开助教", $summon)
                .accessibilityIdentifier("settings-tutor-summon")
            toggle("继续按住，发送画布截图", $gesture).disabled(!summon)
                .accessibilityIdentifier("settings-tutor-hold-screenshot")
            note("开启后，画小团团并持续按住会将当前画布截图发送给助教。提示出现后松手即可取消。")
        }
    }

    /// Keep the model status shortcut on the board page. The detailed shared
    /// privacy and gesture settings live in one section, with a direct route.
    private var tutorSettingsLink: some View {
        SettingsCard {
            Button {
                withAnimation(reduceMotion || lowPower ? nil : .easeOut(duration: 0.18)) { section = .tutor }
            } label: {
                HStack(spacing: 12) {
                    Label(settingText(PreferencePage.tutor.rawValue), systemImage: PreferencePage.tutor.symbol)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(account.working || account.workspaceLocked)
            .accessibilityIdentifier("settings-open-tutor-privacy")
        }
    }

    @ViewBuilder private var boardSettings: some View {
        modelEntry
        tutorSettingsLink
        card("画板") {
            toggle("自动命名", $autoName)
            note("新画板用第一段文字或文件名命名。自己改过的名字会保留。")
            action("根据当前画面建议名称") { dismiss(); suggest() }
            DisclosureGroup(settingText("讲义存储选项")) {
                toggle("在本机合并相同的 PDF 原件", $shareLocalPDF)
                note("完整保存时，同一空间内相同的 1 MiB 以上 PDF 共用原件。原生导出仍包含原件。降级前请导出备份。")
            }
        }
        SettingsCard(String(localized: "系统集成")) {
            SystemPreferences(book: library.current)
            NotebookShortcutPreference(library: library, account: account)
        }
        // Settings remains an alternate management route. Keep the current
        // notebook and recovery visible; do not lay out an entire large shelf
        // until the user explicitly asks for that rarely needed list.
        let otherBoards = candidates.filter { $0.id != library.current.id }
        if otherBoards.count > 6 {
            if let current = candidates.first(where: { $0.id == library.current.id }) {
                SettingsCard { boardRow(current) }
            }
            SettingsCard {
                DisclosureGroup(settingText("画板列表"), isExpanded: $otherBoardsExpanded) {
                    if otherBoardsExpanded {
                        ForEach(otherBoards) { item in
                            Divider()
                            boardRow(item)
                        }
                    }
                }
                // Do not put an identifier on the whole DisclosureGroup:
                // SwiftUI propagates it to the expanded board action buttons,
                // replacing their individual notebook identifiers.
            }
        } else {
            card("画板列表") {
                ForEach(candidates) { item in
                    Divider()
                    boardRow(item)
                }
            }
        }
        let rows = recentRows
        if !rows.isEmpty {
            card("最近移除") {
                ForEach(rows) { item in
                    ZStack(alignment: .leading) {
                        if item.archived {
                            HStack {
                                Text(item.name).lineLimit(2)
                                Spacer()
                                action("恢复") { restoreRemoved(item) }
                                    .accessibilityValue(Text(verbatim: item.name))
                                    .accessibilityIdentifier("settings-restore-\(item.id)")
                            }
                        } else {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.name).lineLimit(2)
                                Label(settingText("已恢复到画板列表"), systemImage: "checkmark.circle.fill")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            .accessibilityElement(children: .combine)
                            .transition(.opacity)
                        }
                    }
                    .animation(reduceMotion || lowPower ? nil : .easeOut(duration: 0.15), value: item.archived)
                }
            }
            // Keep the confirmation readable while VoiceOver explores the list.
            .task(id: voiceOver ? nil : restored) { [restored, voiceOver] in
                guard let receipt = restored, !voiceOver else { return }
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                guard !Task.isCancelled, self.restored == receipt else { return }
                self.restored = nil
            }
            .onDisappear { restored = nil }
        }
    }

    private func restoreRemoved(_ item: Notebook) {
        attempt {
            guard item.archived, !account.workspaceLocked, library.workspaceIsReadable else { throw CloudFailure.identity }
            try library.restoreToShelf(item)
            restored = RestoreReceipt(bookID: item.id, workspace: library.workspace, generation: account.generation)
            if voiceOver {
                UIAccessibility.post(notification: .announcement, argument: settingText("已恢复到画板列表"))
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
                    action("打开") {
                        attempt {
                            try persist()
                            try library.open(item)
                            showBoard()
                            dismiss()
                        }
                    }.accessibilityIdentifier("settings-open-\(item.id)")
                }
                Spacer()
                Button(settingText("移除"), role: .destructive) { removing = item }
                    .frame(minWidth: 44, minHeight: 44).accessibilityValue(Text(item.name))
                    .accessibilityIdentifier("settings-remove-\(item.id)")
            }
        }
    }

    @ViewBuilder private var searchSettings: some View {
        InkPreferences(book: library.current, paused: lowPower || energyRestricted)
            .id(library.current.id)
            .disabled(rebuilding != nil)
        card("全局搜索") {
            toggle("手写搜索", $ocr)
                .onChange(of: ocr) { _, _ in stopRebuilding(); scanStatus = "" }
            toggle("识别图片与扫描件", $images)
                .onChange(of: images) { _, _ in stopRebuilding(); scanStatus = "" }
            if images { note("按需下载 PaddleOCR 与检测器。识别和索引均在本机完成。") }
            if ocr || images {
                DocumentOCRStatus()
                if lowPower || energyRestricted { note("识别已暂停，仍可查找已有索引。") }
                if rebuilding != nil {
                    ProgressView(value: scanProgress)
                    action("停止") { stopRebuilding() }
                } else {
                    HStack {
                        action("重建索引", primary: true) { rebuild() }.disabled(lowPower || energyRestricted || !documents.ready)
                        action("清除缓存") {
                            Task {
                                do { try await BoardSearchIndex.shared.clearIndex()
                                    scanStatus = settingText("缓存已清除，下次查询会重新识别。")
                                } catch { scanStatus = error.localizedDescription }
                            }
                        }
                    }
                }
                if !scanStatus.isEmpty { Text(scanStatus).font(.footnote).foregroundStyle(.secondary) }
            } else {
                note("关闭后仍可查找画板名称、文字和文档内容。")
                if let issue = documents.error { Text(issue) }
            }
            action("搜索画板") { leave(.search) }.disabled(rebuilding != nil)
            if SearchModel.allCases.flatMap(SearchAsset.suite).contains(where: { FileManager.default.fileExists(atPath: $0.url.path) }) {
                Button(settingText("删除识别文件"), role: .destructive) { confirmRemoval = true }
                    .disabled(rebuilding != nil)
                    .confirmationDialog(settingText("删除已下载的模型和识别缓存？"), isPresented: $confirmRemoval, titleVisibility: .visible) {
                        Button(settingText("删除识别文件"), role: .destructive) {
                            ocr = false
                            images = false
                            if ["small", "medium"].contains(inkEngine) { inkEngine = "pencil" }
                            Task {
                                do {
                                    try await BoardSearchIndex.shared.removeModels()
                                } catch { self.error = error.localizedDescription }
                            }
                        }
                    }
            }
        }
        SettingsCard {
            DisclosureGroup(settingText("旧版手写样本")) {
                note("此版本已停止采样。清除旧版纠错和书写节奏不会删除笔迹。")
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
        scanStatus = ""
    }

    private func rebuild() {
        guard save() else { error = board.issue ?? settingText("保存失败"); return }
        guard ocr || images, !lowPower, !energyRestricted, rebuilding == nil else { return }
        let items = candidates
        scanProgress = 0
        scanStatus = ""
        rebuilding = Task { @MainActor in
            defer { if !Task.isCancelled { rebuilding = nil } }
            let worker = BoardSearchIndex.shared
            do {
                try Task.checkCancellation()
                for (i, book) in items.enumerated() {
                    try Task.checkCancellation()
                    scanStatus = settingText("正在建立索引") + " · " + String(i + 1) + "/" + String(items.count)
                    try await worker.rebuild(book)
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
                Text(settingText(title)).foregroundStyle(accent).frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
        }.buttonStyle(.plain)
    }

    private func selection<Items: View>(_ label: String, _ current: String, @ViewBuilder items: () -> Items) -> some View {
        let layout = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Text(settingText(label)).frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            Menu(content: items) {
                HStack(spacing: 10) {
                    Text(settingText(current)).font(.subheadline.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold))
                }
                .padding(.horizontal, 15).padding(.vertical, 6)
                .frame(minWidth: 135, minHeight: 44)
                .settingsGlass(lowPower: lowPower)
            }
            .accessibilityLabel(settingText(label))
            .accessibilityValue(settingText(current))
            .menuIndicator(.hidden)
        }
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

/// A single settings entry. Its subtitle describes the selected source, never connectivity.
private struct TutorModelSettingsEntry: View {
    @ObservedObject var account: CloudAccount
    let presented: Bool
    let open: () -> Void

    private struct Identity: Equatable {
        let scope: String
        let generation: UInt64
        let locked: Bool
        let managed: Bool
    }

    @State private var loaded: Identity?
    @State private var source: LocalizedStringKey?
    @State private var model: String?

    private var identity: Identity {
        Identity(scope: TutorVault.scope(subject: account.subject, personal: account.inAccountWorkspace),
                 generation: account.generation, locked: account.workspaceLocked,
                 managed: account.isAdmin && account.inAccountWorkspace)
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Image(systemName: "cpu").accessibilityHidden(true)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text("AI 模型").font(.body.weight(.medium))
                    if loaded == identity, !identity.locked, let source {
                        Text(source).foregroundStyle(.secondary)
                        if let model {
                            Text(verbatim: model)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .privacySensitive()
                        }
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(account.workspaceLocked)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings-ai-models")
        .task(id: identity) { refresh() }
        .onChange(of: presented) { _, isPresented in if !isPresented { refresh() } }
    }

    private func refresh() {
        let current = identity
        model = nil
        if current.locked {
            source = nil
        } else if TutorModelChoice.read(current.scope) == .apple {
            source = "Apple 本机模型"
        } else if current.managed {
            source = "管理员默认模型"
        } else {
            do {
                let saved = try TutorVault.read(current.scope)
                source = saved == nil ? "尚未设置自定义模型" : "自定义模型"
                model = saved?.assistant
            } catch {
                source = "暂时无法读取 AI 模型设置"
            }
        }
        loaded = current
    }
}

private struct SettingsPaperPreview: View {
    let paper: Paper
    let scheme: ColorScheme
    var body: some View {
        ZStack(alignment: .leading) {
            SettingsPaper(paper: paper, scheme: scheme)
            Text(verbatim: "Goodnotebility").lineLimit(1).minimumScaleFactor(0.7).font(.system(size: 24, weight: .medium, design: .rounded))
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
