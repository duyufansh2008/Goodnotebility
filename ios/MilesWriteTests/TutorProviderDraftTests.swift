import Foundation
import XCTest
@testable import MilesWrite

@MainActor
final class TutorProviderDraftTests: XCTestCase {
    func testCancelAndFailedSaveLeaveTheRealLocalRouteAndRevisionUnchanged() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scope = TutorVault.scope(subject: suite, personal: true)
        TutorModelChoice.apple.save(scope, defaults: defaults)
        let originalRevision = TutorModelChoice.revision(scope, defaults: defaults)
        var trial = TutorProviderDraft(scope: scope, defaults: defaults)
        XCTAssertTrue(trial.choose(.custom, in: scope, defaults: defaults))
        XCTAssertEqual(trial.selected, .custom)
        XCTAssertTrue(trial.pendingCustom)
        XCTAssertFalse(trial.mayEnableWeb(in: scope, defaults: defaults))
        XCTAssertEqual(TutorModelChoice.read(scope, defaults: defaults), .apple)
        XCTAssertEqual(TutorModelChoice.revision(scope, defaults: defaults), originalRevision)
        let route = TutorModelChoice.read(scope, defaults: defaults).route(apple: { "local" }, custom: { "remote" })
        XCTAssertEqual(route, "local")

        // Credentials/configuration must really save before the provider can switch.
        struct SaveFailure: Error {}
        XCTAssertThrowsError(try trial.activateCustom(in: scope, defaults: defaults) { throw SaveFailure() })
        XCTAssertTrue(trial.pendingCustom)
        XCTAssertEqual(TutorModelChoice.read(scope, defaults: defaults), .apple)
        XCTAssertEqual(TutorModelChoice.revision(scope, defaults: defaults), originalRevision)

        // Close the trial without calling activateCustom; reopen the actual stored preference.
        var reopened = TutorProviderDraft(scope: scope, defaults: defaults)
        XCTAssertEqual(reopened.selected, .apple)
        XCTAssertFalse(reopened.pendingCustom)
        XCTAssertTrue(reopened.choose(.custom, in: scope, defaults: defaults))
        var prepared = false
        try reopened.activateCustom(in: scope, defaults: defaults) {
            XCTAssertEqual(TutorModelChoice.read(scope, defaults: defaults), .apple)
            prepared = true
        }
        XCTAssertTrue(prepared)
        XCTAssertEqual(TutorModelChoice.read(scope, defaults: defaults), .custom)
        XCTAssertNotEqual(TutorModelChoice.revision(scope, defaults: defaults), originalRevision)
        XCTAssertTrue(reopened.mayEnableWeb(in: scope, defaults: defaults))
    }

    func testExistingRemotePreferenceRemainsUsableAndLocalSwitchInvalidatesOtherTrials() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scope = TutorVault.scope(subject: suite, personal: true)
        let other = TutorVault.scope(subject: suite + "-other", personal: true)
        var first = TutorProviderDraft(scope: scope, defaults: defaults)
        XCTAssertEqual(first.selected, .custom)
        // Existing custom profile edits do not rotate the provider revision.
        let before = TutorModelChoice.revision(scope, defaults: defaults)
        try first.activateCustom(in: scope, defaults: defaults) {}
        XCTAssertEqual(TutorModelChoice.revision(scope, defaults: defaults), before)
        var obsolete = first
        XCTAssertTrue(first.choose(.apple, in: scope, defaults: defaults))
        XCTAssertEqual(TutorModelChoice.read(scope, defaults: defaults), .apple, "Stopping the remote route remains immediate")
        XCTAssertFalse(obsolete.isCurrent(in: scope, defaults: defaults))
        XCTAssertFalse(obsolete.mayEnableWeb(in: scope, defaults: defaults))
        XCTAssertThrowsError(try obsolete.activateCustom(in: scope, defaults: defaults) {
            XCTFail("A stale window must not write credentials or enable a route")
        })
        XCTAssertFalse(first.choose(.custom, in: other, defaults: defaults))
        XCTAssertEqual(TutorModelChoice.read(other, defaults: defaults), .custom)
        XCTAssertTrue(first.choose(.custom, in: scope, defaults: defaults))
        // Even an A→B→A choice by another window invalidates the original trial.
        TutorModelChoice.custom.save(scope, defaults: defaults)
        TutorModelChoice.apple.save(scope, defaults: defaults)
        XCTAssertFalse(first.isCurrent(in: scope, defaults: defaults))
        XCTAssertThrowsError(try first.activateCustom(in: scope, defaults: defaults) {
            XCTFail("An old presentation must not activate the remote route after another switch")
        })
    }

    func testDraftDoesNotRestoreAnExplicitlyDisabledOrRevokedWebGrant() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scope = TutorVault.scope(subject: suite, personal: true)
        TutorModelChoice.apple.save(scope, defaults: defaults)
        let permissions = TutorPermissions(defaults: defaults)
        let receiver = TutorPermissions.relayWebReceiver(URL(string: "https://fixture.invalid/v1")!)
        permissions.setWeb(true, scope: scope, receiver: receiver, afterVerification: true)
        XCTAssertNotNil(permissions.confirmedWeb(scope: scope, receiver: receiver))
        var preview = TutorProviderDraft(scope: scope, defaults: defaults)
        XCTAssertTrue(preview.choose(.custom, in: scope, defaults: defaults))
        XCTAssertFalse(preview.mayEnableWeb(in: scope, defaults: defaults))
        permissions.setWeb(false, scope: scope, receiver: receiver)
        let disabledRevision = permissions.webRevision(scope: scope, receiver: receiver)
        XCTAssertNil(permissions.confirmedWeb(scope: scope, receiver: receiver))
        // Discarding a provider draft cannot undo an immediate permission action.
        var reopened = TutorProviderDraft(scope: scope, defaults: defaults)
        XCTAssertEqual(reopened.selected, .apple)
        XCTAssertEqual(permissions.webRevision(scope: scope, receiver: receiver), disabledRevision)
        permissions.revoke(scope)
        let revokedEpoch = permissions.epoch(scope)
        XCTAssertTrue(reopened.choose(.custom, in: scope, defaults: defaults))
        try reopened.activateCustom(in: scope, defaults: defaults) {}
        XCTAssertEqual(permissions.epoch(scope), revokedEpoch)
        XCTAssertNil(permissions.confirmedWeb(scope: scope, receiver: receiver))
    }
}
