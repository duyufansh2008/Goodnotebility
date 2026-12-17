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
        if let date = UserDefaults.standard.object(forKey: retry) as? Date {
            nextAttempt = min(date, Date().addingTimeInterval(86_400))
        }
    }
    func check(manual: Bool) async {
        guard !checking else { return }
        let now = Date()
        if !manual, let saved = result, (0..<21_600).contains(now.timeIntervalSince(saved.releaseCheckedAt)),
           saved.verified?.isFresh(at: now) ?? true { return }
        let uptime = ProcessInfo.processInfo.systemUptime
        let recent = manual ? lastManualAttempt : lastAttempt
        guard now >= nextAttempt, uptime - recent >= (manual ? 10 : 60) else {
            issue = "刚检查过或 GitHub 暂时限制请求，请稍后刷新。"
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
            if Task.isCancelled { result = prior; return }
            // Report the version on a partial lookup, never a count for unknown provenance.
            // Reusing a verified count does not change its original verification time.
            let snapshot = Snapshot(identity: identity, version: latest, releaseCheckedAt: releaseCheckedAt, verified: verified)
            result = snapshot
            if let bytes = try? JSONEncoder().encode(snapshot) { UserDefaults.standard.set(bytes, forKey: cache) }
        } catch ReleaseNoticeFeed.Failure.rateLimited(let date) { rateLimited(until: date) }
        catch { if !Task.isCancelled { issue = "暂时无法连接 GitHub；已有数据是上次成功检查的结果。" } }
    }
    private func rateLimited(until date: Date) {
        nextAttempt = date
        UserDefaults.standard.set(date, forKey: retry)
        issue = "刚检查过或 GitHub 暂时限制请求，请稍后刷新。"
    }
    var explanation: String {
        if source.isEmpty { return "此安装包没有可核实的源提交，因此不推算 PR 数量。" }
        if let current = ReleaseNoticeFeed.version(version), let result, let latest = ReleaseNoticeFeed.version(result.version),
           latest.lexicographicallyPrecedes(current) { return "当前安装版本高于最新正式版，不比较 PR 数量。" }
        return "只统计最新正式版包含、此安装包尚未包含的已合并 PR。"
    }
}

@MainActor
struct VersionSettings: View {
    @ObservedObject private var model = UpdateNotice.shared

    var body: some View {
        SettingsCard("版本更新") {
            LabeledContent(settingText("当前版本"),
                           value: "\(model.version) (\(model.build))")
            LabeledContent(settingText("最新正式版"), value: model.result?.version ?? "—")
            LabeledContent(settingText("相差的已合并 PR"),
                           value: model.result?.verified?.value.formatted() ?? "—")
            Text(settingText(model.explanation)).font(.footnote).foregroundStyle(.secondary)
            if let issue = model.issue { Text(settingText(issue)).font(.footnote).foregroundStyle(.secondary) }
            if let saved = model.result {
                LabeledContent(settingText("版本上次检查")) {
                    Text(saved.releaseCheckedAt.formatted(date: .abbreviated, time: .shortened))
                }.font(.footnote).foregroundStyle(.secondary)
                if let count = saved.verified {
                    LabeledContent(settingText("PR 上次核实")) {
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
