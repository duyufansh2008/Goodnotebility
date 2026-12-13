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
                    Text("本机试写画板由这台设备保留，退出账号不会清除或隐藏本机资料。使用共享设备时请自行移除私人画板。")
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
            .onChange(of: account.subject) { _, _ in copies.removeAll() }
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
        }
        if account.subject != "admin" {
            Section {
                if account.drive {
                    if account.hasSource {
                        Toggle("自动备份这块画板", isOn: Binding(
                            get: { account.backupEnabled },
                            set: { on in
                                if on { confirmBackup = true }
                                else { account.enableBackup(false) }
                            }
                        ))
                        .confirmationDialog("将本机画板的笔迹、文字和附件持续备份到当前 Google Drive？", isPresented: $confirmBackup, titleVisibility: .visible) {
                            Button("开启增量备份") { account.enableBackup(true) }
                        }
                        if !account.backupMessage.isEmpty {
                            Text(account.backupMessage).font(.footnote)
                        }
                        if account.backupEnabled {
                            Button("重新核对本机改动") { account.didSave() }
                        }
                    }
                    if exportBoard != nil {
                        Button("上传当前画板副本", systemImage: "icloud.and.arrow.up") { confirming = true }
                            .confirmationDialog("上传笔迹、文字和附件到当前 Google Drive？", isPresented: $confirming, titleVisibility: .visible) {
                                Button("上传副本") { upload() }
                            }
                    }
                    if importBoard != nil {
                        Button("读取云端画板", systemImage: "icloud.and.arrow.down") {
                            Task {
                                await account.perform {
                                    copies = []
                                    owner = account.subject
                                    let client = try await account.driveClient()
                                    let result = try await client.pull()
                                    guard owner == account.subject else { throw CloudFailure.identity }
                                    copies = result
                                    account.message = result.isEmpty ? "暂时没有云端画板" : "点按下方画板，另存到本机"
                                }
                            }
                        }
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
                Text("手动上传和导入会新建副本。自动备份仅追加本机更改，检测到其他设备修改云端副本会暂停。关闭备份会保留云端副本。")
            }
            if account.drive, !copies.isEmpty, owner == account.subject {
                Section("导入本机副本") {
                    ForEach(copies) { copy in
                        Button(copy.title) {
                            guard owner == account.subject, let importBoard else { return }
                            do {
                                try importBoard(copy.title, copy.data)
                                dismiss()
                            } catch { account.message = error.localizedDescription }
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

    private func upload() {
        guard let exportBoard else { return }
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
