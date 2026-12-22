# Validate the combined change before advancing main

Green individual PRs do not prove their combination. This is a read-only **full iPad XCTest** gate on the proposed combined commit, not a PR smoke check, device build, IPA, signing or release. The workflow has no write permission, no manual dispatch and never merges.

> 日常开发使用[异步流程](parallel-development.md)和[有序集成队列](macos-runner.md#有序集成队列)。以下手动预演只适用于已明确启用的独立候选验证。不要并行推进同一候选、暂停他人开发或绕过队列直接推送主线。

### Optional manual preview of one candidate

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

### Read-only lookahead for the next single PR

While the integrator waits for one PR, another maintainer can inspect a **different** reviewed PR against **current main**, without checking out that PR, creating a ref, using a runner or dispatching a workflow. Run the trusted copy of the tool from main with a GitHub CLI login that can read repository contents, PRs and Actions. Do not run scripts from an untrusted PR or put credentials in the plan.

```sh
python3 ios/ci/preview_lookahead.py inspect --repo OWNER/REPO --pr NUMBER > candidate.json
python3 ios/ci/preview_lookahead.py recheck --repo OWNER/REPO --pr NUMBER < candidate.json
```

This opt-in command only reads GitHub metadata and prints JSON. Its identity pins the repository, PR number, current main, PR head, synthetic two-parent commit **and tree**. An edit, retarget, closed/draft PR, conflict, different repository, changed main (even with the same tree), missing information or inconsistent responses invalidates the plan. Once the preceding PR lands, inspect again against the new main. This is not a prediction of future main or a group validation.

| Preview observation | What to do |
| --- | --- |
| `already-in-flight` | Wait on the reported exact run rather than request another one. |
| `review-exact-proof` | The exact attempt contained successful tests and its final identity step. Recheck all normal reviews/checks and run the existing **proof** command immediately before promotion. |
| `no-run-observed`, `no-successful-preview` or `ambiguous-runs` | No usable recommendation. Inspect the preview ref and run history; a missing listing alone is **not** permission to create a preview. |

Recheck ignores the saved run observation and queries it anew. Exit zero means an observation was made, **not** that merging is permitted. No result creates a check, launches code, cancels work, merges, or replaces branch protection. The plan does not attest to an unreviewed workflow or to future commits. GitHub API details: [workflow runs](https://docs.github.com/en/rest/actions/workflow-runs#list-workflow-runs-for-a-workflow) and [jobs for one attempt](https://docs.github.com/en/rest/actions/workflow-jobs#list-jobs-for-a-workflow-run-attempt).

### Organization repository

The same file handles native `merge_group: checks_requested` for main. It checks out and verifies the event's synthetic head SHA and runs `ios/ci/test.sh full`. For native queues the hosting organization must configure the queue and applicable required checks in GitHub; merging this file does not turn them on. Other required PR workflows must also report on merge groups. Do not require this queue-only context as a pre-enqueue PR check unless a matching PR-stage check is configured; a missing required check will wait rather than prove anything.

The dedicated full gate reuses the normal offline suite (the separately opt-in live OCR network fixture stays excluded); no branch name can select smoke or preview mode in this workflow.

### Which runs can supersede each other?

| Event | Concurrency and proof |
| --- | --- |
| Ordinary pull request | Web and iOS use distinct workflow namespaces and the PR number (not a contributor's branch name). New activity on that PR may cancel an older run. Another PR cannot cancel it. A manual rerun of an old attempt is isolated by run ID and cannot evict a new revision. Still verify the current head: arrival order is not evidence of freshness. |
| Push to main, a release branch or a release tag; manual dispatch | Each event has its own workflow run identity. A later push or manual request cannot discard its evidence or silently replace a pending request. The device job for Ad Hoc signing on main additionally queues sign requests instead of signing in parallel. |
| Personal combined preview | Creation of an immutable preview ref is the opt-in signal. Only one personal preview tests at once; an update or deletion is not a new candidate. The original base/head/ref must still match both before and after full XCTest, and at promotion. If stale, rebuild the candidate first. |
| Native merge group (eligible organization repositories only) | A distinct synthetic SHA has its own slot, independent of personal previews. GitHub controls group membership and merge order; a personal preview never counts as a native check. |

The [Actions concurrency queue](https://docs.github.com/en/actions/how-tos/write-workflows/choose-when-workflows-run/control-workflow-concurrency) schedules **work**, not merges. Its `max` policy retains up to 100 pending jobs per group; if the queue fills, retry a dropped request only after rechecking its identity. Do not use arrival order to choose the next PR. No queue entry grants permission to write main.

**Check names:** For a normal internal iOS-changing PR, check `Goodnotebility iOS / simulator`, `Goodnotebility iOS / build` and `Web, server and shared resources / verify`. A PR selector can legitimately run less than the full suite. For reviewed combined changes use `iOS combined merge verification / Combined iPad XCTest`: the full runner requires observed passing tests in **both** `MilesWriteTests` and `MilesWriteUITests`. A missing, skipped or cancelled check is not a passing check. Manually triggered matrix results, the exact-main carrier and skip-marked administrative changes do not replace the tag's existing same-commit release gate or enable branch protection. After upgrading this proof script, recreate or rerun a candidate **containing the new workflow**; an old attempt without the final identity check is deliberately not accepted.
