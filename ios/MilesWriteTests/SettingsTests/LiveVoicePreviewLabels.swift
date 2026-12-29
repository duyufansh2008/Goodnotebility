import Foundation
import XCTest
@testable import MilesWrite

extension SettingsTests {
    @MainActor
    func testLiveVoicePreviewControlsDistinguishPurposeAndPlayback() throws {
        let selected = LiveVoicePreviewControl(language: .zh, sampleStyle: .system)
        let downloaded = LiveVoicePreviewControl(language: .zh, sampleStyle: .lesson)
        let reading = LiveVoicePreviewControl(language: .zh, sampleStyle: nil)
        XCTAssertFalse(selected.comparing)
        XCTAssertFalse(downloaded.comparing)
        XCTAssertTrue(reading.comparing)
        XCTAssertEqual(selected.identifier, downloaded.identifier)
        XCTAssertNotEqual(selected.identifier, reading.identifier)
        XCTAssertEqual(selected.title(playing: false), String(localized: "试听所选音色", table: "Settings"))
        XCTAssertEqual(selected.title(playing: true), String(localized: "停止音色试听", table: "Settings"))
        XCTAssertEqual(reading.title(playing: false),
                       String(localized: "试听读法 · \(LiveNarration.zh.title)", table: "Settings"))
        XCTAssertEqual(reading.title(playing: true),
                       String(localized: "停止读法试听 · \(LiveNarration.zh.title)", table: "Settings"))
        for playing in [true, false] {
            XCTAssertEqual(downloaded.title(playing: playing), selected.title(playing: playing))
            XCTAssertNotEqual(selected.title(playing: playing), reading.title(playing: playing))
        }
        XCTAssertNotEqual(reading.title(playing: false), reading.title(playing: true))
        XCTAssertNotEqual(selected.title(playing: false), selected.title(playing: true))

        // A sample of the same language must not illuminate the unrelated
        // Mandarin preview. Only the true owner offers Stop.
        XCTAssertTrue(selected.matchesPlayback(active: true, example: .zh, comparing: false))
        XCTAssertFalse(reading.matchesPlayback(active: true, example: .zh, comparing: false))
        XCTAssertFalse(selected.matchesPlayback(active: true, example: .zh, comparing: true))
        XCTAssertTrue(reading.matchesPlayback(active: true, example: .zh, comparing: true))
        XCTAssertFalse(reading.matchesPlayback(active: false, example: .zh, comparing: true))
        XCTAssertFalse(reading.matchesPlayback(active: true, example: .en, comparing: true))

        // Changing the comparison style never changes a deliberately selected
        // system or downloaded voice; without an override the comparison
        // uses exactly the reading style picked by the user.
        for style in [LiveVoicePreview.lesson, .original, .system] {
            XCTAssertEqual(selected.playbackStyle(comparisonStyle: style), .system)
            XCTAssertEqual(downloaded.playbackStyle(comparisonStyle: style), .lesson)
            for language in [LiveNarration.zh, .en, .yue] {
                let comparison = LiveVoicePreviewControl(language: language, sampleStyle: nil)
                XCTAssertEqual(comparison.playbackStyle(comparisonStyle: style), style)
                XCTAssertEqual(comparison.title(playing: false),
                               String(localized: "试听读法 · \(language.title)", table: "Settings"))
                XCTAssertEqual(comparison.title(playing: true),
                               String(localized: "停止读法试听 · \(language.title)", table: "Settings"))
            }
        }
    }

    func testVoicePreviewPurposeTranslationsAreInAppBundles() throws {
        let examples = [
            ("试听所选音色", "Preview selected voice", "試聽所選音色"),
            ("停止音色试听", "Stop voice preview", "停止音色試聽"),
            ("试听读法 · %@", "Preview %@ reading", "試聽讀法 · %@"),
            ("停止读法试听 · %@", "Stop %@ reading preview", "停止讀法試聽 · %@")
        ]
        for language in ["en", "zh-Hant"] {
            let url = try XCTUnwrap(Bundle.main.url(forResource: language, withExtension: "lproj"))
            let bundle = try XCTUnwrap(Bundle(url: url))
            for (key, english, traditional) in examples {
                XCTAssertEqual(bundle.localizedString(forKey: key, value: "MISSING", table: "Settings"),
                               language == "en" ? english : traditional)
            }
        }
    }
}
