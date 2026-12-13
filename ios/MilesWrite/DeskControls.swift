import SwiftUI

struct DeskIcon: View {
    let name: String
    let size: CGFloat
    init(_ name: String, size: CGFloat = 24) {
        self.name = name
        self.size = size
    }
    var body: some View {
        Image("desk-" + name).renderingMode(.template).resizable().scaledToFit()
            .frame(width: size, height: size).accessibilityHidden(true)
    }
}

extension View {
    func edgeLight<S: InsettableShape>(_ shape: S) -> some View {
        overlay {
            shape.strokeBorder(LinearGradient(colors: [.black.opacity(0.20), .white.opacity(0.68)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 6)
                .blur(radius: 4).clipShape(shape).allowsHitTesting(false)
        }
        .overlay(shape.strokeBorder(LinearGradient(colors: [.black.opacity(0.11), .white.opacity(0.93)],
                                                   startPoint: .top, endPoint: .bottom), lineWidth: 1.25).allowsHitTesting(false))
    }

    @ViewBuilder func deskGlass(radius: CGFloat) -> some View {
        let outline = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if #available(iOS 26, *) {
            glassEffect(.regular.tint(.indigo.opacity(0.045)), in: outline).edgeLight(outline)
        } else {
            background(.regularMaterial, in: outline)
                .overlay(outline.stroke(.white.opacity(0.55), lineWidth: 1))
                .shadow(color: .black.opacity(0.09), radius: 5, y: 4)
        }
    }
}

extension WritingDesk {
    var deskControls: some View {
        GeometryReader { geo in
            let size = geo.size
            let step = max(28, min(48, (size.height - 20) / 9))
            let edge = max(14, geo.safeAreaInsets.trailing)
            let top = (size.height - 9 * step - 8) / 2
            ZStack(alignment: .topLeading) {
                Color.clear.allowsHitTesting(false)
                if board.palette || filesOpen {
                    Color.clear.contentShape(Rectangle()).onTapGesture { closePopups() }
                }
                HStack(spacing: 8) {
                    Button {
                        closePopups()
                        if saveCurrent() { showLibrary = true }
                    } label: {
                        DeskIcon("home", size: 20).frame(width: 44, height: 44).contentShape(Rectangle()).deskMaterial()
                    }.accessibilityLabel("个人主页").accessibilityIdentifier("go-home")
                    boardPicker(width: min(147, max(118, size.width * 0.18)))
                }
                .foregroundStyle(Color.primary).offset(x: max(14, geo.safeAreaInsets.leading), y: max(14, geo.safeAreaInsets.top))
                history.offset(x: max(16, geo.safeAreaInsets.leading), y: size.height - 48 - max(16, geo.safeAreaInsets.bottom))
                statusBar(width: max(100, size.width - 224))
                    .position(x: size.width / 2, y: size.height - max(8, geo.safeAreaInsets.bottom) - 10)
                toolbar(step: step).position(x: size.width - edge - 28, y: size.height / 2)
                if board.palette {
                    let slot = Instrument.allCases.firstIndex(of: board.instrument) ?? 0
                    let y = top + max(0, min(145, CGFloat(slot) * step - 18))
                    BrushPalette(board: board, finger: $fingerDrawing, width: min(216, max(150, size.width - 126)))
                        .frame(width: size.width - edge - 66, alignment: .trailing)
                        .offset(y: y)
                }
                if filesOpen {
                    webFiles.frame(maxHeight: size.height - 60)
                        .position(x: size.width - edge - 64 - 128, y: size.height / 2)
                }
                contextualBar.frame(width: size.width).position(x: size.width / 2, y: size.height - 92 - geo.safeAreaInsets.bottom)
                if meter {
                    Text("画面 \(board.meter.fps) FPS · \(board.zoomPercent)%")
                        .font(.caption.monospacedDigit()).padding(8).deskMaterial()
                        .position(x: size.width / 2, y: max(30, geo.safeAreaInsets.top + 20))
                        .allowsHitTesting(false)
                }
                if tutorVisible { tutor(in: size) }
                if let block = editingInPlace {
                    InlineEditor(block: block, viewport: board.visible, zoom: board.canvas.zoomScale) { result in
                        if let result { board.apply(result, centerNew: false) }
                        editingInPlace = nil
                    }.id(block.id)
                }
            }
            .buttonStyle(.plain)
        }
        .ignoresSafeArea(.container)
    }

    func showTutor(auto: Bool) {
        guard !tutorVisible else { return }
        board.selected = nil
        if board.instrument == .lasso { board.instrument = .pen }
        tutorAuto = auto
        tutorOffset = .zero
        if auto, let point = board.summonCenter {
            tutorOrigin = CGPoint(x: (point.x-board.visible.minX)*board.canvas.zoomScale,
                                  y: (point.y-board.visible.minY)*board.canvas.zoomScale)
        } else { tutorOrigin = nil }
        tutorVisible = true
    }

    private func tutor(in size: CGSize) -> some View {
        let origin = tutorOrigin ?? CGPoint(x: size.width * 0.5, y: size.height * 0.5)
        let w = min(448, max(1, size.width - 28)), h = min(500, max(1, size.height - 78))
        let left = origin.x + w + 30 <= size.width ? origin.x + 18 : origin.x - w - 18
        let x = max(12, min(size.width-w-12, left + tutorOffset.width))
        let y = max(64, min(size.height-h-14, origin.y-h*0.4 + tutorOffset.height))
        return AssistantPanel(session: account.session, boardID: account.subject + ":" + book.id.uuidString,
                              snapshot: { board.snapshot() }, blocks: { board.blocks }, apply: { board.apply($0) },
                              summoned: tutorAuto, close: { tutorVisible = false },
                              search: { if saveCurrent() { panel = .search } },
                              locate: { id, index in
                                  guard let block = board.blocks.first(where: { $0.id == id }) else { return }
                                  if index >= 0 && index != block.page { page(block, index - block.page) }
                                  board.go(to: CGPoint(x: block.frame.midX, y: block.frame.midY))
                                  board.instrument = .move
                                  board.selected = id
                                  tutorVisible = false
                              }, visible: board.visible, selectedID: board.selected)
            .id(account.subject)
            .frame(width: w, height: h)
            .overlay(alignment: .top) {
                Capsule().fill(.secondary.opacity(0.55)).frame(width: 36, height: 4)
                    .frame(width: 88, height: 24).contentShape(Rectangle())
                    .gesture(DragGesture(coordinateSpace: .global).onEnded { value in
                        tutorOffset.width = x - left + value.translation.width
                        tutorOffset.height = y - (origin.y-h*0.4) + value.translation.height
                    })
            }
            .offset(x: x, y: y)
    }

    func beginText(at point: CGPoint) {
        closePopups()
        if let item = board.hit(point), item.kind == .text { editingInPlace = item; return }
        let width = max(96, min(544, board.visible.maxX - point.x - 18 / board.canvas.zoomScale))
        editingInPlace = BoardBlock(kind: .text, title: "文字",
            frame: CGRect(origin: point, size: CGSize(width: width, height: 120)),
            color: board.tools.textColor ?? "#282828", size: board.tools.textSize ?? 20)
    }

    private func boardPicker(width: CGFloat) -> some View {
        Menu {
            ForEach(library.books.filter { !$0.archived }) { other in
                Button {
                    if saveCurrent() { perform { try library.open(other) } }
                } label: {
                    if other.id == book.id { Label(other.name, systemImage: "checkmark") }
                    else { Text(verbatim: other.name) }
                }
            }
            Divider()
            Button("新建画板", systemImage: "plus") { perform { try create(Board()) } }
            Button("重命名", systemImage: "pencil") { title = book.name; rename = true }
            fileExtras
            Button("所有画板", systemImage: "rectangle.stack") { if saveCurrent() { panel = .library } }
            Button("账户与云端", systemImage: "person.crop.circle") { panel = .account }
            Button("最新更新", systemImage: "clock") { panel = .journal }
            Button("使用教程", systemImage: "questionmark.circle") { panel = .help }
            Menu("缩放") {
                ForEach([25, 50, 100, 200, 400, 800], id: \.self) { scale in
                    Button("\(scale)%") { board.setZoom(CGFloat(scale) / 100) }
                }
            }
        } label: {
            HStack {
                Text(verbatim: book.name).lineLimit(1).font(.system(size: 15))
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.caption.weight(.semibold))
            }.padding(.horizontal, 20).frame(width: width, height: 48).deskMaterial()
        }.accessibilityIdentifier("board-picker")
    }

    private func statusBar(width: CGFloat) -> some View {
        Button {
            if board.status == .failed { board.save() }
            else { board.setZoom(1) }
        } label: {
            Group {
                if board.status == .saved && !account.backupEnabled { Text("已存本机 · 同步已关闭") }
                else if board.status == .saved { Text(verbatim: account.backupMessage) }
                else { Text(LocalizedStringKey(board.status.rawValue)) }
            }.foregroundStyle(board.status == .failed ? Color.red : Color(UIColor(inkHex: "#40566a")))
                .font(.system(size: 12)).lineLimit(1).minimumScaleFactor(0.8)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(.background.opacity(0.78), in: RoundedRectangle(cornerRadius: 5))
                .frame(maxWidth: width)
        }.accessibilityIdentifier("view-zoom").accessibilityValue(Text(verbatim: String(board.zoomPercent)))
    }

    private var history: some View {
        HStack(spacing: 0) {
            Button { board.undo() } label: { DeskIcon("undo", size: 20).frame(width: 44, height: 44).contentShape(Rectangle()) }
                .disabled(!board.canUndo).accessibilityLabel("撤销").accessibilityIdentifier("undo-action")
            Button { board.redo() } label: { DeskIcon("redo", size: 20).frame(width: 44, height: 44).contentShape(Rectangle()) }
                .disabled(!board.canRedo).accessibilityLabel("重做").accessibilityIdentifier("redo-action")
        }.padding(2).contentShape(Capsule()).deskMaterial()
    }

    @ViewBuilder private var contextualBar: some View {
        if board.status == .unreadable {
            VStack {
                Text(LocalizedStringKey(board.status.rawValue))
                Button("重新读取") { board.restore() }.buttonStyle(.borderedProminent)
            }.padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        } else if let staged {
            HStack {
                Button("取消", role: .cancel) { self.staged = nil }
                Text(verbatim: staged.title).lineLimit(1).font(.footnote)
                Button("放在当前视野") { board.apply(staged); self.staged = nil }
            }.padding(.horizontal, 16).frame(height: 48).deskMaterial()
        } else if board.instrument == .lasso, board.inkSelection != nil {
            Button { panel = .recognition } label: {
                Label("识别手写", systemImage: "text.viewfinder").padding(.horizontal, 18).frame(height: 44)
            }.deskMaterial().accessibilityIdentifier("ink-recognize")
        } else if let item = board.activeBlock { selection(item) }
    }

    private func closePopups() {
        board.palette = false
        filesOpen = false
    }

    private func toolbar(step: CGFloat) -> some View {
        VStack(spacing: 0) {
            ForEach(Instrument.allCases, id: \.self) { tool in
                if tool == .move {
                    dockButton("file", "文件", step, filesOpen) {
                        board.palette = false
                        filesOpen.toggle()
                    }
                }
                dockButton(tool.web, LocalizedStringKey(tool.rawValue), step, !filesOpen && tool == board.instrument) {
                    filesOpen = false
                    if tool == board.instrument {
                        if tool != .move && tool != .lasso { board.palette.toggle() }
                    } else { board.instrument = tool }
                }
            }
            dockButton("search", "画布助教", step, tutorVisible) {
                closePopups()
                if tutorVisible { tutorVisible = false } else { showTutor(auto: false) }
            }
            dockButton("settings", "设置", step, false) { closePopups(); showSettings = true }
        }.padding(4).deskMaterial()
    }

    private func dockButton(_ name: String, _ label: LocalizedStringKey, _ step: CGFloat,
                            _ active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            DeskIcon(name).frame(width: 48, height: step).contentShape(Rectangle())
                .foregroundStyle(active ? Color(UIColor(inkHex: "#20569b")) : Color.primary.opacity(0.84))
                .background {
                    if active { Lens() }
                }
        }.accessibilityLabel(Text(label)).accessibilityIdentifier("tool-" + name)
            .accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct Lens: View {
    var body: some View {
        if #available(iOS 26, *) {
            Color.clear.glassEffect(.regular.tint(.blue.opacity(0.18)).interactive(), in: .capsule)
                .overlay(Capsule().strokeBorder(.white.opacity(0.72), lineWidth: 1))
                .overlay(Capsule().strokeBorder(.blue.opacity(0.18), lineWidth: 5).blur(radius: 4).clipShape(Capsule()))
        } else {
            Capsule().fill(.blue.opacity(0.18)).overlay(Capsule().stroke(.white.opacity(0.8)))
        }
    }
}

private struct InlineEditor: View {
    @State var block: BoardBlock
    let viewport: CGRect
    let zoom: CGFloat
    let commit: (BoardBlock?) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        GeometryReader { geo in
            let w = min(geo.size.width - 16, max(140, block.frame.width * zoom))
            let h = min(geo.size.height * 0.7, max(92, block.frame.height * zoom + 44))
            Color.clear.contentShape(Rectangle()).onTapGesture { save() }
            VStack(spacing: 0) {
                TextEditor(text: $block.text).focused($focused)
                    .font(.system(size: min(80, max(10, block.size * zoom))))
                    .foregroundStyle(Color(UIColor(inkHex: block.color))).scrollContentBackground(.hidden)
                    .accessibilityLabel("编辑画布文字").accessibilityIdentifier("canvas-editor")
                HStack {
                    Button("取消") { commit(nil) }.accessibilityIdentifier("text-cancel")
                    Spacer()
                    Button("完成") { save() }.disabled(block.text.utf16.count > 16000)
                }.padding(8)
            }.frame(width: w, height: h).background(.background, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(.blue.opacity(0.42)).allowsHitTesting(false))
                .offset(x: max(8, min(geo.size.width-w-8, (block.frame.minX-viewport.minX)*zoom)),
                        y: max(8, min(geo.size.height-h-8, (block.frame.minY-viewport.minY)*zoom)))
                .task {
                    await Task.yield()
                    if !Task.isCancelled { focused = true }
                }
        }
    }

    private func save() {
        guard block.text.utf16.count <= 16000 else { return }
        if block.text.isEmpty { commit(nil); return }
        if block.title == "文字" { block.title = String(block.text.prefix(32)) }
        let bounds = (block.text as NSString).boundingRect(with: CGSize(width: block.frame.width, height: 100000),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: UIFont.systemFont(ofSize: block.size)], context: nil)
        block.frame.size.height = max(32, min(100000, ceil(bounds.height) + 12))
        commit(block)
    }
}
