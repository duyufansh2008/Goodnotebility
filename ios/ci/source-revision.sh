#!/bin/bash
# Only attest a clean checkout. Unknown/manual builds should say "unavailable", not guess a tag.
if sha=$(git rev-parse --verify HEAD 2>/dev/null) && changes=$(git status --porcelain --untracked-files=normal 2>/dev/null) &&
   [[ -z $changes && $sha =~ ^[0-9a-f]{40}$ ]]; then
  printf '%s' "$sha"
fi
