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
artifact="MilesWrite-$mode.ipa"
# Only the ordinary unsigned verification lane reuses the generated workspace.
# All IPA exports, signing material and local builds stay in disposable directories.
if [[ $mode == verify && -n ${MILES_DEVICE_CACHE:-} ]]; then
  [[ -n "$source_revision" ]] || exit 1
  project_cache="${RUNNER_TOOL_CACHE:?}/Goodnotebility/v1"
  case "$MILES_DEVICE_CACHE" in
    "$project_cache/main/Xcode-27C47/device") scope=main ;;
    "$project_cache/review/Xcode-27C47/device") scope=review ;;
    *) echo 'Unexpected device cache path' >&2; exit 1 ;;
  esac
  # An alias for the runner's tool root is normal. Xcode can remove a
  # freshly processed XCFramework as stale if a warm build uses both names.
  # Use the same physical root for CocoaPods, the workspace and DerivedData.
  work=$(cd -- "$RUNNER_TOOL_CACHE" && pwd -P)
  [[ "$work" == "/Volumes/CI-Storage/"* ]] || exit 1
  for part in Goodnotebility v1 "$scope" Xcode-27C47 device; do
    work="$work/$part"
    [[ ! -L "$work" ]] || { echo 'Linked device cache directory' >&2; exit 1; }
  done
  for item in device DerivedData shared pods.key device/MilesWrite.xcworkspace device/MilesWrite.xcodeproj \
              device/Pods device/MilesWrite device/MilesWriteTests device/MilesWriteUITests device/StudyWidget device/NoteOCR; do
    [[ ! -L "$work/$item" ]] || { echo 'Linked device workspace input' >&2; exit 1; }
  done
  mkdir -p "$work"
  key=$( { git ls-tree -r HEAD -- Podfile Podfile.lock MilesWrite.xcodeproj ci/package.sh; pod --version; } |
    shasum -a 256 | cut -d' ' -f1)
  if [[ -f "$work/pods.key" && $(cat "$work/pods.key") == "$key" &&
        -f "$work/device/MilesWrite.xcworkspace/contents.xcworkspacedata" &&
        -f "$work/device/Pods/Pods.xcodeproj/project.pbxproj" ]] &&
        cmp -s Podfile.lock "$work/device/Podfile.lock" &&
        cmp -s Podfile.lock "$work/device/Pods/Manifest.lock"; then
    echo 'Reusing CocoaPods workspace'
  else
    echo 'CocoaPods 工作区缺失、输入变化或锁文件不一致，重建本项目的设备工作区'
    rm -f "$work/pods.key"
    rm -rf "$work/device" "$work/DerivedData"
  fi
  if [[ -d "$work/DerivedData/Build" ]]; then echo 'Reusing device DerivedData'; fi
else
  work=$(mktemp -d "$PWD/build/package.XXXXXXXX")
  trap 'rm -rf "$work"' EXIT
fi
python3 -B ci/device_inputs.py
# Mirror only the current source trees. Preserve unchanged mtimes for Xcode.
mkdir -p "$work/device" "$work/shared"
for item in MilesWrite MilesWriteTests MilesWriteUITests StudyWidget NoteOCR; do
  rsync -rc --delete "$item/" "$work/device/$item/"
done
rsync -c ../shared/tutor-prompts.json "$work/shared/"
if [[ ! -f "$work/pods.key" ]]; then
  ditto Podfile "$work/device/Podfile"
  ditto MilesWrite.xcodeproj "$work/device/MilesWrite.xcodeproj"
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
  if [[ -n ${key:-} ]]; then echo "$key" > "$work/pods.key"; fi
fi
# Keep all bundled binary notices with the device app.
for sdk in MLKitCommon MLKitDigitalInkRecognition MLKitMDD; do
  if [[ -f "$work/device/Pods/$sdk/NOTICES" ]]; then
    cat "$work/device/Pods/$sdk/NOTICES" >> "$work/device/MilesWrite/ThirdPartyNotices.txt"
  fi
done
build=(xcodebuild -workspace "$work/device/MilesWrite.xcworkspace" -scheme MilesWrite -configuration Release
       -destination 'generic/platform=iOS' -derivedDataPath "$work/DerivedData"
       CURRENT_PROJECT_VERSION="${GITHUB_RUN_NUMBER:-1}" "GOODNOTEBILITY_SOURCE_SHA=$source_revision")
if [[ -n ${MILES_PACKAGE_CACHE_PATH:-} ]]; then
  build+=(-packageCachePath "$MILES_PACKAGE_CACHE_PATH")
fi
if [[ $mode == verify && -n ${MILES_DEVICE_CACHE:-} ]]; then
  # This lane never opens the IDE. Keep the optimized Release product and dSYM.
  build=(python3 ci/cached_xcodebuild.py "${build[@]:1}" COMPILER_INDEX_STORE_ENABLE=NO)
fi
if [[ $mode != adhoc ]]; then
  if [[ $mode == verify && -n ${GITHUB_STEP_SUMMARY:-} && -n ${RUNNER_TEMP:-} ]]; then
    timing=$(mktemp "$RUNNER_TEMP/device-timing.XXXXXXXX")
    "${build[@]}" build CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO | tee "$timing"
    awk '/^SwiftCompile \([0-9]+ tasks?\) *\| *[0-9.]+ seconds?$/ {print "- 设备编译任务累计（可重叠） " $0}
         /^note: [0-9]+ hits \/ [0-9]+ cacheable tasks/ {print "- 设备编译缓存 " $2,$3,$4,$5}' \
      "$timing" >> "$GITHUB_STEP_SUMMARY"
    rm -f "$timing"
  else
    "${build[@]}" build CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO
  fi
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
    [[ ! -e "$product/_CodeSignature" && ! -e "$product/embedded.mobileprovision" ]] || exit 1
    if codesign -d "$product" 2>/dev/null; then echo "Unexpected signature in $executable" >&2; exit 1; fi
  else
    [[ -s "$product/embedded.mobileprovision" ]] || exit 1
  fi
}
check_product "$app" bar.miles.MilesWrite MilesWrite
check_product "$widget" bar.miles.MilesWrite.StudyWidget StudyWidget
if [[ $mode == adhoc ]]; then codesign --verify --deep --strict "$app"; fi
expect_plist "$widget/Info.plist" NSExtension.NSExtensionPointIdentifier com.apple.widgetkit-extension
app_version=$(plutil -extract CFBundleShortVersionString raw "$app/Info.plist")
[[ -n "$app_version" ]] || exit 1
expect_plist "$widget/Info.plist" CFBundleShortVersionString "$app_version"
[[ -d "$app/MLKitDigitalInkRecognition_resource.bundle" ]] || exit 1
cmp ../shared/tutor-prompts.json "$app/tutor-prompts.json"
# Also check final products after Xcode's synchronized resource discovery.
for asset in Assets.car Classroom.html JournalReleases.json PrivacyInfo.xcprivacy ThirdPartyNotices.txt TutorTools.json; do
  [[ -s "$app/$asset" ]] || { echo "Missing resource: $asset" >&2; exit 1; }
done
for catalog in MilesWrite/*.xcstrings StudyWidget/*.xcstrings; do
  product="$app"
  if [[ $catalog == StudyWidget/* ]]; then product="$widget"; fi
  table=$(basename "$catalog" .xcstrings)
  [[ -n $(find "$product" -maxdepth 2 -type f -name "$table.strings" -print -quit) ]] ||
    { echo "Missing compiled catalog: $catalog" >&2; exit 1; }
done
[[ -z $(find "$app" -name AGENTS.md -print -quit) ]] || { echo 'Unexpected developer notes in product' >&2; exit 1; }
math="$app/SwiftMath_SwiftMath.bundle/mathFonts.bundle/latinmodern-math"
[[ -s "$math.otf" && $(plutil -extract version raw "$math.plist") == 1.3 ]] || exit 1
[[ -n "$(plutil -extract NSMicrophoneUsageDescription raw "$app/Info.plist")" ]] || exit 1
if [[ $mode == verify ]]; then
  echo 'Verified unsigned device app and widget; no IPA created.'
  exit 0
fi
# Calculate the matching digest before publishing either output.
mv "$work/package.ipa" "$work/$artifact"
(cd "$work" && shasum -a 256 "$artifact" > "$artifact.sha256")
mv "$work/$artifact" "$work/$artifact.sha256" build/
