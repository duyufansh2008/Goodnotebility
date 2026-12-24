import SwiftUI
import UIKit
import XCTest
@testable import MilesWrite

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
