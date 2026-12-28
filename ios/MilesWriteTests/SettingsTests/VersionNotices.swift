import XCTest
import SwiftUI
@testable import MilesWrite

extension SettingsTests {
    @MainActor
    func testANewDurableEditionNeverShowsAPreviousEditionsLateConfirmation() {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let book = Library(root: root).current, generation = UUID(), cloudRevision = UUID()
        let owner = ICloudBackupOwner(id: "fixture")
        // The canvas has published B; SwiftUI has not yet delivered the backup manager's
        // onChange notification, so scope/owner/cloudRevision are deliberately identical.
        let a = DeskReceiptTicket(book: book, savedEdition: 10, identity: generation, owner: owner,
                                  revision: cloudRevision, working: false)
        let b = DeskReceiptTicket(book: book, savedEdition: 11, identity: generation, owner: owner,
                                  revision: cloudRevision, working: false)
        let late: (DeskReceiptTicket, ICloudAutoBackup.LocalReceipt) = (a, .confirmed(.distantPast))
        XCTAssertEqual(a.receipt(from: late), .confirmed(.distantPast))
        XCTAssertEqual(b.receipt(from: late), .unavailable)
        XCTAssertEqual(b.receipt(from: (b, .unconfirmed)), .unconfirmed)
    }

    func testDriveEditorActivityNeverTreatsAnEnabledOrIdleQueueAsCurrentVersionConfirmation() {
        XCTAssertEqual(DeskDriveFeedback(conflict: false, paused: false, syncing: false), .enabled)
        XCTAssertEqual(DeskDriveFeedback(conflict: false, paused: false, syncing: true), .syncing)
        XCTAssertEqual(DeskDriveFeedback(conflict: false, paused: true, syncing: true), .paused)
        XCTAssertEqual(DeskDriveFeedback(conflict: true, paused: true, syncing: true), .attention)
    }

    func testInstalledReleaseComparisonRequiresARealReleaseNotMainActivity() {
        XCTAssertEqual(InstalledReleaseComparison.compare(installed: "1.8.6", released: nil), .unknown)
        XCTAssertEqual(InstalledReleaseComparison.compare(installed: "dev", released: "1.8.6"), .unknown)
        XCTAssertEqual(InstalledReleaseComparison.compare(installed: "1.8.6", released: "main"), .unknown)
        XCTAssertEqual(InstalledReleaseComparison.compare(installed: "1.8.6", released: "1.8.6"), .current)
        XCTAssertEqual(InstalledReleaseComparison.compare(installed: "1.8.9", released: "1.8.10"), .available)
        XCTAssertEqual(InstalledReleaseComparison.compare(installed: "1.9.0", released: "1.8.99"), .ahead)
    }

    @MainActor
    func testPublicInstallCountsOnlyMergedMainPRsFromItsSourceRevision() async throws {
        let suite = "SettingsTests.PublicUpdates.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = String(repeating: "a", count: 40)
        let head = String(repeating: "b", count: 40)
        let direct = String(repeating: "c", count: 40)
        let info = ["CFBundleShortVersionString": "1.8.5", "CFBundleVersion": "128",
                    "GoodnotebilitySourceRevision": source]
        let model = UpdateNotice(info: info, defaults: defaults) {
            ReleaseNoticeFeed { path, _ in
                let body: String
                if path == "/git/ref/heads/main" {
                    body = #"{"ref":"refs/heads/main","object":{"type":"commit","sha":"\#(head)"}}"#
                } else if path.hasPrefix("/compare/\(source)...\(head)?") {
                    body = """
                    {"status":"ahead","ahead_by":2,"behind_by":0,"total_commits":2,
                     "base_commit":{"sha":"\(source)"},"merge_base_commit":{"sha":"\(source)"},
                     "commits":[{"sha":"\(direct)"},{"sha":"\(head)"}]}
                    """
                } else if path.hasPrefix("/pulls?") {
                    body = """
                    [{"number":12,"title":"Example","state":"closed","merged_at":"2026-01-01T00:00:00Z",
                      "merge_commit_sha":"\(head)","base":{"ref":"main","repo":{"full_name":"\(ReleaseNoticeFeed.repository)"}}}]
                    """
                } else { throw ReleaseNoticeFeed.Failure.incomplete }
                return .init(data: Data(body.utf8), more: false)
            }
        }
        XCTAssertTrue(model.canCheckReleases)
        XCTAssertTrue(model.canCompareRepository)
        XCTAssertNil(model.currentCount)
        await model.check(manual: true, includeRelease: false)
        XCTAssertEqual(model.currentCount, 1)
        XCTAssertEqual(model.mainGap?.rows.map(\.number), [12])
    }

    @MainActor
    func testPrivateInstallDoesNotOpenUpdateTransportOrExposeCachedRepositoryData() async throws {
        let suite = "SettingsTests.PrivateUpdates.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = String(repeating: "a", count: 40), head = String(repeating: "b", count: 40)
        let info = ["CFBundleShortVersionString": "1.8.5", "CFBundleVersion": "128",
                    "GoodnotebilitySourceRevision": source]
        let at = Date(timeIntervalSince1970: 1_700_000_000)
        let identity = "1.8.5/128/\(source)"
        let releasedKey = "Goodnotebility.iOSUpdateNotice.v2"
        let repositoryKey = "Goodnotebility.iOSUpdateNotice.main.v1"
        var transportsOpened = 0
        let makeFeed: () -> ReleaseNoticeFeed = {
            transportsOpened += 1
            return ReleaseNoticeFeed { _, _ in throw ReleaseNoticeFeed.Failure.incomplete }
        }
        let fresh = UpdateNotice(info: info, defaults: defaults, channel: .unavailable, makeFeed: makeFeed)
        await fresh.check(manual: false)
        await fresh.check(manual: true)
        XCTAssertEqual(fresh.version, "1.8.5")
        XCTAssertEqual(fresh.build, "128")
        XCTAssertFalse(fresh.canCheckReleases)
        XCTAssertFalse(fresh.canCompareRepository)
        XCTAssertNil(fresh.result)
        XCTAssertNil(fresh.currentCount)
        XCTAssertNil(fresh.issue)
        let count = ReleaseNoticeFeed.VerifiedCount(
            provenance: .init(releaseID: 1, revision: head,
                              packageDigest: "sha256:" + String(repeating: "c", count: 64)),
            value: 1, verifiedAt: at)
        let release = UpdateNotice.Snapshot(identity: identity, version: "1.8.6", releaseCheckedAt: at, verified: count)
        let row = ReleaseNoticeFeed.Row(number: 1, title: "Synthetic private history", mergeSHA: head)
        let gap = ReleaseNoticeFeed.MainGap(source: source, head: head, relation: .ahead, rows: [row], verifiedAt: at)
        XCTAssertTrue(gap.valid(for: source))
        let releaseBytes = try JSONEncoder().encode(release)
        let mainBytes = try JSONEncoder().encode(UpdateNotice.MainSnapshot(identity: identity, gap: gap, checkedAt: at))
        defaults.set(releaseBytes, forKey: releasedKey)
        defaults.set(mainBytes, forKey: repositoryKey)

        let reopened = UpdateNotice(info: info, defaults: defaults, channel: .unavailable, makeFeed: makeFeed)
        await reopened.check(manual: true, includeRelease: false)
        await reopened.check(manual: false)
        XCTAssertEqual(reopened.result?.version, "1.8.6")
        XCTAssertEqual(reopened.result?.releaseCheckedAt, at)
        XCTAssertNil(reopened.result?.verified)
        XCTAssertNil(reopened.mainGap)
        XCTAssertNil(reopened.currentCount)
        XCTAssertNil(reopened.repositoryComparison)
        XCTAssertNil(reopened.releaseNotesURL)
        XCTAssertEqual(transportsOpened, 0)
        XCTAssertEqual(defaults.data(forKey: releasedKey), releaseBytes)
        XCTAssertEqual(defaults.data(forKey: repositoryKey), mainBytes)
    }

    @MainActor
    func testReleaseOnlyChannelChecksTheReleaseWithoutLookingUpPrivatePRs() async throws {
        let suite = "SettingsTests.ReleaseOnly.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let site = ReleaseNoticeFeed.site
        let fakePage = Data("""
        [{"id":7,"tag_name":"ios-v1.8.6","draft":false,"prerelease":false,
          "published_at":"2026-01-01T00:00:00Z",
          "assets":[{"name":"Example.ipa","state":"uploaded","size":8,
                     "browser_download_url":"\(site)/releases/download/ios-v1.8.6/Example.ipa"}]}]
        """.utf8)
        let model = UpdateNotice(
            info: ["CFBundleShortVersionString": "1.8.5", "CFBundleVersion": "128",
                   "GoodnotebilitySourceRevision": String(repeating: "a", count: 40)],
            defaults: defaults, channel: .publicReleases) {
                ReleaseNoticeFeed { path, _ in
                    XCTAssertEqual(path, "/releases?per_page=50&page=1")
                    return ReleaseNoticeFeed.Page(data: fakePage, more: false)
                }
            }
        let started = Date()
        await model.check(manual: true)
        XCTAssertTrue(model.canCheckReleases)
        XCTAssertFalse(model.canCompareRepository)
        XCTAssertEqual(model.result?.version, "1.8.6")
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(model.result?.releaseCheckedAt), started)
        XCTAssertNil(model.issue)
        XCTAssertNil(model.result?.verified)
        XCTAssertNil(model.currentCount)
        XCTAssertNil(model.repositoryComparison)
        XCTAssertNil(model.releaseNotesURL)
    }

    @MainActor
    func testVersionCheckSeparatesUnavailableAccessOfflineAndRateLimits() async throws {
        let suite = "SettingsTests.UpdateProblems.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let info = ["CFBundleShortVersionString": "1.8.5", "CFBundleVersion": "128"]
        let retryAt = Date().addingTimeInterval(600)
        let states: [(any Error, String)] = [
            (ReleaseNoticeFeed.Failure.notFound, "无法访问更新来源，暂不能核实最新版本。"),
            (ReleaseNoticeFeed.Failure.unauthorized, "无法访问更新来源，暂不能核实最新版本。"),
            (URLError(.notConnectedToInternet), "当前没有网络连接，恢复联网后可再检查。"),
            (ReleaseNoticeFeed.Failure.rateLimited(retryAt), "GitHub 暂时限制请求，请稍后刷新。")
        ]
        for (failure, message) in states {
            let model = UpdateNotice(info: info, defaults: defaults, channel: .publicReleases) {
                ReleaseNoticeFeed { _, _ in throw failure }
            }
            await model.check(manual: true)
            XCTAssertEqual(model.issue, message)
            XCTAssertNil(model.result)
            XCTAssertNil(model.currentCount)
        }
        XCTAssertEqual(defaults.object(forKey: "Goodnotebility.iOSUpdateNotice.retry") as? Date, retryAt)
    }
}
