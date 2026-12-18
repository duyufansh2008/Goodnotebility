"""Exercise the same artifact decision as Actions; no Apple tools or credentials."""
from pathlib import Path
import os
import subprocess
import unittest


SCRIPT = Path(__file__).with_name("device-mode.sh")


def mode(event, ref, *, unsigned=False, sign=False):
    env = dict(PATH=os.defpath, GITHUB_EVENT_NAME=event, GITHUB_REF=ref,
               REQUEST_UNSIGNED=str(unsigned).lower(), REQUEST_SIGN=str(sign).lower())
    result = subprocess.run(["bash", SCRIPT], env=env, capture_output=True, text=True)
    return result.stdout.strip() if result.returncode == 0 else None


class DeviceMode(unittest.TestCase):
    def test_validation_is_default_on_any_branch(self):
        for event, ref in [
            ("pull_request", "refs/pull/7/merge"),
            ("merge_group", "refs/heads/gh-readonly-queue/main/pr-7"),
            ("push", "refs/heads/main"),
            ("push", "refs/heads/release/ios-2.0.0"),
            ("push", "refs/heads/future-batch"),
            ("workflow_dispatch", "refs/heads/main"),
            ("workflow_dispatch", "refs/heads/rc"),
            ("workflow_dispatch", "refs/tags/ios-v2.0.0"),
            ("push", "refs/tags/not-ios"),
        ]:
            with self.subTest(event=event, ref=ref):
                self.assertEqual(mode(event, ref), "verify")

    def test_only_explicit_artifacts(self):
        for event, ref, opts, expected in [
            ("push", "refs/tags/ios-v2.0.0", {}, "unsigned"),
            ("workflow_dispatch", "refs/heads/rc", {"unsigned": True}, "unsigned"),
            ("workflow_dispatch", "refs/heads/main", {"sign": True}, "adhoc"),
            ("workflow_dispatch", "refs/heads/main", {"sign": True, "unsigned": True}, None),
            ("workflow_dispatch", "refs/heads/rc", {"sign": True}, None),
            ("workflow_dispatch", "refs/tags/ios-v2.0.0", {"unsigned": True}, None),
            ("pull_request", "refs/pull/2/merge", {"unsigned": True}, None),
            ("push", "refs/heads/main", {"sign": True}, None),
        ]:
            with self.subTest(event=event, ref=ref, opts=opts):
                self.assertEqual(mode(event, ref, **opts), expected)


if __name__ == "__main__":
    unittest.main()
