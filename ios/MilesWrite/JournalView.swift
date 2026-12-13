import SwiftUI

struct WebJournal: View {
    @ObservedObject var account: CloudAccount
    var notebooks: [Notebook] = []
    @StateObject private var model = JournalModel()
    @Environment(\.dismiss) private var dismiss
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
            .overlay(alignment: .trailing) { if writable { tools } }
            .overlay(alignment: .bottomLeading) { if writable { edits } }
            .tint(Color(UIColor(inkHex: "#164b8a")))
            .preferredColorScheme(.light)
            .interactiveDismissDisabled(model.canUndo || model.saving)
            .task(id: account.subject) {
                if let language = JournalLanguage(rawValue: preferred), model.language != language {
                    model.language = language
                }
                await model.activate(account)
            }
            .onChange(of: preferred) { _, name in model.language = JournalLanguage(rawValue: name) ?? .system }
            .sheet(isPresented: $settings) { preferences }
            .sheet(isPresented: $history) { JournalHistory(subject: account.subject, notebooks: notebooks) }
            .sheet(item: $model.editing) { item in JournalEditor(model: model, draft: item) }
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
            HStack(spacing: 7) {
                control("home", "返回主页") {
                    if model.canUndo { leaving = true } else { dismiss() }
                }.deskMaterial().disabled(model.saving)
                Menu {
                    Button("返回最新条目", systemImage: "arrow.up.to.line") { reset += 1 }
                    Button("显示设置", systemImage: "gearshape") { settings = true }
                    if !account.subject.isEmpty {
                        Button("重新同步", systemImage: "arrow.clockwise") { Task { await model.refresh(account) } }
                            .disabled(model.saving || model.canUndo)
                    }
                } label: {
                    HStack {
                        Text("更新日志").lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.down").font(.system(size: 12))
                    }
                    .font(.system(size: 15))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 18).frame(width: 140, height: 46).deskMaterial()
                }
            }
            Text(model.status).font(.system(size: 12)).foregroundStyle(Color(UIColor(inkHex: "#455567")))
                .accessibilityIdentifier("journal-status").allowsHitTesting(false)
        }
        .padding(.leading, 16).padding(.top, 14)
    }

    private var trailing: some View {
        VStack(spacing: 10) {
            control("settings", "设置") { settings = true }.deskMaterial()
            if !notebooks.isEmpty {
                control("history", "助教历史对话") { history = true }.deskMaterial()
            }
        }
        .padding(14)
    }

    private var tools: some View {
        VStack(spacing: 0) {
            ForEach(JournalTool.allCases, id: \.self) { item in
                let chosen = model.tool == item
                Button {
                    if chosen && item != .text && item != .move { selectingPen = true }
                    model.tool = item
                } label: {
                    DeskIcon(item.webIcon, size: 24)
                        .frame(width: 48, height: 48)
                        .foregroundStyle(chosen ? Color(UIColor(inkHex: "#164b8a")) : Color.primary)
                        .background(chosen ? Color(UIColor(inkHex: "#cbdff1")).opacity(0.74) : .clear, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.rawValue)
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        .padding(4).deskMaterial().padding(.trailing, 14)
        .disabled(model.saving)
        .popover(isPresented: $selectingPen) {
            JournalBrush(model: model).padding().frame(width: 280)
                .presentationCompactAdaptation(.popover)
        }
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
                .frame(width: 46, height: 46).contentShape(Circle())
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
                    if !account.subject.isEmpty {
                        Button("重新同步", systemImage: "arrow.clockwise") {
                            settings = false
                            Task { await model.refresh(account) }
                        }.disabled(model.saving || model.canUndo)
                    }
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

private struct JournalBrush: View {
    @ObservedObject var model: JournalModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading) {
            Text(model.tool.rawValue).font(.headline)
            switch model.tool {
            case .pencil:
                slider("粗细", $model.settings.pen, 0.6...18)
                swatch("墨水", $model.settings.penColor)
            case .marker:
                slider("粗细", $model.settings.marker, 3...48)
                slider("角度", $model.settings.angle, 0...180)
                swatch("颜色", $model.settings.markerColor)
            case .eraser:
                slider("粗细", $model.settings.eraser, 4...80)
            default: EmptyView()
            }
        }
    }

    private func slider(_ label: String, _ value: Binding<CGFloat>, _ range: ClosedRange<CGFloat>) -> some View {
        Slider(value: value, in: range, onEditingChanged: { active in if !active { dismiss() } })
            .accessibilityLabel(label)
    }

    private func swatch(_ label: String, _ value: Binding<String>) -> some View {
        ColorPicker(label, selection: Binding(get: { Color(UIColor(inkHex: value.wrappedValue)) },
                                             set: { value.wrappedValue = UIColor($0).inkHex }), supportsOpacity: false)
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
                    TextEditor(text: $draft.text).frame(minHeight: 175)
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
    let subject: String
    let notebooks: [Notebook]
    @State private var histories: [UUID: [TutorThread]] = [:]
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(notebooks) { notebook in
                    if let conversations = histories[notebook.id], !conversations.isEmpty {
                        Section(notebook.name) {
                            ForEach(conversations) { thread in
                                NavigationLink(thread.title) {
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
            .overlay {
                if histories.values.allSatisfy(\.isEmpty) {
                    ContentUnavailableView(failure ?? "还没有历史对话", systemImage: "clock")
                }
            }
            .navigationTitle("助教历史对话")
            .toolbar { Button("关闭") { dismiss() } }
            .task {
                do {
                    for book in notebooks {
                        try Task.checkCancellation()
                        histories[book.id] = try TutorThread.load(subject + ":" + book.id.uuidString)
                    }
                } catch { failure = error.localizedDescription }
            }
        }
    }
}
