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

**Step 7c, publication under one lock.** Each Space has an ordered pending
set. Bedrock admits writes before granting them, spills live frames
to private v7 leaves, reloads them on demand and adopts them at commit.
Snapshot windows retain verified leaves across eviction. Eviction and
resident commit share one block encoder. Commit feeds replacements
directly to the path writer. Bedrock uses the [reversible plan](#account-for-pages-and-publish)
for cell commits and keeps the lock from grant closure through publication.
The transaction limit, explicit windows
and stored-data contract remain. Mapping checks the 2,048-block Space
ceiling even for a larger device record.

**[Step 7 design](#streaming-one-atomic-commit).** Each Space prepares
its own changes. One publisher commits the named Spaces together.
A snapshot retains a published revision. A flush makes it durable.
Transaction scratch stays bounded independently of the number of blocks
edited.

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

[Bedrock](../bedrock/space.c) closes writable grants before sampling
a dirty frame. `unit_stage` gathers the same page mask and diff shadow
for either destination. The [store](../lib/ostore.c) hashes the selected
nonzero pages once and constructs or reuses a [v7](store.md) leaf. Success refills the cached
node. A spill or successful publication drops the shadow and makes the
frame reloadable. The caller can keep a read-only frame or release it.

- A resident proposal checks the cached node against the path. Use
  the places just encoded to mark promotions and retirements. Keep the
  full rewrite promise, frame and shadow until the decision. No reread
  of the new leaf is needed.
- A spill verifies the committed base before spending the edit's pair
  and data credits. The new places stay private and the path stays
  unchanged. Failure leaves the bytes, cached node and reservation
  available for retry. A later commit verifies and adopts the leaf.

### Live frame lifetime

```mermaid
flowchart LR
  W["Two writers and a live reader"] -->|aliases| U["One writable frame"]
  U -->|close writable grants| E["Stage block 17"]
  E -->|spill| P["Private leaf"]
  E -->|resident| D["Proposed leaf and cached places"]
  D -->|publish| C["New revision"]
  D -->|cancel| U
  C -->|retain frame| R["Shared read-only frame"]
  P -->|verified reload| R
  R -->|admit rewrite| U
  P -->|adopt at commit| C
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
writes return excess capacity at spill. [Measurements](measurements/live-writes.md)

Today commit verifies each earlier spill once when proposing it. A failed
check, even on a later relative, returns `SYS_E_IO` after rollback.
Bedrock walks pending bits in order alongside the Space's sorted edits.
A matching edit supplies a resident frame or a private leaf. A bit alone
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
  even when its raw free count is high. Use the unpromised count in
  the growth decision in `bedrock/store.c`.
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

Reload and adoption verify through `leaf_read`. Adoption checks the base,
clears only this leaf's temporary bits and marks their bitmap pages dirty
even if an intervening flush cleared the flags. Abandonment reads the
node to find its places and frees only temporary ones. If both node copies
fail, the store reports the loss and keeps those pages temporary until
reopen. A single 20 KiB scratch node serves all working leaves.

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
together. Keep the cell API and [v7 format](store.md#writing).

This is the target for [7c](#remaining-work-in-7c) and
[7d](#7d-remove-the-transaction-block-ceiling).
[Today](#bedrock-publication-and-cell-completion) the editor would hit
the block limit. Even a smaller save can occupy the only publisher
while it hashes and checks data.

```mermaid
flowchart LR
    subgraph Image["Image Space"]
        D["Dirty frame 17"] -->|Encode| L["Private leaf 17"]
        E["Earlier spill 620"] -->|Verify| V["Private leaf 620"]
        Z["Discard 1400"] --> O["Zero"]
    end
    L --> B
    V --> B
    O --> B
    M["Project and new thumbnail"] -->|Prepared leaves| B
    subgraph Publisher["One publisher"]
        B["Build paths and account for shared pages"] -->|Proposed roots| P["Decide"]
        P -->|Settle marks| S["Switch roots, birth and unlink together"]
    end
    R["Retire old thumbnail"] --> P
    S -->|REVISION| W["Reader keeps previous revision"]
    S --> F["Flush this generation or later"]
    F -->|Durable| C["SYNC returns or COMMITTED arrives"]
```

### Prepare each Space

Copy and validate both handle lists, deduplicate the publish list and
admit births and retirements together. Freeze the participating Spaces
as a set. Prevent new writable grants, close all writable aliases and
park conflicting writers before sampling bytes. A waiting attempt must
leave the current owner able to finish. Keep unrelated writers, old
snapshots and flushes of earlier work independent of this preparation.

Walk the existing pending bits and sorted edits in order. The Space owns
each edit, its base and its reservations throughout preparation. No
second collection of replacements is needed.

| Pending block | Work before entering the publisher | Replacement |
|---|---|---|
| Dirty frame 17 | Encode frozen bytes with the eviction encoder. Retain the frame, shadow and rewrite promise for rollback. | Newly encoded or unchanged leaf |
| Earlier spill 620 | Verify its stored data during this attempt. | Existing private leaf |
| Discard 1400 | The pending bit alone suffices. | v7 zero subtree |

Keep preparation state with the attempt so another call can use the
publisher. Release the Bedrock lock between bounded batches while
retaining exclusive access to the participating edits. Protect the
objects, reservations and rollback state across each release. Recheck
the caller, object identity, authority and any admission conditions
that could have changed, including growth, transfers and `UNHELD`.
Never resume through a pointer into a recycled slot. A restart goes
through ordinary admission, including the flush and recheck.

**Verification lasts for this attempt only.** The proposed earlier
check requires uninterrupted ownership of the same leaf and its places
until installation. Rewriting block 620 can leave the committed root,
pending bit and edit count unchanged. Reject stale evidence even then.
Retry verifies again. Keep verifying each reload.

Exclusive ownership prevents a rewrite. It cannot detect damage after
the read. Checking earlier extends that interval and can change which
error the caller sees first. Keep today's check at adoption until we
decide whether the [wider interval](measurements/commit-preparation.md#verification)
is acceptable. If detection through adoption is required, retain that read.

### Account for pages and publish

Acquire the publisher only when the replacements are ready. Revalidate
admission and walk the same pending sets again. Each replacement supplies
a block number and leaf pointer. Install against the current base, using
cached places where valid. Whole extents give their places by arithmetic.
A sparse leaf can require a checked node read with second-copy fallback.
Avoid rereading freshly encoded data or retaining a list of places per edit.

Feed the replacements to `path_move` and `level_finish`. Moving from 17
to 620 finishes the first group of 512 blocks. Moving to 1400 finishes
the second. Finish the third and then the root. Consume each node's
reserved pair where it is written and return unused capacity when safe.
Reuse one path of at most four levels across Spaces. Leave committed
roots and old places intact. An unrelated flush sees the old trees and
excludes all private leaves and upper nodes.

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

[Cell commits](../bedrock/space.c) today run under one lock from closing
writable aliases through the switch and cleanup. Admission can wait for
a flush first. After that wait, check the lists and caller again.

```mermaid
flowchart LR
  W["Writer changes block 17"] --> G["Close writable aliases"]
  G --> P["Prepare the Space’s root"]
  P -->|stop or failed read| R["Restore grants and reservations"]
  P -->|decide| H["Publisher holds the Space"]
  H --> F["Switch roots and release holds"]
  F --> D["A flush makes the change durable"]
```

Refusal consumes no handles. Clear the marks first. A dirty frame with
a proposed leaf has the new page locations in its cached node. Recover
the pair and credits from those places and the retained tails without
reading the device. The latest bytes and original shadow stay resident. Refresh
the committed node before the next encode. Reopen just the writable
aliases closed here. A busy VM settles its grants before resuming.
Earlier spills, pending discards and retirement handles remain available.

Today `commit_restore` reopens every `WINDOW_FROZEN` alias and
`revision_notify` clears that flag across all cells. This works because
only one commit can close grants at a time. Once preparation can pause,
a second commit must leave the first one's aliases frozen on both
success and refusal. Scope cleanup to the participating Spaces.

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

Keep the 1,024-block ceiling throughout 7c. The
[experiments](measurements/commit-preparation.md) separate two needs.
An independent commit needs access to the publisher. Both that writer
and a queued flush need a chance to acquire the Bedrock lock.

1. **7c.1. Separate verification from installation under today's lock.**
   Split the data read in [adoption](../lib/ostore.c) from binding the
   leaf to the current path. Share installation and refusal handling with
   resident proposals. Keep the check at adoption and preserve the direct
   writer for boot and RAM snapshots. Count data checks, sparse node reads
   and scratch. Exercise damaged copies, unchanged leaves, forks, late
   refusal and retry. Keep any operation relying on prior verification
   private to the store.
2. **7c.2. Establish who owns preparation across a pause.** Start with
   one Space. Prove the freeze protects the same edits across conflicting
   faults, new aliases, eviction, growth, last close, stop and slot reuse.
   Bound retained frames by the working set. Pause A, commit or cancel B
   in a different Space, then refuse A. Check both cells can write A
   through their original aliases with the exact reservations restored
   without device reads or allocation.
   Extend to overlapping sets without waiting while holding a subset.
   Test the [Cell completion contract](concurrency.md#cell-completion-and-observation)
   with observers on both sides of the decision. Resolve verification
   timing here. Use one ownership rule for both encoding and verification.
3. **7c.3. Let unrelated work finish during preparation.** Move encoding
   and the agreed verification work ahead of the publisher. Budget by pages
   processed and positions visited. Avoid restarting the walk at its head.
   Under contention give a waiter a chance to acquire the lock. Bound
   revocation, path and family work, settlement, retirement, cancellation,
   cleanup and notification as well. Preserve the indivisible decision
   with hold transfer and the indivisible root switch with metadata.

Repeat the [independent writer test](measurements/bedrock-publication.md)
with sparse, dense, resident, spilled and mixed edits. Observe successful
peer publications and completion of an older flush **during** the large
commit. Measure longest holds, gaps between publications, flush delay,
time through the large writer's SYNC and completion of two continuous
writers. Exercise coupled birth and retirement, forks, old pins, competing
stops and power cuts. Check generations, reachability and exact page
ownership on refusal, retry and reopen.

### 7d. Remove the transaction block ceiling

After 7c, delete `SPACE_DIRTY_MAX`, `OSTORE_TX_BLOCKS_MAX`, the combined
refusal in `commit_check`, and limit-specific diagnostics and tests.
Keep the independent handle, address and metadata bounds. Charge actual
reservations for edits and paths. Discards still need a pending position.

Bound [edit lookup](../bedrock/store.c) by the Space's positions.
Replace the [volume growth](store.md#the-device) argument that half
the initial volume holds the largest transaction. Account for outstanding
promises and the next bounded request. Preserve the [path writer's](../lib/ostore.c)
record, range and strictly increasing block checks. Exercise boot and
RAM snapshots too.

Commit 1,025 blocks in one Space and across Spaces, including discards.
Then run the 3 GiB editor save on a 2 GiB guest with the previous revision
pinned and a small writer making progress. Revisit evicted blocks, publish
once, verify both views and recover the reader's pages after close and
flush. Repeat with abandonment, writer death and cuts during unrelated
and publishing flushes. On a full device identify the failing root,
preserve the old revision and allow cleanup.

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

Try local growth, an owed flush and bounded reclamation. Reuse the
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
     Split verification from installation, protect the participating
     Spaces across pauses and let unrelated commits and flushes finish.
   - **[7d. Remove the transaction block ceiling](#7d-remove-the-transaction-block-ceiling).**
     Replace the fixed refusal with resource bounds and run the 3 GiB
     editor save on a 2 GiB guest.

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
