import SwiftUI
import Observation
import PencilKit
import PDFKit

@MainActor @Observable
final class DeskExportState {
    var progress: NotebookPDFExportProgress?
    @ObservationIgnored var task: Task<Void, Never>?
    @ObservationIgnored var lessonTask: Task<Void, Never>?
}

struct NotebookPDFExportSurface: Equatable {
    let tutorVisible: Bool
    let tutorCollapsed: Bool
    let staged: String?
    let offeredPDF: String?
    let pendingPDF: UUID?
    let inlineSheet: String?
}

struct NotebookPDFExportTicket: Equatable {
    let id = UUID()
    let book: UUID
    let directory: URL
    let workspace: String
    let generation: UInt64
    let canvas: String
    let surface: NotebookPDFExportSurface
}

@MainActor @Observable
final class NotebookPDFExportProgress {
    let ticket: NotebookPDFExportTicket
    let total: Int
    var completed = 0

    init(ticket: NotebookPDFExportTicket, total: Int) {
        self.ticket = ticket
        self.total = total
    }
}

// Per-page updates invalidate this overlay alone. The desk observes ticket lifetime.
struct DeskExportProgressView: View {
    let export: NotebookPDFExportProgress
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ProgressView("正在生成整本 PDF…", value: Double(export.completed), total: Double(export.total))
                .accessibilityIdentifier("notebook-pdf-preparing")
            Button(role: .cancel, action: cancel) {
                Text("取消").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("notebook-pdf-cancel")
        }
        .padding(20)
        .frame(maxWidth: 350)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .padding(.horizontal, 20)
        .accessibilityElement(children: .contain)
    }
}

enum NotebookPDFExport {
    case notebook(NotePages)
    case attachment(BoardBlock)

    struct Prepared {
        let directory: URL
        let url: URL
    }

    @MainActor
    static func prepareNotebook(_ scene: Board, pages: NotePages, job: UUID, title: String,
                                parent: URL = FileManager.default.temporaryDirectory,
                                check: () throws -> Void, completed: NotebookPDFPageCompletion) async throws -> Prepared {
        // Show progress and accept cancellation before grouping the snapshot.
        await NoteRenderer.yieldPDFEventTurn()
        try Task.checkCancellation()
        try check()
        let manager = FileManager.default
        let directory = parent.appending(path: job.uuidString, directoryHint: .isDirectory)
        // No other share uses this job directory before it has a final PDF.
        try manager.createDirectory(at: directory, withIntermediateDirectories: false,
                                    attributes: [.protectionKey: FileProtectionType.completeUnlessOpen,
                                                 .posixPermissions: 0o700])
        var keep = false
        defer { if !keep { try? manager.removeItem(at: directory) } }
        let draft = directory.appending(path: UUID().uuidString + ".pdf")
        try Data().write(to: draft, options: [.withoutOverwriting, .completeFileProtectionUnlessOpen])
        let renderer = NoteRenderer(scene, pages: pages)
        try await renderer.writePDFPages(to: draft, check: check, completed: completed)
        try Task.checkCancellation()
        try check()
        guard CGPDFDocument(draft as CFURL)?.numberOfPages == renderer.pdfPageCount else {
            throw DocumentError.invalid
        }
        try manager.setAttributes([.protectionKey: FileProtectionType.completeUnlessOpen], ofItemAtPath: draft.path)
        let name = title.components(separatedBy: CharacterSet(charactersIn: "/\\:")).joined(separator: "-")
        let url = directory.appending(path: String(name.prefix(50)) + ".pdf")
        try manager.moveItem(at: draft, to: url)
        try Task.checkCancellation()
        try check()
        keep = true
        return Prepared(directory: directory, url: url)
    }

    private struct ScopeMissing: LocalizedError {
        var errorDescription: String? {
            String(localized: "无限画布没有整本 PDF。请先选择要导出的文档，或使用「保存可编辑备份」保存画布、「分享当前画面（图片）」保存当前视图。", table: "Documents")
        }
    }

    static func scope(pages: NotePages?, selected: BoardBlock?) throws -> Self {
        if let pages { return .notebook(pages) }
        if let selected, selected.supportsMarkup { return .attachment(selected) }
        // An infinite board is not a page. Never label a viewport image (or
        // an arbitrary attachment) as the user's canvas PDF.
        throw ScopeMissing()
    }
}

extension WritingDesk {
    var notebookPDFExportSurface: NotebookPDFExportSurface {
        // These inline surfaces can already coexist with the Files menu. Keep
        // their current state rather than closing them or rejecting that route.
        .init(tutorVisible: tutorUI.visible, tutorCollapsed: tutorUI.collapsed, staged: staged?.id,
              offeredPDF: imports.choice?.block.id, pendingPDF: imports.pages?.selection.id,
              inlineSheet: sheetInPlace?.id)
    }

    func ownsNotebookPDFExport(_ ticket: NotebookPDFExportTicket) -> Bool {
        phase == .active && UIApplication.shared.isProtectedDataAvailable &&
            !account.workspaceLocked && library.workspaceIsReadable &&
            ticket.workspace == library.workspace && ticket.workspace == account.intendedWorkspaceKey &&
            ticket.generation == account.generation && openingOwner() == ticket.generation &&
            ticket.canvas == library.canvasID && ticket.book == book.id && ticket.directory == book.directory &&
            ticket.book == library.current.id && ticket.directory == library.current.directory &&
            board.ready && !board.typingOnCanvas && !showLibrary && panel == nil && sharing == nil &&
            !showSettings && !reading && !showQuestions && !pickingPhoto &&
            !rename && !filesOpen && graphLaunch == nil &&
            imports.selection == nil && ticket.surface == notebookPDFExportSurface
    }

    func sharePDF() {
        guard board.ready else { return }
        perform {
            let requestedNotebook = board.pages != nil
            if requestedNotebook {
                guard !busy else { return }
                board.finishCanvasText()
            }
            let scope = try NotebookPDFExport.scope(pages: board.pages, selected: board.activeBlock)
            let scene = board.scene
            switch scope {
            case let .notebook(pages):
                beginNotebookPDFExport(scene, pages: pages)
            case let .attachment(item):
                guard !requestedNotebook else { throw DocumentError.invalid }
                try shareFile("pdf") { url in
                    let data = try Documents.annotatedPDF(item, drawing: scene.drawing,
                                                         above: Documents.blocksAbove(item.id, in: scene.blocks))
                    try data.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
                }
            }
        }
    }

    private func beginNotebookPDFExport(_ scene: Board, pages: NotePages) {
        guard !busy, exportUI.progress == nil else { return }
        let ticket = NotebookPDFExportTicket(book: book.id, directory: book.directory,
                                              workspace: library.workspace, generation: account.generation,
                                              canvas: library.canvasID, surface: notebookPDFExportSurface)
        guard ownsNotebookPDFExport(ticket) else { return }
        #if DEBUG && targetEnvironment(simulator)
        let holdFirstPage: Bool
        do {
            holdFirstPage = try NotebookPDFExportUITestGate.claim(ticket.id, book: book, workspace: library.workspace)
        } catch {
            board.issue = "PDF UI fixture is not authorized for this notebook."
            return
        }
        #endif
        let title = book.name
        let total = pages.pdfPageCount(drawing: scene.drawing, blocks: scene.blocks)
        exportUI.progress = NotebookPDFExportProgress(ticket: ticket, total: total)
        busy = true
        exportUI.task = Task { @MainActor in
            var unpublished: NotebookPDFExport.Prepared?
            defer {
                if let unpublished { try? FileManager.default.removeItem(at: unpublished.directory) }
                finishNotebookPDFExport(ticket)
            }
            @MainActor func check() throws {
                try Task.checkCancellation()
                guard exportUI.progress?.ticket == ticket, ownsNotebookPDFExport(ticket) else {
                    throw CancellationError()
                }
            }
            do {
                let prepared = try await NotebookPDFExport.prepareNotebook(scene, pages: pages, job: ticket.id,
                                                                          title: title, check: { try check() }) { count in
                    guard exportUI.progress?.ticket == ticket else { return }
                    exportUI.progress?.completed = count
                    #if DEBUG && targetEnvironment(simulator)
                    if holdFirstPage && count == 1 { try await NotebookPDFExportUITestGate.waitForCancel(ticket.id) }
                    #endif
                }
                unpublished = prepared
                try check()
                // Adopt only this completed job into the existing share sheet
                // and its cleanup. No progress view has a partial URL to share.
                finishNotebookPDFExport(ticket)
                try showDeskShare(DeskShareSession(url: prepared.url, ownedDirectory: prepared.directory))
                unpublished = nil
            } catch is CancellationError {
                // The job-specific staging directory is cleaned at the owner.
            } catch {
                if exportUI.progress?.ticket == ticket, ownsNotebookPDFExport(ticket) {
                    board.issue = error.localizedDescription
                }
            }
        }
    }

    private func finishNotebookPDFExport(_ ticket: NotebookPDFExportTicket) {
        guard exportUI.progress?.ticket == ticket else { return }
        exportUI.progress = nil
        exportUI.task = nil
        busy = false
    }

    func cancelNotebookPDFExport() {
        guard let ticket = exportUI.progress?.ticket else { return }
        let task = exportUI.task
        finishNotebookPDFExport(ticket)
        task?.cancel()
    }
}
