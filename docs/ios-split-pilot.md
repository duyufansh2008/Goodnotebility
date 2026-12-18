# Pilot: one simulator build, isolated XCTest shards

**Opt-in only.** Use **Actions → iPad split XCTest pilot → Run workflow → main**. Leave **native_compilation_cache** unchecked for normal build settings. See the [native compilation cache pilot](ios-native-compilation-cache.md) before opting in. An Ubuntu authorization job rejects forks, non-main refs and a SHA that is no longer main when the run starts. Every checkout uses the immutable dispatch SHA, not the moving branch. No push/PR/tag/release trigger, signing, IPA, new runner, deployment, or release-proof reuse. Run **Re-run all jobs** for a fresh attempt: partial reruns may not combine receipts or products from different attempts.

Once authorization succeeds for this run attempt, three jobs can start independently: the full offline inventory planner, Linux resource/test-plan checks, and one generic simulator build on the existing `xcode-27` runner label (`/Applications/Xcode_27.1.app/Contents/Developer`). Neither static checks nor the producer consume the planner’s output. Shards still wait for both the validated plan and products; a failed plan may overlap a producer but cannot start a simulator shard. Static checks remain mandatory at the final verdict. This adds one small Linux job and removes a scheduling dependency, not a measured duration. Mac runners must have the same Xcode build, simulator SDK, architecture and a matching available iOS runtime build/iPad device type. The build helper checks the source revision and dependency lock. These are requirements, not a claim about installed runner capacity. Shards download the same-run artifact by immutable ID and verify the build job's SHA-256 before using **test-without-building**. Sharing stops at simulator test products; no shared mutable DerivedData, simulator or test container. The producer may reuse one SHA-256-validated public Sherpa dependency archive on trusted main; cache misses never substitute for a build or test. No compiled artifacts cross runs. No production credentials.

The full plan may emit up to six nonempty shards with at most **two** Mac jobs in flight. Each uses a new iPad and runs XCTest serially within that shard. GitHub schedules against real capacity: one available Mac will serialize work. Cancellation is not success; shards continue independently after a sibling failure. The Ubuntu verdict requires every prerequisite to succeed, exactly the expected artifact set, and independently verified per-shard execution evidence for the exact commit/run/attempt. The Integration shard uses exclusions only (UI bundle, other unit shards and live OCR); mixing whole-target inclusion with nested exclusions would let Xcode’s `-only-testing` precedence defeat the split. No live OCR download. Existing serial/full and release evidence remain authoritative.

Logs and the xcresult summary from a failing shard are kept for one day when available. The CI receipt is kept for three days; products are kept for one. The temporary simulator is deleted after the test, including ordinary failures; an interrupted host may need its operator to remove a leftover `iPad-MW-split-…` device. No existing iPad is erased or repurposed.

**Optional boot/download overlap.** Leave **prewarm_simulator** unchecked for the original cold path.
On a disposable Mac only (a GitHub-hosted runner, or an operator-attested disposable VM with
`MILES_DISPOSABLE_XCODE_27=true`), checking it requests boot of the shard’s own new iPad *after*
validating the exact plan/product attempt and *before* downloading products. No extra Mac/device,
test installation, test result, warm snapshot, or inter-job state is created. After download the
shard rechecks the leased UUID, name, runtime and hardware, then waits up to 180 seconds for boot
readiness. Digest, source, toolchain, XCTest execution and receipts still follow their usual checks.
A boot/timeout/lease error fails the shard rather than retrying silently; cleanup runs even after
an ordinary download failure. A killed VM is the operator's responsibility, not a reusable cache.
The `Prewarm` suffix keeps these timings out of the cold scheduler. For benchmarking, alternate
cold and warm runs at the same SHA/configuration on equivalent disposable Macs; compare job and
boot/download elapsed time as well as failures and Mac minutes. No measured improvement is claimed.

**Before considering promotion:** run this pilot and the existing full offline lane on the same SHA, compare exact unit/UI membership and results, exercise a controlled failure/retry, and compare queue, build, upload/download, test wall time and total Mac minutes over repeated comparable runs. A single green pilot is not release evidence or a speedup measurement. Until verified on Apple hardware, don't change existing branch protection or release gates to use this pilot.

### Optional sparse checkout for planning

The manual `sparse_plan_checkout` switch affects only the Linux `plan` job. It
does not change checkout for static checks, Xcode builds, XCTest workers, or
the final receipt verifier. The default is still a full checkout. The opt-in
checkout reads complete test source directories (so newly added cases cannot
disappear), plans, both schemes and the CI helpers at the authorized commit.
Before producing the matrix, a local check binds the planner/imports to their
reviewed Git blobs and verifies all tracked input paths against the exact
commit, including files a sparse glob might otherwise miss. On a missing,
changed, or unrecognized input, the job obtains a **fresh full checkout** at
that same commit in a separate directory. New code in a changed helper is not
executed on an unverified sparse tree. Ordinary test inventory edits are data
and are accepted only when the complete current tree is present. The planner's full
mode imports the native ownership helper but does not load the Xcode project or
invoke its property-list converter; the helper still has a reviewed blob ID.

When the matrix planner changes, audit the matrix command and its transitive
reads before updating the reviewed IDs/input directories in
`tools/ci/prove_plan_checkout.py`; do not refresh the constants mechanically.
Exercise `python3 -B tools/ci/test_prove_plan_checkout.py`. A future optional
paired pilot can measure checkout time separately; no wall-time saving has
been verified. Git partial clones may still fetch objects on demand.
