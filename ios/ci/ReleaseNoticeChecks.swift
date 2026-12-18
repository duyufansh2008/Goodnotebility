// Standalone deterministic Foundation fixture. Run from the repository root:
// cat ios/MilesWrite/Settings/ReleaseNotice.swift ios/ci/ReleaseNoticeChecks.swift | swift -swift-version 6 -strict-concurrency=complete -warnings-as-errors -
let initial = String(repeating: "a", count: 40)
let rebased = String(repeating: "b", count: 40)
let target = String(repeating: "c", count: 40)
let direct = String(repeating: "d", count: 40)
typealias Page = ReleaseNoticeFeed.Page
func page(_ value: Any, more: Bool = false) throws -> Page {
    Page(data: try JSONSerialization.data(withJSONObject: value), more: more)
}
let bot: [String: any Sendable] = ["id": 41_898_282, "login": "github-actions[bot]"]
let actor: [String: Any] = ["id": 10, "login": "example-user"]
let digest = "sha256:" + String(repeating: "a", count: 64)
func footer(_ sha: String, second: String? = nil, site: String = ReleaseNoticeFeed.site) -> String {
    "[更新日志](\(site)/blob/\(sha)/ios/CHANGELOG.md) · [兼容性与使用说明](\(site)/blob/\(second ?? sha)/ios/README.md)"
}
func tag(_ name: String, _ draft: Bool = false, _ pre: Bool = false, ipa: Bool = true,
         validAsset: Bool = true, published: Bool = true, body: String? = footer(target), checksum: Bool = true,
         author: [String: Any] = bot, uploader: [String: Any] = bot, packageDigest: String? = digest) -> [String: Any] {
    let download = "\(ReleaseNoticeFeed.site)/releases/download/\(name)/MilesWrite-unsigned.ipa"
    let asset: [String: Any] = ["name": "MilesWrite-unsigned.ipa", "size": 123, "state": "uploaded",
        "browser_download_url": validAsset ? download : "https://example.invalid/MilesWrite-unsigned.ipa",
        "digest": packageDigest as Any? ?? NSNull(), "uploader": uploader]
    let sum: [String: Any] = ["name": "MilesWrite-unsigned.ipa.sha256", "size": 90, "state": "uploaded",
        "browser_download_url": "\(download).sha256", "uploader": bot]
    return ["id": 10, "tag_name": name, "draft": draft, "prerelease": pre, "assets": (ipa ? [asset] : []) + (checksum ? [sum] : []),
            "body": body as Any? ?? NSNull(), "author": author, "published_at": published ? "2026-01-01T00:00:00Z" as Any : NSNull()]
}
func comparison(_ hashes: [String], count: Int = 3, status: String = "diverged") -> [String: Any] {
    ["status": status, "ahead_by": count, "total_commits": count, "base_commit": ["sha": initial],
     "commits": hashes.map { ["sha": $0] }]
}
func pull(_ n: Int, _ sha: String, _ merged: Bool = true) -> [String: Any] {
    ["number": n, "merge_commit_sha": sha, "merged_at": merged ? "2026-01-01T00:00:00Z" as Any : NSNull()]
}
func feed(_ pages: [String: Page]) -> ReleaseNoticeFeed {
    ReleaseNoticeFeed { path, accept in
        precondition(accept == (path.hasPrefix("/commits/") ? "application/vnd.github.sha" : "application/vnd.github+json"))
        guard let found = pages[path] else { throw ReleaseNoticeFeed.Failure.incomplete }
        return found
    }
}
func mustFail(_ work: () async throws -> Int) async {
    do { _ = try await work(); fatalError("unverified history reported as a count") } catch {}
}
let releaseOne = "/releases?per_page=50&page=1", releaseTwo = "/releases?per_page=50&page=2"
let commitPath = "/commits/ios-v1.10.0"
let compare = "/compare/\(initial)...\(target)?per_page=100&page="
let pulls = "/pulls?state=all&sort=created&direction=asc&per_page=100&page="
let targetPage = Page(data: Data(target.utf8), more: false)
let listed = try await feed([releaseOne: page([tag("web-v2.0.0"), tag("ios-v9.0.0", ipa: false), tag("ios-v8.0.0", validAsset: false), tag("ios-v2.0.0", true), tag("ios-v1.9.0"), tag("ios-v3.0.0", false, true)], more: true),
    releaseTwo: page([tag("ios-v1.10.0", body: "notes\r\n\r\n" + footer(target) + "\r\n "),
                      tag("ios-v7.0.0", published: false), tag("ios-v1.10.0-preview")])]).latestRelease()
precondition(listed.version == "1.10.0")
precondition(ReleaseNoticeFeed.version("1.9.0")!.lexicographicallyPrecedes(ReleaseNoticeFeed.version(listed.version!)!))
for invalid in ["1.2", "0.1.3-beta", "2.3.4/../../foo", "１.０.０", "1.01.1"] {
    precondition(ReleaseNoticeFeed.version(invalid) == nil)
}
let provenance = try await feed([commitPath: targetPage]).verifiedProvenance(for: listed)
precondition(provenance.revision == target && provenance.packageDigest == digest)
let same = try await feed([:]).missingPRs(from: target, to: provenance)
precondition(same == 0)
await mustFail {
    let movedTag = Page(data: Data(direct.utf8), more: false)
    let proof = try await feed([commitPath: movedTag]).verifiedProvenance(for: listed)
    return try await feed([:]).missingPRs(from: target, to: proof)
}
for unverified in [
    tag("ios-v1.10.0", body: nil),
    tag("ios-v1.10.0", body: footer("main")),
    tag("ios-v1.10.0", body: footer(target, second: direct)),
    tag("ios-v1.10.0", body: footer(target, site: "https://github.com/other/Goodnotebility")),
    tag("ios-v1.10.0", body: footer(target, site: ReleaseNoticeFeed.site.replacingOccurrences(of: "https", with: "http"))),
    tag("ios-v1.10.0", body: footer(target) + " extra"),
    tag("ios-v1.10.0", checksum: false),
    tag("ios-v1.10.0", author: actor),
    tag("ios-v1.10.0", uploader: actor),
    tag("ios-v1.10.0", packageDigest: nil),
    tag("ios-v1.10.0", packageDigest: "garbage")
] {
    let release = try await feed([releaseOne: page([unverified])]).latestRelease()
    precondition(release.version == "1.10.0") // still has a downloadable iOS release
    await mustFail {
        let proof = try await feed([commitPath: targetPage]).verifiedProvenance(for: release)
        return try await feed([:]).missingPRs(from: target, to: proof)
    }
}
let verifiedAt = Date(timeIntervalSince1970: 1_700_000_000)
let cached = ReleaseNoticeFeed.VerifiedCount(provenance: provenance, value: 2, verifiedAt: verifiedAt)
let later = verifiedAt.addingTimeInterval(21_600)
precondition(cached.reusable(for: provenance, at: later, manual: false)?.verifiedAt == verifiedAt)
precondition(cached.reusable(for: provenance, at: later, manual: true) == nil)
precondition(cached.reusable(for: provenance, at: verifiedAt.addingTimeInterval(86_400), manual: false) == nil)
precondition(cached.reusable(for: provenance, at: verifiedAt.addingTimeInterval(-1), manual: false) == nil)
let replacedPackage = ReleaseNoticeFeed.Provenance(releaseID: provenance.releaseID, revision: target,
                                                  packageDigest: "sha256:" + String(repeating: "b", count: 64))
precondition(cached.reusable(for: replacedPackage, at: later, manual: false) == nil)
let replacedRelease = ReleaseNoticeFeed.Provenance(releaseID: provenance.releaseID + 1, revision: target, packageDigest: digest)
precondition(cached.reusable(for: replacedRelease, at: later, manual: false) == nil)
let changedRevision = ReleaseNoticeFeed.Provenance(releaseID: provenance.releaseID, revision: rebased, packageDigest: digest)
precondition(cached.reusable(for: changedRevision, at: later, manual: false) == nil)
let pages = try [compare+"1": page(comparison([direct, rebased]), more: true),
                 compare+"2": page(comparison([target])),
                 pulls+"1": page([pull(1, rebased), pull(2, direct, false), pull(3, initial)], more: true),
                 pulls+"2": page([pull(4, target)])]
let merged = try await feed(pages).missingPRs(from: initial, to: provenance)
precondition(merged == 2) // three commits, not three PRs; ignore open PRs and unrelated merged PRs
var wrong = pages
wrong.removeValue(forKey: pulls+"2")
let truncatedPulls = wrong
await mustFail { try await feed(truncatedPulls).missingPRs(from: initial, to: provenance) }
wrong = pages; wrong[compare+"1"] = try page(comparison([rebased]))
let truncatedCommits = wrong
await mustFail { try await feed(truncatedCommits).missingPRs(from: initial, to: provenance) }
wrong = pages; wrong[compare+"2"] = try page(comparison([rebased]))
let duplicate = wrong
await mustFail { try await feed(duplicate).missingPRs(from: initial, to: provenance) }
wrong = pages; wrong[pulls+"2"] = try page([pull(2, target)])
let duplicatePR = wrong
await mustFail { try await feed(duplicatePR).missingPRs(from: initial, to: provenance) }
wrong = pages; wrong[compare+"1"] = try page(comparison([], count: 401))
let overBudget = wrong
await mustFail { try await feed(overBudget).missingPRs(from: initial, to: provenance) }
await mustFail { try await feed([:]).missingPRs(from: "", to: provenance) }
let none = try await feed([compare+"1": page(comparison([], count: 0, status: "behind"))])
    .missingPRs(from: initial, to: provenance)
precondition(none == 0)
print("PASS: stable iOS release filtering, publication source proof, cache freshness, paginated exact merge-result accounting, and unknown/limit fallbacks")
