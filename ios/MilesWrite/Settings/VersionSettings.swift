import SwiftUI

@MainActor
final class UpdateNotice: ObservableObject {
    struct Snapshot: Codable {
        let identity: String, version: String, releaseCheckedAt: Date, verified: ReleaseNoticeFeed.VerifiedCount?
    }
    static let shared = UpdateNotice()
    let version: String, build: String
    private let source: String
    private let identity: String
    private let channel: ReleaseNoticeFeed.Channel
    private let defaults: UserDefaults
    private let makeFeed: () -> ReleaseNoticeFeed
    private let cache = "Goodnotebility.iOSUpdateNotice.v2", retry = "Goodnotebility.iOSUpdateNotice.retry"
    @Published private(set) var result: Snapshot?
    struct MainSnapshot: Codable {
        let identity: String, gap: ReleaseNoticeFeed.MainGap, checkedAt: Date
    }
    private var mainCheckedAt = Date.distantPast
    private var nextAutomaticMainAttempt = Date.distantPast
    private let mainCache = "Goodnotebility.iOSUpdateNotice.main.v1"
    @Published private(set) var mainGap: ReleaseNoticeFeed.MainGap?
    enum MainProblem { case rateLimit, partial, untrusted, unavailable }
    @Published private(set) var mainProblem: MainProblem?
    // A disk snapshot is historical, even when recent. Only a live foreground
    // verification of this exact generation can publish a current (including zero) count.
    @Published private(set) var mainEpoch: UInt64 = 0
    @Published private var liveMain: ReleaseNoticeFeed.LiveConfirmation?
    var currentCount: Int? { mainProblem == nil ? mainGap?.currentCount(with: liveMain, epoch: mainEpoch, at: Date()) : nil }
    var mainUnconfirmed: Bool { mainProblem != nil || (mainGap != nil && currentCount == nil) }
    private var details: [ReleaseNoticeFeed.DetailTicket: (Date, ReleaseNoticeFeed.Detail)] = [:]
    @Published private(set) var checking = false
    @Published private(set) var checkingMain = false
    @Published private(set) var issue: String?
    private var nextAttempt = Date.distantPast
    private var lastAttempt = -Double.infinity, lastManualAttempt = -Double.infinity

    init(info: [String: Any] = Bundle.main.infoDictionary ?? [:],
         defaults: UserDefaults = .standard, channel: ReleaseNoticeFeed.Channel = .installed,
         makeFeed: @escaping () -> ReleaseNoticeFeed = { ReleaseNoticeFeed.live() }) {
        self.defaults = defaults
        self.channel = channel
        self.makeFeed = makeFeed
        version = info["CFBundleShortVersionString"] as? String ?? "—"
        build = info["CFBundleVersion"] as? String ?? "—"
        let candidate = info["GoodnotebilitySourceRevision"] as? String ?? ""
        source = ReleaseNoticeFeed.isSHA(candidate) ? candidate : ""
        identity = [version, build, source].joined(separator: "/")
        if let bytes = defaults.data(forKey: cache),
           let saved = try? JSONDecoder().decode(Snapshot.self, from: bytes), saved.identity == identity,
           ReleaseNoticeFeed.version(saved.version) != nil, saved.releaseCheckedAt <= Date() {
            let verified = channel.canReadRepository
                ? saved.verified.flatMap { $0.provenance.isValid && $0.value >= 0 ? $0 : nil }
                : nil
            // An old release version can still explain the last check, but it cannot authorize
            // a private repository comparison or expose a cached PR count.
            result = Snapshot(identity: saved.identity, version: saved.version,
                              releaseCheckedAt: saved.releaseCheckedAt, verified: verified)
        }
        if channel.canReadRepository, !source.isEmpty, let bytes = defaults.data(forKey: mainCache),
           let saved = try? JSONDecoder().decode(MainSnapshot.self, from: bytes),
           saved.identity == identity, saved.gap.valid(for: source), saved.gap.verifiedAt <= saved.checkedAt, saved.checkedAt <= Date() {
            mainGap = saved.gap
            mainCheckedAt = saved.checkedAt
        }
        if channel.canCheckReleases, let date = defaults.object(forKey: retry) as? Date {
            nextAttempt = min(date, Date().addingTimeInterval(86_400))
        }
    }
    func check(manual: Bool, includeRelease: Bool = true) async {
        guard !checking else { return }
        let now = Date()
        let releaseDue = canCheckReleases && includeRelease
            && (manual || !(result.map { (0..<21_600).contains(now.timeIntervalSince($0.releaseCheckedAt)) && ($0.verified?.isFresh(at: now) ?? true) } ?? false))
        let mainDue = canCompareRepository
            && (manual || (now >= nextAutomaticMainAttempt && (liveMain == nil || !(0..<21_600).contains(now.timeIntervalSince(mainCheckedAt)))))
        guard releaseDue || mainDue else { return }
        let uptime = ProcessInfo.processInfo.systemUptime
        let recent = manual ? lastManualAttempt : lastAttempt
        guard now >= nextAttempt, uptime - recent >= (manual ? 10 : 60) else {
            if now < nextAttempt {
                issue = "GitHub 暂时限制请求，请稍后刷新。"
                if mainDue { mainProblem = .rateLimit }
            }
            return
        }
        if mainDue { liveMain = nil; mainProblem = nil }
        checking = true
        checkingMain = mainDue
        issue = nil
        lastAttempt = uptime
        if manual { lastManualAttempt = uptime }
        defer {
            checking = false
            checkingMain = false
            if Task.isCancelled {
                lastAttempt = -.infinity
                if manual { lastManualAttempt = -.infinity }
            }
        }
        let feed = makeFeed()
        let knownRelease = releaseDue ? await checkRelease(feed, manual: manual) : nil
        guard mainDue, !Task.isCancelled else { return }
        guard Date() >= nextAttempt else { mainProblem = .rateLimit; return }
        do {
            let head = try await feed.mainHead()
            let gap: ReleaseNoticeFeed.MainGap
            if let cached = mainGap, cached.head == head, cached.valid(for: source),
               (0..<86_400).contains(Date().timeIntervalSince(cached.verifiedAt)) {
                // A successful tip lookup confirms the same immutable comparison. Keep the
                // original verification time; do not make a historical PR list look newer.
                if cached.relation == .diverged || cached.relation == .behind {
                    try await feed.verifyDetached(source, version: version, knownRelease: knownRelease)
                }
                gap = cached
            } else {
                gap = try await feed.mainGap(from: source, version: version, to: head, knownRelease: knownRelease)
            }
            try Task.checkCancellation()
            mainEpoch &+= 1
            mainGap = gap
            details.removeAll(keepingCapacity: true)
            mainProblem = nil
            mainCheckedAt = Date()
            liveMain = .init(source: gap.source, head: gap.head, epoch: mainEpoch, checkedAt: mainCheckedAt)
            if let bytes = try? JSONEncoder().encode(MainSnapshot(identity: identity, gap: gap, checkedAt: mainCheckedAt)) { defaults.set(bytes, forKey: mainCache) }
        } catch ReleaseNoticeFeed.Failure.untrustedInstallation {
            // An explicit withdrawal or an attested different source is not a transient error.
            mainGap = nil
            mainEpoch &+= 1
            details.removeAll(keepingCapacity: true)
            mainCheckedAt = .distantPast
            mainProblem = .untrusted
            nextAutomaticMainAttempt = Date().addingTimeInterval(900)
            defaults.removeObject(forKey: mainCache)
        } catch ReleaseNoticeFeed.Failure.rateLimited(let date) {
            mainProblem = .rateLimit
            rateLimited(until: date)
        } catch ReleaseNoticeFeed.Failure.incomplete {
            mainProblem = .partial
            nextAutomaticMainAttempt = Date().addingTimeInterval(900)
        } catch {
            if !Task.isCancelled {
                mainProblem = .unavailable
                nextAutomaticMainAttempt = Date().addingTimeInterval(900)
            }
        }
    }
    private func checkRelease(_ feed: ReleaseNoticeFeed, manual: Bool) async -> ReleaseNoticeFeed.Provenance? {
        var checkedInstallRelease: ReleaseNoticeFeed.Provenance?
        do {
            let release = try await feed.latestRelease()
            try Task.checkCancellation()
            guard let latest = release.version else { throw ReleaseNoticeFeed.Failure.incomplete }
            let prior = result
            let releaseCheckedAt = Date()
            // Show the newly confirmed version immediately, before any paginated PR lookup.
            result = Snapshot(identity: identity, version: latest, releaseCheckedAt: releaseCheckedAt, verified: nil)
            var verified: ReleaseNoticeFeed.VerifiedCount?
            if canCompareRepository, let installed = ReleaseNoticeFeed.version(version), let published = ReleaseNoticeFeed.version(latest),
               !published.lexicographicallyPrecedes(installed) {
                do {
                    let provenance = try await feed.verifiedProvenance(for: release)
                    if latest == version { checkedInstallRelease = provenance }
                    if let cached = prior?.verified?.reusable(for: provenance, at: Date(), manual: manual) {
                        verified = cached
                    } else {
                        let value = try await feed.missingPRs(from: source, to: provenance)
                        verified = .init(provenance: provenance, value: value, verifiedAt: Date())
                    }
                }
                catch ReleaseNoticeFeed.Failure.rateLimited(let date) { rateLimited(until: date) }
                catch { if !Task.isCancelled { issue = "合并记录暂未核实，不显示估算值。" } }
            }
            if Task.isCancelled { result = prior; return nil }
            // Report the version on a partial lookup, never a count for unknown provenance.
            // Reusing a verified count does not change its original verification time.
            let snapshot = Snapshot(identity: identity, version: latest, releaseCheckedAt: releaseCheckedAt, verified: verified)
            result = snapshot
            if let bytes = try? JSONEncoder().encode(snapshot) { defaults.set(bytes, forKey: cache) }
        } catch ReleaseNoticeFeed.Failure.rateLimited(let date) { rateLimited(until: date) }
        catch {
            if !Task.isCancelled { issue = Self.releaseProblem(error) }
        }
        return checkedInstallRelease
    }
    private static func releaseProblem(_ error: Error) -> String {
        switch error {
        case ReleaseNoticeFeed.Failure.notFound, ReleaseNoticeFeed.Failure.unauthorized:
            return "无法访问更新来源，暂不能核实最新版本。"
        case let network as URLError where network.code == .notConnectedToInternet || network.code == .networkConnectionLost:
            return "当前没有网络连接，恢复联网后可再检查。"
        default:
            return "尚未核实"
        }
    }

    private func rateLimited(until date: Date) {
        nextAttempt = date
        defaults.set(date, forKey: retry)
        issue = "GitHub 暂时限制请求，请稍后刷新。"
    }
    func detail(for ticket: ReleaseNoticeFeed.DetailTicket, row: ReleaseNoticeFeed.Row) async throws -> ReleaseNoticeFeed.Detail {
        try Task.checkCancellation()
        guard canCompareRepository, ticket.number == row.number, ticket.mergeSHA == row.mergeSHA,
              mainGap?.accepts(ticket, epoch: mainEpoch) == true else { throw ReleaseNoticeFeed.Failure.incomplete }
        if let (date, detail) = details[ticket], (0..<900).contains(Date().timeIntervalSince(date)) { return detail }
        guard Date() >= nextAttempt else { throw ReleaseNoticeFeed.Failure.rateLimited(nextAttempt) }
        do {
            let value = try await makeFeed().detail(for: row)
            try Task.checkCancellation()
            guard mainGap?.accepts(ticket, epoch: mainEpoch) == true else { throw ReleaseNoticeFeed.Failure.incomplete }
            if details.count >= 12, let oldest = details.min(by: { $0.value.0 < $1.value.0 })?.key { details.removeValue(forKey: oldest) }
            details[ticket] = (Date(), value)
            return value
        } catch ReleaseNoticeFeed.Failure.rateLimited(let date) {
            rateLimited(until: date)
            throw ReleaseNoticeFeed.Failure.rateLimited(date)
        }
    }

    var mainProblemText: String? {
        switch mainProblem {
        case .rateLimit: return "GitHub 暂时限制请求，请稍后刷新。"
        case .untrusted: return "无法核实此安装包的来源，不显示差异数量。"
        case .partial: return "没有取得完整的比较记录，不显示新的数量。"
        case .unavailable: return "暂时无法核实主分支差异，不显示估算值。"
        case nil: return nil
        }
    }

    var hasSource: Bool { !source.isEmpty }
    var canCheckReleases: Bool { channel.canCheckReleases }
    var canCompareRepository: Bool { channel.canReadRepository && hasSource }
    var repositoryComparison: URL? {
        guard canCompareRepository else { return nil }
        return URL(string: "\(ReleaseNoticeFeed.site)/compare/\(source)...main")
    }
    var releaseNotesURL: URL? {
        guard channel.canReadRepository, let version = result?.version else { return nil }
        return URL(string: "\(ReleaseNoticeFeed.site)/releases/tag/ios-v\(version)")
    }
    var explanation: String {
        if source.isEmpty { return "此安装包没有可核实的源提交，因此不推算 PR 数量。" }
        if let current = ReleaseNoticeFeed.version(version), let result, let latest = ReleaseNoticeFeed.version(result.version),
           latest.lexicographicallyPrecedes(current) { return "当前安装版本高于最新正式版，不比较正式版 PR 数量。" }
        return "只统计最新正式版包含、此安装包尚未包含的已合并 PR。"
    }
}

/// Compares only a checked formal release with this installation; main-branch
/// commits and even a verified PR count are not evidence of an installable update.
enum InstalledReleaseComparison: String {
    case unknown = "尚未核实"
    case current = "与上次核实的正式版相同。"
    case available = "上次核实时有更新的正式版。"
    case ahead = "当前安装版本高于上次核实的正式版。"

    static func compare(installed: String, released: String?) -> Self {
        guard let released, let local = ReleaseNoticeFeed.version(installed),
              let remote = ReleaseNoticeFeed.version(released) else { return .unknown }
        if local == remote { return .current }
        return local.lexicographicallyPrecedes(remote) ? .available : .ahead
    }
}

@MainActor
struct VersionSettings: View {
    @ObservedObject private var model = UpdateNotice.shared
    @State private var showingPRs = false

    var body: some View {
        SettingsCard("版本更新") {
            LabeledContent(settingText("当前版本"),
                           value: "\(model.version) (\(model.build))")
            if model.canCheckReleases || model.result != nil {
                if let saved = model.result {
                    LabeledContent(settingText("版本上次检查")) {
                        VStack(alignment: .trailing, spacing: 3) {
                            Text(verbatim: saved.version).monospacedDigit()
                            Text(saved.releaseCheckedAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    Text(settingText(InstalledReleaseComparison.compare(installed: model.version, released: saved.version).rawValue))
                        .font(.subheadline)
                } else {
                    LabeledContent(settingText("最新正式版"), value: settingText("尚未核实"))
                }
            }
            if let issue = model.issue { Text(settingText(issue)).font(.footnote).foregroundStyle(.secondary) }
            if !model.canCheckReleases {
                Text(settingText("此安装渠道暂不支持联网检查更新。")).font(.footnote).foregroundStyle(.secondary)
            }
            if model.canCompareRepository {
                Divider()
                repositoryControls
            } else if model.canCheckReleases && !model.hasSource {
                Text(settingText(model.explanation)).font(.footnote).foregroundStyle(.secondary)
            }
            if model.canCheckReleases {
                Divider()
                ViewThatFits(in: .horizontal) {
                    HStack { controls }
                    VStack(alignment: .leading) { controls }
                }
            }
        }.task { await model.check(manual: false) }
        .sheet(isPresented: $showingPRs) {
            if model.canCompareRepository {
                if #available(iOS 18.0, *) { MainPRBrowser(model: model).presentationSizing(.page) }
                else { MainPRBrowser(model: model) }
            }
        }
    }
    @ViewBuilder private var repositoryControls: some View {
        Button { showingPRs = true } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    if let count = model.currentCount {
                        Text("落后 \(count) 个 PR", tableName: "Settings")
                            .font(.headline).monospacedDigit()
                        Text(settingText("与 main 主分支比较")).font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        Text(settingText("此版本缺少的 PR")).font(.headline)
                        Text(settingText(model.checkingMain ? "正在核实主分支差异" : (model.mainProblemText ?? "尚未核实当前差异")))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if model.checkingMain { ProgressView().accessibilityHidden(true) }
                Image(systemName: "chevron.forward").font(.footnote).accessibilityHidden(true)
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityIdentifier("open-main-pr-gap")
        DisclosureGroup(settingText("正式版比较详情")) {
            LabeledContent(settingText("正式版比此安装包多出的 PR"),
                           value: model.result?.verified?.value.formatted() ?? settingText("尚未核实"))
            Text(settingText(model.explanation)).font(.footnote).foregroundStyle(.secondary)
            if let count = model.result?.verified {
                LabeledContent(settingText("正式版 PR 上次核实")) {
                    Text(count.verifiedAt.formatted(date: .abbreviated, time: .shortened))
                }.font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
    @ViewBuilder private var controls: some View {
        Button {
            Task { await model.check(manual: true) }
        } label: {
            if model.checking { Label { Text(settingText("正在检查更新")) } icon: { ProgressView() } }
            else { Label(settingText("检查更新"), systemImage: "arrow.clockwise") }
        }
        .frame(minHeight: 44).disabled(model.checking).accessibilityIdentifier("check-for-updates")
        if let url = model.releaseNotesURL {
            Link(settingText("在 GitHub 查看发布说明"), destination: url).frame(minHeight: 44)
        }
    }
}

@MainActor
private struct MainPRBrowser: View {
    @ObservedObject var model: UpdateNotice
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var selection: Int?
    @State private var compactColumn: NavigationSplitViewColumn = .sidebar

    var body: some View {
        NavigationSplitView(preferredCompactColumn: $compactColumn) {
            List(selection: $selection) {
                Section {
                    LabeledContent(settingText("当前版本"), value: "\(model.version) (\(model.build))")
                    if let gap = model.mainGap {
                        LabeledContent(settingText("对比的主分支"), value: "main · \(gap.head.prefix(7))")
                        LabeledContent(settingText("主分支上次核实"), value: gap.verifiedAt.formatted(date: .abbreviated, time: .shortened))
                    }
                    if let notice { Text(settingText(notice)).font(.subheadline).foregroundStyle(.secondary) }
                    if model.checkingMain, model.mainGap != nil {
                        Label { Text(settingText("正在核实主分支差异")) } icon: { ProgressView() }
                    }
                    if model.mainUnconfirmed, model.mainGap != nil {
                        Label(settingText("显示上次核实的清单"), systemImage: "clock")
                            .font(.subheadline)
                    }
                } footer: {
                    Text(settingText("这些 PR 已合入主分支，但不一定已发布为可安装的更新。"))
                }
                if let gap = model.mainGap {
                    Section {
                        if gap.rows.isEmpty {
                            if model.currentCount == 0 {
                                Label(settingText("没有缺少的已合并 PR"), systemImage: "checkmark.circle")
                            } else { Text(settingText("尚未核实当前差异")).foregroundStyle(.secondary) }
                        } else {
                            ForEach(gap.rows) { row in
                                NavigationLink(value: row.number) {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(verbatim: row.displayTitle).font(.headline)
                                        Label {
                                            Text(verbatim: "#\(row.number) · \(settingText("已合并到 main"))")
                                        } icon: { Image(systemName: "arrow.triangle.merge").accessibilityHidden(true) }
                                            .font(.subheadline).foregroundStyle(.secondary)
                                    }.padding(.vertical, 4)
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .accessibilityElement(children: .combine)
                                }
                            }
                        }
                    } header: {
                        if let count = model.currentCount {
                            Text(verbatim: "\(settingText("本安装包未包含")) · \(count.formatted())")
                        } else { Text(settingText("上次核实的 PR")) }
                    }
                } else if model.checkingMain {
                    Label { Text(settingText("正在核实主分支差异")) } icon: { ProgressView() }
                }
                if (!model.hasSource || model.mainUnconfirmed || model.mainGap == nil), let url = model.repositoryComparison {
                    Link(settingText("在 GitHub 查看主分支差异"), destination: url)
                }
            }
            .listStyle(.insetGrouped)
            .navigationSplitViewColumnWidth(min: 250, ideal: 340, max: 430)
            .navigationTitle(settingText("此版本缺少的 PR"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(settingText("完成")) { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await model.check(manual: true, includeRelease: false) }
                    } label: { Label(settingText("刷新主分支差异"), systemImage: "arrow.clockwise") }
                    .disabled(!model.hasSource || model.checking)
                }
            }
        } detail: {
            if let selection, let gap = model.mainGap,
               let row = gap.rows.first(where: { $0.number == selection }),
               let ticket = gap.ticket(for: row, epoch: model.mainEpoch) {
                MainPRDetails(model: model, row: row, ticket: ticket).id(ticket)
            } else {
                ContentUnavailableView {
                    Label(settingText("PR 详情"), systemImage: "doc.text")
                } description: { Text(settingText("从清单中选择一项查看改动。")) }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await model.check(manual: false, includeRelease: false)
        }
        .onChange(of: model.mainGap?.head) { _, _ in
            if let selection, model.mainGap?.rows.contains(where: { $0.number == selection }) != true {
                self.selection = nil
                compactColumn = .sidebar
            }
        }
    }

    private var notice: String? {
        guard model.hasSource else { return "此安装包没有可核实的源提交，因此不推算 PR 数量。" }
        if let problem = model.mainProblemText { return problem }
        return model.mainGap == nil && !model.checkingMain ? "尚未核实" : nil
    }
}

@MainActor
private struct MainPRDetails: View {
    @ObservedObject var model: UpdateNotice
    let row: ReleaseNoticeFeed.Row, ticket: ReleaseNoticeFeed.DetailTicket
    @State private var state: Load = .loading
    @State private var attempt = 0

    private enum Load { case loading, loaded(ReleaseNoticeFeed.Detail), unavailable, limited(Date) }

    var body: some View {
        List {
            Section {
                Text(verbatim: displayedTitle).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Label(settingText("已合并到 main"), systemImage: "arrow.triangle.merge")
                if model.mainUnconfirmed { Label(settingText("显示上次核实的清单"), systemImage: "clock") }
                LabeledContent(settingText("本安装包"), value: settingText("未包含此 PR"))
            }
            switch state {
            case .loaded(let detail):
                Section {
                    if let author = detail.author { LabeledContent(settingText("作者"), value: "@\(author)") }
                    LabeledContent(settingText("合并时间"), value: detail.mergedAt.formatted(date: .abbreviated, time: .shortened))
                    if let files = detail.files { LabeledContent(settingText("更改的文件数"), value: files.formatted()) }
                }
                Section {
                    if detail.summary.isEmpty && !detail.shortened { Text(settingText("此 PR 没有填写说明。")).foregroundStyle(.secondary) }
                    else if !detail.summary.isEmpty { Text(verbatim: detail.summary).textSelection(.enabled) }
                    if detail.shortened { Text(settingText("说明较长，可在 GitHub 阅读全文。")).font(.footnote).foregroundStyle(.secondary) }
                } header: { Text(settingText("改动说明")) }
            case .loading:
                Label { Text(settingText("正在读取 PR 详情")) } icon: { ProgressView() }
            case .limited(let date):
                Section {
                    Text(settingText("GitHub 暂时限制请求，请稍后刷新。"))
                    LabeledContent(settingText("可重试时间"), value: date.formatted(date: .abbreviated, time: .shortened))
                    retry
                }
            case .unavailable:
                Section {
                    Text(settingText("暂时无法读取详细说明，已核实的合并状态不变。"))
                    retry
                }
            }
            if let url = URL(string: "\(ReleaseNoticeFeed.site)/pull/\(row.number)") {
                Link(destination: url) { Label(settingText("在 GitHub 查看 PR"), systemImage: "arrow.up.right.square") }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("#\(row.number)").navigationBarTitleDisplayMode(.inline)
        .task(id: attempt) {
            state = .loading
            do {
                let detail = try await model.detail(for: ticket, row: row)
                guard !Task.isCancelled else { return }
                state = .loaded(detail)
            } catch ReleaseNoticeFeed.Failure.rateLimited(let date) {
                if !Task.isCancelled { state = .limited(date) }
            } catch { if !Task.isCancelled { state = .unavailable } }
        }
    }

    private var displayedTitle: String {
        if case .loaded(let detail) = state { return detail.title }
        return row.title
    }

    private var retry: some View {
        Button(settingText("重新读取详情")) { attempt += 1 }
    }
}
