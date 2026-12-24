import Observation
import SwiftUI

/// A previously presented row must not become authority in a new account session.
struct TutorHistoryTicket: Identifiable {
    struct Scope: Equatable {
        let generation: UInt64
        let workspace: String
        let book: UUID
        let board: String
    }
    let id = UUID()
    let scope: Scope
    let displayed: Set<UUID>

    func permits(_ conversation: UUID, in active: Scope?) -> Bool {
        active == scope && displayed.contains(conversation)
    }
}

/// Keep the current conversation available in memory if saving a new answer fails.
/// Destructive edits, in contrast, take effect only after a successful write.
@MainActor @Observable
final class TutorConversations {
    private(set) var current = TutorThread()
    private(set) var history: [TutorThread] = []
    var ticket: TutorHistoryTicket?
    @ObservationIgnored private var exportedFile: URL?

    func restore(_ boardID: String) throws {
        history = []
        current = TutorThread()
        history = try TutorThread.load(boardID)
        if let first = history.first { current = first }
    }

    func freezeOrdinary(_ draft: TutorInput, plan: TutorSendPlan, source: TutorInput.FirstQuestionSource?) -> TutorInput {
        var outgoing = draft.withoutWebSearch().frozenForRetry(plan)
        if history.isEmpty, current.turns.isEmpty, current.id == plan.identity.thread,
           !plan.pinned, plan.selection == nil, case .ordinary = plan.mode {
            outgoing.firstQuestionSource = source
        }
        return outgoing
    }

    func restoreFirstQuestion(_ retry: TutorInput?, identity: (UUID) -> TutorSendPlan.Identity) {
        guard history.isEmpty, current.turns.isEmpty, let retry, retry.firstQuestionSource != nil,
              let owner = retry.frozenPlan?.identity, identity(owner.thread) == owner else { return }
        current = TutorThread(id: owner.thread)
    }

    func select(_ item: TutorThread) {
        current = item
    }

    func append(_ turn: TutorTurn, boardID: String) throws {
        current.turns.append(turn)
        current.updated = Date()
        try saveCurrent(boardID)
    }

    func updateNotes(_ value: TutorThread, boardID: String) throws {
        guard value.id == current.id else { throw CloudFailure.identity }
        current = value
        try saveCurrent(boardID)
    }

    private func saveCurrent(_ boardID: String) throws {
        history.removeAll { $0.id == current.id }
        history.insert(current, at: 0)
        try TutorThread.persist(history, boardID: boardID)
    }

    func present(in scope: TutorHistoryTicket.Scope) {
        ticket = TutorHistoryTicket(scope: scope, displayed: Set(history.map(\.id)).union([current.id]))
    }

    func accepts(_ original: TutorHistoryTicket, in active: TutorHistoryTicket.Scope?) -> Bool {
        ticket?.id == original.id && original.scope == active
    }

    func dismissIfStale(in active: TutorHistoryTicket.Scope?) {
        guard let ticket, ticket.scope != active else { return }
        dismiss()
    }

    func dismiss() {
        ticket = nil
        clearExport()
    }

    func clearExport() {
        if let url = exportedFile { try? FileManager.default.removeItem(at: url) }
        exportedFile = nil
    }

    func export(_ id: UUID, using original: TutorHistoryTicket, in active: TutorHistoryTicket.Scope?) throws -> URL {
        guard ticket?.id == original.id, original.permits(id, in: active),
              let item = id == current.id ? current : history.first(where: { $0.id == id }),
              !item.turns.isEmpty else { throw CloudFailure.identity }
        clearExport()
        let url = try item.export()
        exportedFile = url
        return url
    }

    func replace(_ next: [TutorThread], using original: TutorHistoryTicket, in active: TutorHistoryTicket.Scope?) throws {
        guard accepts(original, in: active) else { throw CloudFailure.identity }
        try TutorThread.persist(next, boardID: original.scope.board)
        history = next
    }
}

struct TutorHistory: View {
    let conversations: TutorConversations
    let ticket: TutorHistoryTicket
    let activeScope: @MainActor () -> TutorHistoryTicket.Scope?
    let choose: @MainActor (TutorThread) -> Void

    private var threads: [TutorThread] { conversations.history }
    private var current: TutorThread { conversations.current }
    private var selected: UUID { current.id }
    @State private var share: TutorShare?
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var renaming: TutorThread?
    @State private var deleting: TutorThread?
    @State private var title = ""
    @State private var error = ""

    var body: some View {
        NavigationStack {
            List {
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
                if !current.turns.isEmpty && !threads.contains(where: { $0.id == current.id }) {
                    Button("导出当前对话", systemImage: "square.and.arrow.up") { shareConversation(current.id) }
                }
                ForEach(threads.filter { $0.matches(search) }) { item in
                    HStack {
                        Button {
                            guard conversations.accepts(ticket, in: activeScope()) else { return }
                            choose(item)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    if selected == item.id {
                                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                                    }
                                    Text(item.title).font(.headline).lineLimit(2)
                                }
                                Text(item.turns.last?.answer ?? "").lineLimit(2)
                                    .font(.subheadline).foregroundStyle(.secondary)
                                if let date = item.updated {
                                    Text(date, format: .dateTime.year().month().day().hour().minute())
                                        .font(.caption).foregroundStyle(.tertiary)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Menu {
                            Button("导出对话", systemImage: "square.and.arrow.up") { shareConversation(item.id) }
                                .disabled(item.turns.isEmpty)
                            Button("重命名", systemImage: "pencil") {
                                title = item.title
                                renaming = item
                            }
                            Button("删除对话", systemImage: "trash", role: .destructive) { deleting = item }
                        } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }
                        .accessibilityLabel("更多")
                    }
                    .swipeActions {
                        Button("删除对话", role: .destructive) { deleting = item }
                    }
                }
            }
            .overlay {
                if threads.isEmpty && current.turns.isEmpty && error.isEmpty {
                    ContentUnavailableView("暂无对话", systemImage: "bubble.left.and.bubble.right")
                } else if !threads.isEmpty && !threads.contains(where: { $0.matches(search) }) && error.isEmpty {
                    ContentUnavailableView.search(text: search)
                }
            }
            .sheet(item: $share) { item in TutorShareSheet(url: item.url) }
            .searchable(text: $search, prompt: "搜索提问、回答或资料")
            .navigationTitle("历史对话").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .alert("重命名", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("对话名称", text: $title)
                Button("取消", role: .cancel) {}
                Button("保存") {
                    guard let item = renaming, let index = threads.firstIndex(where: { $0.id == item.id }) else { return }
                    var next = threads
                    next[index].customTitle = title.tutorTrim.tutorLimit(80)
                    if persist(next), selected == item.id { choose(next[index]) }
                }.disabled(title.tutorTrim.isEmpty)
            }
            .confirmationDialog("删除这段对话？", isPresented: Binding(get: { deleting != nil },
                set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { item in
                Button("删除对话", role: .destructive) {
                    if persist(threads.filter { $0.id != item.id }), selected == item.id { choose(TutorThread()) }
                }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private func shareConversation(_ id: UUID) {
        do { share = TutorShare(url: try conversations.export(id, using: ticket, in: activeScope())) }
        catch { self.error = error.localizedDescription }
    }

    private func persist(_ next: [TutorThread]) -> Bool {
        do {
            try conversations.replace(next, using: ticket, in: activeScope())
            error = ""
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }
}
