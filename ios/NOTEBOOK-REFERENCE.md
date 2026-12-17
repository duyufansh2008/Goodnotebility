# iPad: compare notebooks without opening another writer

From a notebook’s **More (…) → Open in Read-Only Window**, place its window next to the main desk using iPadOS window controls. Open another notebook for writing on the main desk. Opening the same reference again uses the same typed scene value in the current session. iPhone and unsupported environments do not show the command.

- **Paged notebooks:** previous/next saved page and native pinch/pan. Pages use the note renderer and include saved ink and PDF page markup. The trailing virtual writing page is not a saved page.
- **Infinite whiteboards:** a bounded excerpt around the last saved viewport, reusing the existing history thumbnail renderer; not an interactive copy of the whole board. Media are not playable.
- **Reload** reads the most recent *saved* version. This is not live collaboration, an autosave trigger, or simultaneous editing. A missing, unreadable or concurrently replaced file does not fall back to a different notebook.
- **Account boundary:** the system route contains only a notebook UUID and an opaque process/session scope, never a file path, private title or account identifier. Each scene resolves that route in the active, unlocked library. Deleted/archived and prior-session notes cannot display. After an app restart, reopen references deliberately from the shelf. Inactive scenes mask the note. Backgrounding or memory pressure releases its retained reader content.
- Data loads through the existing read-only decoder including the ink journal. No second editor, sync source, voice session, autosave or playback is created. No change to project entitlements or the existing single-editor claim.

## Manual acceptance (not run)

1. On iPad, create notes A and B; include handwriting and an annotated PDF in B. Save. Open B’s reference, write on A, flip and zoom B. Check A remains the editing/sync target. Reopen B from the shelf and check it focuses its existing reference.
2. Edit and save B on the main desk. Reload the reference; confirm the new marks appear, without writeback or recording interruption.
3. Repeat with an infinite board and an empty paged notebook. Try a missing file or a reference during an atomic save: expect a retry or a coherent saved view, never substituted content.
4. Switch accounts (including the guest library), lock the workspace, archive the source, background the reader, restart the process and simulate memory pressure. Verify no previous title/pages appear. Confirm the existing PDF reference window and iPhone shelf still work.

Native APIs: [WindowGroup](https://developer.apple.com/documentation/swiftui/windowgroup), [openWindow](https://developer.apple.com/documentation/swiftui/environmentvalues/openwindow), [supportsMultipleWindows](https://developer.apple.com/documentation/swiftui/environmentvalues/supportsmultiplewindows), [per-scene activation state](https://developer.apple.com/documentation/swiftui/environmentvalues/scenephase).
