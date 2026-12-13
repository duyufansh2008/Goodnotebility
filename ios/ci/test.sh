#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
device=$(xcrun simctl list devices available --json | jq -er '
  [.devices | to_entries[] | select(.key | contains(".iOS-"))
    | .value[] | select(.name | startswith("iPad"))] | last | .udid')
xcodebuild test -project MilesWrite.xcodeproj -scheme MilesWrite \
  -destination "platform=iOS Simulator,id=$device" -parallel-testing-enabled NO \
  -derivedDataPath build/TestData -configuration Debug
