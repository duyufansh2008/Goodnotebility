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
                if let staged { placement(staged, size: size) }
                if let point = board.pencilMenu {
                    pencilWheel(point, size: size)
                }
                if board.instrument == .lasso, let ink = board.inkSelection {
                    LassoHandle(board: board, box: ink.bounds, viewport: board.visible, zoom: board.canvas.zoomScale)
                }
                contextualBar.frame(width: size.width).position(x: size.width / 2, y: size.height - 92 - geo.safeAreaInsets.bottom)
                if meter {
                    Text("画面 \(board.meter.fps) FPS · \(board.zoomPercent)%")
                        .font(.caption.monospacedDigit()).padding(8).deskMaterial()
                        .position(x: size.width / 2, y: max(30, geo.safeAreaInsets.top + 20))
                        .allowsHitTesting(false)
                }
                if tutorVisible { tutor(in: size) }
                if let block = sheetInPlace {
                    InlineSheet(block: block, viewport: board.visible, zoom: board.canvas.zoomScale) { result in
                        if let result { board.apply(result, centerNew: false) }
                        sheetInPlace = nil
                    }.id(block.id)
                }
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
        if board.instrument == .lasso { board.instrument = .pen }
        tutorAuto = auto
        tutorOffset = .zero
        if let point = board.summonCenter {
            tutorAnchor = point
            board.summonCenter = nil
        } else { tutorAnchor = nil }
        tutorVisible = true
    }

    private func tutor(in size: CGSize) -> some View {
        let origin = tutorAnchor.map { CGPoint(x: ($0.x - board.visible.minX) * board.canvas.zoomScale,
                                                y: ($0.y - board.visible.minY) * board.canvas.zoomScale) }
            ?? CGPoint(x: size.width * 0.5, y: size.height * 0.5)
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
                                  if index >= 0 && index != block.page && index < Documents.pageCount(block) {
                                      var destination = block
                                      destination.page = index
                                      board.apply(destination, centerNew: false)
                                  }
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
                Button("放在这里") {
                    var copy = staged
                    if let p = placementPoint {
                        copy.center(at: CGPoint(x: board.visible.minX + p.x / board.canvas.zoomScale,
                                                y: board.visible.minY + p.y / board.canvas.zoomScale))
                    }
                    board.apply(copy, centerNew: placementPoint == nil)
                    self.staged = nil
                }
            }.padding(.horizontal, 16).frame(height: 48).deskMaterial()
        } else if board.instrument == .lasso, board.inkSelection != nil {
            HStack(spacing: 0) {
                Button { panel = .recognition } label: {
                    Label("识别手写", systemImage: "text.viewfinder").padding(.horizontal, 14).frame(height: 44)
                }.accessibilityIdentifier("ink-recognize")
                Button { board.groupInk(true) } label: { icon("square.stack.3d.up") }.accessibilityLabel("组合笔迹")
                if board.groupedSelection {
                    Button { board.groupInk(false) } label: { icon("rectangle.on.rectangle.slash") }.accessibilityLabel("取消组合")
                }
                Button { board.transformSelection(by: nil) } label: { icon("trash") }.accessibilityLabel("移除笔迹")
            }.padding(3).deskMaterial()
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

extension WritingDesk {
    private func pencilWheel(_ point: CGPoint, size: CGSize) -> some View {
        let p = CGPoint(x: min(size.width - 110, max(110, point.x - board.canvas.bounds.minX)),
                        y: min(size.height - 110, max(110, point.y - board.canvas.bounds.minY)))
        let items: [Instrument] = [.pen, .marker, .eraser, .lasso, .move, .text]
        return ZStack {
            Color.clear.contentShape(Rectangle()).onTapGesture { board.pencilMenu = nil }
            ZStack {
                Circle().fill(.clear).frame(width: 202, height: 202).deskMaterial()
                ForEach(items.indices, id: \.self) { i in
                    let tool = items[i]
                    let angle = CGFloat(i) * .pi / 3 - .pi / 2
                    Button {
                        board.pencilMenu = nil
                        if tool == board.instrument { board.palette = true }
                        else { board.instrument = tool }
                        board.cursor.confirmShape(at: point)
                    } label: {
                        DeskIcon(tool.web).frame(width: 50, height: 50)
                            .background(board.instrument == tool ? Color.accentColor.opacity(0.22) : .clear, in: Circle())
                    }.accessibilityLabel(Text(LocalizedStringKey(tool.rawValue)))
                        .offset(x: 69 * cos(angle), y: 69 * sin(angle))
                }
                Button { board.undo(); board.pencilMenu = nil } label: { icon("arrow.uturn.backward") }
                    .accessibilityLabel("撤销").disabled(!board.canUndo)
            }.buttonStyle(.plain).position(p)
        }
    }

    private func placement(_ item: BoardBlock, size: CGSize) -> some View {
        let zoom = board.canvas.zoomScale
        let center = placementPoint ?? CGPoint(x: size.width / 2, y: size.height / 2)
        return ZStack {
            Color.clear.contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0).onChanged {
                placementPoint = CGPoint(x: max(0, min(size.width, $0.location.x)), y: max(0, min(size.height, $0.location.y)))
            })
            BlockLayer(item: item, selected: true)
                .scaleEffect(zoom).opacity(0.68).position(center).allowsHitTesting(false)
        }.clipped().frame(width: size.width, height: size.height)
    }

    var deskShortcuts: some View {
        Group {
            ForEach(Instrument.allCases, id: \.self) { tool in
                Button(LocalizedStringKey(tool.rawValue)) { closePopups(); board.instrument = tool }
                    .keyboardShortcut(key(tool), modifiers: [])
            }
            Button("粘贴") { paste() }.keyboardShortcut("v", modifiers: .command)
            Button("取消选择") {
                if staged != nil { staged = nil }
                else if filesOpen || board.palette { closePopups() }
                else { board.selected = nil; board.instrument = .pen }
            }.keyboardShortcut(.escape, modifiers: [])
            if board.instrument == .move {
                Button("上一个对象") { selectNeighbor(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
                Button("下一个对象") { selectNeighbor(1) }.keyboardShortcut(.rightArrow, modifiers: [])
                if let item = board.activeBlock {
                    Button("打开或编辑") { openBlock() }.keyboardShortcut(.return, modifiers: [])
                    Button("移除") { board.change(item.id, to: nil) }.keyboardShortcut(.delete, modifiers: [])
                }
            }
        }
        .frame(width: 0, height: 0).clipped().opacity(0).accessibilityHidden(true).allowsHitTesting(false)
    }

    private func key(_ tool: Instrument) -> KeyEquivalent {
        switch tool {
        case .pen: "p"
        case .eraser: "e"
        case .marker: "h"
        case .text: "t"
        case .lasso: "l"
        case .move: "v"
        }
    }

    private func selectNeighbor(_ offset: Int) {
        let items = board.blocks
        guard !items.isEmpty else { return }
        let index = items.firstIndex(where: { $0.id == board.selected }) ?? (offset > 0 ? -1 : 0)
        let item = items[(index + offset + items.count) % items.count]
        board.selected = item.id
        if !board.visible.intersects(item.frame) {
            board.go(to: CGPoint(x: item.frame.midX, y: item.frame.midY))
        }
    }
}

private struct InlineSheet: View {
    @State var block: BoardBlock
    let viewport: CGRect
    let zoom: CGFloat
    let commit: (BoardBlock?) -> Void
    var body: some View {
        GeometryReader { area in
            let w = min(area.size.width - 24, max(320, block.frame.width * zoom))
            let h = min(area.size.height - 40, max(240, block.frame.height * zoom))
            VStack(spacing: 0) {
                HStack {
                    Button("取消") { commit(nil) }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Text(verbatim: block.title).font(.headline).lineLimit(1)
                    Spacer()
                    Button("完成") { commit(block) }.disabled(!block.valid).keyboardShortcut(.defaultAction)
                }.padding()
                BlockEditor(block: $block)
            }.frame(width: w, height: h)
                .background(.background, in: RoundedRectangle(cornerRadius: 16))
                .shadow(color: .black.opacity(0.13), radius: 12)
                .position(x: max(w/2, min(area.size.width - w/2, (block.frame.midX - viewport.minX) * zoom)),
                          y: max(h/2, min(area.size.height - h/2, (block.frame.midY - viewport.minY) * zoom)))
        }
    }
}

private struct LassoHandle: View {
    @ObservedObject var board: CanvasController
    let box: CGRect
    let viewport: CGRect
    let zoom: CGFloat
    @GestureState private var ratio: CGFloat = 1

    var body: some View {
        let x = (box.minX - viewport.minX) * zoom
        let y = (box.minY - viewport.minY) * zoom
        let width = box.width * zoom
        let height = box.height * zoom
        ZStack(alignment: .topLeading) {
            Rectangle().stroke(.tint, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                .frame(width: width * ratio, height: height * ratio)
                .offset(x: x, y: y).allowsHitTesting(false)
            Image(systemName: "arrow.up.left.and.arrow.down.right.circle.fill")
                .font(.title2).foregroundStyle(.white, Color.accentColor).frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .gesture(DragGesture(coordinateSpace: .global)
                    .updating($ratio) { value, current, _ in current = scale(value.translation) }
                    .onEnded { apply(scale($0.translation)) })
                .accessibilityLabel("缩放选中笔迹")
                .accessibilityAdjustableAction { apply($0 == .increment ? 1.1 : 1 / 1.1) }
                .offset(x: x + width * ratio - 22, y: y + height * ratio - 22)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    private func scale(_ delta: CGSize) -> CGFloat {
        let projection = (delta.width * box.width + delta.height * box.height) / max(0.01, zoom * (box.width * box.width + box.height * box.height))
        return min(8, max(0.125, 1 + projection))
    }
    private func apply(_ scale: CGFloat) {
        guard max(box.width, box.height) * scale <= 32768 else { return }
        board.transformSelection(by: CGAffineTransform(translationX: box.minX, y: box.minY)
            .scaledBy(x: scale, y: scale).translatedBy(x: -box.minX, y: -box.minY))
    }
}
