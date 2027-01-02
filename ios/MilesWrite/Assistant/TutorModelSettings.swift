import CryptoKit
import SwiftUI

struct TutorModelSettings: View {
    @ObservedObject var account: CloudAccount
    @Environment(\.dismiss) private var dismiss
    @State private var scope = ""
    @State private var openedGeneration: UInt64?
    @State private var providerDraft: TutorProviderDraft?
    private var provider: TutorModelChoice { providerDraft?.selected ?? .custom }
    private var pendingCustom: Bool { providerDraft?.pendingCustom == true }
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
    @State private var openedProfileID: UUID?
    @State private var savedProfileID: UUID?
    @State private var savedRelaySearch: SavedRelaySearch?
    @State private var displayedWebEvidence = WebEvidence.unverified
    @State private var shareOriginal = false
    @State private var appleWebEnabled = false
    @State private var managedWebEnabled = false
    @State private var webMessage = ""
    @State private var verifiedAddress = ""
    @State private var initialAssistant = ""
    @State private var initialNaming = ""
    @State private var initialBrief = ""
    @State private var manualAssistant = false
    @State private var modelListUnavailable = false
    @State private var modelListIssue = ""
    @State private var textIssue = ""
    @State private var loadingModelList = false
    @State private var checkingText = false
    @State private var textCheck = TextCheck.unverified
    @State private var textDraftRevision = UUID()

    struct TextProof: Equatable {
        let model: String
        let receiver: URL
        let revision: UUID
        // Session-only binding. Neither the key nor its digest is printed or persisted.
        let keyDigest: Data

        static func digest(_ key: String) -> Data { Data(SHA256.hash(data: Data(key.utf8))) }

        /// One ordinary, content-free probe; a directory listing or a tool result is not a reply.
        /// Check the same authority both before sending and after any asynchronous response.
        @MainActor
        static func check(_ profile: TutorProfile, revision: UUID, validate: @MainActor () throws -> Void,
                          exchange: @MainActor (TutorJSON) async throws -> TutorStream) async throws -> Self? {
            try validate()
            let sample: TutorJSON = ["question": "Reply with only OK.", "language": "en", "offlineSourceFallback": true]
            let reply = try await exchange(sample)
            try validate()
            guard reply.proposal == nil, reply.additionalReads.isEmpty, !reply.answer.tutorTrim.isEmpty else { return nil }
            return Self(model: profile.assistant, receiver: profile.base, revision: revision, keyDigest: digest(profile.token))
        }
    }

    private enum TextCheck: Equatable {
        case unverified, passed(TextProof), notConfirmed
    }

    /// Presentation only. Evidence for a saved profile is never a grant to send a query.
    enum WebEvidence: Equatable {
        case unverified, unsupported, verifiedButOff, enabled

        init(access: TutorRelayWeb.Access?, allowed: Bool) {
            guard let access else { self = .unverified; return }
            guard access.verification.method != nil else {
                self = access.verification == .unsupported ? .unsupported : .unverified
                return
            }
            self = access.enabled && allowed ? .enabled : .verifiedButOff
        }

        /// Reach this point only after a definitive, scope-validated provider response.
        /// Transport errors, bad credentials and limits throw before any existing record is changed.
        @MainActor
        static func record(_ result: TutorRelayWeb.Verification, for profile: TutorProfile,
                           persist: (TutorProfile) throws -> Void) throws -> Bool {
            guard result != .unverified else { return false }
            try persist(TutorRelayWeb.recordingVerification(result, for: profile))
            return result.method != nil
        }

        var label: LocalizedStringKey {
            switch self {
            case .unverified: "网页搜索尚未验证，目前未开启"
            case .unsupported: "上次检查：此模型不支持网页搜索"
            case .verifiedButOff: "上次已验证可搜索，目前未开启"
            case .enabled: "网页搜索已验证并开启"
            }
        }
    }

    private struct SavedRelaySearch: Equatable {
        let profileID: UUID
        let receiver: URL
        let model: String

        init(_ profile: TutorProfile) {
            profileID = profile.id
            receiver = profile.base
            model = profile.assistant
        }

        /// Identify the saved host and port without displaying a path or credentials.
        var origin: String? {
            guard var parts = URLComponents(url: receiver, resolvingAgainstBaseURL: false) else { return nil }
            parts.path = ""
            return parts.string
        }
    }

    private var textIsVerified: Bool {
        guard case .passed(let proof) = textCheck else { return false }
        return contextCurrent && proof.revision == textDraftRevision && proof.model == assistantModel &&
            (try? TutorProvider.endpoint(endpoint)) == proof.receiver
    }

    private var savedProfileChanged: Bool { openedProfileID != savedProfileID }
    private var showsDraftSearch: Bool { edited || savedProfileChanged || pendingCustom }

    private var edited: Bool {
        endpoint != originalAddress || !secret.isEmpty || selectedAssistant != initialAssistant ||
        selectedNaming != initialNaming || brief != initialBrief
    }

    private var canSave: Bool {
        provider == .custom && !admin && discovery == nil && webCheck == nil && contextCurrent && choiceCurrent && !savedProfileChanged &&
        (models.contains(assistantModel) || (manualAssistant && textIsVerified)) &&
        TutorProvider.validModel(assistantModel) &&
        (namingModel == assistantModel || models.contains(namingModel))
    }

    private var assistantModel: String { selectedAssistant.tutorTrim }
    private var namingModel: String { selectedNaming.isEmpty ? assistantModel : selectedNaming }
    private var canReadModels: Bool {
        !endpoint.tutorTrim.isEmpty && (!secret.isEmpty || (saved && endpoint == originalAddress))
    }

    private var admin: Bool { account.isAdmin && account.inAccountWorkspace }
    private var currentScope: String {
        TutorVault.scope(subject: account.subject, personal: account.inAccountWorkspace)
    }
    private var contextCurrent: Bool {
        !account.workspaceLocked && scope == currentScope && openedGeneration == account.generation
    }
    private var choiceCurrent: Bool {
        providerDraft?.isCurrent(in: scope) == true
    }
    private var canEnableWeb: Bool {
        providerDraft?.mayEnableWeb(in: scope) == true
    }
    private var canActivateSavedCustom: Bool {
        pendingCustom && contextCurrent && choiceCurrent && discovery == nil && webCheck == nil &&
            (admin || (saved && openedProfileID != nil && !edited && !savedProfileChanged))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button("撤回此空间的外部 AI 授权", role: .destructive) {
                        guard contextCurrent else { return }
                        TutorPermissions.shared.revoke(scope)
                    }.disabled(!contextCurrent)
                    Link("隐私权政策", destination: URL(string: "https://miles.bar/write/Privacy")!)
                } footer: {
                    Text("撤回后停止新的发送，包括网页搜索与接口验证。已发送的数据无法收回；本机笔记不受影响。", tableName: "Assistant")
                }
                Section {
                    Picker("助教提供方", selection: Binding(get: { provider }, set: { next in
                        guard contextCurrent, var draft = providerDraft, draft.isCurrent(in: scope) else { return }
                        discovery?.cancel()
                        stopWebCheck()
                        invalidateTextVerification()
                        guard draft.choose(next, in: scope) else { return }
                        providerDraft = draft
                        if next == .custom { loadCustomProfile() }
                        refreshWebConsent()
                    })) {
                        Text("Apple 本机模型").tag(TutorModelChoice.apple)
                        Text("自定义模型").tag(TutorModelChoice.custom)
                    }.disabled(discovery != nil || !contextCurrent || !choiceCurrent)
                        .accessibilityIdentifier("tutor-provider")
                } footer: {
                    if pendingCustom {
                        Text("当前仍使用 Apple 本机模型。保存或启用自定义模型后才会切换；选择取消不会切换。", tableName: "Assistant")
                            .accessibilityIdentifier("tutor-provider-pending")
                    }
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
                        if appleWebEnabled { originalSwitch() }
                    } footer: {
                        Text("默认只把公开主题交给 miles.bar 及其搜索服务（Wikipedia 或 Tavily），不附带画面、附件或历史。关闭后不做网页搜索。", tableName: "Assistant")
                    }
                }
                if provider == .custom && admin {
                    Section {
                        Label("管理员默认模型", systemImage: "checkmark.shield")
                        Text("管理员登录后，助教和画板命名自动使用服务器现有模型。密钥不会发送到设备。", tableName: "Assistant")
                        Toggle("按需查找公开资料", isOn: Binding(get: { managedWebEnabled }, set: { setWeb($0) }))
                            .accessibilityIdentifier("tutor-managed-web")
                        webStatus
                        if managedWebEnabled { originalSwitch() }
                    } footer: {
                        Text("默认从问题中提取公开主题，交给 miles.bar 及其搜索服务（Wikipedia 或 Tavily）。不会附带画面、附件或历史。", tableName: "Assistant")
                    }
                } else if provider == .custom {
                    customModelSections
                }
            }
            .navigationTitle("AI 模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if provider == .custom && edited && !admin {
                    ToolbarItem(placement: .cancellationAction) { Button("取消", role: .cancel) { dismiss() }.accessibilityIdentifier("models-cancel") }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") { save() }.disabled(!canSave).accessibilityIdentifier("models-save")
                    }
                } else if pendingCustom {
                    ToolbarItem(placement: .cancellationAction) { Button("取消", role: .cancel) { dismiss() }.accessibilityIdentifier("models-cancel") }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(String(localized: "启用自定义模型", table: "Assistant")) { activateSavedCustom() }
                            .disabled(!canActivateSavedCustom).accessibilityIdentifier("models-activate")
                    }
                } else {
                    ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
                }
            }
            .confirmationDialog("移除当前空间的接口和密钥？", isPresented: $removing, titleVisibility: .visible) {
                Button("移除", role: .destructive) {
                    guard contextCurrent, !admin else { return }
                    do {
                        guard let profile = try TutorVault.read(scope), profile.id == openedProfileID,
                              profile.base.absoluteString == originalAddress else {
                            refreshWebConsent()
                            return
                        }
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
            openedGeneration = account.generation
            providerDraft = TutorProviderDraft(scope: scope)
            refreshWebConsent()
            loadCustomProfile()
            refreshWebConsent()
        }
        .onReceive(NotificationCenter.default.publisher(for: TutorModelChoice.changed)) { change in
            guard (change.object as? String) == scope else { return }
            // A local picker/save notifies synchronously. Recheck after it has
            // installed its new ticket; a different window's change is stale.
            Task { @MainActor in
                guard contextCurrent, !choiceCurrent else { return }
                discovery?.cancel()
                stopWebCheck()
                invalidateTextVerification()
                secret = ""
                dismiss()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: TutorPermissions.revoked)) { change in
            guard (change.object as? String) == scope, scope == currentScope else { return }
            discovery?.cancel()
            stopWebCheck()
            invalidateTextVerification()
            refreshWebConsent()
        }
        .onReceive(NotificationCenter.default.publisher(for: TutorRelayWeb.searchGrantChanged)) { change in
            if (change.object as? String) == scope { refreshWebConsent() }
        }
        .onReceive(NotificationCenter.default.publisher(for: TutorRelayWeb.changed)) { change in
            guard (change.object as? String) == scope, contextCurrent else { return }
            refreshWebConsent()
            if case .passed(let proof) = textCheck,
               (try? TextProof.digest(key())) != proof.keyDigest {
                invalidateTextVerification()
            }
        }
        .onDisappear { discovery?.cancel(); stopWebCheck(); invalidateTextVerification(); secret = ""; openedGeneration = nil }
        .onChange(of: account.workspaceLocked) { _, locked in if locked { discovery?.cancel(); stopWebCheck(); dismiss() } }
        .onChange(of: account.generation) { _, _ in discovery?.cancel(); stopWebCheck(); secret = ""; dismiss() }
        .onChange(of: currentScope) { _, _ in discovery?.cancel(); stopWebCheck(); secret = ""; dismiss() }
        .onChange(of: endpoint) { _, value in if value != verifiedAddress { stopWebCheck() } }
        .onChange(of: selectedAssistant) { before, after in
            if before.tutorTrim != after.tutorTrim {
                stopWebCheck()
                invalidateTextVerification()
            }
        }
        .onChange(of: secret) { _, value in if !value.isEmpty { stopWebCheck() } }
    }

    @ViewBuilder private var customModelSections: some View {
        connection
        if !models.isEmpty || manualAssistant {
            Section {
                if manualAssistant {
                    TextField("助教模型 ID", text: $selectedAssistant)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("assistant-model-id")
                    if !models.isEmpty {
                        Button("从列表选择模型") {
                            manualAssistant = false
                            if !models.contains(selectedAssistant) {
                                selectedAssistant = models.count == 1 ? models[0] : ""
                            }
                        }
                    }
                } else {
                    modelPicker("助教模型", id: "assistant-model", selection: $selectedAssistant)
                }
                plainTextStatus
            } header: {
                Text("选择模型", tableName: "Assistant")
            } footer: {
                Text("模型列表并不代表模型已经回答过。验证只发送固定测试文字，不发送笔记。接口可能计费。", tableName: "Assistant")
            }
            .disabled(discovery != nil || webCheck != nil || !contextCurrent)
        } else if modelListUnavailable {
            Section {
                Button("手动输入助教模型 ID") { manualAssistant = true }
            }
            .disabled(discovery != nil || webCheck != nil || !contextCurrent)
        }
        if !models.isEmpty {
            Section {
                DisclosureGroup("高级模型选项") {
                    if !manualAssistant {
                        Button("手动输入助教模型 ID") { manualAssistant = true }
                            .disabled(discovery != nil || webCheck != nil)
                    }
                    Picker("命名模型", selection: $selectedNaming) {
                        Text("使用助教模型", tableName: "Assistant").tag("")
                        ForEach(models, id: \.self) { Text(verbatim: $0).tag($0) }
                    }.pickerStyle(.navigationLink).accessibilityIdentifier("naming-model")
                    Picker("简短纯文字提问", selection: $brief) {
                        Text("使用助教模型", tableName: "Assistant").tag("")
                        ForEach(models, id: \.self) { Text(verbatim: $0).tag($0) }
                    }.pickerStyle(.navigationLink)
                    Button("检查助教模型能力") { probe() }
                        .disabled(discovery != nil || selectedAssistant.isEmpty)
                    if !diagnostics.isEmpty { Text(verbatim: diagnostics).font(.callout) }
                    Text("检查只发三个测试样例，不发送笔记。接口可能计费。", tableName: "Assistant")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .disabled(discovery != nil || webCheck != nil || !contextCurrent)
        }
        Section {
            if showsDraftSearch || !saved {
                Text("当前配置尚未验证网页搜索", tableName: "Assistant")
                    .accessibilityIdentifier("tutor-search-draft-unverified")
                Text(LocalizedStringKey(savedProfileChanged
                    ? "暂时无法核对已保存配置。请关闭后重新打开。"
                    : "先保存模型设置，再开启网页搜索。"))
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Toggle("按需查找公开资料", isOn: Binding(get: { savedRelaySearch != nil }, set: setWeb))
                    .disabled(webCheck != nil || discovery != nil)
                    .accessibilityIdentifier("tutor-relay-web")
                if webCheck == nil && webMessage.isEmpty {
                    Text(displayedWebEvidence.label)
                        .font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("tutor-saved-search-evidence")
                }
                webStatus
                if let savedRelaySearch { originalSwitch(for: savedRelaySearch) }
            }
        } footer: {
            Text("首次验证只向此接口发送固定公开测试，可能产生费用。验证成功后，默认只用提取出的公开主题搜索，不附带画面、附件或历史。", tableName: "Assistant")
        }.disabled(!contextCurrent)
        if showsDraftSearch, let previous = savedRelaySearch {
            Section("已保存配置的网页搜索仍开启") {
                if let origin = previous.origin {
                    Text(verbatim: origin).privacySensitive()
                }
                Text(verbatim: previous.model).privacySensitive()
                Button("关闭已保存配置的网页搜索") { disableRelaySearch(previous) }
                    .accessibilityIdentifier("tutor-saved-relay-disable")
            }
            .disabled(!contextCurrent)
        }
        if !errorText.isEmpty {
            Text(errorText).foregroundStyle(.red).accessibilityIdentifier("model-error")
        }
        Section {
            if saved && openedProfileID == savedProfileID {
                Button("移除接口和密钥", role: .destructive) { removing = true }
                    .disabled(!contextCurrent)
            }
        } footer: {
            if edited && !canSave && discovery == nil {
                if manualAssistant {
                    Text("手动输入的模型需要先通过文字验证。", tableName: "Assistant")
                } else {
                    Text(LocalizedStringKey(models.isEmpty ? "填写接口和密钥，获取模型列表后再保存。" : "请选择助教模型。"))
                }
            }
            Text("提问和请求 AI 命名时，所选内容会直接发送到此接口。使用图片时请选择支持图片的模型。", tableName: "Assistant")
        }
    }

    private func loadCustomProfile() {
        guard provider == .custom, !loadedCustom, !admin, contextCurrent else { return }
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
                openedProfileID = profile.id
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

    private func originalSwitch(for renderedRelay: SavedRelaySearch? = nil) -> some View {
        let renderedScope = scope
        let renderedGeneration = account.generation
        return Toggle("允许搜索服务使用本次问题原文", isOn: Binding(get: { shareOriginal }, set: { allowed in
            guard contextCurrent, (!allowed || canEnableWeb), let receiver = settingsReceiver,
                  TutorPermissions.shared.confirmedWeb(scope: scope, receiver: receiver) != nil else { return }
            if let renderedRelay {
                // Never apply the original-question choice to a newer profile at the same address.
                guard provider == .custom, !admin, !showsDraftSearch, scope == renderedScope,
                      account.generation == renderedGeneration, savedRelaySearch == renderedRelay,
                      receiver == TutorPermissions.relayWebReceiver(renderedRelay.receiver),
                      let profile = try? TutorVault.read(renderedScope), SavedRelaySearch(profile) == renderedRelay,
                      TutorRelayWeb.ready(profile) else {
                    refreshWebConsent()
                    return
                }
            } else if provider == .custom && !admin {
                return
            }
            TutorPermissions.shared.setWeb(true, scope: scope, receiver: receiver, originalAuthorized: allowed)
            shareOriginal = allowed
        }))
        .accessibilityHint(Text("开启后，你输入的问题可能原样发给上述服务；不会附带笔记或附件。", tableName: "Assistant"))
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
                Label("继续", systemImage: "arrow.right")
            }
            .disabled(!canReadModels)
            .accessibilityIdentifier("models-discover")
            if loadingModelList {
                ProgressView("正在获取模型列表")
            } else if !modelListIssue.isEmpty {
                Text(verbatim: modelListIssue).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("OpenAI 兼容接口", tableName: "Assistant")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("填写 HTTPS 接口根地址或版本路径。继续会获取模型列表，只发送密钥，不发送画板。", tableName: "Assistant")
                if account.inAccountWorkspace {
                    Text("密钥仅保存在本机钥匙串，按账号隔离，不参与同步。", tableName: "Assistant")
                } else {
                    Text("此设备的游客共用同一配置。共享设备上请在使用后移除密钥。", tableName: "Assistant")
                }
            }
        }
        .disabled(discovery != nil || webCheck != nil || !contextCurrent || savedProfileChanged)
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
        manualAssistant = false
        modelListUnavailable = false
        modelListIssue = ""
        invalidateTextVerification()
    }

    private func invalidateTextVerification() {
        textDraftRevision = UUID()
        textCheck = .unverified
        textIssue = ""
    }

    private func key() throws -> String {
        guard contextCurrent, choiceCurrent, !admin else { throw CloudFailure.identity }
        if !secret.isEmpty { return try TutorProvider.credential(secret) }
        guard saved, let profile = try TutorVault.read(scope), profile.id == openedProfileID,
              profile.base.absoluteString == endpoint else { throw TutorError("请输入有效的 API 密钥。", table: "Assistant") }
        return profile.token
    }

    private func discover() {
        guard discovery == nil, webCheck == nil, canReadModels, contextCurrent, choiceCurrent, !savedProfileChanged,
              provider == .custom, !admin else { return }
        let address = endpoint
        let workspace = scope, generation = account.generation
        let epoch = TutorPermissions.shared.epoch(workspace)
        modelListIssue = ""
        loadingModelList = true
        discovery = Task { @MainActor in
            defer { loadingModelList = false; discovery = nil }
            do {
                try Task.checkCancellation()
                guard contextCurrent, choiceCurrent, account.generation == generation, scope == workspace,
                      provider == .custom, TutorPermissions.shared.epoch(workspace) == epoch,
                      endpoint == address else { return }
                let token = try key()
                let fetched = try await TutorProvider.discover(endpoint: address, key: token)
                guard !Task.isCancelled, contextCurrent, choiceCurrent, scope == workspace, account.generation == generation,
                      provider == .custom, TutorPermissions.shared.epoch(workspace) == epoch,
                      endpoint == address, (try? key()) == token else { return }
                models = fetched
                modelListUnavailable = false
                manualAssistant = false
                if !models.contains(selectedAssistant) { selectedAssistant = models.count == 1 ? models[0] : "" }
                if !models.contains(selectedNaming) { selectedNaming = "" }
                if !models.contains(brief) { brief = "" }
            } catch {
                guard !Task.isCancelled, contextCurrent, choiceCurrent, scope == workspace, account.generation == generation,
                      provider == .custom, TutorPermissions.shared.epoch(workspace) == epoch,
                      endpoint == address else { return }
                modelListUnavailable = true
                modelListIssue = (error as? TutorError)?.localizedDescription ?? String(localized: "无法获取模型列表。", table: "Assistant")
            }
        }
    }

    @ViewBuilder private var plainTextStatus: some View {
        if TutorProvider.validModel(assistantModel) {
            if checkingText {
                ProgressView("正在验证普通文字回答")
            } else {
                Label {
                    switch textCheck {
                    case .unverified: Text("普通文字回答尚未验证")
                    case .passed: Text(LocalizedStringKey(textIsVerified ? "本次已收到文字测试回复" : "普通文字回答尚未验证"))
                    case .notConfirmed: Text("未能验证普通文字回答")
                    }
                } icon: {
                    Image(systemName: textIsVerified ? "checkmark.circle" : "info.circle")
                }
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("tutor-text-verification")
                if !textIssue.isEmpty {
                    Text(verbatim: textIssue).font(.footnote).foregroundStyle(.secondary)
                }
                Button(action: verifyText) {
                    Text(LocalizedStringKey(textCheck == .unverified ? "验证普通文字回答" : "重新验证普通文字回答"))
                }
                .accessibilityIdentifier("tutor-text-verify")
            }
        }
    }

    private func verifyText() {
        let model = assistantModel, address = endpoint
        guard discovery == nil, webCheck == nil, canReadModels, TutorProvider.validModel(model),
              contextCurrent, choiceCurrent, !savedProfileChanged, provider == .custom, !admin else { return }
        let workspace = scope, generation = account.generation
        let permissions = TutorPermissions.shared
        let activeChoice = TutorModelChoice.read(workspace)
        let epoch = permissions.epoch(workspace), revision = TutorModelChoice.revision(workspace)
        let draft = textDraftRevision
        let validate: @MainActor () throws -> Void = {
            try Task.checkCancellation()
            guard scope == workspace, currentScope == workspace, account.generation == generation,
                  !account.workspaceLocked, provider == .custom, !admin, choiceCurrent,
                  TutorModelChoice.read(workspace) == activeChoice, TutorModelChoice.revision(workspace) == revision,
                  permissions.epoch(workspace) == epoch, textDraftRevision == draft,
                  endpoint == address, assistantModel == model
            else { throw CloudFailure.identity }
        }
        textIssue = ""
        textCheck = .unverified
        checkingText = true
        discovery = Task { @MainActor in
            defer { checkingText = false; discovery = nil }
            do {
                try validate()
                // Only fixed public text. Use production transport and its bounded compatibility handling.
                let candidate = try TutorProfile(endpoint: address, key: key(), assistant: model, naming: model)
                let validateRequest: @MainActor () throws -> Void = {
                    try validate()
                    guard try key() == candidate.token else { throw CloudFailure.identity }
                }
                let proof = try await TextProof.check(candidate, revision: draft, validate: validateRequest) { sample in
                    try await TutorProvider.respond(candidate, naming: false, body: sample,
                                                    verify: validateRequest, update: { _ in })
                }
                textCheck = proof.map(TextCheck.passed) ?? .notConfirmed
            } catch {
                guard (try? validate()) != nil else { return }
                textCheck = .notConfirmed
                if let error = error as? TutorError { textIssue = error.localizedDescription }
            }
        }
    }

    private func probe() {
        guard discovery == nil, webCheck == nil, contextCurrent, choiceCurrent,
              provider == .custom, !admin, TutorProvider.validModel(assistantModel) else { return }
        errorText = ""
        diagnostics = ""
        let model = assistantModel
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
                let labels = [String(localized: "流式回答", table: "Assistant"), String(localized: "看图", table: "Assistant"), String(localized: "工具调用", table: "Assistant")]
                for (index, sample) in examples.enumerated() {
                    try Task.checkCancellation()
                    guard contextCurrent, choiceCurrent, provider == .custom, model == assistantModel, !admin,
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
                    guard contextCurrent, choiceCurrent, provider == .custom, model == assistantModel else { return }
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
        let profile = contextCurrent ? (try? TutorVault.read(scope)) : nil
        savedProfileID = profile?.id
        savedRelaySearch = profile.flatMap {
            TutorRelayWeb.ready($0) && webPermit($0.base) != nil ? SavedRelaySearch($0) : nil
        }
        displayedWebEvidence = WebEvidence(access: profile?.searchAccess, allowed: savedRelaySearch != nil)
        shareOriginal = settingsReceiver.flatMap { permissions.confirmedWeb(scope: scope, receiver: $0) }?.originalAuthorized == true
    }

    private func disableRelaySearch(_ expected: SavedRelaySearch) {
        guard contextCurrent, provider == .custom, !admin,
              let profile = try? TutorVault.read(scope), SavedRelaySearch(profile) == expected,
              TutorRelayWeb.ready(profile), webPermit(expected.receiver) != nil else {
            refreshWebConsent()
            return
        }
        stopWebCheck()
        TutorPermissions.shared.setWeb(false, scope: scope, receiver: TutorPermissions.relayWebReceiver(expected.receiver))
        refreshWebConsent()
    }

    private func setWeb(_ enabled: Bool) {
        guard contextCurrent else { return }
        if enabled && !canEnableWeb {
            webMessage = String(localized: "先启用自定义模型，再开启网页搜索。", table: "Assistant")
            return
        }
        let personal = provider == .custom && !admin
        if personal && !enabled {
            if let savedRelaySearch { disableRelaySearch(savedRelaySearch) }
            return
        }
        if personal && (!saved || showsDraftSearch || discovery != nil) {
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
        guard !personal || (profile?.id == openedProfileID && profile?.base.absoluteString == endpoint &&
                            profile?.assistant == assistantModel) else { return }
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
                    let supported = try WebEvidence.record(result, for: profile) {
                        try TutorVault.save($0, scope: workspace)
                    }
                    guard supported else {
                        refreshWebConsent()
                        webMessage = String(localized: "此模型接口明确不支持兼容网页搜索。", table: "Assistant")
                        return // Saving a definitive negative capability never grants web permission.
                    }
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
                if !personal { webMessage = String(localized: "已确认能够搜索网页。", table: "Assistant") }
            } catch {
                guard (try? validate()) != nil else { return }
                switch error {
                case TutorRelayWeb.ProbeFailure.credentials:
                    webMessage = String(localized: "搜索验证未获授权。请检查密钥或模型权限后重试。", table: "Assistant")
                case TutorRelayWeb.ProbeFailure.limited:
                    webMessage = String(localized: "搜索服务当前限流或额度不足，未开启。请稍后重试。", table: "Assistant")
                default:
                    webMessage = String(localized: "未能验证搜索，开关仍关闭。请检查网络、密钥或额度后重试。普通问答不受影响。", table: "Assistant")
                }
            }
        }
    }

    private func activateSavedCustom() {
        do {
            guard canActivateSavedCustom, var draft = providerDraft else { return }
            try draft.activateCustom(in: scope) {
                if !admin {
                    guard let profile = try TutorVault.read(scope), profile.id == openedProfileID,
                          profile.base.absoluteString == originalAddress, profile.assistant == assistantModel else {
                        throw CloudFailure.identity
                    }
                }
            }
            providerDraft = draft
            refreshWebConsent()
            dismiss()
        } catch { errorText = error.localizedDescription }
    }

    private func save() {
        do {
            guard canSave, var draft = providerDraft else { return }
            let token = try key()
            let previous = try TutorVault.read(scope)
            guard previous?.id == openedProfileID else {
                invalidateTextVerification()
                refreshWebConsent()
                return
            }
            let base = try TutorProvider.endpoint(endpoint)
            if manualAssistant && !models.contains(assistantModel) {
                guard textIsVerified, case .passed(let proof) = textCheck, proof.receiver == base,
                      proof.keyDigest == TextProof.digest(token) else {
                    invalidateTextVerification()
                    return
                }
            }
            let id = previous?.base == base && previous?.token == token &&
                previous?.assistant == assistantModel && (previous?.briefModel ?? "") == brief ? previous?.id : nil
            var profile = try TutorProfile(endpoint: endpoint, key: token, assistant: assistantModel,
                                           naming: namingModel, id: id ?? UUID())
            if !brief.isEmpty && models.contains(brief) { profile.briefModel = brief }
            let cached: TutorRelayWeb.Verification = id != nil ? (previous?.searchAccess?.verification ?? .unverified) : .unverified
            // Changing origin, model or key invalidates prior proof, even for the same URL.
            let canSearch = id != nil && previous.map(TutorRelayWeb.ready) == true && webPermit(base) != nil
            profile.searchAccess = .init(enabled: canSearch, verification: cached, revision: id != nil ? previous?.searchAccess?.revision : UUID())
            try draft.activateCustom(in: scope) { try TutorVault.save(profile, scope: scope) }
            providerDraft = draft
            openedProfileID = profile.id
            // The normalized endpoint is the same saved origin and does not invalidate its own probe.
            endpoint = base.absoluteString
            originalAddress = endpoint
            selectedAssistant = profile.assistant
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
