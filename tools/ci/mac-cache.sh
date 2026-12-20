#!/bin/bash
# One persistent runner, one job at a time. No cache lives inside the checkout.
set -euo pipefail
umask 077
[[ ${GITHUB_ACTIONS:-} == true && $RUNNER_OS == macOS && $RUNNER_ARCH == ARM64 ]] || exit 1
volume=/Volumes/CI-Storage
mount | grep -F " on $volume (" >/dev/null
for dir in "$GITHUB_WORKSPACE" "$RUNNER_TEMP" "$RUNNER_TOOL_CACHE"; do
  [[ "$(cd "$dir" && pwd -P)" == "$volume/"* ]] || { echo 'CI volume required' >&2; exit 1; }
done
# Record only initially absent, disposable paths inside this checkout. The runner
# removes its own temp directory after post-job steps. Never traverse a symlink.
cd "$GITHUB_WORKSPACE"
ledger="$RUNNER_TEMP/goodnotebility-outputs"
outputs=(ios/build node_modules dist dist-server public/search-v1 public/voice-xasr-v1)
if [[ $1 == cleanup ]]; then
  [[ -f "$ledger" && ! -L "$ledger" ]] || exit 0
  for path in "${outputs[@]}"; do
    grep -Fqx "$path" "$ledger" || continue
    [[ -d "$path" && ! -L "$path" && "$(cd "$path" && pwd -P)" == "$(pwd -P)/$path" ]] || continue
    rm -rf -- "./$path"
    echo "Cleaned job output $path"
  done
  rm -f -- "$ledger"
  df -Pk "$HOME" "$volume" | awk 'NR>1 { print int($4/1024/1024), "GiB free after cleanup" }'
  exit 0
fi
# Keep room for system updates and the per-job CoreSimulator device. Never prune user data.
check_space() {
  local free attempt
  for attempt in {0..18}; do
    free=$(df -Pk "$1" | awk 'NR == 2 {print int($4/1024/1024)}')
    if [[ ! $free =~ ^[0-9]+$ || $free -ge $3 || $attempt == 18 ]]; then break; fi
    if [[ $attempt == 0 ]]; then echo "$2 has $free GiB free, waiting for temporary space to return"; fi
    sleep 10
  done
  echo "$2 has $free GiB free"
  if [[ ! $free =~ ^[0-9]+$ || $free -lt $3 ]]; then
    echo "::error::$2 needs at least $3 GiB free to start this job."
    exit 1
  fi
}
slots=1
system_min=14
if [[ "$1" == simulator && ${MILES_SIM_POOL:-} == true ]]; then
  slots=2
  system_min=10
fi
check_space "$HOME" "System volume" "$system_min"
check_space "$volume" "CI volume" 20
case "$1" in
  device|simulator|web)
    (set -C; : > "$ledger")
    for path in "${outputs[@]}"; do
      if [[ ! -e "$path" && ! -L "$path" ]]; then echo "$path" >> "$ledger"; fi
    done
    echo "MILES_OUTPUT_LEDGER=$ledger" >> "$GITHUB_ENV"
    ;;
esac
scope=review
if [[ $GITHUB_REF == refs/heads/main || $GITHUB_REF == refs/tags/ios-v* ]]; then scope=main; fi
if [[ ${MILES_BATCH:-} == true ]]; then scope=review; fi
root="$RUNNER_TOOL_CACHE/Goodnotebility/v1/$scope"
mkdir -p "$root"
[[ "$(cd "$root" && pwd -P)" == "$volume/"* ]] || exit 1
echo "TMPDIR=$RUNNER_TEMP" >> "$GITHUB_ENV"

case "$1" in
  simulator|device|inventory|split)
    python3 tools/ci/mac_host_preflight.py --work-volume "$root" --host-job-slots "$slots" --simulators-per-runner 1 \
      --xcode-build 27C47 --sdk-version 27.3 --sdk-build 24C60
    xcode="$root/Xcode-27C47"
    mkdir -p "$xcode/packages" "$xcode/modules"
    echo "CLANG_MODULE_CACHE_PATH=$xcode/modules" >> "$GITHUB_ENV"
    echo "MILES_PACKAGE_CACHE_PATH=$xcode/packages" >> "$GITHUB_ENV"
    device_root="$xcode"
    if [[ $1 == simulator && $scope == review && ( -n ${GITHUB_HEAD_REF:-} || ${GITHUB_EVENT_NAME:-} == workflow_dispatch ) && -f ios/ci/mac_slots.py ]]; then
      xcode=$(python3 -B ios/ci/mac_slots.py "$xcode")
    fi
    if [[ $1 == device || ( $1 == simulator && ${MILES_OVERLAP:-} == true ) ]]; then
      echo "CP_HOME_DIR=$root/cocoapods" >> "$GITHUB_ENV"
      echo "CP_CACHE_DIR=$root/pod-downloads" >> "$GITHUB_ENV"
      echo "MILES_DEVICE_CACHE=$device_root/device" >> "$GITHUB_ENV"
    fi
    if [[ $1 == simulator ]]; then
      echo "MILES_SIMULATOR_CACHE=$xcode/simulator" >> "$GITHUB_ENV"
    fi
    ;;
  web)
    [[ $(node -p 'process.versions.node.split(".")[0]') == 26 ]] || exit 1
    web="$root/web"
    mkdir -p "$web"
    bun="$web/bun-1.4.5"
    if [[ ! -x "$bun/bun" ]]; then
      archive="$RUNNER_TEMP/bun.tgz"
      curl -fsSL --retry 3 --max-time 180 --proto '=https' \
        https://registry.npmjs.org/@oven/bun-darwin-aarch64/-/bun-darwin-aarch64-1.4.5.tgz -o "$archive"
      [[ $(openssl dgst -sha512 -binary "$archive" | openssl base64 -A) == '4MIFXHmctH2EhAxLXm2/qxNtv17dFtLJylvaOCsrgq6KSqHTs6eW5YSrJjRbJxYUJaR901fsN8JfZOa+CsWpWQ==' ]] || exit 1
      mkdir -p "$bun"
      tar -xzf "$archive" -C "$RUNNER_TEMP" package/bin/bun
      mv "$RUNNER_TEMP/package/bin/bun" "$bun/bun"
    fi
    export PATH="$bun:$PATH" BUN_INSTALL_CACHE_DIR="$web/packages"
    [[ $(bun --version) == 1.4.5 ]] || exit 1
    echo "$bun" >> "$GITHUB_PATH"
    {
      echo "BUN_INSTALL_CACHE_DIR=$BUN_INSTALL_CACHE_DIR"
      echo "PLAYWRIGHT_BROWSERS_PATH=$web/playwright"
      echo "WRITE_MODEL_CACHE=$web/ocr"
      echo "WRITE_VOICE_CACHE=$web/voice"
    } >> "$GITHUB_ENV"
    # Keep a single ready dependency tree per scope. Clone it before executing tests.
    key=$( { shasum -a 256 package.json bun.lock; node --version; bun --version; } | shasum -a 256 | cut -d' ' -f1)
    deps="$web/dependencies"
    if [[ -x "$deps/node_modules/.bin/playwright" && -f "$deps/key" && $(cat "$deps/key") == "$key" ]]; then
      echo "Reusing locked Web dependencies ($scope)"
      cp -cR "$deps/node_modules" node_modules
    else
      bun install --frozen-lockfile
      rm -rf "$deps"
      mkdir "$deps"
      cp -cR node_modules "$deps/node_modules"
      echo "$key" > "$deps/key"
    fi
    ;;
  *) echo 'Unknown CI job' >&2; exit 2 ;;
esac
