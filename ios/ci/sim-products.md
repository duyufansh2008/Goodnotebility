# Reusing simulator test products

This helper separates the original MilesWrite Debug simulator scheme into Apple's [build-for-testing and test-without-building actions](https://developer.apple.com/library/archive/technotes/tn2339/_index.html). It is not a new full-test gate. Continue to verify selected test IDs and xcresult counts with the suite's existing evidence rules. Preview, device/IPA, release and standalone OCR workflows are separate.

From a clean same-repository checkout on the configured Xcode runner (Python 3.9+):

```sh
sha=$(git rev-parse HEAD)
python3 ios/ci/sim_products.py build --sha "$sha" --artifact "$RUNNER_TEMP/sim-product"
# Pass products.tar to another isolated job in the SAME attempt, retain for one day.
# Copy the producer's products_sha256 job output separately, not from the archive itself.
python3 ios/ci/sim_products.py test --sha "$sha" --artifact "$RUNNER_TEMP/download" \
  --digest "$PRODUCTS_SHA256" --device "$IPAD_UDID" --result "$RUNNER_TEMP/results/Tests.xcresult" \
  --only MilesWriteTests/BoardTests
```

* One fresh DerivedData per producer. The scheme already enables parallel target builds; we do not override Xcode's job count. A measured runner-specific experiment may pass `--jobs N` (1…min(8, CPU count)); eight is a ceiling, not a recommendation.
* The producer resolves SwiftPM first, then builds using only the resolved graph. The receipt binds the exact commit, target set, configuration, runner architecture, Xcode build, simulator SDK build and a fingerprint of all resolved revisions. A clean consumer does not resolve or download dependencies. Without a checked-in transitive lock, two separate producer runs are not guaranteed identical: never use artifacts across runs.
* The CLI prints `products_sha256` and writes that step output under Actions. The consumer checks the digest before reading the tar and extracts into a new private temporary directory for each invocation. Pass selectors as repeated `--only` / `--skip` arguments, not shell-generated commands. The runner checks that the destination is an available iPad and preserves serial XCTest logging.
* Only reviewed, same-run simulator products from a trusted repository checkout may be executed. A digest is for integrity, not authorization. Publish just `products.tar`, not DerivedData, logs, checkouts, source caches, keychains or credentials. The current bundle allowlist and target checks intentionally fail if the product topology changes: update the contract and fixtures, do not broadly archive the checkout.
* The producer compares direct framework binaries ≥256 KiB only when their names and lengths match. Within this archive only, equal SHA-256 bodies use a checked reference to the first ordinary member. Extraction copies and verifies the bytes into independent files, charges the expanded size to the existing limit, and preserves each copy’s executable mode. No directory, dependency cache, test result, other run, or PR becomes a source. The producer reports duplicate **payload** bytes omitted, not compressed transfer savings, elapsed time, or evidence of a test pass.
* Test without Xcode: `python3 ios/ci/test_sim_products.py`. Fixtures cover relocation, executable modes, symlinks, selectors, pins, digest, toolchain and path rejection. These do not prove real package resolution, bundle loading or Apple runtime behavior; verify these on the pinned Mac before treating the split as production test evidence.
