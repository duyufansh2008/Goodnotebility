"""XCTest identity and exact-merge selection across domain file moves."""
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import pr_tests
import ui_priority
from xctest_sources import first_splits, source_map, suite_name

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

    def test_only_changed_ui_sources_need_hunk_lookups(self):
        ui = self.root / "MilesWriteUITests"
        topic = ui / SUITE / "WritingInk.swift"
        topic.parent.mkdir(parents=True)
        topic.write_text(EXTENSION)
        (ui / "WritingTests.swift").write_text(f"final class {SUITE}: XCTestCase {{}}\n")
        (ui / "Support").mkdir()
        (ui / "Support" / "UITestSupport.swift").write_text("extension XCTestCase {}\n")
        names = b"MilesWriteUITests/WritingTests/WritingInk.swift\0MilesWriteUITests/Support/UITestSupport.swift\0"
        with patch.object(ui_priority, "__file__", str(self.root / "ci" / "ui_priority.py")), \
             patch.object(ui_priority.subprocess, "check_output", side_effect=[names, "@@ -0,0 +4 @@"]) as diff:
            self.assertEqual(ui_priority.changed("a" * 40), {"MilesWriteUITests/WritingTests/testDraw"})
            self.assertEqual(diff.call_count, 2)
            self.assertEqual(diff.call_args.args[0][-1], str(topic.resolve()))

    def test_initial_split_retains_methods_and_checks_without_locking_future_edits(self):
        old = {self.entry: self.entry.read_text().replace("draw()", "XCTAssertTrue(draw())")}
        self.entry.write_text(f"final class {SUITE}: XCTestCase {{}}\n")
        self.topic.write_text(EXTENSION.replace("draw()", "XCTAssertTrue(draw())"))
        self.assertEqual(first_splits(self.root, set(old), old.get), [(SUITE, 1, 1, 1)])
        self.topic.write_text(EXTENSION)
        with self.assertRaisesRegex(ValueError, "Missing assertion"):
            first_splits(self.root, set(old), old.get)
        self.topic.write_text(EXTENSION.replace("testDraw", "testOther"))
        with self.assertRaisesRegex(ValueError, "Lost XCTest"):
            first_splits(self.root, set(old), old.get)
        self.assertEqual(first_splits(self.root, {self.entry, self.topic}, old.get), [])
        self.assertEqual(first_splits(self.root, set(), old.get), [])

    def test_duplicate_or_ambiguous_test_owner_fails_closed(self):
        for text in (EXTENSION, EXTENSION.replace(SUITE, "HomeTests"),
                     EXTENSION.replace("func testDraw()", "public func testHidden()"),
                     EXTENSION.replace("func testDraw()", "func testHidden(_ input: Int)"),
                     EXTENSION + "extension HomeTests {}\n", DRAW,
                     f"final class {SUITE}: XCTestCase {{\n{DRAW}}}\n"):
            with self.subTest(text=text), self.assertRaises(ValueError):
                self.topic.write_text(text)
                source_map(self.root)
        self.entry.unlink()
        self.topic.write_text(EXTENSION)
        with self.assertRaises(ValueError):
            source_map(self.root)

    def test_conditional_test_outside_its_extension_is_not_a_selector(self):
        method = DRAW.replace("testDraw", "testArchive")
        self.topic.write_text(f"extension {SUITE} {{\n}}\n#if DEBUG\n{method}#endif\n")
        with self.assertRaisesRegex(ValueError, "Expected extension"):
            source_map(self.root)
        self.topic.write_text(f"#if DEBUG\nextension {SUITE} {{\n{method}}}\n#endif\n")
        self.assertEqual(source_map(self.root)["WritingTests/testArchive()"], self.topic)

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

    def test_shared_ui_helpers_require_full_if_a_new_suite_is_not_mapped(self):
        base, head, merge = "a" * 40, "b" * 40, "c" * 40
        roots = b"Support\0" + b"".join(f"{name}.swift\0".encode() for name in pr_tests.UI_SUITES)
        for extra in (b"", b"NewFlowTests.swift\0"):
            replies = [f"{merge} {base} {head}".encode(),
                       b"M\0ios/MilesWriteUITests/Support/UITestSupport.swift\0", roots + extra]
            with patch.object(pr_tests, "git", side_effect=replies), patch.object(pr_tests, "owns", return_value=True):
                groups = pr_tests.from_merge(self.root, base, head)
                expected = sorted(f"{pr_tests.UI}/{name}" for name in pr_tests.UI_SUITES)
                self.assertEqual(groups, None if extra else expected)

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
