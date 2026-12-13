import SwiftUI
import PencilKit

extension WritingDesk {
    @ViewBuilder
    func sheet(_ target: DeskPanel) -> some View {
        switch target {
        case .library: booksPanel
        case .settings: settings
        case .search:
            BoardSearch(books: library.books.filter { !$0.archived }) { book, point, id, page in
                let focus = Destination(point: point, block: id, page: page)
                if book.id == self.book.id { navigate(focus) }
                else {
                    perform {
                        destination = focus
                        try library.open(book)
                    }
                }
            }
        case .editor:
            NavigationStack {
                BlockEditor(block: $pending)
                    .navigationTitle(pending.kind == .text ? "文字" : "表格")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("取消") { panel = nil } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") {
                                if pending.kind == .text && pending.title.tutorTrim.isEmpty { pending.title = String(pending.text.prefix(32)) }
                                board.apply(pending)
                                panel = nil
                            }.disabled(pending.kind == .text && pending.text.isEmpty)
                        }
                    }
            }
        case .account:
            AccountPanel(account: account, exportBoard: { (book.name, try exportWeb()) },
                         importBoard: { name, data in
                            let copy = try WebBoard.read(data, viewport: board.canvas.bounds.size)
                            try create(copy, name)
                         })
        case .assistant:
            AssistantPanel(session: account.session, boardID: account.subject + ":" + book.id.uuidString,
                           snapshot: { board.snapshot() }, blocks: { board.blocks },
                           apply: { board.apply($0) })
                .id(account.subject)
                .presentationDetents([.fraction(0.42), .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.42)))
                .presentationDragIndicator(.visible)
        case .scanner:
            ScanCamera { result in
                panel = nil
                if let result { perform { placePDF(try result.get()) } }
            }.ignoresSafeArea()
        case .share:
            if let url = sharing { TutorShareSheet(url: url) }
        case .help: guide
        case .assets:
            NavigationStack {
                List(board.blocks) { item in
                    Button {
                        board.instrument = .move
                        board.selected = item.id
                        board.go(to: CGPoint(x: item.frame.midX, y: item.frame.midY))
                        panel = nil
                    } label: {
                        Label(item.title.isEmpty ? item.kind.rawValue : item.title, systemImage: "doc")
                    }
                }.overlay {
                    if board.blocks.isEmpty { ContentUnavailableView("还没有添加文件", systemImage: "doc") }
                }
                .navigationTitle("画板中的文件")
                .toolbar { Button("关闭") { panel = nil } }
            }
        }
    }

    private var booksPanel: some View {
        NavigationStack {
            List {
                Section {
                    Button("新建画板", systemImage: "plus") { perform { try create(Board()) } }
                    Button("复制当前画板", systemImage: "square.on.square") {
                        perform { try create(board.scene, book.name + " 副本") }
                    }
                }
                ForEach([false, true], id: \.self) { archived in
                    Section(archived ? "最近移除" : "在此设备上") {
                        ForEach(library.books.filter { $0.archived == archived }) { item in
                            Button {
                                perform { try library.open(item); panel = nil }
                            } label: {
                                HStack {
                                    Label(item.name, systemImage: "pencil.and.outline")
                                    Spacer()
                                    if archived { Text("恢复") }
                                    else if item.id == book.id { Image(systemName: "checkmark") }
                                }
                            }
                            .swipeActions {
                                if !archived {
                                    Button("移除", role: .destructive) { perform { try library.archive(item) } }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("所有画板")
            .toolbar { Button("完成") { panel = nil } }
        }
    }

    private var settings: some View {
        NavigationStack {
            Form {
                Section("画板") {
                    Picker("纸张", selection: $board.paper) {
                        ForEach(Paper.allCases, id: \.self) { value in
                            Text(LocalizedStringKey(value.rawValue)).tag(value)
                        }
                    }
                    Toggle("单指书写", isOn: $fingerDrawing)
                    Toggle("停笔整形", isOn: $shapes)
                    Toggle("直尺", isOn: Binding(get: { board.canvas.isRulerActive }, set: { board.canvas.isRulerActive = $0 }))
                }
                Section("Apple Pencil") {
                    Toggle("悬停笔尖", isOn: $hover)
                    Toggle("预测轨迹预览", isOn: $prediction)
                    NavigationLink("采样与笔迹追踪") { TraceDetails(board: board) }
                    Text("双击和挤压按系统偏好执行，具体功能取决于 Apple Pencil 和 iPad 型号。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("性能与搜索") {
                    Toggle("省电模式", isOn: $lowPower)
                    Toggle("采样屏幕刷新率", isOn: $meter)
                    if meter {
                        Text("活动期间 \(board.meter.fps) Hz · 最长间隔 \(Int(board.meter.worst * 1000)) ms")
                        Text("刷新回调间隔不等于笔尖到屏幕的延迟。").font(.footnote)
                    }
                    Toggle("本机手写和图片识别", isOn: $localOCR)
                    Text("省电模式暂停文字识别和额外的笔尖预测层，保留系统书写。").font(.footnote)
                }
                Section("助教") {
                    Toggle("画小团团打开助教", isOn: $gesture)
                    Toggle("允许 AI 建议画板名称", isOn: $autoName)
                    if autoName {
                        Button("根据当前画面建议名称") { panel = nil; nameFromContent() }
                    }
                    Text("提问或请求建议名称时，会将当前可见的画面发送给助教。").font(.footnote)
                }
                Section {
                    NavigationLink("开源许可") {
                        if let url = Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt"),
                           let text = try? String(contentsOf: url, encoding: .utf8) {
                            ScrollView { Text(verbatim: text).font(.footnote).textSelection(.enabled).padding() }
                        }
                    }
                    Link("隐私政策", destination: URL(string: "https://miles.bar/write/Privacy.html")!)
                    Link("服务条款", destination: URL(string: "https://miles.bar/write/Privacy/public")!)
                }
            }
            .navigationTitle("设置")
            .toolbar { Button("完成") { panel = nil } }
        }
    }

    private var guide: some View {
        NavigationStack {
            List {
                Section("书写与移动") {
                    Text("Apple Pencil 直接落笔，单指移动画面。点按手指图标后，单指也能写，双指仍可移动和缩放。")
                    Text("再次点按画笔调整颜色和粗细。画完直线或封闭图形后停顿片刻再抬笔，可自动整形。")
                }
                Section("文件和对象") {
                    Text("按加号添加内容。箭头工具可选择和移动对象，双击打开编辑器或阅读器。")
                    Text("使用原生备份保留页面笔迹和画笔细节。跨端导出会将画笔转换为网页格式。")
                }
                Section("0.2 · 原生预览版") {
                    Text("新增多画板、纸张、文档阅读与批注、手写搜索、文字与表格、助教和单独开启的云备份。")
                    Text("书写层采用 PencilKit，支持合并采样、压力修正、悬停与笔杆角度。iOS 26 使用系统 Liquid Glass。")
                }
                Section("0.1 · 原生书写") { Text("支持本机画板、缩放、撤销和自动保存。") }
            }
            .navigationTitle("使用指南与更新记录")
            .toolbar { Button("完成") { panel = nil } }
        }
    }
}

struct BrushPanel: View {
    @ObservedObject var board: CanvasController
    @Environment(\.dismiss) private var dismiss
    private var width: Binding<CGFloat> {
        switch board.instrument {
        case .marker: return $board.tools.marker
        case .eraser: return $board.tools.eraser
        default: return $board.tools.pen
        }
    }
    private var range: ClosedRange<CGFloat> {
        switch board.instrument {
        case .marker: return 3...48
        case .eraser: return 4...80
        default: return 0.6...18
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                ForEach([Instrument.pen, .marker, .eraser], id: \.self) { item in
                    Button { board.instrument = item } label: {
                        Image(systemName: item.symbol).frame(width: 44, height: 44)
                            .background(board.instrument == item ? Color.accentColor.opacity(0.18) : .clear, in: Circle())
                    }.accessibilityLabel(LocalizedStringKey(item.rawValue))
                }
                Spacer()
                Button("完成") { dismiss() }
            }
            if board.instrument == .eraser {
                Toggle("整笔擦除", isOn: $board.tools.byStroke)
            } else {
                if board.instrument == .pen {
                    Picker("笔型", selection: $board.tools.style) {
                        ForEach(["钢笔", "铅笔", "单线", "毛笔", "蜡笔"], id: \.self) { value in
                            Text(LocalizedStringKey(value)).tag(value)
                        }
                        if #available(iOS 26, *) {
                            Text("芦苇笔").tag("芦苇笔"); Text("水彩").tag("水彩")
                        }
                    }
                }
                HStack {
                    ForEach(["#151716", "#2462D4", "#B93640", "#EBAD36", "#147C62"], id: \.self) { hex in
                        Button { choose(hex); dismiss() } label: {
                            Circle().fill(Color(uiColor: UIColor(inkHex: hex))).frame(width: 32, height: 32)
                        }.accessibilityLabel(hex)
                    }
                    ColorPicker("自定义", selection: Binding(
                        get: { Color(uiColor: board.tools.color(board.instrument, on: board.paper)) },
                        set: { choose(UIColor($0).inkHex) }), supportsOpacity: false).labelsHidden()
                }
                if #available(iOS 26, *) {
                    Text("笔尖角度 \(Int(board.tools.angle))°").font(.caption)
                    Slider(value: $board.tools.angle, in: 0...180) { editing in if !editing { dismiss() } }
                }
            }
            HStack {
                Text("粗细 \(Double(width.wrappedValue).formatted(.number.precision(.fractionLength(1))))")
                Spacer()
                Circle().fill(Color(uiColor: board.tools.color(board.instrument, on: board.paper)))
                    .frame(width: width.wrappedValue, height: width.wrappedValue)
            }.frame(height: 48)
            Slider(value: width, in: range) { editing in if !editing { dismiss() } }
        }.padding(20).frame(width: 282)
        .onAppear { if board.instrument == .move || board.instrument == .lasso { board.instrument = .pen } }
    }
    private func choose(_ hex: String) {
        if board.instrument == .marker { board.tools.markerColor = hex }
        else { board.tools.penColor = hex }
    }
}

struct TraceDetails: View {
    let board: CanvasController
    var body: some View {
        let trace = board.trace.last
        List {
            if let last = trace.samples.last {
                Section("最近一笔") {
                    LabeledContent("采样点", value: String(trace.samples.count))
                    LabeledContent("修正次数", value: String(board.trace.updateCount))
                    LabeledContent("压力", value: Double(last.force).formatted(.percent))
                    LabeledContent("倾角", value: degrees(last.altitude))
                    LabeledContent("方位角", value: degrees(last.azimuth))
                    LabeledContent("侧旋", value: degrees(last.roll))
                    CanvasPlot(samples: trace.samples).frame(height: 140)
                }
            } else { Text("在画板书写一笔后再查看。") }
            Text("折线表示实际采样的压力变化。预测点只用于实时预览。").font(.footnote)
        }.navigationTitle("采样与笔迹追踪")
    }
    private func degrees(_ angle: CGFloat) -> String { String(Int(angle * 180 / .pi)) + "°" }
}

private struct CanvasPlot: View {
    let samples: [InkSample]
    var body: some View {
        SwiftUI.Canvas { context, size in
            var path = Path()
            let step = max(1, samples.count / 1200)
            for i in stride(from: 0, to: samples.count, by: step) {
                let x = CGFloat(i) / CGFloat(max(1, samples.count - 1)) * size.width
                let point = CGPoint(x: x, y: size.height * (1 - samples[i].force))
                if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            context.stroke(path, with: .color(.accentColor), lineWidth: 2)
        }
    }
}
