import SwiftUI
import UIKit
import XCTest
@testable import MilesWrite

extension CloudTests {
    func testNewDevicePreferencesPreserveLocalDefaultsAndOlderSnapshots() throws {
        let suite = "DrivePreferenceDisclosure." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var preferences = DrivePreferences(defaults: defaults)
        let writing = try XCTUnwrap(preferences.writing)
        XCTAssertEqual(preferences.appearance, "system")
        XCTAssertFalse(preferences.fingerDrawing)
        XCTAssertTrue(preferences.shapes)
        XCTAssertTrue(preferences.hover)
        XCTAssertTrue(preferences.prediction)
        XCTAssertFalse(preferences.lowPower)
        XCTAssertEqual(writing.pencilTap, PencilChoice.system.rawValue)
        XCTAssertEqual(writing.pencilSqueeze, PencilChoice.system.rawValue)
        XCTAssertEqual(writing.pressure, PencilPressure.standard.rawValue)
        XCTAssertFalse(writing.focusPrompt)
        XCTAssertTrue(writing.summonAssistant)
        XCTAssertFalse(writing.metalInk)
        XCTAssertFalse(writing.performanceMeter)
        XCTAssertEqual(writing.readerFontSize, 19)
        XCTAssertEqual(writing.journalLanguage, JournalLanguage.system.rawValue)

        // Old snapshots do not have a writing section. Missing values may not
        // silently turn off local sampling or reset the student's reading size.
        preferences.writing = nil
        preferences.appearance = "dark"
        defaults.set(true, forKey: "meter")
        defaults.set(25.0, forKey: "readerFontSize")
        let restored = try JSONDecoder().decode(DrivePreferences.self, from: JSONEncoder().encode(preferences))
        try restored.install(defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: "writeAppearance"), "dark")
        XCTAssertEqual(defaults.double(forKey: "readerFontSize"), 25)
        XCTAssertTrue(defaults.bool(forKey: "meter"))
    }

    @MainActor
    func testDrivePreferenceDisclosureFitsNarrowWindowsAndGrowsWithDynamicType() {
        for language in ["zh-Hans", "zh-Hant", "en"] {
            @MainActor func render(_ size: DynamicTypeSize) -> CGFloat {
                let control = SettingsCard { DrivePreferenceControl(enabled: .constant(true)) }
                    .environment(\.locale, Locale(identifier: language))
                    .environment(\.dynamicTypeSize, size)
                    .environment(\.colorScheme, .light)
                let host = UIHostingController(rootView: control)
                let fitted = host.sizeThatFits(in: CGSize(width: 320, height: 2048))
                XCTAssertLessThanOrEqual(fitted.width, 321, language)
                let toggleOnly = SettingsCard {
                    Toggle(isOn: .constant(true)) { Text("同步常用偏好", tableName: "Sync") }
                }
                .environment(\.locale, Locale(identifier: language))
                .environment(\.dynamicTypeSize, size)
                let labelSize = UIHostingController(rootView: toggleOnly).sizeThatFits(in: CGSize(width: 320, height: 2048))
                XCTAssertGreaterThan(fitted.height, labelSize.height, language)
                guard fitted.width > 0, fitted.width <= 321, fitted.height > 0, fitted.height < 2048 else {
                    XCTFail("Invalid settings card size for \(language)")
                    return 0
                }
                host.view.frame = CGRect(origin: .zero, size: fitted)
                host.view.layoutIfNeeded()
                let image = UIGraphicsImageRenderer(size: fitted).image { context in
                    host.view.layer.render(in: context.cgContext)
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = "Drive preference scope \(language) \(size)"
                attachment.lifetime = .keepAlways
                add(attachment)
                return fitted.height
            }
            let standard = render(.large)
            let enlarged = render(.accessibility1)
            XCTAssertGreaterThan(enlarged, standard, language)
        }
    }
}
