#!/bin/bash
# Hand-run only. Never upload, export an IPA or submit an app to review.
set -euo pipefail
if [[ ${1:-} != --authorize-local-archive || $# != 4 ]]; then
  echo 'Usage: bash ios/ci/archive-store.sh --authorize-local-archive TEAM_ID BUILD_NUMBER /private/output/MilesWrite.xcarchive' >&2
  exit 2
fi
[[ $(uname -s) == Darwin ]] || { echo 'A trusted Mac with Xcode is required.' >&2; exit 2; }
team=$2 build=$3 archive=$4
[[ $team =~ ^[A-Z0-9]{10}$ && $build =~ ^[1-9][0-9]{0,8}$ && $archive == /*.xcarchive && ! -e $archive && ! -L $archive ]] || exit 2
[[ -d $(dirname "$archive") && -w $(dirname "$archive") ]] || exit 2
cd "$(dirname "$0")/.."
source_revision=$(bash ci/source-revision.sh)
xcode_major=$(xcodebuild -version | sed -n 's/^Xcode \([0-9]*\).*/\1/p')
sdk=$(xcrun --sdk iphoneos --show-sdk-version)
[[ $xcode_major =~ ^[0-9]+$ && ${sdk%%.*} =~ ^[0-9]+$ && $xcode_major -ge 26 && ${sdk%%.*} -ge 26 ]] || exit 2
umask 077
work=$(mktemp -d "${TMPDIR:-/tmp}/MilesWrite-store.XXXXXXXX")
trap '[[ -z ${work:-} ]] || rm -rf -- "$work"' EXIT
mkdir "$work/device"
for source in Podfile MilesWrite.xcodeproj MilesWrite MilesWriteTests MilesWriteUITests StudyWidget NoteOCR; do
  ditto "$source" "$work/device/$source"
done
# The project resolves this reference relative to device/MilesWrite (two levels up).
mkdir "$work/shared"
ditto ../shared/tutor-prompts.json "$work/shared/tutor-prompts.json"
if [[ -f Podfile.lock ]]; then ditto Podfile.lock "$work/device/Podfile.lock"; fi
(
  cd "$work/device"
  export MILES_DEVICE_COPY=1 MILES_DEVICE_MODE=store COCOAPODS_DISABLE_STATS=true
  if [[ -f Podfile.lock ]]; then pod install --deployment; else pod install; fi
  for sdk in MLKitCommon MLKitDigitalInkRecognition MLKitMDD; do
    if [[ -f "Pods/$sdk/NOTICES" ]]; then cat "Pods/$sdk/NOTICES" >> MilesWrite/ThirdPartyNotices.txt; fi
  done
)
xcodebuild -workspace "$work/device/MilesWrite.xcworkspace" -scheme MilesWrite -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$archive" -derivedDataPath "$work/DerivedData" \
  "DEVELOPMENT_TEAM=$team" "CURRENT_PROJECT_VERSION=$build" "GOODNOTEBILITY_SOURCE_SHA=$source_revision" CODE_SIGN_STYLE=Automatic \
  'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) STORE_LOCAL_FIRST' archive
# Refuse an archive with missing or stale prompts even when its signature is valid.
cmp ../shared/tutor-prompts.json "$archive/Products/Applications/MilesWrite.app/tutor-prompts.json"
/usr/bin/codesign --verify --strict --deep "$archive/Products/Applications/MilesWrite.app"
echo 'Local archive only. Review privacy manifests and validate with Xcode Organizer; nothing was uploaded.'
