"""Check the same routing decision on a PR merge and on a first-parent main push."""
import json
import plistlib
import unittest
from unittest.mock import patch

import pr_scope
from xcode_metadata import PROJECT, SCHEMES

CATALOG = "ios/MilesWrite/Localizable.xcstrings"
SCHEME = sorted(SCHEMES)[0]
TOOLS = [("A", "tools/agents/graphify_hooks.py"), ("M", ".gitignore"), ("M", "AGENTS.md"),
         ("M", "tools/ci/pr_scope.py"), ("D", "tools/ci/retired.py"), ("D", "tools/ci/test_retired.py")]
BASE, HEAD = "a" * 40, "b" * 40


def catalog(*keys):
    return json.dumps({"sourceLanguage": "zh-Hans", "strings": dict.fromkeys(keys, {})}).encode()


def project(version, **settings):
    return plistlib.dumps({"rootObject": "P", "objects": {
        "P": {"isa": "PBXProject", "buildConfigurationList": "L", "attributes": {"LastUpgradeCheck": version}},
        "L": {"isa": "XCConfigurationList", "buildConfigurations": ["C"]},
        "C": {"isa": "XCBuildConfiguration", "buildSettings": settings},
    }})


def scheme(plan="Core", extra=""):
    return (f'<Scheme><BuildAction/><TestAction><TestPlans><TestPlanReference reference="{plan}"/>'
            f'</TestPlans></TestAction>{extra}</Scheme>').encode()


class Metadata(unittest.TestCase):
    def check(self, pairs, native, *, extra=(), mode="100644"):
        diff = [("M", path) for path in pairs] + list(extra)

        def git(command, *args):
            if command == "ls-tree":
                return b"".join(f"{mode} blob {HEAD}\t{p}\0".encode() for p in pairs)
            self.assertEqual(command, "show")
            rev, name = args[0].split(":", 1)
            return pairs[name][(BASE, HEAD).index(rev)]

        for push in (False, True):
            with self.subTest(push=push, extra=extra), patch.object(pr_scope, "git", side_effect=git):
                lanes, proof = pr_scope.checked_scope(diff, BASE, HEAD, main_push=push)
                self.assertEqual(lanes & pr_scope.NATIVE, native)
                self.assertEqual(proof, "simulator" not in native)
                if CATALOG in pairs:
                    self.assertIn("shared", lanes)
                if PROJECT in pairs or SCHEME in pairs:
                    self.assertIn("ci", lanes)

    def test_project_reformat_and_new_translations_keep_device_build(self):
        path = "$(inherited) @executable_path/Frameworks"
        self.check({PROJECT: (project("1600", LD_RUNPATH_SEARCH_PATHS=path),
                              project("2730", LD_RUNPATH_SEARCH_PATHS=path.split(), STRING_CATALOG_GENERATE_SYMBOLS="YES")),
                    SCHEME: (scheme(), scheme(extra='<AnalyzeAction buildConfiguration="Debug"/>')),
                    CATALOG: (catalog("first"), catalog("first", "second"))}, {"device"}, extra=TOOLS)

    def test_translation_and_tools_do_not_boot_an_ipad(self):
        self.check({CATALOG: (catalog("title"), catalog("title"))}, set())
        self.check({CATALOG: (catalog(), catalog("title"))}, {"device"}, extra=TOOLS)
        for push in (False, True):
            for diff in (TOOLS, [("M", "AGENTS.md")]):
                self.assertFalse(pr_scope.checked_scope(diff, BASE, HEAD, main_push=push)[0] & pr_scope.NATIVE)

    def test_unknown_or_runtime_changes_preserve_native_testing(self):
        for pairs in ({PROJECT: (project("1600"), project("2730", IPHONEOS_DEPLOYMENT_TARGET="18.0"))},
                      {PROJECT: (project("1600"), b"bad plist")},
                      {SCHEME: (scheme(), scheme("Other"))},
                      {SCHEME: (scheme(), scheme(extra="<LaunchAction><PreActions/></LaunchAction>"))},
                      {CATALOG: (catalog("key"), catalog())},
                      {CATALOG: (catalog(), b"bad json")}):
            self.check(pairs, pr_scope.NATIVE)
        self.check({CATALOG: (catalog(), catalog())}, pr_scope.NATIVE, mode="120000")
        for path in ("ios/MilesWrite/Canvas/CanvasController.swift", "ios/MilesWrite/Storage/BoardStore.swift",
                     "ios/MilesWriteUITests/HomeTests.swift", "ios/TestPlans/CoreTests.xctestplan",
                     "ios/StudyWidget/StudyWidget.swift", "shared/tutor-prompts.json"):
            self.check({CATALOG: (catalog(), catalog())}, pr_scope.NATIVE, extra=[("M", path)])
        for state in ("D", "A", "T"):
            self.assertIn("simulator", pr_scope.checked_scope([(state, CATALOG)], BASE, HEAD)[0])
