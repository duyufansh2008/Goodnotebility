#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source_revision=$(bash ci/source-revision.sh)
mode=${1:-verify}
case "$mode" in
  verify|unsigned) ;;
  adhoc) source ci/sign.sh; require_signing_request ;;
  *) echo "Expected verify, unsigned or adhoc" >&2; exit 1 ;;
esac
mkdir -p build
work=$(mktemp -d "$PWD/build/package.XXXXXXXX")
artifact="MilesWrite-$mode.ipa"
trap 'rm -rf "$work"' EXIT
# Integrate the device SDK in a disposable copy. Keep the SPM-only project
# usable on Apple Silicon simulators, which Google does not ship a slice for.
mkdir "$work/device"
for item in Podfile MilesWrite.xcodeproj MilesWrite MilesWriteTests MilesWriteUITests StudyWidget NoteOCR; do
  ditto "$item" "$work/device/$item"
done
# The project reads the same tutor prompts as the server from a sibling shared directory.
mkdir "$work/shared"
ditto ../shared/tutor-prompts.json "$work/shared/tutor-prompts.json"
(
  cd "$work/device"
  export MILES_DEVICE_COPY=1 MILES_DEVICE_MODE="$mode" COCOAPODS_DISABLE_STATS=true
  unset IOS_DISTRIBUTION_P12_BASE64 IOS_P12_PASSWORD IOS_ADHOC_PROFILE_BASE64 IOS_WIDGET_ADHOC_PROFILE_BASE64
  if [[ -f "$OLDPWD/Podfile.lock" ]]; then
    cp "$OLDPWD/Podfile.lock" .
    pod install --deployment
  else
    pod install
  fi
)
# Keep all bundled binary notices with the device app.
for sdk in MLKitCommon MLKitDigitalInkRecognition MLKitMDD; do
  if [[ -f "$work/device/Pods/$sdk/NOTICES" ]]; then
    cat "$work/device/Pods/$sdk/NOTICES" >> "$work/device/MilesWrite/ThirdPartyNotices.txt"
  fi
done
build=(xcodebuild -workspace "$work/device/MilesWrite.xcworkspace" -scheme MilesWrite -configuration Release
       -destination 'generic/platform=iOS' -derivedDataPath "$work/DerivedData"
       CURRENT_PROJECT_VERSION="${GITHUB_RUN_NUMBER:-1}" "GOODNOTEBILITY_SOURCE_SHA=$source_revision")
if [[ $mode != adhoc ]]; then
  "${build[@]}" build CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO
  app="$work/DerivedData/Build/Products/Release-iphoneos/MilesWrite.app"
  if [[ $mode == unsigned ]]; then
    mkdir "$work/Payload"
    mv "$app" "$work/Payload/MilesWrite.app"
    (cd "$work" && /usr/bin/zip -qry package.ipa Payload)
  fi
else
  export_signed_ipa
fi

# On verify-only lanes inspect the actual device .app in DerivedData. For
# artifacts inspect the unpacked deliverable, not its intermediate product.
if [[ $mode != verify ]]; then
  unzip -q "$work/package.ipa" 'Payload/*' -d "$work/inspect"
  app="$work/inspect/Payload/MilesWrite.app"
fi
widget="$app/PlugIns/StudyWidget.appex"
expect_plist() {
  local value
  value=$(plutil -extract "$2" raw "$1")
  if [[ $value != "$3" ]]; then
    printf 'Unexpected %s in %s (expected %s)\n' "$2" "$1" "$3" >&2
    return 1
  fi
}
check_product() {
  local product=$1 identifier=$2 executable=$3 plist="$1/Info.plist"
  plutil -lint "$plist"
  expect_plist "$plist" CFBundleIdentifier "$identifier"
  expect_plist "$plist" CFBundleExecutable "$executable"
  expect_plist "$plist" DTPlatformName iphoneos
  expect_plist "$plist" CFBundleVersion "${GITHUB_RUN_NUMBER:-1}"
  xcrun lipo "$product/$executable" -verify_arch arm64
  if [[ $mode != adhoc ]]; then
    [[ ! -e "$product/_CodeSignature" && ! -e "$product/embedded.mobileprovision" ]]
    if codesign -d "$product" 2>/dev/null; then echo "Unexpected signature in $executable" >&2; exit 1; fi
  else
    [[ -s "$product/embedded.mobileprovision" ]]
  fi
}
check_product "$app" bar.miles.MilesWrite MilesWrite
check_product "$widget" bar.miles.MilesWrite.StudyWidget StudyWidget
if [[ $mode == adhoc ]]; then codesign --verify --deep --strict "$app"; fi
expect_plist "$widget/Info.plist" NSExtension.NSExtensionPointIdentifier com.apple.widgetkit-extension
app_version=$(plutil -extract CFBundleShortVersionString raw "$app/Info.plist")
[[ -n "$app_version" ]]
expect_plist "$widget/Info.plist" CFBundleShortVersionString "$app_version"
[[ -d "$app/MLKitDigitalInkRecognition_resource.bundle" ]]
cmp ../shared/tutor-prompts.json "$app/tutor-prompts.json"
math="$app/SwiftMath_SwiftMath.bundle/mathFonts.bundle/latinmodern-math"
[[ -s "$math.otf" && $(plutil -extract version raw "$math.plist") == 1.3 ]]
[[ -n "$(plutil -extract NSMicrophoneUsageDescription raw "$app/Info.plist")" ]]
if [[ $mode == verify ]]; then
  echo 'Verified unsigned device app and widget; no IPA created.'
  exit 0
fi
# Calculate the matching digest before publishing either output.
mv "$work/package.ipa" "$work/$artifact"
(cd "$work" && shasum -a 256 "$artifact" > "$artifact.sha256")
mv "$work/$artifact" "$work/$artifact.sha256" build/
