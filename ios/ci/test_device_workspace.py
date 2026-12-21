"""Exercise package.sh verify in a disposable tree without Xcode, pods or credentials."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


class DeviceWorkspace(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.volume = self.root / "CI-Storage"
        self.tools = self.volume / "runner tools"
        self.tools.mkdir(parents=True)
        self.alias = self.root / "tool alias"
        self.alias.symlink_to(self.tools, target_is_directory=True)
        self.script = self.root / "ci/package.sh"
        self.script.parent.mkdir()
        self.script.write_text(Path(__file__).with_name("package.sh").read_text().replace(
            "/Volumes/CI-Storage", str(self.volume)))
        (self.root / "Podfile.lock").touch()
        for name, body in {
            "ci/source-revision.sh": "echo 123",
            "git": "exit 0",
            "pod": """if [ "$1" = install ]; then
  mkdir -p MilesWrite.xcworkspace Pods/Pods.xcodeproj
  touch MilesWrite.xcworkspace/contents.xcworkspacedata Pods/Pods.xcodeproj/project.pbxproj Pods/Manifest.lock
fi""",
            "ditto": "exit 0",
            "rsync": "exit 0",
            "rm": 'touch "$HOME/cleanup"',
            "python3": """if [ "$1" = ci/cached_xcodebuild.py ]; then
  printf '%s\\n' "$@"
  exit 42
fi""",
        }.items():
            tool = self.root / name
            tool.write_text("#!/bin/sh\nset -eu\n" + body + "\n")
            tool.chmod(0o700)

    def verify(self, cache, tools=None):
        env = dict(PATH=f"{self.root}:{os.defpath}", HOME=str(self.root),
                   RUNNER_TOOL_CACHE=str(tools or self.alias), MILES_DEVICE_CACHE=str(cache))
        return subprocess.run(["/bin/bash", self.script, "verify"], env=env, text=True, capture_output=True)

    def test_cold_and_warm_build_pass_the_same_physical_paths(self):
        for scope in ("main", "review"):
            relative = Path("Goodnotebility/v1") / scope / "Xcode-27C47/device"
            physical = self.tools / relative
            for root in (self.alias, self.tools):
                result = self.verify(root / relative, root)
                self.assertEqual(result.returncode, 42, result.stderr)
                args = result.stdout.splitlines()
                self.assertEqual("Reusing CocoaPods workspace" in args, root == self.tools)
                self.assertEqual(args[args.index("-workspace") + 1], str(physical / "device/MilesWrite.xcworkspace"))
                self.assertEqual(args[args.index("-derivedDataPath") + 1], str(physical / "DerivedData"))
                self.assertIn("CODE_SIGNING_ALLOWED=NO", args)

    def test_reject_unexpected_root_or_scope_before_cleanup(self):
        other = self.root / "other"
        other.mkdir()
        for tools, scope in [(other, "review"), (self.alias, "other"), (self.alias, "review/../main")]:
            cache = tools / "Goodnotebility/v1" / scope / "Xcode-27C47/device"
            self.assertEqual(self.verify(cache, tools).returncode, 1)
            self.assertFalse((self.root / "cleanup").exists())

    def test_reject_project_links_before_creating_or_cleaning_the_workspace(self):
        cache = self.alias / "Goodnotebility/v1/review/Xcode-27C47/device"
        other = self.volume / "unrelated"
        other.mkdir()
        for link in (self.alias / "Goodnotebility", cache.parent, cache, cache / "DerivedData",
                     cache / "device", cache / "device/MilesWrite.xcworkspace"):
            with self.subTest(link=link):
                link.parent.mkdir(parents=True, exist_ok=True)
                link.symlink_to(other, target_is_directory=True)
                self.assertEqual(self.verify(cache).returncode, 1)
                self.assertFalse((self.root / "cleanup").exists())
                self.assertEqual(list(other.iterdir()), [])
                link.unlink()
