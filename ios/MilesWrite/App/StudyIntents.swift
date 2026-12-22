import AppIntents
import SwiftUI
import VisionKit

struct ScanStudyHandout: AppIntent {
    static var title: LocalizedStringResource { "扫描讲义到当前画板" }
    static var openAppWhenRun: Bool { true }
    @MainActor func perform() async throws -> some IntentResult {
        StudyAccess.shared.send(.scan)
        return .result()
    }
}

struct NewStudyBoard: AppIntent {
    static var title: LocalizedStringResource { "新建画板" }
    static var openAppWhenRun: Bool { true }
    @Parameter(title: "画板名称") var name: String?
    @MainActor func perform() async throws -> some IntentResult {
        StudyAccess.shared.send(.create(String((name ?? "").prefix(100))))
        return .result()
    }
}

struct FindStudyBoard: AppIntent {
    static var title: LocalizedStringResource { "搜索画板" }
    static var openAppWhenRun: Bool { true }
    @Parameter(title: "关键词") var keyword: String?
    @MainActor func perform() async throws -> some IntentResult {
        StudyAccess.shared.send(.search(String((keyword ?? "").prefix(96))))
        return .result()
    }
}

struct OpenStudyBoard: AppIntent {
    static var title: LocalizedStringResource { "打开最近画板" }
    static var openAppWhenRun: Bool { true }
    @MainActor func perform() async throws -> some IntentResult {
        StudyAccess.shared.send(.openCurrent)
        return .result()
    }
}

struct ReviewStudyQuestions: AppIntent {
    static var title: LocalizedStringResource { "打开题目本" }
    static var openAppWhenRun: Bool { true }
    @MainActor func perform() async throws -> some IntentResult {
        StudyAccess.shared.send(.questions)
        return .result()
    }
}

struct StudyShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ScanStudyHandout(), phrases: ["用\(.applicationName)扫描讲义"], shortTitle: "扫描讲义", systemImageName: "doc.viewfinder")
        AppShortcut(intent: ReviewStudyQuestions(), phrases: ["在\(.applicationName)复习题目"], shortTitle: "打开题目本", systemImageName: "rectangle.stack")
        AppShortcut(intent: NewStudyBoard(), phrases: ["在\(.applicationName)新建画板"], shortTitle: "新建画板", systemImageName: "square.and.pencil")
        AppShortcut(intent: FindStudyBoard(), phrases: ["在\(.applicationName)搜索画板"], shortTitle: "搜索画板", systemImageName: "magnifyingglass")
        AppShortcut(intent: OpenStudyBoard(), phrases: ["用\(.applicationName)继续书写"], shortTitle: "继续书写", systemImageName: "book.closed")
        AppShortcut(intent: OpenChosenStudyBoard(), phrases: ["在\(.applicationName)打开指定画板"], shortTitle: "打开指定画板", systemImageName: "book")
    }
}
