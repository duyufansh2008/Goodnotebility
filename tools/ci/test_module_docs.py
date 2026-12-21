"""Check maintained entry points against the committed tree, including path case."""
from pathlib import Path, PurePosixPath
import posixpath
import re
import subprocess
import unittest
from urllib.parse import unquote, urlsplit

ROOT = Path(__file__).resolve().parents[2]
INDEX = {"AGENTS.md", "ios/AGENTS.md", "docs/architecture.md", "docs/module-boundaries.md",
         "docs/parallel-development.md", "docs/compatibility.md", "docs/testing.md",
         "docs/macos-runner.md"}


def local_links(document, text):
    for link in re.findall(r"\]\(([^)\s]+)\)", text):
        parts = urlsplit(link)
        if not parts.scheme and not parts.netloc and parts.path:
            yield posixpath.normpath(posixpath.join(posixpath.dirname(document), unquote(parts.path)))


class ModuleDocs(unittest.TestCase):
    def test_relative_links(self):
        self.assertEqual(list(local_links("docs/a.md", "[入口](../AGENTS.md#标题) [站点](https://example.org) "
                                           "[锚点](#内部) [目录](../ios/) [资源](a%20b)")),
                         ["AGENTS.md", "ios", "docs/a b"])

    def test_entry_points_and_local_guides(self):
        tracked = set(subprocess.check_output(["git", "ls-files", "-z"], cwd=ROOT).decode().split("\0"))
        paths = tracked | {str(parent) for p in tracked for parent in PurePosixPath(p).parents}
        guides = {p for p in tracked if p.startswith("ios/MilesWrite") and p.endswith("/AGENTS.md")}
        for name in sorted(INDEX | guides):
            with self.subTest(path=name):
                self.assertIn(name, tracked)
                text = (ROOT / name).read_text(encoding="utf-8")
                self.assertTrue(text.startswith("# "))
                for link in local_links(name, text):
                    self.assertIn(link, paths, f"{name}: {link}")
                if name in guides:
                    for swift in re.findall(r"`([A-Za-z0-9_/]+\.swift)`", text):
                        path = posixpath.join(posixpath.dirname(name), swift)
                        self.assertIn(path, tracked, f"{name}: {path}")
        modules = {p.split("/")[2] for p in tracked
                   if p.startswith("ios/MilesWrite/") and p.endswith(".swift") and p.count("/") == 3}
        index = (ROOT / "docs/module-boundaries.md").read_text(encoding="utf-8")
        for name in modules:
            self.assertIn(f"(../ios/MilesWrite/{name}/)", index, f"未登记模块 {name}")


if __name__ == "__main__":
    unittest.main()
