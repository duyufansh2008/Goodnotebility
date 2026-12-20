import Foundation

/// Only GitHub's public release/merge metadata. Never include user identity or notebook contents.
struct ReleaseNoticeFeed: Sendable {
    static let root = "https://api.github.com/repos/duyufansh2008/Goodnotebility"
    static let site = "https://github.com/duyufansh2008/Goodnotebility"
    struct Page { let data: Data; let more: Bool }
    typealias Fetch = @Sendable (_ path: String, _ accept: String) async throws -> Page
    static let repository = "duyufansh2008/Goodnotebility"
    let get: Fetch
    private let ledger = Ledger()
    init(get: @escaping Fetch) { self.get = get }
    static let json = "application/vnd.github+json"

    /// Access is a property of the distribution channel, not of its installed SHA
    /// or a version previously cached on the device. The current repository is private.
    enum Channel: Equatable, Sendable {
        case unavailable, publicReleases, publicRepository

        static let installed: Self = .unavailable
        var canCheckReleases: Bool { self != .unavailable }
        var canReadRepository: Bool { self == .publicRepository }
    }

    enum Failure: Error { case incomplete, notFound, unauthorized, untrustedInstallation, rateLimited(Date) }
    struct Provenance: Codable, Equatable {
        let releaseID: Int, revision: String, packageDigest: String
        var isValid: Bool { releaseID > 0 && ReleaseNoticeFeed.isSHA(revision) && ReleaseNoticeFeed.isPackageDigest(packageDigest) }
    }
    struct VerifiedCount: Codable {
        let provenance: Provenance
        let value: Int
        let verifiedAt: Date
        func isFresh(at now: Date) -> Bool { (0..<86_400).contains(now.timeIntervalSince(verifiedAt)) }
        func reusable(for current: Provenance, at now: Date, manual: Bool) -> Self? {
            !manual && provenance == current && isFresh(at: now) ? self : nil
        }
    }
    struct Release: Decodable {
        struct Account: Decodable {
            let id: Int, login: String
            var isActions: Bool { id == 41_898_282 && login == "github-actions[bot]" }
        }
        struct Asset: Decodable {
            let name: String, state: String, size: Int, browser_download_url: String
            let digest: String?, uploader: Account?
            func isUploaded(tag: String) -> Bool {
                state == "uploaded" && size > 0 &&
                    browser_download_url == "\(ReleaseNoticeFeed.site)/releases/download/\(tag)/\(name)"
            }
            func isPackage(tag: String) -> Bool {
                guard !name.isEmpty, name.utf8.count <= 160,
                      name.lowercased().hasSuffix(".ipa"), name.utf8.allSatisfy({
                          (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 46, 95].contains($0)
                      }) else { return false }
                return isUploaded(tag: tag)
            }
        }
        let id: Int, tag_name: String, draft: Bool, prerelease: Bool, assets: [Asset]
        let published_at: String?, body: String?, author: Account?
        var version: String? {
            guard !draft, !prerelease, published_at?.isEmpty == false, tag_name.hasPrefix("ios-v"),
                  assets.contains(where: { $0.isPackage(tag: tag_name) }) else { return nil }
            let v = String(tag_name.dropFirst(5))
            return ReleaseNoticeFeed.version(v) == nil ? nil : v
        }
        var workflowProvenance: Provenance? {
            // Production .github/workflows/ios.yml links two source files at the exact build SHA
            // in its final notes line, and publishes both the IPA and its checksum with Actions.
            // Current tag resolution is independently checked against this publication record.
            let prefix = "[更新日志](\(ReleaseNoticeFeed.site)/blob/"
            guard version != nil, author?.isActions == true,
                  let footer = body?.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isNewline).last,
                  footer.hasPrefix(prefix),
                  let package = assets.first(where: {
                      $0.name == "MilesWrite-unsigned.ipa" && $0.isPackage(tag: tag_name) && $0.uploader?.isActions == true
                  }), let digest = package.digest,
                  assets.contains(where: {
                      $0.name == "MilesWrite-unsigned.ipa.sha256" && $0.isUploaded(tag: tag_name) && $0.uploader?.isActions == true
                  }) else { return nil }
            let source = String(footer.dropFirst(prefix.count).prefix(40))
            let provenance = Provenance(releaseID: id, revision: source, packageDigest: digest)
            guard provenance.isValid,
                  footer == "\(prefix)\(source)/ios/CHANGELOG.md) · [兼容性与使用说明](\(ReleaseNoticeFeed.site)/blob/\(source)/ios/README.md)" else { return nil }
            return provenance
        }
    }
    struct Comparison: Decodable {
        struct Commit: Decodable { let sha: String }
        let status: String, ahead_by: Int, behind_by: Int, total_commits: Int, commits: [Commit], base_commit: Commit, merge_base_commit: Commit
    }
    struct Pull: Decodable, Sendable {
        struct Base: Decodable, Sendable {
            struct Repo: Decodable, Sendable { let full_name: String }
            let ref: String, repo: Repo
        }
        let number: Int, title: String, state: String, merged_at: Date?, merge_commit_sha: String?, base: Base
    }
    // Share the compact decoded inventory between the release and main comparators for one
    // refresh. Never persist API response bodies, user accounts or PR descriptions.
    private actor Ledger {
        var pulls: [Pull]?
        func save(_ value: [Pull]) { pulls = value }
    }
    struct Row: Codable, Identifiable, Sendable {
        let number: Int, title: String
        var mergeSHA: String? = nil // Older, already verified caches have no per-row SHA.
        var id: Int { number }
        // Repositories often append automation markers to a human title. Omit
        // only these exact trailing tokens from the list; details retain the title.
        var displayTitle: String {
            var name = title.trimmingCharacters(in: .whitespacesAndNewlines)
            while let marker = [" [skip ci]", " [skip ipa]"].first(where: { name.hasSuffix($0) }) {
                name.removeLast(marker.count)
                name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return name.isEmpty ? title : name
        }
    }
    struct Detail: Sendable {
        let title: String, author: String?, mergedAt: Date, summary: String, shortened: Bool, files: Int?
    }

    /// A detail request cannot add membership to a comparison. Its caller must already
    /// have a row from a pinned, complete main comparison. Build all URLs locally.
    func detail(for row: Row) async throws -> Detail {
        struct Payload: Decodable {
            struct User: Decodable { let login: String }
            let number: Int, title: String, state: String, merged: Bool, merged_at: Date, merge_commit_sha: String
            let base: Pull.Base, user: User?, body: String?, changed_files: Int?
        }
        guard row.number > 0 else { throw Failure.incomplete }
        let page = try await get("/pulls/\(row.number)", Self.json)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let pr = try decoder.decode(Payload.self, from: page.data)
        guard pr.number == row.number, !pr.title.isEmpty, pr.state == "closed", pr.merged,
              pr.base.ref == "main", pr.base.repo.full_name.lowercased() == Self.repository.lowercased(),
              Self.isSHA(pr.merge_commit_sha), row.mergeSHA.map({ $0 == pr.merge_commit_sha }) ?? true
        else { throw Failure.incomplete }
        let body = (pr.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // Only display plain text. No remote Markdown images, inline links or HTML.
        // A single extended grapheme can contain thousands of combining scalars.
        // Bound bytes as well as characters and never display a split final grapheme.
        let bytes = body.utf8
        var prefix = bytes.prefix(32_000)
        let byteLimited = prefix.endIndex != bytes.endIndex
        while String(bytes: prefix, encoding: .utf8) == nil { prefix = prefix.dropLast() }
        var bounded = String(decoding: prefix, as: UTF8.self)
        if byteLimited && !bounded.isEmpty { bounded.removeLast() }
        let excerpt = bounded.prefix(8_000)
        let login = pr.user?.login.trimmingCharacters(in: .whitespacesAndNewlines)
        return Detail(title: String(pr.title.prefix(512)), author: login.flatMap { $0.isEmpty ? nil : String($0.prefix(80)) },
                      mergedAt: pr.merged_at, summary: String(excerpt), shortened: byteLimited || excerpt.endIndex != bounded.endIndex,
                      files: pr.changed_files.flatMap { $0 >= 0 ? $0 : nil })
    }

    enum Relation: String, Codable { case identical, ahead, behind, diverged }
    struct MainGap: Codable {
        let source: String, head: String, relation: Relation, rows: [Row], verifiedAt: Date
        func ticket(for row: Row, epoch: UInt64) -> DetailTicket? {
            guard rows.contains(where: { $0.number == row.number && $0.mergeSHA == row.mergeSHA }) else { return nil }
            return DetailTicket(source: source, head: head, number: row.number, mergeSHA: row.mergeSHA, epoch: epoch)
        }
        func accepts(_ ticket: DetailTicket, epoch: UInt64) -> Bool {
            ticket.source == source && ticket.head == head && ticket.epoch == epoch &&
                rows.contains { $0.number == ticket.number && $0.mergeSHA == ticket.mergeSHA }
        }
        func currentCount(with receipt: LiveConfirmation?, epoch: UInt64, at now: Date) -> Int? {
            receipt?.confirms(self, epoch: epoch, at: now) == true ? rows.count : nil
        }

        func valid(for installed: String) -> Bool {
            source == installed && ReleaseNoticeFeed.isSHA(source) && ReleaseNoticeFeed.isSHA(head)
                && (source == head) == (relation == .identical)
                && rows.count <= 800 && Set(rows.map(\.number)).count == rows.count
                && rows.allSatisfy { $0.number > 0 && !$0.title.isEmpty && $0.title.count <= 200 && ($0.mergeSHA.map(ReleaseNoticeFeed.isSHA) ?? true) }
                && ((relation != .identical && relation != .behind) || rows.isEmpty)
        }
    }
    // nil mergeSHA is an older verified row, not a wildcard. A new inventory
    // invalidates even an in-flight reply for the same PR on the same GitHub tip.
    struct DetailTicket: Hashable, Sendable {
        let source: String, head: String, number: Int, mergeSHA: String?, epoch: UInt64
    }
    struct LiveConfirmation {
        let source: String, head: String, epoch: UInt64, checkedAt: Date
        func confirms(_ snapshot: MainGap, epoch current: UInt64, at now: Date) -> Bool {
            source == snapshot.source && head == snapshot.head && epoch == current &&
                (0..<21_600).contains(now.timeIntervalSince(checkedAt))
        }
    }
    struct Delta { let relation: Relation, commits: Set<String> }

    static func version(_ text: String) -> [Int]? {
        let pieces = text.split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count == 3, pieces.allSatisfy({ !$0.isEmpty && $0.count <= 8 &&
            ($0.count == 1 || $0.first != "0") && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        return pieces.compactMap { Int($0) }
    }
    static func isSHA(_ s: String) -> Bool {
        s.utf8.count == 40 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    static func retryDate(status: Int, retryAfter: String?, remaining: String?, reset: String?, now: Date) -> Date? {
        guard status == 429 || (status == 403 && (remaining == "0" || retryAfter != nil)) else { return nil }
        let delay = retryAfter.flatMap(TimeInterval.init)
        let epoch = reset.flatMap(TimeInterval.init)
        let seconds = max(60, min(86_400, delay ?? epoch.map { $0 - now.timeIntervalSince1970 } ?? 900))
        return now.addingTimeInterval(seconds)
    }
    static func isPackageDigest(_ s: String) -> Bool {
        s.hasPrefix("sha256:") && s.utf8.count == 71 &&
            s.utf8.dropFirst(7).allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    func latestRelease() async throws -> Release {
        // "Latest" is repository-wide and can be a different platform or a source-only
        // tag. Select the highest stable version with a real public iOS binary.
        let decoder = JSONDecoder()
        var latest: (Release, [Int])?
        for i in 1...4 {
            let page = try await get("/releases?per_page=50&page=\(i)", Self.json)
            for release in try decoder.decode([Release].self, from: page.data) {
                guard let v = release.version, let parts = Self.version(v) else { continue }
                if let current = latest, !current.1.lexicographicallyPrecedes(parts) { continue }
                latest = (release, parts)
            }
            if !page.more {
                guard let latest else { throw Failure.incomplete }
                return latest.0
            }
        }
        throw Failure.incomplete
    }
    func verifiedProvenance(for release: Release) async throws -> Provenance {
        guard let published = release.workflowProvenance else { throw Failure.incomplete }
        let targetPage = try await get("/commits/\(release.tag_name)", "application/vnd.github.sha")
        let target = String(decoding: targetPage.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isSHA(target) else { throw Failure.incomplete }
        guard target == published.revision else { throw Failure.untrustedInstallation }
        return published
    }
    func missingPRs(from installed: String, to published: Provenance) async throws -> Int {
        guard Self.isSHA(installed), published.isValid else { throw Failure.incomplete }
        let target = published.revision
        let delta = try await difference(from: installed, to: target)
        return try await rows(in: delta.commits, mainOnly: false).count
    }
    func mainHead() async throws -> String {
        struct Ref: Decodable {
            struct Object: Decodable { let type: String, sha: String }
            let ref: String, object: Object
        }
        let page = try await get("/git/ref/heads/main", Self.json)
        let ref = try JSONDecoder().decode(Ref.self, from: page.data)
        guard ref.ref == "refs/heads/main", ref.object.type == "commit", Self.isSHA(ref.object.sha) else { throw Failure.incomplete }
        return ref.object.sha
    }
    func mainGap(from installed: String, version: String, to head: String, knownRelease: Provenance?) async throws -> MainGap {
        let delta = try await difference(from: installed, to: head)
        if delta.relation == .diverged || delta.relation == .behind {
            try await verifyDetached(installed, version: version, knownRelease: knownRelease)
        }
        let records = try await rows(in: delta.commits, mainOnly: true)
        return MainGap(source: installed, head: head, relation: delta.relation, rows: records, verifiedAt: Date())
    }
    // Fork SHAs may resolve under the upstream repository. A split history is allowed only
    // for the exact official publication, including when an immutable PR list is reused.
    func verifyDetached(_ installed: String, version: String, knownRelease: Provenance?) async throws {
        if let knownRelease {
            guard knownRelease.isValid, knownRelease.revision == installed else { throw Failure.untrustedInstallation }
            return
        }
        guard Self.version(version) != nil else { throw Failure.untrustedInstallation }
        let tag = "ios-v\(version)"
        do {
            let page = try await get("/releases/tags/\(tag)", Self.json)
            let release = try JSONDecoder().decode(Release.self, from: page.data)
            guard release.tag_name == tag, let published = release.workflowProvenance,
                  published.revision == installed else { throw Failure.untrustedInstallation }
            _ = try await verifiedProvenance(for: release)
        } catch Failure.notFound { throw Failure.untrustedInstallation }
    }
    private func difference(from installed: String, to target: String) async throws -> Delta {
        guard Self.isSHA(installed), Self.isSHA(target) else { throw Failure.incomplete }
        if installed == target { return Delta(relation: .identical, commits: []) }
        var targets = Set<String>()
        var expected: Int?, relation: Relation?, ancestor: String?, behind: Int?
        for i in 1...4 {
            let page = try await get("/compare/\(installed)...\(target)?per_page=100&page=\(i)", Self.json)
            let delta = try JSONDecoder().decode(Comparison.self, from: page.data)
            let mergeBase = delta.merge_base_commit.sha
            guard delta.base_commit.sha == installed, Self.isSHA(mergeBase),
                  let status = Relation(rawValue: delta.status), delta.ahead_by == delta.total_commits,
                  (0...400).contains(delta.ahead_by), delta.behind_by >= 0,
                  expected == nil || (expected == delta.ahead_by && relation == status && ancestor == mergeBase && behind == delta.behind_by)
            else { throw Failure.incomplete }
            switch status {
            case .ahead: guard delta.ahead_by > 0, delta.behind_by == 0, mergeBase == installed else { throw Failure.incomplete }
            case .behind: guard delta.ahead_by == 0, delta.behind_by > 0, mergeBase == target else { throw Failure.incomplete }
            case .diverged: guard delta.ahead_by > 0, delta.behind_by > 0, mergeBase != installed, mergeBase != target else { throw Failure.incomplete }
            case .identical: throw Failure.incomplete // Two different full SHAs cannot be identical.
            }
            expected = delta.ahead_by; relation = status; ancestor = mergeBase; behind = delta.behind_by
            for commit in delta.commits {
                guard Self.isSHA(commit.sha), commit.sha != installed, commit.sha != mergeBase,
                      targets.insert(commit.sha).inserted else { throw Failure.incomplete }
            }
            if !page.more { break }
            if i == 4 { throw Failure.incomplete }
        }
        guard let expected, let relation, targets.count == expected,
              expected == 0 || targets.contains(target) else { throw Failure.incomplete }
        return Delta(relation: relation, commits: targets)
    }
    private func rows(in targets: Set<String>, mainOnly: Bool) async throws -> [Row] {
        if targets.isEmpty { return [] }
        let pulls = try await mergedPulls()
        return pulls.compactMap { (pr: Pull) -> Row? in
            guard let sha = pr.merge_commit_sha, targets.contains(sha), !mainOnly || pr.base.ref == "main" else { return nil }
            return Row(number: pr.number, title: String(pr.title.prefix(200)), mergeSHA: sha)
        }.sorted { $0.number > $1.number }
    }
    private func mergedPulls() async throws -> [Pull] {
        let retained = await ledger.pulls
        if let retained { return retained }
        // Stable creation order across ALL states. A close/merge cannot shift page offsets.
        // Only actual merge-result SHAs count, not a PR number found in a commit message.
        var merged: [Pull] = [], seen = Set<Int>()
        for i in 1...8 {
            let page = try await get("/pulls?state=all&sort=created&direction=asc&per_page=100&page=\(i)", Self.json)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let records = try decoder.decode([Pull].self, from: page.data)
            guard records.count <= 100, !page.more || !records.isEmpty else { throw Failure.incomplete }
            for pr in records {
                guard pr.number > 0, seen.insert(pr.number).inserted,
                      pr.base.repo.full_name.lowercased() == Self.repository.lowercased() else { throw Failure.incomplete }
                guard pr.state == "open" || pr.state == "closed" else { throw Failure.incomplete }
                if pr.merged_at != nil {
                    guard pr.state == "closed", let sha = pr.merge_commit_sha, Self.isSHA(sha), !pr.title.isEmpty else { throw Failure.incomplete }
                    merged.append(pr)
                }
            }
            if !page.more && records.count < 100 { await ledger.save(merged); return merged }
        }
        throw Failure.incomplete // Never expose a truncated list as a verified count.
    }
}

#if !os(Linux)
extension ReleaseNoticeFeed {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        return URLSession(configuration: config)
    }()

    /// Each attempt has its own byte/time allowance. Validate before ever constructing a URL;
    /// pagination uses local indices only, never a server-provided destination.
    static func live() -> ReleaseNoticeFeed {
        let budget = DownloadBudget()
        return ReleaseNoticeFeed { path, accept in
            try Task.checkCancellation()
            guard let url = URL(string: root + path) else { throw Failure.incomplete }
            let allowance = try await budget.allowance()
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
            request.setValue(accept, forHTTPHeaderField: "Accept")
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.url == url else { throw Failure.incomplete }
            if let retry = Self.retryDate(status: http.statusCode, retryAfter: http.value(forHTTPHeaderField: "Retry-After"),
                                     remaining: http.value(forHTTPHeaderField: "X-RateLimit-Remaining"),
                                     reset: http.value(forHTTPHeaderField: "X-RateLimit-Reset"), now: Date()) {
                throw Failure.rateLimited(retry)
            }
            if http.statusCode == 404 { throw Failure.notFound }
            if http.statusCode == 401 || http.statusCode == 403 { throw Failure.unauthorized }
            guard http.statusCode == 200, http.expectedContentLength <= Int64(allowance) else { throw Failure.incomplete }
            var data = Data()
            for try await byte in bytes {
                guard data.count < allowance else { throw Failure.incomplete }
                data.append(byte)
            }
            try await budget.received(data.count)
            let link = http.value(forHTTPHeaderField: "Link") ?? ""
            return Page(data: data, more: link.contains("rel=\"next\""))
        }
    }
    private actor DownloadBudget {
        var remaining = 12 << 20
        let deadline = ProcessInfo.processInfo.systemUptime + 45
        func allowance() throws -> Int {
            guard remaining > 0, ProcessInfo.processInfo.systemUptime < deadline else { throw Failure.incomplete }
            return min(remaining, 5 << 20)
        }
        func received(_ bytes: Int) throws { remaining -= bytes; if ProcessInfo.processInfo.systemUptime > deadline { throw Failure.incomplete } }
    }
}
#endif
