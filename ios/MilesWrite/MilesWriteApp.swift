import PencilKit
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

@main
struct MilesWriteApp: App {
    @StateObject private var library = Library()
    @StateObject private var account = CloudAccount()
    @State private var target: Destination?

    var body: some Scene {
        WindowGroup {
            WritingDesk(library: library, account: account, book: library.current, destination: $target)
                .id(library.current.id)
                .alert("画板目录", isPresented: Binding(get: { library.problem != nil }, set: { if !$0 { library.problem = nil } })) {
                    Button("知道了") {}
                } message: { Text(library.problem ?? "") }
                .task { try? await account.refresh() }
        }
    }
}

struct Destination {
    let point: CGPoint
    let block: String?
    let page: Int?
}

private struct Canvas: UIViewControllerRepresentable {
    let controller: CanvasController
    let fingerDrawing: Bool
    let prediction, hover, lowPower, meter, shapes, gesture: Bool
    func makeUIViewController(context: Context) -> CanvasController { controller }
    func updateUIViewController(_ c: CanvasController, context: Context) {
        c.setFingerDrawing(fingerDrawing)
        c.trace.observePredictions = prediction && !lowPower
        c.cursor.hoverEnabled = hover && !lowPower
        c.lowPower = lowPower
        c.meter.enabled = meter
        c.shapeAssist = shapes
        c.askGesture = gesture
    }
}

enum DeskPanel: String, Identifiable {
    case library, settings, search, editor, account, assistant, share, scanner, help, assets
    var id: String { rawValue }
}

struct WritingDesk: View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.horizontalSizeClass) private var width
    @AppStorage("fingerDrawing") var fingerDrawing = false
    @AppStorage("shapeAssist") var shapes = true
    @AppStorage("lowPower") var lowPower = false
    @AppStorage("hover") var hover = true
    @AppStorage("prediction") var prediction = true
    @AppStorage("localOCR") var localOCR = false
    @AppStorage("meter") var meter = false
    @AppStorage("askGesture") var gesture = false
    @AppStorage("autoName") var autoName = false
    @ObservedObject var library: Library
    @ObservedObject var account: CloudAccount
    let book: Notebook
    @Binding var destination: Destination?
    @StateObject var board: CanvasController
    @State var panel: DeskPanel?
    @State var pending = BoardBlock(kind: .text)
    @State var sharing: URL?
    @State var reading = false
    @State var importing = false
    @State var busy = false
    @State var rename = false
    @State var title = ""
    @State var sharingFolder = UUID().uuidString
    @State var staged: BoardBlock?

    let accent = Color(red: 0.12, green: 0.32, blue: 0.79)

    init(library: Library, account: CloudAccount, book: Notebook, destination: Binding<Destination?>) {
        self.library = library
        self.account = account
        self.book = book
        self._destination = destination
        _board = StateObject(wrappedValue: CanvasController(store: book.store))
    }

    var body: some View {
        desk
            .sheet(item: $panel, onDismiss: cleanShare) { sheet($0) }
            .fullScreenCover(isPresented: $reading, onDismiss: { board.endReading(pending) }) {
                DocumentReader(block: $pending, drawing: board.canvas.drawing)
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
                perform { load(try result.get()) }
            }
            .onOpenURL { url in if url.isFileURL { load(url) } }
            .alert("重命名画板", isPresented: $rename) {
                TextField("名称", text: $title)
                Button("取消", role: .cancel) {}
                Button("保存") { perform { try library.rename(title) } }
            }
            .alert("Miles Write", isPresented: Binding(get: { board.issue != nil }, set: { if !$0 { board.issue = nil } })) {
                Button("好") { board.issue = nil }
            } message: { Text(board.issue ?? "") }
            .onChange(of: phase) { _, next in
                if next != .active { board.save(); board.meter.stop() }
            }
            .onChange(of: board.status) { _, next in
                if next == .saved { account.didSave() }
            }
            .onChange(of: book.name) { _, _ in bindSync() }
            .onChange(of: board.openSelected) { _, open in
                if open { board.openSelected = false; openBlock() }
            }
            .onChange(of: board.ask) { _, go in
                if go { board.ask = false; panel = .assistant }
            }
            .task {
                bindSync()
                if let destination {
                    self.destination = nil
                    await Task.yield()
                    navigate(destination)
                }
            }
    }

    private var desk: some View {
        Canvas(controller: board, fingerDrawing: fingerDrawing, prediction: prediction,
               hover: hover, lowPower: lowPower, meter: meter, shapes: shapes, gesture: gesture)
        .ignoresSafeArea()
        .overlay(alignment: .top) { header.padding(.horizontal, 12).padding(.top, 10) }
        .overlay(alignment: .bottom) { footer.padding(.bottom, 12) }
        .overlay {
            if busy { ProgressView("正在处理…").padding(20).deskMaterial() }
        }
        .tint(accent)
        .preferredColorScheme(board.paper == .dark ? .dark : .light)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Menu {
                Button("所有画板", systemImage: "rectangle.stack") { if saveCurrent() { panel = .library } }
                Button("新建画板", systemImage: "plus") { perform { try create(Board()) } }
                Button("重命名", systemImage: "pencil") { title = book.name; rename = true }
                Button("搜索", systemImage: "magnifyingglass") { if saveCurrent() { panel = .search } }
                Button("画板中的文件", systemImage: "doc.on.doc") { panel = .assets }
                Divider()
                Button("原生备份", systemImage: "externaldrive") { share("mwpk") { try BoardStore.encode(board.scene) } }
                Button("导出 .mileswrite", systemImage: "square.and.arrow.up") { share("mileswrite", exportWeb) }
                Button("导出可见区域 PNG", systemImage: "photo") {
                    share("png") {
                        guard let data = board.snapshot().pngData() else { throw DocumentError.invalid }
                        return data
                    }
                }
                Button("导出 PDF", systemImage: "doc.richtext") { share("pdf", exportPDF) }
                Divider()
                Button("账户与云端", systemImage: "person.crop.circle") { panel = .account }
                Button("使用指南与更新记录", systemImage: "questionmark.circle") { panel = .help }
                Button("设置", systemImage: "gearshape") { panel = .settings }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "rectangle.stack")
                    Text(book.name).lineLimit(1).fontWeight(.semibold)
                    Image(systemName: "chevron.down").font(.caption2.bold())
                }
                .padding(.horizontal, 14).frame(height: 44)
            }
            .deskMaterial()
            if width == .regular || board.status == .failed {
                Button { board.save() } label: {
                    Label(LocalizedStringKey(board.status.rawValue), systemImage: board.status == .saved ? "checkmark.circle" : "arrow.down.to.line")
                        .font(.footnote).foregroundStyle(board.status == .failed ? Color.red : .secondary)
                        .frame(minHeight: 44)
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                Menu {
                    Button("导入文件或画板", systemImage: "folder") { importing = true }
                    Button("从剪贴板粘贴", systemImage: "doc.on.clipboard", action: paste)
                    if VNDocumentCameraViewController.isSupported {
                        Button("扫描文档", systemImage: "doc.viewfinder") { panel = .scanner }
                    }
                    Button("添加文字", systemImage: "textformat") { editNew(.text) }
                    Button("添加表格", systemImage: "tablecells") { editNew(.sheet) }
                } label: { icon("plus") }.accessibilityLabel("添加内容")
                Button { panel = .assistant } label: { icon("sparkles") }.accessibilityLabel("画板助教")
                Menu {
                    ForEach([12.5, 25, 50, 100, 150, 200, 400, 800], id: \.self) { value in
                        Button("\(value.formatted())%") { board.setZoom(value / 100) }
                    }
                    Button("回到原点") { board.go(to: Board().center) }
                } label: {
                    Text("\(board.zoomPercent)%").monospacedDigit().font(.subheadline.weight(.semibold))
                        .frame(minWidth: 60, minHeight: 44)
                }.accessibilityIdentifier("view-zoom")
                .accessibilityLabel("缩放比例")
                .accessibilityValue(Text(verbatim: String(board.zoomPercent)))
                Button { panel = .settings } label: { icon("gearshape") }.accessibilityLabel("设置")
            }.padding(.horizontal, 4).deskMaterial()
        }
    }

    @ViewBuilder private var footer: some View {
        if board.status == .unreadable {
            VStack {
                Text(LocalizedStringKey(board.status.rawValue))
                Button("重新读取") { board.restore() }.buttonStyle(.borderedProminent)
            }.padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        } else {
            VStack(spacing: 9) {
                if let staged {
                    HStack {
                        Button("取消", role: .cancel) { self.staged = nil }
                        Text(staged.title).lineLimit(1).font(.footnote)
                        Button("放在当前视野") { board.apply(staged); self.staged = nil }
                    }.padding(.horizontal, 16).frame(height: 48).deskMaterial()
                } else if let item = board.activeBlock {
                    selection(item)
                } else if !fingerDrawing && UIDevice.current.userInterfaceIdiom == .phone {
                    Text("点按手指图标即可用手指书写").font(.footnote).foregroundStyle(.secondary)
                }
                if width == .compact {
                    HStack(spacing: 0) { history; Divider().frame(height: 20); finger }.deskMaterial()
                }
                HStack(spacing: 0) {
                    if width != .compact { history; Divider().frame(height: 22) }
                    ForEach(Instrument.allCases, id: \.self) { item in
                        let selected = board.instrument == item
                        Button {
                            if selected && item != .lasso && item != .move { board.palette = true }
                            else { board.instrument = item }
                        } label: { icon(item.symbol, selected: selected) }
                        .accessibilityLabel(LocalizedStringKey(item.rawValue))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                    Button { board.palette = true } label: {
                        Circle().fill(Color(uiColor: board.tools.color(board.instrument, on: board.paper)))
                            .frame(width: 18, height: 18).overlay(Circle().stroke(.gray.opacity(0.5)))
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("笔触设置")
                    .popover(isPresented: $board.palette) {
                        BrushPanel(board: board).presentationCompactAdaptation(.popover)
                    }
                    if width != .compact { Divider().frame(height: 22); finger }
                }.padding(4).deskMaterial()
            }.buttonStyle(.plain)
        }
    }

    private var history: some View {
        Group {
            Button { board.canvas.undoManager?.undo(); board.updateHistory() } label: { icon("arrow.uturn.backward") }
                .accessibilityIdentifier("undo-action").accessibilityLabel("撤销").disabled(!board.canUndo)
                .keyboardShortcut("z", modifiers: .command)
            Button { board.canvas.undoManager?.redo(); board.updateHistory() } label: { icon("arrow.uturn.forward") }
                .accessibilityIdentifier("redo-action").accessibilityLabel("重做").disabled(!board.canRedo)
                .keyboardShortcut("z", modifiers: [.command, .shift])
        }
    }
    private var finger: some View {
        Button { fingerDrawing.toggle() } label: { icon("hand.draw", selected: fingerDrawing) }
            .accessibilityIdentifier("finger-input").accessibilityLabel("单指书写").accessibilityValue(Text(verbatim: fingerDrawing ? "已开启" : "已关闭"))
    }

    func icon(_ name: String, selected: Bool = false) -> some View {
        Image(systemName: name).font(.system(size: 19, weight: .medium))
            .foregroundStyle(selected ? Color.white : .primary)
            .frame(width: 44, height: 44)
            .background(selected ? accent : Color.clear, in: Circle())
            .contentShape(Rectangle())
    }
}

extension View {
    @ViewBuilder func deskMaterial() -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular, in: .capsule)
        } else {
            background(.regularMaterial, in: Capsule())
        }
    }
}
