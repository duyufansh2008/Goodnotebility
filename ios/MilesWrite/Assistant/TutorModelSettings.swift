import SwiftUI

struct TutorModelSettings: View {
    @ObservedObject var account: CloudAccount
    @Environment(\.dismiss) private var dismiss
    @State private var scope = ""
    @State private var endpoint = ""
    @State private var secret = ""
    @State private var selectedAssistant = ""
    @State private var selectedNaming = ""
    @State private var models: [String] = []
    @State private var errorText = ""
    @State private var removing = false
    @State private var saved = false
    @State private var originalAddress = ""
    @State private var discovery: Task<Void, Never>?

    private var admin: Bool { account.isAdmin && account.inAccountWorkspace }
    private var currentScope: String {
        TutorVault.scope(subject: account.subject, personal: account.inAccountWorkspace)
    }

    var body: some View {
        NavigationStack {
            Form {
                if admin {
                    Section {
                        Label("管理员默认模型", systemImage: "checkmark.shield")
                        Text("管理员登录后，助教和画板命名自动使用服务器现有模型。密钥不会发送到设备。")
                    }
                } else {
                    connection
                    if !models.isEmpty {
                        Section("选择模型") {
                            modelPicker("助教模型", id: "assistant-model", selection: $selectedAssistant)
                            modelPicker("命名模型", id: "naming-model", selection: $selectedNaming)
                        }
                    }
                    if !errorText.isEmpty {
                        Text(errorText).foregroundStyle(.red).accessibilityIdentifier("model-error")
                    }
                    Section {
                        Button("保存模型配置") { save() }
                            .disabled(discovery != nil || !models.contains(selectedAssistant) || !models.contains(selectedNaming)
                                      || account.workspaceLocked || currentScope != scope)
                            .accessibilityIdentifier("models-save")
                        if saved {
                            Button("移除接口和密钥", role: .destructive) { removing = true }
                        }
                    } footer: {
                        Text("提问和请求 AI 命名时，当前画面、输入内容和所选资料会直接发送到此接口。请使用支持图片输入的模型。")
                    }
                }
            }
            .navigationTitle("AI 模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .confirmationDialog("移除当前空间的接口和密钥？", isPresented: $removing, titleVisibility: .visible) {
                Button("移除", role: .destructive) {
                    guard currentScope == scope, !admin else { return }
                    do { try TutorVault.remove(scope); dismiss() }
                    catch { errorText = error.localizedDescription }
                }
                Button("取消", role: .cancel) {}
            }
        }
        .task {
            guard !admin, !account.workspaceLocked else { return }
            scope = currentScope
            do {
                if let profile = try TutorVault.read(scope) {
                    endpoint = profile.base.absoluteString
                    originalAddress = endpoint
                    saved = true
                    models = Array(Set([profile.assistant, profile.naming])).sorted()
                    selectedAssistant = profile.assistant
                    selectedNaming = profile.naming
                }
            } catch { errorText = error.localizedDescription }
        }
        .onDisappear { discovery?.cancel(); secret = "" }
        .onChange(of: account.generation) { _, _ in discovery?.cancel(); secret = ""; dismiss() }
        .onChange(of: currentScope) { _, _ in discovery?.cancel(); secret = ""; dismiss() }
    }

    private var connection: some View {
        Section {
            TextField("接口地址", text: Binding(get: { endpoint }, set: { newValue in
                guard newValue != endpoint else { return }
                endpoint = newValue
                secret = ""
                clearSelection()
            }))
            .textContentType(.URL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            .accessibilityIdentifier("model-endpoint")
            SecureField(LocalizedStringKey(saved && endpoint == originalAddress ? "已保存密钥，留空沿用" : "API 密钥"),
                        text: Binding(get: { secret }, set: { value in
                secret = value
                clearSelection()
            }))
            .textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
            .accessibilityIdentifier("model-api-key")
            Button(action: discover) {
                if discovery != nil { ProgressView() }
                else { Label("获取模型列表", systemImage: "arrow.clockwise") }
            }
            .disabled(endpoint.tutorTrim.isEmpty || (secret.isEmpty && !(saved && endpoint == originalAddress)))
            .accessibilityIdentifier("models-discover")
        } header: {
            Text("OpenAI 兼容接口")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("填写 HTTPS 接口根地址或版本路径。获取模型列表时只发送密钥，不发送画板。")
                if account.inAccountWorkspace {
                    Text("密钥仅保存在本机钥匙串，按账号隔离，不参与同步。")
                } else {
                    Text("此设备的游客共用同一配置。共享设备上请在使用后移除密钥。")
                }
            }
        }
        .disabled(discovery != nil || account.workspaceLocked || currentScope != scope)
    }

    private func modelPicker(_ title: LocalizedStringKey, id: String, selection: Binding<String>) -> some View {
        Picker(title, selection: selection) {
            Text("请选择").tag("")
            ForEach(models, id: \.self) { id in Text(verbatim: id).tag(id) }
        }.pickerStyle(.navigationLink).accessibilityIdentifier(id)
    }

    private func clearSelection() {
        models.removeAll()
        selectedAssistant = ""
        selectedNaming = ""
        errorText = ""
    }

    private func key() throws -> String {
        guard scope == currentScope, !account.workspaceLocked, !admin else { throw CloudFailure.identity }
        if !secret.isEmpty { return try TutorProvider.credential(secret) }
        guard saved, let profile = try TutorVault.read(scope), profile.base.absoluteString == endpoint
        else { throw TutorError("请输入有效的 API 密钥。") }
        return profile.token
    }

    private func discover() {
        guard discovery == nil else { return }
        errorText = ""
        discovery = Task { @MainActor in
            defer { discovery = nil }
            do {
                let fetched = try await TutorProvider.discover(endpoint: endpoint, key: key())
                try Task.checkCancellation()
                guard currentScope == scope, !admin else { return }
                models = fetched
                if !models.contains(selectedAssistant) { selectedAssistant = "" }
                if !models.contains(selectedNaming) { selectedNaming = "" }
            } catch is CancellationError {}
            catch { errorText = (error as? TutorError)?.localizedDescription ?? String(localized: "无法获取模型列表。") }
        }
    }

    private func save() {
        do {
            guard models.contains(selectedAssistant), models.contains(selectedNaming) else { return }
            let token = try key()
            let previous = try TutorVault.read(scope)
            let id = previous?.base.absoluteString == endpoint && previous?.token == token &&
                previous?.assistant == selectedAssistant ? previous?.id : nil
            let profile = try TutorProfile(endpoint: endpoint, key: token, assistant: selectedAssistant,
                                           naming: selectedNaming, id: id ?? UUID())
            try TutorVault.save(profile, scope: scope)
            secret = ""
            dismiss()
        } catch { errorText = error.localizedDescription }
    }
}
