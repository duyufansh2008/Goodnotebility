import SwiftUI

struct NotabilityImportSummary {
    private(set) var pdfPages = 0
    private(set) var strokes = 0

    mutating func include(_ board: Board) {
        for block in board.blocks where block.kind == .pdf { pdfPages += block.pdfSizes?.count ?? 0 }
        strokes += board.drawing.strokes.count
    }
}

struct NotabilityButton: View {
    @ObservedObject var account: CloudAccount
    @ObservedObject var library: Library
    @State private var drive: CloudDrive?
    @State private var browsing = false
    @State private var status = ""

    var body: some View {
        Button {
            let owner = account.subject
            status = ""
            Task {
                await account.perform {
                    let client = try await authorize(owner: owner)
                    drive = client
                    browsing = true
                }
            }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Label(String(localized: "从 Notability 备份导入", table: "Documents"), systemImage: "folder.badge.plus")
                    Text("从 Google Drive 单次导入。PDF 保留原貌，.note 尝试读取可编辑笔迹。请保留原备份。", tableName: "Documents")
                        .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier("notability-import")
        .sheet(isPresented: $browsing, onDismiss: { drive = nil }) {
            if let drive {
                DriveFolderPicker(drive: drive) { folder in
                    browsing = false
                    Task {
                        await account.perform {
                            try await sync(drive: drive, folder: folder)
                        }
                    }
                }
            }
        }
        .onChange(of: account.generation) { _, generation in
            // The consent flow can refresh this same account's session.
            if drive?.generation != generation { browsing = false; status = "" }
        }
        if !status.isEmpty { Text(status).font(.footnote) }
    }

    @MainActor
    private func authorize(owner: String) async throws -> CloudDrive {
        guard account.subject == owner, account.inAccountWorkspace else { throw CloudFailure.identity }
        var authorized = try await account.googleGrant(notes: true)
        if authorized == nil {
            try await account.google(notes: true)
            authorized = try await account.googleGrant(notes: true)
        }
        guard let grant = authorized,
              account.notability, account.subject == owner, grant.subject == owner else {
            throw CloudFailure.service(String(localized: "请使用当前 Google 账号授权读取 Drive 文件夹。", table: "Documents"))
        }
        return CloudDrive(account: account, grant: grant, generation: account.generation, interactive: false, notes: true)
    }

    @MainActor
    private func sync(drive: CloudDrive, folder: String) async throws {
        var drive = drive
        let grant = drive.grant
        account.driveProgress(String(localized: "正在检查 Google Drive 中的 Notability 备份…", table: "Documents"))
        let files = try await drive.backups(in: folder)
        if files.isEmpty {
            status = String(localized: "所选文件夹及其子文件夹中没有 PDF 或 .note 备份", table: "Documents")
            return
        }
        var imported = 0, skipped = 0, errors = [String]()
        var summary = NotabilityImportSummary()
        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            guard account.acceptsDrive(subject: grant.subject, generation: drive.generation, notes: true) else { throw CloudFailure.identity }
            guard let version = file.sha256Checksum ?? file.modifiedTime else { errors.append(file.name); continue }
            let source = file.id + ":" + version
            if library.books.contains(where: { $0.notabilitySource == source }) { skipped += 1; continue }
            account.driveProgress(String(format: String(localized: "正在导入 %lld/%lld · %@", table: "Documents"), index+1, files.count, file.name))
            do {
                drive = try await drive.refreshedForImport()
                let board = try await drive.downloadNote(file)
                try Task.checkCancellation()
                guard account.acceptsDrive(subject: grant.subject, generation: drive.generation, notes: true) else { throw CloudFailure.identity }
                guard !library.books.contains(where: { $0.notabilitySource == source }) else { skipped += 1; continue }
                try library.importNote(board, title: file.name, source: source)
                summary.include(board)
                imported += 1
            } catch is CancellationError { throw CancellationError() }
            catch CloudFailure.identity { throw CloudFailure.identity }
            catch { errors.append(file.name) }
        }
        status = String(format: String(localized: "已导入 %lld 份，跳过 %lld 份，失败 %lld 份", table: "Documents"), imported, skipped, errors.count)
        if imported > 0 {
            status += "\n" + String(localized: "本次读到 PDF \(summary.pdfPages) 页、可编辑笔迹 \(summary.strokes) 笔。录音、文字和其他附件是否完整，请对照原件核实。", table: "Documents")
        }
        if !errors.isEmpty {
            status += " · " + errors.prefix(3).joined(separator: "、") + " · " + String(localized: "请检查文件大小或尝试 PDF 备份", table: "Documents")
        }
    }
}

private struct DriveFolderPicker: View {
    let drive: CloudDrive
    let select: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var path = [CloudDrive.Backup]()
    @State private var folders = [CloudDrive.Backup]()
    @State private var error = ""
    @State private var loading = true
    @State private var retry = 0
    private var current: String { path.last?.id ?? "root" }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if !path.isEmpty {
                        Button { path.removeLast() } label: {
                            Label("上一级文件夹", systemImage: "arrow.up")
                        }
                    }
                    if loading {
                        ProgressView("正在读取 Drive…")
                    } else if !error.isEmpty {
                        Text(error)
                        Button("重试") { retry += 1 }
                    } else if folders.isEmpty {
                        Text("没有子文件夹", tableName: "Documents").foregroundStyle(.secondary)
                    } else {
                        ForEach(folders) { folder in
                            Button { path.append(folder) } label: {
                                HStack {
                                    Label(folder.name, systemImage: "folder.fill")
                                    Spacer()
                                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } header: {
                    Text(path.last?.name ?? String(localized: "我的云端硬盘", table: "Documents")).textCase(nil)
                } footer: {
                    Text("打开 Notability 备份所在的文件夹。导入范围包括子文件夹中的 PDF 和 .note 文件。", tableName: "Documents")
                }
            }
            .navigationTitle("Google Drive")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                Button("导入此文件夹") { select(current) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(loading || !error.isEmpty || path.isEmpty).padding()
            }
            .task(id: current + ":" + String(retry)) {
                let id = current
                loading = true
                error = ""
                do {
                    let results = try await drive.entries(in: id, foldersOnly: true)
                    try Task.checkCancellation()
                    folders = results.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                } catch {
                    if Task.isCancelled { return }
                    self.error = error.localizedDescription
                }
                loading = false
            }
        }
        .buttonStyle(.automatic)
    }
}
