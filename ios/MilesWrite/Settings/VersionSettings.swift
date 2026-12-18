import SwiftUI

@MainActor
private final class UpdateNotice: ObservableObject {
    struct Snapshot: Codable {
        let identity: String, version: String, releaseCheckedAt: Date, verified: ReleaseNoticeFeed.VerifiedCount?
    }
    static let shared = UpdateNotice()
    let version: String, build: String
    private let source: String
    private let identity: String
    private let cache = "Goodnotebility.iOSUpdateNotice.v2", retry = "Goodnotebility.iOSUpdateNotice.retry"
    @Published private(set) var result: Snapshot?
    struct MainSnapshot: Codable {
        let identity: String, gap: ReleaseNoticeFeed.MainGap, checkedAt: Date
    }
    private var mainCheckedAt = Date.distantPast
    private var nextAutomaticMainAttempt = Date.distantPast
    private let mainCache = "Goodnotebility.iOSUpdateNotice.main.v1"
    @Published private(set) var mainGap: ReleaseNoticeFeed.MainGap?
    @Published private(set) var mainUnconfirmed = false
    @Published private(set) var checking = false
    @Published private(set) var issue: String?
    private var nextAttempt = Date.distantPast
    private var lastAttempt = -Double.infinity, lastManualAttempt = -Double.infinity

    private init() {
        let info = Bundle.main.infoDictionary ?? [:]
        version = info["CFBundleShortVersionString"] as? String ?? "—"
        build = info["CFBundleVersion"] as? String ?? "—"
        let candidate = info["GoodnotebilitySourceRevision"] as? String ?? ""
        source = ReleaseNoticeFeed.isSHA(candidate) ? candidate : ""
        identity = [version, build, source].joined(separator: "/")
        if let bytes = UserDefaults.standard.data(forKey: cache),
           let saved = try? JSONDecoder().decode(Snapshot.self, from: bytes), saved.identity == identity,
           ReleaseNoticeFeed.version(saved.version) != nil,
           saved.verified.map({ $0.provenance.isValid && $0.value >= 0 }) ?? true { result = saved }
        if !source.isEmpty, let bytes = UserDefaults.standard.data(forKey: mainCache),
           let saved = try? JSONDecoder().decode(MainSnapshot.self, from: bytes),
           saved.identity == identity, saved.gap.valid(for: source), saved.gap.verifiedAt <= saved.checkedAt, saved.checkedAt <= Date() {
            mainGap = saved.gap
            mainCheckedAt = saved.checkedAt
        }
        if let date = UserDefaults.standard.object(forKey: retry) as? Date {
            nextAttempt = min(date, Date().addingTimeInterval(86_400))
        }
    }
    func check(manual: Bool) async {
        guard !checking else { return }
        let now = Date()
        let releaseDue = manual || !(result.map { (0..<21_600).contains(now.timeIntervalSince($0.releaseCheckedAt)) && ($0.verified?.isFresh(at: now) ?? true) } ?? false)
        let mainDue = !source.isEmpty && (manual || (now >= nextAutomaticMainAttempt && !(0..<21_600).contains(now.timeIntervalSince(mainCheckedAt))))
        guard releaseDue || mainDue else { return }
        let uptime = ProcessInfo.processInfo.systemUptime
        let recent = manual ? lastManualAttempt : lastAttempt
        guard now >= nextAttempt, uptime - recent >= (manual ? 10 : 60) else {
            if now < nextAttempt {
                issue = "GitHub 暂时限制请求，请稍后刷新。"
                if mainDue { mainUnconfirmed = true }
            }
            return
        }
        checking = true
        issue = nil
        lastAttempt = uptime
        if manual { lastManualAttempt = uptime }
        defer {
            checking = false
            if Task.isCancelled {
                lastAttempt = -.infinity
                if manual { lastManualAttempt = -.infinity }
            }
        }
        let feed = ReleaseNoticeFeed.live()
        let knownRelease = releaseDue ? await checkRelease(feed, manual: manual) : nil
        guard mainDue, !Task.isCancelled else { return }
        guard Date() >= nextAttempt else { mainUnconfirmed = true; return }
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
            mainGap = gap
            mainUnconfirmed = false
            mainCheckedAt = Date()
            if let bytes = try? JSONEncoder().encode(MainSnapshot(identity: identity, gap: gap, checkedAt: mainCheckedAt)) { UserDefaults.standard.set(bytes, forKey: mainCache) }
        } catch ReleaseNoticeFeed.Failure.untrustedInstallation {
            // An explicit withdrawal or an attested different source is not a transient error.
            mainGap = nil
            mainCheckedAt = .distantPast
            mainUnconfirmed = true
            nextAutomaticMainAttempt = Date().addingTimeInterval(900)
            UserDefaults.standard.removeObject(forKey: mainCache)
        } catch ReleaseNoticeFeed.Failure.rateLimited(let date) {
            mainUnconfirmed = true
            rateLimited(until: date)
        } catch {
            if !Task.isCancelled {
                mainUnconfirmed = true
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
            if !source.isEmpty, let installed = ReleaseNoticeFeed.version(version), let published = ReleaseNoticeFeed.version(latest),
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
            if let bytes = try? JSONEncoder().encode(snapshot) { UserDefaults.standard.set(bytes, forKey: cache) }
        } catch ReleaseNoticeFeed.Failure.rateLimited(let date) { rateLimited(until: date) }
        catch { if !Task.isCancelled { issue = "暂时无法连接 GitHub；已有数据是上次成功检查的结果。" } }
        return checkedInstallRelease
    }
    private func rateLimited(until date: Date) {
        nextAttempt = date
        UserDefaults.standard.set(date, forKey: retry)
        issue = "GitHub 暂时限制请求，请稍后刷新。"
    }
    var hasSource: Bool { !source.isEmpty }
    var repositoryComparison: URL? {
        guard hasSource else { return nil }
        return URL(string: "\(ReleaseNoticeFeed.site)/compare/\(source)...main")
    }
    var explanation: String {
        if source.isEmpty { return "此安装包没有可核实的源提交，因此不推算 PR 数量。" }
        if let current = ReleaseNoticeFeed.version(version), let result, let latest = ReleaseNoticeFeed.version(result.version),
           latest.lexicographicallyPrecedes(current) { return "当前安装版本高于最新正式版，不比较正式版 PR 数量。" }
        return "只统计最新正式版包含、此安装包尚未包含的已合并 PR。"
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
            LabeledContent(settingText("最新正式版"), value: model.result?.version ?? "—")
            LabeledContent(settingText("正式版比此安装包多出的 PR"),
                           value: model.result?.verified?.value.formatted() ?? "—")
            Text(settingText(model.explanation)).font(.footnote).foregroundStyle(.secondary)
            Divider()
            LabeledContent(settingText("仅主分支包含的已合并 PR"),
                           value: model.mainGap?.rows.count.formatted() ?? settingText("尚未核实"))
            if let gap = model.mainGap {
                Text(settingText(gap.relation == .diverged
                    ? "此安装包和主分支各有独立提交。这里只列主分支独有的 PR，不代表有新版本可安装。"
                    : "这些 PR 已合入主分支，但不一定已发布为可安装的更新。"))
                    .font(.footnote).foregroundStyle(.secondary)
                LabeledContent(settingText("主分支上次核实")) {
                    Text(gap.verifiedAt.formatted(date: .abbreviated, time: .shortened))
                }.font(.footnote).foregroundStyle(.secondary)
                if !gap.rows.isEmpty {
                    Button(settingText("查看这些 PR")) { showingPRs = true }.frame(minHeight: 44)
                }
            }
            if model.mainUnconfirmed {
                Text(settingText(model.mainGap == nil ? "暂时无法核实主分支差异，不显示估算值。" : "主分支本次未能核实，显示的是上次结果。"))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if model.mainGap == nil || model.mainUnconfirmed, let url = model.repositoryComparison {
                Link(settingText("在 GitHub 查看主分支差异"), destination: url).frame(minHeight: 44)
            }
            if let issue = model.issue { Text(settingText(issue)).font(.footnote).foregroundStyle(.secondary) }
            if let saved = model.result {
                LabeledContent(settingText("版本上次检查")) {
                    Text(saved.releaseCheckedAt.formatted(date: .abbreviated, time: .shortened))
                }.font(.footnote).foregroundStyle(.secondary)
                if let count = saved.verified {
                    LabeledContent(settingText("正式版 PR 上次核实")) {
                        Text(count.verifiedAt.formatted(date: .abbreviated, time: .shortened))
                    }.font(.footnote).foregroundStyle(.secondary)
                }
            }
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack { controls }
                VStack(alignment: .leading) { controls }
            }
        }.task { await model.check(manual: false) }
        .sheet(isPresented: $showingPRs) {
            NavigationStack {
                List(model.mainGap?.rows ?? []) { row in
                    if let url = URL(string: "\(ReleaseNoticeFeed.site)/pull/\(row.number)") {
                        Link(destination: url) { Text(verbatim: "#\(row.number) · \(row.title)") }
                    }
                }
                .navigationTitle(settingText("主分支 PR 明细"))
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button(settingText("完成")) { showingPRs = false } }
                }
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
        if let latest = model.result?.version,
           let url = URL(string: "\(ReleaseNoticeFeed.site)/releases/tag/ios-v\(latest)") {
            Link(settingText("在 GitHub 查看发布说明"), destination: url).frame(minHeight: 44)
        }
    }
}
