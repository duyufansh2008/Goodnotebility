#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# No implicit branch-dependent test selection when reproducing a run locally.
suite=${1:-full}
case "$suite" in changed|smoke|full|preview|ocr|focused|ui-peer) ;; *) echo "Usage: $0 [changed|smoke|full|preview|ocr|focused]" >&2; exit 2;; esac
if [[ ${MILES_SIM_POOL:-} == true && -n ${MILES_SIMULATOR_CACHE:-} && ${MILES_GATE_HELD:-} != 1 ]]; then
  exec python3 -B ci/native_slot.py "$suite"
fi
mkdir -p build
out=$(mktemp -d build/Tests.XXXXXXXX)
if [[ -n ${GITHUB_OUTPUT:-} ]]; then printf 'dir=ios/%s\n' "$out" >> "$GITHUB_OUTPUT"; fi
phase=选择测试
created_device=
finish() {
  local status=$? cleanup=0
  if [[ -n "$created_device" ]]; then
    xcrun simctl shutdown "$created_device" >/dev/null 2>&1 || true
    xcrun simctl delete "$created_device" || cleanup=$?
    if [[ $status == 0 && $cleanup != 0 ]]; then status=$cleanup; phase=清理模拟器; fi
  fi
  if [[ $status != 0 ]]; then
    python3 -B ci/failure_summary.py "$out" "$suite" "$phase" "$status" ||
      echo '无法生成失败摘要，请查看本次步骤日志。' >&2
  fi
  exit "$status"
}
trap finish EXIT
# "changed" is fail-closed: missing/unrecognized provenance or paths use
# the ordinary full suite, including all of its normal verification steps.
if [[ "$suite" == changed ]]; then
  python3 ci/pr_tests.py > "$out/pr-suites.txt"
  if grep -qx full "$out/pr-suites.txt"; then suite=full; fi
  echo "PR test selection:"; cat "$out/pr-suites.txt"
elif [[ "$suite" == focused ]]; then
  python3 -B ci/recheck.py "${RECHECK_SUITE:?}" > "$out/focus.txt"
  [[ -s "$out/focus.txt" ]] || exit 1
fi
bundle="$out/Test.xcresult"
printf 'XCTest %s: %s\n' "$suite" "$out"

phase=准备测试参数
checks=()
count=0
live_ocr=MilesWriteTests/SearchTests/testLivePaddleModelsAndVerifiedCacheReuse
case "$suite" in
focused)
  while IFS= read -r group; do checks+=("-only-testing:$group"); done < "$out/focus.txt"
  [[ ${#checks[@]} -gt 0 ]] || exit 1
  ;;
smoke|changed)
  # Release-critical and offline: real persistence, readable recovery, touch
  # fidelity, sync conflict, local privacy, and portable notes.
  methods=()
  while IFS= read -r method; do methods+=("$method"); done < ci/smoke-tests.txt
  [[ ${#methods[@]} -gt 0 ]] || { echo 'Empty smoke selection' >&2; exit 1; }
  count=${#methods[@]}
  for method in "${methods[@]}"; do
    # A whole-suite selector already includes any core methods in that suite.
    if [[ "$suite" != changed ]] || ! grep -Fqx "MilesWriteTests/${method%/*}" "$out/pr-suites.txt"; then
      checks+=("-only-testing:MilesWriteTests/$method")
    fi
  done
  if [[ "$suite" == changed ]]; then
    while IFS= read -r group; do checks+=("-only-testing:$group"); done < "$out/pr-suites.txt"
    checks+=("-skip-testing:$live_ocr")
    count=0  # Whole suites vary in size. Verify actual core and suite passes below.
  fi
  ;;
ocr)
  checks=("-only-testing:$live_ocr")
  count=1
  ;;
full|preview)
  # Release does not depend on reaching a third-party CDN or downloading models.
  checks=("-skip-testing:$live_ocr")
  ;;
esac
# Local credit is limited to the current PR. Never offer a mixed result to main.
if [[ -n ${MILES_IPAD_PROOF:-} && ${GITHUB_EVENT_NAME:-} == pull_request &&
      ( "$suite" == full || "$suite" == changed ) ]]; then
  original_checks=("${checks[@]}")
  python3 -B ci/local_ipad.py subtract "$out" "${original_checks[@]}"
  if [[ -f "$out/remaining.txt" ]]; then
    echo 'reused=local-ipad' >> "${GITHUB_OUTPUT:?}"
    if [[ ! -s "$out/remaining.txt" ]]; then
      echo '本次选测已由同一提交的真机测试完整覆盖，未启动模拟器。'
      exit 0
    fi
    checks=()
    while IFS= read -r selector; do checks+=("$selector"); done < "$out/remaining.txt"
  fi
fi

phase=准备模拟器
derived=build/TestData
if [[ -n ${MILES_SIMULATOR_CACHE:-} ]]; then
  derived="$MILES_SIMULATOR_CACHE/DerivedData"
  mkdir -p "$derived"
  if [[ -d "$derived/Build" ]]; then echo 'Reusing simulator DerivedData'; fi
  # A fresh device keeps XCTest away from the owner's apps and previous test accounts.
  runtime=com.apple.CoreSimulator.SimRuntime.iOS-27-3
  xcrun simctl list runtimes --json | jq -e --arg rt "$runtime" \
    '.runtimes[] | select(.identifier == $rt and .buildversion == "24C64" and .isAvailable)' >/dev/null
  kind=$(xcrun simctl list devices available --json | jq -er --arg rt "$runtime" \
    'first(.devices[$rt][] | select(.name == "iPad Pro 13-inch (M4)") | .deviceTypeIdentifier)')
  device=$(xcrun simctl create "Goodnotebility-$GITHUB_RUN_ID-$GITHUB_RUN_ATTEMPT-${RECHECK_PART:-0}" "$kind" "$runtime")
  [[ "$device" =~ ^[A-Fa-f0-9]{8}(-[A-Fa-f0-9]{4}){3}-[A-Fa-f0-9]{12}$ ]] || exit 1
  created_device=$device
else
  device=$(xcrun simctl list devices available --json | jq -er '
    [.devices | to_entries[] | select(.key | contains(".iOS-"))
      | .key as $runtime | .value[] | select(.name | startswith("iPad"))
      | {udid, runtime: ($runtime | split(".iOS-")[1] | split("-") | map(tonumber))}]
    | sort_by(.runtime, .udid) | last | .udid // error("no available iPad simulator")')
fi

if [[ "$suite" == ui-peer ]]; then
  phase=执行界面分片
  [[ ${MILES_GATE_HELD:-} == 1 && ${MILES_UI_SPLIT:-} == true ]] || exit 1
  python3 -B ci/ui_split.py "$device" "$out"
  exit 0
fi

# Preserve just the XCTest filters, before adding driver or package flags.
selection=("${checks[@]}")
export TEST_RUNNER_MILESWRITE_PREVIEWS=0
if [[ "$suite" == preview ]]; then export TEST_RUNNER_MILESWRITE_PREVIEWS=1; fi
if [[ -n ${GITHUB_STEP_SUMMARY:-} ]]; then
  printf '本次 XCTest 范围为 `%s`，受测提交为 `%s`。\n' "$suite" "$(git rev-parse HEAD)" >> "$GITHUB_STEP_SUMMARY"
  if [[ "$suite" == changed ]]; then
    echo "保留核心冒烟测试，追加以下套件。" >> "$GITHUB_STEP_SUMMARY"
    sed 's/^/- /' "$out/pr-suites.txt" >> "$GITHUB_STEP_SUMMARY"
  elif [[ "$suite" == focused ]]; then
    sed 's/^/- /' "$out/focus.txt" >> "$GITHUB_STEP_SUMMARY"
  fi
fi
phase=编译与执行
if [[ -n ${MILES_SIMULATOR_CACHE:-} && ( "$suite" == full || "$suite" == changed || "$suite" == focused ) ]]; then
  mode=--simulator
  if [[ "$suite" == focused ]]; then mode=--focused; fi
  python3 -B ci/cached_xcodebuild.py "$mode" "$device" "$derived" "$bundle" "${checks[@]}" \
    2>&1 | tee "$out/xcodebuild.log"
else
  driver=(xcodebuild)
  if [[ -n ${MILES_SIMULATOR_CACHE:-} ]]; then driver=(python3 -B ci/cached_xcodebuild.py); fi
  if [[ -n ${MILES_PACKAGE_CACHE_PATH:-} ]]; then checks+=(-packageCachePath "$MILES_PACKAGE_CACHE_PATH"); fi
  "${driver[@]}" test "${checks[@]}" -resultBundlePath "$bundle" -project MilesWrite.xcodeproj -scheme MilesWrite \
    -destination "platform=iOS Simulator,id=$device" -parallel-testing-enabled NO \
    -derivedDataPath "$derived" -configuration Debug 2>&1 | tee "$out/xcodebuild.log"
fi

# A stale selector or empty test plan must not silently produce a green check.
phase=核对结果计数
if [[ "$suite" == focused && -s "$out/lane-0.json" ]]; then
  [[ -s "$out/summary.json" ]] || exit 1
elif [[ ${MILES_ADAPTIVE:-} != true || ( "$suite" != full && "$suite" != changed ) ]]; then
  xcrun xcresulttool get test-results summary --path "$bundle" > "$out/summary.json"
fi
jq -e --argjson count "$count" '
  .result == "Passed" and .failedTests == 0 and (.passedTests | type == "number")
  and .passedTests > 0 and ($count == 0 or .passedTests == $count)
' "$out/summary.json" >/dev/null || { cat "$out/summary.json" >&2; exit 1; }

phase=核对测试范围与凭据
if [[ "$suite" == preview || ( ( "$suite" == full || "$suite" == changed ) && ${MILES_ADAPTIVE:-} != true ) ]]; then
  verification=$(python3 -B ci/parallel_gate.py "$out" "${selection[@]}")
  printf '%s\n' "$verification"
  if [[ -n ${GITHUB_STEP_SUMMARY:-} ]]; then printf '%s\n' "$verification" >> "$GITHUB_STEP_SUMMARY"; fi
fi

if [[ -f "$out/remaining.txt" ]]; then
  python3 -B ci/local_ipad.py verify "$out" "${original_checks[@]}"
elif [[ "$suite" == changed ]]; then
  python3 ci/pr_tests.py --verify "$out/xcodebuild.log" "$out/pr-suites.txt" "${methods[@]}"
elif [[ "$suite" == full ]]; then
  if [[ ${MILES_ADAPTIVE:-} == true ]]; then python3 -B ci/offline_gate.py "$out"; fi
  if [[ ! -f "$out/reused-run" ]]; then python3 ci/full-test-evidence.py "$out"; fi
elif [[ "$suite" == focused ]]; then
  python3 -B ci/recheck.py "$RECHECK_SUITE" "$out"
fi

if [[ "$suite" == preview ]]; then
  phase=导出预览
  xcrun xcresulttool export attachments --path "$bundle" --output-path "$out/Previews"
  xcrun simctl bootstatus "$device" -b
  xcrun simctl install "$device" "$derived/Build/Products/Debug-iphonesimulator/MilesWrite.app"
  xcrun simctl launch --terminate-running-process "$device" bar.miles.MilesWrite
  sleep 3  # Presentation artifact only; never used as a test assertion.
  xcrun simctl io "$device" screenshot "$out/iPad.png"
  dir=$(xcrun simctl get_app_container "$device" bar.miles.MilesWrite data)
  if [[ -f "$dir/Documents/interop-fixture.mileswrite" ]]; then
    cp "$dir/Documents/interop-fixture.mileswrite" "$out/"
  fi
fi
