// Standalone deterministic Foundation fixture. Run from the repository root:
// cat ios/MilesWrite/Settings/ReleaseNotice.swift ios/ci/ReleaseNoticeChecks.swift | swift -
let initial = String(repeating: "a", count: 40)
let rebased = String(repeating: "b", count: 40)
let target = String(repeating: "c", count: 40)
let direct = String(repeating: "d", count: 40)
typealias Page = ReleaseNoticeFeed.Page
func page(_ value: Any, more: Bool = false) throws -> Page {
    Page(data: try JSONSerialization.data(withJSONObject: value), more: more)
}
func tag(_ name: String, _ draft: Bool = false, _ pre: Bool = false, ipa: Bool = true, validAsset: Bool = true) -> [String: Any] {
    let asset: [String: Any] = ["name": "MilesWrite-unsigned.ipa", "size": 123, "state": "uploaded",
        "browser_download_url": validAsset ? "\(ReleaseNoticeFeed.site)/releases/download/\(name)/MilesWrite-unsigned.ipa" : "https://example.invalid/MilesWrite-unsigned.ipa"]
    return ["tag_name": name, "draft": draft, "prerelease": pre, "assets": ipa ? [asset] : []]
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
    releaseTwo: page([tag("ios-v1.10.0"), tag("ios-v1.10.0-preview")])]).latestVersion()
precondition(listed == "1.10.0")
precondition(ReleaseNoticeFeed.version("1.9.0")!.lexicographicallyPrecedes(ReleaseNoticeFeed.version(listed)!))
for invalid in ["1.2", "0.1.3-beta", "2.3.4/../../foo", "１.０.０", "1.01.1"] {
    precondition(ReleaseNoticeFeed.version(invalid) == nil)
}
let same = try await feed([commitPath: targetPage]).missingPRs(from: target, version: listed)
precondition(same == 0)
var pages = try [commitPath: targetPage, compare+"1": page(comparison([direct, rebased]), more: true),
                 compare+"2": page(comparison([target])),
                 pulls+"1": page([pull(1, rebased), pull(2, direct, false), pull(3, initial)], more: true),
                 pulls+"2": page([pull(4, target)])]
let merged = try await feed(pages).missingPRs(from: initial, version: listed)
precondition(merged == 2) // three commits, not three PRs; ignore open PRs and unrelated merged PRs
var wrong = pages
wrong.removeValue(forKey: pulls+"2")
let truncatedPulls = wrong
await mustFail { try await feed(truncatedPulls).missingPRs(from: initial, version: listed) }
wrong = pages; wrong[compare+"1"] = try page(comparison([rebased]))
let truncatedCommits = wrong
await mustFail { try await feed(truncatedCommits).missingPRs(from: initial, version: listed) }
wrong = pages; wrong[compare+"2"] = try page(comparison([rebased]))
let duplicate = wrong
await mustFail { try await feed(duplicate).missingPRs(from: initial, version: listed) }
wrong = pages; wrong[pulls+"2"] = try page([pull(2, target)])
let duplicatePR = wrong
await mustFail { try await feed(duplicatePR).missingPRs(from: initial, version: listed) }
wrong = pages; wrong[compare+"1"] = try page(comparison([], count: 401))
let overBudget = wrong
await mustFail { try await feed(overBudget).missingPRs(from: initial, version: listed) }
await mustFail { try await feed([:]).missingPRs(from: "", version: listed) }
let none = try await feed([commitPath: targetPage, compare+"1": page(comparison([], count: 0, status: "behind"))])
    .missingPRs(from: initial, version: listed)
precondition(none == 0)
print("PASS: stable iOS release filtering, provenance, paginated exact merge-result accounting, and unknown/limit fallbacks")
