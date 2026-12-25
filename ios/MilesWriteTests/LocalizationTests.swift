import Foundation
import XCTest
@testable import MilesWrite

final class LocalizationTests: XCTestCase {
    func testFeatureTablesInBothTranslatedLanguageBundles() throws {
        let examples = [
            ("Assistant", "学习资料", "Study Materials", "學習資料"),
            ("Backup", "恢复为新副本", "Restore as a new copy", "復原為新副本"),
            ("Canvas", "原笔迹", "Original handwriting", "原筆跡"),
            ("Canvas", "书写画板", "Writing canvas", "書寫畫板"),
            ("Canvas", "直尺已打开", "Ruler on", "直尺已打開"),
            ("Canvas", "直尺已关闭", "Ruler off", "直尺已關閉"),
            ("Canvas", "移动工具栏", "Move toolbar", "移動工具列"),
            ("Canvas", "拖到屏幕边缘，或选择停靠方向", "Drag to a screen edge or choose a docking position.", "拖到螢幕邊緣，或選擇停靠方向"),
            ("Canvas", "本机空间不足。请保留当前笔记，腾出空间后重试。",
             "This device is out of space. Keep this notebook open, free up space, then retry.",
             "本機空間不足。請保留目前的筆記，騰出空間後重試。"),
            ("Documents", "导出离线课堂笔记", "Export offline class notes", "匯出離線課堂筆記"),
            ("Documents", "这次导入未完成。请在当前笔记重新选择文件。",
             "The import didn’t finish. Select the file again in the current note.", "這次匯入未完成。請在目前的筆記重新選擇檔案。"),
            ("Library", "新建笔记本", "New Notebook", "新增筆記本"),
            ("Questions", "手写原稿", "Original handwriting", "手寫原稿"),
            ("Questions", "展开题目", "Expand Problem", "展開題目"),
            ("Recording", "选择这道题的录音", "Choose a recording for this question", "選擇這道題的錄音"),
            ("Recording", "普通话", "Mandarin", "普通話"),
            ("Recording", "本机空间不足。请保留当前笔记，腾出空间后重试。",
             "This device is out of space. Keep this notebook open, free up space, then retry.",
             "本機空間不足。請保留目前的筆記，騰出空間後重試。"),
            ("Recording", "留在本笔记", "Stay in this note", "留在本筆記"),
            ("Recording", "仍然离开", "Leave anyway", "仍然離開"),
            ("Search", "已打开整本笔记", "Opened the whole notebook", "已打開整本筆記"),
            ("Settings", "接力只传递画板标识和查看位置。两台设备需先同步同一画板。",
             "Handoff sends only the board ID and viewing position. Sync the board on both devices first.",
             "接力只傳遞畫板識別碼和檢視位置。兩台裝置需先同步相同畫板。"),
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
