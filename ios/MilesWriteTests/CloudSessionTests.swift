import XCTest
@testable import MilesWrite

final class CloudSessionTests: XCTestCase {
    func testControlDeadlinesAndCookiesRemainSpecificToTheSession() throws {
        let native = try CloudTransport.prepare(path: "drive-token", method: "POST", body: nil, payload: nil,
                                                native: true, subject: "owner", controlTimeout: .seconds(15))
        XCTAssertFalse(native.request.httpShouldHandleCookies)
        XCTAssertNil(native.request.value(forHTTPHeaderField: "X-Write-Subject"))
        XCTAssertEqual(native.request.timeoutInterval, 20)
        XCTAssertEqual(native.deadline, Duration.seconds(15))

        let session = try CloudTransport.prepare(path: "session", method: "GET", body: nil, payload: nil,
                                                 native: false, subject: "owner", controlTimeout: .seconds(15))
        XCTAssertTrue(session.request.httpShouldHandleCookies)
        XCTAssertEqual(session.request.value(forHTTPHeaderField: "X-Write-Subject"), "owner")
        XCTAssertEqual(session.request.timeoutInterval, 8)
        XCTAssertEqual(session.deadline, Duration.seconds(8))

        let payload = Data("{}".utf8)
        let journal = try CloudTransport.prepare(path: "journal", method: "POST", body: nil, payload: payload,
                                                 native: false, subject: "", controlTimeout: .seconds(15))
        XCTAssertNil(journal.deadline)
        XCTAssertNil(journal.request.value(forHTTPHeaderField: "X-Write-Subject"))
        XCTAssertEqual(journal.request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(journal.request.httpBody, payload)
    }

    func testAppleSubjectRequiresTheCurrentlyBoundOwner() throws {
        let raw = Data(#"{"subject":"apple:workspace"}"#.utf8)
        let identity = try JSONDecoder().decode(CloudLogin.Identity.self, from: raw)
        XCTAssertThrowsError(try identity.validatedSubject(appleSubject: nil))
        XCTAssertThrowsError(try identity.validatedSubject(appleSubject: "apple:other"))
        XCTAssertEqual(try identity.validatedSubject(appleSubject: "apple:workspace"), "apple:workspace")
    }

    @MainActor
    func testScopeKeepsTheCheckpointButRequiresRenewedConsentAcrossLogin() {
        let root = FileManager.default.temporaryDirectory
        let id = UUID()
        let a = DriveSyncScope(subject: "one", sessionExpiry: 1, stateDirectory: root)
        let renewed = DriveSyncScope(subject: "one", sessionExpiry: 2, stateDirectory: root)
        let other = DriveSyncScope(subject: "two", sessionExpiry: 1, stateDirectory: root)
        XCTAssertEqual(a.checkpointURL(for: id), renewed.checkpointURL(for: id))
        XCTAssertNotEqual(a.consent(for: id), renewed.consent(for: id))
        XCTAssertNotEqual(a.checkpointURL(for: id), other.checkpointURL(for: id))
        XCTAssertNotEqual(a.exclusionKey(id), other.exclusionKey(id))
        XCTAssertNotEqual(a.guestHintKey, other.guestHintKey)
        XCTAssertNotEqual(a.preferenceKey, other.preferenceKey)
        XCTAssertNotEqual(a.syncKey(.boards), a.syncKey(.settings))
    }

    func testSupersededReceiptsCannotMarkTheBoardOrSettingsClean() {
        var feed = DriveChangeFeed()
        let current = UUID()
        feed.observe(CloudArchive(), after: nil, current: current)
        let previous = feed.generation
        feed.cursor = "cursor"
        feed.observe(CloudArchive(), after: "cursor", current: current)
        feed.confirmActive("home", observed: previous)
        feed.confirmPreferences(observed: previous)
        XCTAssertNil(feed.cleanActiveID)
        XCTAssertFalse(feed.cleanPreferences)

        let latest = feed.generation
        feed.confirmActive("home", observed: latest)
        feed.confirmPreferences(observed: latest)
        XCTAssertEqual(feed.cleanActiveID, "home")
        XCTAssertTrue(feed.cleanPreferences)
        feed.invalidate()
        XCTAssertFalse(feed.isFresh)
        XCTAssertEqual(feed.cursor, "cursor")
        feed.stopShelf()
        XCTAssertNil(feed.cursor)
        feed.observe(CloudArchive(), after: nil, current: current)
        XCTAssertNil(feed.cleanActiveID)
        XCTAssertFalse(feed.cleanPreferences)
    }
}
