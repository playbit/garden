# Object store design and scaling limits

The [stored-data contract](store.md) defines every disk field, supported
version and upgrade rule. The current supervisor reads v3 through v5.
A fresh store starts at v4. Creating a private child requires v5.
This note covers implementation choices, recovery and the remaining
work to scale beyond 64 GiB or 16,382 user objects.

## 1) The layers

```mermaid
flowchart TB
  subgraph above["above sv: cells"]
    N["names: a namespace is a table<br/>name to object id"]
    K["lib/kv, lib/kvt: a table in one object"]
    F["a file: a named object, replaced by a commit that moves the name"]
    G["a guest system's disk: one raw object"]
  end
  subgraph sv["sv: the store"]
    O["objects: an id, a size, one owner,<br/>a hash tree of pages#59; create, delete, clone, commit"]
    P["pages: the device, the free-space bits,<br/>the superblocks"]
  end
  N --> O
  K --> O
  F --> O
  G --> O
  O --> P
```

`sv`'s store ends at objects (decision 1). It parses no name and reads
nothing a cell stored. An object is what `cell/sys.h` calls a space;
the ABI's word does not change. The key-value library stays a library
in the cell over one object, its pages as docs/store.md has them.

## 2) The device

The supervisor opens one page-addressed device. The superblock records
the size chosen at format time. Devices above the implementation limit
use only their first 64 GiB. Raising that limit alone cannot grow an
existing store. [Physical layout](store.md#the-device)

## 3) An object: the hash tree

A node has 512 children. A level-1 node describes a block's 512 data
pages. Its content hash depends on child hashes in order, independently
of placement. The top node and its height identify the object's state.
A zero subtree needs no pages. A pointer also checks the bytes and
places of the stored node. Metadata has two copies in different extents,
user data one. Damage to data is reported at read. [Hashes and node formats](store.md#objects)

## 4) The table of objects

Object 0 stores fixed-size records. Object 1 indexes 128-bit IDs by
linear hashing. Their sparse nodes and data pages are duplicated.
Allocation counters, ownership, clone families and the deletion cursor
are part of recovery. [Object records](store.md#object-0-the-records) · [ID index](store.md#object-1-the-index-of-ids)

## 5) Free space

One bit per device page records allocation. Released pages become free
only at the end of the first flush that began after release. Separate
in-memory sets track releases before and during the current flush.
Updates to the bitmap write the alternate home at both ends of the
device. [Bitmap format](store.md#free-space)

Admission reserves space for the operation, changed metadata owed to
the next flush and a reserve of 1/64 of the device. A page count alone
cannot guarantee consecutive ranges for nodes. A transaction obtains
the required ranges before writing and returns unused ones at its end.

If the dirty blocks do not fit, the supervisor checks them against
their committed page hashes with their write windows closed. For the
retry it counts the changed blocks in transaction order. Each nonzero
block reserves its data and level-1 node. Every distinct ancestor takes
one pair of ranges. The preceding block in the same object tells which
ancestors were already counted. A cleared block has a zero level-1
pointer, so when its path was counted it needs no more ranges. Each
affected object's record counts once towards the next flush. The
reservation takes no credit for pages the flush will free. An entirely
unchanged dirty set still submits one block and advances the generation.

A block's changed pages and first node copy form a run. Small runs prefer
partly used extents. A commit folds short runs together to limit a block
to eight where possible. [Write and fold](revisions.md#3-the-commit) ·
[Read-cost measurements](measurements/store-plan-reads-and-flush.md)

## 6) Clones

A clone copies the root pointer and nothing else. Whether a page or a
node a commit replaces is still in use is answered by looking at the
same position in the object's relatives (decision 4): in this tree a
node sits where its offset puts it, so two objects share a node only
at the same position.

- **A family** is an object and every object cloned from a member of
  it, a ring through the records, at most 16; a 17th clone is refused.
- **At a commit**, an object with no relative releases what it
  replaces. With relatives, each is asked whether the child at the
  same position still has the same place, top down: if a relative has
  the same top node the commit releases nothing, and if it shares a
  level 2 child nothing under that child is released.
- **A clone owns nothing** (decision 13). `sv` cannot find the ids in
  a clone's data. Whoever knows where they are clones what the
  original owned and writes the new ids: the names layer for a table,
  the language's runtime for a record with `obj` fields.
- **A reader's pinned state** needs nothing on the drive today: the
  pinned content is in the block pool until its last window goes
  (docs/snapshots.md). When a pinned block may leave RAM
  (docs/project.md item 10), a pin becomes a relative that exists only
  in RAM: what it alone reaches is held back from reuse, and a crash
  ends every pin.
- What this gives up: sharing a range at another offset or between
  unrelated objects. Unrelated objects of the same bytes are stored
  twice (decision 5).

## 7) Transactions, the flush and deleting

A commit writes data and tree nodes to free pages and changes the
object record's top pointer. A flush publishes all transactions that
finished before it began. The two device syncs order the new records
before the superblock and the superblock before page reuse. Section 13
describes how ownership changes and retirement join the transaction.
[Write contract](store.md#writing) · [Flush concurrency](m3.md#3-the-tick-and-the-flush)

## 8) What the rest of the system sees

Cells map, grow and commit spaces. A snapshot reader pins its committed
revision. Compaction can stage ranges for discard so the next commit
releases their backing while existing snapshots stay valid.
[Space operations](m2.md#5-operations) · [Snapshot rules](snapshots.md) ·
[Range discard](measurements/store-range-discard.md)

## 10) Decisions cited by implementations

- Decisions 1–5 and 13. Names and merge policy live above the store.
  Clones share by position within a family. Unrelated equal pages are
  stored independently. Two metadata copies provide corruption recovery.
  There is no fallback to an older data revision.
- Decisions 6–10. Page places are 64-bit. Deletes can use the reserve.
  The host model exercises power cuts and corruption. A user object's
  nodes are written at commit. V2 is refused at open.
- Decisions 11–18. Records and their ID index are separate objects with
  sparse nodes. The free-space bitmap has fixed homes. The fold target
  is eight runs. A pointer carries an eight-byte check of its stored node
  alongside its content hash. Metadata changes are charged at admission.
- Decisions 19–21. The current core holds the records and index in RAM
  and bounds device and table size. Larger tables introduced within v3
  remain readable subject to the reader's capacity. [Compatibility](store.md)

## 12) Debt: memory paid for the limits, not for the store

The core holds a full device bitmap, pending-release maps, the records
and index, and flush buffers sized to their limits. The supervisor
counts those static tables against RAM available to cells. At the
64 GiB / 16,384-record limit the tables and fixed buffers measured
23.7 MiB. A sparse 16 GiB store needed about 5 MiB of their contents.
The store can reclaim records and backing pages. Growing an existing
device remains open. [Memory and open-cost breakdown](measurements/store-limits.md)

**The way out**, none of which changes the format: the bitmap is on the
drive as pages hashed one by one under a tree, and the records as
trees of pages.

1. **The tables sized when the store is opened**, from the device and
   from the records there are, mapped by `sv` then and grown with the
   records, and counted by sv/room.c as what they are. A limit then
   costs nothing, the device's can be the format's, and this debt is
   paid. It is the first to do.
2. **One bit a page**: the released pages as lists or by the bitmap's
   page, and the flush's copies bounded, with a flush that outruns
   them written in parts or under the lock.
3. **Bitmap pages read when an extent is allocated from**, for drives
   whose bitmap is too much to hold: 32 MiB a TiB. It needs the free
   pages an extent counted without the bitmap, which the format does
   not store.
4. **Pools of record pages** (decision 19), for more
   objects than memory should hold records of.

## 13) Step 3: an owner, a birth and a deletion

**The rule.**

1. An object a cell makes has an owner, another object, named at its
   create.
2. It exists from the first commit that names it to the commit that
   deletes it; that commit names its owner too unless the owner exists
   already (decision 31).
3. Deleting an object deletes what it owns.
4. A capability keeps an object whole: one that is new or being deleted
   is let go of when no capability names it any more.

```mermaid
stateDiagram-v2
  [*] --> new: SPACE_CREATE under an owner
  new --> live: a commit names it
  new --> deleting: no capability names it, the store is opened, or its owner is let go of
  live --> deleting: a commit deletes it, or its owner is let go of
  deleting --> [*]: no capability names it#59; what it owns shed, its tree let go of, its record free
```

An object's ID identifies it within the store. A cell opens a child
through its owner, with rights derived from the owner handle. The
registered replicator can open eligible objects by ID. Private objects
are excluded. Init can use its System capability to acquire a heap or
default store by label. [Opening spaces](m2.md#5-operations)

A commit may both publish and retire objects. Admission verifies that
a new object's owner is already born or is born by the same commit.
Deleting an owner detaches it from lookup. Existing capabilities,
including those in messages, keep held objects intact. A bounded walk
sheds children and frees the tree when the last hold goes. Whole-tree
recursion would put the cost of deleting a large owner under one
supervisor lock.

### Admission and recovery

What each may add to what the next flush is owed (section 5):

| | pages of object 0 it may change | of object 1 | owed, at most |
|---|---|---|---|
| a create under an owner | record 0's, the record's, the owner's, the owner's former first's | the bucket, two of a split | 36, where it is 28 without an owner |
| a birth | the record's | | 8 |
| a delete | the record's, record 1's, the owner's or that of the one before it among the owner's, that of the one after it | its bucket | 28 |
| a step that marks a new record, or sheds an owned one | as a delete | its bucket | 28 |
| a step that takes a born record off the list | the record's, the one before it on the list | | 12 |
| a step that lets go of nodes | the record's | | 8 |
| a step that frees the record | the record's, record 0's, the one before it in its family's ring, the one before it on the list | | 20 |

A birth, delete or reclamation step leaves the next flush's debt plus
a floor of 513 free pages. This leaves room for second copies outside
the extent holding the first. Ordinary operations also leave the larger
reserve. A commit retires at most 16 objects (decision 27).

The walk examines up to 16 records per step. It finishes its current
position when it reaches eight node reads or 64 visited positions. It
skips zero subtrees and places a relative still shares. A partially
reclaimed object stays in the family ring until its record can be freed.
An unreadable node is reported. Pages reachable only through that
unreadable node remain allocated. The flush that persists the cursor
also makes its released pages reusable. A crash resumes from that pair.
[Store core and bounds](../lib/ostore.h) · [Reclamation measurements](measurements/store-3c.md)

`sv` steps on last close of a listed object and after flush. Each step
takes its own lock hold. Lookup and inspection must tolerate holes in
the record numbers. When a producer abandons objects faster than
reclamation, a subsequent allocation can encounter a full table until
the walk catches up. [Owner tests](../tests/owner.c)

### Ownership decisions and compatibility

- Decisions 22–26 and 31. The creating cell supplies a writable owner.
  Birth and retirement are transactional. An uncommitted object is
  reclaimed on last close or recovery. The death of an owner reaches
  its children, subject to outstanding holds.
- Decision 28. A development `fork=` is marked for retirement at
  creation and stays usable while held.
- Decision 29. `moveobj` between fields of one table keeps the table as
  store owner. One commit publishes the field changes. [Owned fields](lang-a8f.md)
- Decision 30. A v3 record can lack the owner or retirement marker
  written by newer code. A first rewrite retains an unmarked allocation.
  Special lookup rules preserve old named tables. [Store compatibility](store.md) · [Named spawns](mailbox.md#6-spawn-and-the-cell-object)

### What waits, each for its caller

Cross-owner moves, deleting a named worker's table, a user command to
retire an app's heap and store, shrinking an object and merging index
buckets need callers. G already refuses a second writer on a persistent
program's default store. General exclusive WRITE on each object remains
open. Evicting a closed object's local copy needs evidence that another
machine holds it. [Persistent memory milestone](project.md#6-milestones-after-m0)
