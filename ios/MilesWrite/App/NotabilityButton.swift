import SwiftUI

struct NotabilityImportSummary {
    private(set) var pdfPages = 0
    private(set) var strokes = 0

    mutating func include(_ board: Board) {
        for block in board.blocks where block.kind == .pdf { pdfPages += block.pdfSizes?.count ?? 0 }
        strokes += board.drawing.strokes.count
    }
}

struct NotabilityButton: View {
    @ObservedObject var account: CloudAccount
    @ObservedObject var library: Library
    @State private var drive: CloudDrive?
    @State private var browsing = false
    @State private var workspace: String?
    @State private var status = ""
    @State private var receipts = [NotabilityImportPlan.Receipt]()
    private struct ResultOwner {
        let subject: String
        let generation: UInt64
        let workspace: String
    }
    @State private var resultOwner: ResultOwner?

    var body: some View {
        Button {
            let owner = account.subject
            status = ""
            receipts = []
            resultOwner = nil
            Task {
                await account.perform {
                    let client = try await authorize(owner: owner)
                    let target = library.workspace
                    guard ownsImport(client, workspace: target) else { throw CloudFailure.identity }
                    drive = client
                    workspace = target
                    browsing = true
                }
            }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Label(String(localized: "从 Notability 备份导入", table: "Documents"), systemImage: "folder.badge.plus")
                    Text("从 Google Drive 单次导入。PDF 保留原貌，.note 尝试读取可编辑笔迹。请保留原备份。", tableName: "Documents")
                        .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier("notability-import")
        .sheet(isPresented: $browsing, onDismiss: { drive = nil; workspace = nil }) {
            if let drive, let target = workspace {
                DriveFolderPicker(drive: drive, categories: library.categories, ownerCurrent: {
                    ownsImport(drive, workspace: target)
                }, canImport: !account.working) { plan, mapping in
                    guard ownsImport(drive, workspace: target), !account.working,
                          NotabilityImportPlan.mappingIsAvailable(mapping, groups: plan.groups, categories: library.categories)
                    else { return false }
                    browsing = false
                    Task {
                        await account.perform(purpose: .notabilityImport) {
                            try await sync(drive: drive, plan: plan, mapping: mapping, workspace: target)
                        }
                    }
                    return true
                }
            }
        }
        .onChange(of: account.generation) { _, generation in
            // The consent flow can refresh this same account's session.
            if drive?.generation != generation { retireImportPresentation() }
        }
        .onChange(of: library.workspace) { _, _ in retireImportPresentation() }
        .onChange(of: mayShowResults) { _, visible in
            if !visible, resultOwner != nil, !mayShowResults { clearImportResults() }
        }
        if mayShowResults, !status.isEmpty { Text(status).font(.footnote) }
        if mayShowResults, !receipts.isEmpty {
            DisclosureGroup {
                ForEach(receipts) { receipt in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: receipt.title)
                            .font(.subheadline.weight(.medium)).accessibilityAddTraits(.isHeader)
                        Text(String(format: String(localized: "新文件的目标分类：%@", table: "Documents"),
                                    receipt.category ?? String(localized: "不归类", table: "Documents")))
                        Text(counts(imported: receipt.imported, skipped: receipt.skipped, failed: receipt.failed))
                        if !receipt.failures.isEmpty {
                            LazyVStack(alignment: .leading, spacing: 8) {
                                ForEach(receipt.failures) { failure in
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(verbatim: failure.name).fontWeight(.medium)
                                        Text(failure.reason.message()).foregroundStyle(.secondary)
                                    }
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityElement(children: .combine)
                                }
                            }
                            .padding(.leading, 8)
                        }
                    }.font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
                }
            } label: {
                if receipts.contains(where: { $0.failed > 0 }) {
                    Text("按来源查看结果和全部失败项", tableName: "Documents")
                } else {
                    Text("按来源查看导入结果", tableName: "Documents")
                }
            }
            .accessibilityIdentifier("notability-import-receipts")
        }
    }

    private func retireImportPresentation() {
        browsing = false
        workspace = nil
        clearImportResults()
    }

    private func clearImportResults() {
        status = ""
        receipts = []
        resultOwner = nil
    }

    private var mayShowResults: Bool {
        guard let owner = resultOwner else { return false }
        return account.acceptsDrive(subject: owner.subject, generation: owner.generation, notes: true) &&
            library.workspaceIsReadable && library.workspace == owner.workspace &&
            account.intendedWorkspaceKey == owner.workspace
    }

    private func ownsImport(_ drive: CloudDrive, workspace: String) -> Bool {
        account.acceptsDrive(subject: drive.grant.subject, generation: drive.generation, notes: true) &&
            library.workspaceIsReadable && library.workspace == workspace &&
            account.intendedWorkspaceKey == workspace
    }

    private func counts(imported: Int, skipped: Int, failed: Int) -> String {
        String(format: String(localized: "已导入 %lld 份，跳过 %lld 份，失败 %lld 份", table: "Documents"),
               imported, skipped, failed)
    }

    @MainActor
    private func authorize(owner: String) async throws -> CloudDrive {
        guard account.subject == owner, account.inAccountWorkspace else { throw CloudFailure.identity }
        var authorized = try await account.googleGrant(notes: true)
        if authorized == nil {
            try await account.google(notes: true)
            authorized = try await account.googleGrant(notes: true)
        }
        guard let grant = authorized,
              account.notability, account.subject == owner, grant.subject == owner else {
            throw CloudFailure.service(String(localized: "请使用当前 Google 账号授权读取 Drive 文件夹。", table: "Documents"))
        }
        return CloudDrive(account: account, grant: grant, generation: account.generation, interactive: false, notes: true)
    }

    @MainActor
    private func sync(drive: CloudDrive, plan: NotabilityImportPlan, mapping: [String: String],
                      workspace: String) async throws {
        var drive = drive
        guard ownsImport(drive, workspace: workspace) else { throw CloudFailure.identity }
        guard NotabilityImportPlan.mappingIsAvailable(mapping, groups: plan.groups, categories: library.categories) else {
            throw CloudFailure.service(String(localized: "所选分类已变更，请重新选择。", table: "Documents"))
        }
        resultOwner = ResultOwner(subject: drive.grant.subject, generation: drive.generation, workspace: workspace)
        if plan.files.isEmpty {
            status = String(localized: "所选文件夹及其子文件夹中没有 PDF 或 .note 备份", table: "Documents")
            return
        }
        var results = plan.groups.map { NotabilityImportPlan.Receipt(id: $0.id, title: $0.title, category: mapping[$0.id]) }
        let positions = Dictionary(uniqueKeysWithValues: results.enumerated().map { ($1.id, $0) })
        var imported = 0, skipped = 0
        var summary = NotabilityImportSummary()
        // On cancellation keep the result of completed writes, but never reveal an
        // old workspace's source names after its owner has moved or locked it.
        defer {
            if ownsImport(drive, workspace: workspace) {
                let failed = results.reduce(0) { $0 + $1.failed }
                status = counts(imported: imported, skipped: skipped, failed: failed)
                if imported > 0 {
                    status += "\n" + String(localized: "本次读到 PDF \(summary.pdfPages) 页、可编辑笔迹 \(summary.strokes) 笔。录音、文字和其他附件是否完整，请对照原件核实。", table: "Documents")
                }
                if failed > 0 {
                    status += "\n" + String(localized: "展开下方结果查看全部失败项，检查对应备份后再重试。", table: "Documents")
                }
                if results.contains(where: { $0.failures.contains(where: { $0.reason == .categoryChanged }) }) {
                    status += "\n" + String(localized: "有文件因所选分类已变更而未导入，请重新选择。", table: "Documents")
                }
                if Task.isCancelled {
                    status += "\n" + String(localized: "导入已取消，已完成的文件仍保留。", table: "Documents")
                }
                if plan.shouldShowReceipts(results) { receipts = results }
            }
        }
        for (index, location) in plan.files.enumerated() {
            try Task.checkCancellation()
            guard ownsImport(drive, workspace: workspace), let slot = positions[location.folderID] else {
                throw CloudFailure.identity
            }
            let file = location.file, category = mapping[location.folderID]
            guard let version = file.sha256Checksum ?? file.modifiedTime else {
                results[slot].recordFailure(file, reason: .missingVersion)
                continue
            }
            let source = file.id + ":" + version
            if library.books.contains(where: { $0.notabilitySource == source }) {
                skipped += 1; results[slot].skipped += 1
                continue
            }
            account.driveProgress(String(format: String(localized: "正在导入 %lld/%lld · %@", table: "Documents"), index+1, plan.files.count, file.name))
            do {
                drive = try await drive.refreshedForImport()
                let board = try await drive.downloadNote(file)
                try Task.checkCancellation()
                guard ownsImport(drive, workspace: workspace) else { throw CloudFailure.identity }
                if library.books.contains(where: { $0.notabilitySource == source }) {
                    skipped += 1; results[slot].skipped += 1
                    continue
                }
                if let category, !library.categories.contains(category) {
                    results[slot].recordFailure(file, reason: .categoryChanged)
                    continue
                }
                try library.importNote(board, title: file.name, source: source, category: category)
                summary.include(board)
                imported += 1; results[slot].imported += 1
            } catch is CancellationError { throw CancellationError() }
            catch CloudFailure.identity { throw CloudFailure.identity }
            catch {
                results[slot].recordFailure(file, reason: .init(error: error))
            }
        }
    }
}

private struct DriveFolderPicker: View {
    let drive: CloudDrive
    let categories: [String]
    let ownerCurrent: () -> Bool
    let canImport: Bool
    let select: (NotabilityImportPlan, [String: String]) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var path = [CloudDrive.Backup]()
    @State private var folders = [CloudDrive.Backup]()
    @State private var error = ""
    @State private var loading = true
    @State private var retry = 0
    @State private var inspecting = false
    @State private var inspectionFailed = false
    @State private var validating = false
    @State private var previewMessage = ""
    @State private var plan: NotabilityImportPlan?
    @State private var mapping: [String: String] = [:]
    private var current: String { path.last?.id ?? "root" }
    private var validMapping: Bool {
        guard let plan else { return true }
        return NotabilityImportPlan.mappingIsAvailable(mapping, groups: plan.groups, categories: categories)
    }

    var body: some View {
        NavigationStack {
            List {
                if !ownerCurrent() {
                    // Never leave names from a retired workspace on screen.
                    ProgressView()
                } else if let plan {
                    review(plan).disabled(validating)
                } else {
                Section {
                    if !path.isEmpty {
                        Button { path.removeLast() } label: {
                            Label("上一级文件夹", systemImage: "arrow.up")
                        }
                    }
                    if inspecting {
                        ProgressView { Text("正在检查 Google Drive 中的 Notability 备份…", tableName: "Documents") }
                    } else if loading {
                        ProgressView("正在读取 Drive…")
                    } else if !error.isEmpty {
                        Text(error)
                        Button("重试") {
                            if inspectionFailed { error = ""; inspectionFailed = false; inspecting = true }
                            else { retry += 1 }
                        }
                    } else if folders.isEmpty {
                        Text("没有子文件夹", tableName: "Documents").foregroundStyle(.secondary)
                    } else {
                        ForEach(folders) { folder in
                            Button { path.append(folder) } label: {
                                HStack {
                                    Label(folder.name, systemImage: "folder.fill")
                                    Spacer()
                                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } header: {
                    Text(path.last?.name ?? String(localized: "我的云端硬盘", table: "Documents")).textCase(nil)
                } footer: {
                    Text("打开 Notability 备份所在的文件夹。导入范围包括子文件夹中的 PDF 和 .note 文件。", tableName: "Documents")
                }
                .disabled(inspecting)
                }
            }
            .navigationTitle(plan == nil ? Text("Google Drive") : Text("检查来源和分类", tableName: "Documents"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                if plan != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            plan = nil; mapping = [:]; previewMessage = ""
                        } label: { Text("返回文件夹", tableName: "Documents") }
                            .disabled(validating)
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    guard ownerCurrent(), canImport, validMapping else { return }
                    if plan != nil { validating = true }
                    else { inspecting = true }
                } label: {
                    if plan == nil { Text("导入此文件夹") }
                    else { Text("开始导入", tableName: "Documents") }
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(!canImport || !ownerCurrent() || !validMapping || loading || inspecting || validating || !error.isEmpty || path.isEmpty)
                .padding()
            }
            .task(id: inspecting) {
                guard inspecting else { return }
                defer { inspecting = false }
                let id = current
                do {
                    let files = try await drive.backups(in: id)
                    try Task.checkCancellation()
                    guard current == id, ownerCurrent() else { dismiss(); return }
                    let preview = NotabilityImportPlan(rootID: id, files: files)
                    // Preserve the one-folder flow: no additional decision, unless
                    // another account operation became busy before the preflight returned.
                    if preview.needsReview || !select(preview, [:]) {
                        mapping = [:]
                        previewMessage = ""
                        plan = preview
                    }
                } catch {
                    if Task.isCancelled { return }
                    inspectionFailed = true
                    self.error = error.localizedDescription
                }
            }
            .task(id: validating) {
                guard validating else { return }
                defer { validating = false }
                guard let confirmed = plan else { return }
                let chosen = mapping
                previewMessage = ""
                do {
                    let files = try await drive.backups(in: confirmed.rootID)
                    try Task.checkCancellation()
                    guard ownerCurrent(), current == confirmed.rootID else { dismiss(); return }
                    let fresh = NotabilityImportPlan(rootID: confirmed.rootID, files: files)
                    guard confirmed.matches(fresh) else {
                        // Never silently move a newly listed or changed file under
                        // the previously approved source-category mapping.
                        plan = fresh
                        mapping = [:]
                        previewMessage = String(localized: "来源文件已变更，请重新检查并选择分类。", table: "Documents")
                        return
                    }
                    // The parent rechecks workspace, operation state and category
                    // availability before the first write. Use current metadata.
                    if !select(fresh, chosen) {
                        previewMessage = String(localized: "暂时无法开始导入，请稍后重试。", table: "Documents")
                    }
                } catch {
                    if Task.isCancelled { return }
                    previewMessage = error.localizedDescription
                }
            }
            .task(id: current + ":" + String(retry)) {
                let id = current
                loading = true
                error = ""
                inspectionFailed = false
                do {
                    let results = try await drive.entries(in: id, foldersOnly: true)
                    try Task.checkCancellation()
                    folders = results.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                } catch {
                    if Task.isCancelled { return }
                    self.error = error.localizedDescription
                }
                loading = false
            }
        }
        .buttonStyle(.automatic)
        .privacySensitive()
    }

    @ViewBuilder
    private func review(_ plan: NotabilityImportPlan) -> some View {
        Section {
            Text("仅新导入的文件进入所选分类。默认不归类，已有笔记不会移动。", tableName: "Documents")
                .font(.footnote).foregroundStyle(.secondary)
            if validating {
                ProgressView { Text("正在重新检查来源…", tableName: "Documents") }
            }
            if !previewMessage.isEmpty {
                Text(verbatim: previewMessage).foregroundStyle(.secondary)
            }
            if plan.files.isEmpty {
                Text("所选文件夹及其子文件夹中没有 PDF 或 .note 备份", tableName: "Documents")
            }
            if !validMapping {
                Text("所选分类已变更，请重新选择。", tableName: "Documents").foregroundStyle(.secondary)
            }
        }
        ForEach(plan.groups) { group in
            Section {
                ForEach(group.files.prefix(3)) { file in Text(verbatim: file.name).lineLimit(2) }
                if group.files.count > 3 {
                    Text(verbatim: String(format: String(localized: "共 %lld 份文件", table: "Documents"), group.files.count))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if !categories.isEmpty || mapping[group.id] != nil {
                Picker(selection: Binding(get: { mapping[group.id] ?? "" }, set: { value in
                    if value.isEmpty { mapping.removeValue(forKey: group.id) }
                    else { mapping[group.id] = value }
                })) {
                    Text("不归类", tableName: "Documents").tag("")
                    if let prior = mapping[group.id], !categories.contains(prior) {
                        // Keep the old selection visible but invalid until the user changes it.
                        Text(verbatim: prior).tag(prior)
                    }
                    ForEach(categories.filter { !$0.isEmpty }, id: \.self) { category in
                        // A student can also name a real course "Uncategorized".
                        // Keep it distinct from the nil destination.
                        Label {
                            Text(verbatim: category)
                        } icon: {
                            Image(systemName: "folder")
                        }
                        .accessibilityLabel(Text(String(format: String(localized: "现有分类：%@", table: "Documents"), category)))
                        .tag(category)
                    }
                } label: {
                    Text("导入到现有分类", tableName: "Documents")
                }
                } else {
                    Text("没有现有分类，本次新文件将不归类。", tableName: "Documents")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                Text(verbatim: group.title).textCase(nil)
            }
        }
    }
}
