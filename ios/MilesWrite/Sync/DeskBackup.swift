import SwiftUI
import Observation
import PencilKit

@MainActor @Observable
final class DeskBackupState {
    var ticket: NotebookBackupTicket?
    var pickerID: UUID?
    var job: Task<Void, Never>?
}

extension WritingDesk {
    var backupContext: NotebookBackupTicket {
        NotebookBackupTicket(book: library.current.id, workspace: library.workspace, generation: account.generation)
    }

    func beginFileBackup(_ picker: DeskPanel) {
        guard (picker == .backupFolder || picker == .restoreBackup || picker == .restoreLegacyBackup || picker == .driveV2Backup),
              !busy, board.ready,
              !board.inkBusy, !board.voice.locked, !account.workspaceLocked, library.current.id == book.id else { return }
        filesOpen = false
        backupUI.ticket = backupContext
        backupUI.pickerID = UUID()
        panel = picker
    }

    func cancelFileBackup() {
        backupUI.ticket = nil
        backupUI.pickerID = nil
        backupUI.job?.cancel()
        if panel == .backupFolder || panel == .restoreBackup || panel == .restoreLegacyBackup || panel == .driveV2Backup { panel = nil }
    }

    private func finishBackupPicker(_ pickerID: UUID?) -> NotebookBackupTicket? {
        guard let pickerID, pickerID == backupUI.pickerID, let expected = backupUI.ticket else { return nil }
        backupUI.pickerID = nil
        backupUI.ticket = nil
        panel = nil
        return expected
    }

    func completeLegacyFileRestore(_ url: URL?, pickerID: UUID?) {
        guard let expected = finishBackupPicker(pickerID), let url, expected == backupContext,
              book.id == expected.book, !busy, board.ready, !board.inkBusy, !board.voice.locked,
              !account.workspaceLocked else { return }
        loadAcceptedFile(url, importedCopy: true, legacyBackupOnly: true)
    }

    func completeFileBackup(_ url: URL?, restore: Bool, pickerID: UUID?) {
        guard let expected = finishBackupPicker(pickerID) else { return }
        guard let url, !busy, expected == backupContext, book.id == expected.book, !account.workspaceLocked,
              board.ready, !board.inkBusy, !board.voice.locked, saveCurrent() else { return }
        let title = book.name
        let snapshot = restore ? nil : board.scene
        busy = true
        backupUI.job = Task { @MainActor in
            defer { busy = false; backupUI.job = nil }
            do {
                if let snapshot {
                    let destination = try await NotebookBackup.background {
                        let bytes = try NotebookBackup.archive(snapshot)
                        return try NotebookBackup.withGrant(url) { try NotebookBackup.write(bytes, to: url, title: title) }
                    }
                    try Task.checkCancellation()
                    guard expected == backupContext, !account.workspaceLocked else { return }
                    board.issue = String(localized: "备份已写入所选位置。若选择了 iCloud Drive，请在「文件」中查看上传状态。", table: "Backup") + "\n" + destination.lastPathComponent
                } else {
                    let copy = try await NotebookBackup.background {
                        try NotebookBackup.withGrant(url) { try NotebookBackup.read(url) }
                    }
                    try Task.checkCancellation()
                    guard expected == backupContext, !account.workspaceLocked else { return }
                    try create(copy, url.deletingPathExtension().lastPathComponent)
                }
            } catch {
                guard !Task.isCancelled, expected == backupContext, !account.workspaceLocked else { return }
                board.issue = error.localizedDescription
            }
        }
    }

    private func requireDriveV2(_ ticket: NotebookBackupTicket) throws {
        try Task.checkCancellation()
        guard panel == .driveV2Backup, ticket == backupContext, book.id == ticket.book,
              CloudAccount.cloudAccountsEnabled, account.drive, account.inAccountWorkspace,
              !account.workspaceLocked, !account.usesApple, !account.isAdmin,
              board.ready, !board.inkBusy, !board.voice.locked else { throw CloudFailure.identity }
    }

    func driveV2Entries(_ ticket: NotebookBackupTicket, after: String?) async throws -> DriveV2Staging.EntryPage {
        try requireDriveV2(ticket)
        let drive = try await account.driveClient(interactive: false)
        try requireDriveV2(ticket)
        let entries = try await DriveV2Staging(drive: drive).entries(after: after)
        try requireDriveV2(ticket)
        return entries
    }

    func createDriveV2Backup(_ ticket: NotebookBackupTicket) async throws {
        try requireDriveV2(ticket)
        guard !busy, saveCurrent() else { throw DocumentError.invalid }
        let title = book.name
        let snapshot = board.scene
        let bytes = try await NotebookBackup.background {
            try NotebookBackup.archive(snapshot, limit: DriveV2Lab.maxSize, oversized: DriveV2Staging.Failure.tooLarge)
        }
        try requireDriveV2(ticket)
        let drive = try await account.driveClient(interactive: false)
        try requireDriveV2(ticket)
        _ = try await DriveV2Staging(drive: drive).backup(bytes, book: ticket.book, title: title,
                                                        privateRoot: DriveV2Staging.userState)
        try requireDriveV2(ticket)
    }

    func restoreDriveV2Backup(_ entry: DriveV2Staging.Entry, ticket: NotebookBackupTicket) async throws {
        try requireDriveV2(ticket)
        let drive = try await account.driveClient(interactive: false)
        try requireDriveV2(ticket)
        let bytes = try await DriveV2Staging(drive: drive).restore(entry)
        let copy = try await NotebookBackup.background { try BoardStore.readBackup(bytes) }
        try requireDriveV2(ticket)
        guard !busy else { throw DocumentError.invalid }
        // Use the existing safe operation that creates a new notebook with a different ID.
        try create(copy, entry.title.isEmpty ? String(localized: "笔记备份") : entry.title)
        cancelFileBackup()
    }
}
