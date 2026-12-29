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
# These checks use builtins and repository sources. Any script drift returns
# to the normal locked tree. Never retry a failed resource assertion.
minimal_shared() {
  local expected actual status log
  expected='node ios/ci/icons.mjs --check && node ios/ci/journal.mjs --check && node ios/ci/tutor.mjs --check && bun ios/ci/check-ink-model.ts'
  actual=$(node -p 'const s=require("./package.json").scripts; s["precheck:shared"] || s["postcheck:shared"] ? "" : s["check:shared"]') || return 1
  [[ "$actual" == "$expected" && ! -e node_modules && ! -L node_modules ]] || return 1
  log="$RUNNER_TEMP/shared-resources.log"
  if ( node ios/ci/icons.mjs --check &&
       node ios/ci/journal.mjs --check &&
       node ios/ci/tutor.mjs --check &&
       bun --no-install ios/ci/check-ink-model.ts ) >"$log" 2>&1; then
    cat "$log"
    echo "四项共享资源检查通过，无需复制依赖树。"
    return 0
  else
    status=$?
    cat "$log"
    if grep -Eq 'ERR_MODULE_NOT_FOUND|Cannot find (module|package)|MODULE_NOT_FOUND' "$log"; then
      echo "本地模块不足，返回锁定依赖准备。"
      return 1
    fi
    exit "$status"
  fi
}
web_sample() {
  # Correlate timestamps with the native runners. No load-based scheduling.
  python3 -B - "$1" <<'PY' || echo 'Web 资源采样不可用'
import json, sys, time
sys.path.insert(0, "ios/ci")
import recheck_pair
available, out = recheck_pair.memory_sample()
print("web-sample", json.dumps(dict(at=time.time(), phase=sys.argv[1],
      available_mib=available // 2**20, pressure=recheck_pair.pressure_level(),
      swapout_total_mib=None if out is None else out // 2**20)))
PY
}
if [[ $1 == cleanup ]]; then
  if [[ -n ${WRITE_MODEL_CACHE:-} ]]; then web_sample finish; fi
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
space_report=false
check_space() {
  local free attempt
  for attempt in {0..18}; do
    free=$(df -Pk "$1" | awk 'NR == 2 {print int($4/1024/1024)}')
    if [[ ! $free =~ ^[0-9]+$ || $free -ge $3 || $attempt == 18 ]]; then break; fi
    if [[ $attempt == 0 ]]; then echo "$2 has $free GiB free, waiting for temporary space to return"; fi
    sleep 10
  done
  echo "$2 has $free GiB free"
  if [[ "$1" == "$volume" && "$free" =~ ^[0-9]+$ && "$free" -lt 90 ]]; then
    space_report=true
    echo "::warning::CI 卷剩余 $free GiB，暂停自动预热、新分支缓存和历史测试包扩张。"
  fi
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
system_free=$(df -Pk "$HOME" | awk 'NR == 2 {print int($4/1024/1024)}')
if [[ $system_free =~ ^[0-9]+$ && $system_free -lt 30 ]]; then
  echo "::notice::系统卷剩余 $system_free GiB，低于 30 GiB 预警线，保留原启动与中止门槛。"
fi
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

# At most once per runner and scope per day under disk pressure. Limit the
# scan to known physical project paths, never follow links or delete entries.
if [[ $space_report == true && ! -L "$root/.last-space-report" ]] &&
   [[ ! -e "$root/.last-space-report" || -n $(find "$root/.last-space-report" -type f -mtime +0 -print) ]]; then
  for item in Xcode-27C47/{simulator,slot-{0..3},device,packages,modules} pod-downloads web/{dependencies,playwright,ocr,voice,packages}; do
    path="$root/$item"
    [[ -d "$path" && ! -L "$path" && "$(cd "$path" && pwd -P)" == "$path" ]] || continue
    du -skx "$path" 2>/dev/null | awk -v name="$item" '{printf "项目缓存 %s 约 %.1f MiB（含共享块）\n", name, $1/1024}' || true
  done
  touch "$root/.last-space-report" || true
fi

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
      if [[ $xcode == */review/Xcode-27C47/slot-[0-3] ]]; then
        mkdir -p "$xcode/simulator"
        [[ "$(cd "$xcode/simulator" && pwd -P)" == "$xcode/simulator" && ! -L "$xcode/simulator/.last-review-use" ]] || exit 1
        touch "$xcode/simulator/.last-review-use"
      fi
      echo "MILES_SIMULATOR_CACHE=$xcode/simulator" >> "$GITHUB_ENV"
    fi
    ;;
  web)
    [[ $(node -p 'process.versions.node.split(".")[0]') == 26 ]] || exit 1
    web="$root/web"
    mkdir -p "$web"
    bun="$web/bun-1.4.5"
    web_sample start
    setup_start=$SECONDS
    if [[ ! -x "$bun/bun" ]]; then
      archive="$RUNNER_TEMP/bun.tgz"
      curl -fsSL --retry 3 --max-time 180 --proto '=https' \
        https://registry.npmjs.org/@oven/bun-darwin-aarch64/-/bun-darwin-aarch64-1.4.5.tgz -o "$archive"
      [[ $(openssl dgst -sha512 -binary "$archive" | openssl base64 -A) == '4MIFXHmctH2EhAxLXm2/qxNtv17dFtLJylvaOCsrgq6KSqHTs6eW5YSrJjRbJxYUJaR901fsN8JfZOa+CsWpWQ==' ]] || exit 1
      echo "Bun 1.4.5 下载包大小 $(stat -f %z "$archive") 字节"
      mkdir -p "$bun"
      tar -xzf "$archive" -C "$RUNNER_TEMP" package/bin/bun
      mv "$RUNNER_TEMP/package/bin/bun" "$bun/bun"
    else
      echo "复用本机 Bun 1.4.5"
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
    if [[ ${MILES_SHARED_MODE:-} == compare ]]; then
      minimal_shared || { echo "::error::共享资源最小环境对照未完成"; exit 1; }
      echo "最小环境对照耗时 $((SECONDS - setup_start)) 秒，继续标准验证"
    fi
    if [[ -x "$deps/node_modules/.bin/playwright" && -f "$deps/key" && $(cat "$deps/key") == "$key" ]]; then
      if [[ ${MILES_SHARED_MODE:-} == only ]] && minimal_shared; then
        echo "共享资源准备和核验耗时 $((SECONDS - setup_start)) 秒"
        echo 'MILES_SHARED_VERIFIED=true' >> "$GITHUB_ENV"
        web_sample ready
        exit 0
      fi
      echo "Reusing locked Web dependencies ($scope)"
      cp -cR "$deps/node_modules" node_modules
    else
      echo "Web 依赖树缺失或锁定输入变化，使用本地包缓存安装"
      bun install --frozen-lockfile
      rm -rf "$deps"
      mkdir "$deps"
      cp -cR node_modules "$deps/node_modules"
      echo "$key" > "$deps/key"
    fi
    echo "Web 依赖准备耗时 $((SECONDS - setup_start)) 秒"
    web_sample ready
    ;;
  *) echo 'Unknown CI job' >&2; exit 2 ;;
esac
