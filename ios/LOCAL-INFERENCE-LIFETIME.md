# Local inference lifetime (iOS)

## Search working sets

- `BoardSearchIndex` owns OCR and related-search resources separately. The existing scheduler still decides whether work may start; these leases only decide when memory may be released. A manual selection or an uncached ink-index pass keeps the OCR runtime alive across asynchronous checkpoints. Each semantic query retains its own use through ranking.
- The last user leaving starts a cancellable three-minute grace period (15 seconds of clock tolerance). Re-entry invalidates old callbacks, including a callback that already reached the actor's queue. Keeping the sets warm avoids re-opening graphs between lines and nearby searches. The timeout is a policy choice, not a measured optimum.
- OCR preparation still validates the selected suite and opens the configured recognizer so preparation failures remain visible. When the grace period elapses, the owner drops all app-owned detector, CPU, Core ML provider and reviewer sessions. It keeps model identity, the dictionary, and prior provider-failure state. The first actual recognition after a park verifies the required local graphs and reopens them. The detector is opened only for image OCR. Missing/changed files do not trigger any network request in this path; the existing model preparation flow handles repair.
- Related search drops its passages and the semantic engine, including its in-memory SQLite corpora and vector cache. The durable search index is **not** cleared. A memory/power/suspension retirement request defers releasing active resources until the last user finishes; original cancellation, privacy invalidation on workspace change, and generation checks still apply.
- The system may keep framework allocations or mapped pages after our references disappear. On devices, compare memory after repeated manual recognition and related searches, cancellation, idle and re-entry, and compare subsequent cold/warm search latency. The timer's expiry should never interrupt a scan; idle return can cost a disk verification and a cold graph open.

## What must not share a search lease

- A recording's SpeechAnalyzer/transcriber or X-ASR decoder belongs to that recording in `Storage/SpeechNotes.swift`. Never make its lifetime depend on idle OCR or on a search view disappearing. Installed speech assets are not an idle cache to delete.
- Vision/PencilKit requests and Natural Language system models keep their native ownership. Do not introduce synthetic framework-unload calls, provider changes or extra model downloads. This change does not alter an AI tutor session, select a remote endpoint, or add a fallback.
