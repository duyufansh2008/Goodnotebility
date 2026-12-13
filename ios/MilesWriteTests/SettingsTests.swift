import XCTest
import SwiftUI
@testable import MilesWrite

final class SettingsTests: XCTestCase {
    func testLegacyPapersAndAllPatternToneCombinations() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let names = ["白纸", "横线", "方格", "点阵", "护眼纸", "深色纸"]
        for (name, paper) in zip(names, Paper.allCases) {
            let data = try encoder.encode(name)
            XCTAssertEqual(try decoder.decode(Paper.self, from: data), paper)
            XCTAssertEqual(try decoder.decode(String.self, from: encoder.encode(paper)), name)
        }
        for pattern in Paper.Pattern.allCases {
            for tone in Paper.Tone.allCases {
                let value = Paper(pattern: pattern, tone: tone)
                XCTAssertEqual(try decoder.decode(Paper.self, from: encoder.encode(value)), value)
            }
        }
        XCTAssertThrowsError(try decoder.decode(Paper.self, from: Data(#"{"pattern":"unknown","tone":"白色"}"#.utf8)))
    }

    func testAppearanceAndBrushSettings() throws {
        XCTAssertNil(Paper.appearanceScheme("system"))
        XCTAssertEqual(Paper.appearanceScheme("dark"), .dark)
        XCTAssertEqual(Paper.appearanceScheme("light"), .light)
        let tools = ToolSettings()
        XCTAssertEqual(tools.width(.pen), 3)
        XCTAssertEqual(tools.width(.marker), 15)
        XCTAssertEqual(tools.width(.eraser), 26)
        XCTAssertEqual(tools.width(.text), 20)
        XCTAssertEqual(tools.penColor, "#000000")
        XCTAssertEqual(tools.markerColor, "#f1d53c")
        XCTAssertEqual(tools.angle, 35)
        XCTAssertTrue(tools.valid)
        let old = #"{"pen":2.5,"marker":18,"eraser":26,"angle":30,"style":"钢笔","byStroke":false,"penColor":"#151716","markerColor":"#f4cb37"}"#
        let legacy = try JSONDecoder().decode(ToolSettings.self, from: Data(old.utf8))
        XCTAssertTrue(legacy.valid)
        XCTAssertEqual(legacy.width(.text), 20)
    }

    func testRefreshMeasuresDisplayIntervals() {
        XCTAssertEqual(SettingsSample([]).frames, 0)
        let sample = SettingsSample([.infinity, .nan, -5, 0] + Array(repeating: 1.0 / 60, count: 20) + [0.08])
        XCTAssertEqual(sample.frames, 21)
        XCTAssertEqual(sample.p95, 1.0 / 60, accuracy: 0.00001)
        XCTAssertEqual(sample.fps, 51)
    }

    func testSettingsLanguageBundles() throws {
        for code in ["en", "zh-Hant"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: code, ofType: "lproj"))
            let locale = try XCTUnwrap(Bundle(path: path))
            for key in ["纸张", "性能", "搜索", "账户", "奶黄护眼色", "写下第一笔"] {
                XCTAssertNotEqual(locale.localizedString(forKey: key, value: "NOT_TRANSLATED", table: "Settings"), "NOT_TRANSLATED")
            }
        }
    }
}
