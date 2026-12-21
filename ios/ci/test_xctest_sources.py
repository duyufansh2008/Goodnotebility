"""XCTest identity and exact-merge selection across domain file moves."""
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import pr_tests
import ui_priority
from xctest_sources import source_map, suite_name

SUITE = "WritingTests"
DRAW = "    @MainActor\n    func testDraw() async throws {\n        draw()\n    }\n"
EXTENSION = f"extension {SUITE} {{\n{DRAW}}}\n"


class XCTestSources(unittest.TestCase):
    def setUp(self):
        directory = TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.entry = self.root / "WritingTests.swift"
        self.topic = self.root / SUITE / "WritingInk.swift"
        self.topic.parent.mkdir()
        self.entry.write_text(f"final class {SUITE}: XCTestCase {{\n{DRAW}}}\n")

    def test_move_preserves_selector_and_ui_priority(self):
        before = source_map(self.root)
        self.entry.write_text(f"final class {SUITE}: XCTestCase {{}}\n")
        self.topic.write_text(EXTENSION)
        after = source_map(self.root)
        self.assertEqual(set(before), set(after))
        self.assertEqual(after, {"WritingTests/testDraw()": self.topic})
        owner = suite_name(self.topic.relative_to(self.root))
        self.assertEqual(ui_priority.affected(owner, EXTENSION, "@@ -0,0 +4 @@"),
                         {"MilesWriteUITests/WritingTests/testDraw"})

    def test_duplicate_or_ambiguous_test_owner_fails_closed(self):
        for text in (EXTENSION, EXTENSION.replace(SUITE, "HomeTests"),
                     EXTENSION + "extension HomeTests {}\n", DRAW,
                     f"final class {SUITE}: XCTestCase {{\n{DRAW}}}\n"):
            with self.subTest(text=text), self.assertRaises(ValueError):
                self.topic.write_text(text)
                source_map(self.root)
        self.entry.unlink()
        self.topic.write_text(EXTENSION)
        with self.assertRaises(ValueError):
            source_map(self.root)

    def test_shared_helpers_cannot_hide_test_cases(self):
        support = self.root / "Support/UITestSupport.swift"
        support.parent.mkdir()
        support.write_text("extension XCTestCase {}\n")
        self.assertEqual(set(source_map(self.root)), {"WritingTests/testDraw()"})
        support.write_text(EXTENSION)
        with self.assertRaises(ValueError):
            source_map(self.root)
        self.assertEqual(set(pr_tests.select(["ios/MilesWriteUITests/Support/UITestSupport.swift"])),
                         {"MilesWriteUITests/" + suite for suite in pr_tests.UI_SUITES})
        self.assertIsNone(pr_tests.select(["ios/MilesWriteTests/Support/Shared.swift"]))

    def test_new_extension_must_belong_to_the_right_target_and_suite_in_the_tested_merge(self):
        base, head, merge = "a" * 40, "b" * 40, "c" * 40
        path = "ios/MilesWriteUITests/WritingTests/WritingInk.swift"
        def selection(status=b"A", body=EXTENSION, member=True):
            replies = [f"{merge} {base} {head}".encode(), status + b"\0" + path.encode() + b"\0", body.encode()]
            with patch.object(pr_tests, "git", side_effect=replies) as git, \
                 patch.object(pr_tests, "owns", return_value=member) as owns:
                groups = pr_tests.from_merge(self.root, base, head)
                if groups:
                    git.assert_called_with(self.root, "show", f"{merge}:{path}")
                    owns.assert_called_once_with(self.root, git, merge,
                                                 {path: "MilesWriteUITests",
                                                  "ios/MilesWriteUITests/WritingTests.swift": "MilesWriteUITests"})
                return groups
        for status in (b"A", b"M"):
            self.assertEqual(selection(status), ["MilesWriteUITests/WritingTests"])
        self.assertIsNone(selection(member=False))
        self.assertIsNone(selection(body=EXTENSION.replace(SUITE, "HomeTests")))
        for status in (b"D", b"T"):
            self.assertIsNone(selection(status))
        self.assertEqual(set(pr_tests.select([path, path.replace("WritingInk", "WritingText")])),
                         {"MilesWriteUITests/" + suite for suite in pr_tests.UI_SUITES})
        for unknown in ("ios/MilesWriteTests/SearchTests/OCR.swift", "ios/MilesWriteTests/NewTests/A.swift",
                        "ios/MilesWriteUITests/BoardTests/UI.swift", "ios/MilesWriteTests/BoardTests/sub/A.swift"):
            self.assertIsNone(pr_tests.select([unknown]))
