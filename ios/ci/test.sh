#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
device=$(xcrun simctl list devices available --json | jq -er '
  [.devices | to_entries[] | select(.key | contains(".iOS-"))
    | .key as $runtime | .value[] | select(.name | startswith("iPad"))
    | {udid, runtime: ($runtime | split(".iOS-")[1] | split("-") | map(tonumber))}]
  | sort_by(.runtime) | last | .udid')
if [[ ${GITHUB_REF:-} == refs/heads/feature/write-ios || ${GITHUB_REF:-} == refs/heads/release/ios-* ]]; then
  collect_previews() {
    if [[ -d $bundle ]]; then
      xcrun xcresulttool export attachments --path $bundle --output-path build/Previews || true
    fi
  }
  trap collect_previews EXIT
fi
bundle="build/Tests-$(uuidgen).xcresult"
# Release branches rerun the integration checks needed to ship after feature CI.
checks=()
if [[ ${GITHUB_REF:-} == refs/heads/release/ios-* ]]; then
  checks=(
    -only-testing:MilesWriteTests/PencilTests
    -only-testing:MilesWriteTests/CloudTests/testShelfSkipsOnlyUnchangedReceiptedFiles
    -only-testing:MilesWriteTests/SettingsTests/testCooperativeWorkPriorities
    -only-testing:MilesWriteTests/BoardTests/testJournalReplaysOnceAndCannotFollowANewerCheckpoint
    -only-testing:MilesWriteTests/BoardTests/testSaveBeforeSwitchWinsAgainstQueuedSnapshot
    -only-testing:MilesWriteTests/BoardTests/testAutosaveCheckpointsRestoredPageInkBeforeNewStrokes
    -only-testing:MilesWriteTests/WebInkTests
    -only-testing:MilesWriteTests/CloudTests/testLinkedDrawingDoesNotReuploadConvertedInkAndKeepsRemoteKeys
    -only-testing:MilesWriteTests/InkModelTests
    -only-testing:MilesWriteTests/AssistantTests/testDirectTutorStreamsAndRejectsTruncatedTools
    -only-testing:MilesWriteTests/AssistantTests/testLessonNotesIsolatedAndBounded
    -only-testing:MilesWriteTests/AssistantTests/testLessonExerciseAndEditableGeometry
    -only-testing:MilesWriteTests/SearchTests/testDurableChineseIndexAndRevisionChanges
    -only-testing:MilesWriteTests/SearchTests/testCacheReplacedOnAtomicSave
    -only-testing:MilesWriteTests/SearchTests/testLassoKeepsOnlySelectedInkAndPreservesSource
    -only-testing:MilesWriteTests/SearchTests/testPaddleCTCAndDetectorEdges
    -only-testing:MilesWriteTests/SearchTests/testPaddleSmallRealDetectionAndRecognition
    -only-testing:MilesWriteTests/SearchTests/testPinnedPaddleOriginsAndRedirectBoundaries
    -only-testing:MilesWriteTests/AssistantTests/testDeliveryClaimsQuestionOnceRetainsRetryAndKeepsNewDraft
    -only-testing:MilesWriteTests/AssistantTests/testWorkspaceLookupRespectsDirectoryAndArchiveBoundaries
    -only-testing:MilesWriteTests/DocsTests
    -only-testing:MilesWriteTests/CloudTests/testSilentDriveTokenAndUploadReleaseSettingsAndPermitRetry
    -only-testing:MilesWriteTests/CloudTests/testCancelManualAndAutomaticTransfersPreservesDriveCheckpoint
    -only-testing:MilesWriteTests/CloudTests/testStaleDriveGrantDoesNotLeaveUserWaitingOrSendPayload
    -only-testing:MilesWriteTests/CloudTests/testLargeUploadHonorsChunkAcknowledgements
    -only-testing:MilesWriteTests/BoardTests/testCategoriesPersistAndCannotCrossWorkspaces
    -only-testing:MilesWriteTests/SettingsTests/testTutorPlacementResetsToCurrentViewportAfterZoom
    -only-testing:MilesWriteTests/BoardTests/testAutomaticLocalTitleRespectsManualTitlesAndWorkspace
    -only-testing:MilesWriteUITests/HomeTests
    -only-testing:MilesWriteUITests/SettingsNavigationTests
  )
fi
xcodebuild test ${checks[@]+"${checks[@]}"} -resultBundlePath "$bundle" -project MilesWrite.xcodeproj -scheme MilesWrite \
  -destination "platform=iOS Simulator,id=$device" -parallel-testing-enabled NO \
  -derivedDataPath build/TestData -configuration Debug

if [[ ${GITHUB_REF:-} == refs/heads/feature/write-ios || ${GITHUB_REF:-} == refs/heads/release/ios-* ]]; then
  xcrun simctl bootstatus "$device" -b
  xcrun simctl install "$device" build/TestData/Build/Products/Debug-iphonesimulator/MilesWrite.app
  xcrun simctl launch --terminate-running-process "$device" bar.miles.MilesWrite
  sleep 3
  xcrun simctl io "$device" screenshot build/iPad.png
  dir=$(xcrun simctl get_app_container "$device" bar.miles.MilesWrite data)
  if [[ -f "$dir/Documents/interop-fixture.mileswrite" ]]; then
    cp "$dir/Documents/interop-fixture.mileswrite" build/interop-fixture.mileswrite
  fi
fi
