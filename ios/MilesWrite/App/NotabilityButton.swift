import SwiftUI

struct NotabilityButton: View {
    @ObservedObject var account: CloudAccount
    @ObservedObject var library: Library
    @State private var status = ""
    @State private var active = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button {
                    run(disconnect: false)
                } label: {
                    Label("同步 Notability", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.bordered)
                if account.notability {
                    Button("断开连接") { run(disconnect: true) }.font(.footnote)
                }
            }.disabled(account.working || active)
            if status.isEmpty {
                Text("从 Google Drive 的 Notability 文件夹导入 PDF 和 .note 手写笔迹")
            } else { Text(status) }
        }
        .font(.subheadline)
        .onChange(of: account.subject) { _, _ in status = "" }
    }

    private func run(disconnect: Bool) {
        active = true
        let owner = account.subject
        Task { @MainActor in
            defer { active = false }
            await account.perform {
                guard account.subject == owner else { throw CloudFailure.identity }
                if disconnect {
                    try await account.disconnectNotes()
                    status = String(localized: "已断开 Notability 连接，已导入的画板仍然保留")
                } else { try await sync() }
            }
            if owner != account.subject { status = "" }
            else if !account.message.isEmpty { status = account.message }
        }
    }

    @MainActor
    private func sync() async throws {
        status = String(localized: "正在检查 Google Drive 中的 Notability 备份…")
        var data = try await account.request("notability-token", method: "POST")
        if !account.notability || (try? JSONDecoder().decode(CloudDrive.Grant.self, from: data)) == nil {
            try await account.google(notes: true)
            data = try await account.request("notability-token", method: "POST")
        }
        let grant = try JSONDecoder().decode(CloudDrive.Grant.self, from: data)
        let drive = CloudDrive(account: account, grant: grant, generation: account.generation, interactive: false, notes: true)
        let files = try await drive.backups()
        if files.isEmpty {
            status = String(localized: "未找到备份，请检查 Google Drive 的 Notability 文件夹")
            return
        }
        var imported = 0, skipped = 0, errors = [String]()
        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            guard account.acceptsDrive(subject: grant.subject, generation: drive.generation, notes: true) else { throw CloudFailure.identity }
            guard let version = file.sha256Checksum ?? file.modifiedTime else { errors.append(file.name); continue }
            let source = file.id + ":" + version
            if library.books.contains(where: { $0.notabilitySource == source }) { skipped += 1; continue }
            status = String(format: String(localized: "正在导入 %lld/%lld · %@"), index+1, files.count, file.name)
            do {
                let board = try await drive.downloadNote(file)
                try Task.checkCancellation()
                guard account.acceptsDrive(subject: grant.subject, generation: drive.generation, notes: true) else { throw CloudFailure.identity }
                try library.importNote(board, title: file.name, source: source)
                imported += 1
            } catch is CancellationError { throw CancellationError() }
            catch CloudFailure.identity { throw CloudFailure.identity }
            catch { errors.append(file.name) }
        }
        status = String(format: String(localized: "已导入 %lld 份，跳过 %lld 份，失败 %lld 份"), imported, skipped, errors.count)
        if !errors.isEmpty {
            status += " · " + errors.prefix(3).joined(separator: "、") + " · " + String(localized: "请检查文件大小或尝试 PDF 备份")
        }
    }
}
