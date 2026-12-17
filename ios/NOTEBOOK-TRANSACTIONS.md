# Compound notebook edits (iOS)

Assistant commands: **insert a tutor handout**, **circle ink and add its explanation**, and **split a diagram into editable ink and labels**. Each prepares the finished objects, checks their IDs against the whole notebook (including hidden focus content), validates paper bounds, and checks the same object-count limit as the local store before mutating the displayed notebook. An unsupported/off-paper stroke rejects the whole request instead of leaving half of it on the board.

The controller commits synchronously on the main actor. It publishes the object list once and registers one inverse with the current Foundation UndoManager. The inverse retains touched blocks, original stacking index, appended strokes and sheet state; not a full notebook snapshot per handout. For mixed edits it preserves other strokes and verifies the actual canonical PencilKit tail before removing it. If later state no longer matches, the operation fails closed rather than overwriting other content. Deleting the focused root still exits focus and the outer board still undoes the entire focus session.

Each successful forward or reverse application has one content revision; the command UUID survives undo/redo in that history. Both are local, in-memory identifiers, not file format fields or promises about a remote copy. Disk confirmation comes from the existing serialized atomic writer; reload and sync cannot capture the in-progress edit. A failed local save does not certify the edited revision. Handout previews are also tied to the account generation, workspace and notebook in which they were opened.

**Unchanged:** system pen/eraser/lasso input, single-block edits, inline typing/IME checkpoints, PDF page-turn history, focus-session grouping, page ordering, voice, graph editor and backup/sync protocols. There is no cross-device command replay or history persisted after relaunch.

**Device verification before merge:** on paged paper and infinite canvas, insert multiple handout blocks and undo/redo after a normal Pencil stroke; mix pen and diagram splitting at a nonzero origin/dark appearance; undo a reserve-sheet annotation; test focus-exit, PDF page-away/back and inline composing text; switch workspace while the handout sheet is open; check saved notes after backgrounding/relaunch, and retry with a full disk. Regression test sources are included, but these scenarios have not been run in this change.


## Student lasso: scale or rotate ink with text labels

The existing lasso menu now validates the selected PencilKit slots, transformed
ink bounds and every participating legacy text label before the first write.
Scaling or rotating an off-paper group leaves it unchanged instead of clamping
one label independently. Ink-only scale/rotate uses the same operation. The
group keeps its stacking slots, unrelated strokes, colors, masks and group keys.
A successful forward edit retains the active lasso for the next transform;
undo/redo clears it, consistent with the other history commands.

Each application registers one [Foundation UndoManager](https://developer.apple.com/documentation/foundation/undomanager)
inverse, changes the local content revision once, and leaves persistence to the
existing serialized board writer. The inverse keeps the selected slots and text
labels, not a full drawing, attachment collection or notebook. It checks the
actual [PencilKit drawing](https://developer.apple.com/documentation/pencilkit/pkdrawing-swift.struct)
returned after world/display conversion. A page promoted by the transform is
demoted only if it is the same tail sheet and has no other content. Otherwise
undo restores the selected content without removing that or later sheets, and
redo reuses existing sheets. Local save
acknowledgment is not a cloud sync acknowledgment. Other lasso commands (delete,
reflect, arrange, group) and native pen/eraser history are unchanged.

Source regression scenarios: two labels interleaved with unrelated content,
rotation, one local revision, save, undo/redo, and mixed content at a paper edge.
Still requires device verification: dark ink, masked strokes, repeated edits
across a tool switch, focus/PDF page changes and reserve-sheet transitions.
