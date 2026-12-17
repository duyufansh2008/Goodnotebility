import SwiftUI
import VisionKit

extension WritingDesk {
    @ViewBuilder
    func noteControls(_ layout: DeskLayout) -> some View {
        if let pages = board.pages, !board.isFocused, !filesOpen, !board.palette,
           staged == nil, board.pencilMenu == nil, board.activeBlock == nil, board.inkSelection == nil {
            let work = layout.work
            PagePosition(board: board, name: book.name, work: work, count: pages.count) {
                title = book.name
                rename = true
            }
            VStack(spacing: 0) {
                Button { board.showPage(board.currentPage - 1) } label: {
                    Image(systemName: "chevron.up").frame(width: 42, height: 40).contentShape(Rectangle())
                }.disabled(board.currentPage == 0).accessibilityLabel("上一页")
                Button { panel = .pages } label: {
                    VStack(spacing: 4) {
                        Text(verbatim: String(board.currentPage + 1))
                        Divider().frame(width: 12)
                        Text(verbatim: String(pages.count)).foregroundStyle(.secondary)
                    }.frame(width: 42, height: 50).contentShape(Rectangle())
                }.accessibilityLabel("页面缩略图")
                    .accessibilityValue(Text("第 \(board.currentPage + 1) 页，共 \(pages.count) 页"))
                    .accessibilityIdentifier("note-page-count")
                Button { board.showPage(board.currentPage + 1) } label: {
                    Image(systemName: "chevron.down").frame(width: 42, height: 40).contentShape(Rectangle())
                }.disabled(board.currentPage + 1 >= pages.count).accessibilityLabel("下一页")
            }
            .font(.caption.monospacedDigit()).foregroundStyle(.primary)
            .deskGlass(radius: 20)
            .offset(x: work.minX, y: max(work.minY + 54, work.maxY - 130))
            if board.showPageTools {
                let width = min(736, max(1, work.width - 62))
                ViewThatFits(in: .horizontal) {
                    pageTools.fixedSize(horizontal: true, vertical: false)
                    ScrollView(.horizontal, showsIndicators: false) { pageTools }
                }
                .frame(width: width, height: 48)
                .position(x: min(work.maxX - width / 2, max(work.minX + 52 + width / 2, layout.safe.midX)),
                          y: work.maxY - 53)
            }
        }
    }

    private var pageTools: some View {
        HStack(spacing: 3) {
            Text("新内容").font(.caption.weight(.medium)).foregroundStyle(accent)
                .padding(.vertical, 4).padding(.horizontal, 9).background(accent.opacity(0.09), in: Capsule())
            pageAction("白板", "rectangle.on.easel") {
                perform { try create(Board()) }
            }
            .accessibilityLabel("新建无限白板")
            .accessibilityHint("在书架中新建白板，不会在当前笔记中插页。")
            Divider().frame(height: 20)
            pageAction("横线", "line.3.horizontal") { board.setPattern(.lines) }
            pageAction("网格", "square.grid.3x3") { board.setPattern(.grid) }
            pageAction("点", "ellipsis.rectangle") { board.setPattern(.dots) }
            Divider().frame(height: 20)
            pageAction("导入", "square.and.arrow.down") { panel = .importFile }
            if VNDocumentCameraViewController.isSupported {
                pageAction("扫描", "doc.viewfinder") { panel = .scanner }
            }
            Menu {
                Button("空白纸") { board.setPattern(.blank) }
                Button("横线纸") { board.setPattern(.lines) }
                Button("方格纸") { board.setPattern(.grid) }
                Button("点阵纸") { board.setPattern(.dots) }
                Divider()
                Button("纸张设置") { showSettings = true }
            } label: {
                Label("模板", systemImage: "rectangle.split.3x1")
                    .padding(.horizontal, 10).frame(minHeight: 44).contentShape(Rectangle())
            }
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(Color.primary.opacity(0.76))
        .padding(.horizontal, 10)
        .background(.regularMaterial, in: Capsule())
        .accessibilityIdentifier("note-new-content")
    }

    private func pageAction(_ label: LocalizedStringKey, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: icon)
                .padding(.horizontal, 10).frame(minHeight: 44).contentShape(Rectangle())
        }
    }
}

/// Only this overlay tracks the moving paper. The main toolbar stays fixed.
private struct PagePosition: View {
    let board: CanvasController
    let name: String
    let work: CGRect
    let count: Int
    let rename: () -> Void
    @State private var viewport: CGRect?
    var body: some View {
        let visible = viewport ?? board.visible
        let z = board.canvas.zoomScale
        let left = max(work.minX, -visible.minX * z + 10)
        let top = -visible.minY * z
        let width = max(1, min(work.maxX - left, NotePages.size.width * z - 20))
        let extent = CGFloat(count) * NotePages.pitch
        let height = max(1, work.height - 20)
        let thumb = min(height, max(26, height * visible.height / extent))
        let fraction = min(1, max(0, visible.minY / max(1, extent - visible.height)))
        ZStack(alignment: .topLeading) {
            if top >= work.minY + 90 && width > 60 {
                Button(action: rename) {
                    Text(verbatim: name).lineLimit(1).truncationMode(.tail)
                        .font(.title3).foregroundStyle(.primary)
                        .frame(maxWidth: width, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }.offset(x: left, y: top - 46).accessibilityIdentifier("note-title")
            }
            Capsule().fill(.secondary.opacity(0.42)).frame(width: 3, height: thumb)
                .offset(x: board.canvas.bounds.width - 5, y: work.minY + fraction * (height - thumb))
                .allowsHitTesting(false)
        }.onReceive(board.viewportChanges) { viewport = board.visible }
    }
}

struct NotePageList: View {
    @ObservedObject var board: CanvasController
    @Environment(\.dismiss) private var dismiss
    @State private var deleting: UUID?
    @State private var renderer: NoteRenderer?

    var body: some View {
        NavigationStack {
            List {
                if let pages = board.pages {
                    ForEach(Array(pages.sheets.enumerated()), id: \.element.id) { index, sheet in
                        HStack(spacing: 16) {
                            Button {
                                board.showPage(index)
                                dismiss()
                            } label: {
                                HStack(spacing: 16) {
                                    PagePreview(index: index, renderer: renderer)
                                        .id(sheet.id)
                                    Text("第 \(index + 1) 页")
                                    if index == board.currentPage {
                                        Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                    }
                                    Spacer()
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Menu {
                                Button("在下方插页", systemImage: "plus") { insert(index + 1, in: pages) }
                                if index > 0 {
                                    Button("上移", systemImage: "arrow.up") { move(index, to: index - 1, in: pages) }
                                }
                                if index + 1 < pages.sheets.count {
                                    Button("下移", systemImage: "arrow.down") { move(index, to: index + 1, in: pages) }
                                }
                                if pages.sheets.count > 1 {
                                    Button("删除此页", systemImage: "trash", role: .destructive) { deleting = sheet.id }
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
                            }.accessibilityLabel("页面操作")
                        }
                    }
                    if pages.count > pages.sheets.count {
                        Button("前往末尾空白页", systemImage: "doc") {
                            board.showPage(pages.sheets.count)
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle("页面").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("插入空白页", systemImage: "plus") {
                        if let pages = board.pages { insert(min(board.currentPage + 1, pages.sheets.count), in: pages) }
                    }
                }
            }
            .onAppear { if let pages = board.pages { renderer = NoteRenderer(board.scene, pages: pages) } }
            .confirmationDialog("删除此页及页内内容？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { id in
                Button("删除此页", role: .destructive) {
                    guard let pages = board.pages, pages.sheets.count > 1,
                          let i = pages.sheets.firstIndex(where: { $0.id == id }) else { return }
                    var updated = pages.sheets
                    updated.remove(at: i)
                    board.editPages(updated, focus: min(i, updated.count - 1))
                    dismiss()
                }
            }
        }
    }

    private func move(_ from: Int, to: Int, in pages: NotePages) {
        var updated = pages.sheets
        updated.swapAt(from, to)
        board.editPages(updated, focus: to)
        dismiss()
    }
    private func insert(_ index: Int, in pages: NotePages) {
        var updated = pages.sheets
        updated.insert(.init(pattern: pages.pattern(max(0, index - 1))), at: index)
        board.editPages(updated, focus: index)
        dismiss()
    }
}

private struct PagePreview: View {
    let index: Int
    let renderer: NoteRenderer?
    @State private var image: UIImage?
    var body: some View {
        ZStack {
            Color.white
            if let image { Image(uiImage: image).resizable().scaledToFit() }
        }
        .frame(width: 76, height: 108)
        .overlay(Rectangle().stroke(.secondary.opacity(0.25)))
        .task(id: renderer != nil) {
            guard let renderer, !Task.isCancelled else { return }
            image = renderer.preview(index)
        }.onDisappear { image = nil }
        .accessibilityHidden(true)
    }
}
