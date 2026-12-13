# Sourced only from ci/package.sh in a disposable GitHub-hosted macOS runner.
export_signed_ipa() {
  [[ ${GITHUB_ACTIONS:-} == true && ${GITHUB_REF:-} == refs/heads/main &&
     ${GITHUB_EVENT_NAME:-} == workflow_dispatch ]] || {
    echo 'Ad Hoc export requires manual dispatch on main.' >&2; exit 1;
  }
  : "${IOS_DISTRIBUTION_P12_BASE64:?Missing distribution certificate}"
  : "${IOS_P12_PASSWORD:?Missing certificate password}"
  : "${IOS_ADHOC_PROFILE_BASE64:?Missing Ad Hoc profile}"
  umask 077
  printf '%s' "$IOS_DISTRIBUTION_P12_BASE64" | base64 -D > "$work/sign.p12"
  printf '%s' "$IOS_ADHOC_PROFILE_BASE64" | base64 -D > "$work/profile.mobileprovision"
  unset IOS_DISTRIBUTION_P12_BASE64 IOS_ADHOC_PROFILE_BASE64
  security cms -D -i "$work/profile.mobileprovision" -o "$work/profile.plist"
  python3 ci/profile.py "$work/profile.plist" "$work/export.plist"
  team=$(plutil -extract TeamIdentifier.0 raw "$work/profile.plist")
  uuid=$(plutil -extract UUID raw "$work/profile.plist")
  profiles="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
  mkdir -p "$profiles"
  installed="$profiles/$uuid.mobileprovision"
  [[ ! -e "$installed" ]] || { echo 'An existing profile would be overwritten.' >&2; exit 1; }
  keychain="$work/signing.keychain-db"
  password=$(openssl rand -hex 32)
  trap 'security delete-keychain "$keychain" >/dev/null 2>&1 || true; rm -f "$installed"; rm -rf "$work"' EXIT
  cp "$work/profile.mobileprovision" "$installed"
  security create-keychain -p "$password" "$keychain"
  security set-keychain-settings -lut 1800 "$keychain"
  security unlock-keychain -p "$password" "$keychain"
  security import "$work/sign.p12" -k "$keychain" -P "$IOS_P12_PASSWORD" -T /usr/bin/codesign >/dev/null
  unset IOS_P12_PASSWORD
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" >/dev/null
  security list-keychains -d user -s "$keychain"
  "${build[@]}" archive -archivePath "$work/MilesWrite.xcarchive" \
    DEVELOPMENT_TEAM="$team" CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY='Apple Distribution' \
    PROVISIONING_PROFILE_SPECIFIER="$uuid"
  xcodebuild -exportArchive -archivePath "$work/MilesWrite.xcarchive" \
    -exportOptionsPlist "$work/export.plist" -exportPath "$work/export"
  mv "$work/export/MilesWrite.ipa" "$work/package.ipa"
}
