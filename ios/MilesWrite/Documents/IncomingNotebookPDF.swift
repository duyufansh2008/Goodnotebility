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
        guard showLibrary, let name = pdfNavigation.filter(in: .init(workspace: library.workspace,
                                                                     generation: account.generation)),
              !name.isEmpty, library.categories.contains(name) else { return nil }
        return name
    }

    func receiveNotebookPDF(_ url: URL) {
        guard url.isFileURL, url.pathExtension.lowercased() == "pdf",
              incomingPDF == nil, buildingPDF == nil, !busy, !account.workspaceLocked,
              library.workspaceIsReadable, library.workspace == account.intendedWorkspaceKey,
              library.current.id == book.id, library.current.directory == book.directory else { return }
        incomingPDF = IncomingNotebookPDF(url: url, context: backupContext,
                                           onShelf: showLibrary, category: deliveryCategory)
    }

    private func accepts(_ file: IncomingNotebookPDF) -> Bool {
        file.matches(backupContext, onShelf: showLibrary, category: deliveryCategory) &&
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
            .confirmationDialog(String(localized: "如何打开这份 PDF？", table: "Library"),
                isPresented: Binding(get: { incomingPDF.map(accepts) == true },
                                     set: { if !$0 { incomingPDF = nil } }),
                titleVisibility: .visible, presenting: incomingPDF) { file in
                    Button(String(localized: "从 PDF 建笔记", table: "Library")) {
                        guard accepts(file) else { return }
                        buildingPDF = file
                    }
                    if !file.onShelf && board.ready {
                        Button(String(localized: "导入当前笔记", table: "Library")) {
                            guard accepts(file), board.ready else { return }
                            load(file.url)
                        }
                    }
                    Button("取消", role: .cancel) {}
                } message: { file in
                    Text(verbatim: [file.url.lastPathComponent, file.onShelf ? file.category : book.name]
                        .compactMap { $0 }.joined(separator: "\n"))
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
        buildingPDF = nil
    }
}
