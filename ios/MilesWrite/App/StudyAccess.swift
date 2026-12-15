import AppIntents
import CoreSpotlight
import SwiftUI
import UniformTypeIdentifiers
import WidgetKit

@MainActor
final class StudyAccess: ObservableObject {
    static let shared = StudyAccess()
    static let domain = "bar.miles.MilesWrite.recent"
    static let handoff = "bar.miles.MilesWrite.continue"
    static let group = "group.bar.miles.MilesWrite"
    enum Action {
        case create(String), search(String), open(UUID), resume(String, CGPoint), library, openCurrent, questions
    }
    struct Request: Identifiable {
        let id = UUID()
        let action: Action
    }
    @Published var request: Request?
    @Published var ready = false
    private var indexing: Task<Void, Never>?

    func send(_ action: Action) { request = Request(action: action) }

    struct Item: Codable, Equatable {
        let id: UUID
        let title: String
    }

    func update(_ books: [Item], spotlight: Bool, widget: Bool) {
        if let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.group) {
            let file = root.appending(path: "Recent.json")
            if widget, !books.isEmpty {
                do {
                    let data = try JSONEncoder().encode(Array(books.prefix(3)))
                    try data.write(to: file, options: [.atomic, .completeFileProtection])
                } catch { try? FileManager.default.removeItem(at: file) }
            } else { try? FileManager.default.removeItem(at: file) }
            WidgetCenter.shared.reloadTimelines(ofKind: "StudyWidget")
        }
        // Delete the previous workspace before exposing another account's titles.
        let previous = indexing
        previous?.cancel()
        indexing = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            let index = CSSearchableIndex.default()
            do {
                try await index.deleteSearchableItems(withDomainIdentifiers: [Self.domain])
                guard spotlight, !books.isEmpty, !Task.isCancelled else { return }
                let records = books.map { book in
                    let attributes = CSSearchableItemAttributeSet(contentType: UTType.data)
                    attributes.title = book.title
                    attributes.keywords = book.title.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                        .prefix(12).map(String.init)
                    return CSSearchableItem(uniqueIdentifier: book.id.uuidString, domainIdentifier: Self.domain,
                                            attributeSet: attributes)
                }
                try await index.indexSearchableItems(records)
            } catch { return }
        }
    }
}

struct NewStudyBoard: AppIntent {
    static var title: LocalizedStringResource = "新建画板"
    static var openAppWhenRun: Bool { true }
    @Parameter(title: "画板名称") var name: String?
    @MainActor func perform() async throws -> some IntentResult {
        StudyAccess.shared.send(.create(String((name ?? "").prefix(100))))
        return .result()
    }
}

struct FindStudyBoard: AppIntent {
    static var title: LocalizedStringResource = "搜索画板"
    static var openAppWhenRun: Bool { true }
    @Parameter(title: "关键词") var keyword: String?
    @MainActor func perform() async throws -> some IntentResult {
        StudyAccess.shared.send(.search(String((keyword ?? "").prefix(96))))
        return .result()
    }
}

struct OpenStudyBoard: AppIntent {
    static var title: LocalizedStringResource = "打开最近画板"
    static var openAppWhenRun: Bool { true }
    @MainActor func perform() async throws -> some IntentResult {
        StudyAccess.shared.send(.openCurrent)
        return .result()
    }
}

struct ReviewStudyQuestions: AppIntent {
    static var title: LocalizedStringResource = "打开题目本"
    static var openAppWhenRun: Bool { true }
    @MainActor func perform() async throws -> some IntentResult {
        StudyAccess.shared.send(.questions)
        return .result()
    }
}

struct StudyShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ReviewStudyQuestions(), phrases: ["在\(.applicationName)复习题目"], shortTitle: "打开题目本", systemImageName: "rectangle.stack")
        AppShortcut(intent: NewStudyBoard(), phrases: ["在\(.applicationName)新建画板"], shortTitle: "新建画板", systemImageName: "square.and.pencil")
        AppShortcut(intent: FindStudyBoard(), phrases: ["在\(.applicationName)搜索画板"], shortTitle: "搜索画板", systemImageName: "magnifyingglass")
        AppShortcut(intent: OpenStudyBoard(), phrases: ["用\(.applicationName)继续书写"], shortTitle: "继续书写", systemImageName: "book.closed")
    }
}

struct SystemPreferences: View {
    @AppStorage("studySpotlight") private var spotlight = false
    @AppStorage("studyRecent") private var recent = false
    @AppStorage("studyHandoff") private var handoff = false
    var body: some View {
        Toggle("在 Spotlight 搜索画板标题", isOn: $spotlight)
        Toggle("小组件显示最近画板标题", isOn: $recent)
        if recent && FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: StudyAccess.group) == nil {
            Text("当前签名未启用共享容器，小组件只能打开画板库。").font(.footnote).foregroundStyle(.secondary)
        }
        Toggle("接力打开已同步的画板", isOn: $handoff)
        Text("接力只传递画板标识和查看位置。两台设备需先同步同一画板。")
            .font(.footnote).foregroundStyle(.secondary)
    }
}

struct StudyIndexing: ViewModifier {
    @ObservedObject var library: Library
    @ObservedObject var account: CloudAccount
    @ObservedObject var access = StudyAccess.shared
    @AppStorage("studySpotlight") private var spotlight = false
    @AppStorage("studyRecent") private var recent = false
    private struct StateKey: Equatable {
        let titles: [StudyAccess.Item]
        let spotlight: Bool
        let widget: Bool
    }
    func body(content: Content) -> some View {
        let enabled = access.ready && !account.workspaceLocked && (spotlight || recent)
        let books = enabled ? library.books.filter { !$0.archived }.map {
            StudyAccess.Item(id: $0.id, title: $0.name)
        } : []
        let key = StateKey(titles: books, spotlight: spotlight, widget: recent)
        content.onChange(of: key, initial: true) { _, value in
            access.update(value.titles, spotlight: value.spotlight, widget: value.widget)
        }
    }
}

extension WritingDesk {
    func systemActions<Content: View>(_ content: Content, busy: Bool) -> some View {
        content
            .onContinueUserActivity(CSSearchableItemActionType) { activity in
                guard spotlightTitles, let value = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
                      let id = UUID(uuidString: value) else { return }
                access.send(.open(id))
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
            .task(id: access.ready && !busy && !board.voice.locked && board.canLeaveAfterLoad ? access.request?.id : nil) {
                guard access.ready, !busy, !board.voice.locked, board.canLeaveAfterLoad, let request = access.request,
                      !Task.isCancelled, library.current.id == book.id, !account.workspaceLocked else { return }
                access.request = nil
                route(request.action)
            }
    }

    private func route(_ action: StudyAccess.Action) {
        guard saveCurrent() else { return }
        switch action {
        case .create(let title):
            perform { try library.create(Board(), title: title); showLibrary = false }
        case .search(let text):
            shortcutQuery = text
            showLibrary = false
            panel = .search
        case .library: showLibrary = true
        case .questions:
            showLibrary = false
            questionSeed = nil
            showQuestions = true
        case .openCurrent: showLibrary = false
        case .open(let id):
            guard let match = library.books.first(where: { !$0.archived && $0.id == id }) else {
                library.problem = String(localized: "当前空间中找不到此画板。")
                return
            }
            perform { try library.open(match); showLibrary = false }
        case let .resume(remote, point):
            guard useHandoff, let match = library.books.first(where: { !$0.archived && account.handoffKey($0.id) == remote }) else {
                library.problem = String(localized: "请先在这台设备同步对应画板。")
                return
            }
            openResult(match, Destination(point: point, block: nil, page: nil))
        }
    }
}
