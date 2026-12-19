#!/bin/bash
# Only the owner's fixed main workflow may install these repository runners.
set -euo pipefail
set +x
umask 077
repo=duyufansh2008/Goodnotebility
volume=/Volumes/CI-Storage
[[ "${GITHUB_WORKFLOW_REF:-}" == "$repo/.github/workflows/light-runners.yml@refs/heads/main" ]]
[[ "$GITHUB_EVENT_NAME" == workflow_dispatch && "$GITHUB_REF" == refs/heads/main && "$GITHUB_REPOSITORY" == "$repo" ]]
[[ "$GITHUB_ACTOR" == "${repo%/*}" && "$GITHUB_TRIGGERING_ACTOR" == "$GITHUB_ACTOR" ]]
[[ "$RUNNER_OS" == macOS && "$RUNNER_ARCH" == ARM64 && "$(id -u)" != 0 ]]
[[ $(git rev-parse HEAD) == "$GITHUB_SHA" ]]
[[ $(cd "$volume" && pwd -P) == "$volume" && $(df -Pk "$volume" | awk 'NR==2 {print $NF}') == "$volume" ]]
[[ $(cd "$RUNNER_TEMP" && pwd -P) == "$volume/Goodnotebility-Web-Runner/_work/"* ]]
[[ $(df -Pk "$volume" | awk 'NR==2 {print int($4/1024/1024)}') -ge 20 ]]
archive="$RUNNER_TEMP/runner-arm64.tgz"
checksum=25a065af409ffa317ab4d5a3b614dd15fc9c40f2172bc1b35a1b1258e919a388
case "$1" in
  download)
    curl --proto '=https' --proto-redir '=https' --fail --silent --show-error --location --retry 3 --max-time 250 \
      'https://github.com/actions/runner/releases/download/v2.338.2/actions-runner-osx-arm64-2.338.2.tar.gz' -o "$archive"
    ;;
  install) [[ -n ${LIGHT_REGISTRATION:-} ]] || { echo '缺少临时注册凭据'; exit 1; } ;;
  *) exit 2 ;;
esac
[[ -f "$archive" && ! -L "$archive" ]]
echo "$checksum  $archive" | shasum -a 256 -c -
if [[ "$1" == download ]]; then exit 0; fi

registration=$LIGHT_REGISTRATION
unset LIGHT_REGISTRATION
case "${RUNNER_SETUP:-}" in
  install) slots=(1 2 3 4) ;;
  expand) slots=(3 4) ;;
  install-simulator) slots=(simulator) ;;
  *) exit 2 ;;
esac
for slot in "${slots[@]}"; do
  if [[ "$slot" == simulator ]]; then
    name=Goodnotebility-Simulator-2
    # Keep this service out of legacy, signing and release workflows.
    labels=miles-sim-2
    gate="$volume/Goodnotebility-Simulator-Slots"
    if [[ ! -e "$gate" ]]; then mkdir -m 700 "$gate"; fi
    [[ -d "$gate" && -O "$gate" && ! -L "$gate" && "$(cd "$gate" && pwd -P)" == "$gate" ]]
    [[ "$(stat -f %Lp "$gate")" == 700 ]]
  else
    name="Goodnotebility-Light-$slot"
    # During expansion, keep new services out of the live pool until verified.
    labels="miles-light-$slot"
    if [[ "$RUNNER_SETUP" == install ]]; then labels="miles-light,$labels"; fi
  fi
  root="$volume/$name"
  echo "准备运行器 $name"
  if [[ ! -e "$root" ]]; then
    stage=$(mktemp -d "$volume/.$name.XXXXXXXX")
    tar -xzf "$archive" -C "$stage"
    printf '%s\n' "$repo/$name" > "$stage/.goodnotebility-light"
    mv "$stage" "$root"
  fi
  [[ -d "$root" && ! -L "$root" && -O "$root" && ! -L "$root/.goodnotebility-light" ]]
  [[ $(cat "$root/.goodnotebility-light") == "$repo/$name" ]]
  cd "$root"
  [[ $(pwd -P) == "$root" && ! -L _work && ! -L .runner && ! -L .service ]]
  if [[ ! -e .runner ]]; then
    ACTIONS_RUNNER_INPUT_TOKEN="$registration" ./config.sh --unattended \
      --url "https://github.com/$repo" --name "$name" --work _work --labels "$labels"
  fi
  jq -e --arg name "$name" --arg repo "https://github.com/$repo" \
    '.agentName == $name and .gitHubUrl == $repo and .workFolder == "_work"' .runner >/dev/null
  if [[ ! -s .service ]]; then ./svc.sh install; fi
  if ! launchctl list "$(basename "$(cat .service)" .plist)" >/dev/null 2>&1; then
    ./svc.sh start
  fi
  echo "已为 $name 配置独立服务"
done
unset registration
