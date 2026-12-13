import SwiftUI

struct AccountPanel: View {
    @ObservedObject var account: CloudAccount
    var exportBoard: (() throws -> (String, Data))? = nil
    var importBoard: ((String, Data) throws -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var username = ""
    @State private var password = ""
    @State private var copies: [CloudCopy] = []
    @State private var owner = ""
    @State private var cursor = ""
    @State private var selected: CloudCopy?
    @State private var confirmingLink = false
    @State private var confirming = false
    @State private var disconnecting = false
    @State private var confirmBackup = false
    @State private var showingJournal = false

    private enum Detail: String, Identifiable {
        case guest, history, preferences
        var id: String { rawValue }
    }
    @State private var detail: Detail?
    @AppStorage("lowPower") private var lowPower = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if account.working {
                SettingsCard { DriveProgress(account: account) }
            } else if !account.message.isEmpty {
                Text(account.message).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            Group { if account.subject.isEmpty { signIn } else { signedIn } }.disabled(account.working)
            SettingsCard("这台设备") {
                drillDown("当前画板的历史版本", icon: "clock.arrow.circlepath", target: .history)
                    .accessibilityIdentifier("board-history")
            }
            .disabled(account.working)
            SettingsCard("数据说明") {
                Text("各登录账号的画板分开保存在这台设备上。退出登录后仅展示游客空间，再次登录可打开该账号的画板。游客空间及旧版本地画板对这台设备的使用者可见。切换空间不会迁移或上传画板。")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Link("网页版隐私权政策", destination: URL(string: "https://miles.bar/write/Privacy")!)
                    .font(.subheadline)
            }
        }
        .buttonStyle(CloudRowButtonStyle())
        .sheet(item: $detail) { page in
            NavigationStack {
                Group {
                    switch page {
                    case .guest: GuestBoardPicker(account: account)
                    case .history: BoardHistoryPanel(account: account)
                    case .preferences: DriveSettingsPanel(account: account)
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
        .fullScreenCover(isPresented: $showingJournal) { WebJournal(account: account) }
        .onAppear { account.accountPanelVisible = true }
        .onDisappear { account.accountPanelVisible = false }
        .task { await account.perform { try await account.refresh() } }
        .onChange(of: account.subject) { _, _ in resetList(); detail = nil }
        .onChange(of: account.drive) { _, _ in resetList() }
        .onChange(of: account.visitingGuest) { _, _ in resetList(); detail = nil }
        .overlay { if account.workspaceLocked { WorkspaceRecovery(account: account) } }
    }

    private func drillDown(_ label: LocalizedStringKey, icon: String, target: Detail) -> some View {
        Button { detail = target } label: {
            HStack {
                Label(label, systemImage: icon)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }
    }

    @ViewBuilder private var signIn: some View {
        SettingsCard("账户") {
            googleButton
            Text("在系统浏览器中登录 Google，可选择授权访问 Goodnotebility 的 Drive 应用数据。只有你确认上传后，画板才会发送到 Drive。")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            DisclosureGroup("管理员登录") {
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
        SettingsCard("账户") {
            Label(account.isAdmin ? String(localized: "管理员已登录") : String(localized: "已登录"), systemImage: "person.crop.circle.badge.checkmark")
            Button("共享更新日志") { showingJournal = true }
            Button(account.visitingGuest ? String(localized: "返回账号画板") : String(localized: "切换到游客画板")) {
                do { try account.changeWorkspace(guest: !account.visitingGuest) }
                catch { account.message = error.localizedDescription }
            }.accessibilityIdentifier("workspace-switch")
        }
        if account.inAccountWorkspace {
            SettingsCard("游客画板") {
                drillDown("从游客空间复制画板", icon: "doc.on.doc", target: .guest)
                    .accessibilityIdentifier("guest-copy-open")
                Text("选择本机游客画板，复制到当前账号的书架。原件仍在游客空间，副本默认不上传。")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        if account.subject != "admin", account.inAccountWorkspace {
            SettingsCard("Google Drive") {
                if account.drive {
                    if account.hasSource {
                        LabeledContent("当前画板", value: account.sourceTitle)
                        Toggle("同步这块画板", isOn: Binding(
                            get: { account.backupEnabled },
                            set: { on in
                                if on { confirmBackup = true }
                                else { account.enableBackup(false) }
                            }
                        ))
                        .confirmationDialog("将“\(account.sourceTitle)”的笔迹、文字和附件与当前 Drive 双向同步？合并前的本机版本可从历史恢复。", isPresented: $confirmBackup, titleVisibility: .visible) {
                            if account.canResume {
                                Button("恢复原关联并双向同步") { account.resumeSync() }
                            }
                            Button("新建云端画板并开启同步") { account.enableBackup(true) }
                        }
                        if !account.backupMessage.isEmpty {
                            Text(account.backupMessage).font(.footnote)
                        }
                        if account.backupEnabled {
                            if let remote = account.remoteBoard {
                                Button("查看远端版本", systemImage: "arrow.triangle.2.circlepath") { refresh(only: remote) }
                                if account.conflictingItems > 0 { ConflictPicker(account: account) }
                            } else {
                                if account.syncing {
                                    Button("暂停同步") { account.cancelSync() }
                                } else if account.syncPaused {
                                    Button("重试") { account.retrySync() }
                                } else {
                                    Button("立即检查两端改动") { account.retrySync() }
                                }
                                CloudRemoval(account: account)
                            }
                        }
                    }
                    if exportBoard != nil {
                        Button("上传当前画板副本", systemImage: "icloud.and.arrow.up") { confirming = true }
                            .confirmationDialog("上传笔迹、文字和附件到当前 Google Drive？", isPresented: $confirming, titleVisibility: .visible) {
                                Button("上传副本") { upload() }
                            }
                    }
                    if importBoard != nil {
                        Button("读取云端画板", systemImage: "icloud.and.arrow.down") { refresh() }
                    }
                    Divider()
                    drillDown("同步原生版偏好", icon: "slider.horizontal.3", target: .preferences)
                    Button("断开 Drive", role: .destructive) { disconnecting = true }
                        .confirmationDialog("这也会断开网页版同步，已上传的画板将保留。", isPresented: $disconnecting, titleVisibility: .visible) {
                            Button("断开连接", role: .destructive) {
                                Task { await account.perform { try await account.disconnect(); copies = [] } }
                            }
                        }
                } else {
                    googleButton
                    Text("重新登录并授予 Drive 权限可传输画板。").font(.caption)
                }
                Text("手动上传会新建副本。开启同步后，当前画板会在前台检查和上传改动。结束书写后，不同对象的改动会自动合并，冲突时可选择保留哪个版本。合并前的原件可从本机历史恢复。关闭同步、退出或切换账号会保留画板，重新登录后需再次确认同步。")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if account.drive, !copies.isEmpty, owner == account.subject {
                SettingsCard("云端画板") {
                    ForEach(copies) { copy in
                        Menu {
                            Button("仅另存本机副本", systemImage: "arrow.down.doc") {
                                guard owner == account.subject, account.drive, account.hasSource, let importBoard else { return }
                                do {
                                    try importBoard(copy.title, copy.data)
                                    dismiss()
                                } catch { account.message = error.localizedDescription }
                            }
                            if account.hasSource {
                                Button("另存并同步新副本", systemImage: "arrow.triangle.2.circlepath") {
                                    selected = copy
                                    confirmingLink = true
                                }
                            }
                        } label: {
                            HStack {
                                Text(copy.title)
                                Spacer()
                                Image(systemName: "ellipsis.circle")
                            }
                        }
                    }
                }
                .confirmationDialog("打开新副本后，将持续向此 Drive 画板上传新编辑。当前本机画板会保留。", isPresented: $confirmingLink, titleVisibility: .visible) {
                    Button("另存并开启同步") {
                        guard let selected, owner == account.subject else { return }
                        Task {
                            await account.perform {
                                try await account.link(selected, cursor: cursor, owner: owner)
                                resetList()
                            }
                        }
                    }
                }
            }
        }
        SettingsCard {
            Button("退出登录", role: .destructive) {
                Task { await account.perform { try await account.logout() } }
            }
        }
    }

    private func resetList() {
        owner = ""
        cursor = ""
        copies.removeAll()
        selected = nil
        confirmingLink = false
    }

    private func refresh(only id: String? = nil) {
        Task {
            await account.perform {
                resetList()
                owner = account.subject
                let client = try await account.driveClient()
                // Start before listing to detect edits concurrent with this download.
                let start = try await client.checkedCursor(CloudCheckpoint())
                let result = try await client.pull()
                guard owner == account.subject, account.drive else { throw CloudFailure.identity }
                cursor = start
                copies = result.filter { id == nil || $0.id == id }
                if copies.isEmpty {
                    account.message = id == nil ? String(localized: "暂时没有云端画板") : String(localized: "找不到此云端画板。本机内容已保留，可关闭同步后另建云端副本。")
                } else {
                    account.message = String(localized: "点按下方画板，选择另存方式。")
                }
            }
        }
    }

    private func upload() {
        guard let exportBoard, account.hasSource else { return }
        Task {
            await account.perform {
                let (title, data) = try exportBoard()
                let client = try await account.driveClient()
                try await client.push(title: title, board: data)
                account.message = String(localized: "副本已上传")
                copies = []
            }
        }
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
                    Text("游客空间里还没有已保存的画板。").foregroundStyle(.secondary)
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
                        Text("选择游客画板")
                    } footer: {
                        Text("副本只保存到这台设备上的当前账号，游客原件不变。每份副本都需要单独开启 Drive 同步。")
                    }
                    Button("复制所选画板（\(selected.count)）") { confirmation = true }
                        .disabled(selected.isEmpty)
                        .accessibilityIdentifier("guest-copy-request")
                }
            }
        }
        .disabled(job != nil)
        .navigationTitle("复制游客画板")
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if job != nil { ProgressView("正在复制…").padding().deskMaterial() }
        }
        .confirmationDialog("将所选 \(selected.count) 块画板复制到当前账号的本机书架？",
                            isPresented: $confirmation, titleVisibility: .visible) {
            Button("确认复制，不上传") { copySelection() }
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
    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()
            VStack(spacing: 18) {
                Image(systemName: "lock.shield").font(.largeTitle)
                Text("画板空间切换暂停").font(.headline)
                Text("未能保存原画板或读取目标目录。原有数据已保留，请检查设备空间和文件权限后重试。")
                    .multilineTextAlignment(.center)
                Button("重试切换") { account.retryWorkspace() }.buttonStyle(.borderedProminent)
            }.padding(30).frame(maxWidth: 450)
        }
        .interactiveDismissDisabled()
        .privacySensitive()
    }
}

private struct ConflictPicker: View {
    @ObservedObject var account: CloudAccount
    @State private var choosing = false

    var body: some View {
        Button("解决 \(account.conflictingItems) 个对象冲突") { choosing = true }
            .confirmationDialog("选择冲突对象的保留版本", isPresented: $choosing, titleVisibility: .visible) {
                Button("保留本机修改并同步") { account.resolve(preferRemote: false) }
                Button("采用远端修改") { account.resolve(preferRemote: true) }
                Button("稍后处理", role: .cancel) {}
            } message: {
                Text("关闭面板后会重新核对两端改动。未冲突的内容自动合并，原版和包含远端冲突内容的副本都会保存在本机历史。")
            }
    }
}

private struct CloudRemoval: View {
    @ObservedObject var account: CloudAccount
    @State private var confirming = false

    var body: some View {
        Button("删除当前画板的云端版本", role: .destructive) { confirming = true }
            .disabled(account.syncing)
            .confirmationDialog("删除“\(account.sourceTitle)”的云端版本？", isPresented: $confirming, titleVisibility: .visible) {
                Button("停止同步并删除云端版本", role: .destructive) {
                    Task { await account.perform { try await account.removeCloudBoard() } }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("网页端和其他同步设备将收到删除记录。本机原件会保留。再次开启同步会建立新的云端画板。")
            }
    }
}

private struct BoardHistoryPanel: View {
    @ObservedObject var account: CloudAccount
    @State private var history: [Library.History] = []
    @State private var selected: Library.History?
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
                Text("合并前会自动保留本机快照。恢复时会在当前空间新建一块画板，保留现有版本和原同步设置。")
            }
            if history.isEmpty { Text("尚无历史版本").foregroundStyle(.secondary) }
            ForEach(history) { entry in
                Button {
                    selected = entry
                    confirming = true
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(entry.created.formatted(date: .abbreviated, time: .standard))
                        Text(reason(entry.reason) + " · " + ByteCountFormatter.string(fromByteCount: Int64(entry.size), countStyle: .file))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("历史版本")
        .onAppear { load() }
        .onChange(of: account.generation) { _, _ in history.removeAll(); dismiss() }
        .confirmationDialog("另存到当前空间？", isPresented: $confirming, titleVisibility: .visible) {
            Button("恢复为本机副本") {
                guard let selected else { return }
                do { try account.restore(selected); notice = account.message }
                catch { notice = error.localizedDescription }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func load() {
        do { history = try account.history() }
        catch { notice = error.localizedDescription }
    }

    private func reason(_ key: String) -> String {
        switch key {
        case "cloud": return String(localized: "含远端冲突项")
        case "merge": return String(localized: "自动合并前")
        case "conflict": return String(localized: "解决冲突前")
        case "removed": return String(localized: "云端删除前")
        default: return String(localized: "手动保存")
        }
    }
}

private struct DriveSettingsPanel: View {
    @ObservedObject var account: CloudAccount
    @Environment(\.dismiss) private var dismiss
    @State private var snapshot: DrivePreferences?
    @State private var upload = false
    @State private var download = false
    @State private var owner: UInt64?

    var body: some View {
        Form {
            Section {
                Button("将当前偏好保存到 Drive") { upload = true }
                Button("读取 Drive 偏好") {
                    Task {
                        await account.perform {
                            let client = try await account.driveClient()
                            let latest = try await client.preferences()
                            guard owner == account.generation else { throw CloudFailure.identity }
                            snapshot = latest
                        }
                    }
                }
            } footer: {
                Text("只同步外观、单指书写、形状整理、悬停、轨迹预测和低功耗偏好。权限、账号信息、识别和助教设置不参与同步。")
            }
            .disabled(account.working)
            if account.working { DriveProgress(account: account) }
            if !account.message.isEmpty { Text(account.message) }
            if let snapshot {
                Section("来自 Drive 的偏好") {
                    LabeledContent(String(localized: "外观"), value: snapshot.appearance == "system" ? String(localized: "跟随系统") : (snapshot.appearance == "dark" ? String(localized: "深色") : String(localized: "浅色")))
                    LabeledContent("单指书写", value: status(snapshot.fingerDrawing))
                    LabeledContent("形状整理", value: status(snapshot.shapes))
                    LabeledContent("悬停", value: status(snapshot.hover))
                    LabeledContent("轨迹预测", value: status(snapshot.prediction))
                    LabeledContent("低功耗", value: status(snapshot.lowPower))
                    Button("应用以上偏好") { download = true }
                }
            }
        }
        .navigationTitle("原生版偏好")
        .onAppear { owner = account.generation }
        .onChange(of: account.generation) { _, _ in snapshot = nil; dismiss() }
        .confirmationDialog("将六项偏好上传到当前 Drive？", isPresented: $upload, titleVisibility: .visible) {
            Button("上传偏好") {
                Task {
                    await account.perform {
                        guard owner == account.generation else { throw CloudFailure.identity }
                        let client = try await account.driveClient()
                        try await client.uploadPreferences(DrivePreferences())
                        account.message = String(localized: "偏好已上传。")
                        snapshot = nil
                    }
                }
            }
        }
        .confirmationDialog("将六项偏好应用于这台设备？", isPresented: $download, titleVisibility: .visible) {
            Button("应用偏好") {
                guard let snapshot, owner == account.generation, account.inAccountWorkspace else { return }
                do { try snapshot.install(); account.message = String(localized: "已应用偏好。") }
                catch { account.message = error.localizedDescription }
            }
        }
    }

    private func status(_ flag: Bool) -> String { flag ? String(localized: "开") : String(localized: "关") }
}

private struct DriveProgress: View {
    @ObservedObject var account: CloudAccount

    var body: some View {
        HStack(spacing: 12) {
            ProgressView()
            Text(account.progress).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if account.canCancel { Button("取消") { account.cancelOperation() }.buttonStyle(.borderless) }
        }.frame(minHeight: 44)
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
