import SwiftUI

struct TutorModelSettings: View {
    @ObservedObject var account: CloudAccount
    @Environment(\.dismiss) private var dismiss
    @State private var scope = ""
    @State private var provider = TutorModelChoice.custom
    @State private var loadedCustom = false
    @State private var endpoint = ""
    @State private var secret = ""
    @State private var selectedAssistant = ""
    @State private var selectedNaming = ""
    @State private var brief = ""
    @State private var diagnostics = ""
    @State private var models: [String] = []
    @State private var errorText = ""
    @State private var removing = false
    @State private var saved = false
    @State private var originalAddress = ""
    @State private var discovery: Task<Void, Never>?
    @State private var webCheck: Task<Void, Never>?
    @State private var webCheckID: UUID?
    @State private var relayWebEnabled = false
    @State private var shareOriginal = false
    @State private var appleWebEnabled = false
    @State private var managedWebEnabled = false
    @State private var webMessage = ""
    @State private var verifiedAddress = ""
    @State private var initialAssistant = ""
    @State private var initialNaming = ""
    @State private var initialBrief = ""

    private var edited: Bool {
        endpoint != originalAddress || !secret.isEmpty || selectedAssistant != initialAssistant ||
        selectedNaming != initialNaming || brief != initialBrief
    }

    private var canSave: Bool {
        provider == .custom && !admin && discovery == nil && webCheck == nil && !account.workspaceLocked && scope == currentScope &&
        models.contains(selectedAssistant) && models.contains(namingModel)
    }

    private var namingModel: String { selectedNaming.isEmpty ? selectedAssistant : selectedNaming }

    private var admin: Bool { account.isAdmin && account.inAccountWorkspace }
    private var currentScope: String {
        TutorVault.scope(subject: account.subject, personal: account.inAccountWorkspace)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button("撤回此空间的外部 AI 授权", role: .destructive) {
                        guard currentScope == scope, !account.workspaceLocked else { return }
                        TutorPermissions.shared.revoke(scope)
                    }.disabled(currentScope != scope || account.workspaceLocked)
                    Link("隐私权政策", destination: URL(string: "https://miles.bar/write/Privacy")!)
                } footer: {
                    Text("撤回后停止新的发送，包括网页搜索与接口验证。已发送的数据无法收回；本机笔记不受影响。")
                }
                Section {
                    Picker("助教提供方", selection: Binding(get: { provider }, set: { next in
                        guard !account.workspaceLocked, currentScope == scope else { return }
                        discovery?.cancel()
                        stopWebCheck()
                        provider = next
                        next.save(scope)
                        if next == .custom { loadCustomProfile() }
                        refreshWebConsent()
                    })) {
                        Text("Apple 本机模型").tag(TutorModelChoice.apple)
                        Text("自定义模型").tag(TutorModelChoice.custom)
                    }.disabled(discovery != nil || currentScope != scope || account.workspaceLocked)
                        .accessibilityIdentifier("tutor-provider")
                } footer: {
                    if provider == .apple {
                        Text("仅处理本次输入的文字，不读取画布、附件或历史。模型就绪后可离线使用，不会改用云端。")
                        if let reason = OnDeviceTutor.status().errorDescription { Text(verbatim: reason) }
                    }
                }
                if provider == .apple {
                    Section {
                        Toggle("按需查找公开资料", isOn: Binding(get: { appleWebEnabled }, set: { setWeb($0) }))
                            .accessibilityIdentifier("tutor-apple-web")
                        webStatus
                        if appleWebEnabled { originalSwitch }
                    } footer: {
                        Text("默认只把公开主题交给 miles.bar 及其搜索服务（Wikipedia 或 Tavily），不附带画面、附件或历史。关闭后不做网页搜索。")
                    }
                }
                if provider == .custom && admin {
                    Section {
                        Label("管理员默认模型", systemImage: "checkmark.shield")
                        Text("管理员登录后，助教和画板命名自动使用服务器现有模型。密钥不会发送到设备。")
                        Toggle("按需查找公开资料", isOn: Binding(get: { managedWebEnabled }, set: { setWeb($0) }))
                            .accessibilityIdentifier("tutor-managed-web")
                        webStatus
                        if managedWebEnabled { originalSwitch }
                    } footer: {
                        Text("默认从问题中提取公开主题，交给 miles.bar 及其搜索服务（Wikipedia 或 Tavily）。不会附带画面、附件或历史。")
                    }
                } else if provider == .custom {
                    connection
                    if !models.isEmpty {
                        Section("选择模型") {
                            modelPicker("助教模型", id: "assistant-model", selection: $selectedAssistant)
                        }
                        Section {
                            DisclosureGroup("高级模型选项") {
                                Picker("命名模型", selection: $selectedNaming) {
                                    Text("使用助教模型").tag("")
                                    ForEach(models, id: \.self) { Text(verbatim: $0).tag($0) }
                                }.pickerStyle(.navigationLink).accessibilityIdentifier("naming-model")
                                Picker("简短纯文字提问", selection: $brief) {
                                    Text("使用助教模型").tag("")
                                    ForEach(models, id: \.self) { Text(verbatim: $0).tag($0) }
                                }.pickerStyle(.navigationLink)
                                Button("检查助教模型能力") { probe() }
                                    .disabled(discovery != nil || selectedAssistant.isEmpty)
                                if !diagnostics.isEmpty { Text(verbatim: diagnostics).font(.callout) }
                                Text("检查只发三个测试样例，不发送笔记。接口可能计费。")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Section {
                        Toggle("按需查找公开资料", isOn: Binding(get: { relayWebEnabled }, set: setWeb))
                            .accessibilityIdentifier("tutor-relay-web")
                        webStatus
                        if relayWebEnabled && !edited { originalSwitch }
                        if !saved || edited { Text("先保存模型设置，再开启网页搜索。").font(.footnote) }
                    } footer: {
                        Text("首次验证只向此接口发送固定公开测试，可能产生费用。验证成功后，默认只用提取出的公开主题搜索，不附带画面、附件或历史。")
                    }.disabled(currentScope != scope || account.workspaceLocked)
                    if !errorText.isEmpty {
                        Text(errorText).foregroundStyle(.red).accessibilityIdentifier("model-error")
                    }
                    Section {
                        if saved {
                            Button("移除接口和密钥", role: .destructive) { removing = true }
                        }
                    } footer: {
                        if edited && !canSave && discovery == nil {
                            Text(LocalizedStringKey(models.isEmpty ? "填写接口和密钥，获取模型列表后再保存。" : "请选择助教模型。"))
                        }
                        Text("提问和请求 AI 命名时，所选内容会直接发送到此接口。使用图片时请选择支持图片的模型。")
                    }
                }
            }
            .navigationTitle("AI 模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if provider == .custom && edited && !admin {
                    ToolbarItem(placement: .cancellationAction) { Button("取消", role: .cancel) { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") { save() }.disabled(!canSave).accessibilityIdentifier("models-save")
                    }
                } else {
                    ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
                }
            }
            .confirmationDialog("移除当前空间的接口和密钥？", isPresented: $removing, titleVisibility: .visible) {
                Button("移除", role: .destructive) {
                    guard currentScope == scope, !admin else { return }
                    do {
                        stopWebCheck()
                        try TutorVault.remove(scope)
                        TutorPermissions.shared.revoke(scope)
                        NotificationCenter.default.post(name: TutorRelayWeb.changed, object: scope)
                        dismiss()
                    }
                    catch { errorText = error.localizedDescription }
                }
                Button("取消", role: .cancel) {}
            }
        }
        .task {
            guard !account.workspaceLocked else { return }
            scope = currentScope
            provider = TutorModelChoice.read(scope)
            refreshWebConsent()
            loadCustomProfile()
            refreshWebConsent()
        }
        .onReceive(NotificationCenter.default.publisher(for: TutorPermissions.revoked)) { change in
            guard (change.object as? String) == scope, scope == currentScope else { return }
            discovery?.cancel()
            stopWebCheck()
            webMessage = ""
            refreshWebConsent()
        }
        .onReceive(NotificationCenter.default.publisher(for: TutorRelayWeb.searchGrantChanged)) { change in
            if (change.object as? String) == scope { refreshWebConsent() }
        }
        .onDisappear { discovery?.cancel(); stopWebCheck(); secret = "" }
        .onChange(of: account.workspaceLocked) { _, locked in if locked { discovery?.cancel(); stopWebCheck(); dismiss() } }
        .onChange(of: account.generation) { _, _ in discovery?.cancel(); stopWebCheck(); secret = ""; dismiss() }
        .onChange(of: currentScope) { _, _ in discovery?.cancel(); stopWebCheck(); secret = ""; dismiss() }
        .onChange(of: endpoint) { _, value in if value != verifiedAddress { stopWebCheck() } }
        .onChange(of: selectedAssistant) { _, _ in stopWebCheck() }
        .onChange(of: secret) { _, value in if !value.isEmpty { stopWebCheck() } }
    }

    private func loadCustomProfile() {
        guard provider == .custom, !loadedCustom, !admin, !account.workspaceLocked, scope == currentScope else { return }
        loadedCustom = true
        do {
            if let profile = try TutorVault.read(scope) {
                endpoint = profile.base.absoluteString
                originalAddress = endpoint
                saved = true
                brief = profile.briefModel ?? ""
                models = Array(Set([profile.assistant, profile.naming, brief].filter { !$0.isEmpty })).sorted()
                selectedAssistant = profile.assistant
                selectedNaming = profile.naming
                relayWebEnabled = TutorRelayWeb.ready(profile) && webPermit(profile.base) != nil
                verifiedAddress = profile.base.absoluteString
                initialAssistant = selectedAssistant
                initialNaming = selectedNaming
                initialBrief = brief
            }
        } catch { errorText = error.localizedDescription }
    }

    private var settingsReceiver: String? {
        if provider == .apple { return TutorPermissions.appleWebReceiver }
        if admin { return TutorPermissions.managedWebReceiver }
        guard saved, endpoint == originalAddress, let base = try? TutorProvider.endpoint(endpoint) else { return nil }
        return TutorPermissions.relayWebReceiver(base)
    }

    private var originalSwitch: some View {
        Toggle("允许搜索服务使用本次问题原文", isOn: Binding(get: { shareOriginal }, set: { allowed in
            guard currentScope == scope, !account.workspaceLocked, let receiver = settingsReceiver,
                  TutorPermissions.shared.confirmedWeb(scope: scope, receiver: receiver) != nil else { return }
            TutorPermissions.shared.setWeb(true, scope: scope, receiver: receiver, originalAuthorized: allowed)
            shareOriginal = allowed
        }))
        .accessibilityHint("开启后，你输入的问题可能原样发给上述服务；不会附带笔记或附件。")
        .accessibilityIdentifier("tutor-web-share-question")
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
        brief = ""
        diagnostics = ""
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
                if !models.contains(selectedAssistant) { selectedAssistant = models.count == 1 ? models[0] : "" }
                if !models.contains(selectedNaming) { selectedNaming = "" }
                if !models.contains(brief) { brief = "" }
            } catch is CancellationError {}
            catch { errorText = (error as? TutorError)?.localizedDescription ?? String(localized: "无法获取模型列表。") }
        }
    }

    private func probe() {
        guard discovery == nil, !selectedAssistant.isEmpty else { return }
        errorText = ""
        diagnostics = ""
        let model = selectedAssistant
        discovery = Task { @MainActor in
            defer { discovery = nil }
            do {
                let url = try TutorProvider.endpoint(endpoint), token = try key()
                let size = CGSize(width: 48, height: 48)
                let red = Bool.random()
                let sample = UIGraphicsImageRenderer(size: size).image { ctx in
                    (red ? UIColor.red : UIColor.blue).setFill()
                    ctx.fill(CGRect(origin: .zero, size: size))
                }
                let jpeg = try Tutor.image(sample)
                let examples: [TutorJSON] = [
                    ["stream": true, "messages": [["role": "user", "content": "Reply with OK."]]],
                    ["stream": false, "messages": [["role": "user", "content": [
                        ["type":"text","text":"Reply with just the color, red or blue."],
                        ["type":"image_url","image_url":["url":jpeg]]
                    ] as [TutorJSON]] as TutorJSON]],
                    ["stream": false, "messages": [["role": "user", "content": "Call ping once."]],
                     "tools": [["type":"function","function":["name":"ping","parameters":["type":"object","properties":TutorJSON()]] as TutorJSON] as TutorJSON]]
                ]
                let labels = [String(localized: "流式回答"), String(localized: "看图"), String(localized: "工具调用")]
                for (index, sample) in examples.enumerated() {
                    try Task.checkCancellation()
                    guard scope == currentScope, model == selectedAssistant, !admin,
                          try key() == token, try TutorProvider.endpoint(endpoint) == url else { return }
                    var payload = sample
                    payload["model"] = model
                    var ok = false
                    do {
                        let req = try TutorProvider.request(base: url, key: token, body: payload)
                        var incremental = false
                        let response = try await TutorProvider.exchange(req, limit: 65536, stream: index == 0) { _ in incremental = true }
                        let obj = try JSONSerialization.jsonObject(with: response) as? TutorJSON
                        let msg = (obj?["choices"] as? [TutorJSON])?.first?["message"] as? TutorJSON
                        let call = (msg?["tool_calls"] as? [TutorJSON])?.first?["function"] as? TutorJSON
                        switch index {
                        case 0: ok = incremental
                        case 1: ok = (msg?["content"] as? String)?.tutorTrim.lowercased().hasPrefix(red ? "red" : "blue") == true
                        default: ok = call?["name"] as? String == "ping"
                        }
                    } catch { try Task.checkCancellation() }
                    guard scope == currentScope, model == selectedAssistant else { return }
                    diagnostics += (diagnostics.isEmpty ? "" : "   ") + labels[index] + (ok ? " ✓" : " —")
                }
            } catch is CancellationError {} catch { errorText = error.localizedDescription }
        }
    }

    @ViewBuilder private var webStatus: some View {
        if webCheck != nil {
            Label("正在验证网页搜索", systemImage: "hourglass")
            Button("取消") { stopWebCheck() }
        } else if !webMessage.isEmpty {
            Text(verbatim: webMessage).font(.callout)
        }
    }

    private func stopWebCheck() {
        webCheckID = nil
        webCheck?.cancel()
        webCheck = nil
        webMessage = ""
    }

    private func webPermit(_ base: URL) -> TutorPermissions.WebPermit? {
        TutorPermissions.shared.confirmedWeb(scope: scope, receiver: TutorPermissions.relayWebReceiver(base))
    }

    private func refreshWebConsent() {
        let permissions = TutorPermissions.shared
        appleWebEnabled = TutorRelayWeb.appleEnabled(scope) &&
            permissions.confirmedWeb(scope: scope, receiver: TutorPermissions.appleWebReceiver) != nil
        managedWebEnabled = permissions.confirmedWeb(scope: scope, receiver: TutorPermissions.managedWebReceiver) != nil
        if let profile = try? TutorVault.read(scope) {
            relayWebEnabled = TutorRelayWeb.ready(profile) && webPermit(profile.base) != nil
        } else { relayWebEnabled = false }
        shareOriginal = settingsReceiver.flatMap { permissions.confirmedWeb(scope: scope, receiver: $0) }?.originalAuthorized == true
    }

    private func setWeb(_ enabled: Bool) {
        guard currentScope == scope, !account.workspaceLocked else { return }
        let personal = provider == .custom && !admin
        if personal && (!saved || edited) {
            webMessage = String(localized: "先保存模型设置，再开启网页搜索。")
            return
        }
        guard let receiver = settingsReceiver else { return }
        let permissions = TutorPermissions.shared
        stopWebCheck()
        if !enabled {
            permissions.setWeb(false, scope: scope, receiver: receiver)
            if provider == .apple { TutorRelayWeb.setAppleEnabled(false, scope: scope) }
            refreshWebConsent()
            return
        }
        let profile = personal ? (try? TutorVault.read(scope)) : nil
        guard !personal || (profile != nil && profile?.base.absoluteString == endpoint && profile?.assistant == selectedAssistant) else { return }
        let workspace = scope, generation = account.generation, id = UUID(), choice = provider
        let epoch = permissions.epoch(scope), revision = permissions.webRevision(scope: scope, receiver: receiver)
        let choiceRevision = TutorModelChoice.revision(scope)
        webCheckID = id
        let validate: TutorWeb.DispatchCheck = {
            try Task.checkCancellation()
            guard webCheckID == id, scope == workspace, currentScope == workspace, account.generation == generation,
                  !account.workspaceLocked, provider == choice, TutorModelChoice.read(scope) == choice,
                  TutorModelChoice.revision(scope) == choiceRevision, settingsReceiver == receiver,
                  permissions.epoch(scope) == epoch, permissions.webRevision(scope: scope, receiver: receiver) == revision
            else { throw CloudFailure.identity }
            if let profile {
                guard !edited, (try? TutorVault.read(workspace)) == profile else { throw CloudFailure.identity }
            }
        }
        webCheck = Task { @MainActor in
            defer { if webCheckID == id { webCheckID = nil; webCheck = nil } }
            do {
                try validate()
                if let profile {
                    let result = try await TutorRelayWeb.verify(profile, validate: validate)
                    try validate()
                    guard result.method != nil else {
                        webMessage = String(localized: "此模型接口明确不支持兼容网页搜索。")
                        return
                    }
                    try TutorVault.save(TutorRelayWeb.recordingVerification(result, for: profile), scope: workspace)
                } else {
                    // The public service is independent of the on-device model; never send a student's content or cookies.
                    let req = try TutorWeb.request(query: "Hong Kong Observatory", language: "en", authenticated: false)
                    let result = try await TutorWeb.lookup(req, session: account.session, validate: validate)
                    try validate()
                    guard !result.sources.isEmpty else { throw TutorRelayWeb.unavailable }
                }
                permissions.setWeb(true, scope: workspace, receiver: receiver, afterVerification: true)
                if choice == .apple { TutorRelayWeb.setAppleEnabled(true, scope: workspace) }
                refreshWebConsent()
                webMessage = String(localized: "已确认能够搜索网页。")
            } catch {
                guard (try? validate()) != nil else { return }
                switch error {
                case TutorRelayWeb.ProbeFailure.credentials:
                    webMessage = String(localized: "搜索验证未获授权。请检查密钥或模型权限后重试。")
                case TutorRelayWeb.ProbeFailure.limited:
                    webMessage = String(localized: "搜索服务当前限流或额度不足，未开启。请稍后重试。")
                default:
                    webMessage = String(localized: "未能验证搜索，开关仍关闭。请检查网络、密钥或额度后重试。普通问答不受影响。")
                }
            }
        }
    }

    private func save() {
        do {
            guard canSave else { return }
            let token = try key()
            let previous = try TutorVault.read(scope)
            let base = try TutorProvider.endpoint(endpoint)
            let id = previous?.base == base && previous?.token == token &&
                previous?.assistant == selectedAssistant && (previous?.briefModel ?? "") == brief ? previous?.id : nil
            var profile = try TutorProfile(endpoint: endpoint, key: token, assistant: selectedAssistant,
                                           naming: namingModel, id: id ?? UUID())
            if !brief.isEmpty && models.contains(brief) { profile.briefModel = brief }
            let cached: TutorRelayWeb.Verification = id != nil ? (previous?.searchAccess?.verification ?? .unverified) : .unverified
            // Changing origin, model or key invalidates prior proof, even for the same URL.
            let canSearch = id != nil && previous.map(TutorRelayWeb.ready) == true && webPermit(base) != nil
            profile.searchAccess = .init(enabled: canSearch, verification: cached, revision: id != nil ? previous?.searchAccess?.revision : UUID())
            try TutorVault.save(profile, scope: scope)
            relayWebEnabled = canSearch
            // The normalized endpoint is the same saved origin and does not invalidate its own probe.
            endpoint = base.absoluteString
            originalAddress = endpoint
            initialAssistant = selectedAssistant
            initialNaming = selectedNaming
            initialBrief = brief
            verifiedAddress = endpoint
            saved = true
            refreshWebConsent()
            secret = ""
            errorText = ""
            NotificationCenter.default.post(name: TutorRelayWeb.changed, object: scope)
            // A newly saved connection can opt in here without reopening Settings.
            if id != nil { dismiss() }
        } catch { errorText = error.localizedDescription }
    }
}
