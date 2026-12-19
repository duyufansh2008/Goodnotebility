# Pilot: schedule slow test groups first

Only the manual [iPad split pilot](ios-split-pilot.md) uses this hint. All offline cases still run exactly once, in their existing indivisible groups; each group still receives its own job and a fresh simulator. No test bundles, saved data, retries or receipts cross runs. Required PR, main and release lanes are unchanged.

The matrix planner reads **metadata only**: up to the three latest successful manual main runs (updated within 30 days) of this workflow in this repository, and at most one jobs page for each exact run attempt. The read-only token is scoped to the planner; neither the producer nor the shards need Actions API permission. No logs, PR/fork artifacts, test output, names supplied by users or production credentials enter the planner.

Each future pilot shard’s job name includes a versioned digest of the actual Xcode build, SDK build, machine architecture, simulator model/runtime build and configuration, plus a separate digest of the complete expected test identifiers and filters for that shard. This lets the planner use GitHub’s own recorded job start/end times from compatible runs. It measures job occupancy, including setup/cleanup, **not** a per-test benchmark. A changed case or exclusion invalidates that group’s hint. No synthetic history or runner speed assumptions are used.

For each exact profile the planner prioritizes whole groups by descending median observed seconds. Ties retain canonical order; new/unmeasured groups follow in their original order. A cold start, missing permission, incompatible toolchain, stale test identifiers or malformed history cannot skip a test. The producer selects the matching profile at runtime. The existing guard, products digest, two-job cap and same-attempt fan-in still decide whether results count.

This is a **matrix priority hint**, not a hard two-machine assignment: GitHub controls actual start order and available Macs. Compare repeated real runs (queue, test wall time and total Mac minutes) before claiming an improvement. With no history yet, actual wall-time savings are unknown.

GitHub references: [workflow-run filters](https://docs.github.com/en/rest/actions/workflow-runs#list-workflow-runs-for-a-workflow), [attempt-scoped job metadata](https://docs.github.com/en/rest/actions/workflow-jobs#list-jobs-for-a-workflow-run-attempt).
