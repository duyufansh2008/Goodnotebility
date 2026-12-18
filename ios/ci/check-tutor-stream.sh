#!/usr/bin/env bash
set -euo pipefail
ios=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# Bundle.main resolves resources next to this command-line executable.
cp "$ios/MilesWrite/TutorTools.json" "$ios/../shared/tutor-prompts.json" "$tmp/"
"${SWIFTC:-swiftc}" -module-cache-path "$tmp/cache" -swift-version 6 -strict-concurrency=complete -warnings-as-errors \
  "$ios/MilesWrite/Assistant/TutorCompletion.swift" "$ios/ci/TutorCompletionChecks.swift" -o "$tmp/check"
"$tmp/check"
