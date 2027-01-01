import SwiftUI

/// A delivery is an offer in one scene, never permission to change a notebook.
struct IncomingNotebookPDF: Identifiable {
    let id = UUID()
    let url: URL
    let context: NotebookBackupTicket
    let onShelf: Bool
    let category: String?

    func matches(_ current: NotebookBackupTicket, onShelf: Bool, category: String?) -> Bool {
        context == current && self.onShelf == onShelf && self.category == category
    }

    static func prepare(_ url: URL) async throws -> (Board, String) {
        let input = try await Documents.loadForPlacement(url)
        let scene = try await NotebookBackup.background { try input.notebookFromPDF() }
        try Task.checkCancellation()
        let name = url.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        return (scene, name.isEmpty ? Board.noteTitle() : name)
    }
}

extension WritingDesk {
    private var deliveryCategory: String? {
        guard showLibrary, let name = liveShelfNavigation.filter(in: .init(workspace: library.workspace,
                                                                     generation: account.generation)),
              !name.isEmpty, library.categories.contains(name) else { return nil }
        return name
    }

    private var pdfDeliveryScope: ShelfNavigation.Scope? {
        guard !account.workspaceLocked, UIApplication.shared.isProtectedDataAvailable,
              library.workspaceIsReadable, library.workspace == account.intendedWorkspaceKey,
              library.current.id == book.id, library.current.directory == book.directory,
              ownsDeskWork(account.generation) else { return nil }
        return .init(workspace: library.workspace, generation: account.generation)
    }

    func receiveNotebookPDF(_ url: URL) {
        guard !account.workspaceLocked, UIApplication.shared.isProtectedDataAvailable else { return }
        guard liveShelfNavigation.admitPDF(url, ready: access.ready, scope: pdfDeliveryScope,
                                          busy: incomingPDF != nil || buildingPDF != nil || busy) else { return }
        incomingPDF = IncomingNotebookPDF(url: url, context: backupContext,
                                           onShelf: showLibrary, category: deliveryCategory)
        pdfOfferID = incomingPDF?.id
    }

    // Do not present a second modal while the first delivery owns the desk.
    // The name-free receipt survives successful creation of a new notebook.
    @ViewBuilder private var pdfDeliveryNotice: some View {
        if access.ready, phase == .active, !editorBusy, !showingIntro,
           incomingPDF == nil, buildingPDF == nil, imports.job == nil, !imports.dismissing,
           !board.inkBusy, !board.voice.locked, live?.active != true,
           library.recordingDraftNotice == nil, board.issue == nil, library.problem == nil,
           let notice = liveShelfNavigation.pdfRetryNotice(in: pdfDeliveryScope) {
            HStack(alignment: .top, spacing: 8) {
                Text("有 PDF 未打开。请完成当前操作，再从「文件」重新打开。", tableName: "Library")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("external-pdf-retry-notice")
                Button {
                    liveShelfNavigation.dismissPDFRetryNotice(notice, in: pdfDeliveryScope)
                } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }
                .accessibilityLabel("关闭")
                .accessibilityIdentifier("dismiss-external-pdf-retry-notice")
            }
            .padding(12).frame(maxWidth: 480)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .padding()
        }
    }

    private func accepts(_ file: IncomingNotebookPDF) -> Bool {
        access.ready && file.matches(backupContext, onShelf: showLibrary, category: deliveryCategory) &&
            !account.working && !editorBusy && live?.active != true && !board.inkBusy &&
            !board.committingNotebookEdit && !board.voice.locked &&
            UIApplication.shared.isProtectedDataAvailable && ownsDeskWork(file.context.generation)
    }

    var deskWithPDFDelivery: some View {
        deskWithDialogs
            .disabled(buildingPDF != nil)
            .overlay {
                if buildingPDF != nil {
                    VStack(spacing: 14) {
                        ProgressView { Text("正在从 PDF 建笔记…", tableName: "Library") }
                        Button("取消", role: .cancel) { buildingPDF = nil }.frame(minHeight: 44)
                    }.padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                }
            }
            .overlay(alignment: .bottom) { pdfDeliveryNotice }
            .confirmationDialog(String(localized: "如何打开这份 PDF？", table: "Library"),
                isPresented: Binding(get: { incomingPDF.map(accepts) == true },
                                     set: { if !$0 { incomingPDF = nil } }),
                titleVisibility: .visible, presenting: incomingPDF) { file in
                    Button(String(localized: "从 PDF 建笔记", table: "Library")) {
                        guard file.id == pdfOfferID, accepts(file) else { return }
                        pdfOfferID = nil
                        buildingPDF = file
                    }
                    if !file.onShelf && board.ready {
                        Button(String(localized: "导入当前笔记", table: "Library")) {
                            guard file.id == pdfOfferID, accepts(file), board.ready else { return }
                            pdfOfferID = nil
                            load(file.url)
                        }
                    }
                    Button("取消", role: .cancel) { if file.id == pdfOfferID { pdfOfferID = nil } }
                } message: { file in
                    let workspace = account.inAccountWorkspace ? HomeCopy.active.cloud : HomeCopy.active.local
                    Text(verbatim: [file.url.lastPathComponent, workspace, file.onShelf ? file.category : book.name]
                        .compactMap { $0 }.joined(separator: "\n"))
                }
            .task(id: access.ready && phase == .active && !account.workspaceLocked) {
                guard access.ready, phase == .active, !Task.isCancelled, !account.workspaceLocked,
                      let url = liveShelfNavigation.startupPDF, ownsDeskWork(account.generation) else { return }
                liveShelfNavigation.startupPDF = nil
                receiveNotebookPDF(url)
            }
            .onChange(of: backupContext) { _, _ in discardDelivery() }
            .onChange(of: showLibrary) { _, _ in discardDelivery() }
            .onChange(of: deliveryCategory) { _, _ in discardDelivery() }
            .onChange(of: account.workspaceLocked) { _, locked in if locked { discardDelivery() } }
            .onChange(of: phase) { _, next in if next == .background { discardDelivery() } }
            .task(id: buildingPDF?.id) {
                guard let file = buildingPDF else { return }
                defer { if buildingPDF?.id == file.id { buildingPDF = nil } }
                do {
                    let (scene, title) = try await IncomingNotebookPDF.prepare(file.url)
                    guard buildingPDF?.id == file.id, accepts(file) else { return }
                    try create(scene, title, category: file.category)
                    showingIntro = false
                    showLibrary = false
                } catch {
                    if !Task.isCancelled && buildingPDF?.id == file.id { board.issue = error.localizedDescription }
                }
            }
    }

    private func discardDelivery() {
        incomingPDF = nil
        pdfOfferID = nil
        buildingPDF = nil
    }
}
