# Sourced only from ci/package.sh. Never enable shell tracing in the signing step.
require_signing_request() {
  [[ ${GITHUB_ACTIONS:-} == true && ${GITHUB_REF:-} == refs/heads/main &&
     ${GITHUB_EVENT_NAME:-} == workflow_dispatch ]] || {
    echo 'Ad Hoc export requires manual dispatch on main.' >&2; exit 1;
  }
  : "${IOS_DISTRIBUTION_P12_BASE64:?Missing distribution certificate}"
  : "${IOS_P12_PASSWORD:?Missing certificate password}"
  : "${IOS_ADHOC_PROFILE_BASE64:?Missing app Ad Hoc profile}"
  : "${IOS_WIDGET_ADHOC_PROFILE_BASE64:?Missing StudyWidget Ad Hoc profile}"
}

export_signed_ipa() {
  require_signing_request
  umask 077
  printf '%s' "$IOS_DISTRIBUTION_P12_BASE64" | base64 -D > "$work/sign.p12"
  printf '%s' "$IOS_ADHOC_PROFILE_BASE64" | base64 -D > "$work/app.mobileprovision"
  printf '%s' "$IOS_WIDGET_ADHOC_PROFILE_BASE64" | base64 -D > "$work/widget.mobileprovision"
  unset IOS_DISTRIBUTION_P12_BASE64 IOS_ADHOC_PROFILE_BASE64 IOS_WIDGET_ADHOC_PROFILE_BASE64
  for target in app widget; do
    security cms -D -i "$work/$target.mobileprovision" -o "$work/$target.plist"
  done
  python3 ci/profile.py "$work/app.plist" "$work/widget.plist" "$work/export.plist"
  team=$(plutil -extract teamID raw "$work/export.plist")
  app_uuid=$(plutil -extract UUID raw "$work/app.plist")
  widget_uuid=$(plutil -extract UUID raw "$work/widget.plist")
  profiles="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
  mkdir -p "$profiles"
  keychain="$work/signing.keychain-db"
  installed_app= installed_widget=
  trap 'security delete-keychain "$keychain" >/dev/null 2>&1 || true; [[ -z "$installed_app" ]] || rm -f "$installed_app"; [[ -z "$installed_widget" ]] || rm -f "$installed_widget"; rm -rf "$work"' EXIT
  # Only remove files we created. Do not overwrite a profile owned by the runner.
  (set -o noclobber; cat "$work/app.mobileprovision" > "$profiles/$app_uuid.mobileprovision")
  installed_app="$profiles/$app_uuid.mobileprovision"
  (set -o noclobber; cat "$work/widget.mobileprovision" > "$profiles/$widget_uuid.mobileprovision")
  installed_widget="$profiles/$widget_uuid.mobileprovision"
  password=$(openssl rand -hex 32)
  security create-keychain -p "$password" "$keychain"
  security set-keychain-settings -lut 1800 "$keychain"
  security unlock-keychain -p "$password" "$keychain"
  security import "$work/sign.p12" -k "$keychain" -P "$IOS_P12_PASSWORD" -T /usr/bin/codesign >/dev/null
  unset IOS_P12_PASSWORD
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" >/dev/null
  # Keep existing search-list entries (including paths containing spaces).
  python3 - "$keychain" <<'PY'
import shlex, subprocess, sys
cmd = ["security", "list-keychains", "-d", "user"]
old = shlex.split(subprocess.check_output(cmd, text=True))
subprocess.run(cmd + ["-s", sys.argv[1], *(k for k in old if k != sys.argv[1])], check=True)
PY
  # Only the two executable targets reference these settings in the disposable
  # project. Never force an app provisioning profile onto CocoaPods/SPM bundles.
  "${build[@]}" archive -archivePath "$work/MilesWrite.xcarchive" \
    MILES_SIGN_TEAM="$team" MILES_APP_PROFILE_UUID="$app_uuid" MILES_WIDGET_PROFILE_UUID="$widget_uuid"
  xcodebuild -exportArchive -archivePath "$work/MilesWrite.xcarchive" \
    -exportOptionsPlist "$work/export.plist" -exportPath "$work/export"
  mv "$work/export/MilesWrite.ipa" "$work/package.ipa"
}
