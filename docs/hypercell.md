# Hypercells: trees of cells that move together

Status: design direction, 2026-11-06. Nothing here is built. It extends
[concurrency.md](concurrency.md) sections 2, 3 and 6 with the one guarantee
that makes moving a tree of cells between machines safe, and the protocol
that provides it.

## 1) Names

Proposal, to settle the "processes, threads or workers?" question:

| Name | What it is | Why not the conventional word |
|---|---|---|
| **cell** | One hardware VM with one vCPU: its own address space, its own fault domain, single-threaded, driven by its ring. | "Thread" implies a shared address space by default; "process" implies host-OS baggage (file descriptors, fork, signals) that a cell does not have; "worker" implies it is subordinate to something. |
| **hypercell** | A tree of cells that share Memory objects and Channels and are placed, suspended, transferred and leased as one unit. The root cell is what the user launched; the others are its workers and helpers. | "Process tree" is close, but a hypercell is also the unit of residence (where it runs) and of the lease that says it runs there, which process trees are not. |

User-facing text can say "program" for a hypercell. In code and in these
documents, cell and hypercell.

## 2) The revision guarantee

Normal operation already has this rule (concurrency.md section 5, and the
persistence notes in docs/project.md section 5): an object a cell has mapped changes
revision only between the cell's turns, and only with a message on the
cell's ring saying so. Cells rely on it: they hold raw pointers and offsets
into a revision's layout, they keep volatile state derived from a revision
(indices, parsed structures, scene-graph subtrees), and under the
all-input-through-the-ring invariant a revision change is an input event.

**Invariant: a transfer preserves the revision guarantee.** When a hypercell
resumes on another machine, every object any of its cells holds a capability
to is mapped at exactly the revision it had when the hypercell was frozen.
Anything newer that the destination knows about is applied afterwards,
through the normal between-turns flip with a message, never by resuming on
top of it.

"Exactly" is cheap to express because revisions are content-addressed: the
frozen state of a hypercell includes a revision vector, a list of (object
address, revision hash, clock) for its whole working set, and the destination
materializes those hashes. Immutable revisions also mean the destination can
fetch pages lazily after resume (post-copy) without violating the guarantee:
a page fetched later is still a page of the pinned revision.

Without this rule a cell would resume against a layout it has never seen, or
one it had already moved past, and crash or go quietly wrong in a way no log
explains. With it, migration is invisible to a cell except for one message.

## 3) The transfer protocol

Transfer hypercell `H` from machine `M1` to machine `M2`. The workspace
directory (concurrency.md section 6) holds the lease that says where `H`
runs; a hypercell runs only where the lease says, which is what prevents two
copies after a failure mid-transfer.

```mermaid
sequenceDiagram
  participant D as directory (lease)
  participant M1 as M1 sv
  participant H as hypercell H
  participant M2 as M2 sv
  M1->>D: request transfer of H to M2
  D-->>M1: ok, M2 may acquire
  M1->>M2: prepare: cap tables + revision vector
  M2->>M2: reserve IPA windows, start fetching missing revisions (from M1 or any replica)
  M1->>H: freeze (stop every vCPU, prefer turn boundaries)
  M1->>M2: snapshot: registers, RAM pages, uncommitted private pages, ring contents, counter offset
  M2->>M2: converge: every entry of the revision vector is materialized at its exact hash
  M2->>D: acquire lease for H
  D-->>M2: lease granted (M1's lease revoked)
  M2->>H: resume at the frozen revision vector, then deliver "host changed" and any "object changed" messages
  M2->>M1: resumed
  M1->>M1: discard H
```

### Phases

1. **Prepare** (`M1 → M2`). `M1` sends `H`'s capability tables and the
   revision vector first; they are small. `M2` checks capacity and the ISA
   baseline, reserves address windows, and starts fetching every revision
   it lacks, by hash, from `M1` or from any replica that has it. This is the
   long part and it happens while `H` is still running on `M1`.
2. **Freeze** (`M1`). Every vCPU of `H` is stopped. Preferably at a turn
   boundary (the cell is parked in its wait hypercall), with a bounded wait
   and then a forced stop for a cell in a long compute loop. A stopped cell
   cannot open or map anything, so the working set is now fixed. Nothing
   else is needed to "prevent it from opening new objects": the vCPU is not
   running.
3. **Snapshot** (`M1 → M2`). Registers, RAM pages, the ring contents, the
   counter offset, and the *uncommitted* private pages of persistent objects
   `H` was writing. Those private pages are part of the hypercell's volatile
   state and travel with it; they are not committed on its behalf, because
   commit means publish and a half-done edit must not be published by a
   transfer. Pre-copy with the dirty log while `H` still runs is an
   optimization for later; the first version stops and copies.
4. **Converge** (`M2`). `M2` finishes materializing the revision vector. If
   `M2` already holds a *newer* revision of some object (synced from a third
   device), it still maps the frozen one for `H`, and queues the newer one
   as a between-turns flip. If `M1` has revisions nobody else has (it was
   offline), they come from `M1` in this step; a transfer therefore always
   includes a direct `M1 → M2` sync of the working set and never waits on
   the rest of the world.
5. **Acquire** (`M2 → directory`). `M2` takes the lease. From this moment
   `M1` may not resume `H` even if it never hears from `M2` again.
6. **Resume** (`M2`). Memslots are built (RAM from the snapshot; persistent
   objects at their pinned revisions, with the private pages applied on
   top), registers restored, the counter offset set so the cell's clock
   continues, vCPUs started. Before the first turn, `M2` delivers one
   "host changed" message (device capabilities were re-resolved, GPU
   resources are lost in the WebGPU sense), then any queued "object changed"
   messages. Migration is an input event like any other, so determinism and
   replay still hold.
7. **Release** (`M1`). On `resumed`, `M1` discards its copy. `M1` keeps the
   snapshot until then.

### Failure cases

- `M2` unreachable before **Acquire**: `M1` still holds the lease and resumes
  `H` locally. Nothing was lost; some bytes were wasted.
- `M2` unreachable after **Acquire**: `H` is `M2`'s problem. `M1` must not
  resume it. If `M2` is actually dead, the directory reassigns the lease
  after its timeout and the next holder resumes from the last snapshot it
  can obtain, which is the one `M1` kept until `resumed` or the last
  committed state. That is ordinary crash recovery, not a special case.
- Revision fetch fails (a hash nobody can serve): the transfer aborts in
  **Converge** and `H` resumes on `M1`. This can only happen if `M1` itself
  lost the data, since `M1` had it mapped.
- Capability cannot be resolved on `M2` (camera, a local-only object): policy
  decides in **Prepare**: refuse the transfer, or resume with that capability
  stubbed and say so in the "host changed" message.

## 4) What this costs

Freeze time is bounded by two things: the snapshot bytes (RAM of every cell
in `H`, typically tens of MiB) and whatever part of the revision vector `M2`
had not finished fetching during **Prepare**. The second is why **Prepare**
starts fetching before **Freeze**: for a hypercell whose objects are already
replicated to `M2`, converge is a hash comparison and the freeze lasts about
as long as copying RAM. Large raw objects need not be fetched before resume
at all; they are pinned by hash and faulted in later.

The directory round trips (**request**, **acquire**) are small messages to
the account's sync service, the same service that already knows every
device the account is signed in to.

## 5) Obligations on the rest of the design

- Every object a cell can hold a capability to has a content-addressed
  revision, including structured objects (their root hash) and the
  hypercell's own view object. If something cannot be pinned by hash, it
  cannot be in a working set that moves. (concurrency.md section 5)
- A cell's state is only named objects behind capabilities, so the
  snapshot is complete by construction. (concurrency.md section 2)
- Time, randomness and object changes enter through the ring, so the resume
  messages are ordinary input and a replay log stays valid across a move.
  (concurrency.md section 5.2)
- The ISA baseline and ID-register masking hold on both machines.
  (concurrency.md section 7)
- The host-side handling of a flip, a transfer and a crash restart is the
  same code: map revisions, restore registers, deliver messages.

## 6) Open questions

- Should **Freeze** wait for a turn boundary? Yes when the wait is short
  (it almost always is); a forced mid-turn stop is correct but leaves the
  cell's private pages in a state only the cell understands, which is fine
  for a move and awkward for anything that wants to inspect them.
- Moving two hypercells that share a Channel: either they move together, or
  the Channel becomes network-transparent for the duration. Together, first.
- Where the lease lives when the sync service is unreachable: a device-local
  lease for hypercells that have never left the device, upgraded to the
  directory on first transfer, keeps offline operation simple.
- Whether a transfer should carry recent revision history (for undo on the
  destination) or only the current vector. Current vector first; history is
  reachable by hash anyway.
