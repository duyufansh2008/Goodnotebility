#!/bin/bash
# The output is a closed enum consumed by the workflow, never an arbitrary command.
set -euo pipefail
sign=${REQUEST_SIGN:-false}
unsigned=${REQUEST_UNSIGNED:-false}
case "$sign:$unsigned" in
  false:false)
    case "${GITHUB_EVENT_NAME:?}:${GITHUB_REF:?}" in
      push:refs/tags/ios-v*) echo unsigned ;;
      *) echo verify ;;
    esac ;;
  true:false)
    [[ $GITHUB_EVENT_NAME == workflow_dispatch && $GITHUB_REF == refs/heads/main ]] || {
      echo 'Signing is restricted to manual dispatch on main.' >&2; exit 1;
    }
    echo adhoc ;;
  false:true)
    [[ $GITHUB_EVENT_NAME == workflow_dispatch && $GITHUB_REF == refs/heads/* ]] || {
      echo 'Manual unsigned artifacts require a branch dispatch.' >&2; exit 1;
    }
    echo unsigned ;;
  *) echo 'Select at most one explicit IPA option.' >&2; exit 1 ;;
esac
