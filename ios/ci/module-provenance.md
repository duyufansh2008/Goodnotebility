# Cross-PR compiler-reuse preflight

**Question this answers:** Did the committed inputs to the local NoteOCR package change between two commits, and do separately captured native compiler contexts agree? It compares local Git objects without checking out either commit, contacting GitHub, building, or running package code. The scope is the **NoteOCR Debug Simulator module only**, not the host app, device workspace, Pods, or test products.

From a repository containing both complete commit objects:

```sh
python3 ios/ci/module_provenance.py \
  --base "$(git rev-parse origin/main)" --head "$(git rev-parse HEAD)"
python3 ios/ci/test_module_provenance.py
```

A source-only comparison is useful today: `changed` lists changed input groups. `lock:not_committed` means the **project workspace’s transitive** `Package.resolved` is absent at that revision. Top-level pins, a locally generated lock, and the separately verified Sherpa ZIP do not substitute for it. `native_context:not_supplied` means the comparison has no trusted native observations. Either condition yields `clean`; keep building normally. Never commit made-up pins or guess the missing observations.

For a future diagnostic on a trusted runner, add `--base-context /path/to/base.json --head-context /path/to/head.json`. Each context is separate, produced for the exact revision:

| Field | Required source |
| --- | --- |
| `revision`, `module`, `configuration` | Full commit SHA, `NoteOCR`, `Debug`. |
| `xcode_build`, `sdk_build`, `target_triple` | Actual Apple build identifiers and full simulator compiler target triple (architecture and deployment version included). |
| `compiler_arguments_sha256` | Digest of the actual ordered compiler jobs/arguments, including expanded response files; not a hash of a few chosen flags. |
| `compiler_dependency_graph_sha256` | Digest of the complete native input closure and its contents: imported headers/modules, generated inputs and transitive dependency edges. |
| `binary_inputs_sha256` | Digest of verified binary input contents, including the onnxruntime slice and module maps. SwiftPM source revisions alone cannot identify those bytes. |
| `toolchain_environment_sha256` | Digest capturing compiler/toolchain identity, SDK, host and relevant invocation environment and paths. |
| `resolved_lock_sha256` | Digest of the lock actually used; must equal SHA-256 of the checked-in project lock at that commit. |

Use deterministic, unambiguous encodings (including input names, boundaries and ordering) consistently on both sides; do not upload raw commands, paths, package URLs or credentials. Do not populate missing fields with placeholder values. This tool verifies shape and equality, **not origin, completeness or authenticity** of external compiler observations. No trusted native context collector is enabled by this change.

The diagnostic key includes the local package Git tree (manifest, source and header contents), project configuration, full committed lock and the context above. An unrelated app edit need not change the candidate; a change in any observed input disqualifies it. An absent/invalid input, symlink/submodule inside the package, or unknown metadata falls back to clean. Exit 0 means the comparison ran, **not** a cache hit; malformed inputs exit 2. Even `matching_candidate_only` sets `restore_allowed: false`. Nothing produces, restores, publishes or executes a compiled artifact. Do not use this JSON as an Actions cache key, build/test proof or branch gate.

Before any actual cross-run pilot, establish a reviewed, frozen resolved graph, independently trustworthy producer/consumer contexts and a supported Apple cache transport with exact integrity/isolation guarantees; benchmark cold versus warm on the same runner. Keep Xcode’s own cache decisions authoritative. Same-run [simulator product reuse](sim-products.md) is separate. See [Apple’s SwiftPM CI guidance](https://developer.apple.com/documentation/xcode/building-swift-packages-or-apps-that-use-them-in-continuous-integration-workflows) and [GitHub cache access boundaries](https://docs.github.com/en/actions/reference/workflows-and-actions/dependency-caching#restrictions-for-accessing-a-cache).
