#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mode=${1:-unsigned}
case "$mode" in
  unsigned|adhoc) ;;
  *) echo "Expected unsigned or adhoc" >&2; exit 1 ;;
esac
mkdir -p build
work=$(mktemp -d "$PWD/build/package.XXXXXXXX")
out="$PWD/build/MilesWrite-$mode.ipa"
trap 'rm -rf "$work"' EXIT
# Integrate the device SDK in a disposable copy. Keep the SPM-only project
# usable on Apple Silicon simulators, which Google does not ship a slice for.
mkdir "$work/device"
for item in Podfile MilesWrite.xcodeproj MilesWrite MilesWriteTests MilesWriteUITests StudyWidget NoteOCR; do
  ditto "$item" "$work/device/$item"
done
if [[ -f Podfile.lock ]]; then cp Podfile.lock "$work/device/"; fi
(cd "$work/device" && MILES_DEVICE_COPY=1 COCOAPODS_DISABLE_STATS=true pod install)
# Keep all bundled binary notices with the device app.
for sdk in MLKitCommon MLKitDigitalInkRecognition MLKitMDD; do
  if [[ -f "$work/device/Pods/$sdk/NOTICES" ]]; then
    cat "$work/device/Pods/$sdk/NOTICES" >> "$work/device/MilesWrite/ThirdPartyNotices.txt"
  fi
done
build=(xcodebuild -workspace "$work/device/MilesWrite.xcworkspace" -scheme MilesWrite -configuration Release
       -destination 'generic/platform=iOS' -derivedDataPath "$work/DerivedData"
       CURRENT_PROJECT_VERSION="${GITHUB_RUN_NUMBER:-1}")
if [[ $mode == unsigned ]]; then
  "${build[@]}" build CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO
  mkdir "$work/Payload"
  ditto "$work/DerivedData/Build/Products/Release-iphoneos/MilesWrite.app" "$work/Payload/MilesWrite.app"
  (cd "$work" && /usr/bin/zip -qry package.ipa Payload)
else
  source ci/sign.sh
  export_signed_ipa
fi

# Check the actual payload. An arm64 simulator build is not a device build.
unzip -q "$work/package.ipa" -d "$work/inspect"
app="$work/inspect/Payload/MilesWrite.app"
plutil -lint "$app/Info.plist"
[[ -d "$app/MLKitDigitalInkRecognition_resource.bundle" ]]
math="$app/SwiftMath_SwiftMath.bundle/mathFonts.bundle/latinmodern-math"
[[ -s "$math.otf" && $(plutil -extract version raw "$math.plist") == 1.3 ]]
[[ $(plutil -extract CFBundleIdentifier raw "$app/Info.plist") == bar.miles.MilesWrite ]]
[[ $(plutil -extract DTPlatformName raw "$app/Info.plist") == iphoneos ]]
xcrun lipo "$app/MilesWrite" -verify_arch arm64
[[ -n "$(plutil -extract NSMicrophoneUsageDescription raw "$app/Info.plist")" ]]
if [[ $mode == unsigned ]]; then
  [[ ! -e "$app/_CodeSignature" && ! -e "$app/embedded.mobileprovision" ]]
  if codesign -d "$app" 2>/dev/null; then echo 'Unexpected signature' >&2; exit 1; fi
else
  [[ -s "$app/embedded.mobileprovision" ]]
  codesign --verify --deep --strict "$app"
fi
mv "$work/package.ipa" "$out"
(cd build && shasum -a 256 "MilesWrite-$mode.ipa" > "MilesWrite-$mode.ipa.sha256")
