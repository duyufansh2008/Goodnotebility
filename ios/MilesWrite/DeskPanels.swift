import SwiftUI
import PencilKit

extension WritingDesk {
    @ViewBuilder
    func sheet(_ target: DeskPanel) -> some View {
        switch target {
        case .library: booksPanel
        case .journal: WebJournal(account: account, notebooks: library.books.filter { !$0.archived })
        case .recognition:
            if let selected = board.inkSelection {
                let box = selected.bounds
                InkRecognition(drawing: selected, rect: box, workspace: library.workspace) { text in
                    let rect = CGRect(x: box.minX, y: box.maxY + 14,
                                      width: max(220, min(760, box.width)), height: max(60, box.height))
                    board.apply(BoardBlock(kind: .text, title: String(text.prefix(32)), frame: rect,
                                           text: text, color: board.tools.textColor ?? "#282828",
                                           size: board.tools.textSize ?? 20), centerNew: false)
                }
            }
        case .search:
            BoardSearch(books: library.books.filter { !$0.archived }, navigate: { book, point, id, page in
                let focus = Destination(point: point, block: id, page: page)
                if book.id == self.book.id { navigate(focus) }
                else {
                    perform {
                        destination = focus
                        try library.open(book)
                    }
                }
            }, ask: { if !tutorVisible { showTutor(auto: false) } })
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
        case .help: SettingsTutorial()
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
