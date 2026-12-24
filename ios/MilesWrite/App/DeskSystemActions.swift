import Combine
import SwiftUI
import CoreSpotlight
import VisionKit
import UniformTypeIdentifiers

extension WritingDesk {
    func systemActions<Content: View>(_ content: Content, busy: Bool) -> some View {
        content
            .overlay(alignment: .bottomLeading) {
                if let landing = access.spotlightLanding, !busy, !showLibrary, board.ready, searchUI.origin == nil,
                   library.current.id == book.id, access.request == nil,
                   landing.matches(book, workspace: library.workspace, canvas: library.canvasID, generation: account.generation,
                                   enabled: spotlightTitles, locked: account.workspaceLocked) {
                    spotlightLookup(landing)
                        .padding(.leading, 16).padding(.bottom, 96)
                }
            }
            .onChange(of: library.canvasID, initial: true) { _, canvas in
                if let landing = access.spotlightLanding, landing.canvas != canvas { access.clearLanding(landing.id) }
            }
            .onChange(of: account.generation) { _, _ in access.clearLanding() }
            .onChange(of: account.workspaceLocked) { _, locked in if locked { access.clearLanding() } }
            .onChange(of: spotlightTitles) { _, enabled in if !enabled { access.clearLanding() } }
            .onChange(of: showLibrary) { _, showing in if showing { access.clearLanding() } }
            .onChange(of: busy) { _, busy in if busy { access.clearLanding() } }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in access.clearLanding() }
            .onContinueUserActivity(CSSearchableItemActionType) { activity in
                guard spotlightTitles, !account.workspaceLocked,
                      let value = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
                      let link = StudyAccess.SpotlightLink(identifier: value) else { return }
                access.send(.spotlightItem(link))
            }
            .onContinueUserActivity(CSQueryContinuationActionType) { activity in
                guard spotlightTitles, !account.workspaceLocked,
                      let value = activity.userInfo?[CSSearchQueryString] as? String,
                      let text = StudyAccess.continuationText(value) else { return }
                // Free text from Spotlight has no owner token. Bind to the observed workspace;
                // never replay it in another workspace after sign-in / cold-start restoration.
                access.send(.spotlightSearch(text: text, workspace: library.workspace))
            }
            .onContinueUserActivity(StudyAccess.handoff) { activity in
                guard useHandoff, let info = activity.userInfo, let remote = info["board"] as? String,
                      let x = info["x"] as? Double, let y = info["y"] as? Double, abs(x) < 1e8, abs(y) < 1e8 else { return }
                access.send(.resume(remote, CGPoint(x: x, y: y)))
            }
            .userActivity(StudyAccess.handoff, isActive: useHandoff && !showLibrary && !account.workspaceLocked && account.inAccountWorkspace && board.ready && board.status == .saved) { activity in
                guard let key = account.handoffKey(book.id) else { activity.isEligibleForHandoff = false; return }
                let center = board.boardCenter
                activity.isEligibleForSearch = false
                activity.isEligibleForHandoff = true
                activity.userInfo = ["board": key, "x": Double(center.x), "y": Double(center.y)]
                activity.requiredUserInfoKeys = ["board", "x", "y"]
            }
            .task(id: systemRequestKey(busy: busy)) { await dispatchSystemRequest() }
    }

    private func spotlightLookup(_ landing: StudyAccess.SpotlightLanding) -> some View {
        HStack(spacing: 4) {
            Button {
                guard access.spotlightLanding?.id == landing.id, !editorBusy, !showLibrary, board.ready,
                      library.current.id == book.id,
                      landing.matches(book, workspace: library.workspace, canvas: library.canvasID, generation: account.generation,
                                      enabled: spotlightTitles, locked: account.workspaceLocked),
                      landing.link.resolve(in: library.books, workspace: library.workspace,
                                           enabled: spotlightTitles, locked: account.workspaceLocked)?.id == book.id
                else { access.clearLanding(landing.id); return }
                access.clearLanding(landing.id)
                searchUI.query = "" // An item selection carries no trustworthy search phrase.
                searchUI.resume = nil
                panel = .searchCurrentBook
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("已打开整本笔记", tableName: "Search").font(.caption).foregroundStyle(.secondary)
                    Label("在本笔记中查找", systemImage: "magnifyingglass")
                }.fixedSize(horizontal: false, vertical: true).frame(minHeight: 44)
            }.accessibilityIdentifier("spotlight-search-this-book")
            Button { access.clearLanding(landing.id) } label: {
                Image(systemName: "xmark").frame(minWidth: 44, minHeight: 44)
            }.accessibilityLabel("关闭").accessibilityIdentifier("spotlight-dismiss-lookup")
        }
        .buttonStyle(.bordered).padding(4)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private struct SystemRequestKey: Equatable {
        let id: UUID
        let workspace: String
        let canvas: String
        // Restart after a successful background save, not immediately after a
        // failed save (which could otherwise keep retrying a full disk).
        let saved: Bool
    }

    private func systemRequestKey(busy: Bool) -> SystemRequestKey? {
        let workspace = library.workspace
        let saved = board.status == .saved
        guard access.ready, !busy, board.issue == nil, library.problem == nil, !board.voice.locked,
              recordingDraftDeparture == nil,
              canLeaveDesk, library.current.id == book.id, let request = access.request,
              access.canDispatchRequest(id: request.id, workspace: workspace, boardSaved: saved) else { return nil }
        if case .questions = request.action, !canBeginQuestionPlaybackCover { return nil }
        return SystemRequestKey(id: request.id, workspace: workspace, canvas: library.canvasID, saved: saved)
    }

    @MainActor
    private func dispatchSystemRequest() async {
        guard let pending = systemRequestKey(busy: editorBusy) else { return }
        // The trace and PencilKit delegate both contribute to inkBusy. Do not
        // rely on either alone, or on a fixed settling deadline. Only wait while
        // there is a usable request; changing scenes cancels the task.
        while board.inkBusy {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            guard !Task.isCancelled, systemRequestKey(busy: editorBusy) == pending else { return }
        }
        guard !Task.isCancelled, systemRequestKey(busy: editorBusy) == pending else { return }
        access.dispatchRequest(id: pending.id, workspace: pending.workspace, boardSaved: pending.saved, save: {
            saveCurrent()
        }, route: route)
    }

    private func startSearch(_ text: String) {
        searchUI.resume = nil
        searchUI.query = text
        showLibrary = false
        panel = .search
    }

    private func route(_ action: StudyAccess.Action) {
        switch action {
        case .create(let title):
            perform { try library.create(.notebook(), title: title.isEmpty ? Board.noteTitle() : title); showLibrary = false }
        case .search(let text):
            startSearch(text)
        case let .spotlightSearch(text, workspace):
            guard spotlightTitles, !account.workspaceLocked, workspace == library.workspace else { return }
            startSearch(text)
        case .spotlightItem(let link):
            guard let match = link.resolve(in: library.books, workspace: library.workspace,
                                           enabled: spotlightTitles, locked: account.workspaceLocked) else { return }
            perform {
                try library.open(match)
                showLibrary = false
                access.rememberOpenedSpotlightItem(link, workspace: library.workspace, canvas: library.canvasID,
                                                   generation: account.generation)
            }
        case .scan:
            guard VNDocumentCameraViewController.isSupported else {
                library.problem = String(localized: "此设备不支持文档扫描", table: "Documents")
                return
            }
            showLibrary = false
            panel = .scanner
        case .library: showLibrary = true
        case .questions:
            guard beginQuestionPlaybackCover() else { return }
            showLibrary = false
            questionUI.seed = nil
            showQuestions = true
        case .openCurrent: showLibrary = false
        case .openShortcut(let handle):
            // A queued request can outlive a grant, an unlocked session or an
            // unarchived notebook. Resolve from this scene's current library.
            guard let match = NotebookShortcutAccess.shared.notebook(for: handle, library: library, account: account) else {
                library.problem = String(localized: "此快捷指令无法打开画板。请在当前空间重新选择已授权的画板。", table: "Library")
                return
            }
            perform { try library.open(match); showLibrary = false }
        case .open(let id):
            guard let match = library.books.first(where: { !$0.archived && $0.id == id }) else {
                library.problem = String(localized: "当前空间中找不到此画板。", table: "Library")
                return
            }
            perform { try library.open(match); showLibrary = false }
        case let .resume(remote, point):
            guard useHandoff, let match = library.books.first(where: { !$0.archived && account.handoffKey($0.id) == remote }) else {
                library.problem = String(localized: "请先在这台设备同步对应画板。", table: "Library")
                return
            }
            openResult(match, Destination(point: point, block: nil, page: nil))
        }
    }
}
