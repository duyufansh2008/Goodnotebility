# Validate the combined change before advancing main

Green individual PRs do not prove their combination. This is a read-only **full iPad XCTest** gate on the proposed combined commit, not a PR smoke check, device build, IPA, signing or release. The workflow has no write permission, no manual dispatch and never merges.

### Personal-repository lane: one integrator, one candidate at a time

GitHub's [native merge queue](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/configuring-pull-request-merges/managing-a-merge-queue) is an organization-repository feature. The fallback below does not enable branch protection. It requires a trusted integrator, exclusive updates to main during promotion, reviewed same-repository PRs, and a GitHub login with ordinary push permission. If other people or bots can write at the same time, or direct fast-forwards are forbidden, **stop**: use server-enforced strict/up-to-date required checks instead. Never bypass required reviews or checks.

1. From a trusted checkout of main, finish the code review and existing required checks; select **one** open, non-draft PR into main. Freeze changes to its approved head during this operation. Never prepare an unreviewed candidate or run untrusted fork code.
2. When simulator testing is authorized, run `python3 ios/ci/merge_candidate.py prepare --repo OWNER/REPO --pr NUMBER`. This creates only a unique `ci/merge-preview/pr-N/SHA` branch at GitHub's temporary two-parent merge commit. It starts the combined check. It neither writes main nor changes the PR. A missing merge commit, a conflict, or a refresh of main/head is not a pass. An existing immutable preview ref can be reused only if all identities still match.
3. Wait for **iOS combined merge verification / Combined iPad XCTest** to finish on that exact SHA and obtain its Actions run ID. A skipped/failed/missing run or an old green PR job is not evidence. Read all normal PR review and check results too. Just before promotion:
   ```sh
   python3 ios/ci/merge_candidate.py proof --repo OWNER/REPO --pr NUMBER --sha SHA --run RUN_ID
   ```
   This fetches the current base, reviewed head and synthetic commit, validates both parents, and checks the exact workflow, repository, branch, commit and run attempt. The actual simulator step must have succeeded. If any identity changed, restart at step 1 and rerun. No polling creates or approves another candidate.
4. Only if repository policy allows this manual lane, while the PR head and base remain frozen, fetch the verified candidate into an isolated checkout, check that its SHA and first parent match the proof/current main, and fast-forward main to **that same commit object** with a normal, non-force push. Never use a force push, privileged token, or an automatic workflow push. An incompatible concurrent advance is rejected by normal Git fast-forward rules. Do **not** squash or rebase an already-tested candidate: that creates another commit. Verify remote main and the PR's merged state (the PR head is the second parent); if they differ, stop and investigate before removing the temporary preview branch. Recompute the next PR against this new main.

This process is procedural, not protection against another writer or a changed workflow. The exact-commit check is additional to approvals and any repository rules; it does not attest to App Store/device packaging or to real-user behavior.

### Organization repository

The same file handles native `merge_group: checks_requested` for main. It checks out and verifies the event's synthetic head SHA and runs `ios/ci/test.sh full`. For native queues the hosting organization must configure the queue and applicable required checks in GitHub; merging this file does not turn them on. Other required PR workflows must also report on merge groups. Do not require this queue-only context as a pre-enqueue PR check unless a matching PR-stage check is configured; a missing required check will wait rather than prove anything.

The dedicated full gate reuses the normal offline suite (the separately opt-in live OCR network fixture stays excluded); no branch name can select smoke or preview mode in this workflow.
