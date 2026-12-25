import SwiftUI
import UIKit
import XCTest
@testable import MilesWrite

#if DEBUG
private final class LostDeletionReply: URLProtocol, @unchecked Sendable {
    static let submissions = LockedDriveFixtureState(0)

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.path == "/write/api/account/delete" && request.httpMethod == "POST"
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.submissions.withLock { $0 += 1 }
        client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
    }
    override func stopLoading() {}
}
#endif

extension CloudTests {
    func testDeletionRequiresExplicitServerProofAndIndependentRevocationStatus() throws {
        func decode(_ response: String) throws -> CloudLogin.GoogleDeletion {
            try JSONDecoder().decode(CloudLogin.GoogleDeletion.self, from: Data(response.utf8))
        }

        for response in [
            #"{"deleted":false,"googleRevoked":true}"#,
            #"{"googleRevoked":true}"#,
            #"{"deleted":"true"}"#,
            #"{"deleted":1}"#,
            #"{"deleted":null}"#
        ] {
            XCTAssertThrowsError(try decode(response))
        }

        let accepted = try decode(#"{"deleted":true,"googleRevoked":true,"other":"ignored"}"#)
        XCTAssertEqual(accepted, .accepted)
        XCTAssertNil(accepted.reviewURL)

        let review = "https://myaccount.google.com/connections"
        let failed = try decode(#"{"deleted":true,"googleRevoked":false}"#)
        XCTAssertEqual(failed, .unconfirmed)
        XCTAssertEqual(failed.reviewURL?.absoluteString, review)
        for response in [
            #"{"deleted":true}"#,
            #"{"deleted":true,"googleRevoked":null}"#,
            #"{"deleted":true,"googleRevoked":"true"}"#
        ] {
            let legacy = try decode(response)
            XCTAssertEqual(legacy, .unconfirmed)
            XCTAssertEqual(legacy.reviewURL?.absoluteString, review)
        }
    }

    @MainActor
    func testSubmittedDeletionDisablesOnlyCurrentAccountIncludingLegacyDefault() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let owner = DriveSyncScope(subject: "owner", sessionExpiry: 1, stateDirectory: .temporaryDirectory)
        let other = DriveSyncScope(subject: "other", sessionExpiry: 1, stateDirectory: .temporaryDirectory)
        defaults.set(true, forKey: other.syncKey(.boards))
        defaults.set(true, forKey: other.syncKey(.settings))
        defaults.set(true, forKey: owner.syncKey(.settings))
        XCTAssertNil(defaults.object(forKey: owner.syncKey(.boards)))
        owner.disableAutomaticSync(in: defaults)
        XCTAssertEqual(defaults.object(forKey: owner.syncKey(.boards)) as? Bool, false)
        XCTAssertEqual(defaults.object(forKey: owner.syncKey(.settings)) as? Bool, false)
        XCTAssertTrue(defaults.bool(forKey: other.syncKey(.boards)))
        XCTAssertTrue(defaults.bool(forKey: other.syncKey(.settings)))
        XCTAssertNotNil(CloudLogin.GoogleDeletion.unknownOutcome.reviewURL)
    }

    #if DEBUG
    @MainActor
    func testCancellingDeletionKeepsSyncButLostReplyStopsWorkersRestartedDuringVerification() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let library = Library(root: root)
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.protocolClasses = [LostDeletionReply.self, DriveSessionStub.self]
        LostDeletionReply.submissions.withLock { $0 = 0 }
        let account = CloudAccount(configuration: config, stateDirectory: root)
        let scope = DriveSyncScope(subject: "drive-unittest", sessionExpiry: 1, stateDirectory: root)
        let defaults = UserDefaults.standard
        let keys = [scope.syncKey(.boards), scope.syncKey(.settings), scope.preferenceKey]
        let prior = keys.map { defaults.object(forKey: $0) }
        defer {
            account.setSync(.boards, enabled: false)
            account.setSync(.settings, enabled: false)
            account.deletionSheetForTesting = nil
            account.session.invalidateAndCancel()
            for (key, value) in zip(keys, prior) { defaults.set(value, forKey: key) }
            DriveSessionStub.update(nil, offline: false)
            try? FileManager.default.removeItem(at: root)
        }
        DriveSessionStub.update(nil, offline: true)
        scope.disableAutomaticSync()
        account.configureSync(id: library.current.id, title: "guest", library: library, save: { true }) { Data() }
        try await account.admin("fixture", "mock")
        XCTAssertEqual(account.subject, scope.subject)
        let notebook = library.current
        var board = Board()
        board.blocks = [BoardBlock(id: "kept", kind: .text, title: "fixture", text: "local note")]
        try notebook.store.save(board)
        account.configureSync(id: notebook.id, title: notebook.name, library: library, save: { true }) { Data() }
        account.setSync(.boards, enabled: true)
        account.setSync(.settings, enabled: true)
        let generation = account.generation
        account.deletionSheetForTesting = { _ in throw CancellationError() }
        do {
            try await account.deleteGoogleAccount(expected: scope.subject, generation: generation)
            XCTFail("Cancellation must stop before the deletion request")
        } catch is CancellationError {}
        XCTAssertTrue(account.isEnabled(.boards))
        XCTAssertTrue(account.isEnabled(.settings))
        XCTAssertTrue(account.backupEnabled)
        XCTAssertNil(account.googleDeletion)
        XCTAssertEqual(LostDeletionReply.submissions.withLock { $0 }, 0)

        account.deletionSheetForTesting = { [weak account] start in
            let account = try XCTUnwrap(account)
            XCTAssertFalse(account.backupEnabled)
            account.didSave()
            XCTAssertTrue(account.backupEnabled)
            let query = URLComponents(url: start, resolvingAgainstBaseURL: false)?.queryItems
            let state = try XCTUnwrap(query?.first { $0.name == "state" }?.value)
            return try XCTUnwrap(URL(string: "mileswrite://oauth/complete")).appending(queryItems: [
                URLQueryItem(name: "state", value: state),
                URLQueryItem(name: "code", value: String(repeating: "a", count: 43))
            ])
        }
        // The stub intercepts every URL and fails the deletion POST without a response.
        try await account.deleteGoogleAccount(expected: scope.subject, generation: generation)
        XCTAssertEqual(LostDeletionReply.submissions.withLock { $0 }, 1)
        XCTAssertEqual(account.googleDeletion, .unknownOutcome)
        XCTAssertEqual(account.subject, scope.subject)
        XCTAssertEqual(library.current.id, notebook.id)
        XCTAssertEqual(try notebook.store.load().blocks.first?.text, "local note")
        XCTAssertFalse(account.isEnabled(.boards))
        XCTAssertFalse(account.isEnabled(.settings))
        account.didSave()
        XCTAssertFalse(account.backupEnabled)
        XCTAssertFalse(account.syncing)
    }
    #endif

    @MainActor
    func testDeletionNoticeFitsNarrowSettingsWithEnlargedText() {
        for language in ["zh-Hans", "zh-Hant", "en"] {
            for result in [CloudLogin.GoogleDeletion.accepted, .unknownOutcome, .unconfirmed] {
                @MainActor func render(_ size: DynamicTypeSize) -> CGFloat {
                    let notice = GoogleDeletionNotice(result: result) {}
                        .environment(\.locale, Locale(identifier: language))
                        .environment(\.dynamicTypeSize, size)
                    let host = UIHostingController(rootView: notice)
                    let fitted = host.sizeThatFits(in: CGSize(width: 320, height: 2048))
                    guard fitted.width > 0, fitted.width <= 321, fitted.height > 0, fitted.height < 2048 else {
                        XCTFail("Invalid card size for \(language), \(result), \(size)")
                        return 0
                    }
                    if size == .accessibility1 {
                        host.view.frame = CGRect(origin: .zero, size: fitted)
                        host.view.layoutIfNeeded()
                        let image = UIGraphicsImageRenderer(size: fitted).image { context in
                            host.view.layer.render(in: context.cgContext)
                        }
                        let attachment = XCTAttachment(image: image)
                        attachment.name = "Google deletion \(language) \(result) \(size)"
                        attachment.lifetime = .keepAlways
                        add(attachment)
                    }
                    return fitted.height
                }
                let standard = render(.large)
                let enlarged = render(.accessibility1)
                XCTAssertGreaterThan(enlarged, standard, "\(language) \(result)")
            }
        }
    }
}
