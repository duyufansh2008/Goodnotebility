import hashlib
from pathlib import Path
import tempfile
import unittest

import archive


class ArchiveCacheTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name).resolve()
        self.src = self.root / "public.zip"
        self.dst = self.root / "artifacts" / "sherpa"
        self.src.write_bytes(b"public-archive")
        self.hash = hashlib.sha256(self.src.read_bytes()).hexdigest()

    def copy(self):
        return archive.transfer(self.src, self.dst, 14, self.hash)

    def test_good_copy_and_cold_miss(self):
        self.assertTrue(self.copy())
        self.assertEqual(self.dst.read_bytes(), b"public-archive")
        self.src.unlink()
        with self.assertRaises(FileNotFoundError):
            self.copy()

    def test_same_size_replacement_and_oversize_not_admitted(self):
        self.assertTrue(self.copy())
        for bad in (b"X"*14, b"XX", b"X"*15):
            self.src.write_bytes(bad)
            self.assertFalse(self.copy())
            self.assertEqual(self.dst.read_bytes(), b"public-archive")
        self.assertEqual(list(self.dst.parent.iterdir()), [self.dst])

    def test_symlink_input_or_directory_never_followed(self):
        other = self.root / "other"
        self.src.rename(other)
        self.src.symlink_to(other)
        with self.assertRaises(OSError):
            self.copy()
        self.assertFalse(self.dst.exists())
        self.src.unlink()
        other.rename(self.src)
        self.dst.parent.rmdir()
        self.dst.parent.symlink_to(self.root, target_is_directory=True)
        with self.assertRaises(ValueError):
            self.copy()

    def test_warm_mac_keeps_its_existing_native_cache(self):
        cache = self.root / 'swiftpm'
        self.assertFalse(archive.has_local_downloads(cache))
        (cache/'repositories').mkdir(parents=True)
        self.assertFalse(archive.has_local_downloads(cache))
        (cache/'repositories'/'already-downloaded').mkdir()
        self.assertTrue(archive.has_local_downloads(cache))

    def test_scope_and_exact_sha(self):
        sha = "a"*40
        env = dict(GITHUB_SHA=sha, GITHUB_REF="refs/heads/main",
                   GITHUB_EVENT_NAME="workflow_dispatch", RUNNER_OS="macOS")
        self.assertTrue(archive.eligible(env, sha))
        for mut in ({"GITHUB_EVENT_NAME":"pull_request"}, {"GITHUB_EVENT_NAME":"pull_request_target"},
                    {"GITHUB_EVENT_NAME":"push"}, {"GITHUB_REF":"refs/tags/ios-v1.8.5"},
                    {"GITHUB_REF":"refs/heads/topic"}, {"RUNNER_OS":"Linux"}, {"GITHUB_SHA":"b"*40}):
            self.assertFalse(archive.eligible({**env, **mut}, sha))

    def test_project_and_key_separation(self):
        project = (b'repositoryURL = "https://github.com/k2-fsa/sherpa-onnx.git"; '
                   b'requirement = { kind = exactVersion; version = 2.0.4; };')
        self.assertTrue(archive.matches_project(project))
        self.assertFalse(archive.matches_project(project.replace(b"2.0.4", b"2.0.5")))
        self.assertFalse(archive.matches_project(project.replace(b"exactVersion", b"upToNextMajorVersion")))
        self.assertFalse(archive.matches_project(project.replace(b"k2-fsa", b"another-owner")))
        orig = archive.key(project, None, ["arm64", "sdkX"])
        for p, lock, host in ((project+b"x", None, ["arm64","sdkX"]),
                              (project,b"",["arm64","sdkX"]), (project,None,["arm64","sdkY"]),
                              (project,None,["x86_64","sdkX"])):
            self.assertNotEqual(orig, archive.key(p, lock, host))


if __name__ == "__main__":
    unittest.main()
