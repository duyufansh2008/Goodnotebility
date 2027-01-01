import SwiftUI

struct ICloudBackupPanel: View {
    @ObservedObject var backup: ICloudAutoBackup
    let book: Notebook
    let openCopy: (Notebook) throws -> Void
    @Environment(\.scenePhase) private var phase
    @State private var requested: ICloudBackupOwner?
    @State private var history: HistoryScope?

    private struct HistoryScope: Identifiable {
        let id: UUID
        let owner: ICloudBackupOwner
    }

    var body: some View {
        SettingsCard {
            Toggle("iCloud 自动备份", isOn: Binding(get: { backup.enabled }, set: { value in
                if value { requested = backup.owner } else { backup.turnOff() }
            }))
            .disabled(!backup.enabled && backup.owner == nil)
            .accessibilityIdentifier("icloud-auto-backup")
            Text("使用系统已登录的 iCloud，将当前空间的已保存笔记备份到应用专用的私人存储。这不是同步，不会覆盖笔记。", tableName: "Backup")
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
                let issues = backup.issues
                if !issues.isEmpty {
                    DisclosureGroup(String(localized: "上次检查未获确认的笔记", table: "Backup")) {
                        ForEach(issues) { issue in
                            if let name = backup.title(for: issue) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: name).font(.subheadline.weight(.medium))
                                    Text(issue.date, format: .dateTime.month().day().hour().minute())
                                    switch issue.stage {
                                    case .tooLarge: Text("超过 128 MB，请从笔记菜单手动导出。", tableName: "Backup")
                                    case .localRead: Text("本机文件未能验证，请打开笔记核对后重试。", tableName: "Backup")
                                    case .upload(let failure): Text(failure.iCloudMessage)
                                    case .receipt: Text("上传已返回，本机未能保存确认记录，请重试。", tableName: "Backup")
                                    }
                                }.font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
            }
            if backup.accountFailure != .unconfigured {
                Button("重新检查 iCloud", systemImage: "arrow.clockwise") { backup.retry() }
                    .font(.footnote).disabled(backup.working)
            }
            if let owner = backup.owner {
                Button("查看 iCloud 备份与恢复副本", systemImage: "clock.arrow.circlepath") {
                    history = HistoryScope(id: backup.identityVersion, owner: owner)
                }
                    .accessibilityIdentifier("icloud-restore-open")
            }
        }
        .task { backup.refreshAccount() }
        .onChange(of: phase) { _, value in if value == .active { backup.refreshAccount() } }
        .onChange(of: backup.identityVersion) { _, _ in requested = nil; history = nil; backup.refreshAccount() }
        .confirmationDialog("开启 iCloud 自动备份？", isPresented: Binding(
            get: { requested != nil }, set: { if !$0 { requested = nil } }
        ), titleVisibility: .visible, presenting: requested) { owner in
            Button("开启 iCloud 自动备份") { backup.turnOn(owner) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("会把当前空间的笔迹、文字和附件备份到这台设备当前的 iCloud，占用你的 iCloud 存储。关闭后不会删除已有备份。", tableName: "Backup")
        }
        .sheet(item: $history) { scope in
            ICloudBackupHistory(backup: backup, identity: scope.id, owner: scope.owner, openCopy: openCopy)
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

// Only this sheet holds the listing. Starting a new read drops old rows immediately;
// neither a previous account nor an earlier request may repopulate them.
struct ICloudHistoryRead {
    enum Phase: Equatable {
        case loading
        case ready([ICloudBackupEntry], Date)
        case failed(ICloudBackupFailure?)
    }

    private(set) var request = UUID()
    private(set) var phase: Phase = .loading

    mutating func retry() {
        guard phase != .loading else { return }
        request = UUID()
        phase = .loading
    }

    mutating func receive(_ result: Phase, for ticket: UUID, belongsToCurrentIdentity: Bool) {
        guard phase == .loading, ticket == request, belongsToCurrentIdentity else { return }
        phase = result
    }
}

private struct ICloudBackupHistory: View {
    @ObservedObject var backup: ICloudAutoBackup
    let identity: UUID
    let owner: ICloudBackupOwner
    let openCopy: (Notebook) throws -> Void
    @State private var restored: Notebook?
    @Environment(\.dismiss) private var dismiss
    @State private var read = ICloudHistoryRead()
    @State private var selection: ICloudBackupEntry?
    @State private var restoring: Task<Void, Never>?
    @State private var message: LocalizedStringKey?
    @State private var error: String?

    private var verifiedSelection: ICloudBackupEntry? {
        guard identity == backup.identityVersion, owner == backup.owner else { return nil }
        return selection
    }

    var body: some View {
        NavigationStack {
            Group {
                if identity != backup.identityVersion || (backup.owner != nil && backup.owner != owner) {
                    // Do not display another workspace's names while dismissal is animating.
                    ProgressView()
                } else if backup.owner == nil, case .ready = read.phase {
                    // A separate account check can lose its verified owner without rotating
                    // identityVersion. Never render the previous titles in that interval.
                    VStack(spacing: 12) {
                        Text(backup.accountFailure?.historyReadMessage ?? "无法读取 iCloud 备份，请稍后重试。")
                        reloadButton.buttonStyle(.bordered)
                    }.padding()
                } else {
                    switch read.phase {
                    case .loading:
                        ProgressView()
                    case .failed(let failure):
                        VStack(spacing: 12) {
                            Text(failure?.historyReadMessage ?? "无法读取 iCloud 备份，请稍后重试。")
                                .multilineTextAlignment(.center)
                            reloadButton.buttonStyle(.bordered)
                        }.padding()
                    case .ready(let entries, let date):
                        List {
                            LabeledContent {
                                Text(date, format: .dateTime.year().month().day().hour().minute())
                            } label: {
                                Text("列表读取时间", tableName: "Settings")
                            }.font(.footnote).foregroundStyle(.secondary)

                            if let message { Text(message).foregroundStyle(.secondary) }
                            if let restored, backup.owner == owner, identity == backup.identityVersion {
                                Button {
                                    do {
                                        guard identity == backup.identityVersion, owner == backup.owner,
                                              self.restored == restored, restoring == nil else { return }
                                        try openCopy(restored)
                                        dismiss()
                                    } catch {
                                        self.error = String(localized: "暂时无法打开副本，请返回笔记列表查看。")
                                    }
                                } label: {
                                    VStack(alignment: .leading) {
                                        Text("打开恢复副本", tableName: "Backup")
                                        Text(verbatim: restored.name).font(.footnote)
                                    }
                                }.disabled(restoring != nil)
                            }
                            if let error { Text(verbatim: error).foregroundStyle(.secondary) }
                            if entries.isEmpty { Text("当前空间还没有 iCloud 备份。", tableName: "Backup") }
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
                    }
                }
            }
            .navigationTitle(Text("iCloud 备份", tableName: "Backup"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
                if identity == backup.identityVersion, owner == backup.owner, case .ready = read.phase {
                    ToolbarItem(placement: .topBarLeading) { reloadButton }
                }
            }
            .confirmationDialog("将这份备份恢复为副本？", isPresented: Binding(
                get: { verifiedSelection != nil }, set: { if !$0 { selection = nil } }
            ), titleVisibility: .visible, presenting: verifiedSelection) { entry in
                Button("恢复为副本") { restore(entry) }
                Button("取消", role: .cancel) {}
            } message: { entry in
                Text(verbatim: entry.title + "\n" + entry.date.formatted(date: .abbreviated, time: .standard) + "\n" +
                     String(localized: "新副本会添加到当前空间，原画板保持不变。", table: "Backup"))
            }
        }
        .task(id: read.request) { [ticket = read.request] in
            guard identity == backup.identityVersion, backup.owner == nil || backup.owner == owner else { return }
            do {
                let found = try await backup.backups(for: owner)
                guard !Task.isCancelled else { return }
                read.receive(.ready(found, Date()), for: ticket, belongsToCurrentIdentity: identity == backup.identityVersion && owner == backup.owner)
            } catch {
                guard !Task.isCancelled else { return }
                read.receive(.failed(error as? ICloudBackupFailure), for: ticket, belongsToCurrentIdentity: identity == backup.identityVersion && (backup.owner == nil || backup.owner == owner))
            }
        }
        .onDisappear { restoring?.cancel() }
        .onChange(of: backup.identityVersion) { _, _ in dismiss() }
        .onChange(of: backup.owner) { _, found in
            if found != owner {
                selection = nil
                restored = nil
                restoring?.cancel()
                message = nil
                error = nil
                if found != nil { dismiss() }
            }
        }
    }

    private var reloadButton: some View {
        Button {
            guard identity == backup.identityVersion, restoring == nil else { return }
            selection = nil; message = nil; error = nil; restored = nil
            read.retry()
        } label: {
            Text("重新读取备份", tableName: "Settings")
        }
        .disabled(restoring != nil)
        .accessibilityIdentifier("icloud-history-reload")
    }

    private func restore(_ entry: ICloudBackupEntry) {
        guard restoring == nil, identity == backup.identityVersion, owner == backup.owner,
              case .ready(let entries, _) = read.phase, entries.contains(entry) else { return }
        message = nil; error = nil; restored = nil
        restoring = Task {
            defer { restoring = nil }
            do {
                let copy = try await backup.restore(entry)
                guard !Task.isCancelled, identity == backup.identityVersion, backup.owner == owner else { return }
                restored = copy
                message = "已恢复为新副本，可在画板列表中打开。"
            } catch {
                guard !Task.isCancelled, identity == backup.identityVersion, backup.owner == owner else { return }
                self.error = ICloudRestoreMessages.message(for: error)
            }
        }
    }
}

// A restored backup need not correspond to any notebook on this device.
enum ICloudRestoreMessages {
    static func message(for error: any Error) -> String {
        if error is ICloudRestoreWriteFailure {
            return String(localized: "无法确认新副本已保存到本机。请先在画板列表中查看，再重试。", table: "Backup")
        }
        switch error as? ICloudBackupFailure {
        case .offline?:
            return String(localized: "本次未能从 iCloud 读取这份备份。请检查网络后重试。", table: "Backup")
        case .temporarilyUnavailable?, .retry(_)?, .quota?:
            return String(localized: "本次未能从 iCloud 读取这份备份，请稍后重试。", table: "Backup")
        case .invalid?, .tooLarge?, .localChanged?:
            return String(localized: "无法核验这份 iCloud 备份。请重新读取备份列表，或选择其他备份。", table: "Backup")
        case .unconfigured?:
            return String(localized: "此安装未配置 iCloud 备份恢复。", table: "Backup")
        case .noAccount?:
            return String(localized: "未检测到 iCloud 登录，无法恢复备份。请在系统设置中检查 Apple 账户。", table: "Backup")
        case .restricted?:
            return String(localized: "无法访问 iCloud 备份。请在系统设置中检查访问权限。", table: "Backup")
        case .accountChanged?:
            return String(localized: "iCloud 账户或工作空间已变化，请重新打开备份列表。", table: "Backup")
        case nil:
            return String(localized: "无法读取或核验这份 iCloud 备份，请稍后重试。", table: "Backup")
        }
    }
}

private extension ICloudBackupFailure {
    // The upload error text would incorrectly say an existing backup was not made.
    var historyReadMessage: LocalizedStringKey {
        switch self {
        case .offline, .temporarilyUnavailable, .retry, .quota:
            return "无法读取 iCloud 备份，请稍后重试。"
        default: return iCloudMessage
        }
    }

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
