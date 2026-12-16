# Sessions as files

Proposal for [milestone 13](project.md#6-milestones-after-m0), following
[two people drawing together](sharing_plan.md#two-people-drawing-together).

I open **Drawings / Cypress Cove**, draw a sail and invite June. I close
my window. June draws another boat. I reopen Cypress Cove and see both.
With June still drawing, I change Sketch, try it privately and offer the
new pen to June. We keep the boats. My test strokes stay private.

A **session** here is work I can name and open again. Sketch is the program.
Cypress Cove is a session file. At rest it needs no cell. While active
it may use a drawing service, workers and several views. A display is
an output device. Closing the last local view releases its presentation.

## Start with what works

[Sketch](../src/sketch.g) already commits its buffer of ordered segments
on lift or when full. [Run it again](running.md#sketch) under the same
application label and it replays the drawing. Today two drawings made
with the same entry and ref need a way to select different data. The
[two-view fixture](../src/tests/sketch_demo.g) already lets a client
leave and rejoin a shared history, held there in disposable memory.

Combine these properties in G. Start with one local owner and one
file per drawing. Keep ordinary app starts, temporary sheets, workers
and services available without a session file. No account, special
directory, new kernel object or desktop policy in init is required.

## Identity and state

| Question | Proposed answer for Sketch |
| --- | --- |
| Which session? | The [FileRef](file_system.md#1-identities-sharing-and-authority) of the resolved session file. Use the filesystem and file ID together. Renaming or moving within the filesystem preserves it. |
| Which program? | The file pins the exact entry source hash and names the drawing format. Resolve any branch once. Retain the source closure for offline reopening before promising offline use. |
| What survives? | A versioned file body holds the hash and a committed drawing checkpoint. Start with the ordered segments in the body. One publication selects a coherent pair. |
| What is live? | The owner tracks participants, permissions in use, connections, in-progress gestures and current execution. Inspect these through an authorized connection. Expire stale presence. |
| What belongs to me? | My pen, zoom, selection and window placement belong to my view. My Garden decides what private resources I supply. |

Use the file identity to find the owner's local persistent memory. For
the first drawing, rebuild it from the file checkpoint if necessary.
The checkpoint is authoritative. Bind any cached buffer to its FileRef
and published revision. A stale or failed write cannot make that buffer
the recovered drawing. Never take a storage label, raw pointer, live
handle or grant from the file. Larger programs may later need separately
retained immutable data. Prove retention, release and copy before adding
such a reference. A session can resume without moving the running
cell or its heap.

For Sketch, publish on lift or when full, under the owner's current
file revision. Acknowledge a save only after durable publication.
A preview can include ongoing strokes. Duplicate and Try use the last
saved revision and say which one. On a failed save, keep the unsaved
work available to retry while the owner lives. A crash can lose it.

```mermaid
flowchart LR
    F["Cypress Cove · FileRef A"] -->|"entry hash + committed segments"| O["G owner"]
    O -->|"conditional publication on lift"| F
    O <-->|"subscription and edits"| M["My Sketch view"]
    O <-->|"authorized drawing stream"| J["June's Sketch view"]
    F -->|"duplicate committed revision"| C["Private copy · FileRef B"]
    L["Alias"] -->|"resolve target under caller's grant"| F
```

## File operations in Home

- **Open.** Resolve aliases under the caller's grants. Validate the
  record and prepare the pinned source. Reuse the authorized owner or
  start it once, serializing simultaneous opens on this instance. A
  fresh view gets a scene connection and a subscription that delivers
  history then live edits in order. Missing code, incompatible state
  or insufficient access leaves the file intact.
- **Inspect.** Show a preview, window status and execution separately.
  Expand People, Source, Memory, Running on and Activity as views over
  available data. A Sessions list collects active and recent items
  across authorized locations. Deduplicate aliases by target. Show an
  unreachable owner as unavailable. A missing heartbeat alone cannot
  authorize starting a second writer.
- **Close** drops this view. **Leave** ends my participation. An owner
  serving June keeps working. When idle it may commit and release its
  cells. An explicit pause affects everyone using that owner and needs
  permission. A stopped session can reopen from the last published state.
- **Duplicate** captures a committed revision into a new file. The new
  FileRef gives it a new session ID even when the bytes are identical.
  It starts dormant with independent writes and no guest invitations,
  running jobs or live grants. Default to a private destination. A copy
  to another audience follows [filesystem copy rules](file_system.md)
  and needs an explicit choice. **Make Alias** uses the existing alias
  operation and opens the same session. Removing an alias leaves the
  target alone.
- **Invite** grants the selected drawing operations, such as watching
  or adding strokes. The joining Garden verifies the peer, resolves
  the exact joining entry and supplies its own view. Access to one
  drawing implies no filesystem membership, directory listing or
  private data. A revocable invitation can refer to the owner without
  exposing its private file path. Sharing a program hash alone shares
  no drawing. Keep the [account-free LAN case](spaces.md#direct-communication).

Home is a replaceable client. The program hosting the session owns the
drawing protocol, checkpoint and policy for joining. Use existing scoped
filesystem operations, Channels and [view replacement](system.md#replace-a-view).
A window manager arranges views. The compositor continues to compose
scenes and route input. Neither has to interpret a session file.

## Change Sketch while June draws

1. **Show Source** resolves the session's pinned revision A, even if
   main moved. Start a private branch there. The agent conversation
   belongs to that branch. Give the agent the source it needs. Access
   to the live drawing is a separate decision.
2. **Try Privately** runs immutable candidate B against a private fork
   of one committed drawing revision. The trial receives no connection
   that can edit the original. Discarding it drops its temporary state.
3. **Update Cypress Cove** names the target, A, B and affected people.
   Check the caller's update authority, format, protocol, requested
   resources and executable before publication. Start with a compatible
   client change, such as making a dotted line out of ordinary taps.
   Changing the live owner's data format is out of scope.
4. Serialize with saves at the owner. Check the expected source A and
   publish B with the **latest live drawing**, never the trial's bytes.
   On a conflicting file write, reread and verify before retrying.
   Refuse a stale source proposal. A branch advancing after preview
   cannot silently change B. Neither merging into main nor distributing
   the agent conversation is part of this operation.
5. Each Garden decides whether to adopt B. Keep compatible old views
   working while preparing it. A replacement gets a fresh subscription
   and scene. Follow [existing failure semantics](source.md#replacing-an-app)
   if wiring fails after retirement. Allow a retry against the same
   drawing. Reverting a compatible client changes the pin and preserves
   subsequent strokes. An update cannot grant itself new access.

## Smallest useful steps and checks

1. **Reopen locally.** Save two named drawings at the same hash. Reboot
   offline, reopen both and compare their distinct histories. Interrupt
   publication and recover one complete revision. Report a failed save.
2. **Copy and inspect.** Rename, alias and duplicate a drawing. Edit
   through the alias, then the copy. Verify independent state after
   restart and one Sessions entry per target.
3. **Detach the view.** Use two local clients. Close one, draw in the
   other and reopen the first. Verify every committed stroke exactly
   once, a fresh pen and no second owner on concurrent open.
4. **Invite across Gardens.** Exercise decline, watch-only, draw,
   disconnect, rejoin and revocation. Check that an adjacent private
   file stays inaccessible. Keep the owner reachable for this trial.
5. **Change the pen.** Draw during a private trial. Check both views
   after adoption, including June's intervening strokes and excluding
   all trial marks. Repeat with a failed build, an incompatible protocol,
   an extra grant request, a stale proposal and a declined update.

Before supporting disconnected writers, decide how to reconcile edits
or transfer ownership after a partition. A synced entry alone cannot
elect a new writer. Also settle deletion during a live session, recovery
of outstanding invitations, and how to retain source pins for unopened
copies during collection.
