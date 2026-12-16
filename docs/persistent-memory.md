# Persistent memory bounded by storage

Proposal for [project §6, item 10](project.md#6-milestones-after-m0).
[Current measurements](measurements/persistent-memory.md) ·
[Pool](revisions.md#3-the-commit) · [Snapshots](snapshots.md) ·
[Store contract](store.md#writing)

**Destination.** On a 2 GiB guest with room on the device, overwrite 1,536
blocks of one Space (3 GiB) through stable addresses. A second cell holds
the previous revision. Revisit evicted bytes, publish once, verify both
views, close the reader and recover the space it alone held. Repeat with
writer death and with power cuts during unrelated and publishing flushes.
A separate full-device run must identify the failing root, leave the old
revision readable and allow cleanup. A small writer must make progress
beside a large one while space remains available.

**Today.** Each Space has an ordered pending
set. Bedrock admits writes before granting them, spills live frames
to private v7 leaves, reloads them on demand and adopts them at commit.
Snapshot windows retain verified leaves across eviction. Eviction and
resident commit share one block encoder. Commit freezes the participating
Spaces together, stages resident writes and verifies earlier spills
before taking the publisher.
Bedrock uses the [reversible plan](#account-for-pages-and-publish) for
cell commits and keeps the lock from adoption through publication.
The transaction limit, explicit windows
and stored-data contract remain. Mapping checks the 2,048-block Space
ceiling even for a larger device record.

**[Step 7 design](#streaming-one-atomic-commit).** Editing a Space
incrementally pays for its next revision. Committing a set of Spaces
makes their prepared revisions current together. A Space owns its edits
until publication or abandonment. Additional publication scratch stays
bounded independently of how many blocks changed.

## What owns a byte?

A **Space** has one committed tree and one set of pending replacements
shared by all live handles. A pending replacement is a block of data or
a zero subtree. A **window** says which bytes a cell may access and at
what address. A **grant** makes those bytes resident at that address for
a while. A **snapshot** selects the committed bytes at map time, even for
a page first read after publication. A **shadow** is a disposable
comparison copy for a later commit.

[First write and discard](../bedrock/space.c) now mark the same bit.
Commit enumerates just the named Spaces, once each. Last close visits
the same bits for one Space. Pending data and discards both survive eviction. The view selects the source.

| View | Source on a fault | When the frame can go |
|---|---|---|
| Clean live block | Current committed leaf | After revoking its grants |
| Writable live block | Shared resident bytes | After revocation and successful staging |
| Staged live block | Verified private leaf or zeros | On revocation while the leaf is current |
| Snapshot | Saved committed leaf or zeros | After revoking its grants |
| Unmapped diff shadow | Never authoritative | Immediately |

The working set needs one current source per block. When a block is
opened for writing, any older private leaf is stale. After admission Bedrock drops that leaf and compares against
the committed base on the next spill. A failed spill keeps the latest
resident bytes. A stale pointer must never serve a refault.

### An image editor and a thumbnail reader

The image is a born child of the editor's store. In revision 7, block
17 contains blue pixels. The reader has SNAPSHOT alone. The editor and
a worker each have WRITE through their owner, as a second SPACE_OPEN
allows. CAP_CLONE cannot duplicate Space WRITE. Each cell has its own
base. Only the heap has the same base after restart.

```mermaid
flowchart LR
    E["Editor p = base + 17 × 2 MiB"] -->|live| W["Space, block 17"]
    A["Worker q"] -->|live| W
    W -->|grant| U["One writable frame"]
    U -->|close all live grants, encode| D["Private leaf, green"]
    D -->|fault at p or q, verify| U
    R["Reader r"] -->|pin at map| B["Committed leaf 7, blue"]
    B -->|511 unchanged page places| D
    D -->|finish overwrite, adopt at COMMIT| G["Committed leaf 8, green"]
    G -->|flush and sync| S["Durable superblock"]
```

1. The reader pins revision 7 and loads its own read-only frame.
   Before opening the first writable grant, reserve replacement
   space and mark block 17 pending. Both live
   aliases see green. The reader sees blue. Changing a pointer in one
   cell must never leave another live reader on an obsolete frame.
2. The editor writes 3 GiB. Prefer free frames, disposable shadows,
   then oldest reloadable frames, then frames needing a write. Preserve
   the preceding fault's frame for an instruction spanning two blocks
   (`cell_keep`). Revoke *all* live grants on the victim, including
   read-only ones. A stopped busy task must settle its stale grants
   before running. Retain the backing until the host kernel can no longer
   use it. Never sample a frame while a running task can write it.
3. Early in the edit, page 3 alone has changed in block 17. Assume
   a dense leaf with no fold. Evict it while the other blocks fill the pool.
   Write the new 4 KiB page and two five-page leaf copies through
   [leaf_build](../lib/ostore.c). The new leaf borrows the other 511
   page places from revision 7. A whole overwrite can use one 512-page
   extent. A zero leaf takes no data pages. Keep the 56-byte pointer
   outside the record tree. Drop the frame and its optional shadow.
   No generation, event, birth or new object. Another Space can flush.
4. Reading p faults. Resolve the same window to the private leaf, verify
   it, and grant a frame read-only. A read through q finds the same
   frame. A later store first obtains capacity for another rewrite.
   Admission recovers a checked write's reserved places or acquires a
   new reservation for an ordinary write. Only then can the verified
   frame replace the private pointer. There is no delta chain.
   Finish overwriting block 17 as well. At 1,536 dense whole-block
   replacements the reader and writer together can require 6 GiB of
   data places plus metadata. No admission may assume blue is free.
5. **Commit.** Freeze the named Spaces together. Finish resident
   replacements and adopt prepared leaves, walking blocks in increasing
   order within each Space. The example touches three level-2 nodes
   and one level-3 root. Update one object record, with any coupled
   births and retirements in the same transaction. New readers see 8.
   The reader at r still sees 7 and gets REVISION once per watching
   handle. A SYNC reply waits
   for durability. A plain commit can be visible before it is durable.
   After the reader closes, any retired page also past its durability
   barrier and held by no clone becomes allocatable.
6. **Abort.** Repeat from 7 and kill the editor before commit. The
   worker can still read green or commit it. Even a live READ or a
   live capability in transit keeps the edits. On the last live close
   outside the replicator, revoke the working view, return private
   places and reservations, and forget staged zeros without REVISION.
   A snapshot-only handle or a replicator watch alone retains no edits.
   Preserve the existing check for a replicator actively mapping dirty
   data. Unmapping alone never aborts. SPACE_DISCARD stages zeros,
   which is different from abandoning edits. A new unheld object still
   goes through the dying list. Growth can already persist separately,
   so abandoning data does not promise to shrink a Space.
7. **Crash.** A cut before publication, including after a different
   Space's SYNC, recovers blue and free temporary pages. During the
   publishing flush the newest valid superblock gives all old or all
   new roots. After SYNC it gives green. No reader pin survives reboot.
   Verify reachability and free count after every cut. A hash failure
   while reloading green is an error, never a reason to return blue.

## One allocator, two lifetimes

Today [Bedrock](../bedrock/space.c) closes writable grants before sampling
a dirty frame. `unit_stage` gathers the same page mask and diff shadow
for eviction and commit. The [store](../lib/ostore.c) hashes the selected
nonzero pages once and constructs or reuses a [v7](store.md) leaf. Success refills the cached
node. A spill or successful publication drops the shadow and makes the
frame reloadable. The caller can keep a read-only frame or release it.

A resident encode uses the cached committed node. Eviction refreshes
that node from storage before spending the edit's pair and data credits.
If a frozen writer already staged the frame, eviction checks the private
leaf instead. It contains both borrowed and newly written pages. Failure
keeps the authoritative frame and reservation for retry. A frozen writer
retains its rewrite promise even if eviction stages it first.

### Live frame lifetime

```mermaid
flowchart LR
  W["Two writers and a live reader"] -->|aliases| U["One writable frame"]
  U -->|revoke writes and stage block 17| P["Private leaf"]
  P -->|cancel while dirty and resident| U
  C -->|retain frame| R["Shared read-only frame"]
  P -->|verified reload| R
  R -->|admit rewrite| U
  P -->|prepare then adopt at commit| C["New revision"]
  P -->|last live close| F["Return pages and descriptor"]
  S["Snapshot"] -->|pinned| O["Old revision"]
```

The [store adapter](../bedrock/store.c) keeps a sorted list of edits
per Space. An edit holds either a reservation for a resident writer
or its private leaf. A pending bit without an edit means a discard.
An edit names no cell. A live handle in transit keeps the edits alive
through writer exit. Once the receiver takes the handle and its charge,
the writer's slot can be reused while the edits remain live.

Bedrock budgets 1% of available memory at store open for edit descriptors,
rounded down to host pages. This is comparable to the 20 KiB decoded node
per 2 MiB resident block. At 200 bytes per edit, 1 MiB covers 5,242 edits.
Cap the arena at one descriptor per device page, about 4.9% of device
bytes even for a workload that spills only unchanged or zero leaves.
These can cost no data pages, so disk reservations alone cannot bound
their metadata. The 32-bit arena index also bounds the count. Reserve
address space once and admit backing one host page at a time. Released
entries are reused first. Backing stays at its high water mark.
Exhaustion refuses a new edit with `SYS_E_FULL`. Existing edits remain
available for rewrite, publication or abandonment.

Per-Space path reservations
cover up to four groups of 512 blocks and two levels above them.

A checked write retains the unused ends of its two node ranges and any
unspent data credits when spilled. After verified reload, the allocator
can restore exactly those ranges and credits under the lock. Ordinary
writes return excess capacity at spill outside a freeze. [Measurements](measurements/live-writes.md)

Commit encodes each resident edit or verifies its spill under the freeze. A failed
check, even on a later relative, returns `SYS_E_IO` after rollback.
Bedrock walks pending bits in order alongside the Space's sorted edits.
A matching edit supplies a private leaf. A bit alone
supplies a discard. The path writer borrows upper pairs until the plan
finishes. Each successful publication walks the bits again to clean
frames, drop rewrite credits and remove edits. Boot attempts and RAM
snapshots still write directly with the same encoder and path writer.
The snapshot admits blocks in reverse order so each insertion goes at
the head, then consumes them in increasing order. A refusal refunds
the entire prefix admitted so far. [Scratch and read costs](measurements/streamed-replacements.md)

### Reservation

- Reserve before WRITE becomes possible, including SPACE_PREPARE.
  With a writable 2 MiB grant the next instruction could change any
  of 512 pages. Reserve 512 data pages, up to five more for the first
  node in a run, and actual pairs of seven-page ranges in distinct
  extents for the leaf and each distinct touched ancestor. Count data
  pages as credits, since runs can split. Use the existing range
  allocator for contiguous metadata. Reserve record flush debt too.
  A conservative four-level first block costs at most 517 + 56 + 10
  pages under today's bounds. Share ancestor and record reservations
  within a Space. Charge extra levels before accepting a crossing grow.
- This is a transient worst case. Under storage pressure, revoke and
  encode sparse dirty frames early to return excess credits, even
  with RAM available. Retain only actual private places, publication
  ranges and debt. An unchanged write still owes transaction semantics.
  A discard needs its replacement path but no data allocation. Never
  spend anticipated releases. Keep the 1/64 reserve and 513-page floor
  for metadata and reclamation. Birth and unlink lists require their
  own combined check before publishing.
- Keep charges with the Space. Report private pages, promised pages,
  pinned retired pages, releases awaiting flush, free allocatable pages
  and metadata RAM separately. Deduct unplaced credits in every
  admission path including growth, table operations and floor checks.
  A placed page has already reduced free space. Charge it once.
  A failed admission unwinds new promises and preserves earlier edits,
  view bindings and pins. Revalidate capabilities and incarnation
  after any wait that drops the lock. A device can be full of promises
  even when its raw free count is high. [Growth](#7d-remove-the-transaction-block-ceiling)
  must also account for flush debt and whether the ranges fit.
- Block admission wastes capacity near a full device. Bound that loss
  by staging other work first. Measure sparse and dense writes before
  choosing smaller write grants. Page-sized grants would require a
  separate mapping experiment including fault counts, host kernel mapping
  cost and sparse block zero. Retain 2 MiB identity and the v7 hash
  even if grant size changes. Keep the 20 KiB decoded node only with
  a cached frame or in bounded scratch, never per spilled block.

### What reaches a flush

The store uses one extra volatile bit per volume page, `temporary`, a subset of
`live` excluded from publication. At 8 GiB this costs 256 KiB, at
1 TiB 32 MiB. The workspace backs the bitmap with the volume
and clears the added bits on growth. This cost compounds [existing bitmap debt](store_plan.md#12-debt-memory-paid-for-the-limits-not-for-the-store).

```mermaid
stateDiagram-v2
    [*] --> Free
    Free --> Temporary: take for work or a reserved node range
    Temporary --> Free: abandon or supersede
    Temporary --> Published: adopt and mark bitmap dirty
    Published --> Released: last committed reference replaced
    Released --> Free: flush ends without a pin
    Released --> Temporary: flush ends with a reader pin
    Temporary --> Free: last pin after flush
```

| At flush begin | Bitmap written | Superblock free count |
|---|---|---|
| v7 | `live & ~((prior & ~next) \| temporary)` | `free_pages + prior_pages + temporary_pages` |

Temporary pages and actual releases are disjoint. Release counts exclude
[proposals](#account-for-pages-and-publish). A private page stays allocated
across an unrelated flush. Staging always builds against the committed
base, so a private leaf never borrows from another private leaf.
[Working state](../lib/ostore_private.h) keeps the position and two v7
pointers. The embedder holds the object and serializes changes to that
position. A failed replacement leaves its previous pointer intact.

Reload and frozen preparation verify spills through `leaf_read`, even
on retry and for unchanged data. Adoption checks the position and exact
base on the current path. An identical leaf needs no installation.
For replacements use cached places while resident. Otherwise derive
whole extents by arithmetic or read a checked sparse node. Neither path
reads payload again. The [installation step](measurements/leaf-installation.md) marks temporary pages for
promotion and checks relatives before marking releases. Applying the marks
dirties the bitmap pages even if an intervening flush cleared their flags.

Abandonment reads the node to find its places and frees only temporary
ones. If both node copies fail, the store reports the loss and keeps
those pages temporary until reopen. A single 20 KiB scratch node serves
all working leaves.

Freeze records, bitmap and count at the same begin. Promotion during
an older flush belongs wholly to the next flush. Only the end of a
flush that excludes an old place may recycle it. For a still-pinned
place at that end, transfer it directly to temporary without incrementing
`efree`. If a pin closes first, leave the release pending. Expansion
must preserve the old volume's holds through the two-front switch.
Run the offline verifier on a freshly reopened image and check volatile
ownership independently in the running model.

## Readers and publication

[Snapshot mapping](snapshots.md) pins one **leaf pointer** per Space,
block and generation. A zero leaf needs no disk hold. A whole extent
needs eight 64-bit masks. A scattered leaf can need one mask for
each of 512 data pages and two for each of the two node copies.
The store links these masks by allocation bitmap page, one list head
per 128 MiB of volume. Each mask names a word of the bitmap.
Equal hashes at different places give no sharing.

The existing family walk decides when the last durable owner releases
each physical page. This works even if a clone goes last or a sparse
leaf borrows only part of a whole extent. No reader retains an ancestor,
a family membership or a record slot. At flush end intersect the masks
with the releases in `prior & ~next`. Move each matching bit to `temporary` once.
Last close removes the masks and gives back only temporary bits with
no other reader. Close needs no I/O, even if both copies of a node
have since failed. Neither the masks nor the temporary bits reach disk.

Bedrock reserves address space for pins up to 1/32 of available memory
at startup. This fits two full 2,048-block views on a 2 GiB guest.
Slots have stable addresses and backing is checked before use. Only
the used prefix of the mask array is touched. Reuse free slots first.
A full arena refuses a new pin and rolls back the map. A reader can
share an existing pin even then. Readers of that revision share a
reloadable frame. A live frame can coexist with it, keeping the writer
independent of snapshot grants.

## Streaming one atomic commit

The editor saves a 3 GiB image, updates the project, creates a thumbnail
and retires its predecessor in one [COMMIT](../cell/sys.h). While Bedrock
prepares the image, another program saves a small document. A reader
can keep viewing the previous image. All four changes become visible
together. The editor uses the same call as for a 16 KiB document.
Keep the cell API and [v7 format](store.md#writing).

This is the target for [7c](#remaining-work-in-7c) and
[7d](#7d-remove-the-transaction-block-ceiling).
[Today](#bedrock-publication-and-cell-completion) the editor would hit
the block limit. The publisher remains occupied during path construction
and settlement.

```mermaid
flowchart TD
    A["Freeze image, project and both thumbnails together"]
    subgraph Image["Prepare with the publisher free"]
        D["Dirty frame 17"] -->|Eviction encoder| L["Private leaf 17"]
        E["Earlier spill 620"] -->|Verify once| V["Private leaf 620"]
        Z["Discard 1400"] --> O["Zero"]
        M["Project and new thumbnail"] --> N["Prepared leaves"]
    end
    A --> D
    A --> E
    A --> Z
    A --> M
    L --> B
    V --> B
    O --> B
    N --> B
    subgraph Publisher["One publisher"]
        B["Build paths and account for shared pages"] -->|Proposed roots| P["Decide and take holds"]
        P -->|Settle marks| S["Switch roots, birth and unlink together"]
    end
    A -->|Retire old thumbnail| B
    B -->|Refusal| T["Erase marks, keep edits and thaw"]
    S -->|REVISION| W["Reader keeps previous revision"]
    S --> F["Flush this generation or later"]
    F -->|Durable| C["SYNC returns or COMMITTED arrives"]
```

### Prepare each Space

Copy both bounded handle lists before the first wait. Ring memory can
change. Validate the lists, deduplicate the publish set and admit births
and retirements together. Under the Bedrock mutex freeze all named
Spaces, including retirements, or hold none and wait on a busy Space.
If A holds the image and project and B requests the project and notes,
B waits for the project and leaves the notes free. On wake, retry the
whole request.

Keep the freeze, a waiter bit and a deferred last-close check on the
Space object. The admitted set identifies the owner. One permission
rule covers both revocation and restoration.
Honor a live window's existing write grant only while the window is
open and the Space is unfrozen. Keep the open bit while revoking
actual writable access through every alias. Settle deferred revocations
before a busy VM runs again. Sample bytes only after writers have stopped.

Write faults and checked prepares wait even on an already dirty block.
Grow, discard and overlapping publication wait too. Live reads still see
working bytes. Snapshots keep their chosen revisions. On thaw, recheck
any deferred last live close, wake waiters and let them recheck.

For each Space on the publish list, walk its pending bits and sorted
edits together. Keep a cursor in the attempt. The Space owns each edit,
its base and its reservations. Eviction and preparation produce the same
private leaf. An edit needs neither a second descriptor nor a pinned frame.

| Pending block | Work before entering the publisher | Replacement |
|---|---|---|
| Dirty frame 17 | Encode frozen bytes once. Retain rewrite capacity and keep the shadow while resident. | Newly encoded or unchanged leaf |
| Earlier spill 620 | Verify the stored data even when the leaf equals its base. | Existing private leaf |
| Discard 1400 | The pending bit alone suffices. | v7 zero subtree |

Pressure can spill a block ahead of the cursor. Verify it when reached.
Behind the cursor Bedrock can drop a frame without encoding again.
Reloading a private leaf for reading never counts as a fresh encode.

**Check data during frozen preparation.** Finishing this walk under
uninterrupted ownership proves that each leaf was encoded or verified
in this attempt. Never carry that evidence across thaw. A rewrite can
leave the root, pending bit and edit count unchanged. Verify earlier
spills again on retry and keep checking every reload. No per-edit
verification flag, version or invalidation log is needed.

This moves today's check earlier. It lets a second writer publish even
when the whole image has spilled. It also [widens the interval](measurements/commit-preparation.md#verification)
in which media damage can escape this commit and can change which error
appears first. A freeze excludes logical rewrites only. Refuse the save
if the data cannot be verified. A peer can detect damage behind the
cursor when dropping a staged dirty frame or reloading working bytes.
Record that failure on the Space freeze and refuse final admission
even if a later read succeeds. Thaw clears the failure. Undetected
damage introduced after the check can first surface on a later read.

### Let another writer finish

Keep one Bedrock mutex and leave the publisher free throughout
preparation. Between bounded batches, release the mutex normally,
including deferred cleanup. If a contender was registered at the
break, wait for a slow acquisition before competing again. A wake by
itself lets the running thread win immediately. Use this voluntary
handoff only where the caller can safely pause. Ordinary unlock,
off-lock device I/O and [Cell completion](concurrency.md#cell-completion-and-observation)
retain their own rules.

```mermaid
sequenceDiagram
    participant A as Editor
    participant B as Notes
    participant F as Flusher
    A->>A: Freeze image and project, encode block 17
    A->>A: Release at a batch boundary
    B->>B: Acquire the mutex and publish notes
    F->>F: Flush earlier roots while the image is private
    A->>A: Resume at spill 620 and verify its data
    A->>A: Recheck admission, acquire publisher
    A->>A: Publish the whole save
```

Count a contender from its first failed acquisition until it acquires.
Arm a request under the mutex. The next winner on the slow path
advances a generation and wakes all volunteers. This also covers a
winner arriving before the caller sleeps. Any particular thread may
still wait. A global handoff could stall a flush thread just before
the very write that the new lock holder needs to finish.

Until the decision the serving thread keeps the caller alive. Its
existing handles keep the objects alive without changing the count
for `UNHELD`. On resuming, check for stop and revalidate anything the
next step relies on. Resolve the copied handles again before entering
the publisher, after an admission flush and at the decision if the
lock was released. Check incarnation,
exact object set, rights, owners, room and `UNHELD` including capabilities
in transit. Never resume through a capability slot pointer. If a restart
releases ownership, repeat preparation.

### Account for pages and publish

Acquire the publisher only when the replacements are ready. Walk the
same pending sets again. Each position supplies a block number and
a private leaf or zero. Check the record, position and exact committed
base on the current path, even for an unchanged leaf. Keep the
[shared installation step](measurements/leaf-installation.md). Keep
any operation relying on earlier verification private to the store.
Boot and RAM snapshots keep their direct writer.

Use valid cached places. Whole extents give their places by arithmetic.
A sparse leaf can require a checked node read with second-copy fallback.
Keep that metadata check separate from data verification. Avoid a
second pass over payload bytes or a list of places per edit.

Feed the replacements to `path_move` and `level_finish`. Moving from 17
to 620 finishes the first group of 512 blocks. Moving to 1400 finishes
the second. Finish the third and then the root. Consume each node's
reserved pair where it is written and return unused capacity when safe.
Reuse one path of at most four levels across Spaces. Leave committed
roots and old places intact. An unrelated flush sees the old trees and
excludes all private leaves and upper nodes.

[Reuse verified upper nodes](measurements/upper-walk.md) within a
walk. For example, discarding blocks 16 and 17 checks their parent
once and still checks each backed sparse leaf. That walk ends before
changing grants. The publisher starts a separate walk for relatives.
At each upper level keep the complete pointer that verified the node
in that walk's scratch space. A different hash, physical check or
place requires another read. Forget the pointer on a failed read and
start empty on retry.

The frozen editor can encode and verify its replacement without
choosing a publication order. Reading an old leaf also needs no
publisher by itself. Its places are needed when comparing owners.
Reading it earlier would require keeping them or reading it again.
Use the publisher's current path and family order to decide which
places lose their last owner. Keep the decision with hold transfer
and the root switch with metadata indivisible.

```mermaid
flowchart LR
  A[Discard blocks 16 and 17] --> B[Verify shared parent once]
  B --> C[Check each backed leaf]
  C --> D[Record pending discards]
  D --> E[Freeze and prepare edits]
  E --> F[Publisher checks current family roots]
  F --> G[Decide and switch roots]
```

The [store model](../lib/test/ostore_test.c) exercises one publisher.
The [plan](../lib/ostore_private.h) borrows stable path reservations
and keeps a proposed top per named Space. It has no list of page
locations. Table changes, a second publisher, growth and the deletion
walk wait. Other edits can reserve, spill, reload and be abandoned.
Readers can still use and release their pins.

The family walk sees the proposed tops of relatives already visited
and the committed tops of later relatives. This is the order of the
direct writer. In block 17, A and B both replace page zero. A still
borrows page one. Installing A finds B still holding both old pages.
Installing B sees A's replacement, so only page zero loses its last
owner. Ordinary readers and flushes see neither proposal.

```mermaid
flowchart LR
  A["A replaces page 0"] -->|B still owns it| B["B replaces pages 0 and 1"]
  B -->|A borrows page 1| M["Mark old page 0 once"]
  M -->|bad read or cancellation| C["Erase marks and retain edits"]
  M -->|all checks and debt fit| D["Decide to publish"]
  D --> S["Apply one bitmap page or refund up to six pairs"]
  S -->|more| S
  S --> P["Switch both roots, birth and unlink together"]
  P --> F["Flush and last unpin allow reuse"]
```

A page cannot be released by two flushes. Use the otherwise impossible
overlap of `next` and `prior` to mark a proposed change. A marked
temporary page will be promoted. A marked committed page will be
retired. Both stay live under their original ownership. A flush can
begin and end while marks exist. It moves actual releases from `next`
to `prior`, preserves the overlap and freezes the old roots. At flush
end only `prior & ~next` can pass to readers or be freed.

**The decision is irreversible.** Until `ostore_decide` succeeds with
publication requested, even the final relative read can refuse the
whole operation. Clear the overlap in batches. The original private
leaves, checked rewrite credits and complete upper pairs remain with
their Spaces. Writing a proposed upper node only overwrites bytes in
its own reserved ranges. Cancellation needs no read or new allocation.
[Model measurements](measurements/prepared-roots.md)

After the decision, defer new pins and flush starts. An older flush may
finish. Apply marks in batches, then refund unused path tails. Neither
completion nor cancellation needs a device read. The last step samples
the generation after any earlier flush and switches all roots under one
lock. The embedder must apply the admitted births and unlinks before
releasing that lock. Drop each consumed edit's remaining credits without
rereading it. Only the next flush can make this publication durable.

### Bedrock publication and Cell completion

[Cell commits](../bedrock/space.c) freeze both lists together. Walk
each Space's sorted edits with the publisher free, releasing the mutex
between edits. The next link survives eviction because the Space owns
the edit. A discard has no edit and needs no preparation. Recheck both
lists and available room before publication and after an admission flush.
The lock still covers adoption through cleanup. A plain
unlock and relock gives no guarantee that a waiting peer runs.

```mermaid
sequenceDiagram
  participant A as Editor
  participant S as Image and project
  participant B as Notes writer
  A->>S: Claim both Spaces and revoke writes
  A->>S: Encode image block 17
  B->>B: Publish notes during the pause
  B->>S: Request notes and project together
  S-->>B: Project busy, wait holding neither
  A->>S: On refusal recover resident reservations
  S-->>B: Restore surviving grants and wake waiters
```

**Refusal preserves edits.** A stop or refusal before the decision
consumes no handles. Erase any plan marks first. Under the Space freeze
the physical representation can change even if the save fails.

- **Evicted.** Leave the private leaf, unused pair tails and credits
  with its edit. A later write can recover that reservation once.
  Preserve checked write guarantees across eviction. An ordinary spill
  outside preparation can still return excess capacity.
- **Still dirty and resident.** Recover the pair and credits from
  cached places and retained tails without a read or allocation.
  Keep the latest bytes and original shadow. Invalidate the
  private copy before the alias can write again and refresh the committed
  base before the next encode. Otherwise eviction could serve stale bytes.

Keep pending discards. Restore only surviving grants in this set. On
success clear open bits on published Spaces and restore surviving
retirement grants. Neither outcome may thaw a different attempt's
aliases. A surviving live holder can retry after caller exit. Ordinary
last close still abandons edits.

The successful decision and transfer happen together under the lock.
Bedrock takes one independent WRITE hold per named object, including
retirements, before consuming deletion handles. The holds keep the
Spaces alive and count as writers. Only object and Space indices,
counts and timing survive in the publisher. `space_publish` needs no
calling cell. It switches roots, applies births owner first and unlinks
retirements, cleans the edits, notifies each watching handle once and
drops the holds through ordinary last close. Only SYNC waits for durability.

The [ring model](../bedrock/test/ring_test.c) stops a writer during
encoding. A live peer retries after the writer exits. It also forces
teardown, pin release and slot reuse between decision and switch, with
an outstanding retirement. The publisher remains the only writer until
it finishes. No global exit reader is involved. In the image another
thread cannot yet enter that interval.

### Remaining work in 7c

[Space ownership](measurements/space-freeze.md) and
[frozen verification](measurements/frozen-verification.md) build on
[shared installation](measurements/leaf-installation.md). Each edit now
gets one turn with the publisher free. Each attempt checks earlier
spills again, even when the leaf is unchanged.
The [three studies](measurements/atomic-commit-studies.md) tested separate
images. Keep the 1,024-block ceiling throughout 7c.

1. **7c.3. Establish progress under contention.** Measure voluntary
   handoff independently of 7c.2. Compare bare reacquisition, contended
   breaks and ordinary uncontended operations. Check a peer going idle,
   concurrent volunteers, flush start and finish and two continuous
   writers. Account for the measured two-cell Hello cost before adoption.
   Land the mechanism with a measured caller.
2. **Bound the work around the decision.** Budget pages processed and
   positions visited, including skips and discards. Resume at the cursor. Bound
   revocation, path and family work, settlement, retirement, cancellation,
   cleanup and notification too. Retain the indivisible decision with
   hold transfer and the indivisible root switch with metadata.

Repeat the [independent writer test](measurements/bedrock-publication.md)
with sparse, dense, resident, fully spilled and mixed edits. Require
multiple peer publications and an earlier flush starting and finishing
**during preparation** with room available. Record longest holds, gaps
between publications, flush delays, time occupying the publisher and
time through SYNC. A handoff during path construction still occupies
the publisher. Measure that interval separately on discard-heavy saves.
Exercise coupled birth and retirement, forks, old pins and power cuts.
Check generations, reachability and exact ownership on retry and reopen.

### 7d. Remove the transaction block ceiling

**7d.1. Admit the next reservation.** [Volume growth](store.md#the-device)
follows a refused reservation. The production ceiling remains at 1,024
blocks. [Edit lookup](../bedrock/store.c) walks at most one entry per
lower position in that Space, including boot and RAM snapshot edits
without pending bits.

For example, a first write at height two promises 517 pages for the
leaf and 10 for the record. Its leaf and path each take a pair of
seven-page runs. That totals 555 pages above the ordinary reserve,
existing promises and flush debt. Already placed pages have reduced
free space. Pending releases and expected savings cannot pay for a grant.

```mermaid
flowchart TD
  A[Checked write] --> B[Promise 517 pages and place two seven-page runs]
  B --> C{Can the path and record fit?}
  C -->|Yes| D[Grant the write]
  C -->|No| E[Refund this leaf and keep earlier promises]
  E --> F[Flush or reclaim if useful and retry]
  F -->|Still short of pages or runs| G[Double once if possible and retry]
```

Births and retirements count together at admission and decision, even
without data changes. At ordinary exhaustion the smallest volume has
511 pages above the floor. Sixteen unlinks can require 704. The
[ring model](../bedrock/test/ring_test.c) exercises a blockless commit
with three births and eleven unlinks, 514 pages together.

**7d.2. After 7c and 7d.1 pass together**, remove `SPACE_DIRTY_MAX`,
`OSTORE_TX_BLOCKS_MAX`, `SPACE_ACCESS_LIMIT`, the first-write, discard,
`commit_admit` and `tx_position` count refusals, their diagnostics and
obsolete tests. Keep counts for traversal and generation semantics,
including unchanged writes. Keep the [path writer's](../lib/ostore.c)
record, range and strict order checks, the per-call discard range limit
and independent handle, address and metadata bounds. Exercise boot and
RAM snapshots too.

Commit 1,025 positions in one Space and across Spaces, including backed
discards alone and mixed with data. Then repeat the 3 GiB editor save
on a 2 GiB guest with all four changes, a pinned old revision and the
7c progress checks in the same run. Revisit evictions, publish once,
verify both views and recover the old pages after flush and last unpin.
Repeat with abandonment, writer death and cuts during unrelated and
publishing flushes. Recover the whole old or new project, always new
after SYNC. On a full device identify the failing root, preserve the
old revision and allow cleanup.

## Pressure and addresses

A checked write must be able to fail before it mutates data. Use
`SYS_E_DISK_FULL` for exhausted device pages or fragmented node ranges,
`SYS_E_FULL` for RAM, descriptor or transaction limits, and `SYS_E_IO`
for a failed verified read. Write [prepare](../cell/space.c) accepts the existing disk report flag.
Both it and a faulting store use the bounded reclamation loop in
[space_store](../bedrock/space.c). A successful prepare
must cover the promised write across eviction until commit or discard.
Do not return its credits early if the caller relies on that guarantee.
Reserve separate room for retirement so making room never requires
another full data reservation. A sparse host image can still run out
of host storage. Today [device write failures](../bedrock/store_device.c)
stop Bedrock. Logical admission cannot guarantee host disk space.

**[K4 retry](kvr.md#retry-on-a-change-that-can-help), planned.** A
direct pull or an owner's APPLY refused for physical capacity must be
able to resume when an unrelated Space returns reservations, even if its
holder keeps running. Preserve the cause of refusal across the runtime
and ACK. Test relief between refusal and sleep, release after a flush
and a fragmented request. A free-page count alone cannot establish
admission. Returning the failed attempt's own temporary credits must
not sustain a retry loop. The [admission experiment](measurements/storage-admission.md)
tests a quiet link, including a failed direct pull that returns its own
grants. Keep the choice of wakeup mechanism separate from 7c publication.

Try an owed flush and bounded reclamation before growing. Reuse the
existing limit of 16 batches of up to 64 walk steps, stop on no
progress, and cap the number of victims encoded per fault. Never wait
for a remote peer or for a pin to close. Only the owning service can
select **closed, demonstrably replicated** data for eviction. Never
infer another copy from a hash, a SYNCED bit or a disconnected peer.
No automatic eviction of personal data without that evidence.

An ordinary instruction has no error return. On failure end just the
faulting cell. Include cell label, Space id, block, requested and
available capacity, and the resource refused. The runtime knows the
G root name in `grow_run`. Carry the diagnostic back through the
fault slot so already mapped roots also name the root. Treat that name
as diagnostic data only. Preserve the pending ring batch and avoid
reentering a filesystem operation from the signal handler.

Bind a stable, guarded range to a capability at open or start. Resolve
a fault by range, offset, view and current authority. Keep a sparse
set of installed grants and revoke them on transfer, close and reuse.
Live and snapshot handles can have different VAs. The heap remains at
`SYS_HEAP_VA`. Other durable references remain ids or relative offsets.
A pin or migration descriptor names identity and revision, never a
host page or private device place. A moving group must publish first
or explicitly transfer its frozen working bytes. Replication sees
committed data only. Volatile Memory and its transfer rules stay intact.

## Independently testable changes

Each step retains a buildable Garden. Delete quota-specific assertions,
recipes and comments with the behavior they describe. Keep measurement
history and the stored-data contract.

1. **Enumerate work by Space (implemented).** Reuse the existing 256-byte discard row
   per object as a pending bitmap. A set bit selects a dirty unit found
   by `unit_find` or a staged zero. A clean resident zero or a snapshot
   alone is never a write. Keep the two counts to check the distinction.
   Iterate each deduplicated Space once, its bits low to high. The store
   needs consecutive writes per object and increasing blocks within it.
   Check the bound before indexing the row,
   clear it before object reuse, and assert the walk matches both counts.
   A4's [Space trace](../bedrock/test/ring_test.c) covers out-of-order
   blocks, mixed zeros and data, aliases, unmap, a commit naming only
   the child and last live close with a pin. The guest checks blocks
   63, 64 and 2,047 across reopen, discard and overwrite in
   [spacediscard](../tests/spacediscard.c), and the 1,024/1,025
   boundary in [spacedirt](../tests/spacedirt.c).
2. **Separate construction and installation of one leaf (implemented).**
   The [store](../lib/ostore.c) verifies a leaf by pointer in
   `leaf_read` after `path_to` locates it. The [model](../lib/test/ostore_test.c)
   changes one page of a cloned whole extent. The new leaf borrows
   511 pages. Clearing the clone releases exactly the old page.
   Repeating an unchanged write advances the transaction generation
   without allocating a new leaf or releasing the old one.
3. **Give a private leaf a lifetime (implemented).** The
   [lost-write model](../lib/test/ostore_test.c) cuts the journal around
   each sync during another object's flush, expansion, promotion inside
   an older flush and publication. Each reopen checks the generation,
   bytes, reachability and exact free count. It also exercises replacement,
   corruption, abandonment and exhaustion at the reserve.
4. **Admit and evict live writes (implemented).** The
   [A4 traces](../bedrock/test/ring_test.c) limit each kind to one,
   two or three occupied units and exercise 513 deferred revocations
   in a 576-frame huge pool. With a three-frame limit and the
   two oldest writes held by a stopped task, the next miss spills the remaining
   unmapped write. The traces cover a busy peer, two WRITE handles,
   a READ alias, snapshots on both sides of spill, rewrite after reload,
   failed prepare and retry, publication without a frame, a moved handle
   in transit, last close and slot reuse. [The small-disk guest](../tests/commitroom.c)
   exercises checked refusal, retry and ordinary writes under disk pressure.
5. **Space-owned edits (implemented).** [One writer](../tests/dirty.c)
   holds 320 small and 600 huge edits together and verifies every tag
   before publication and after reopen. [A peer](../tests/spacedirt.c)
   times doorbells through spill and publication and reads its pinned
   revision after the writer publishes 1,024 blocks. A4 exhausts the
   descriptor arena, frees one entry and retries. It also moves a READ
   through a mailbox, reuses the writer's slot and reloads the private
   leaf. [Pressure and metadata costs](measurements/space-edits.md)
6. **Pin revisions independently of frames (implemented).** The store
   model checks a cold pin across commits, discard, deletion, clone
   retirement and both orders of flush and unpin. A4 checks notifications
   without grants and a failed reload followed by repair.
   [Guest checks](snapshots.md#5-checks) exercise
   revision readers, replicator watches and pressure.
   [Mapping, notification and memory costs](measurements/revision-pins.md)
7. **[Stream one atomic commit](#streaming-one-atomic-commit).** Keep the
   independent bounds of 64 publish and 16 delete handles.

   - **7a. Shared block staging.** [One encoder](#one-allocator-two-lifetimes)
     serves resident commit and spill. [Hashing, verification and timings](measurements/block-staging.md)
   - **7b. Stream ordered replacements.** [One path and one active pair](measurements/streamed-replacements.md)
     serve Space commits, boot attempts and RAM snapshots. The pending
     bitmap and the 1,024-block limit remain.
   - **[7c. Separate preparation from publication](#remaining-work-in-7c).**
     **7c.1** separates [verification from installation](measurements/leaf-installation.md)
     under the existing lock. Combine Space ownership and voluntary
     handoff to prepare and verify before acquiring the publisher.
   - **[7d. Remove the transaction block ceiling](#7d-remove-the-transaction-block-ceiling).**
     **7d.1** admits each reservation. Remove the refusal after 7c and 7d.1 pass
     and run the 3 GiB editor save on a 2 GiB guest.

8. **Make binding implicit.** First bind the heap at start and delete
   `map_try`, `map_blocks` and `map_grown` in `cell/heap.c`. Then
   bind guarded views on open, switch KV, G roots and extent callers
   together, and retire `SYS_OP_SPACE_MAP`, `SYS_OP_SPACE_UNMAP`,
   `SYS_SPACE_MAP_SNAPSHOT`, `slot_handle`, `slot_mapped`, `windows_run`
   and the all-block array in `bedrock/bedrock.h`. Replace the 2,048-window,
   2,048-block and 512-heap-block coupling with sparse range checks.
   Remove the fixed bitmap as that limit goes. Audit G's slot division
   in `lang/croot.c` and persisted offset widths before raising a
   format-specific size. Keep checked preparation where callers handle
   refusal. Check guard faults, aliases, stale handles, snapshot rights,
   cross-block accesses, heap restart and an image beyond 4 GiB.
   Leave volatile Memory grants and source-specific remote paging alone.
