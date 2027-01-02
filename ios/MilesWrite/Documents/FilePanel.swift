import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

private func fileLabel(_ key: String) -> String {
    NSLocalizedString(key, tableName: "FilePanel", comment: "")
}

private struct FileLabelRow: View {
    let title: String
    let icon: String
    let purpose: String?
    @Environment(\.dynamicTypeSize) private var deskTypeSize

    init(_ title: String, _ icon: String, purpose: String? = nil) {
        self.title = title
        self.icon = icon
        self.purpose = purpose
    }

    var body: some View {
        HStack(spacing: 10) {
            if icon == "square.and.arrow.up" { DeskIcon("upload", size: 16) }
            else if icon == "square.and.arrow.down" { DeskIcon("download", size: 16) }
            else { Image(systemName: icon).font(.system(size: 16)).frame(width: 16) }
            let label = Text(title).lineLimit(deskTypeSize.isAccessibilitySize ? nil : 2).truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
            if let purpose {
                VStack(alignment: .leading, spacing: 2) {
                    label
                    Text(verbatim: purpose).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            } else {
                label
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 44)
        .padding(.vertical, 2).padding(.horizontal, 14)
        .foregroundStyle(Color.primary)
        .contentShape(Rectangle())
    }
}

enum FilePanelLayout {
    static func selected(_ items: [BoardBlock], preferred: String?) -> BoardBlock? {
        items.first { $0.id == preferred && $0.kind == .pdf } ?? items.last { $0.kind == .pdf }
    }

    static func destination(item: BoardBlock, viewport: CGSize) -> (scale: CGFloat, center: CGPoint) {
        let frame = item.focusFrame
        let center = CGPoint(x: frame.midX, y: frame.midY)
        let box = frame.applying(CGAffineTransform(rotationAngle: item.rotation)).standardized
        guard min(box.width, box.height) > 0 else { return (1, center) }
        let fit = min((viewport.width - 112) / box.width, (viewport.height - 64) / box.height)
        return (max(Board.magnification.lowerBound, min(1, fit)), center)
    }
}

extension CanvasController {
    // A plain tap on an already imported handout locates it. A writing tool
    // may keep the existing contextual PDF commands without granting object-
    // transform ownership. Explicit layout changes still use apply and Move.
    func locatePDFForWriting(_ original: BoardBlock) -> Bool {
        guard ready, !inkBusy, !committingNotebookEdit, !typingOnCanvas,
              !zoomingBoard, moving == nil, transformSource == nil,
              instrument == .pen || instrument == .marker, original.kind == .pdf,
              blocks.contains(original) else { return false }
        if tools.selectedPDF != original.id { tools.selectedPDF = original.id }
        selected = original.id
        let destination = FilePanelLayout.destination(item: original, viewport: canvas.bounds.size)
        setZoom(destination.scale)
        go(to: destination.center, animated: false)
        return true
    }
}

extension WritingDesk {
    private func notebookPDFPageCount(_ pages: NotePages) -> Int {
        let live = pages.pdfPageCount(drawing: board.canvas.drawing, blocks: board.blocks, blockIndex: board.blockIndex)
        guard let original = board.focus?.original else { return live }
        // Avoid merging the entire focused drawing just to label a menu.
        guard live > pages.sheets.count ||
              pages.pdfPageCount(drawing: original.drawing, blocks: original.blocks) > pages.sheets.count
        else { return live }
        let scene = board.scene
        return pages.pdfPageCount(drawing: scene.drawing, blocks: scene.blocks)
    }

    private struct FileSections: View {
        let source: DeskControlSource
        let items: [BoardBlock]
        let pdfs: [BoardBlock]
        let pdf: BoardBlock?
        let maxRows: CGFloat
        let expanded: Bool

        var body: some View {
            source.desk.fileSections(items, pdfs, pdf, maxRows, expanded: expanded)
        }
    }

    func webFiles(_ source: DeskControlSource) -> some View {
        let items = board.blocks.filter { $0.kind != .text }
        let pdfs = items.filter { $0.kind == .pdf }
        let preferred = board.tools.selectedPDF ?? (board.activeBlock?.kind == .pdf ? board.selected : nil)
        let pdf = FilePanelLayout.selected(pdfs, preferred: preferred)
        let maxRows: CGFloat = min(176, CGFloat(items.count + items.filter { $0.kind == .sheet }.count) * 44)

        return ViewThatFits(in: .vertical) {
            FileSections(source: source, items: items, pdfs: pdfs, pdf: pdf, maxRows: maxRows, expanded: false)
            ScrollView {
                FileSections(source: source, items: items, pdfs: pdfs, pdf: pdf, maxRows: maxRows, expanded: true)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(6)
        .frame(width: source.layout.panelWidth)
        .background { fileGlass }
        .font(.subheadline.weight(.medium))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(fileLabel("文档"))
        .accessibilityIdentifier("file-panel")
        .accessibilityAction(.escape) { filesOpen = false }
    }

    // Authorize the same source again when a receiver actually requests bytes;
    // exporting should never open a closed notebook or build a notebook archive.
    private func originalHandout(_ pdf: BoardBlock) -> OriginalHandoutTransfer? {
        guard board.ready, !account.workspaceLocked, library.current.id == book.id,
              pdf.kind == .pdf, let original = pdf.data, !original.isEmpty,
              original.count <= Documents.maxBytes, DroppedAttachment.hasPDFHeader(original) else { return nil }
        let id = pdf.id, notebook = book.id, directory = book.directory
        let workspace = library.workspace, generation = account.generation
        let filename = DroppedAttachment.filename(pdf.title, ext: "pdf")
        return OriginalHandoutTransfer(filename: filename) { [weak account = account, weak library = library, weak board = board] in
            guard let account, let library, let board, board.ready, !account.workspaceLocked,
                  account.generation == generation, library.workspace == workspace,
                  library.current.id == notebook, library.current.directory == directory,
                  board.blocks.contains(where: { $0.id == id && $0.kind == .pdf && $0.data == original })
            else { throw CancellationError() }
            return original
        }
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
                              _ pdf: BoardBlock?, _ height: CGFloat, expanded: Bool) -> some View {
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
                fileAction(String(localized: "分享整本 PDF · \(notebookPDFPageCount(pages)) 页"), "doc.richtext",
                           purpose: "用于交作业或分享") {
                    filesOpen = false
                    sharePDF()
                }
                .accessibilityIdentifier("file-export-notebook-pdf")
            }
            let generation = account.generation
            fileAction("导入文件（可拖入 PDF 或图片）", "square.and.arrow.up", action: beginDeskFileImport)
            .modifier(AttachmentDropTarget(destination: { captureImportDestination() }, canAccept: {
                filesOpen && !showLibrary && !busy && board.ready && staged == nil && imports.choice == nil &&
                    panel == nil && !pickingPhoto && library.current.directory == book.directory && ownsDeskWork(generation)
            }, receive: { attachment, name, destination in
                try stageDocument(attachment.importCandidate(named: name), destination: destination)
                filesOpen = false
            }, issue: { board.issue = $0 }))
            .id(generation)
            .id(book.id)
            .accessibilityIdentifier("file-import")
            fileAction("导入图片", "photo.on.rectangle") {
                filesOpen = false
                pickingPhoto = true
            }
            .accessibilityIdentifier("photo-import")
            if VNDocumentCameraViewController.isSupported {
                fileAction("扫描为 PDF", "doc.viewfinder") {
                    filesOpen = false
                    panel = .scanner
                }.accessibilityIdentifier("file-scan-pdf")
            }
            fileAction("题目本", "book.pages") {
                filesOpen = false
                openFullQuestions { showQuestions = true }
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
                    shareAnnotatedPDF(pdf)
                }
                .accessibilityIdentifier("file-export-pdf")
                if let original = originalHandout(pdf) {
                    let label = fileLabel("分享或拖出原始 PDF（不含笔记批注）")
                    ShareLink(item: original, preview: SharePreview(original.filename, image: Image(systemName: "doc"))) {
                        FileLabelRow(label, "doc")
                    }
                    .buttonStyle(FileRowStyle())
                    .draggable(original) { Label(original.filename, systemImage: "doc") }
                    .accessibilityIdentifier("file-original-pdf-transfer")
                    .disabled(busy)
                }
            }

            if board.allBlocks.contains(where: { $0.recording != nil }) {
                Button {
                    filesOpen = false
                    confirmLessonExport = true
                } label: { FileLabelRow(String(localized: "导出离线课堂笔记", table: "Documents"), "waveform") }
                .buttonStyle(.plain).disabled(busy || board.voice.capturing)
                .accessibilityIdentifier("export-offline-lesson")
            }
            fileAction("保存可编辑备份", "externaldrive", purpose: "用于恢复，不是 PDF") {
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
                Button(fileLabel("扫描为 PDF"), systemImage: "doc.viewfinder") {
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
            }.modifier(BackupAvailability(ink: board.inkControls, notReady: !board.ready))
            if CloudAccount.cloudAccountsEnabled && account.drive && account.inAccountWorkspace && !account.isAdmin && !account.usesApple {
                Button("Google Drive 备份", systemImage: "icloud.and.arrow.up") {
                    beginFileBackup(.driveV2Backup)
                }
                .modifier(BackupAvailability(ink: board.inkControls, notReady: !board.ready))
                .accessibilityIdentifier("file-drive-v2-backup")
            }
            Button(fileLabel("预览备份（不导入）"), systemImage: "eye") {
                filesOpen = false
                panel = .previewBackup
            }.accessibilityIdentifier("file-preview-backup")
            Button(fileLabel("从备份恢复为副本"), systemImage: "doc.on.doc") {
                beginFileBackup(.restoreBackup)
            }.modifier(BackupAvailability(ink: board.inkControls, notReady: !board.ready))
            Button("分享当前画面（图片）", systemImage: "photo") {
                filesOpen = false
                share("png") {
                    board.finishCanvasText()
                    guard let data = board.snapshot().pngData() else { throw DocumentError.invalid }
                    return data
                }
            }
            if let pages = board.pages {
                Button("分享整本 PDF · \(notebookPDFPageCount(pages)) 页", systemImage: "doc.richtext") {
                    filesOpen = false
                    sharePDF()
                }
            } else if let selected = board.activeBlock, selected.supportsMarkup {
                Button("分享《\(selected.title)》批注 PDF", systemImage: "doc.richtext") {
                    filesOpen = false
                    sharePDF()
                }.accessibilityIdentifier("file-export-selected-markup-pdf")
            }
            Button("导入旧版 .mileswrite 备份", systemImage: "clock.arrow.circlepath") {
                beginFileBackup(.restoreLegacyBackup)
            }.modifier(BackupAvailability(ink: board.inkControls, notReady: !board.ready))
        } label: { FileLabelRow(fileLabel("更多操作"), "ellipsis.circle") }
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .disabled(busy)
    }

    private func fileRows(_ items: [BoardBlock]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(items) { item in
                Button { visit(item) } label: {
                    FileLabelRow(item.title.isEmpty ? fileLabel("文档") : item.title,
                                 item.kind == .recording ? "waveform" : item.kind == .image ? "photo" : "doc")
                }
                .buttonStyle(FileRowStyle())
                .disabled(busy)
                if item.kind == .sheet {
                    fileAction("下载 Excel", "square.and.arrow.down") {
                        perform {
                            let file = try TutorWorkbook.write(item, excel: true)
                            let session = DeskShareSession(url: file, ownedDirectory: file.deletingLastPathComponent())
                            do { try showDeskShare(session) }
                            catch { session.discardOwnedDirectory(); throw error }
                            filesOpen = false
                        }
                    }
                    .accessibilityLabel(fileLabel("下载 Excel") + " " + item.title)
                }
            }
        }
    }

    private func fileAction(_ title: String, _ icon: String, purpose: String? = nil,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            FileLabelRow(fileLabel(title), icon, purpose: purpose.map(fileLabel))
        }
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
        if item.kind == .pdf, board.instrument == .pen || board.instrument == .marker {
            guard board.locatePDFForWriting(item) else { return }
            filesOpen = false
            return
        }
        filesOpen = false
        if item.kind == .pdf { board.tools.selectedPDF = item.id }
        board.instrument = .move
        board.selected = item.id
        let destination = FilePanelLayout.destination(item: item, viewport: board.canvas.bounds.size)
        board.setZoom(destination.scale)
        board.go(to: destination.center, animated: false)
    }
}

private struct FileRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.primary.opacity(configuration.isPressed ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 16))
            .hoverEffect(.highlight)
    }
}

// Unlike dropDestination(for:), this gate counts providers and checks the current
// desk before loading anything. Hover never reads data or acts as consent.
private struct AttachmentDropTarget: ViewModifier {
    let destination: @MainActor () -> DeskFileImportSelection
    let canAccept: @MainActor () -> Bool
    let receive: @MainActor (DroppedAttachment, String?, DeskFileImportSelection) throws -> Void
    let issue: @MainActor (String) -> Void
    @State private var targeted = false
    @State private var ticket: UUID?
    @State private var loading: Progress?

    func body(content: Content) -> some View {
        content
            .overlay {
                if targeted {
                    RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, lineWidth: 2)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .overlay(alignment: .trailing) {
                if ticket != nil {
                    ProgressView().controlSize(.small).padding(.trailing, 6)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .onDrop(of: [UTType.pdf, .image], isTargeted: $targeted) { providers in
                guard canAccept(), ticket == nil else { return false }
                guard providers.count == 1, let provider = providers.first else {
                    issue(fileLabel("请一次拖入一个 PDF 或一张图片。"))
                    return false
                }
                let id = UUID(), name = provider.suggestedName
                let target = destination()
                ticket = id
                loading = provider.loadTransferable(type: DroppedAttachment.self) { result in
                    Task { @MainActor in
                        guard ticket == id else { return }
                        ticket = nil
                        loading = nil
                        guard canAccept() else { return }
                        switch result {
                        case let .success(attachment):
                            do { try receive(attachment, name, target) }
                            catch { issue(error.localizedDescription) }
                        case let .failure(error):
                            guard !(error is CancellationError) else { return }
                            issue(fileLabel("无法拖入该文件。请改用文件选择器。"))
                        }
                    }
                }
                return true
            }
            .onDisappear {
                ticket = nil
                loading?.cancel()
                loading = nil
            }
    }
}


// These controls react to contact/settling edges without invalidating the
// entire writing desk. The action itself still checks the live controller.
private struct BackupAvailability: ViewModifier {
    let ink: CanvasInkControlState
    let notReady: Bool

    func body(content: Content) -> some View {
        content.disabled(notReady || ink.busy || ink.recordingLocked)
    }
}
