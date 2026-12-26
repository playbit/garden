# Sessions as files

Design for [milestone 13](project.md#6-milestones-after-m0), starting with
[two people drawing together](sharing_plan.md#two-people-drawing-together).

I open **Drawings / Cypress Cove**, draw a sail and invite June. I close
my window. June draws another boat. I reopen Cypress Cove and see both.
With June still drawing, I change Sketch, try it privately and offer the
new pen to June. We keep the boats. My test strokes stay private.

A **session** here is work I can name and open again. Sketch is the
program. Cypress Cove is a session file. At rest it needs no cell.
While active it can have an owner and several views. A [Source editing
session](source.md#4-the-graph) holds a draft of code independently.

## Start with what works

[Sketch](../src/sketch.g) already commits its buffer of ordered segments
on lift or when full. [Run it again](running.md#sketch) under the same
application label and it replays the drawing. [Named drawings](#local-sketch-interface)
select separate files for the same entry and ref. The
[two-view fixture](../src/tests/sketch_demo.g) already lets a client
leave and rejoin a shared history, held there in disposable memory.

**First deliver two local drawings.** I create Cypress Cove and Summer
House with the same Sketch revision, quit Garden and reopen each offline.
I make a desktop alias to Cypress Cove and duplicate it for a private
experiment. The alias follows my edits. The copy keeps its own strokes.
Use ordinary G and [file operations](file_system.md#1-identities-sharing-and-authority).
Keep standalone starts and existing drawings at their current labels.
No account or invitation service is needed.

## Opening a session file

**Design target.** I open Cypress Cove in Sketch. Later I write Music
Box and save a composition called Sunday Morning. The same Home binary
can open both. It reads one common prefix. Only the selected program
needs to understand the rest.

| File kind | Version 1 body | On explicit open |
| --- | --- | --- |
| [`garden.program`](../src/sys/saved_program.g) | Exactly 33 bytes | Start the selected function. |
| [`garden.session`](../src/std/session.g) | The same 33-byte prefix followed by zero or more program-owned bytes | Continue this file's work. |

Byte 0 is 1. Bytes 1 through 32 hold the raw **function source hash**.
For a session this selects the function that opens the file. Reject
a short prefix, an unknown version or an invalid entry. Keep rejecting
trailing bytes on a program file. An empty session still has identity.
The program decides whether empty state is valid and versions its own
payload independently.

Keep the hash with the state. The filesystem [merges type and content
independently](file_system.md#5-offline-facts-and-the-visible-namespace).
Storing the hash in the type could pair one writer's new program with
another writer's old encoding. One body replacement keeps them together.

```mermaid
flowchart LR
    F["Cypress Cove · revision R"] -->|"Kind and prefix"| L["G launcher"]
    L -->|"Exact source hash and declaration"| S["Prepare opener"]
    S -->|"cap prog OpenFile"| L
    L -->|"Scoped access to R and scene"| P["Sketch opener"]
    F -->|"Drawing bytes at R"| P
    P -->|"Start owner and subscribe view"| V["Sketch window"]
```

1. Resolve aliases under the caller's grants. Serialize local opens by
   [filesystem view and resolved FileRef](#identity-and-state).
   Reuse an authorized live owner when present.
   Focusing its window suffices for the first local case.
2. Otherwise read the prefix from a pinned revision. [Obtain missing
   source](sharing_plan.md#opening-software-received-from-another-garden)
   and [prepare that function](source_plan.md#preparing-the-selected-function).
   Keep H in the file. Borrow the [live opener](system.md#program-capabilities-in-g)
   for `spawn prog opener args` with fresh file access. Pass the pinned
   read or recheck target, revision and opening hash before handoff.
   If they changed, drop the preparation and repeat selection.
3. The program validates its payload and arranges an owner and view.
   For **New Drawing**, retain the chosen opening function, create
   a header-only session and take this same path. Sketch treats empty
   state as a blank sheet. Missing source, an unsupported argument or
   invalid state leaves the file intact.

## Identity and state

**Target for [project branches](file_system_plan.md#branches-in-one-history).**
The filesystem view selects a branch or a fixed revision. Windows on
the same branch can share an owner. Keep FileRef relative to the
supplied filesystem session. A link leaving it
includes the stable branch ID to follow work or an exact revision for
a read-only preview. Keep existing references in their original context.
No per-view namespace or reverse lookup is needed. A link alone grants
no access and keeps no history alive.

Carry the selection through delayed opens, waits, reconnect and receipt
recovery. Recheck the view and the original lookup under the caller's
grant after a yield, before reusing an owner. The opener, file revision
and resolved FileRef can all agree across different branches.

Repeat the [Sketch and text test](measurements/branch-identity.md) with
production sessions. Two aliases in Draft reach one authorized owner.
Opening the inherited drawing on Main starts an independent owner.
Saving on Draft leaves Main's waiter asleep. Repeat after renaming,
restart and closing Draft. An old link must never attach to a replacement
with the same name.

| Question | Proposed answer for Sketch |
| --- | --- |
| Which session? | The selected view and the [FileRef](file_system.md#1-identities-sharing-and-authority) of the resolved session file. A rename within the view preserves it. |
| Which program? | Home selects [the opener it was built with](lang.md#source-identity) at creation. Retain the opening function's exact source closure for offline use. Copying a hash alone cannot do this. |
| What survives? | A versioned file body holds the hash and a committed drawing checkpoint. Start with the ordered segments in the body. One publication selects a coherent pair. |
| What is live? | The owner tracks participants, permissions in use, connections, in-progress gestures and current execution. Inspect these through an authorized connection. Expire stale presence. |
| What belongs to me? | My pen, zoom, selection and window placement belong to my view. My Garden decides what private resources I supply. |

**The file is authoritative.** Load its checkpoint into ordinary memory
and reuse [Sketch's ordered stream](../src/sketch/drawing.g). Reopen from the
file alone. Start without a second persistent buffer or a label per
drawing. Measure bytes written and save latency on short and nearly
full sheets before adding storage machinery. Any later cache must
match the view, resolved FileRef and published revision. Never
take a storage label, raw pointer, live handle or grant from the file.
The G launcher supplies scoped file access to the owner. A view needs
only its window and drawing connection. Keep the stroke format in Sketch.

For Sketch, publish the entry hash and segments together on lift or
when full. Use the revision the owner opened as the expected revision,
then the one returned by each successful save. Acknowledge a save only
after durable publication. Keep a conflicting edit for resolution.
A preview can include ongoing strokes. Duplicate and Try use the last
saved revision and say which one. On a failed save, keep the unsaved
work available to retry while the owner lives. A crash can lose it.

```mermaid
flowchart LR
    F["Cypress Cove · FileRef A"] -->|"entry hash + committed segments"| O["G owner"]
    O -->|"conditional save on lift or full"| F
    O <-->|"subscription and edits"| M["My Sketch view"]
    O <-->|"authorized drawing stream"| J["June's Sketch view"]
    F -->|"duplicate committed revision"| C["Private copy · FileRef B"]
    L["Alias"] -->|"resolve target under caller's grant"| F
```

## Local Sketch interface

`std.session.open (ref s) path` resolves a name and reads only the prefix
from the pinned handle. It returns a filesystem status and a
`std.session.Record` containing the resolved `target` FileRef, `revision`
and `entry` source hash. Home can select the opener without decoding
the drawing. Before handing off a grant, prepare the exact `entry`.
Stop if the opener is unavailable or incompatible. The test launcher's
static `sketch.file.start` can only open files selected for its own
retained Sketch revision. A valid session prefix alone is insufficient.

[Drawings in Home](running.md#drawings-in-home) retains
[`sketch.window.main`](../src/sketch/window.g) for New Drawing. This
entry takes [`std.open_file.OpenFile`](../src/std/open_file.g), runs
`sketch.open_file` in its own cell as a coroutine and connects the view
to the drawing. Home can therefore open a different program's file
without knowing the drawing protocol. The direct Sketch fixture below
uses its own entry and a Sketch-specific argument.

[Sketch](../src/sketch/file.g) opens an empty payload as a blank sheet.
The first save adds a private drawing version byte (1), then up to
65,536 ordered ten-byte segments. Each holds four little-endian
16-bit coordinates (x, y, x1, y1), then one byte each for radius and ink.
The file length determines the count. The [test caller](running.md#named-sketch-drawings)
exercises this interface independently of Home.

1. Retain the exact source closure of `sketch.open_file` before creating
   a drawing. Use `std.session.create (ref s) path hash id` for exclusive
   creation. Keep a fresh `std.fs.RequestId` from `std.session.request ()`.
   If the reply is lost, use `std.fs.recover` with that ID under the same grant.
   Creation writes just the prefix and returns the same selection as
   `std.session.open`.
2. Pass a dedicated session rooted at the resolved file to
   `sketch.file.start session record`. It returns a status and optional
   owner. The [opening function](../src/sketch.g) checks the selection
   again, validates the drawing and returns the stream and view identity.
   Serialize opens by the full target in the launcher. Concurrent writers
   can conflict. A rename changes the expected revision.
3. Give the view `sketch.View { out, inbox, subscription }`, using
   the scene endpoints and `sketch.drawing.open (ref owner.book) false`.
   Use `sketch.named` for that view. The same ordered stream serves both
   replay and edits.
4. After lift and before closing, `sketch.file.check (ref owner) None`
   waits for accepted saves. Compare `live` with `saved.count` and check
   `status`. Keep the owner alive on failure. Supply `Some freshSession`
   for the same grant to retry the last lift or full page. A lost close
   reply first triggers receipt recovery. A conflict leaves the working
   strokes available through the stream and keeps the old base revision.
   Dropping the book ends the owner and discards any unsaved edits.

## File operations in Home

- **Open.** [Select or resume the owner](#opening-a-session-file).
  A fresh view gets a scene connection and a subscription that delivers
  history then live edits in order.
- **Inspect.** Show a preview, window status and execution separately.
  Expand People, Source, Memory, Running on and Activity as views over
  available data. A Sessions list collects active and recent items
  across authorized locations. Deduplicate aliases by target within a
  filesystem view. Show an unreachable owner as unavailable.
  A missing heartbeat alone cannot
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

### Creating from a template

Use an ordinary saved session as a template. Duplicate should work
without opening the original or giving its program access to it.
Receiving a session cannot select a default or run a program.

```mermaid
flowchart LR
  T[Saved session] -->|FileRef A, revision R, opener H| P[Retain and prepare H]
  P -->|Recheck A, R and H| C[Exclusive copy]
  C -->|Fresh FileRef B| O[Open B with H]
  P -->|Cancel, unavailable or changed| S[Leave the name free]
```

[New Drawing](home.md#opening-work-and-programs) has an extra decision.
If Original is H, following Original and explicitly choosing H produce
identical blank sessions. When the launcher moves to J, only the first
choice should move. Keep that decision separate from the session and
from trial history. Revert resumes following Original.

## Change Sketch while June draws

1. **Show Source** opens the [exact closure](source.md#sharing-source-by-hash)
   pinned at A even if `main` moved. **Customize** starts private work
   from those definitions. A hash alone supplies no project history.
   **Edit original project** requires access to the corresponding
   history. Keep agent conversations with the edits. Access to the
   live drawing is a separate choice.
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
5. Each Garden decides whether to adopt B. Check the local
   [scene connection](m4.md#opening-a-connection) independently. A
   replacement gets a fresh subscription and scene. Keep the working
   view until the [replacement is shown](system.md#replace-a-view).
   Follow [existing failure semantics](source.md#replacing-an-app)
   if wiring fails after retirement. Allow a retry against the same
   drawing. Reverting a compatible client changes the pin and preserves
   subsequent strokes. An update cannot grant itself new access.

## Smallest useful steps and checks

1. **Reopen locally.** Exercise the two drawings above after moving the
   source ref. Interrupt publication and recover one complete pair of
   code and drawing. Try a stale write and a failed save, then retry.
   Report missing source without changing the file.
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
