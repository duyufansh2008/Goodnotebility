"""Exercise the runner setup without touching a Mac or downloading packages."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class MacCache(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.volume = self.root / "CI-Storage" / "runner"
        self.volume.mkdir(parents=True)
        self.env_file = self.root / "env"
        self.script = self.root / "cache.sh"
        self.script.write_text((ROOT / "tools/ci/mac-cache.sh").read_text().replace(
            "/Volumes/CI-Storage", str(self.volume.parent)))
        self.env = dict(os.environ, PATH=f"{self.root}:{os.environ['PATH']}", HOME=str(self.root),
                        GITHUB_ACTIONS="true", RUNNER_OS="macOS", RUNNER_ARCH="ARM64",
                        RUNNER_TOOL_CACHE=str(self.volume), RUNNER_TEMP=str(self.volume),
                        GITHUB_WORKSPACE=str(self.volume), GITHUB_REF="refs/heads/main",
                        GITHUB_ENV=str(self.env_file), SYS_GIB="14", CI_GIB="20")
        for tool, script in {
            "sleep": 'touch "$HOME/waited"',
            "mount": 'echo "fixture on ${RUNNER_TOOL_CACHE%/*} (apfs)"',
            "df": '''n=$CI_GIB
if [ "$2" = "$HOME" ]; then
  n=$SYS_GIB
  if [ -f "$HOME/waited" ]; then n=${RECOVERED_GIB:-$n}; fi
fi
echo "Filesystem Blocks Used Available"
echo "fixture 0 0 $((n * 1024 * 1024))"''',
            "python3": 'test "$1" = tools/ci/mac_host_preflight.py'
        }.items():
            f = self.root / tool
            f.write_text("#!/bin/sh\nset -eu\n" + script + "\n")
            f.chmod(0o700)

    def prepare(self, target, **env):
        self.env_file.unlink(missing_ok=True)
        (self.volume / "goodnotebility-outputs").unlink(missing_ok=True)
        result = subprocess.run(["bash", str(self.script), target], text=True, capture_output=True,
                                env={**self.env, **env})
        self.messages = result.stdout
        if result.returncode:
            self.assertFalse(self.env_file.exists(), result.stderr)
            return None
        return dict(line.split("=", 1) for line in self.env_file.read_text().splitlines())

    def test_minimal_shared_requires_exact_scripts_and_does_not_retry_assertions(self):
        script = self.script.read_text()
        function = script[script.index("minimal_shared()"):script.index("web_sample()")]
        command = function.split("expected='", 1)[1].split("'")[0]
        for tool in ("node", "bun"):
            path = self.root / tool
            path.write_text("""#!/bin/sh
if [ "$1" = -p ]; then echo "$COMMAND"; exit; fi
echo "$@" >> "$HOME/called"
if [ "$1" = --no-install ] && [ -n "$FAIL" ]; then echo "$FAIL" >&2; exit 47; fi
""")
            path.chmod(0o700)
        for cmd, failure, expected in ((command, "", 0), (command + " && extra", "", 1),
                                       (command, "Cannot find package", 1), (command, "fixture mismatch", 47)):
            record = self.root / "called"
            record.unlink(missing_ok=True)
            result = subprocess.run(["bash", "-c", function + "\nminimal_shared"], cwd=self.root,
                                    env={**self.env, "COMMAND": cmd, "FAIL": failure}, capture_output=True)
            self.assertEqual(result.returncode, expected, result.stderr)
            if cmd == command:
                self.assertEqual(record.read_text().splitlines(), [
                    "ios/ci/icons.mjs --check", "ios/ci/journal.mjs --check", "ios/ci/tutor.mjs --check",
                    "--no-install ios/ci/check-ink-model.ts"])
            else:
                self.assertFalse(record.exists())

    def test_reserves_and_physical_location(self):
        self.assertIsNotNone(self.prepare("device"))
        other = self.volume / "symlink"
        other.symlink_to(self.root, target_is_directory=True)
        for env in [dict(CI_GIB="19"), dict(SYS_GIB="13"), dict(RUNNER_TEMP=str(other)),
                    dict(GITHUB_WORKSPACE=str(self.root)), dict(RUNNER_ARCH="X64")]:
            with self.subTest(env=env):
                self.assertIsNone(self.prepare("device", **env))

    def test_warns_about_optional_storage_without_blocking_normal_builds(self):
        for amount in (89, 90):
            self.prepare("device", CI_GIB=str(amount))
            self.assertEqual("::warning::" in self.messages, amount == 89)

    def test_recovers_transient_disk_pressure(self):
        self.assertIsNotNone(self.prepare("simulator", SYS_GIB="13", RECOVERED_GIB="14"))
        self.assertTrue((self.root / "waited").exists())

    def test_only_simulator_pool_can_start_at_ten_gib(self):
        env = dict(SYS_GIB="10", CI_GIB="30", MILES_SIM_POOL="true")
        self.assertIsNotNone(self.prepare("simulator", **env))
        self.assertIsNone(self.prepare("device", **env))
        self.assertIsNone(self.prepare("simulator", **{**env, "SYS_GIB": "9"}))
        self.assertIsNone(self.prepare("simulator", **{**env, "MILES_SIM_POOL": "false"}))

    def test_cleanup_is_scoped_to_new_physical_output_directories(self):
        prior = self.volume / "dist"
        prior.mkdir()
        (prior / "keep").touch()
        self.prepare("device")
        (self.volume / "ios/build").mkdir(parents=True)
        (self.volume / "node_modules").symlink_to(prior)
        (self.volume / "public").symlink_to(self.root)
        (self.root / "search-v1").mkdir()
        with (self.volume / "goodnotebility-outputs").open("a") as stream:
            stream.write("../search-v1\n")
        for _ in range(2):
            subprocess.run(["bash", str(self.script), "cleanup"], env=self.env, check=True)
        self.assertFalse((self.volume / "ios/build").exists())
        self.assertTrue((prior / "keep").exists())
        self.assertTrue((self.volume / "node_modules").is_symlink())
        self.assertTrue((self.root / "search-v1").exists())

    def test_distinct_scopes_and_outputs(self):
        main = self.prepare("simulator")
        review = self.prepare("simulator", GITHUB_REF="refs/pull/3/merge")
        device = self.prepare("device")
        self.assertIn("/main/", main["MILES_SIMULATOR_CACHE"])
        self.assertIn("/review/", review["MILES_SIMULATOR_CACHE"])
        self.assertNotIn("MILES_SIMULATOR_CACHE", device)
        self.assertNotIn("MILES_DEVICE_CACHE", self.prepare("split"))
        self.assertNotEqual(main["MILES_SIMULATOR_CACHE"], device["MILES_DEVICE_CACHE"])
        self.assertEqual(main["MILES_PACKAGE_CACHE_PATH"], device["MILES_PACKAGE_CACHE_PATH"])
        for env in (main, review, device):
            for value in env.values():
                self.assertTrue(Path(value).is_relative_to(self.volume))


if __name__ == "__main__":
    unittest.main()
