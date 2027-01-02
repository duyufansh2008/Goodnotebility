import Foundation
import XCTest
@testable import MilesWrite

extension AssistantTests {
    func testLiveReadAloudControlDescribesTheNextActionAndCurrentPreference() {
        let on = LiveControlPresentation.readAloud(enabled: true)
        let off = LiveControlPresentation.readAloud(enabled: false)
        XCTAssertEqual(on.icon, "speaker.wave.2.fill")
        XCTAssertEqual(on.action, "关闭朗读")
        XCTAssertEqual(on.state, "朗读已开启")
        XCTAssertEqual(off.icon, "speaker.slash")
        XCTAssertEqual(off.action, "开启朗读")
        XCTAssertEqual(off.state, "朗读已关闭")
        XCTAssertEqual(on.identifier, off.identifier)
        XCTAssertNotEqual(on.action, off.action)
        XCTAssertNotEqual(on.state, off.state)
    }

    func testLiveInputControlDescribesTheKeyboardWithoutClaimingMicActivity() {
        let shown = LiveControlPresentation.input(keyboardShown: true)
        let hidden = LiveControlPresentation.input(keyboardShown: false)
        XCTAssertEqual(shown.icon, "mic.fill")
        XCTAssertEqual(shown.action, "改用语音输入")
        XCTAssertEqual(shown.state, "键盘输入已展开")
        XCTAssertEqual(hidden.icon, "keyboard")
        XCTAssertEqual(hidden.action, "改用键盘输入")
        XCTAssertEqual(hidden.state, "键盘输入已收起")
        XCTAssertEqual(shown.identifier, hidden.identifier)
        XCTAssertNotEqual(shown.identifier, LiveControlPresentation.readAloud(enabled: true).identifier)
        // A typed request may have temporarily hidden the keyboard. Both
        // states describe the input surface, not permission or live audio.
        XCTAssertFalse(hidden.state.contains("麦克风"))
        XCTAssertFalse(hidden.state.contains("正在听"))
    }

    func testLiveControlAccessibilityTranslationsAreInBothLanguageBundles() throws {
        let examples = [
            ("关闭朗读", "Turn off read-aloud", "關閉朗讀"),
            ("开启朗读", "Turn on read-aloud", "開啟朗讀"),
            ("朗读已开启", "Read-aloud on", "朗讀已開啟"),
            ("朗读已关闭", "Read-aloud off", "朗讀已關閉"),
            ("改用语音输入", "Switch to voice input", "改用語音輸入"),
            ("改用键盘输入", "Switch to typing", "改用鍵盤輸入"),
            ("键盘输入已展开", "Keyboard input open", "鍵盤輸入已展開"),
            ("键盘输入已收起", "Keyboard input closed", "鍵盤輸入已收起")
        ]
        for language in ["en", "zh-Hant"] {
            let url = try XCTUnwrap(Bundle.main.url(forResource: language, withExtension: "lproj"))
            let bundle = try XCTUnwrap(Bundle(url: url))
            for (key, english, traditional) in examples {
                XCTAssertEqual(bundle.localizedString(forKey: key, value: "MISSING", table: "Assistant"),
                               language == "en" ? english : traditional)
            }
        }
    }
}
