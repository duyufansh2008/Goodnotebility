"""Exercise approval-independent preparation on temporary data, never publish."""
import json
from pathlib import Path
import shutil
import tempfile
import unittest

import batch_rules
import changelog
import pr_scope


class Notes(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory()
        self.addCleanup(workspace.cleanup)
        self.root = Path(workspace.name)
        for name in ("ios", "web", "development", "server"):
            (self.root / "changes" / name).mkdir(parents=True)
        for name in ("ios/CHANGELOG.md", "CHANGELOG.md"):
            path = self.root / name
            path.parent.mkdir(exist_ok=True)
            path.write_text("# 历史\n\n## 未发布\n- 旧条目\n\n## 1.0.0\n- 已发布\n")

    def note(self, platform, identifier, text, ext="md"):
        path = self.root / "changes" / platform / (identifier * 32 + "." + ext)
        path.write_text(text)
        return path

    def test_sorted_repeatable_release_with_legacy_notes_and_separate_platforms(self):
        self.note("ios", "d", "第二项\n")
        self.note("ios", "a", "第一项\n")
        self.note("development", "b", "构建环境\n")
        self.note("server", "c", "文件服务\n")
        for platform in ["ios", "server", "development"]:
            path = self.root / ("ios/CHANGELOG.md" if platform == "ios" else "CHANGELOG.md")
            changelog.prepare(self.root, platform, "2.0.0-rc.1", "2026-12-21")
            original = path.read_text()
            self.assertTrue(original.endswith("## 1.0.0\n- 已发布\n"))
            self.assertEqual(original.count("- 旧条目"), 1)
            if platform == "ios":
                self.assertIn("## 2.0.0-rc.1 · 2026-12-21\n- 第一项\n- 第二项\n- 旧条目", original)
            elif platform == "server":
                self.assertIn("## 未发布\n\n- 旧条目\n\n## 服务端 2.0.0-rc.1 · 2026-12-21\n- 文件服务", original)
            else:
                self.assertIn("## 开发 2.0.0-rc.1 · 2026-12-21\n- 构建环境\n- 旧条目", original)
            changelog.prepare(self.root, platform, "2.0.0-rc.1", "2026-12-21")
            self.assertEqual(path.read_text(), original)
            self.assertFalse(changelog.inventory(self.root)[platform])
        self.note("ios", "e", "新改进\n")
        with self.assertRaises(ValueError):
            changelog.prepare(self.root, "ios", "2.0.0-rc.1", "2026-12-21")
        archived = next((self.root / "changes/ios/2.0.0-rc.1").iterdir())
        archived.write_text("篡改旧说明\n")
        with self.assertRaises(ValueError):
            changelog.inventory(self.root)

    def test_malformed_or_duplicate_data(self):
        self.note("ios", "a", "有效\n")
        # Keep the uppercase case distinct from the existing "a" on case-insensitive APFS.
        for platform, key, text in [("server", "a", "重复 ID\n"), ("ios", "b", "有效\n"),
                                    ("ios", "C", "无效名称\n"), ("ios", "d", "- 标记\n"),
                                    ("ios", "e", "首行\n次行\n"), ("ios", "f", "\n")]:
            path = self.note(platform, key, text)
            with self.subTest(path=path), self.assertRaises(ValueError):
                changelog.inventory(self.root)
            path.unlink()
        link = self.root / "changes/ios" / ("1" * 32 + ".md")
        link.symlink_to(self.root / "CHANGELOG.md")
        with self.assertRaises(ValueError):
            changelog.inventory(self.root)
        link.unlink()
        for version, day in [("../escape", "2026-12-21"), ("1.0.0", "2026-12-21"), ("1.2.3", "2026-02-30")]:
            with self.assertRaises(ValueError):
                changelog.prepare(self.root, "ios", version, day)

    def test_web_snapshot_preserves_ids_order_and_translations(self):
        for name in ["shared/releases.ts", "src/locales/journal.ts", "ios/ci/journal.mjs",
                     "ios/MilesWrite/JournalReleases.json", "package.json"]:
            dest = self.root / name
            dest.parent.mkdir(exist_ok=True, parents=True)
            shutil.copyfile(changelog.ROOT / name, dest)
        bundle = self.root / "ios/MilesWrite/JournalReleases.json"
        old = json.loads(bundle.read_text())
        data = {"title": ["标题", "標題", "Title"], "body": ["正文", "內文", "Text\nwith \"quotes\""]}
        self.note("web", "a", json.dumps(data), "json")
        changelog.prepare(self.root, "web", "2.0.0", "2026-12-22")
        new = json.loads(bundle.read_text())
        self.assertEqual(new["items"][1]["english"], "December 22, 2026")
        self.assertEqual(new["items"][2]["traditional"], "標題")
        self.assertEqual(new["items"][3]["english"], data["body"][2])
        self.assertEqual([x["id"] for x in old["items"][2:]], [x["id"] for x in new["items"][4:]])
        self.assertEqual(new["items"][2]["id"], new["newestRelease"])
        self.note("web", "b", '{"title":[],"body":[]}', "json")
        with self.assertRaises(ValueError):
            changelog.inventory(self.root)

    def test_only_native_notes_can_accompany_eligible_swift(self):
        source = "ios/MilesWrite/App/HomeCopy.swift"
        for platform in ["ios", "development"]:
            note = f"changes/{platform}/" + "a" * 32 + ".md"
            self.assertEqual(batch_rules.policy([source, note]), "batch")
            self.assertEqual(batch_rules.policy(["ios/MilesWrite/Storage/BoardStore.swift", note]), "full")
            self.assertEqual(batch_rules.policy([note]), "direct")
            self.assertEqual(pr_scope.scope([("M", source), ("A", note)]), pr_scope.NATIVE)
            self.assertTrue(pr_scope.maintenance_only([("M", "tools/ci/pr_scope.py"), ("A", note)]))
        for bad in ["changes/ios/README.md", "changes/ios/" + "a" * 32 + ".py", "changes/web/" + "f" * 32 + ".json"]:
            self.assertEqual(batch_rules.policy([source, bad]), "direct")
