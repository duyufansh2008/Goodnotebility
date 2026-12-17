"""Validate decoded Ad Hoc profiles before importing any signing identity."""
import datetime
import plistlib
import sys
import uuid

APP = "bar.miles.MilesWrite"
WIDGET = APP + ".StudyWidget"
GROUP = "group." + APP


def export_options(app, widget, now):
    mappings = {}
    for bundle, profile in ((APP, app), (WIDGET, widget)):
        try:
            team = profile["TeamIdentifier"][0]
            identifier = profile["UUID"]
            ent = profile["Entitlements"]
            if (
                not team
                or str(uuid.UUID(identifier)).upper() != identifier.upper()
                or "iOS" not in profile["Platform"]
                or profile["ExpirationDate"] <= now
                or not profile.get("ProvisionedDevices")
                or profile.get("ProvisionsAllDevices")
                or ent.get("get-task-allow") is not False
                or ent.get("com.apple.developer.team-identifier") != team
                or ent["application-identifier"] != profile["ApplicationIdentifierPrefix"][0] + "." + bundle
                or GROUP not in ent.get("com.apple.security.application-groups", [])
            ):
                raise ValueError()
        except (KeyError, TypeError, IndexError, ValueError):
            # Never print profile contents, certificate bytes, or device IDs.
            raise ValueError("Expected an unexpired iOS Ad Hoc profile with the shared App Group for " + bundle) from None
        mappings[bundle] = identifier

    if (app["TeamIdentifier"][0] != widget["TeamIdentifier"][0]
            or mappings[APP].lower() == mappings[WIDGET].lower()
            or not {x.lower() for x in app["ProvisionedDevices"]} <= {x.lower() for x in widget["ProvisionedDevices"]}):
        raise ValueError("App and widget need distinct profiles from one team covering every app test device")
    return {
        "method": "release-testing",
        "teamID": app["TeamIdentifier"][0],
        "signingStyle": "manual",
        "signingCertificate": "Apple Distribution",
        "provisioningProfiles": mappings,
    }


if __name__ == "__main__":
    with open(sys.argv[1], "rb") as app_file, open(sys.argv[2], "rb") as widget_file:
        try:
            options = export_options(plistlib.load(app_file), plistlib.load(widget_file),
                                     datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None))
        except (ValueError, plistlib.InvalidFileException) as error:
            sys.exit(str(error) or "Invalid provisioning profile")
    with open(sys.argv[3], "wb") as output:
        plistlib.dump(options, output)
