import Foundation
import XCTest
@testable import MilesWrite

final class LocalizationTests: XCTestCase {
    func testFeatureTablesInBothTranslatedLanguageBundles() throws {
        let examples = [
            ("Assistant", "学习资料", "Study Materials", "學習資料"),
            ("Backup", "恢复为新副本", "Restore as a new copy", "復原為新副本"),
            ("Canvas", "原笔迹", "Original handwriting", "原筆跡"),
            ("Documents", "导出离线课堂笔记", "Export offline class notes", "匯出離線課堂筆記"),
            ("Library", "新建笔记本", "New Notebook", "新增筆記本"),
            ("Questions", "手写原稿", "Original handwriting", "手寫原稿"),
            ("Recording", "普通话", "Mandarin", "普通話"),
            ("Sync", "无法核验 Google Drive 备份。", "The Google Drive backup couldn’t be verified.", "無法驗證 Google Drive 備份。")
        ]
        for language in ["en", "zh-Hant"] {
            let url = try XCTUnwrap(Bundle.main.url(forResource: language, withExtension: "lproj"))
            let bundle = try XCTUnwrap(Bundle(url: url))
            for (table, key, english, traditional) in examples {
                XCTAssertEqual(bundle.localizedString(forKey: key, value: "MISSING", table: table),
                               language == "en" ? english : traditional, "\(language) / \(table)")
            }
            let format = bundle.localizedString(forKey: "正在导入 %lld/%lld · %@", value: "MISSING", table: "Documents")
            XCTAssertEqual(String(format: format, Int64(1), Int64(3), "A"),
                           language == "en" ? "Importing 1 of 3 · A" : "正在匯入 1/3 · A")
        }
    }
}
