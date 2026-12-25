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

    @MainActor
    func testPagedPatternsMatchOriginalPixelsAcrossZoomPanAndAppearance() throws {
        for pattern in [Paper.Pattern.dots, .lines, .grid] {
            try XCTContext.runActivity(named: "Paper \(pattern)") { _ in
                try assertPagedPatternMatchesOriginalPixels(pattern)
            }
        }
    }

    @MainActor
    private func assertPagedPatternMatchesOriginalPixels(_ pattern: Paper.Pattern) throws {
        // A fixed device-pixel window keeps even the 8× zoom case small.
        func pixels(_ draw: (CGContext) -> Void) throws -> Data {
            let width = 320, height = 320
            let g = try XCTUnwrap(CGContext(data: nil, width: width, height: height,
                                            bitsPerComponent: 8, bytesPerRow: width * 4,
                                            space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            g.setFillColor(gray: 0.35, alpha: 1)
            g.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
            draw(g)
            return Data(bytes: try XCTUnwrap(g.data), count: g.bytesPerRow * height)
        }

        let cases: [(CGPoint, CGFloat, CGFloat, UIUserInterfaceStyle, Paper.Tone)] = [
            (CGPoint(x: 3.25, y: 5.5), 0.25, 1, .light, .cream), // Entire page + margins, like a thumbnail
            (CGPoint(x: -420.375, y: -642.625), 0.713, 2, .dark, .auto), // Last row and right edge
            (CGPoint(x: -12.25, y: -46.375), 1, 3, .light, .auto),
            (CGPoint(x: -175.5, y: -183.125), 8, 3, .dark, .black)
        ]
        for (origin, zoom, displayScale, style, tone) in cases {
            let rect = CGRect(origin: origin, size: CGSize(width: NotePages.size.width * zoom,
                                                           height: NotePages.size.height * zoom))
            let paper = Paper(pattern: pattern, tone: tone)
            let traits = UITraitCollection(userInterfaceStyle: style)
            let actual = try pixels { g in
                g.scaleBy(x: displayScale, y: displayScale)
                NotePages.paint(paper, in: rect, context: g, traits: traits)
            }
            // Independent reference: append each mark to the transformed context directly.
            let expected = try pixels { g in
                g.scaleBy(x: displayScale, y: displayScale)
                g.setFillColor(paper.background.resolvedColor(with: traits).cgColor)
                g.fill(rect)
                g.clip(to: rect)
                g.translateBy(x: rect.minX, y: rect.minY)
                let scale = rect.width / NotePages.size.width
                g.scaleBy(x: scale, y: scale)
                if pattern == .dots {
                    g.setFillColor(paper.marks.resolvedColor(with: traits).cgColor)
                    for y in stride(from: CGFloat(24), to: NotePages.size.height, by: 24) {
                        for x in stride(from: CGFloat(24), to: NotePages.size.width, by: 24) {
                            g.addEllipse(in: CGRect(x: x - 1.1, y: y - 1.1, width: 2.2, height: 2.2))
                        }
                    }
                    g.fillPath()
                } else {
                    g.setStrokeColor(paper.marks.resolvedColor(with: traits).cgColor)
                    g.setLineWidth(0.85)
                    for y in stride(from: CGFloat(24), to: NotePages.size.height, by: 24) {
                        g.move(to: CGPoint(x: 0, y: y))
                        g.addLine(to: CGPoint(x: NotePages.size.width, y: y))
                    }
                    if pattern == .grid {
                        for x in stride(from: CGFloat(24), to: NotePages.size.width, by: 24) {
                            g.move(to: CGPoint(x: x, y: 0))
                            g.addLine(to: CGPoint(x: x, y: NotePages.size.height))
                        }
                    }
                    g.strokePath()
                }
            }
            XCTAssertEqual(actual, expected, "pattern=\(pattern), zoom=\(zoom), scale=\(displayScale), tone=\(tone)")
        }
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
        XCTAssertEqual(sample.p99, 0.08, accuracy: 0.00001)
    }

    func testTutorialNamesMatchCurrentControlsAndDeletionIsPermanent() throws {
        let markup = TutorialChapter.markup.instructions
        XCTAssertTrue(markup.contains("导入文件（可拖入 PDF 或图片）"))
        XCTAssertTrue(markup.contains("保留整份作一份讲义"))
        XCTAssertFalse(markup.contains("导入本机文件"))
        let keep = TutorialChapter.keep.instructions
        XCTAssertTrue(keep.contains("保存可编辑备份"))
        XCTAssertTrue(keep.contains("备份与恢复"))
        XCTAssertTrue(keep.contains("备份到文件夹（含 iCloud Drive）"))
        XCTAssertTrue(keep.contains("从备份恢复为副本"))
        let deletion = "题目和复习记录将被移除，且不可恢复；白板上的笔迹会保留。"
        for code in ["en", "zh-Hant"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: code, ofType: "lproj"))
            let locale = try XCTUnwrap(Bundle(path: path))
            for chapter in TutorialChapter.allCases {
                XCTAssertNotEqual(locale.localizedString(forKey: chapter.instructions, value: "NOT_TRANSLATED", table: "Settings"),
                                  "NOT_TRANSLATED", "\(code) tutorial \(chapter.rawValue)")
            }
            XCTAssertNotEqual(locale.localizedString(forKey: deletion, value: "NOT_TRANSLATED", table: nil), "NOT_TRANSLATED")
        }
    }

    func testSettingsLanguageBundles() throws {
        for code in ["en", "zh-Hant"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: code, ofType: "lproj"))
            let locale = try XCTUnwrap(Bundle(path: path))
            for key in ["保存可编辑备份", "备份与恢复", "预览备份或恢复为副本"] {
                XCTAssertNotEqual(locale.localizedString(forKey: key, value: "NOT_TRANSLATED", table: "FilePanel"), "NOT_TRANSLATED")
            }
            for key in ["纸张", "性能", "搜索", "账户", "奶黄护眼色", "写下第一笔", "开发者选项", "关于与帮助", "账户与备份", "画板与助教"] {
                XCTAssertNotEqual(locale.localizedString(forKey: key, value: "NOT_TRANSLATED", table: "Settings"), "NOT_TRANSLATED")
            }
        }
    }
}

extension SettingsTests {
    func testTutorialDistinguishesNewInstallFromAnUpgradeWithoutReadingNotes() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let suite = "TutorialTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { defaults.removePersistentDomain(forName: suite); try? fm.removeItem(at: root) }

        XCTAssertEqual(TutorialLaunch.prepare(defaults: defaults, root: root), .pending)
        // The first library and launch marker can appear before the sheet is visible.
        try Data().write(to: root.appending(path: "Library.json"))
        defaults.set(["launch"], forKey: "deviceEvents.v1")
        XCTAssertEqual(TutorialLaunch.prepare(defaults: defaults, root: root), .pending)
        TutorialLaunch.didShow(defaults: defaults)
        XCTAssertEqual(TutorialLaunch.prepare(defaults: defaults, root: root), .seen)

        defaults.removePersistentDomain(forName: suite)
        XCTAssertEqual(TutorialLaunch.prepare(defaults: defaults, root: root), .established)
        try fm.removeItem(at: root.appending(path: "Library.json"))
        XCTAssertEqual(TutorialLaunch.prepare(defaults: defaults, root: root), .established)
        for name in ["Notebook.mwpk", "Workspaces"] {
            defaults.removePersistentDomain(forName: suite)
            let evidence = root.appending(path: name)
            try Data().write(to: evidence)
            XCTAssertEqual(TutorialLaunch.prepare(defaults: defaults, root: root), .established)
            try fm.removeItem(at: evidence)
        }
        let markers: [(String, Any)] = [("nativePrivacyNoticeSeen", true), ("deviceEvents.v1", ["launch"])]
        for (key, value) in markers {
            defaults.removePersistentDomain(forName: suite)
            defaults.set(value, forKey: key)
            XCTAssertEqual(TutorialLaunch.prepare(defaults: defaults, root: root), .established)
        }
    }

    func testFirstPhoneInputHonorsDeviceInstallEvidenceAndExplicitPreferences() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = "FirstPhoneInput." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        func apply(_ offer: TutorialLaunch.State, phone: Bool = true) {
            TutorialLaunch.configureInitialInput(offer: offer, isPhone: phone, defaults: defaults, root: root, domain: suite)
        }
        func stored(_ key: String) -> Bool? { defaults.persistentDomain(forName: suite)?[key] as? Bool }

        apply(.seen)
        apply(.established)
        apply(.pending, phone: false)
        XCTAssertNil(stored("fingerDrawing"))
        XCTAssertNil(stored("practiceFinger"))

        // A persisted pending offer is not sufficient evidence of a new phone.
        for marker in ["Library.json", "Notebook.mwpk", "Workspaces"] {
            let url = root.appending(path: marker)
            try Data().write(to: url)
            apply(.pending)
            XCTAssertNil(stored("fingerDrawing"))
            XCTAssertNil(stored("practiceFinger"))
            try FileManager.default.removeItem(at: url)
        }
        defaults.set(false, forKey: "fingerDrawing")
        apply(.pending)
        XCTAssertEqual(stored("fingerDrawing"), false)
        XCTAssertEqual(stored("practiceFinger"), true)
        defaults.removeObject(forKey: "fingerDrawing")
        defaults.set(false, forKey: "practiceFinger")
        apply(.pending)
        XCTAssertEqual(stored("fingerDrawing"), true)
        XCTAssertEqual(stored("practiceFinger"), false)
    }

    func testTutorialBookmarkResumesWithoutChangingTheFirstOffer() throws {
        let suite = "TutorialBookmarkTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(TutorialBookmark.start(firstVisit: false, defaults: defaults), .write)
        defaults.set(TutorialLaunch.State.seen.rawValue, forKey: TutorialLaunch.key)
        for chapter in TutorialChapter.allCases {
            TutorialBookmark.save(chapter, defaults: defaults)
            XCTAssertEqual(TutorialBookmark.start(firstVisit: false, defaults: defaults), chapter)
            XCTAssertEqual(TutorialBookmark.start(firstVisit: true, defaults: defaults), .write)
        }
        // Merely visiting the last lesson is not the same as tapping Done.
        XCTAssertEqual(TutorialBookmark.start(firstVisit: false, defaults: defaults), .keep)
        TutorialBookmark.clear(defaults: defaults)
        XCTAssertEqual(TutorialBookmark.start(firstVisit: false, defaults: defaults), .write)
        XCTAssertNil(defaults.object(forKey: TutorialBookmark.key))
        XCTAssertEqual(defaults.string(forKey: TutorialLaunch.key), TutorialLaunch.State.seen.rawValue)

        defaults.set(999, forKey: TutorialBookmark.key)
        XCTAssertEqual(TutorialBookmark.start(firstVisit: false, defaults: defaults), .write)
    }

    func testNotebookPDFScopeNeverGuessesFromViewport() throws {
        let selectedPDF = BoardBlock(kind: .pdf, title: "Handout")
        let selectedImage = BoardBlock(kind: .image, title: "Photo")
        let pages = NotePages(sheets: [.init(), .init()])
        if case .notebook(let scope) = try NotebookPDFExport.scope(pages: pages, selected: selectedPDF) {
            XCTAssertEqual(scope, pages)
        } else {
            XCTFail("A paged notebook must export the whole notebook even when an attachment is selected")
        }
        if case .attachment(let scope) = try NotebookPDFExport.scope(pages: nil, selected: selectedPDF) {
            XCTAssertEqual(scope.id, selectedPDF.id)
        } else {
            XCTFail("Only the explicitly selected document may be exported from an infinite board")
        }
        XCTAssertThrowsError(try NotebookPDFExport.scope(pages: nil, selected: nil))
        XCTAssertThrowsError(try NotebookPDFExport.scope(pages: nil, selected: selectedImage))
    }
}
