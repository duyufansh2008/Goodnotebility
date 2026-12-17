import Foundation

/// Only GitHub's public release/merge metadata. Never include user identity or notebook contents.
struct ReleaseNoticeFeed {
    static let root = "https://api.github.com/repos/duyufansh2008/Goodnotebility"
    static let site = "https://github.com/duyufansh2008/Goodnotebility"
    struct Page { let data: Data; let more: Bool }
    typealias Fetch = (_ path: String, _ accept: String) async throws -> Page
    let get: Fetch
    static let json = "application/vnd.github+json"
    enum Failure: Error { case incomplete, rateLimited(Date) }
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
        let status: String, ahead_by: Int, total_commits: Int, commits: [Commit], base_commit: Commit
    }
    struct Pull: Decodable { let number: Int, merged_at: String?, merge_commit_sha: String? }

    static func version(_ text: String) -> [Int]? {
        let pieces = text.split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count == 3, pieces.allSatisfy({ !$0.isEmpty && $0.count <= 8 &&
            ($0.count == 1 || $0.first != "0") && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        return pieces.compactMap { Int($0) }
    }
    static func isSHA(_ s: String) -> Bool {
        s.utf8.count == 40 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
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
        guard target == published.revision else { throw Failure.incomplete }
        return published
    }
    func missingPRs(from installed: String, to published: Provenance) async throws -> Int {
        guard Self.isSHA(installed), published.isValid else { throw Failure.incomplete }
        let target = published.revision
        if installed == target { return 0 }

        var targets = Set<String>()
        var expected: Int?
        for i in 1...4 {
            let page = try await get("/compare/\(installed)...\(target)?per_page=100&page=\(i)", Self.json)
            let delta = try JSONDecoder().decode(Comparison.self, from: page.data)
            guard delta.base_commit.sha == installed, ["identical", "ahead", "behind", "diverged"].contains(delta.status),
                  delta.ahead_by == delta.total_commits, (0...400).contains(delta.ahead_by),
                  expected == nil || expected == delta.ahead_by else { throw Failure.incomplete }
            expected = delta.ahead_by
            for commit in delta.commits {
                guard Self.isSHA(commit.sha), targets.insert(commit.sha).inserted else { throw Failure.incomplete }
            }
            if !page.more { break }
            if i == 4 { throw Failure.incomplete }
        }
        guard let expected, targets.count == expected else { throw Failure.incomplete }
        if expected == 0 { return 0 }
        guard targets.contains(target) else { throw Failure.incomplete }

        // Enumerate in stable creation order, including open/closed PRs so a state transition
        // can't shift page offsets. Only merged records whose *actual* merge-result SHA is in
        // the target-only commit set count. GitHub uses the squash/rebase result SHA as well.
        var matches = Set<Int>()
        var seen = Set<Int>()
        for i in 1...8 {
            let page = try await get("/pulls?state=all&sort=created&direction=asc&per_page=100&page=\(i)", Self.json)
            for pr in try JSONDecoder().decode([Pull].self, from: page.data) {
                guard pr.number > 0, seen.insert(pr.number).inserted else { throw Failure.incomplete }
                guard pr.merged_at != nil else { continue }
                guard let sha = pr.merge_commit_sha, Self.isSHA(sha) else { throw Failure.incomplete }
                if targets.contains(sha) { matches.insert(pr.number) }
            }
            if !page.more { return matches.count }
        }
        throw Failure.incomplete // A partial count is never displayed as the answer.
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
            guard let http = response as? HTTPURLResponse else { throw Failure.incomplete }
            if http.statusCode == 429 || http.statusCode == 403 {
                let now = Date()
                let delay = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
                let epoch = http.value(forHTTPHeaderField: "X-RateLimit-Reset").flatMap(TimeInterval.init)
                let seconds = max(60, min(86_400, delay ?? epoch.map { $0 - now.timeIntervalSince1970 } ?? 900))
                throw Failure.rateLimited(now.addingTimeInterval(seconds))
            }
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
