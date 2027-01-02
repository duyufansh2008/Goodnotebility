import PencilKit
import SwiftUI
import Observation
import PhotosUI
import ImageIO
import UniformTypeIdentifiers
import PDFKit

@MainActor @Observable
final class DeskImportState {
    var choice: Documents.ImportCandidate?
    var selection: DeskFileImportSelection?
    var job: (selection: DeskFileImportSelection, task: Task<Void, Never>)?
    var offer: (id: String, selection: DeskFileImportSelection)?
    var pages: DeskPDFPageInsertion?
    var dismissing = false
    @ObservationIgnored var mediaTask: Task<Void, Never>?
    @ObservationIgnored var provider: Progress?
    @ObservationIgnored var externalTask: Task<Void, Never>?

    func acceptsPaste(staged: BoardBlock?) -> Bool {
        staged == nil && choice == nil && pages == nil && selection == nil && job == nil
    }

    // Cancel just the matching preview, even if the original offer expired.
    // A delayed cancellation must never consume a newer offer.
    func clearOffer(_ id: String, staged: inout BoardBlock?) {
        if staged?.id == id { staged = nil }
        guard offer?.id == id else { return }
        offer = nil
        if pages?.candidate.block.id == id { pages = nil }
        if choice?.block.id == id { choice = nil }
    }

    func cancelTransient() {
        provider?.cancel()
        mediaTask?.cancel()
        externalTask?.cancel()
    }
}

// A Files picker may complete while its sheet is still animating away.
// Remember a single result for the exact editor that opened that picker.
struct DeskFileImportSelection {
    enum Origin {
        case ordinary
        case file(UUID?)
        case transfer(UUID?)
    }

    enum SinglePDFPlacement: Equatable {
        case useExistingPlacement, inserted, retry
    }

    let id = UUID()
    let context: NotebookBackupTicket
    let canvas: String
    let origin: Origin
    private(set) var url: URL?
    private var completed = false

    init(context: NotebookBackupTicket, canvas: String, origin: Origin = .ordinary) {
        self.context = context
        self.canvas = canvas
        self.origin = origin
    }

    func ownsDestination(_ current: NotebookBackupTicket, canvas: String) -> Bool {
        self.canvas == canvas && context.workspace == current.workspace && context.book == current.book
    }

    @MainActor
    func insertSinglePDF(_ candidate: Documents.ImportCandidate, into board: CanvasController,
                                current: NotebookBackupTicket, canvas: String,
                                writerGeneration: UInt64?) throws -> SinglePDFPlacement {
        guard candidate.block.kind == .pdf, Documents.pageCount(candidate.block) == 1 else {
            return .useExistingPlacement
        }
        let capturedPage: UUID?
        switch origin {
        case .ordinary: return .useExistingPlacement
        case .file(let page):
            guard url?.isFileURL == true else { return .retry }
            capturedPage = page
        case .transfer(let page):
            capturedPage = page
        }
        // insertPages settles inline text before planning. A retired destination
        // must be declined first, without settling an unrelated draft on another page.
        guard context == current, ownsDestination(current, canvas: canvas),
              writerGeneration == current.generation, let capturedPage,
              board.containsPDFInsertionPage(capturedPage), board.canEditPages else { return .retry }
        let inserted = try board.insertPages([NotePages.singleImportPage(candidate.block)], after: capturedPage)
        return inserted ? .inserted : .retry
    }

    mutating func receive(_ url: URL?, id: UUID) -> Bool {
        guard id == self.id, !completed else { return false }
        completed = true
        self.url = url
        return true
    }
}

/// The external system-URL entry point does not borrow the in-app picker's retry.
enum ExternalEditableBackupAdmission: Equatable {
    case ignore, accept, notifyBusy

    static func evaluate(_ url: URL, ownsDestination: Bool, busy: Bool) -> Self {
        guard ownsDestination, url.isFileURL else { return .ignore }
        guard busy else { return .accept }
        return url.pathExtension.lowercased() == "mwpk" ? .notifyBusy : .ignore
    }

    static func appendingNotice(_ notice: String, to prior: String?) -> String {
        guard let prior, !prior.isEmpty else { return notice }
        let suffix = "\n\n" + notice
        return prior == notice || prior.hasSuffix(suffix) ? prior : prior + suffix
    }
}
private struct BackupSelectionError: LocalizedError {
    var errorDescription: String? {
        String(localized: "请选择旧版 .mileswrite 备份。原笔记不会被覆盖。", table: "Backup")
    }
}

/// One in-memory PDF, retained only after the user explicitly asks to insert its pages.
struct DeskPDFPageInsertion {
    enum Status: Equatable { case ready, inserting, retry, inserted }

    let candidate: Documents.ImportCandidate
    let selection: DeskFileImportSelection
    let destinationPage: UUID
    let expiresAt: ContinuousClock.Instant
    private(set) var status: Status = .ready

    init?(candidate: Documents.ImportCandidate, selection: DeskFileImportSelection, destinationPage: UUID,
          now: ContinuousClock.Instant = ContinuousClock().now) {
        guard candidate.allowsPDFPageInsertion, candidate.block.kind == .pdf,
              let size = candidate.block.data?.count, (1...Documents.maxBytes).contains(size) else { return nil }
        self.candidate = candidate
        self.selection = selection
        self.destinationPage = destinationPage
        expiresAt = now.advanced(by: .seconds(300))
    }

    func isCurrent(in context: NotebookBackupTicket, canvas: String, offerID: String?, nonce: UUID?,
                   now: ContinuousClock.Instant = ContinuousClock().now) -> Bool {
        now < expiresAt && offerID == candidate.block.id && nonce == selection.id &&
            selection.ownsDestination(context, canvas: canvas) && selection.context == context
    }

    mutating func begin(canInsert: Bool) -> Bool {
        guard status == .ready || status == .retry else { return false }
        status = canInsert ? .inserting : .retry
        return canInsert
    }

    mutating func commit(canInsert: Bool, insert: () throws -> Bool) rethrows -> Bool {
        guard status == .inserting else { return false }
        guard canInsert, try insert() else {
            status = .retry
            return false
        }
        status = .inserted
        return true
    }
}

extension WritingDesk {
    var acceptsPDFPageInsertion: Bool {
        phase == .active && panel == nil && !reading && !showSettings && !showQuestions && !pickingPhoto &&
            !filesOpen && !tutorUI.visible && graphLaunch == nil && sheetInPlace == nil &&
            !rename && sharing == nil && !board.palette && board.pencilMenu == nil
    }

    // Capture the physical sheet before loading a provider, scanning a PDF or
    // presenting Files. Infinite whiteboards keep their interactive placement.
    func captureImportDestination(fromFile: Bool = false) -> DeskFileImportSelection {
        let origin: DeskFileImportSelection.Origin
        if board.pages == nil {
            origin = .ordinary
        } else {
            origin = fromFile ? .file(board.pdfInsertionPage) : .transfer(board.pdfInsertionPage)
        }
        return DeskFileImportSelection(context: backupContext, canvas: library.canvasID, origin: origin)
    }

    func paste() {
        guard !busy, !account.workspaceLocked, library.current.id == book.id,
              imports.acceptsPaste(staged: staged) else { return }
        let generation = account.generation
        let clipboard = UIPasteboard.general
        if let provider = clipboard.itemProviders.first,
           let type = provider.registeredContentTypes.first(where: { type in
               guard let ext = type.preferredFilenameExtension else { return false }
               return ["pdf", "xlsx", "pptx", "docx", "epub", "mov", "mp4", "csv", "png", "jpeg", "jpg", "heic"].contains(ext)
           }), let ext = type.preferredFilenameExtension {
            let name = provider.suggestedName ?? "文档"
            discardPendingPDFPages()
            busy = true
            let destination = captureImportDestination()
            imports.provider = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
                let base = (name as NSString).lastPathComponent as NSString
                let component = String(base.deletingPathExtension.prefix(90)) + "." + ext
                let local = root.appending(path: component)
                do {
                    guard let url, url.isFileURL else { throw DocumentError.invalid }
                    let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
                    guard info.isRegularFile == true, info.isSymbolicLink != true,
                          let bytes = info.fileSize, bytes <= Documents.maxBytes else { throw DocumentError.large }
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: url, to: local)
                    Task { @MainActor in
                        defer {
                            imports.provider = nil
                            busy = false
                            try? FileManager.default.removeItem(at: root)
                        }
                        guard ownsDeskWork(generation), imports.provider?.isCancelled == false else { return }
                        do {
                            let item = try await Documents.loadForPlacement(local, ownedTemporaryCopy: true)
                            guard ownsDeskWork(generation), imports.provider?.isCancelled == false else { return }
                            try stageDocument(item, destination: destination)
                        } catch {
                            if imports.provider?.isCancelled != true, ownsDeskWork(generation) { board.issue = error.localizedDescription }
                        }
                    }
                } catch {
                    try? FileManager.default.removeItem(at: root)
                    Task { @MainActor in
                        busy = false
                        defer { imports.provider = nil }
                        if imports.provider?.isCancelled == false, ownsDeskWork(generation) { board.issue = error.localizedDescription }
                    }
                }
            }
        } else if let data = clipboard.data(forPasteboardType: "com.adobe.pdf") {
            placePDF(data)
        } else if let image = clipboard.image, let data = image.pngData(), data.count <= Documents.maxBytes {
            let size = Documents.fit(image.size, in: CGSize(width: 520, height: 620))
            discardPendingPDFPages()
            staged = BoardBlock(kind: .image, title: "粘贴的图片", frame: CGRect(origin: .zero, size: size), data: data)
        } else if let text = clipboard.string {
            guard text.utf16.count <= 16000 else { board.issue = WebBoardError.large.localizedDescription; return }
            board.apply(BoardBlock(kind: .text, title: "粘贴的文字", text: text))
        } else { board.issue = String(localized: "支持的文档可从文件或剪贴板导入。", table: "Documents") }
    }

    func placePDF(_ data: Data) {
        let generation = account.generation
        guard staged == nil, imports.choice == nil, !busy, ownsDeskWork(generation) else { return }
        discardPendingPDFPages()
        busy = true
        let destination = captureImportDestination()
        imports.mediaTask = Task {
            defer {
                imports.mediaTask = nil
                busy = false
            }
            guard ownsDeskWork(generation) else { return }
            do {
                let candidate = try await Task.detached(priority: .userInitiated) {
                    guard data.count <= Documents.maxBytes else { throw DocumentError.large }
                    return try Documents.pdfForPlacement(named: "文档.pdf", data: data)
                }.value
                guard ownsDeskWork(generation) else { return }
                try stageDocument(candidate, destination: destination)
            } catch {
                if ownsDeskWork(generation) { board.issue = error.localizedDescription }
            }
        }
    }

    func stageDocument(_ candidate: Documents.ImportCandidate, destination: DeskFileImportSelection) throws {
        guard destination.context == backupContext,
              destination.ownsDestination(backupContext, canvas: library.canvasID) else { return }
        discardPendingPDFPages()
        let item = candidate.block
        guard item.kind == .pdf else { staged = item; return }
        switch try destination.insertSinglePDF(candidate, into: board, current: backupContext,
                                               canvas: library.canvasID, writerGeneration: openingOwner()) {
        case .inserted: return
        case .retry: showFileImportRetry(); return
        case .useExistingPlacement:
            // A desk that became paged during a transfer has no captured sheet.
            if board.pages != nil && Documents.pageCount(item) <= 1 {
                showFileImportRetry()
                return
            }
        }
        imports.offer = (item.id, DeskFileImportSelection(context: backupContext, canvas: library.canvasID))
        if board.pages != nil { imports.choice = candidate }
        else { staged = item }
    }

    func clearPDFImportOffer(_ id: String) {
        imports.clearOffer(id, staged: &staged)
    }

    private func currentPDFImportOffer(_ id: String) -> DeskFileImportSelection? {
        guard let offer = imports.offer, offer.id == id, isCurrentImportDestination(offer.selection) else { return nil }
        guard offer.selection.context == backupContext else {
            clearPDFImportOffer(id)
            showFileImportRetry()
            return nil
        }
        return offer.selection
    }

    func canPlaceImportedPDF(_ id: String) -> Bool {
        currentPDFImportOffer(id) != nil
    }

    func placeWholeHandout(_ item: BoardBlock) {
        guard board.ready, currentPDFImportOffer(item.id) != nil else { return }
        imports.choice = nil
        staged = item
    }

    func insertHandoutPages(_ candidate: Documents.ImportCandidate) {
        guard imports.pages == nil, let selection = currentPDFImportOffer(candidate.block.id),
              let page = board.pdfInsertionPage,
              let pending = DeskPDFPageInsertion(candidate: candidate, selection: selection, destinationPage: page)
        else { return }
        imports.choice = nil
        staged = nil
        imports.pages = pending
        retryPDFPageInsertion(selection.id)
    }

    private func currentPDFPageInsertion(_ nonce: UUID) -> DeskPDFPageInsertion? {
        guard let pending = imports.pages, pending.selection.id == nonce,
              isCurrentImportDestination(pending.selection),
              pending.isCurrent(in: backupContext, canvas: library.canvasID,
                                offerID: imports.offer?.id, nonce: imports.offer?.selection.id)
        else { return nil }
        return pending
    }

    func retryPDFPageInsertion(_ nonce: UUID) {
        guard var pending = currentPDFPageInsertion(nonce) else {
            cancelPDFPageInsertion(nonce)
            return
        }
        guard pending.status != .inserting else { return }
        guard board.containsPDFInsertionPage(pending.destinationPage) else {
            cancelPDFPageInsertion(nonce)
            showFileImportRetry()
            return
        }
        let accepted = pending.begin(canInsert: !busy && imports.job == nil &&
                                     acceptsPDFPageInsertion && board.canInsertPendingPDFPages)
        imports.pages = pending
        guard accepted else { return }

        let selection = pending.selection
        let item = pending.candidate.block
        busy = true
        let task = Task {
            defer { endFileImportJob(selection) }
            do {
                let files = try await NotebookBackup.background { try NotePages.splitPDF(item) }
                guard !Task.isCancelled, imports.job?.selection.id == nonce,
                      var current = currentPDFPageInsertion(nonce), current.status == .inserting else { return }
                let page = current.destinationPage
                guard board.containsPDFInsertionPage(page) else {
                    clearPDFImportOffer(item.id)
                    showFileImportRetry()
                    return
                }
                let accepted = try current.commit(canInsert: acceptsPDFPageInsertion && board.canInsertPendingPDFPages) {
                    try board.insertPages(files, after: page)
                }
                guard accepted else { imports.pages = current; return }
                clearPDFImportOffer(item.id)
            } catch {
                guard !Task.isCancelled, currentPDFPageInsertion(nonce) != nil else { return }
                clearPDFImportOffer(item.id)
                board.issue = error.localizedDescription
            }
        }
        imports.job = (selection, task)
    }

    func expirePDFPageInsertion(_ nonce: UUID) {
        guard let pending = imports.pages, pending.selection.id == nonce else { return }
        let sameDestination = isCurrentImportDestination(pending.selection) && pending.selection.context == backupContext
        cancelPDFPageInsertion(nonce)
        if sameDestination && acceptsPDFPageInsertion { showFileImportRetry() }
    }

    func cancelPDFPageInsertion(_ nonce: UUID) {
        guard let pending = imports.pages, pending.selection.id == nonce,
              imports.offer?.selection.id == nonce else { return }
        if imports.job?.selection.id == nonce { imports.job?.task.cancel() }
        clearPDFImportOffer(pending.candidate.block.id)
    }

    func discardPendingPDFPages() {
        if let pages = imports.pages { cancelPDFPageInsertion(pages.selection.id) }
    }

    func importPhoto(_ item: PhotosPickerItem) {
        guard staged == nil, imports.choice == nil, !busy, let generation = openingOwner() else { return }
        discardPendingPDFPages()
        busy = true
        imports.mediaTask = Task {
            defer {
                imports.mediaTask = nil
                busy = false
            }
            guard ownsDeskWork(generation) else { return }
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else { throw DocumentError.invalid }
                guard data.count <= Documents.maxBytes else { throw DocumentError.large }
                let block = try await Task.detached(priority: .userInitiated) {
                    guard let source = Documents.imageSource(for: data),
                          let type = CGImageSourceGetType(source),
                          let ext = UTType(type as String)?.preferredFilenameExtension,
                          let image = Documents.thumbnail(from: source, maxPixel: 1600) else { throw DocumentError.invalid }
                    let size = Documents.fit(image.size, in: CGSize(width: 520, height: 620))
                    return BoardBlock(kind: .image, title: String(localized: "照片") + "." + ext,
                                      frame: CGRect(origin: .zero, size: size), data: data)
                }.value
                guard ownsDeskWork(generation) else { return }
                staged = block
            } catch {
                if ownsDeskWork(generation) { board.issue = error.localizedDescription }
            }
        }
    }

    func beginDeskFileImport() {
        guard staged == nil, imports.choice == nil,
              panel == nil, imports.selection == nil, imports.job == nil, !busy, !showLibrary,
              library.current.id == book.id, library.current.directory == book.directory,
              !account.workspaceLocked else { return }
        imports.selection = captureImportDestination(fromFile: true)
        filesOpen = false
        panel = .importFile
    }

    func cancelDeskFileImport(keepingWorkspace: String? = nil) {
        if let selection = imports.selection, Optional(selection.context.workspace) != keepingWorkspace {
            imports.selection = nil
            if panel == .importFile { panel = nil }
            if let url = selection.url { discardPickedCopy(url) }
        }
        if let job = imports.job, Optional(job.selection.context.workspace) != keepingWorkspace {
            // Keep this slot until the worker drops its buffers and removes its own temporary file.
            job.task.cancel()
        }
        if let offer = imports.offer, Optional(offer.selection.context.workspace) != keepingWorkspace {
            clearPDFImportOffer(offer.id)
        }
    }

    private func endFileImportJob(_ selection: DeskFileImportSelection?) {
        if let selection {
            guard imports.job?.selection.id == selection.id else { return }
            imports.job = nil
        }
        busy = false
    }

    func finishDeskFileImport() {
        guard let selection = imports.selection else { return }
        imports.selection = nil
        guard let url = selection.url else { return } // Cancellation is not an import error.
        guard isCurrentImportDestination(selection) else {
            discardPickedCopy(url)
            return
        }
        guard !busy, imports.job == nil, selection.context == backupContext, url.isFileURL else {
            discardPickedCopy(url)
            showFileImportRetry()
            return
        }
        loadAcceptedFile(url, importedCopy: true, picker: selection)
    }

    private func isCurrentImportDestination(_ picker: DeskFileImportSelection) -> Bool {
        !showLibrary && !account.workspaceLocked && library.current.directory == book.directory &&
            picker.ownsDestination(backupContext, canvas: library.canvasID)
    }

    private func canFinishFileImport(_ picker: DeskFileImportSelection?, context: NotebookBackupTicket) -> Bool {
        guard !Task.isCancelled else { return false }
        if let picker {
            guard imports.job?.selection.id == picker.id, isCurrentImportDestination(picker) else { return false }
            guard context == backupContext else {
                showFileImportRetry()
                return false
            }
            return ownsDeskWork(context.generation)
        }
        return context == backupContext && ownsDeskWork(context.generation)
    }

    private func showFileImportRetry() {
        board.issue = String(localized: "这次导入未完成。请在当前笔记重新选择文件。", table: "Documents")
    }

    private func discardPickedCopy(_ url: URL) {
        guard url.isFileURL,
              url.standardizedFileURL.path.hasPrefix(FileManager.default.temporaryDirectory.standardizedFileURL.path + "/") else { return }
        try? FileManager.default.removeItem(at: url)
    }

    // Called only by the system file-URL delivery path. A rejected URL is never
    // retained here, read, or granted a security scope for a later retry.
    func load(_ externalURL: URL) {
        let ownsDestination = !account.workspaceLocked && library.workspaceIsReadable &&
            library.workspace == account.intendedWorkspaceKey &&
            library.current.id == book.id && library.current.directory == book.directory
        switch ExternalEditableBackupAdmission.evaluate(externalURL, ownsDestination: ownsDestination, busy: busy) {
        case .ignore:
            return
        case .notifyBusy:
            let notice = String(localized: "这次没有打开备份。请等当前操作结束，再从「文件」重试。", table: "Backup")
            board.issue = ExternalEditableBackupAdmission.appendingNotice(notice, to: board.issue)
        case .accept:
            loadAcceptedFile(externalURL)
        }
    }

    func loadAcceptedFile(_ url: URL, importedCopy: Bool = false, legacyBackupOnly: Bool = false,
                                  picker: DeskFileImportSelection? = nil) {
        guard url.isFileURL, !busy, !account.workspaceLocked, library.current.id == book.id else { return }
        discardPendingPDFPages()
        busy = true
        let context = backupContext
        let destination = picker ?? captureImportDestination()
        let task = Task {
            defer {
                if picker == nil { imports.externalTask = nil }
                endFileImportJob(picker)
                if importedCopy { discardPickedCopy(url) }
            }
            do {
                let ext = url.pathExtension.lowercased()
                let isBackup = ext == "mwpk" || ext == "mileswrite"
                if legacyBackupOnly && ext != "mileswrite" { throw BackupSelectionError() }
                if isBackup {
                    // Only a dedicated legacy backup extension enters restore;
                    // ordinary JSON files do not silently become notebooks.
                    let legacy = ext == "mileswrite"
                    let limit = legacy ? WebBoard.legacyRecoveryLimit : NotebookBackup.limit
                    let new = try await NotebookBackup.background {
                        let copy = try Documents.importCopy(url, limit: limit, ownedTemporaryCopy: importedCopy)
                        defer { copy?.discard() }
                        let input = copy?.file ?? url
                        let info = try input.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
                        guard info.isRegularFile == true, info.isSymbolicLink != true,
                              let size = info.fileSize, size <= limit else { throw WebBoardError.large }
                        let data = try Data(contentsOf: input, options: .mappedIfSafe)
                        try Task.checkCancellation()
                        return legacy ? try WebBoard.readLegacyBackup(data) : try BoardStore.readBackup(data)
                    }
                    guard canFinishFileImport(picker, context: context) else { return }
                    if legacyBackupOnly && (!board.ready || board.inkBusy || board.voice.locked) { return }
                    let name = url.deletingPathExtension().lastPathComponent
                    if legacy {
                        guard saveCurrent() else { throw CocoaError(.fileWriteUnknown) }
                        try account.restoreLegacyBackup(new, title: name, to: library)
                    } else {
                        try create(new, name)
                    }
                } else {
                    let candidate = try await Documents.loadForPlacement(url, ownedTemporaryCopy: importedCopy)
                    guard canFinishFileImport(picker, context: context) else { return }
                    if picker != nil {
                        let file = candidate.block
                        let insertsPage = file.kind == .pdf && board.pages != nil && Documents.pageCount(file) == 1
                        guard board.ready, !insertsPage || board.canEditPages else { showFileImportRetry(); return }
                    }
                    try stageDocument(candidate, destination: destination)
                }
            } catch {
                if canFinishFileImport(picker, context: context) {
                    // Advise only a currently authorized account that exposes the
                    // existing Notability backup importer. No new grant or network request.
                    let hasNotesConnection = account.notability && account.inAccountWorkspace &&
                        !account.usesApple && account.subject != "admin"
                    if let documentError = error as? DocumentError {
                        board.issue = documentError.message(in: .main, notabilityDriveAvailable: hasNotesConnection)
                    } else {
                        board.issue = error.localizedDescription
                    }
                }
            }
        }
        if let picker { imports.job = (picker, task) }
        else { imports.externalTask = task }
    }
}
