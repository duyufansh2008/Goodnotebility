#!/bin/bash
# Run the same checks on standalone and combined candidates.
set -euo pipefail
node ios/ci/icons.mjs --check
node ios/ci/journal.mjs --check
node ios/ci/tutor.mjs --check
swiftc -typecheck -swift-version 6 -warnings-as-errors -strict-concurrency=complete ios/MilesWrite/Assistant/TutorPhotos.swift ios/MilesWrite/Settings/DiagnosticSamples.swift ios/MilesWrite/Sync/CloudBrowserAuthorization.swift
swiftc -swift-version 6 -warnings-as-errors -strict-concurrency=complete ios/MilesWrite/Ink/{GraphExpression,MathGraph,GraphSketch}.swift ios/MilesWrite/Assistant/TutorIntent.swift ios/ci/GraphChecks.swift -o "$RUNNER_TEMP/GraphChecks"
"$RUNNER_TEMP/GraphChecks"
swiftc ios/MilesWrite/Ink/InkModel.swift ios/MilesWrite/Assistant/TutorPhotos.swift ios/MilesWrite/Settings/DiagnosticSamples.swift ios/ci/CanvasChecks.swift -o "$RUNNER_TEMP/CanvasChecks"
"$RUNNER_TEMP/CanvasChecks" "$RUNNER_TEMP/diagnostic-fixture.json"
node ios/ci/check-diagnostic.mjs "$RUNNER_TEMP/diagnostic-fixture.json"
python3 ios/ci/test_device_mode.py
python3 ios/ci/test_signing.py
python3 ios/ci/test_lanes.py
python3 ios/ci/test_pr_tests.py
pod --version
