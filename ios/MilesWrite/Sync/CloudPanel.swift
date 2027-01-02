import SwiftUI
import UniformTypeIdentifiers

struct AccountPanel: View {
    @EnvironmentObject private var iCloudBackup: ICloudAutoBackup
    @ObservedObject var account: CloudAccount
    @ObservedObject var library: Library
    let openCopy: (Notebook) throws -> Void
    @State private var username = ""
    @State private var password = ""
    @State private var disconnecting = false
    private struct DeletionTarget {
        let owner: String
        let generation: UInt64
        let usesApple: Bool
    }
    @State private var deletion: DeletionTarget?
    @State private var appleScene = AppleSceneProbe.Reference()
    @State private var showingJournal = false
    @State private var recovering: CloudRecovery?

    private struct CloudRecovery: Identifiable {
        let id: String
    }

    private enum Detail: String, Identifiable {
        case guest, history
        var id: String { rawValue }
    }
    @State private var detail: Detail?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if account.working {
                SettingsCard { DriveProgress(account: account) }
            } else if !account.message.isEmpty {
                Text(account.message).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if let result = account.googleDeletion {
                GoogleDeletionNotice(result: result) { account.dismissGoogleDeletion() }
                    .disabled(account.working)
            }
            if CloudAccount.cloudAccountsEnabled {
                Group {
                    if !account.subject.isEmpty { signedIn }
                    else if account.offersSignIn { signIn }
                }.disabled(account.working)
            }
            ICloudBackupPanel(backup: iCloudBackup, book: library.current, openCopy: openCopy)
            if CloudAccount.cloudAccountsEnabled && NotebookMirror.configured && account.inAccountWorkspace && !account.isAdmin {
                NotebookMirrorPanel(account: account, library: library).id(account.generation)
            }
            if CloudAccount.cloudAccountsEnabled && account.subject.isEmpty {
                SettingsCard {
                    Toggle("Google Drive 画板同步", isOn: binding(.boards))
                        .accessibilityIdentifier("sync-all-boards")
                    Text("开启时会使用 Google 登录。游客笔记不会自动上传。", tableName: "Sync")
                        .font(.footnote).foregroundStyle(.secondary)
                }.disabled(account.working)
            }
            if account.subject.isEmpty {
                SettingsCard("这台设备") {
                    Button("当前画板的历史版本") { detail = .history }
                        .accessibilityIdentifier("board-history")
                    Link("网页版隐私权政策", destination: URL(string: "https://miles.bar/write/Privacy")!)
                }
                .disabled(account.working)
            }
        }
        .buttonStyle(CloudRowButtonStyle())
        .sheet(item: $detail) { page in
            NavigationStack {
                Group {
                    switch page {
                    case .guest: GuestBoardPicker(account: account)
                    case .history: BoardHistoryPanel(account: account)
                    }
                }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { detail = nil }.disabled(account.working)
                    }
                }
            }
            .interactiveDismissDisabled(account.working)
        }
        .background(AppleSceneProbe(reference: appleScene).frame(width: 0, height: 0))
        .confirmationDialog("删除 Goodnotebility 账户？", isPresented: Binding(
            get: { deletion != nil }, set: { if !$0 { deletion = nil } }), titleVisibility: .visible,
            presenting: deletion) { target in
                if target.usesApple {
                    Button("确认并验证 Apple 账户", role: .destructive) {
                        deletion = nil
                        Task { await account.perform { try await account.deleteAppleAccount(expected: target.owner, anchor: appleScene.view?.window) } }
                    }
                } else {
                    Button("确认并验证 Google 账户", role: .destructive) {
                        deletion = nil
                        Task {
                            await account.perform {
                                try await account.deleteGoogleAccount(expected: target.owner, generation: target.generation)
                            }
                        }
                    }
                }
                Button("取消", role: .cancel) { deletion = nil }
            } message: { target in
                if target.usesApple {
                    Text("删除后无法通过 Apple 登录取回此空间。请先导出要保留的笔记。此操作不会删除 iCloud 或 Google Drive 中的文件。", tableName: "Sync")
                } else {
                    Text("退出登录会结束当前会话。断开 Google Drive 会停止同步。验证当前 Google 账户并提交删除后，Google Drive 自动同步将关闭，应用会请求服务器清除会话和已存授权。请在删除后核对 Google 授权。本机笔记和 Google Drive 文件会保留。", tableName: "Sync")
                }
            }
        .fullScreenCover(isPresented: $showingJournal) { WebJournal(account: account) }
        .onAppear { account.accountPanelVisible = true }
        .task { await account.checkAppleAvailability() }
        .onDisappear { account.accountPanelVisible = false }
        .task { await account.perform { try await account.refresh() } }
        .onChange(of: account.subject) { _, _ in detail = nil }
        .onChange(of: account.visitingGuest) { _, _ in detail = nil }
        .overlay { if account.workspaceLocked { WorkspaceRecovery(account: account, library: library) } }
    }

    @ViewBuilder private var signIn: some View {
        SettingsCard("账户") {
            if account.appleAvailable {
                NativeAppleButton { window in
                    Task { await account.perform { try await account.apple(anchor: window) } }
                }.frame(height: 48).accessibilityIdentifier("settings-apple")
                Text("Apple 登录只打开独立的本机笔记空间，不会开启 iCloud 备份。", tableName: "Sync")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            googleButton
            Text("使用系统浏览器登录 Google。登录后可分别同步画板和常用偏好。", tableName: "Sync")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            DisclosureGroup("管理员登录") {
                Button("使用 Google 网站授权登录") {
                    Task { await account.perform { try await account.webGoogle() } }
                }
                TextField("账号", text: $username).textInputAutocapitalization(.never)
                    .autocorrectionDisabled().textContentType(.username).textFieldStyle(.roundedBorder)
                SecureField("密码", text: $password).textContentType(.password).textFieldStyle(.roundedBorder)
                Button("登录") {
                    Task {
                        defer { password = "" }
                        await account.perform { try await account.admin(username, password) }
                    }
                }.disabled(username.isEmpty || password.isEmpty)
            }
        }
    }

    private var googleButton: some View {
        Button { Task { await account.perform { try await account.google() } } } label: {
            Label("使用 Google 登录", systemImage: "person.crop.circle")
        }.accessibilityIdentifier("settings-sign-in")
    }

    @ViewBuilder private var signedIn: some View {
        SettingsCard {
            HStack {
                Label(account.subject == "admin" ? String(localized: "管理员已登录") : (account.usesApple ? String(localized: "Apple 账户") : "Google Drive"),
                      systemImage: "person.crop.circle.badge.checkmark")
                    .font(.headline)
                Spacer()
                Menu {
                    Button("当前画板的历史版本", systemImage: "clock.arrow.circlepath") { detail = .history }
                    if account.inAccountWorkspace {
                        Button("从游客空间复制画板", systemImage: "doc.on.doc") { detail = .guest }
                    }
                    Button(account.visitingGuest ? String(localized: "返回账号画板") : String(localized: "切换到游客画板", table: "Sync")) {
                        do { try account.changeWorkspace(guest: !account.visitingGuest) }
                        catch { account.message = error.localizedDescription }
                    }.accessibilityIdentifier("workspace-switch")
                    if !account.journalSubject.isEmpty {
                        Button("共享更新日志") { showingJournal = true }
                    }
                    Link("网页版隐私权政策", destination: URL(string: "https://miles.bar/write/Privacy")!)
                    if account.notability {
                        Button("断开 Notability 连接", role: .destructive) {
                            Task { await account.perform { try await account.disconnectNotes() } }
                        }
                    }
                    if account.drive { Button("断开 Google Drive", role: .destructive) { disconnecting = true } }
                    if account.inAccountWorkspace && account.subject != "admin" {
                        Button("删除 Goodnotebility 账户", role: .destructive) {
                            deletion = DeletionTarget(owner: account.subject, generation: account.generation, usesApple: account.usesApple)
                        }
                    }
                    Button("退出登录", role: .destructive) {
                        Task { await account.perform { try await account.logout() } }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44)
                }.accessibilityLabel(Text("账户操作", tableName: "Sync"))
            }
            if !account.usesApple && account.subject != "admin" && account.inAccountWorkspace {
                Divider()
                Toggle("Google Drive 画板同步", isOn: binding(.boards))
                    .accessibilityIdentifier("sync-all-boards")
                Divider()
                DrivePreferenceControl(enabled: binding(.settings))
                Text("这些开关只控制 Google Drive 同步。要单独保存可编辑备份，请使用笔记中的文件菜单。", tableName: "Sync")
                    .font(.footnote).foregroundStyle(.secondary)
                Divider()
                NotabilityButton(account: account, library: library)
                if account.usesNativeGoogle {
                    Link("管理 Google 第三方授权", destination: URL(string: "https://myaccount.google.com/connections")!)
                        .font(.footnote)
                    Text("断开连接会停止本机访问。要撤销 Google 授权，请前往 Google 账户。", tableName: "Sync")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if account.conflictingItems > 0 { ConflictPicker(account: account) }
                else if let remote = account.remoteBoard {
                    Text(account.backupMessage).font(.footnote)
                    Button("恢复云端画板", systemImage: "arrow.triangle.2.circlepath") {
                        recovering = CloudRecovery(id: remote)
                    }
                    .accessibilityIdentifier("recover-remote-board")
                }
                else if account.syncPaused {
                    Button(account.backupMessage) { account.retrySync() }.font(.footnote)
                } else if account.backupEnabled || !account.backupMessage.isEmpty {
                    Text(account.backupMessage).font(.footnote)
                }
                if !account.shelfIssue.isEmpty { Text(account.shelfIssue).font(.footnote) }
                if !account.preferenceIssue.isEmpty { Text(account.preferenceIssue).font(.footnote) }
            } else if account.visitingGuest {
                Button("返回账号画板") { do { try account.changeWorkspace(guest: false) } catch { account.message = error.localizedDescription } }
            }
        }
        .confirmationDialog("断开 Google Drive", isPresented: $disconnecting) {
            Button("断开 Google Drive", role: .destructive) {
                Task { await account.perform { try await account.disconnect() } }
            }
            Button("取消", role: .cancel) {}
        }
        .alert(item: $recovering) { recovery in
            Alert(title: Text("从 Drive 恢复画板", tableName: "Sync"),
                  message: Text("云端版本会另存为新画板，并继续同步。原画板和历史版本保留在本机。", tableName: "Sync"),
                  primaryButton: .default(Text("另存并开启同步", tableName: "Sync")) {
                      Task {
                          await account.perform { try await account.recoverRemoteBoard(recovery.id) }
                      }
                  },
                  secondaryButton: .cancel(Text("取消")))
        }
    }

    private func binding(_ kind: CloudAccount.SyncKind) -> Binding<Bool> {
        Binding(get: { account.isEnabled(kind) }, set: { enabled in
            if !enabled || account.drive {
                account.setSync(kind, enabled: enabled)
            } else {
                Task {
                    await account.perform {
                        if account.subject.isEmpty { try await account.google() }
                        let owner = account.subject
                        guard !owner.isEmpty, account.inAccountWorkspace, !account.isAdmin else { throw CloudFailure.identity }
                        if !account.drive { try await account.google() }
                        guard owner == account.subject, account.drive, account.inAccountWorkspace else { throw CloudFailure.identity }
                        account.setSync(kind, enabled: true)
                    }
                }
            }
        })
    }
}

struct DrivePreferenceControl: View {
    @Binding var enabled: Bool

    var body: some View {
        Toggle(isOn: $enabled) {
            Text("同步常用偏好", tableName: "Sync")
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier("sync-all-settings")
        Text("Google Drive 会同步外观、Apple Pencil 操作、阅读字号等偏好，包括打开助教的手势和性能采样开关。权限、识别设置、长按发送截图开关、助教密钥和对话、采样记录不随偏好同步。", tableName: "Sync")
            .font(.footnote).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct GuestBoardPicker: View {
    @ObservedObject var account: CloudAccount
    @Environment(\.dismiss) private var dismiss
    @State private var candidates: [Notebook] = []
    @State private var selected = Set<UUID>()
    @State private var opened: UInt64?
    @State private var confirmation = false
    @State private var job: Task<Void, Never>?
    @State private var failure = ""

    var body: some View {
        List {
            if let opened, account.inAccountWorkspace, account.generation == opened {
                if !failure.isEmpty { Text(failure).foregroundStyle(.red) }
                if candidates.isEmpty && failure.isEmpty {
                    Text("游客空间里还没有已保存的画板。", tableName: "Sync").foregroundStyle(.secondary)
                } else if !candidates.isEmpty {
                    Section {
                        ForEach(candidates) { book in
                            Button {
                                if !selected.insert(book.id).inserted { selected.remove(book.id) }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: selected.contains(book.id) ? "checkmark.circle.fill" : "circle")
                                    Text(book.name).foregroundStyle(.primary)
                                }.frame(minHeight: 36)
                            }
                            .accessibilityAddTraits(selected.contains(book.id) ? .isSelected : [])
                        }
                    } header: {
                        Text("选择游客画板", tableName: "Sync")
                    } footer: {
                        Text(account.allBoards
                             ? String(localized: "副本会加入账号书架并参与同步。游客原件保留在本机。", table: "Sync")
                             : String(localized: "副本会加入本机账号书架。游客原件保留在本机。", table: "Sync"))
                    }
                    Button("复制所选画板（\(selected.count)）") { confirmation = true }
                        .disabled(selected.isEmpty)
                        .accessibilityIdentifier("guest-copy-request")
                }
            }
        }
        .disabled(job != nil)
        .navigationTitle(Text("复制游客画板", tableName: "Sync"))
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if job != nil { ProgressView("正在复制…").padding().deskMaterial() }
        }
        .confirmationDialog("将所选 \(selected.count) 块画板复制到当前账号的本机书架？",
                            isPresented: $confirmation, titleVisibility: .visible) {
            Button(account.allBoards ? String(localized: "复制并同步画板", table: "Sync") : String(localized: "确认复制，不上传", table: "Sync")) { copySelection() }
            Button("取消", role: .cancel) {}
        }
        .onAppear {
            guard opened == nil else { return }
            opened = account.generation
            do {
                candidates = try account.guestCandidates()
                account.dismissGuestHint()
            } catch { failure = error.localizedDescription }
        }
        .onChange(of: account.generation) { _, _ in
            cancel()
            dismiss()
        }
        .onDisappear { cancel() }
    }

    private func cancel() {
        confirmation = false
        job?.cancel()
        job = nil
        candidates = []
        selected.removeAll()
        opened = nil
    }

    private func copySelection() {
        guard job == nil, let opened, !selected.isEmpty else { return }
        let ids = selected
        failure = ""
        job = Task {
            defer { job = nil }
            do {
                try await account.copyGuests(ids, generation: opened)
                dismiss()
            } catch is CancellationError {
                return
            } catch { failure = error.localizedDescription }
        }
    }
}

struct WorkspaceRecovery: View {
    @ObservedObject var account: CloudAccount
    @ObservedObject var library: Library
    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()
            VStack(spacing: 18) {
                Image(systemName: "lock.shield").font(.largeTitle)
                Text("画板空间切换暂停", tableName: "Sync").font(.headline)
                Text("未能保存原画板或读取目标目录。原有数据已保留，请检查设备空间和文件权限后重试。", tableName: "Sync")
                    .multilineTextAlignment(.center)
                Button("重试切换") { account.retryWorkspace() }.buttonStyle(.borderedProminent)
                LocalRecoveryButton(account: account, library: library)
            }.padding(30).frame(maxWidth: 450)
        }
        .interactiveDismissDisabled()
        .privacySensitive()
    }
}

// Shown only for the failed, intended workspace. The ordinary shelf is unchanged.
struct LocalRecoveryButton: View {
    @ObservedObject var account: CloudAccount
    @ObservedObject var library: Library
    @State private var showing = false

    var body: some View {
        if let key = library.failedWorkspace, key == account.intendedWorkspaceKey {
            Button("查找本机历史副本", systemImage: "clock.arrow.circlepath") { showing = true }
                .buttonStyle(.bordered)
                .sheet(isPresented: $showing) {
                    LocalRecoveryPicker(account: account, library: library, key: key, generation: account.generation)
                        .id(account.generation)
                }
        }
    }
}

private struct LocalRecoveryFile: FileDocument {
    static let type = UTType(exportedAs: "bar.miles.write.board")
    static let readableContentTypes = [type]
    let bytes: Data
    init(bytes: Data) { self.bytes = bytes }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        bytes = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: bytes) }
}

private struct LocalRecoveryPicker: View {
    @ObservedObject var account: CloudAccount
    @ObservedObject var library: Library
    let key: String
    let generation: UInt64
    @Environment(\.dismiss) private var dismiss
    @State private var entries = [Library.RecoveryEntry]()
    @State private var readRequest = UUID()
    @State private var loaded = false
    @State private var problem = ""
    @State private var job: Task<Void, Never>?
    @State private var document: LocalRecoveryFile?
    @State private var fileName = ""
    @State private var exporting = false

    private var current: Bool {
        library.failedWorkspace == key && key == account.intendedWorkspaceKey && generation == account.generation
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("选择一个时间点，检查后将副本存到「文件」的「我的 iPhone」或「我的 iPad」。不会修改书架或自动上传。", tableName: "Sync")
                    if !problem.isEmpty { Text(problem) }
                    if !loaded || job != nil { ProgressView() }
                    if loaded && !problem.isEmpty && entries.isEmpty {
                        Button {
                            guard current, job == nil, !exporting else { return }
                            loaded = false
                            problem = ""
                            readRequest = UUID()
                        } label: { Text("重新读取历史版本", tableName: "Settings") }
                            .accessibilityIdentifier("recovery-history-retry")
                    }
                    if loaded && entries.isEmpty && problem.isEmpty {
                        Text("未找到可供检查的本机历史。原文件已保留；不会猜测其他文件的归属。", tableName: "Sync")
                    }
                    ForEach(entries) { entry in
                        Button {
                            export(entry)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(entry.date, format: .dateTime.year().month().day().hour().minute().second())
                                Text(historyReason(entry.reason) + " · " + String(entry.book.uuidString.prefix(8)))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }.disabled(job != nil || !current)
                    }
                }
            }
            .navigationTitle(Text("本机历史副本", tableName: "Sync"))
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
        .privacySensitive()
        .task(id: readRequest) {
            guard current else { return }
            do {
                guard UIApplication.shared.isProtectedDataAvailable else { throw CloudFailure.identity }
                let found = try await library.recoveryEntries(for: key)
                guard UIApplication.shared.isProtectedDataAvailable else { throw CloudFailure.identity }
                guard current, !Task.isCancelled else { return }
                entries = found
            } catch {
                guard current, !Task.isCancelled else { return }
                problem = String(localized: "无法读取本机历史。请解锁设备后重试；原文件未改动。", table: "Sync")
            }
            loaded = true
        }
        .onDisappear { job?.cancel() }
        .onChange(of: exporting) { _, presented in if !presented { document = nil } }
        .onChange(of: current) { _, valid in if !valid { job?.cancel(); dismiss() } }
        .fileExporter(isPresented: $exporting, document: document, contentType: LocalRecoveryFile.type, defaultFilename: fileName) { result in
            document = nil
            if case .failure(let error) = result, (error as NSError).code != NSUserCancelledError {
                problem = String(localized: "副本未保存。原文件未改动。", table: "Sync")
            }
        }
    }

    private func export(_ entry: Library.RecoveryEntry) {
        guard current, job == nil else { return }
        problem = ""
        job = Task {
            defer { job = nil }
            do {
                let data = try await library.recoveryCopy(entry, for: key)
                guard current, !Task.isCancelled else { return }
                // Never suggest the source filename or expose titles to a provider by default.
                fileName = "Recovered-" + UUID().uuidString
                document = LocalRecoveryFile(bytes: data)
                exporting = true
            } catch {
                guard current, !Task.isCancelled else { return }
                problem = String(localized: "这个版本不完整或不能独立打开。试试其他时间点，原文件未改动。", table: "Sync")
            }
        }
    }
}

private struct ConflictPicker: View {
    @ObservedObject var account: CloudAccount
    @State private var choosing: CloudMerge.Impact?

    var body: some View {
        if let impact = account.conflictImpact {
            Text(verbatim: impact.description).font(.footnote).foregroundStyle(.secondary)
            Button("解决 \(account.conflictingItems) 个对象冲突") { choosing = impact }
                .confirmationDialog("选择冲突对象的保留版本", isPresented: Binding(
                    get: { choosing != nil }, set: { if !$0 { choosing = nil } }
                ), titleVisibility: .visible, presenting: choosing) { shown in
                    Button("保留本机修改并同步") { account.resolve(preferRemote: false, expected: shown.id) }
                    Button("采用远端修改") { account.resolve(preferRemote: true, expected: shown.id) }
                    Button("稍后处理", role: .cancel) {}
                } message: { shown in
                    Text(verbatim: shown.description + "\n" +
                         String(localized: "一次选择适用于以上所有冲突，包括删除。", table: "Sync") + "\n" +
                         String(localized: "关闭面板后会重新核对两端改动。未冲突的内容自动合并，原版和包含远端冲突内容的副本都会保存在本机历史。", table: "Sync"))
                }
                .onChange(of: impact.id) { _, _ in choosing = nil }
        }
    }
}

// Sum only the archive lengths already returned for this notebook. Reading or
// decoding every revision to infer physical storage would be both costly and wrong.
struct NotebookHistoryFileSummary {
    private(set) var bytes: Int64? = 0
    private(set) var automatic = 0
    private(set) var manual = 0
    private(set) var other = 0

    mutating func include(bytes size: Int, reason: String) {
        switch reason {
        case "auto": automatic += 1
        case "manual": manual += 1
        default: other += 1 // Includes conflict recovery and unrecognized legacy reasons.
        }
        // revisions() uses zero when fileSize metadata is unavailable. Do not
        // claim that an unknown/invalid archive occupies zero bytes.
        guard let total = bytes, size > 0, let n = Int64(exactly: size) else { bytes = nil; return }
        let (sum, overflow) = total.addingReportingOverflow(n)
        bytes = overflow ? nil : sum
    }
}

enum NotebookHistoryListing {
    case unread
    case failed
    case ready([Library.History], NotebookHistoryFileSummary)

    init(read: () throws -> [Library.History]) {
        do {
            let rows = try read()
            var summary = NotebookHistoryFileSummary()
            for row in rows { summary.include(bytes: row.size, reason: row.reason) }
            self = .ready(rows, summary)
        } catch { self = .failed }
    }
}

struct BoardHistoryPanel: View {
    @ObservedObject var account: CloudAccount
    @State private var listing: NotebookHistoryListing = .unread
    @State private var selected: Library.History?
    @State private var preview: Library.Preview?
    @State private var previewFailed = false
    @State private var confirming = false
    @State private var notice = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section {
                Button("保存当前版本", systemImage: "archivebox") {
                    do {
                        try account.captureHistory()
                        load()
                        notice = String(localized: "当前版本已保存在本机。")
                    } catch { notice = error.localizedDescription }
                }
                if !notice.isEmpty { Text(notice).font(.footnote) }
            } footer: {
                Text("编辑时约每 5 分钟保留一个版本，最多 12 个。手动和冲突版本单独保留。恢复后会新建副本。", tableName: "Sync")
            }
            switch listing {
            case .unread: ProgressView()
            case .failed:
                Section {
                    Text("暂时无法读取这本笔记的历史版本。原笔记未改动。", tableName: "Settings")
                    Button { load() } label: { Text("重新读取历史版本", tableName: "Settings") }
                        .accessibilityIdentifier("history-list-retry")
                }
            case .ready(let history, let summary):
                if history.isEmpty { Text("尚无历史版本").foregroundStyle(.secondary) }
                else {
                    Section {
                        LabeledContent {
                            if let bytes = summary.bytes {
                                Text(verbatim: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                            } else { Text("暂时无法估算", tableName: "Settings") }
                        } label: { Text("这本笔记的版本文件合计", tableName: "Settings") }
                        Text("自动 \(summary.automatic) 个，手动 \(summary.manual) 个，其他保留版本 \(summary.other) 个。", tableName: "Settings")
                            .font(.footnote).foregroundStyle(.secondary)
                    } footer: {
                        Text("只合计列出的版本文件。它们可能共享内容，此数值不代表设备实际占用或可释放的空间。", tableName: "Settings")
                    }
                    ForEach(history) { entry in
                        Button { selected = entry } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(entry.created.formatted(date: .abbreviated, time: .standard))
                                if entry.size > 0 {
                                    Text(historyReason(entry.reason) + " · " + ByteCountFormatter.string(fromByteCount: Int64(entry.size), countStyle: .file))
                                        .font(.caption).foregroundStyle(.secondary)
                                } else { Text(historyReason(entry.reason)).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                        .accessibilityIdentifier("history-version-\(entry.id)")
                    }
                }
            }
        }
        .navigationTitle("历史版本")
        .onAppear { load() }
        .onChange(of: account.generation) { _, _ in
            preview = nil
            selected = nil
            listing = .unread
            dismiss()
        }
        .sheet(item: $selected, onDismiss: { preview = nil; previewFailed = false }) { entry in
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(entry.created.formatted(date: .abbreviated, time: .standard)).font(.headline)
                        Text(historyReason(entry.reason)).foregroundStyle(.secondary)
                        if let preview {
                            Image(uiImage: preview.image).resizable().scaledToFit()
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(.secondary.opacity(0.25)))
                                .accessibilityLabel(Text("保存位置的笔迹预览", tableName: "Sync"))
                            Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 8) {
                                GridRow { Text("版本", tableName: "Sync"); Text("笔画", tableName: "Sync"); Text("对象", tableName: "Sync") }.foregroundStyle(.secondary)
                                GridRow { Text("所选版本", tableName: "Sync"); Text(String(preview.ink)); Text(String(preview.objects)) }
                                if let ink = preview.savedInk, let objects = preview.savedObjects {
                                    GridRow { Text("当前已保存", tableName: "Sync"); Text(String(ink)); Text(String(objects)) }
                                }
                            }.monospacedDigit()
                            Text("仅预览保存位置附近的内容。恢复会新建本机副本。", tableName: "Sync")
                                .font(.footnote).foregroundStyle(.secondary)
                        } else if previewFailed {
                            ContentUnavailableView("无法预览这个版本", systemImage: "doc.badge.ellipsis")
                        } else { ProgressView() }
                    }.padding()
                }
                .navigationTitle("版本预览").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("关闭") { selected = nil } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("恢复为本机副本") { confirming = true }.disabled(preview == nil)
                            .accessibilityIdentifier("history-preview-restore")
                    }
                }
                .confirmationDialog("另存到当前空间？", isPresented: $confirming, titleVisibility: .visible) {
                    Button("恢复为本机副本") {
                        do { try account.restore(entry); notice = account.message }
                        catch { notice = error.localizedDescription }
                        selected = nil
                    }
                    Button("取消", role: .cancel) {}
                }
                .task(id: entry.id) {
                    do { preview = try await account.preview(entry) }
                    catch { if !Task.isCancelled { previewFailed = true } }
                }
            }
        }
    }

    private func load() {
        listing = NotebookHistoryListing { try account.history() }
        if case .failed = listing { selected = nil; preview = nil }
    }


}

private func historyReason(_ key: String) -> String {
    switch key {
    case "auto": return String(localized: "自动保存", table: "Sync")
    case "cloud": return String(localized: "含远端冲突项", table: "Sync")
    case "merge": return String(localized: "自动合并前", table: "Sync")
    case "conflict": return String(localized: "解决冲突前", table: "Sync")
    case "removed": return String(localized: "云端删除前", table: "Sync")
    default: return String(localized: "手动保存", table: "Sync")
    }
}

private struct DriveProgress: View {
    @ObservedObject var account: CloudAccount

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                ProgressView()
                Text(account.progress).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if account.canCancel {
                    Button {
                        account.cancelOperation()
                    } label: {
                        if account.canStopNotabilityImport {
                            Text("停止导入", tableName: "Sync")
                        } else {
                            Text("取消")
                        }
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("cloud-cancel-operation")
                }
            }.frame(minHeight: 44)
            if account.canStopNotabilityImport {
                Text("已完成的笔记会保留在书架。下次选择同一备份文件夹可继续导入。", tableName: "Sync")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct GoogleDeletionNotice: View {
    let result: CloudLogin.GoogleDeletion
    let dismiss: () -> Void

    var body: some View {
        SettingsCard {
            if result != .unknownOutcome {
                Text("已删除 Goodnotebility 服务器上的账户数据。本机笔记和 Google Drive 文件已保留。", tableName: "Sync")
                    .font(.headline).accessibilityAddTraits(.isHeader)
            }
            switch result {
            case .accepted:
                Text("Google 已受理撤销授权的请求，生效可能需要一点时间。其他设备可能需要重新连接。", tableName: "Sync")
            case .unknownOutcome:
                Text("无法确认账户是否已删除。提交时已关闭 Google Drive 自动同步，本机笔记已保留。请检查网络和 Google 连接。若仍需删除，请在账户中重新验证并重试。", tableName: "Sync")
            case .unconfirmed:
                Text("无法确认 Google 授权是否已撤销。请检查刚验证的账户。若你没有重新授权且仍与 Goodnotebility 相连，可手动移除连接。", tableName: "Sync")
            }
            if let url = result.reviewURL {
                Link(destination: url) {
                    Text("前往 Google 账户管理连接", tableName: "Sync")
                }
                .accessibilityIdentifier("google-deletion-review")
            }
            Button("完成", action: dismiss)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct CloudRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(configuration.role == .destructive ? Color.red : Color.accentColor)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.55 : 1)
    }
}
