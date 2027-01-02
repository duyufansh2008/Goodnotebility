import SwiftUI

struct WebJournal: View {
    @ObservedObject var account: CloudAccount
    var library: Library? = nil
    @StateObject private var model = JournalModel()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage("fingerDrawing") private var fingerDrawing = false
    @AppStorage("journal-language") private var preferred = JournalLanguage.system.rawValue
    @State private var reset = 0
    @State private var settings = false
    @State private var history = false
    @State private var leaving = false
    @State private var publishing = false
    @State private var selectingPen = false

    private var writable: Bool { account.isAdmin && model.writable }

    var body: some View {
        JournalCanvas(model: model, fingerDrawing: fingerDrawing, reset: reset)
            .ignoresSafeArea()
            .overlay(alignment: .topLeading) { leading }
            .overlay(alignment: .topTrailing) { trailing }
            .overlay {
                if selectingPen, writable {
                    Color.clear.contentShape(Rectangle()).onTapGesture { selectingPen = false }
                }
            }
            .overlay(alignment: .trailing) {
                if writable {
                    HStack(alignment: .top, spacing: 10) {
                        if selectingPen {
                            let slot = JournalTool.allCases.firstIndex(of: model.tool) ?? 0
                            InkPalette(settings: $model.settings, finger: $fingerDrawing,
                                       tool: model.tool.instrument, paper: .plain, width: 194,
                                       supportsStrokeErase: false) { selectingPen = false }
                                .offset(y: min(130, max(0, CGFloat(slot) * 48 - 18)))
                        }
                        tools
                    }
                }
            }
            .overlay(alignment: .bottomLeading) { if writable { edits } }
            .tint(Color(UIColor(inkHex: "#164b8a")))
            .preferredColorScheme(.light)
            .statusBarHidden(true)
            .interactiveDismissDisabled(model.canUndo || model.saving)
            .task(id: account.journalSubject) {
                if let language = JournalLanguage(rawValue: preferred), model.language != language {
                    model.language = language
                }
                await model.activate(account)
            }
            .task(id: phase) {
                guard phase == .active else { return }
                while !Task.isCancelled {
                    await model.updateSnapshot(account)
                    do { try await Task.sleep(for: .seconds(900)) } catch { return }
                }
            }
            .onChange(of: preferred) { _, name in model.language = JournalLanguage(rawValue: name) ?? .system }
            .sheet(isPresented: $settings) { preferences }
            .sheet(isPresented: $history) {
                if let library {
                    JournalHistory(account: account, library: library)
                }
            }
            .sheet(item: $model.editing) { item in JournalEditor(model: model, draft: item) }
            .fullScreenCover(item: $model.reading) { item in
                JournalDocument(item: item)
            }
            .confirmationDialog("离开并放弃尚未发布的更改？", isPresented: $leaving, titleVisibility: .visible) {
                Button("放弃更改", role: .destructive) { dismiss() }
            }
            .confirmationDialog("将改动发布到所有账户共享的更新日志？", isPresented: $publishing, titleVisibility: .visible) {
                Button("发布更改") { Task { await model.save(account) } }
            }
            .alert("更新日志", isPresented: Binding(get: { model.failure != nil },
                                                 set: { if !$0 { model.failure = nil } })) {
                Button("好") { model.failure = nil }
            } message: { Text(model.failure ?? "") }
    }

    private var leading: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                control("home", "返回主页") {
                    if model.canUndo { leaving = true } else { dismiss() }
                }.deskMaterial().disabled(model.saving)
                Menu {
                    Button("返回最新条目", systemImage: "arrow.up.to.line") { reset += 1 }
                    Button("显示设置", systemImage: "gearshape") { settings = true }
                    Button("重新同步", systemImage: "arrow.clockwise") { sync() }
                        .disabled(model.saving || model.canUndo || model.canRedo || model.updatingSnapshot)
                } label: {
                    HStack {
                        Text("设置").lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.down").font(.system(size: 12))
                    }
                    .font(.system(size: 15))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 20).frame(width: 147, height: 48).deskMaterial()
                }
            }
            Text(model.status).font(.system(size: 12)).foregroundStyle(Color(UIColor(inkHex: "#455567")))
                .accessibilityIdentifier("journal-status").allowsHitTesting(false)
        }
        .padding(.leading, 14).padding(.top, 14)
    }

    private var trailing: some View {
        VStack(spacing: 10) {
            control("settings", "设置") { settings = true }.deskMaterial()
            if library != nil {
                control("history", "助教历史对话") { history = true }.deskMaterial()
            }
        }
        .padding(14)
    }

    private func sync() {
        Task { await model.refresh(account) }
        Task { await model.updateSnapshot(account, manual: true) }
    }

    private var tools: some View {
        VStack(spacing: 0) {
            ForEach(JournalTool.allCases, id: \.self) { item in
                let chosen = model.tool == item
                Button {
                    selectingPen = item != .move && (!chosen || !selectingPen)
                    model.tool = item
                } label: {
                    DeskIcon(item.webIcon, size: 24)
                        .frame(width: 48, height: 48)
                        .foregroundStyle(chosen ? Color(UIColor(inkHex: "#20569b")) : Color.primary)
                        .background { if chosen { Lens() } }
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.rawValue)
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        .padding(4).deskMaterial().padding(.trailing, 14)
        .disabled(model.saving)

    }

    private var edits: some View {
        HStack(spacing: 0) {
            control("undo", "撤销") { model.undo() }.disabled(!model.canUndo)
            control("redo", "重做") { model.redo() }.disabled(!model.canRedo)
            Button("发布") { publishing = true }.padding(.horizontal, 12)
                .disabled(!model.canUndo)
        }
        .padding(2).deskMaterial().padding(16)
        .disabled(model.saving)
    }

    private func control(_ icon: String, _ hint: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            DeskIcon(icon, size: 20)
                .frame(width: 44, height: 44).contentShape(Circle())
        }.buttonStyle(.plain).accessibilityLabel(hint)
    }

    private var preferences: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("更新日志语言", selection: $preferred) {
                        ForEach(JournalLanguage.allCases, id: \.rawValue) { language in
                            Text(language.rawValue).tag(language.rawValue)
                        }
                    }
                    Button("返回最新条目", systemImage: "arrow.up.to.line") {
                        reset += 1
                        settings = false
                    }
                    Button("重新同步", systemImage: "arrow.clockwise") {
                        settings = false
                        sync()
                    }.disabled(model.saving || model.canUndo || model.canRedo || model.updatingSnapshot)
                }
                if writable {
                    Section {
                        Toggle("单指书写", isOn: $fingerDrawing)
                    } footer: {
                        Text("点按文字工具，再点按原文即可编辑。点按空白处添加文字。再次点按画笔调整粗细和颜色。发布前可以撤销。")
                    }
                }
            }
            .navigationTitle("更新日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { settings = false } }
        }.presentationDetents([.medium, .large])
    }
}

private struct JournalDocument: View {
    @State var item: BoardBlock
    var body: some View {
        DocumentReader(block: $item)
    }
}

private struct JournalEditor: View {
    @ObservedObject var model: JournalModel
    @State var draft: BoardBlock
    @Environment(\.dismiss) private var dismiss
    @State private var deleting = false

    var body: some View {
        NavigationStack {
            Form {
                Section("原文") {
                    TextEditor(text: $draft.text).studyWritingTools().frame(minHeight: 175)
                    if draft.text.utf16.count > 16000 { Text("文字超过 16000 字符").foregroundStyle(.red) }
                }
                Section("排版") {
                    Slider(value: $draft.size, in: 8...96, step: 1).accessibilityLabel("字号")
                    Slider(value: $draft.frame.size.width, in: 32...4096).accessibilityLabel("文字宽度")
                    ColorPicker("颜色", selection: Binding(get: { Color(UIColor(inkHex: draft.color)) },
                                                        set: { draft.color = UIColor($0).inkHex }), supportsOpacity: false)
                    HStack {
                        Text("X")
                        TextField("横坐标", value: Binding<Double>(get: { Double(draft.frame.minX) },
                                   set: { draft.frame.origin.x = CGFloat($0) }), format: .number)
                        Text("Y")
                        TextField("纵坐标", value: Binding<Double>(get: { Double(draft.frame.minY) },
                                   set: { draft.frame.origin.y = CGFloat($0) }), format: .number)
                    }
                }
                if model.board.blocks.contains(where: { $0.id == draft.id }) {
                    Button("删除文字", role: .destructive) { deleting = true }
                        .confirmationDialog("删除这段文字？", isPresented: $deleting, titleVisibility: .visible) {
                            Button("删除", role: .destructive) { draft.text = ""; model.put(draft) }
                        }
                }
            }
            .navigationTitle("日志文字")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { model.put(draft) }
                        .disabled(draft.text.isEmpty || draft.text.utf16.count > 16000 || !draft.valid)
                }
            }
        }
    }
}

private struct JournalHistory: View {
    @ObservedObject var account: CloudAccount
    @ObservedObject var library: Library
    @Environment(\.dismiss) private var dismiss

    private var scope: JournalTutorHistoryScope? {
        JournalTutorHistoryScope.current(account: account, library: library)
    }

    var body: some View {
        if let scope {
            // A new ownership or notebook snapshot discards the entire stack,
            // including an answer already open in its detail page.
            JournalHistoryList(scope: scope, currentScope: { self.scope })
                .id(scope)
        } else {
            NavigationStack {
                ContentUnavailableView(String(localized: "画板空间切换暂停", table: "Sync"), systemImage: "lock")
                    .navigationTitle("助教历史对话")
                    .toolbar { Button("关闭") { dismiss() } }
            }
        }
    }
}

private struct JournalHistoryList: View {
    let scope: JournalTutorHistoryScope
    let currentScope: @MainActor () -> JournalTutorHistoryScope?
    @State private var result: JournalTutorHistoryScope.Readout?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if currentScope() == scope, let result {
                    ForEach(scope.notebooks) { notebook in
                        if let conversations = result.histories[notebook.id], !conversations.isEmpty {
                            Section(notebook.name) {
                                ForEach(conversations) { thread in
                                    NavigationLink(thread.title) {
                                        if currentScope() == scope {
                                            ScrollView {
                                                LazyVStack(alignment: .leading, spacing: 16) {
                                                    ForEach(thread.turns) { turn in
                                                        Text(turn.question).font(.headline)
                                                        Text(turn.answer).textSelection(.enabled)
                                                    }
                                                }.padding()
                                            }.navigationTitle(thread.title)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .overlay {
                if currentScope() != scope {
                    ContentUnavailableView(String(localized: "画板空间切换暂停", table: "Sync"), systemImage: "lock")
                } else if let result {
                    if result.histories.values.allSatisfy(\.isEmpty) {
                        ContentUnavailableView(result.failure ?? "还没有历史对话", systemImage: "clock")
                    }
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("助教历史对话")
            .toolbar { Button("关闭") { dismiss() } }
            .task {
                do {
                    let loaded = try await scope.read(current: currentScope)
                    guard !Task.isCancelled, currentScope() == scope else { return }
                    result = loaded
                } catch is CancellationError {
                    // An old visit never publishes its answers into a new scope.
                } catch {
                    guard !Task.isCancelled, currentScope() == scope else { return }
                    result = .init(histories: [:], failure: error.localizedDescription)
                }
            }
        }
    }
}
