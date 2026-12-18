"""覆盖实际模板、常见遗漏和语言检查。"""

import unittest
from pathlib import Path

from check_pr import check

TEMPLATE = (Path(__file__).resolve().parents[2] / ".github/PULL_REQUEST_TEMPLATE.md").read_text(encoding="utf-8")
TITLE = "【iPad 端】【修复】重新打开笔记时保留缩放比例"
BODY = """## 1. 修改范围
iPad 画板里的 PDF 笔记。
## 2. 为什么修改
重新打开时总会回到原始比例。
## 3. 修改内容与效果
- **改动** 保存并恢复上次的缩放比例。
- **实际效果** 重新打开后保留原比例。
## 4. 测试与验证
运行 `python3 test.py` 通过，未做真机测试。
## 5. 风险与兼容性
旧笔记没有记录时仍用原始比例。
## 6. 其他说明
无
"""


class CheckDescription(unittest.TestCase):
    def test_filled_template(self):
        self.assertEqual(check(TITLE, BODY), [])
        filled = TEMPLATE
        for line in BODY.splitlines():
            if line.startswith("## "):
                marker = line
            elif line.startswith("- **"):
                prefix, value = line.rsplit(" ", 1)
                filled = filled.replace(prefix, prefix + " " + value)
            else:
                filled = filled.replace(marker, marker + "\n" + line)
        self.assertEqual(check(TITLE, filled.replace("\n", "\r\n")), [])

    def test_expected_effect(self):
        body = BODY.replace("实际效果", "预期效果").replace("运行 `python3 test.py` 通过", "本机缺少开发环境")
        self.assertEqual(check(TITLE, body), [])

    def test_missing_content(self):
        for body in ("", TEMPLATE, BODY.replace("修改范围", "其他说明"),
                     BODY.replace("## 1. 修改范围", "## 2. 为什么修改\n## 1. 修改范围"),
                     BODY.replace("## 6. 其他说明", "## 5. 风险与兼容性"),
                     BODY.replace("修改范围", "范围"), BODY.replace("实际效果", "效果")):
            with self.subTest(body=body):
                self.assertTrue(check(TITLE, body))

    def test_each_field_requires_visible_text(self):
        for line in BODY.splitlines():
            if not line.startswith("## "):
                value = line.split("** ")[-1]
                with self.subTest(value=value):
                    self.assertTrue(check(TITLE, BODY.replace(value, "<!-- 填写内容 -->")))

    def test_omissions_and_language(self):
        for value in ("无", "待填写", "内容待补充", "TODO", "僅測試舊筆記", "Fix the zoom level",
                      "中文 Fix the zoom level when reopening a document",
                      "`仅有命令`", "![截图](image.png)", "\n```\n仅有代码\n```"):
            with self.subTest(value=value):
                self.assertTrue(check(TITLE, BODY.replace("重新打开后保留原比例。", value)))

    def test_title(self):
        for title in ("", "【修复】Restore zoom", "Fix zoom", "恢復筆記縮放比例", "【優化】保留缩放比例", "待填写"):
            with self.subTest(title=title):
                self.assertTrue(check(title, BODY))
