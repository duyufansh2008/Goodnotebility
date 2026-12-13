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
        let old = ##"{"pen":2.5,"marker":18,"eraser":26,"angle":30,"style":"钢笔","byStroke":false,"penColor":"#151716","markerColor":"#f4cb37"}"##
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

    func testPDFSelectionAndViewportFit() {
        let pdf = BoardBlock(kind: .pdf, title: "First", frame: CGRect(x: 0, y: 0, width: 600, height: 800))
        let second = BoardBlock(kind: .pdf, title: "Second")
        let image = BoardBlock(kind: .image)
        let documents = [pdf, second, image]
        XCTAssertNil(FilePanelLayout.selected([image], preferred: image.id))
        XCTAssertEqual(FilePanelLayout.selected(documents, preferred: pdf.id)?.id, pdf.id)
        XCTAssertEqual(FilePanelLayout.selected(documents, preferred: image.id)?.id, second.id)
        XCTAssertEqual(FilePanelLayout.scale(item: pdf, viewport: CGSize(width: 412, height: 464)), 0.5, accuracy: 0.001)
        var rotated = pdf
        rotated.rotation = .pi / 2
        XCTAssertEqual(FilePanelLayout.scale(item: rotated, viewport: CGSize(width: 412, height: 464)), 0.375, accuracy: 0.001)
    }

    func testSettingsLanguageBundles() throws {
        for code in ["en", "zh-Hant"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: code, ofType: "lproj"))
            let locale = try XCTUnwrap(Bundle(path: path))
            XCTAssertNotEqual(locale.localizedString(forKey: "导出整个画布", value: "NOT_TRANSLATED", table: "FilePanel"), "NOT_TRANSLATED")
            for key in ["纸张", "性能", "搜索", "账户", "奶黄护眼色", "写下第一笔"] {
                XCTAssertNotEqual(locale.localizedString(forKey: key, value: "NOT_TRANSLATED", table: "Settings"), "NOT_TRANSLATED")
            }
        }
    }
}

extension SettingsTests {
    func testTutorPlacementResetsToCurrentViewportAfterZoom() throws {
        let screen = CGSize(width: 820, height: 1180)
        let viewport = CGRect(x: 150, y: 420, width: 410, height: 590)
        let pose = TutorPose.placed(at: nil, viewport: viewport, zoom: 2, screen: screen)
        XCTAssertTrue(pose.valid)
        let first = pose.projected(viewport, zoom: 2)
        XCTAssertEqual(first.width, 448)
        XCTAssertEqual(first.minX, 12)
        let larger = pose.scaled(1.5, anchor: .center, zoom: 2).projected(viewport, zoom: 2)
        XCTAssertEqual(larger.midX, first.midX)
        XCTAssertEqual(larger.midY, first.midY)
        let moved = CGRect(x: 4800, y: 9200, width: screen.width / 8, height: screen.height / 8)
        let reopened = TutorPose.placed(at: nil, viewport: moved, zoom: 8, screen: screen)
        let projected = reopened.projected(moved, zoom: 8)
        XCTAssertTrue(CGRect(origin: .zero, size: screen).contains(projected))
        XCTAssertEqual(try JSONDecoder().decode(TutorPose.self, from: JSONEncoder().encode(pose)), pose)
    }
}
