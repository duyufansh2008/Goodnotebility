"""Keep the server's reviewed browser inputs covered by both sets of checks."""
import posixpath
import re
import unittest

import pr_scope


class WebScope(unittest.TestCase):
    def test_backup_and_journal_inputs_have_imports_and_server_coverage(self):
        # Witnesses for the current import edges. Never infer a narrower scope
        # from these strings or assume an absent import means a safe deletion.
        imports = {
            "server/access.mjs": ("src/ink/ink.ts", "shared/journal-layout.ts"),
            "shared/journal-layout.ts": ("src/ink/lasso.ts", "src/ink/ink.ts", "shared/releases.ts"),
            "src/ink/ink.ts": ("src/assistant/intelligent-answer.ts", "src/documents/documents.ts",
                               "shared/board-text.ts", "src/render/raster.ts", "src/locales/i18n.ts"),
            "src/documents/documents.ts": ("src/voice/recording.ts", "src/canvas/rotation.ts",
                                           "shared/assistant-artifacts.ts"),
            "shared/releases.ts": ("shared/board-text.ts",),
            "src/storage/board-file.ts": ("shared/board-text.ts",),
            "src/text/text.ts": ("shared/board-text.ts", "src/text/canvas-math.ts", "src/text/rich-text.ts"),
            "src/text/rich-text.ts": ("src/text/math-syntax.ts",),
            "src/text/canvas-math.ts": ("src/text/canvas-math-renderer.ts",),
        }
        for owner, inputs in imports.items():
            source = (pr_scope.ROOT / owner).read_text()
            for path in inputs:
                with self.subTest(owner=owner, path=path):
                    relative = posixpath.relpath(path, posixpath.dirname(owner))
                    if not relative.startswith("../"):
                        relative = "./" + relative
                    stem = re.escape(relative.removesuffix(".ts"))
                    self.assertRegex(source, rf"""(?:from\s*|import\(\s*)['"]{stem}(?:\.ts)?['"]""")
                    self.assertTrue((pr_scope.ROOT / path).is_file())
                    for status in ("A", "M", "D"):
                        self.assertEqual(pr_scope.scope([(status, path)]), pr_scope.WEB_CHECKS)

    def test_validation_has_no_import_of_the_text_renderer(self):
        for name in ("src/ink/ink.ts", "src/storage/board-file.ts", "shared/releases.ts"):
            self.assertNotIn("/text/text", (pr_scope.ROOT / name).read_text())
        contract = (pr_scope.ROOT / "shared/board-text.ts").read_text()
        self.assertNotRegex(contract, r"(?m)^\s*(?:import\b|export\b.*\bfrom\b)")

    def test_other_browser_features_and_native_prompts_keep_their_own_routes(self):
        for path in ("src/text/MathText.svelte", "src/render/brush.ts", "src/canvas/navigation.ts",
                     "src/assistant/AssistantPanel.svelte"):
            self.assertEqual(pr_scope.scope([("M", path)]), pr_scope.BROWSER)
        self.assertEqual(pr_scope.scope([("M", "shared/tutor-prompts.json")]),
                         pr_scope.NATIVE | pr_scope.WEB_CHECKS)
        self.assertEqual(pr_scope.scope([("M", "src/voice/recording.ts"),
                                         ("M", "ios/MilesWrite/Storage/Recording.swift")]),
                         pr_scope.NATIVE | pr_scope.WEB_CHECKS)
