"""Validate a decoded Ad Hoc profile before importing any signing identity."""
import datetime
import plistlib
import sys
import uuid

bundle = "bar.miles.MilesWrite"
with open(sys.argv[1], "rb") as source:
    profile = plistlib.load(source)
team = profile["TeamIdentifier"][0]
identifier = profile["UUID"]
entitlements = profile["Entitlements"]
if (
    str(uuid.UUID(identifier)).upper() != identifier.upper()
    or "iOS" not in profile["Platform"]
    or profile["ExpirationDate"] <= datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
    or not profile.get("ProvisionedDevices")
    or profile.get("ProvisionsAllDevices")
    or entitlements.get("get-task-allow") is not False
    or entitlements.get("com.apple.developer.team-identifier") != team
    or entitlements["application-identifier"] != profile["ApplicationIdentifierPrefix"][0] + "." + bundle
):
    sys.exit("Expected an unexpired iOS Ad Hoc profile for " + bundle)
with open(sys.argv[2], "wb") as output:
    plistlib.dump({
        "method": "release-testing",
        "teamID": team,
        "signingStyle": "manual",
        "signingCertificate": "Apple Distribution",
        "provisioningProfiles": {bundle: identifier},
    }, output)
