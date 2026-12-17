import SwiftUI
import VisionKit

private func fileLabel(_ key: String) -> String {
    NSLocalizedString(key, tableName: "FilePanel", comment: "")
}

enum FilePanelLayout {
    static func selected(_ items: [BoardBlock], preferred: String?) -> BoardBlock? {
        items.first { $0.id == preferred && $0.kind == .pdf } ?? items.last { $0.kind == .pdf }
    }

    static func scale(item: BoardBlock, viewport: CGSize) -> CGFloat {
        let box = item.focusFrame.applying(CGAffineTransform(rotationAngle: item.rotation)).standardized
        guard min(box.width, box.height) > 0 else { return 1 }
        let fit = min((viewport.width - 112) / box.width, (viewport.height - 64) / box.height)
        return max(Board.magnification.lowerBound, min(1, fit))
    }
}

extension WritingDesk {
    func webFiles(width: CGFloat) -> some View {
        let items = board.blocks.filter { $0.kind != .text }
        let pdfs = items.filter { $0.kind == .pdf }
        let preferred = board.tools.selectedPDF ?? (board.activeBlock?.kind == .pdf ? board.selected : nil)
        let pdf = FilePanelLayout.selected(pdfs, preferred: preferred)
        let maxRows: CGFloat = min(176, CGFloat(items.count + items.filter { $0.kind == .sheet }.count) * 44)

        return ViewThatFits(in: .vertical) {
            fileSections(items, pdfs, pdf, maxRows)
            ScrollView {
                fileSections(items, pdfs, pdf, maxRows, expanded: true)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(6)
        .frame(width: width)
        .background { fileGlass }
        .font(.subheadline.weight(.medium))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(fileLabel("文档"))
        .accessibilityIdentifier("file-panel")
        .accessibilityAction(.escape) { filesOpen = false }
    }

    @ViewBuilder private var fileGlass: some View {
        let rounded = RoundedRectangle(cornerRadius: 24, style: .continuous)
        if #available(iOS 26, *), !lowPower {
            Color.clear.glassEffect(.regular, in: rounded)
        } else {
            rounded.fill(.regularMaterial)
                .overlay { rounded.strokeBorder(.primary.opacity(0.07)) }
                .shadow(color: .black.opacity(0.11), radius: 18, y: 10)
        }
    }

    private func fileSections(_ items: [BoardBlock], _ pdfs: [BoardBlock],
                              _ pdf: BoardBlock?, _ height: CGFloat, expanded: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if !items.isEmpty {
                if expanded { fileRows(items) }
                else {
                    ScrollView {
                        fileRows(items)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: height)
                    .accessibilityLabel(fileLabel("已导入的文档"))
                }
                Divider().padding(.horizontal, 6)
            }

            if let pages = board.pages, !board.isFocused {
                fileAction("页面操作", "plus.circle") {
                    filesOpen = false
                    board.showPageTools = true
                    board.selected = nil
                    board.inkSelection = nil
                }
                fileAction(String(localized: "分享整本 PDF · \(pages.sheets.count) 页"), "doc.richtext") {
                    filesOpen = false
                    sharePDF()
                }
            }
            fileAction("导入本机文件", "square.and.arrow.up") {
                filesOpen = false
                panel = .importFile
            }
            .accessibilityIdentifier("file-import")
            fileAction("导入图片", "photo.on.rectangle") {
                filesOpen = false
                pickingPhoto = true
            }
            .accessibilityIdentifier("photo-import")
            fileAction("题目本", "book.pages") {
                filesOpen = false
                if saveCurrent() { showQuestions = true }
            }
            .accessibilityIdentifier("file-questions")

            if let pdf {
                Divider().padding(.horizontal, 6)
                if pdfs.count > 1 {
                    Menu {
                        ForEach(pdfs) { item in
                            Button {
                                board.tools.selectedPDF = item.id
                            } label: {
                                if item.id == pdf.id { Label(item.title, systemImage: "checkmark") }
                                else { Text(item.title) }
                            }
                        }
                    } label: {
                        HStack {
                            Text(pdf.title).lineLimit(1).truncationMode(.middle)
                            Image(systemName: "chevron.up.chevron.down").imageScale(.small)
                        }
                        .font(.subheadline.weight(.medium)).padding(.horizontal, 12).frame(minHeight: 44)
                    }
                    .menuIndicator(.hidden)
                    .accessibilityLabel(fileLabel("选择原 PDF"))
                    .accessibilityValue(pdf.title)
                } else {
                    Text(pdf.title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).padding(.horizontal, 12).padding(.vertical, 7)
                }
                Picker(fileLabel("PDF 显示方式"), selection: Binding(get: { pdf.mode }, set: { mode in
                    changeMode(of: pdf, to: mode)
                })) {
                    Text(fileLabel("单页")).tag("single")
                    Text(fileLabel("双页")).tag("double")
                    Text(fileLabel("翻页")).tag("flip")
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 5)
                .accessibilityIdentifier("file-pdf-layout")
                .disabled(busy)
                fileAction(String(localized: "分享《\(pdf.title)》批注 PDF"), "square.and.arrow.up") {
                    filesOpen = false
                    let scene = board.scene
                    let above = Documents.blocksAbove(pdf.id, in: scene.blocks)
                    share("pdf") { try Documents.annotatedPDF(pdf, drawing: scene.drawing, above: above) }
                }
                .accessibilityIdentifier("file-export-pdf")
            }

            if board.allBlocks.contains(where: { $0.recording != nil }) {
                Button {
                    filesOpen = false
                    confirmLessonExport = true
                } label: { fileLabelRow(String(localized: "导出离线课堂笔记"), "waveform") }
                .buttonStyle(.plain).disabled(busy || board.voice.capturing)
                .accessibilityIdentifier("export-offline-lesson")
            }
            fileAction("保存可编辑备份", "externaldrive") {
                filesOpen = false
                share("mwpk") { try BoardStore.encode(board.scene) }
            }
            .accessibilityIdentifier("file-export-board")
        }
        .frame(maxWidth: .infinity)
        .fixedSize(horizontal: false, vertical: true)
    }

    var fileExtras: some View {
        Menu {
            Button(fileLabel("从剪贴板粘贴"), systemImage: "doc.on.clipboard") {
                filesOpen = false
                paste()
            }
            if VNDocumentCameraViewController.isSupported {
                Button(fileLabel("扫描文档"), systemImage: "doc.viewfinder") {
                    filesOpen = false
                    panel = .scanner
                }
            }
            Button("录音与转写设置", systemImage: "waveform") { filesOpen = false; board.voice.settings = true }
            Button(fileLabel("添加文字"), systemImage: "textformat") { filesOpen = false; editNew(.text) }
            Button(fileLabel("添加表格"), systemImage: "tablecells") { filesOpen = false; editNew(.sheet) }
            Divider()
            Button(fileLabel("备份到文件夹（含 iCloud Drive）"), systemImage: "folder.badge.plus") {
                beginFileBackup(.backupFolder)
            }.disabled(!board.ready || board.inkBusy || board.voice.locked)
            Button(fileLabel("从备份恢复为副本"), systemImage: "doc.on.doc") {
                beginFileBackup(.restoreBackup)
            }.disabled(!board.ready || board.inkBusy || board.voice.locked)
            Button("分享当前画面（图片）", systemImage: "photo") {
                filesOpen = false
                share("png") {
                    board.finishCanvasText()
                    guard let data = board.snapshot().pngData() else { throw DocumentError.invalid }
                    return data
                }
            }
            if let pages = board.pages {
                Button("分享整本 PDF · \(pages.sheets.count) 页", systemImage: "doc.richtext") {
                    filesOpen = false
                    sharePDF()
                }
            } else if let selected = board.activeBlock, selected.supportsMarkup {
                Button("分享《\(selected.title)》批注 PDF", systemImage: "doc.richtext") {
                    filesOpen = false
                    sharePDF()
                }
            }
            Button("导入旧版 .mileswrite 备份", systemImage: "clock.arrow.circlepath") {
                beginFileBackup(.restoreLegacyBackup)
            }.disabled(!board.ready || board.inkBusy || board.voice.locked)
        } label: { fileLabelRow(fileLabel("更多操作"), "ellipsis.circle") }
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .disabled(busy)
    }

    private func fileRows(_ items: [BoardBlock]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(items) { item in
                Button { visit(item) } label: {
                    fileLabelRow(item.title.isEmpty ? fileLabel("文档") : item.title,
                                 item.kind == .recording ? "waveform" : item.kind == .image ? "photo" : "doc")
                }
                .buttonStyle(FileRowStyle())
                .disabled(busy)
                if item.kind == .sheet {
                    fileAction("下载 Excel", "square.and.arrow.down") {
                        perform {
                            let file = try TutorWorkbook.write(item, excel: true)
                            sharing = file
                            filesOpen = false
                            panel = .share
                        }
                    }
                    .accessibilityLabel(fileLabel("下载 Excel") + " " + item.title)
                }
            }
        }
    }

    private func fileLabelRow(_ title: String, _ icon: String) -> some View {
        HStack(spacing: 10) {
            if icon == "square.and.arrow.up" { DeskIcon("upload", size: 16) }
            else if icon == "square.and.arrow.down" { DeskIcon("download", size: 16) }
            else { Image(systemName: icon).font(.system(size: 16)).frame(width: 16) }
            Text(title).lineLimit(deskTypeSize.isAccessibilitySize ? nil : 2).truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .frame(minHeight: 44)
        .padding(.vertical, 2).padding(.horizontal, 14)
        .foregroundStyle(Color.primary)
        .contentShape(Rectangle())
    }

    private func fileAction(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { fileLabelRow(fileLabel(title), icon) }
            .buttonStyle(FileRowStyle())
            .disabled(busy)
    }

    // Route layout changes through the document owner to preserve ink and one-step undo.
    func changeMode(of original: BoardBlock, to mode: String) {
        guard !busy, board.blocks.contains(original), original.kind == .pdf,
              ["single", "double", "flip"].contains(mode), original.mode != mode else { return }
        var item = original
        item.page = PDFPageStrip(item).nearest(board.boardCenter.applying(item.worldToPDF)) ?? item.page
        item.mode = mode
        item.rotation = 0
        item.updatePDFFrame()
        board.apply(item, centerNew: false)
        guard let updated = board.activeBlock, updated.id == item.id, updated.mode == mode else { return }
        visit(updated)
        if mode == "flip" { openBlock() }
    }

    private func visit(_ item: BoardBlock) {
        filesOpen = false
        if item.kind == .pdf { board.tools.selectedPDF = item.id }
        board.instrument = .move
        board.selected = item.id
        board.setZoom(FilePanelLayout.scale(item: item, viewport: board.canvas.bounds.size))
        board.go(to: item.focusCenter, animated: false)
    }
}

private struct FileRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.primary.opacity(configuration.isPressed ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 16))
            .hoverEffect(.highlight)
    }
}
