#!/bin/bash
# Tag-only optimization. A miss/expired record/API error always falls back to local XCTest.
set -euo pipefail
commit=$(git rev-parse 'HEAD^{commit}')
runs="repos/$GITHUB_REPOSITORY/actions/workflows/ios.yml/runs"
proof=""
if run=$(gh api "$runs?branch=main&event=push&head_sha=$commit&status=success&per_page=1" |
   jq -er --arg sha "$commit" --arg repo "$GITHUB_REPOSITORY" '
     .workflow_runs[] | select(.head_sha == $sha and .head_branch == "main" and .event == "push"
       and .head_repository.full_name == $repo and .conclusion == "success")
     | "\(.id)/attempts/\(.run_attempt)"') &&
   [[ "$run" =~ ^[1-9][0-9]*/attempts/[1-9][0-9]*$ ]] &&
   gh api "repos/$GITHUB_REPOSITORY/actions/runs/$run/jobs?per_page=100" |
     jq -e --arg sha "$commit" --argjson id "${run%%/*}" --argjson attempt "${run##*/}" '
       any(.jobs[]; .name == "simulator" and .status == "completed" and .conclusion == "success"
         and .run_id == $id and .head_branch == "main" and .head_sha == $sha
         # The attempt-specific endpoint binds the optional job-level field when it is absent.
         and ((has("run_attempt") | not) or .run_attempt == $attempt)
         and any(.steps[]; .name == "Record verified full iPad XCTest" and .conclusion == "success"))' >/dev/null; then
  proof="${run%%/*}"
  echo "Using successful main XCTest for $commit: run $run"
else
  echo "No verified full main XCTest for $commit; running tests on this tag."
fi
printf 'run=%s\n' "$proof" >> "$GITHUB_OUTPUT"
