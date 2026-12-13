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

    var body: some View {
        NavigationStack {
            Form {
                if account.working {
                    ProgressView("正在连接…")
                } else if !account.message.isEmpty {
                    Text(account.message).font(.callout)
                }
                if account.subject.isEmpty {
                    signIn
                } else {
                    signedIn
                }
                Section("数据说明") {
                    Text("各登录账号的画板分开保存在这台设备上。退出登录后仅展示游客空间，再次登录可打开该账号的画板。游客空间及旧版本地画板对这台设备的使用者可见。切换空间不会迁移或上传画板。")
                    Link("网页版隐私权政策", destination: URL(string: "https://miles.bar/write/Privacy")!)
                }
                .font(.footnote)
            }
            .navigationTitle("账号与云端")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.disabled(account.working)
                }
            }
            .disabled(account.working)
            .interactiveDismissDisabled(account.working)
            .fullScreenCover(isPresented: $showingJournal) { WebJournal(account: account) }
            .task { await account.perform { try await account.refresh() } }
            .onChange(of: account.subject) { _, _ in resetList() }
            .onChange(of: account.drive) { _, _ in resetList() }
            .onChange(of: account.visitingGuest) { _, _ in resetList() }
            .overlay { if account.workspaceLocked { WorkspaceRecovery(account: account) } }
        }
    }

    @ViewBuilder private var signIn: some View {
        Section {
            googleButton
        } footer: {
            Text("在系统浏览器中登录 Google，可选择授权访问 Miles Write 的 Drive 应用数据。只有你确认上传后，画板才会发送到 Drive。")
        }
        Section {
            DisclosureGroup("管理员登录") {
                TextField("账号", text: $username).textInputAutocapitalization(.never)
                    .autocorrectionDisabled().textContentType(.username)
                SecureField("密码", text: $password).textContentType(.password)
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
        }
    }

    @ViewBuilder private var signedIn: some View {
        Section {
            Label(account.isAdmin ? "管理员已登录" : "已登录", systemImage: "person.crop.circle.badge.checkmark")
            Button("共享更新日志") { showingJournal = true }
            Button(account.visitingGuest ? "返回账号画板" : "切换到游客画板") {
                do { try account.changeWorkspace(guest: !account.visitingGuest) }
                catch { account.message = error.localizedDescription }
            }.accessibilityIdentifier("workspace-switch")
        }
        if account.inAccountWorkspace {
            Section {
                NavigationLink {
                    GuestBoardPicker(account: account)
                } label: {
                    Label("从游客空间复制画板", systemImage: "doc.on.doc")
                }.accessibilityIdentifier("guest-copy-open")
            } footer: {
                Text("选择本机游客画板，复制到当前账号的书架。原件仍在游客空间，副本默认不上传。")
            }
        }
        if account.subject != "admin", account.inAccountWorkspace {
            Section {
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
                        .confirmationDialog("将“\(account.sourceTitle)”的笔迹、文字和附件持续同步到当前 Google Drive 的新画板？", isPresented: $confirmBackup, titleVisibility: .visible) {
                            Button("开启同步") { account.enableBackup(true) }
                        }
                        if !account.backupMessage.isEmpty {
                            Text(account.backupMessage).font(.footnote)
                        }
                        if account.backupEnabled {
                            if let remote = account.remoteBoard {
                                Button("查看远端版本", systemImage: "arrow.triangle.2.circlepath") { refresh(only: remote) }
                            } else {
                                Button("立即检查两端改动") { account.didSave() }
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
            } header: {
                Text("Google Drive")
            } footer: {
                Text("手动上传会新建副本。开启同步后，打开画板时会检查 Drive 并上传本机更改。远端有更新时暂停上传，待你选择是否另存。关闭同步、退出或更换账号不会删除任何画板。重新登录后需要再次确认同步。")
            }
            if account.drive, !copies.isEmpty, owner == account.subject {
                Section("云端画板") {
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
        Section {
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
                    account.message = id == nil ? "暂时没有云端画板" : "找不到此云端画板。本机内容已保留，可关闭同步后另建云端副本。"
                } else {
                    account.message = "点按下方画板，选择另存方式。"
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
                account.message = "副本已上传"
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
