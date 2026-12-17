"""Offline regression tests: only generated metadata; no certificates, signing, or Xcode."""
import copy
import datetime
import os
from pathlib import Path
import subprocess
import unittest

from profile import APP, GROUP, WIDGET, export_options

HERE = Path(__file__).resolve().parent
NOW = datetime.datetime(2030, 1, 1)


def fixture(bundle, index):
    return {
        "TeamIdentifier": ["TEAM"], "UUID": f"00000000-0000-4000-8000-{index:012x}",
        "ApplicationIdentifierPrefix": ["PREFIX"], "Platform": ["iOS"],
        "ExpirationDate": NOW + datetime.timedelta(days=1), "ProvisionedDevices": ["DeviceA"],
        "Entitlements": {
            "get-task-allow": False, "application-identifier": "PREFIX." + bundle,
            "com.apple.developer.team-identifier": "TEAM", "com.apple.security.application-groups": [GROUP],
        },
    }


class Profiles(unittest.TestCase):
    def setUp(self):
        self.app, self.widget = fixture(APP, 1), fixture(WIDGET, 2)

    def test_exports_both_exact_targets(self):
        self.widget["ProvisionedDevices"] = ["devicea", "DeviceB"]
        result = export_options(self.app, self.widget, NOW)
        self.assertEqual(result["provisioningProfiles"], {APP: self.app["UUID"], WIDGET: self.widget["UUID"]})
        self.assertEqual((result["method"], result["signingStyle"]), ("release-testing", "manual"))

    def test_rejects_unusable_or_overbroad_profile_for_either_target(self):
        for slot in ("app", "widget"):
            for change in (
                {"ExpirationDate": NOW}, {"Platform": ["macOS"]}, {"UUID": "invalid"},
                {"ProvisionedDevices": []}, {"ProvisionsAllDevices": True},
                {"Entitlements": {"get-task-allow": True}},
                {"Entitlements": {"application-identifier": "PREFIX.*"}},
                {"Entitlements": {"com.apple.security.application-groups": []}},
            ):
                with self.subTest(slot=slot, change=change), self.assertRaises(ValueError):
                    app, widget = copy.deepcopy(self.app), copy.deepcopy(self.widget)
                    target = app if slot == "app" else widget
                    if "Entitlements" in change:
                        target["Entitlements"].update(change["Entitlements"])
                    else:
                        target.update(change)
                    export_options(app, widget, NOW)

    def test_rejects_mismatched_pair(self):
        for change in ("wrong target", "wrong team", "incomplete devices", "same uuid"):
            with self.subTest(change=change), self.assertRaises(ValueError):
                widget = copy.deepcopy(self.widget)
                if change == "wrong target":
                    widget = self.app
                elif change == "wrong team":
                    widget["TeamIdentifier"] = ["OTHER"]
                    widget["Entitlements"]["com.apple.developer.team-identifier"] = "OTHER"
                elif change == "incomplete devices":
                    widget["ProvisionedDevices"] = ["DeviceB"]
                else:
                    widget["UUID"] = self.app["UUID"]
                export_options(self.app, widget, NOW)

    def test_signing_gate(self):
        # Exercise only the guard, not export_signed_ipa. No real environment secrets inherited.
        env = dict(PATH=os.defpath, GITHUB_ACTIONS="true", GITHUB_EVENT_NAME="workflow_dispatch",
                   GITHUB_REF="refs/heads/main", IOS_DISTRIBUTION_P12_BASE64="fixture", IOS_P12_PASSWORD="fixture",
                   IOS_ADHOC_PROFILE_BASE64="fixture", IOS_WIDGET_ADHOC_PROFILE_BASE64="fixture")
        for changes, success in (({}, True), ({"GITHUB_REF": "refs/heads/test"}, False),
                                 ({"GITHUB_EVENT_NAME": "pull_request"}, False), ({"GITHUB_ACTIONS": ""}, False),
                                 ({"IOS_WIDGET_ADHOC_PROFILE_BASE64": ""}, False)):
            with self.subTest(changes=changes):
                run = subprocess.run(["/bin/bash", "-eu", "-c", 'source "$1"; require_signing_request',
                                      "_", str(HERE / "sign.sh")], env={**env, **changes}, capture_output=True)
                self.assertEqual(run.returncode == 0, success)


if __name__ == "__main__":
    unittest.main()
