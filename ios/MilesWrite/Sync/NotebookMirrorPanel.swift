import CloudKit
import SwiftUI

@MainActor
private final class MirrorVisit: ObservableObject {
    @Published var connected = false
    @Published var busy = false
    @Published var heads: [MirrorHead] = []
    @Published var staged: (head: MirrorHead, board: Board)?
    @Published var message: LocalizedStringKey?
    private var scope: MirrorScope?
    private var nonce = UUID()
    private var job: Task<Void, Never>?
    private let mirror = NotebookMirror()

    func close() {
        nonce = UUID()
        job?.cancel()
        job = nil
        scope = nil
        connected = false
        busy = false
        heads = []
        staged = nil
        message = nil
    }

    enum Action: Sendable { case connect, refresh, publish(Notebook), receive(MirrorHead), accept }

    func run(_ action: Action, account: CloudAccount, library: Library) {
        guard !busy, account.inAccountWorkspace, !account.isAdmin, !library.workspace.isEmpty else { return }
        let tag = nonce, workspace = library.workspace, generation = account.generation
        let lease: NotebookMirror.Lease = { [weak self, weak account, weak library] in
            try Task.checkCancellation()
            guard let self, let account, let library, self.nonce == tag, account.generation == generation,
                  account.inAccountWorkspace, !account.isAdmin, library.workspace == workspace else {
                throw CancellationError()
            }
            if case .publish(let book) = action {
                guard library.current.id == book.id, !library.current.archived,
                      library.current.name == book.name else { throw CancellationError() }
            }
        }
        busy = true
        message = nil
        job = Task {
            defer { if self.nonce == tag { self.busy = false; self.job = nil } }
            do {
                try lease()
                switch action {
                case .connect:
                    let checked = try await mirror.open(workspace: workspace, lease: lease)
                    try lease()
                    scope = checked
                    connected = true
                case .refresh:
                    guard let scope, connected else { throw CancellationError() }
                    heads = []; staged = nil
                    let result = try await mirror.list(scope, lease: lease)
                    try lease()
                    heads = result
                    if result.isEmpty { message = "还没有设备发布过笔记。" }
                case .publish(let book):
                    guard let scope, connected else { throw CancellationError() }
                    try await mirror.publish(book, scope: scope, lease: lease)
                    try lease()
                    message = "已确认当前笔记的已保存版本。"
                case .receive(let head):
                    guard let scope, connected, heads.contains(head) else { throw CancellationError() }
                    staged = nil
                    let board = try await mirror.stage(head, scope: scope, lease: lease)
                    try lease()
                    staged = (head, board)
                case .accept:
                    guard let scope, connected, let copy = staged else { throw CancellationError() }
                    try await mirror.confirm(copy.head, scope: scope, lease: lease)
                    try lease()
                    let suffix = String(localized: "（设备间副本）", table: "Backup")
                    try library.appendRemote(copy.board, title: String(copy.head.name.prefix(100 - suffix.count)) + suffix)
                    staged = nil
                    message = "已添加为新笔记，原笔记没有改变。"
                }
            } catch {
                guard nonce == tag else { return }
                staged = nil
                heads = []
                if error is CancellationError { close(); return }
                if error as? MirrorFailure == .conflict || (error as? CKError)?.code == .serverRecordChanged {
                    message = "云端版本已改变或被移除。未覆盖任何笔记，请重新查看。"
                } else if error as? MirrorFailure == .tooLarge {
                    message = "超过本次设备间传送的容量限制。"
                } else {
                    close()
                    message = "未能确认当前账户或传送结果。请检查 iCloud 后重新连接。"
                }
            }
        }
    }
}

struct NotebookMirrorPanel: View {
    @ObservedObject var account: CloudAccount
    @ObservedObject var library: Library
    @Environment(\.scenePhase) private var phase
    @StateObject private var visit = MirrorVisit()

    var body: some View {
        SettingsCard {
            Text("设备间传送", tableName: "Backup").font(.headline)
            if visit.connected {
                Text("仅传送你点选的已保存笔记（最多 32 MB）。不会自动合并或覆盖笔记。", tableName: "Backup")
                    .font(.footnote).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 12) {
                    Button {
                        visit.run(.publish(library.current), account: account, library: library)
                    } label: {
                        VStack(alignment: .leading) {
                            Label("发布当前笔记的最新版本", systemImage: "icloud.and.arrow.up")
                            Text(verbatim: library.current.name).font(.caption)
                        }
                    }
                    Button("查看其他设备发布的笔记", systemImage: "icloud.and.arrow.down") {
                        visit.run(.refresh, account: account, library: library)
                    }
                    ForEach(visit.heads) { item in
                        Button { visit.run(.receive(item), account: account, library: library) } label: {
                            VStack(alignment: .leading) {
                                Text(verbatim: item.name).lineLimit(2)
                                Text(item.date, format: .dateTime.year().month().day().hour().minute()).font(.caption)
                            }
                        }
                    }
                    if let staged = visit.staged {
                        Divider()
                        LabeledContent("待接收的原笔记") { Text(verbatim: staged.head.name) }
                        LabeledContent("原笔记编号") { Text(verbatim: String(staged.head.id.uuidString.prefix(8))) }
                        Button("添加为独立副本", systemImage: "doc.on.doc") {
                            visit.run(.accept, account: account, library: library)
                        }
                        Button("取消") { visit.staged = nil }
                    }
                }.disabled(visit.busy)
                Button("断开本次连接") { visit.close() }
            } else {
                Text("本次连接仅访问此工作空间的私人 iCloud。连接本身不会上传笔记，离开页面即断开。", tableName: "Backup")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("连接本次设备间传送", systemImage: "icloud") {
                    visit.run(.connect, account: account, library: library)
                }.disabled(visit.busy)
            }
            if visit.busy { ProgressView() }
            if let message = visit.message { Text(message).font(.footnote).foregroundStyle(.secondary) }
        }
        .privacySensitive()
        .onDisappear { visit.close() }
        .onChange(of: phase) { _, next in if next != .active { visit.close() } }
        .onReceive(NotificationCenter.default.publisher(for: .CKAccountChanged).receive(on: RunLoop.main)) { _ in visit.close() }
    }
}
