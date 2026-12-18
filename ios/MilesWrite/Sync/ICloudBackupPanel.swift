import SwiftUI

struct ICloudBackupPanel: View {
    @ObservedObject var backup: ICloudAutoBackup
    let book: Notebook
    @Environment(\.scenePhase) private var phase
    @State private var requested: ICloudBackupOwner?
    @State private var showRestores = false

    var body: some View {
        SettingsCard {
            Toggle("iCloud 自动备份", isOn: Binding(get: { backup.enabled }, set: { value in
                if value { requested = backup.owner } else { backup.turnOff() }
            }))
            .disabled(!backup.enabled && backup.owner == nil)
            .accessibilityIdentifier("icloud-auto-backup")
            Text("使用系统已登录的 iCloud，将当前空间的已保存笔记备份到应用专用的私人存储。这不是同步，不会覆盖笔记。")
                .font(.footnote).foregroundStyle(.secondary)
            if let error = backup.accountFailure {
                Text(error.iCloudMessage).font(.footnote).foregroundStyle(.secondary)
            } else {
                Label(backup.owner == nil ? "正在检查 iCloud 账户…" : "已检测到系统 iCloud 账户", systemImage: "icloud")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if backup.enabled {
                if let problem = backup.uploadFailure, problem != backup.accountFailure {
                    Text(problem.iCloudMessage).font(.footnote).foregroundStyle(.secondary)
                } else if backup.working || backup.queued {
                    Text(backup.working ? "正在备份到 iCloud…" : "有已保存的修改等待备份").font(.footnote)
                }
                if backup.owner != nil, backup.accountFailure == nil {
                    ICloudNotebookReceipt(backup: backup, book: book)
                        .id(ReceiptRead(book: book, identity: backup.identityVersion,
                                        revision: backup.receiptRevision, working: backup.working,
                                        latest: backup.lastConfirmed))
                }
                if backup.owner != nil, backup.accountFailure == nil, let date = backup.lastConfirmed {
                    LabeledContent {
                        Text(date, format: .dateTime.month().day().hour().minute())
                    } label: {
                        Text("整个空间最近获确认的时间", tableName: "Settings")
                    }.font(.footnote)
                }
                if backup.oversized > 0 {
                    Text("部分笔记超过 128 MB，未自动备份。可在画板菜单手动导出。").font(.footnote)
                }
                if backup.unreadable > 0 {
                    Text("部分本机笔记暂无法验证，未备份。").font(.footnote)
                }
            }
            if backup.accountFailure != .unconfigured {
                Button("重新检查 iCloud", systemImage: "arrow.clockwise") { backup.retry() }
                    .font(.footnote).disabled(backup.working)
            }
            if backup.owner != nil {
                Button("查看 iCloud 备份与恢复副本", systemImage: "clock.arrow.circlepath") { showRestores = true }
                    .accessibilityIdentifier("icloud-restore-open")
            }
        }
        .task { backup.refreshAccount() }
        .onChange(of: phase) { _, value in if value == .active { backup.refreshAccount() } }
        .onChange(of: backup.identityVersion) { _, _ in requested = nil; showRestores = false; backup.refreshAccount() }
        .confirmationDialog("开启 iCloud 自动备份？", isPresented: Binding(
            get: { requested != nil }, set: { if !$0 { requested = nil } }
        ), titleVisibility: .visible, presenting: requested) { owner in
            Button("开启 iCloud 自动备份") { backup.turnOn(owner) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("会把当前空间的笔迹、文字和附件备份到这台设备当前的 iCloud，占用你的 iCloud 存储。关闭后不会删除已有备份。")
        }
        .sheet(isPresented: $showRestores) {
            ICloudBackupHistory(backup: backup, identity: backup.identityVersion)
        }
    }
}

// Only the visible settings row reads the tiny metadata stamp, once per relevant change.
private struct ReceiptRead: Hashable {
    let book: Notebook
    let identity: UUID
    let revision: UUID
    let working: Bool
    let latest: Date?
}

private struct ICloudNotebookReceipt: View {
    let backup: ICloudAutoBackup
    let book: Notebook
    @State private var receipt: ICloudAutoBackup.LocalReceipt?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("《\(book.name)》的 iCloud 备份", tableName: "Settings")
                .fontWeight(.medium)
            switch receipt {
            case .confirmed(let date)?:
                Text("这个本机版本已于 \(date, format: .dateTime.year().month().day().hour().minute()) 获 iCloud 确认。", tableName: "Settings")
            case .unconfirmed?:
                Text("已保存到本机；iCloud 尚未确认这个版本。", tableName: "Settings")
            case .unavailable?:
                Text("暂时无法核对这本笔记的已保存版本。", tableName: "Settings")
            case nil:
                EmptyView()
            }
        }
        .font(.footnote)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .privacySensitive()
        .onAppear { receipt = backup.localReceipt(for: book) }
    }
}

private struct ICloudBackupHistory: View {
    @ObservedObject var backup: ICloudAutoBackup
    let identity: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [ICloudBackupEntry]?
    @State private var selection: ICloudBackupEntry?
    @State private var restoring: Task<Void, Never>?
    @State private var message: LocalizedStringKey?
    @State private var error: LocalizedStringKey?

    var body: some View {
        NavigationStack {
            Group {
                if let entries {
                    List {
                        if let message { Text(message).foregroundStyle(.secondary) }
                        if let error { Text(error).foregroundStyle(.secondary) }
                        if entries.isEmpty { Text("当前空间还没有 iCloud 备份。") }
                        ForEach(entries) { entry in
                            Button { selection = entry } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: entry.title).lineLimit(2)
                                    Text(entry.date, format: .dateTime.year().month().day().hour().minute())
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                            }.disabled(restoring != nil)
                        }
                    }
                } else if let error { Text(error).padding() }
                else { ProgressView() }
            }
            .navigationTitle("iCloud 备份")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
            .confirmationDialog("将这份备份恢复为副本？", isPresented: Binding(
                get: { selection != nil }, set: { if !$0 { selection = nil } }
            ), titleVisibility: .visible, presenting: selection) { entry in
                Button("恢复为副本") { restore(entry) }
                Button("取消", role: .cancel) {}
            } message: { _ in Text("新副本会添加到当前空间，原画板保持不变。") }
        }
        .task {
            do {
                let found = try await backup.backups()
                guard !Task.isCancelled, identity == backup.identityVersion else { return }
                entries = found
            } catch {
                guard !Task.isCancelled else { return }
                self.error = (error as? ICloudBackupFailure)?.iCloudMessage ?? "无法读取 iCloud 备份，请稍后重试。"
            }
        }
        .onDisappear { restoring?.cancel() }
        .onChange(of: backup.identityVersion) { _, _ in dismiss() }
    }

    private func restore(_ entry: ICloudBackupEntry) {
        guard restoring == nil, identity == backup.identityVersion else { return }
        message = nil; error = nil
        restoring = Task {
            defer { restoring = nil }
            do {
                try await backup.restore(entry)
                guard !Task.isCancelled else { return }
                message = "已恢复为新副本，可在画板列表中打开。"
            } catch {
                guard !Task.isCancelled else { return }
                self.error = (error as? ICloudBackupFailure)?.iCloudMessage ?? "无法恢复此备份。未覆盖本机笔记。"
            }
        }
    }
}

private extension ICloudBackupFailure {
    var iCloudMessage: LocalizedStringKey {
        switch self {
        case .unconfigured: return "此安装未配置 iCloud 自动备份。仍可手动导出笔记。"
        case .noAccount: return "未检测到 iCloud 登录，请在系统设置中检查 Apple 账户。"
        case .restricted: return "系统不允许访问此应用的 iCloud 存储，请检查系统设置。"
        case .temporarilyUnavailable, .retry: return "iCloud 暂不可用，待恢复后重试。笔记仍保存在本机。"
        case .accountChanged: return "iCloud 账户或工作空间已变化，请重新检查。"
        case .offline: return "尚未联网，暂未备份。笔记仍保存在本机。"
        case .quota: return "iCloud 空间不足。释放空间后重新检查；本机笔记不受影响。"
        case .tooLarge: return "此备份超过自动备份的大小限制。"
        case .localChanged, .invalid: return "无法验证这份备份。未覆盖本机笔记。"
        }
    }
}
