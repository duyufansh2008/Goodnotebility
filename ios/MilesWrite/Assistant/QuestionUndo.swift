import SwiftUI

extension QuestionReviewAccess {
    @MainActor static func forQuestion(library: Library, account: CloudAccount, scope: String,
                                       generation: UInt64) -> QuestionReviewAccess {
        let currentLibrary = library
        let currentAccount = account
        return QuestionReviewAccess { [weak currentLibrary, weak currentAccount] in
            guard let library = currentLibrary, let account = currentAccount,
                  account.generation == generation, library.workspace == scope,
                  library.workspaceIsReadable, !account.workspaceLocked, UIApplication.shared.isProtectedDataAvailable else { return false }
            if scope.isEmpty { return account.subject.isEmpty || account.visitingGuest }
            return account.inAccountWorkspace && scope == Library.key(account.subject)
        }
    }
}

@MainActor @Observable
final class QuestionUndo {
    private(set) var receipt: QuestionRemoval?
    private(set) var placement: QuestionLayout.Placement?
    private var pending: QuestionReviewAccess?

    func clear() {
        pending?.revoke()
        pending = nil
        receipt?.access.revoke()
        receipt = nil
        placement = nil
    }

    func remove(_ card: TutorMistake, using library: Library, account: CloudAccount, previews: Bool,
                review: QuestionReviewTicket?, placement: QuestionLayout.Placement? = nil) async throws -> [TutorMistake] {
        let workspace = library.workspace, generation = account.generation
        let access = QuestionReviewAccess.forQuestion(library: library, account: account, scope: workspace,
                                                       generation: generation)
        pending = access
        defer { if pending === access { pending = nil } }
        let (list, item) = try await TutorMistakeStore.shared.removeForUndo(workspace, generation: generation,
            card: card, previews: previews, access: access, review: review)
        guard await access.admitsCurrentOwner(), pending === access else { throw CancellationError() }
        receipt?.access.revoke()
        receipt = item
        self.placement = placement
        return list
    }
}

/// A single, screen-scoped action. It never participates in PencilKit undo.
struct QuestionUndoBar: ViewModifier {
    let state: QuestionUndo
    @Binding var busy: Bool
    @Binding var error: String?
    @ObservedObject var library: Library
    @ObservedObject var account: CloudAccount
    let visible: Bool
    let previews: Bool
    let restored: ([TutorMistake]) -> Void

    private func owns(_ item: QuestionRemoval) -> Bool {
        state.receipt === item && item.access.isAllowed && item.workspace == library.workspace && item.generation == account.generation
            && !account.workspaceLocked && library.workspaceIsReadable && UIApplication.shared.isProtectedDataAvailable
    }

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if let item = state.receipt, visible, owns(item) {
                Button {
                    guard !busy, owns(item) else { return }
                    busy = true
                    Task {
                        defer { busy = false }
                        guard owns(item) else { return }
                        do {
                            let cards = try await TutorMistakeStore.shared.undoRemoval(item, scope: library.workspace,
                                generation: account.generation, previews: previews)
                            guard owns(item) else { return }
                            restored(cards)
                            state.clear()
                        } catch {
                            if owns(item) { self.error = error.localizedDescription }
                        }
                    }
                } label: {
                    Label("撤销删除题目", systemImage: "arrow.uturn.backward")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.horizontal)
                        .contentShape(Rectangle())
                }
                .accessibilityValue(Text(verbatim: item.card.prompt.tutorLimit(100)))
                .accessibilityIdentifier("question-undo-delete")
                .disabled(busy)
                .background(.regularMaterial)
            }
        }
        .onDisappear { state.clear() }
        .onChange(of: account.generation) { _, _ in state.clear() }
        .onChange(of: library.workspace) { _, _ in state.clear() }
        .onChange(of: account.workspaceLocked) { _, locked in if locked { state.clear() } }
        .onChange(of: library.workspaceIsReadable) { _, readable in if !readable { state.clear() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            state.clear()
        }
    }
}
