# Local notebook commit boundary

Ink appended by the existing PencilKit journal and full snapshots containing mixed ink, pages and objects retain their existing file formats. Local editor saves, synchronous flushes and incoming Drive replacements now compare and publish under a process-wide, notebook-path-scoped gate. Only locally managed writers are covered. The public/exported notebook is unchanged; no cloud transport, cloud acknowledgment, second window writer, UI, or new entitlement is added.

## Publication and interruption

1. Encode the immutable edit before entering the publish gate. An editor or Drive merge carries the exact file pair it observed (including the cumulative journal). Check it again in the gate. If another writer won, return a conflict. A full editor commit uses a fresh checkpoint UUID; a standalone remote snapshot has no local journal UUID.
2. If there is a previous primary, hard-link its immutable base and any ink log into the **inactive** of two slots beside the notebook. Stage a one-byte manifest naming that slot and recording whether its journal is required, without moving the published manifest. If staging or the live write fails, both the previously published recovery pair and live revision remain intact. Failure to read a required journal fails recovery instead of silently dropping ink. Legacy pre-pointer backups remain readable.
3. Replace the live checkpoint atomically. Stage checkpoints of at least 1 MiB in a private, same-volume replacement directory outside the gate, then rename at commit. If interrupted before replacement, the old live revision remains. Only after the live commit, atomically rename the staged recovery manifest into place. If interrupted before this second rename, the last published (older) recovery pair remains readable alongside the new live revision. Before journal cleanup, the old valid journal cannot replay onto the new checkpoint. Capture the resulting file receipt before releasing the writer gate. The editor never adopts a later writer's receipt by re-reading the path after unlock. Reads capture immutable file bytes under the same gate and decode outside it. Automatic history links only the acknowledged checkpoint when it is still current.
4. Recovery creates a new notebook; it never overwrites the original. Local metadata files including the library title/index and remote sync cursors remain separate. This is **not** a database transaction spanning the library, cloud, or unsaved in-memory edits. Same-volume Foundation atomic writes cover process termination, not a guarantee for hardware/power failure. The existing native undo/edit models remain live-session histories; undo history is not serialized by this change.

### Incoming title changes

A sync rename stages the proposed shelf index in a same-volume replacement directory and exchanges it with the old index. The in-memory title changes only once the checkpoint is published. A rejected checkpoint swaps the exact original bytes back, with a one-way rename fallback if the exchange fails. Both paths check the file identities first. A replacement from a different writer wins. A failure reading the post-commit receipt leaves the installed title and content together and propagates the error to sync.

Process termination between the shelf exchange and the checkpoint rename, or failure of both rollback operations, can still leave a newer on-disk title next to older content. History and the checkpoint remain available. No cross-file power-loss guarantee is implied.

## Verification for a Mac / iPad

Run the focused new BoardTests for the legacy rollback pair, a half-staged rollback slot, a missing required tail, a late Drive result, an obsolete editor receipt, and competing writers. Preserve the previous journal-recovery, Drive history, undo/redo, and append-compaction cases. On a physical iPad, interrupt an autosave after a text or page change following pen input; reopen and recover a **copy**. Compare ink count and positions, text, page count, attachments and workspace. A second delayed sync must neither overwrite a newer saved edit nor mark it as remotely acknowledged.

This change adds no simulator or release invocation. Genuine process-kill/device and contention measurements must be performed separately.
