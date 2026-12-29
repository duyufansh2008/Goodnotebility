from pathlib import Path
import os
import tempfile
import time
import unittest
from unittest.mock import patch
import mac_storage as storage


class ReviewCacheTests(unittest.TestCase):
    def test_reclaim_requires_explicit_owner_main_dispatch(self):
        env = dict(GITHUB_ACTIONS="true", RUNNER_OS="macOS", RUNNER_ARCH="ARM64",
                   GITHUB_REPOSITORY="duyufansh2008/Goodnotebility", GITHUB_REPOSITORY_ID="1491332487",
                   GITHUB_ACTOR="duyufansh2008", GITHUB_TRIGGERING_ACTOR="duyufansh2008",
                   GITHUB_EVENT_NAME="workflow_dispatch", GITHUB_REF="refs/heads/main",
                   GITHUB_RUN_ATTEMPT="1", OPERATION="reclaim")
        self.assertTrue(storage.allowed(env))
        self.assertFalse(storage.allowed(dict(env, OPERATION="inspect")))
        for field in env:
            with self.subTest(field=field), self.assertRaises(ValueError):
                storage.allowed({**env, field: "other"})

    def test_only_dormant_review_builds_and_history_under_low_space(self):
        with tempfile.TemporaryDirectory() as directory:
            tool = Path(directory).resolve()
            base = tool / "Goodnotebility/v1/review/Xcode-27C47"
            old = base / "slot-0/simulator/DerivedData/Build"
            history = base / "slot-0/simulator/recheck-history"
            warm = base / "slot-1/simulator/DerivedData/Build"
            marker = base / "slot-1/simulator/.last-review-use"
            keep = [base / "simulator/DerivedData/Build", old.parent / "SourcePackages", warm,
                    tool / "Goodnotebility/v1/main/Xcode-27C47/slot-0/simulator/DerivedData/Build"]
            for folder in [old, history, *keep]:
                folder.mkdir(parents=True)
            (old / "ignored-link").symlink_to(keep[0])
            marker.touch()
            now = time.time() + storage.IDLE + 100
            os.utime(marker, (now, now))
            with patch.object(storage.shutil, "disk_usage") as disk:
                disk.return_value.free = 1
                storage.maintain(tool, False, now, print)
                self.assertTrue(old.exists())
                disk.return_value.free = 120 * storage.GIB
                storage.maintain(tool, True, now, print)
                self.assertTrue(old.exists())
                disk.return_value.free = 1
                storage.maintain(tool, True, now, print)
                self.assertFalse(old.exists() or history.exists())
                self.assertTrue(all(p.is_dir() for p in keep))
                old.symlink_to(keep[0])
                with self.assertRaises(ValueError):
                    storage.maintain(tool, True, now, print)
                self.assertTrue(keep[0].is_dir())
