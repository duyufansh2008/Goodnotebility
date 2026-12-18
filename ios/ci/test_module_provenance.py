"""Offline integration tests: real Git object identities, synthetic native compiler receipts."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

import module_provenance as mp


class Provenance(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.git("init", "-q")
        self.put(mp.PROJECT, "project settings")
        self.put(mp.MODULE + "/Package.swift", "package manifest")
        self.put(mp.MODULE + "/Sources/n.mm", "void n() {}")
        self.base = self.commit()

    def git(self, *args):
        return subprocess.check_output(["git", "-c", "user.name=Fixture", "-c",
                                       "user.email=test@example.invalid", *args], cwd=self.root).decode().strip()

    def put(self, name, data):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(data)
        return path

    def commit(self):
        self.git("add", "--all")
        self.git("commit", "-qm", "fixture")
        return self.git("rev-parse", "HEAD")

    def lock(self, commit=True):
        self.put(mp.LOCK, json.dumps({"version": 3, "pins": [
            {"identity": "onnxruntime-libs", "state": {"revision": "a"*40}},
            {"identity": "transitive", "state": {"revision": "f"*40}}]}))
        return self.commit() if commit else None

    def native(self, revision, **updates):
        data = dict.fromkeys(mp.ATTESTED, "f"*64)
        data.update(revision=revision, module="NoteOCR", configuration="Debug", xcode_build="17A400",
                    sdk_build="23A99", target_triple="arm64-apple-ios17.0-simulator",
                    resolved_lock_sha256=mp.digest((self.root / mp.LOCK).read_bytes()))
        data.update(updates)
        # Stored outside the fixture repository, exactly like independent prior receipts.
        temp = tempfile.NamedTemporaryFile(mode="w", delete=False)
        self.addCleanup(os.unlink, temp.name)
        with temp:
            json.dump(data, temp)
        return Path(temp.name)

    def test_missing_lock_and_working_tree_never_admit(self):
        self.lock(commit=False)
        report = mp.compare(self.root, self.base, self.base)
        self.assertIn("lock:not_committed", report["missing"]["base"])
        self.assertIn("native_context:not_supplied", report["missing"]["head"])
        self.assertEqual(report["decision"], "clean")
        self.assertNotIn("diagnostic_key", report)

    def test_unrelated_edit_matches_only_with_context_for_each_exact_revision(self):
        a = self.lock()
        self.put("docs/example.md", "unrelated")
        b = self.commit()
        p, q = self.native(a), self.native(b)
        with self.assertRaisesRegex(ValueError, "another revision"):
            mp.compare(self.root, a, b, p, p)
        r = mp.compare(self.root, a, b, p, q)
        self.assertEqual(r["decision"], "matching_candidate_only")
        self.assertFalse(r["restore_allowed"])
        self.assertRegex(r["diagnostic_key"], "^" + mp.DIGEST + "$")

    def test_every_native_context_dimension_invalidates_or_blocks(self):
        a = self.lock()
        original = self.native(a)
        for key, value in {
            **dict.fromkeys(mp.ATTESTED, "b"*64), "sdk_build": "23B01", "xcode_build": "17B01",
            "target_triple": "x86_64-apple-ios17.0-simulator",
        }.items():
            with self.subTest(key=key):
                r = mp.compare(self.root, a, a, original, self.native(a, **{key: value}))
                self.assertEqual(r["decision"], "clean")
                self.assertNotIn("diagnostic_key", r)
        with self.assertRaisesRegex(ValueError, "Simulator"):
            mp.compare(self.root, a, a, original, self.native(a, target_triple="arm64-apple-ios17.0"))
        with self.assertRaisesRegex(ValueError, "another revision or target"):
            mp.compare(self.root, a, a, original, self.native(a, configuration="Release"))

    def test_changed_source_project_and_transitive_pin(self):
        a = self.lock()
        p = self.native(a)
        self.put(mp.MODULE + "/Sources/n.mm", "new bytes")
        self.put(mp.PROJECT, "new compile flags")
        path = self.root / mp.LOCK
        path.write_text(path.read_text().replace("f"*40, "e"*40))
        b = self.commit()
        r = mp.compare(self.root, a, b, p, self.native(b))
        for key in ("module_tree", "project", "committed_lock_sha256"):
            self.assertIn(key, r["changed"])
        self.assertEqual(r["decision"], "clean")

    def test_link_and_unpinned_lock_fail_closed(self):
        a = self.lock()
        os.symlink("/outside-module", self.root / mp.MODULE / "Sources/linked")
        b = self.commit()
        self.assertIn("module_tree:linked_input", mp.compare(self.root, a, b)["missing"]["head"])
        path = self.root / mp.LOCK
        path.write_text(path.read_text().replace("onnxruntime-libs", "other"))
        c = self.commit()
        with self.assertRaisesRegex(ValueError, "not pinned"):
            mp.compare(self.root, a, c)

    def test_invalid_or_oversized_input_fails_closed(self):
        a = self.lock()
        with self.assertRaisesRegex(ValueError, "full 40"):
            mp.compare(self.root, a, "HEAD")
        p = self.native(a)
        p.write_text('{"duplicate": 0, "duplicate": 1}')
        with self.assertRaisesRegex(ValueError, "duplicate"):
            mp.compare(self.root, a, a, p, None)
        link = self.root / "context-link.json"
        link.symlink_to(p)
        with self.assertRaisesRegex(ValueError, "regular file"):
            mp.compare(self.root, a, a, link, None)
        p.write_bytes(b" "*(mp.LIMIT + 1))
        with self.assertRaisesRegex(ValueError, "exceeds"):
            mp.compare(self.root, a, a, p, None)


if __name__ == "__main__":
    unittest.main()
