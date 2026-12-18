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
    ["status": status, "ahead_by": count, "behind_by": status == "ahead" ? 0 : 2, "total_commits": count,
     "base_commit": ["sha": initial], "merge_base_commit": ["sha": status == "behind" ? target : status == "ahead" ? initial : String(repeating: "e", count: 40)],
     "commits": hashes.map { ["sha": $0] }]
}
func pull(_ n: Int, _ sha: String, _ merged: Bool = true, base: String = "main", repository: String = ReleaseNoticeFeed.repository) -> [String: Any] {
    ["number": n, "title": "PR \(n)", "state": merged ? "closed" : "open", "base": ["ref": base, "repo": ["full_name": repository]], "merge_commit_sha": sha, "merged_at": merged ? "2026-01-01T00:00:00Z" as Any : NSNull()]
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

let refPath = "/git/ref/heads/main"
func branch(_ sha: String, name: String = "refs/heads/main") throws -> Page {
    try page(["ref": name, "object": ["type": "commit", "sha": sha]])
}
let installedProof = ReleaseNoticeFeed.Provenance(releaseID: 261, revision: initial, packageDigest: digest)
let formalDifference = try await feed([:]).missingPRs(from: initial, to: installedProof)
precondition(formalDifference == 0)
var mainPages = pages
mainPages[refPath] = try branch(target)
mainPages[pulls+"1"] = try page([pull(1, rebased), pull(2, direct, false), pull(3, initial),
                                 pull(5, target, base: "release-branch")], more: true)
let sameRelease = feed(mainPages)
let head = try await sameRelease.mainHead()
let gap = try await sameRelease.mainGap(from: initial, version: "1.8.4", to: head, knownRelease: installedProof)
precondition(gap.relation == .diverged && gap.rows.map(\.number) == [4, 1])
precondition(gap.valid(for: initial) && !gap.valid(for: direct))
let exact = try await feed([:]).mainGap(from: target, version: "1.8.4", to: head, knownRelease: nil)
precondition(exact.rows.isEmpty && exact.relation == .identical)
let encodedGap = try JSONEncoder().encode(gap)
let previous = try JSONDecoder().decode(ReleaseNoticeFeed.MainGap.self, from: encodedGap)
precondition(previous.verifiedAt == gap.verifiedAt && previous.rows.map(\.number) == [4, 1])

// A clean manual build needn't have an official release if its SHA is proven on main.
let forwardPages = try [compare+"1": page(comparison([target], count: 1, status: "ahead")),
                         pulls+"1": page([pull(11, target), pull(12, direct, false), pull(13, initial)])]
let forward = try await feed(forwardPages).mainGap(from: initial, version: "1.8.4", to: target, knownRelease: nil)
precondition(forward.relation == .ahead && forward.rows.map(\.number) == [11])
await mustFail { try await feed([:]).mainGap(from: "", version: "1.8.4", to: target, knownRelease: installedProof).rows.count }
await mustFail { try await feed(mainPages).mainGap(from: initial, version: "1.8.4", to: target, knownRelease: nil).rows.count }
let notThisInstall = ReleaseNoticeFeed.Provenance(releaseID: 1, revision: rebased, packageDigest: digest)
await mustFail { try await feed(mainPages).mainGap(from: initial, version: "1.8.4", to: target, knownRelease: notThisInstall).rows.count }

var recovered = mainPages
recovered["/releases/tags/ios-v1.8.4"] = try page(tag("ios-v1.8.4", body: footer(initial)))
recovered["/commits/ios-v1.8.4"] = Page(data: Data(initial.utf8), more: false)
let proved = try await feed(recovered).mainGap(from: initial, version: "1.8.4", to: target, knownRelease: nil)
precondition(proved.rows.map(\.number) == [4, 1])
let mismatch = try [refPath: branch(target, name: "refs/heads/feature")]
await mustFail { _ = try await feed(mismatch).mainHead(); return 0 }

var foreign = forwardPages
foreign[pulls+"1"] = try page([pull(11, target, repository: "other/Goodnotebility")])
let wrongRepo = foreign
await mustFail { try await feed(wrongRepo).mainGap(from: initial, version: "1.8.4", to: target, knownRelease: nil).rows.count }
await mustFail { try await feed(truncatedCommits).mainGap(from: initial, version: "1.8.4", to: target, knownRelease: installedProof).rows.count }
await mustFail { try await feed(truncatedPulls).mainGap(from: initial, version: "1.8.4", to: target, knownRelease: installedProof).rows.count }
let limited = ReleaseNoticeFeed { _, _ in throw ReleaseNoticeFeed.Failure.rateLimited(later) }
await mustFail { try await limited.mainGap(from: initial, version: "1.8.4", to: target, knownRelease: installedProof).rows.count }
precondition(previous.valid(for: initial) && previous.verifiedAt == gap.verifiedAt)
print("PASS: independent release/main comparisons, detached official release, clean manual build, pinned head, PR links and preserved cache identity")

precondition(ReleaseNoticeFeed.retryDate(status: 429, retryAfter: "120", remaining: nil, reset: nil, now: verifiedAt) == verifiedAt.addingTimeInterval(120))
precondition(ReleaseNoticeFeed.retryDate(status: 403, retryAfter: nil, remaining: "0", reset: nil, now: verifiedAt) != nil)
precondition(ReleaseNoticeFeed.retryDate(status: 403, retryAfter: nil, remaining: "59", reset: nil, now: verifiedAt) == nil)
precondition(ReleaseNoticeFeed.retryDate(status: 404, retryAfter: nil, remaining: nil, reset: nil, now: verifiedAt) == nil)

let withdrawn = ReleaseNoticeFeed { _, _ in throw ReleaseNoticeFeed.Failure.notFound }
do {
    try await withdrawn.verifyDetached(initial, version: "1.8.4", knownRelease: nil)
    fatalError("withdrawn detached publication reused")
} catch ReleaseNoticeFeed.Failure.untrustedInstallation {}
do {
    try await limited.verifyDetached(initial, version: "1.8.4", knownRelease: nil)
    fatalError("rate-limited publication treated as verified")
} catch ReleaseNoticeFeed.Failure.rateLimited {}

let releaseRecord = try page(tag("ios-v1.8.4", body: footer(initial)))
let retagged = feed(["/releases/tags/ios-v1.8.4": releaseRecord,
                     "/commits/ios-v1.8.4": Page(data: Data(direct.utf8), more: false)])
do {
    try await retagged.verifyDetached(initial, version: "1.8.4", knownRelease: nil)
    fatalError("the tag points to a different valid SHA; cached history must be cleared")
} catch ReleaseNoticeFeed.Failure.untrustedInstallation {}
let damaged = feed(["/releases/tags/ios-v1.8.4": releaseRecord,
                    "/commits/ios-v1.8.4": Page(data: Data("short/incomplete response".utf8), more: false)])
do {
    try await damaged.verifyDetached(initial, version: "1.8.4", knownRelease: nil)
    fatalError("malformed response was accepted as authoritative")
} catch ReleaseNoticeFeed.Failure.incomplete {}


// Detail is secondary to a verified list: require the same repository, base, number
// and (when present) merge-result SHA. Inert text only; missing author/body are valid.
let detailRow = ReleaseNoticeFeed.Row(number: 7, title: "A verified title", mergeSHA: target)
precondition(ReleaseNoticeFeed.Row(number: 7, title: "保留中间 [skip ci] 标记 [skip ci] [skip ipa]").displayTitle == "保留中间 [skip ci] 标记")
let detailPath = "/pulls/7"
func detailPage(number: Int = 7, state: String = "closed", merged: Bool = true,
                branch: String = "main", repo: String = ReleaseNoticeFeed.repository,
                sha: String = target, body: String? = nil, files: Int = 3) throws -> Page {
    var value = pull(number, sha, merged, base: branch, repository: repo)
    value["state"] = state; value["merged"] = merged; value["user"] = NSNull()
    value["changed_files"] = files; value["body"] = body
    return try page(value)
}
let long = String(repeating: "笔", count: 8_001)
let longDetail = try await feed([detailPath: detailPage(body: long)]).detail(for: detailRow)
precondition(longDetail.summary.count == 8_000 && longDetail.shortened && longDetail.files == 3 && longDetail.author == nil)
let oldRow = ReleaseNoticeFeed.Row(number: 7, title: "Legacy verified row")
let oldDetail = try await feed([detailPath: detailPage(files: -1)]).detail(for: oldRow)
precondition(oldDetail.summary.isEmpty && !oldDetail.shortened && oldDetail.files == nil)
let invalidDetailPages = try [detailPage(number: 8), detailPage(state: "open"), detailPage(merged: false), detailPage(branch: "release"),
                    detailPage(repo: "someone/else"), detailPage(sha: direct)]
for invalid in invalidDetailPages {
    await mustFail { _ = try await feed([detailPath: invalid]).detail(for: detailRow); return 0 }
}
print("PASS: validated PR details, strict merge membership, bounded inert text and legacy verified list")

let legacyList = ReleaseNoticeFeed.MainGap(source: initial, head: target, relation: .ahead, rows: [oldRow], verifiedAt: verifiedAt)
let exactList = ReleaseNoticeFeed.MainGap(source: initial, head: target, relation: .ahead, rows: [detailRow], verifiedAt: verifiedAt)
let oldTicket = legacyList.ticket(for: oldRow, epoch: 1)!
let exactTicket = exactList.ticket(for: detailRow, epoch: 2)!
precondition(!exactList.accepts(oldTicket, epoch: 1) && !exactList.accepts(oldTicket, epoch: 2))
precondition(exactList.accepts(exactTicket, epoch: 2) && !exactList.accepts(exactTicket, epoch: 3))
precondition(!legacyList.accepts(exactTicket, epoch: 2) && legacyList.ticket(for: detailRow, epoch: 1) == nil)
let otherInstall = ReleaseNoticeFeed.MainGap(source: direct, head: target, relation: .ahead, rows: [detailRow], verifiedAt: verifiedAt)
precondition(!otherInstall.accepts(exactTicket, epoch: 2))
precondition(Set([oldTicket, exactTicket]).count == 2)
let emptyMain = ReleaseNoticeFeed.MainGap(source: initial, head: initial, relation: .identical, rows: [], verifiedAt: verifiedAt)
let receipt = ReleaseNoticeFeed.LiveConfirmation(source: initial, head: initial, epoch: 5, checkedAt: verifiedAt)
precondition(emptyMain.currentCount(with: nil, epoch: 5, at: verifiedAt) == nil)
precondition(emptyMain.currentCount(with: receipt, epoch: 5, at: verifiedAt) == 0)
precondition(emptyMain.currentCount(with: receipt, epoch: 6, at: verifiedAt) == nil)
precondition(emptyMain.currentCount(with: receipt, epoch: 5, at: verifiedAt.addingTimeInterval(21_600)) == nil)
precondition(exactList.currentCount(with: receipt, epoch: 5, at: verifiedAt) == nil)
let oversizedCluster = "x" + String(repeating: "\u{0301}", count: 40_000)
let boundedDetail = try await feed([detailPath: detailPage(body: oversizedCluster)]).detail(for: detailRow)
precondition(boundedDetail.shortened && boundedDetail.summary.utf8.count <= 32_000)
var inconsistent = pull(11, target)
inconsistent["state"] = "open"
var inconsistentPages = forwardPages
inconsistentPages[pulls+"1"] = try page([inconsistent])
let contradictory = inconsistentPages
await mustFail { try await feed(contradictory).mainGap(from: initial, version: "1.8.4", to: target, knownRelease: nil).rows.count }
print("PASS: current-zero requires live same-scope receipt; stale detail tickets cannot overwrite new inventory")
