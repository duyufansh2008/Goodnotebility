import SwiftUI

extension DriveV2Staging.Entry {
    var displayTitle: String {
        title.isEmpty ? String(localized: "笔记备份") : title
    }

    /// Preserve the copy marker even when a restored name reaches the local
    /// library's title limit. Do not rename the source or its remote record.
    var restoredCopyTitle: String {
        let suffix = String(localized: "（Drive 副本）", table: "Backup")
        return String(displayTitle.prefix(max(0, 100 - suffix.count))) + suffix
    }
}

/// A deliberate user action, not part of the automatic V1 sync loop.
struct DriveV2BackupPanel: View {
    let makeBackup: () async throws -> Void
    let list: (String?) async throws -> DriveV2Staging.EntryPage
    let restore: (DriveV2Staging.Entry) async throws -> Void
    let cancel: () -> Void

    @State private var entries: [DriveV2Staging.Entry] = []
    @State private var loaded = false
    @State private var next: String?
    @State private var visitedTokens = Set<String>()
    @State private var askUpload = false
    @State private var loading = false
    @State private var note: String?
    @State private var job: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button("备份当前笔记", systemImage: "icloud.and.arrow.up") { askUpload = true }
                        .disabled(loading)
                } footer: {
                    Text("Google Drive 会在此账号保留私密的可编辑副本，可包含附件和录音，上限 16 MB。现有同步设置不会改变。", tableName: "Backup")
                }
                Section {
                    if loading { ProgressView().accessibilityLabel(Text("正在处理…")) }
                    else if let note { Text(note).foregroundStyle(.secondary) }
                    if loaded && entries.isEmpty { Text("还没有 Drive V2 备份。", tableName: "Backup").foregroundStyle(.secondary) }
                    ForEach(entries) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: item.displayTitle).fontWeight(.medium)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack {
                                Text("备份时间", tableName: "Backup")
                                Text(item.date, format: .dateTime.year().month().day().hour().minute())
                            }
                            .font(.caption).foregroundStyle(.secondary)
                            .accessibilityElement(children: .combine)

                            // The title and date are information, not a hidden
                            // restore action. A bordered button activates only
                            // its own region inside the List row.
                            Button {
                                run { try await restore(item) }
                            } label: {
                                Label {
                                    Text("恢复为新副本", tableName: "Backup")
                                } icon: {
                                    Image(systemName: "arrow.down.doc")
                                }.frame(minHeight: 44)
                            }
                            .buttonStyle(.bordered)
                            .accessibilityValue(Text(verbatim: item.displayTitle + " · " + item.date.formatted(date: .abbreviated, time: .shortened)))
                            .accessibilityHint(Text("恢复后会在当前空间创建并打开独立副本，不会用备份覆盖现有笔记。", tableName: "Backup"))
                            .disabled(loading)
                        }
                    }
                    if let next {
                        Button("更早的备份", systemImage: "clock.arrow.circlepath") {
                            run {
                                guard !visitedTokens.contains(next) else { throw DriveV2Staging.Failure.invalid }
                                let page = try await list(next)
                                guard page.next.map({ !visitedTokens.contains($0) }) ?? true else {
                                    throw DriveV2Staging.Failure.invalid
                                }
                                visitedTokens.insert(next)
                                install(page)
                            }
                        }
                        .disabled(loading)
                    }
                } header: {
                    Text("最近的 Drive V2 备份", tableName: "Backup")
                } footer: {
                    if !entries.isEmpty {
                        Text("恢复后会在当前空间创建并打开独立副本，不会用备份覆盖现有笔记。", tableName: "Backup")
                    }
                }
                Section {
                    Button("刷新 Drive 备份", systemImage: "arrow.clockwise") { refresh() }.disabled(loading)
                }
            }
            .navigationTitle(Text("Google Drive 备份"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { cancel() } }
            }
            .confirmationDialog("要将此笔记备份到 Google Drive 吗？", isPresented: $askUpload, titleVisibility: .visible) {
                Button("确认备份") {
                    run {
                        try await makeBackup()
                        note = String(localized: "已在 Google Drive 核验备份。", table: "Backup")
                        do {
                            let page = try await list(nil)
                            visitedTokens.removeAll(); install(page)
                        } catch {
                            // A failed list refresh doesn't revoke an already verified backup.
                            loaded = false
                        }
                    }
                }
            } message: {
                Text("会将当前笔记和附件发送到你连接的 Google Drive 账号。", tableName: "Backup")
            }
        }
        .onAppear { if !loaded && !loading { refresh() } }
        .onDisappear { job?.cancel() }
    }

    private func refresh() {
        run {
            let page = try await list(nil)
            visitedTokens.removeAll(); install(page)
        }
    }

    private func install(_ page: DriveV2Staging.EntryPage) {
        entries = page.entries; next = page.next; loaded = true
    }

    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !loading else { return }
        loading = true
        note = nil
        job = Task { @MainActor in
            defer { loading = false; job = nil }
            do { try await operation() }
            catch {
                if !Task.isCancelled { note = error.localizedDescription }
            }
        }
    }
}
