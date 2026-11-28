# The store, version 3: objects as hash trees

Garden reads versions 3, 4 and 5 and writes version 5. Steps 0–2, the limits
increase, and steps 3a–3c are implemented. The core can delete objects and reclaim their trees.
Cells create and open objects through an owner. A commit gives a new
object its persistent lifetime, and `sv` reclaims it if its last
capability goes first or it is still new at the next boot. [Store format](store.md) · [Ownership and birth tests](../tests/owner.c)

Step 3c retires cell-created objects in the transaction that replaces them.
See the [stored-data contract](store.md) for the version 3 compatibility
rule and the [measurements](measurements/store-3c.md) for its acceptance
runs. Step 4 returns disk pages freed by key-value compaction. Section 12
tracks limits beyond 64 GiB or 16,382 objects.

Sections 1–7 describe the version 3 design against its version 2
baseline. Sections 10–11 record the decisions and implementation changes.

## Goal

The store holds what docs/project.md item 10 and docs/lang.md 3 need:
a hundred thousand cells, each with a table of its own and objects
beside it, most of them a few pages and a few of them very large, on a
device of any size. Version 2 holds 256 spaces and 4,096 blocks on
16 GiB, writes its whole table at every flush, and gives every
revision a 2 MiB extent, so that a table of a few pages holds 4 MiB
of the drive, and up to 14 by the fold's rule: six extents a revision
and one more for its parent.

What the store has to do:

1. Objects of one page to terabytes, a million of them, each costing
   about its pages.
2. Mapped, not read and written: loaded on demand, evicted, the dirt
   found by `sv`.
3. A commit atomic over any set of objects, at the cost of what
   changed.
4. A hash that names an object's state and checks it by the page: the
   hypercell's revision vector (docs/hypercell.md 2) and a fetch by
   hash need it. Version 3 stores the top hash in the object record.
5. A committed state pinned for a reader while the writer goes on, and
   an object cloned without copying it.
6. One owner an object, so that deleting an owner deletes what it
   owns; names in a hierarchy above that (docs/lang.md 3).
7. Part of a person's data on this machine: an object known and not
   here.
8. Storage as the bound: free space known cheaply, room reserved
   before a transaction begins.
9. A bad page found, named and never served; the store's own records
   surviving one.
10. `sv`'s rules (AGENTS.md 2.6): fixed memory, bounded loops, nothing
    a cell stored parsed.

## Scope

- **In:** the format of the device; objects, their records and their
  trees; free space; clones; the commit and the flush on them;
  deleting an object and what it owns; a model test of all of it on
  the Mac.
- **Out:** names, which are tables above `sv` and the language's
  (docs/lang.md 3); loading on demand and evicting from RAM, which is
  docs/project.md item 10's and needs nothing of the format; dropping
  an object's local copy and fetching by hash, which the format can
  say and no step here does; deduplication; a second device.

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

A **page** is 4,096 bytes. The device is pages numbered from 0. A
**place** is a page number of 64 bits (decision 6); 0 is no place,
which page 0 being a superblock makes safe. An **extent** is 512 pages
whose first is a multiple of 512: what a block written whole takes.

| pages | what |
|---|---|
| 0, 1 | superblock A, superblock B |
| 2 to F | the free-space area, first copy (section 5) |
| F + 1 to L − 1 | data pages and nodes, allocated by the bit |
| L to P − 3 | the free-space area, second copy |
| P − 2, P − 1 | the second copies of superblock A and superblock B |

P is the device's size in pages, in the superblock; F and L follow
from it. `sv` uses the whole device it is given, in whole extents, and
refuses a superblock whose size is not the device's: growing a store
is a step of its own. A device is 256 MiB to 64 GiB for now: the
smallest so that the reserve (section 5) leaves most of it to cells,
the largest because the bitmaps of section 5 are arrays sized when the
core is compiled, which costs memory whatever the device is (section
12).

The superblock, 4,096 bytes: the magic `GRDNSTOR`; version 3; the
generation and the identity, as version 2's; P; the root of object 0
(section 4), a pointer with its height and size; the top entry of the
free-space area; the count of free pages, for a check at open; the
first object being deleted; and the hash of the superblock with that
field zero. A and B are written in turn as today, each at the front
and at the device's end (decision 3). Open reads all four, keeps those
that verify and takes the highest generation; a copy that fails while
its twin verifies is reported. When that superblock's free space or
records fail in both their copies, open refuses the store and does not
fall back to an older superblock, as version 2 falls back to its other
table: once a flush has ended, pages only the older state named may
have been used again.

## 3) An object: the hash tree

```mermaid
flowchart TB
  R["the object's record<br/>height, and a pointer to its top node"] --> L3
  L3["level 3 node: 512 children, each 1 GiB"] --> L2
  L2["level 2 node: 512 children, each 2 MiB"] --> L1
  L2 -- "a block written whole" --> W["an extent: 512 pages, page i at slot i<br/>no node stored"]
  L1["level 1 node: 512 children, each a page<br/>its hash is version 2's revision hash"] --> D["data pages, anywhere"]
  L1 -. "a page of zeros" .-> Z["no place"]
```

| level | a node's child covers | the node covers |
|---|---|---|
| 1 | a page, 4 KiB | 2 MiB, a block |
| 2 | a block | 1 GiB |
| 3 | 1 GiB | 512 GiB |
| 4 | 512 GiB | 256 TiB, the persistent half |

- **A node's hash** is SHA-256 of its 512 children's hashes in order,
  16,384 bytes (decision 2). At level 1 that is version 2's revision
  hash, so what is built on it stands: the snapshot mapping,
  `REVISION`, the replicator. The hash says nothing of where anything
  is stored, so moving a page changes no hash.
- **A child that is all zeros** has the zero hash of its level, a
  constant, and no place. Nothing is stored for it: a block a commit
  leaves all zeros has no node.
- **A child with another hash and no place** is known and not on this
  machine. The format can say it; no step of section 9 writes one, and
  a read of one is refused by name. An opened object is local whole
  (docs/lang.md 3), so this is a closed object's state.
- **An object's height**, 1 to 4, is the lowest level that covers its
  size. Its top node's hash, with the height, is its state. Two
  objects of the same bytes and different heights have different top
  hashes; to compare them the lower is raised by hashing it with zero
  hashes, 5 to 8 µs a level, when asked. Nothing stores the raised hash.
  A grow that raises the height writes the new top nodes at once, a
  sparse node a level, so that a record always names a stored tree of
  the lowest height.

**A pointer** is what a parent holds for a child and a record for its
top node: the child's hash; its place; a second place when the child
is one of the store's own records; a form in the place's top four
bits; and for a child that is a node, its check, below.

| form | the child is |
|---|---|
| 0 | a data page, or nothing when the place is 0 |
| 1 | a level 1 node stored sparse, one place a child, one page |
| 2 | a level 1 node stored dense, one place a child, five pages |
| 3 | a node above level 1 stored dense, seven pages |
| 4 | a whole extent, 512 pages; a level 1 child only |
| 5 | a level 1 node of object 0 or 1 stored sparse, two places a child, one page |
| 6 | a node above level 1 stored sparse, one page |

Every node is written twice, in different extents, so a pointer to a
node has two places. A data page of a cell's object has one; a data
page of object 0 or 1 (section 4) has two (decision 3).

**A node on the drive** has no header: its parent says its form and
its level, and the parent's check and hash check it.

- **Dense:** the 512 hashes, then the 512 places of 8 bytes; above
  level 1 then the 512 second places and the 512 checks. One write.
- **Sparse:** one page of entries, each a child's index (2 bytes), six
  zero bytes, its place or two places, above level 1 its check, and
  its hash, sorted by index; a child not listed is zero. 85 entries
  with one place (form 1), 73 with two (form 5), 64 above level 1
  (form 6): a level 1 node's children have one place in a cell's
  object and two in object 0 or 1, so its form says which.
  Its hash is still the hash of the 512 hashes, the zero hash filled
  in.
- A commit writes a node sparse when its children that are not zero
  fit one page, dense otherwise, and whole every time, so nothing
  converts in place.
- **A whole extent** is version 2's whole revision: no node is stored,
  and the page hashes are computed at load, 0.7 ms, and checked
  against the pointer's. A commit writes a block whole when more than
  256 of its pages changed, version 2's rule, and a wholly free extent
  exists; otherwise as pages and a node.

**A node's check** covers what its hash does not. The hash is of the
children's hashes (decision 2) and says nothing of where they are, so
a copy whose places are broken would pass it, and so would a copy left
from before a lost write that names places freed since. A pointer to a
node therefore also holds the first 8 bytes of SHA-256 of the node's
bytes as stored, which its two copies share (decision 16): the
places, and above level 1 the children's checks, are among those
bytes. A copy whose bytes give the check and whose children's hashes
give the hash is the node. A read takes the first copy; one that fails
either is reported and the second read; when both fail the node is
lost, reported, and every block under it fails by name. A pointer to a
data page or a whole extent has no check: its hash covers its bytes.

A data page that fails makes its block unreadable on this machine, by
name: `SYS_E_IO` at a snapshot's map, and a live window's cell ended at
an access that loads the block (docs/project.md item 10). There is no
parent revision to read in its place (decision 3), and no other place
to try, since the node that names it gave its check.

What it costs on the drive:

| case | version 3 | version 2 |
|---|---|---|
| an object of one page, a revision | 12 KiB: the page, a sparse node twice | a 2 MiB extent, 24 KiB written |
| one page changed in a full block, the object one block | 44 KiB: the page, a dense node twice | 24 KiB, and an extent |
| the same in an object of up to 1 GiB | 52 to 100 KiB: a level 2 node twice, sparse or dense | 24 KiB, and an extent |
| the same in an object of 1 TB | about 164 KiB: the levels 2 and 3 nodes dense, the top sparse, each twice | not possible |
| the nodes of 1 TB of blocks written whole | about 55 MB | not possible |

A node adds its hash and its check to a commit that writes it and to a
read of it: 20 KiB of hashing, or 28 KiB for a dense node above level
1, whose check goes on from its hash, 7 to 14 µs at the 2 to 3 GB/s
`sv` hashes at.

## 4) The table of objects

- **Object 0 is the table**: records of 256 bytes, record n at byte
  256 n, sixteen a page. Its root is in the superblock. It is a hash
  tree like any object, so `sv` has one structure and no B+tree
  (decision 11).
- **Object 1 is the index of ids**: a hash table from an id to a
  record's number, its root in record 1. It grows a bucket at a time
  (linear hashing), so no insert rehashes the table. A bucket is one
  page of 127 slots of 32 bytes. The hash is SHA-256 of the store's
  identity and the id, so that ids from another machine cannot be
  chosen to fill one bucket. A full bucket refuses the create with a
  message: at half load that is eight standard deviations out.
- Free records are a list through the records, its head in record 0.
- **Objects 0 and 1 are held in RAM whole**, at most 16,384 records
  (1,024 pages) and 517 buckets for now (section 12); linear hashing
  splits a bucket once the index is a quarter full, so that a bucket
  not yet split, which takes twice the average, is at most half full:
  516 buckets for 16,382 objects (step 2 found a bucket full at 919
  objects when the split came at half the average).
- **Their trees keep every node sparse** (decision 17): of a level 1
  node only children 0 to 72 are used, and of a node above only
  children 0 to 63, so that every node of theirs is one page of form 5
  or 6, at any size. A flush therefore needs no run of free pages
  longer than one and cannot fail for the free space's fragmentation,
  and it writes a page a level above a changed page where a dense node
  is six or seven: 24 KiB for one object's commit at 2,000 objects,
  where dense nodes are 56. Table page q is child q mod 73 of level 1
  node q / 73, and so on up; a tree is of one level up to 1,168
  records, two up to 74,752, three up to 4.78 million, four up to 306
  million. docs/store.md has the rule.

A record:

| field | contents |
|---|---|
| id | 128 bits, never zero, assigned by `sv`, as today |
| flags | in use; synced, as today; being deleted |
| size | in pages, at most 2^36 |
| generation | the transaction that last changed the object |
| height, top | its tree: 1 to 4, and a pointer |
| owner | the owning object's record, or none |
| first, next, previous | the first object it owns, and its neighbours among its owner's, so that deleting an owner finds what it owns without reading the table |
| relative | the next object of its family, a ring (section 6) |
| progress | while it is being deleted, how far (section 7) |
| the rest | zero |

The boot space is found by its fixed id, as today.

## 5) Free space

One bit a page, 1 for in use, and no count on the drive (decision 4).

- **In RAM whole**, read and checked at open: 32 MiB a TiB of drive,
  512 KiB for 16 GiB. Beside it a count of free pages an extent, made
  at open, so that a wholly free extent and a partly used one are
  found without a scan.
- **On the drive it is not an object** (decision 12). Each page of the
  bitmap has two fixed **homes**, and a new version goes to the home
  that does not hold the current one: version 2's two table slots, a
  page at a time. Above the bitmap's pages is a small tree of hashes
  at fixed places with the same two homes, an entry a child's hash and
  which home holds it, 102 a page; its top entry is in the superblock.
  Every home is written twice, the second copies at the device's end.
  Four fixed pages for each page of bitmap: 128 MiB a TiB, 2 MiB for
  16 GiB.
- **A place released is not reused at once.** It is free at the end of
  the flush that makes its release durable, as a released extent is
  today (`extent_pending`, sv/store.c). Two more bitmaps in RAM say
  which: those released for the next flush, and those released before
  the flush in flight began, 1 MiB together for 16 GiB.
- **A reserve** of one sixty-fourth of the device (decision 7), which
  no cell's operation and no flush takes from: it is a delete's.
- **What the next flush owes is counted** (decision 18). A flush has no
  way to refuse, since what it writes was changed in memory already,
  so its pages are left free when the change is let in. The core counts
  the pages the next flush takes at the most: two for each page of
  objects 0 and 1 changed since the last flush began, and two for each
  node above one. A cell's operation that changes a record, a create, a
  clone, a grow or a transaction's begin, is refused with `SYS_E_FULL`
  unless the free pages cover the reserve, the operation's own pages,
  what is owed, and what the operation may add to that: 28 pages for a
  create, 32 for a clone, 8 for a grow, 4 n + 4 for a transaction of n
  blocks beside up to 573 pages per block. So a flush finds its pages
  above the reserve, and since the reserve is more than an extent, a
  free page outside any one extent for each second copy. The count is
  what the flush takes but for a page that turns out unchanged and the
  levels a small tree does not have, 8 pages at the most
  (lib/ostore.c, "What the next flush owes"). A delete goes into the
  reserve, down to a floor that keeps the flush's pages and the extent
  its second copies need (section 13, decision 27).
- **Room is taken when a transaction begins**, for the blocks it may
  write: each block's pages and its node's first copy in their run,
  checked as a count, and four pairs of seven-page ranges for the two
  copies of a node at each level, taken, the two of a pair in
  different extents. A count of free pages does not promise seven
  consecutive ones, and a transaction cannot stop halfway. What no
  node used is free again at the transaction's end, never written.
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
  This replaces version 2's `store_tx_room` and its transaction opened
  by the first write.

Where pages go:

- A commit's changed pages of one block are one run, in page order,
  one write, as a delta's are today. The first copy of the block's
  level 1 node is the start of that run, so that an object of a few
  pages loads in one read: a read costs about 90 µs whatever its size
  (docs/measurements/store-plan-reads-and-flush.md).
- Small runs go to partly used extents first, so that wholly free
  extents stay for blocks written whole. With none free, a block that
  changed everywhere is written as pages and a node. There is one kind
  of free space.
- The two copies of a node come from two cursors half the device
  apart.
- **The fold, by run.** Version 2 keeps a block's pages within six
  extents. Version 3 keeps them within eight runs: when a commit would
  make a ninth, the pages of the block's shortest runs are written
  again with the new ones, from memory. A block in eight runs loads in
  about twice the time of one, in sixty-four in seven times (the same
  entry). A block that lies in more, which the fold could not prevent,
  is loaded by asking for every run before reading any.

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

A flush means what it means today (docs/store.md, "Writing"): every
transaction that ended before its begin is durable at its end, one
flush at a time, the drive waited for outside `sv`'s lock
(docs/m3.md 3).

```mermaid
sequenceDiagram
  participant C as cell
  participant S as sv, under its lock
  participant W as the flush's thread, no lock
  participant D as the drive
  C->>S: COMMIT of some objects
  S->>S: room taken for its blocks#59; each dirty block against its shadow, as today
  S->>D: a run a block: its level 1 node, then the changed pages
  S->>D: the node's second copy#59; then each node above, twice
  S->>S: the object's record in memory: its new top#59; replaced places released
  S-->>C: the generation
  S->>S: flush begin: places for the changed pages of objects 0 and 1 and their nodes#59; the changed bitmap pages copied
  W->>D: those pages and nodes, twice#59; the bitmap pages to their other homes, and the hashes above them#59; fsync
  W->>D: the superblock, front and end#59; fsync
  S->>S: flush end: the places released before the begin are free
  S-->>C: SYS_EVENT_COMMITTED
```

- **A crash before the superblock** leaves the older one, whose tree
  and bitmap name nothing that was overwritten: no place is reused
  before the flush that released it has ended, and a bitmap page's
  older home is left alone until the flush after.
- **A transaction writes object by object**, each object's blocks in
  increasing order, so that one path of nodes above level 1 is in
  memory at a time and each of them is written once a transaction.
- **The nodes of a cell's object are written at its commit**
  (decision 9), as a delta's manifest is today. The records and the
  free-space bits are written at the flush, where version 2 writes
  the table.
- **A flush still syncs twice**, which is 98% of its 10 ms on the Mac
  (the same entry): version 3 makes a `COMMIT` with `SYNC` no faster.
  What it saves is the table written whole, 0.2 ms for today's 4,096
  blocks and about 45 ms for a million.
- **In `sv`'s memory:** the level 1 node of each loaded block, as the
  manifest is today, and for a small unit in its sparse form, a page
  where the manifest is 18 KiB (docs/project.md item 10); objects 0
  and 1 whole (section 4); the nodes above level 1 on the path a
  transaction writes. Pools of nodes and of pages of objects 0 and 1,
  the least recently used given up, a changed one kept until its
  flush, come with the step that needs more objects than section 4
  holds.
- **Deleting an object** marks its record and puts it on the
  superblock's list, in one flush. Then `sv` walks its tree a bounded
  number of nodes at a time, between other work: each child no
  relative shares is released, and the record says how far the walk
  has come, so that a restart goes on from there. What it owns is
  deleted the same way, found through the records' links. The record
  is free when the walk ends. 1 TB of blocks written whole is about a
  thousand node reads. Section 13 has the step's shapes: the delete is
  a part of a commit, and an object a capability still names is left
  whole until the capability goes.

## 8) What the rest of the system sees

- **`cell/sys.h`.** Step 3b added the owner to create and open. A cell's
  `COMMIT` takes a publish list and a delete list (section 13). Step 4
  stages whole-block ranges with `SPACE_DISCARD` on a writable Space.
- **`lib/kv.c`** discards free blocks after copying all live roots, keeping
  the meta page in block 0. A durable commit returns the unshared backing
  pages to the object store (docs/kv.md 4).
- **`tools/corrupt.sh`** breaks a page, a node's copy or both and a
  superblock's copy or both, and the tests that expected a block's
  previous value (docs/m2.md 7, acceptance 4; `tests/pages`) expect a
  named failure for a data page and the second copy for a node or a
  superblock: built in step 2.

## 9) Order of work

Changes to stored bytes follow the [compatibility contract](store.md).

| step | what | state |
|---|---|---|
| 0 | measure a block read as scattered reads, and a flush by its steps | done (docs/measurements/store-plan-reads-and-flush.md) |
| 1 | the core and its model test on the Mac, run by every `make`; `sv` unchanged | done (rsms/garden#139) |
| 2 | `sv` on version 3 at what version 2 does; version 2 and its tests removed; docs/store.md version 3's contract | done (docs/measurements/store-v3.md) |
| | the limits step 2 kept, lifted: objects 0 and 1 trees, 16,382 objects for 1,022, a device of 64 GiB for 16 | done (docs/measurements/store-limits.md) |
| 3a | the core: an owner, a birth, a delete and its walk, with the model test; `sv` unchanged | done (section 13) |
| 3b | `sv` and `cell/sys.h`: an object made under an owner, opened through it and born at a commit | done (section 13; docs/measurements/store-owner.md) |
| 3c | `cell/sys.h`: a commit deletes; the rewrite of a root's object and `fork=` delete what they leave | implemented ([measurements](measurements/store-3c.md)) |
| | a move to another owner | A8f keeps the same table owner across a field move |
| 4 | return disk pages after KV compaction | done ([measurements](measurements/store-range-discard.md)) |

- **Step 1** is the superblock, the free-space area, nodes, objects 0
  and 1, create, grow, clone, a block's read, a transaction and a
  flush, behind three functions for the device, and a test that runs
  random operations against a model, cuts the device off after any
  write, opens the store again and compares, as `lib/test/kv_test.c`
  does for the key-value store (decision 8).
- **Step 2** is high blast radius: it changes the contract of
  docs/store.md, which needs Rasmus's word, and every program that
  keeps data runs on it. Its measurements entry,
  docs/measurements/store-v3.md, has a commit of one page into an
  object of one page, a full block and 1 GiB, and as many small
  objects as the core's limit held then, 1,017 beside a cell's heap and
  store, created, committed and opened again, by `tests/objbench`.

- **The limits' step** is high blast radius too: it changes the
  contract where it says what objects 0 and 1 are. It adds no form and
  keeps the version: a store written before it is a store after it.
  Its model test grows the table and the index through the counts at
  which each gains a level, with the cuts and the breaks of the other
  phases, loses a node of theirs in both copies, fills a device to its
  reserve and what its flush is owed, and runs a seed on a device of
  32 GiB and a format of 64 GiB.

With docs/project.md item 10 and not before: holding what a pinned
reader alone reaches, dropping a closed object's local copy, and
fetching by hash.

## 10) Decisions

What else was considered is in parentheses. Decisions 1 to 10 are
Rasmus's, taken on 2026-11-12; 11 to 16 are this plan's; 17 to 21 are
Rasmus's, taken on 2026-11-13 for the step that lifted the limits; 22
to 30 are step 3's, in section 13, and Rasmus's, taken on 2026-11-16.

1. **`sv`'s store ends at objects; names live above it in tables.**
   The merge between machines exists only in the tree store in cells
   (docs/kvt.md), `sv` stays small, and a system built on Garden
   brings its own idea of a file. (A hierarchy of names in `sv`: one
   authority, and no trouble with several cells writing one
   namespace, for `sv` parsing names and a second merge.)
2. **An object is a hash tree shaped like a page table**, a block's
   revision hash unchanged. It gives an object a hash, a range known
   and absent, and a clone by one pointer. (A table keyed by object
   and block with version 2's manifests: closer to the code, no hash
   for an object, and a B+tree in `sv`.)
3. **No parent revision; the store's own records twice, data once.**
   Old versions are for atomicity and copies are for corruption. The
   parent was a second copy of whatever a commit rewrote for as long
   as the block stayed quiet, and what it gave back was one block as
   of an older commit beside others as of the newer. (Keeping it.
   Nodes above level 1 alone twice: a bad level 1 node then loses
   2 MiB. Data twice: half the drive, for an object that asks, later.)
4. **One bit a page, a clone by the root pointer, sharing found among
   relatives by position.** No count is kept on the drive, and an
   object with no relative pays nothing. (Counts on the drive, as
   Btrfs keeps: sharing anywhere, for a table every commit to a shared
   object updates. A count an extent and a cleaner. No clones.)
5. **No deduplication.** Clones share; an object that never changes
   can be stored once through a table above `sv` from its hash to its
   id, the binary cache's shape (docs/blobs.md). (An index from hash to
   place: about 10 GB a TiB by the page, 20 MB by the block, and the
   counts of decision 4.)
6. **A place is 64 bits.** (32: a node above level 1 five pages for
   six, and a device of at most 16 TiB.)
7. **A reserve of a sixty-fourth of the device**, so that a delete
   never fails for room.
8. **A model test on the Mac, run by every `make`, built first.** The
   store guards every byte a person keeps and its failures are not
   reachable from a few apps, the reason docs/kv.md decision 10 gives
   for the key-value store's.
9. **A cell's object's nodes are written at its commit.** (At the
   flush: an object committed ten times between two flushes writes
   them once, and `sv` holds changed nodes until then.)
10. **Version 3 refuses version 2**, with a message; no converter,
    since nothing is released.
11. **The table of objects is an object, and ids are found through a
    hash table in another.** (A copy-on-write B+tree keyed by object
    and block. `lib/kv.c`: it reuses a page only after a compaction
    that copies every root with nothing open, and `sv`'s table is
    written by every commit of every cell.)
12. **The free-space bitmap at fixed places, two homes a page.** As an
    object, writing it would take pages from itself and freeing its
    old pages would dirty more of it. (An object, with a loop until it
    settles, as LMDB and Btrfs have. A log of allocations, as ZFS
    has.)
13. **A clone is one object and owns nothing.**
14. **Eight runs a block**, by the measurement of step 0.
15. **An object's hash is its top node's with its height**, raised
    when two are compared.
16. **A pointer to a node holds a check of the node's bytes as
    stored**, the first 8 bytes of their SHA-256, beside the content
    hash, as ZFS's block pointer holds a checksum: a copy is good or
    bad when read, and a node above level 1 is seven pages where it
    was six. (The two copies judged against each other: a node read
    twice and a place followed where they differ, a place on a free
    page refused, a page that failed tried at the place the second
    copy names. Step 1 built that, and each of twelve rounds of review
    found another case of it. It could piece together a node whose two
    copies were each broken in a different entry, which the check gives
    up.)

17. **Objects 0 and 1 keep every node one sparse page, by where
    their pages lie.** No new form, a flush that needs single pages
    only, and half the bytes a flush or fewer. (Dense nodes as any
    object's, with a seventh form for a level 1 node of two places a
    child: their pages at their natural offsets, and a flush that
    needs runs of six and seven pages at two places, which a count of
    free pages does not promise.)
18. **What the next flush owes is counted, page by page as records
    change, and an operation it could not cover is refused**, so that
    the reserve is a sixty-fourth and a flush never takes from it:
    4 MiB held back on the smallest device. (A reserve of at least the
    largest flush and an extent, 3,649 pages: one constant and one
    compare an operation, and 14 MiB held back on the smallest device.
    The limits' step built that; the count is the step after it.)
19. **Objects 0 and 1 stay in RAM whole.** The pools of section 7 wait
    for a store that needs more objects than the core holds: they save
    nothing below that, and bring a record page that fails in the
    middle of a run, a flush forced when a burst outruns the pool, and
    a pointer to a record that dies with its page.
20. **The version stays 3.** The trees of objects 0 and 1 at one node
    are what version 3 had, so every store written before is read as
    it is; an `sv` from before refuses one grown past its 1,022
    objects as one whose superblock does not verify.
21. **A device of at most 64 GiB and at most 16,382 objects, the
    tables static.** Constants, and a debt: section 12. (1 TiB and
    131,070 objects, chosen first, on the designer's word that a
    static table costs nothing until touched. It does: `sv` counts its
    static data as promised memory, and those limits took 228 MiB from
    the cells of a machine of 2 GiB.)

Several cells do not write one namespace: a namespace has one writer,
as the key-value store has one a table (docs/kv.md decision 8), its
handle with WRITE moves and a clone reads (docs/lang.md 3; Rasmus's,
taken on 2026-11-15).

Open: when a closed object's local copy may go and how `sv`
learns that another machine holds it; the wait of about 2 ms when
every run is asked for before it is read
(docs/measurements/store-plan-reads-and-flush.md).

## 11) What step 2 changed

What building `sv` on the core found, against sections 2 to 7:

- **A transaction given a block takes a generation**, changed or not.
  The core took one only when a block changed; a `COMMIT` of blocks a
  cell stored to without changing them then left nothing for the
  flush the commit asks for, and its `SYS_EVENT_COMMITTED` would not
  come (cell/sys.h, `SYS_OP_COMMIT`). Version 2 wrote a revision for
  every dirty block, so its commits always took one.
- **The commit's diff is the core's `changed` bits.** `sv` compares a
  dirty block with its shadow and knows which pages of a small unit
  the host holds (docs/revisions.md 3); `ostore_tx_write` takes a bit
  a page that may differ, hashes only those, and reads no page of
  zeros that has none, a block written whole writing its pages of
  zeros from zeros.
- **A node and the pages after it in one read** is a read of up to
  eight pages from the node's first copy, by measurement: two reads
  took 256 µs a load under `sv`'s lock, eight pages 70 and 32 pages 74
  to 77, for objects of one page loaded in a scattered order
  (docs/measurements/store-v3.md). In the order a commit wrote them
  the guest's readahead brings the next pages in either way. The read
  ends at the first page the bitmap says is free: a page never written
  is in no cache, and its read waited behind a flush's `fsync`, under
  `sv`'s lock.
- **The free-space area is read in one read at open**, its front copy
  whole, 262 pages at 16 GiB; an item a read took 131 reads.
- **A heap's block 0 is counted by its node** before a cell starts
  (`ostore_block_pages`), as version 2 counted it by its delta's head.
- **The RAM snapshot reads each block for its node** before writing
  it, since a write is against the node as read; version 2 wrote it
  whole with no manifest.
- **The index splits at a quarter load**: split at
  half, a bucket not yet split held twice the average and filled at
  919 objects in `tests/objbench`, against the eight standard
  deviations section 4 asks for.
- **The core's small copies and compares are the compiler's builtins**,
  and hashes are compared a word at a time: `sv` is built with
  `-fno-builtin`, and a word copied or a hash compared was a call to a
  byte loop, a commit of whole blocks 10 to 15% slower than version 2's
  and a block's load from the drive slower too, where it is four times
  faster now (docs/measurements/store-v3.md).
- **`sv` uses of a device what the core's bitmap holds**, its first
  16 GiB then and its first 64 GiB since the limits' step, and the
  `Makefile` and `garden` make 16 GiB images, where version 2 took
  16 GiB and an extent of metadata.
- **Not built**: a small unit's level 1 node in its sparse form
  (section 7); every unit's node is 20 KiB in `sv`'s memory, as the
  manifest was 18. Reading the pages of objects 0 and 1 at open was a
  read a page then; it is a read a run of consecutive places since the
  limits' step, which leaves 563 reads and 77 ms with every record in
  use (docs/measurements/store-limits.md).

## 12) Debt: memory paid for the limits, not for the store

Taken on knowingly on 2026-11-13 (decision 21), so that the step that
lifted the limits could be constants. It is to be paid back before
Garden runs on a drive of more than 64 GiB or holds more than 16,382
objects, and it is cheaper paid sooner: every Garden pays it now.

**What is owed.** The core's tables are static arrays sized for the
largest device and the most records (lib/ostore.h), and `sv` counts
its static data as memory promised to it, touched or not
(sv/room.c, `room_own`). So the limits cost memory that cells cannot
have, whatever the store is:

| | per unit of the limit | at 64 GiB and 16,384 records | what a store of 16 GiB with a few objects uses |
|---|---|---|---|
| the device's tables | 129 KiB a GiB | 8.1 MiB | 2.0 MiB |
| the records' tables | 809 bytes a record | 12.6 MiB | a few pages |
| buffers that do not grow | | 3.0 MiB | 3.0 MiB |
| together | | 23.7 MiB, where it was 6.0 | 5 MiB |

`sv`'s static data is 17.7 MiB larger than before the step, and a
machine of 2 GiB starts 17 cells fewer of 1,781
(docs/measurements/store-limits.md). At 1 TiB and 131,072 records the
tables were 234 MiB, which is why the limits are not those. The same
entry has two more costs of holding it all in tables of the largest
size: a store of two objects opens in 6.7 ms where it took 4.1, the
tables being in more places of `sv`'s memory, and a store with every
record in use opens in 77 ms, every record page read.

Three things make it so. The file systems people run large drives on
do not do the first and the third: XFS, Btrfs and ZFS keep free extents
in trees and load what they allocate from, and ext4 keeps the same bit
a block on the drive and reads a group's bitmap when it allocates
there.

1. **All of the bitmap in memory, always**, so that an allocation is
   a scan of memory with no read under `sv`'s lock.
2. **Four bits a page where one is the map**: the bitmap, two more for
   the pages released and not yet free (section 5), and the flush's
   copy of the bitmap's changed pages, in a buffer sized for all of
   them. The same for the records: a copy for the flush as large as
   objects 0 and 1.
3. **Paid for the limit and not for the device**, because the arrays
   are static.

**What else it costs.** A drive of more than 64 GiB is used up to
64 GiB, and its superblock says 64 GiB: raising the limit afterwards
does not give it the rest, since growing a store is not built
(section 2). A store can hold 16,382 objects. The 3b walk returns
records for abandoned new objects. Deleting a committed object from a
cell needs 3c. The block cache now varies with machine RAM. The device
bitmap and record tables in `lib/ostore.h` still have fixed limits.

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
4. **Pools of record pages** (section 7, decision 19), for more
   objects than memory should hold records of.

## 13) Step 3: an owner, a birth and a deletion

Status: the step's note, written before any code, and brought in line
with the core and `sv` where building 3a and 3b found a reason, each
said where it is. 3a, 3b and 3c are built. Decisions 22 to 31,
at the section's end, are Rasmus's, taken on 2026-11-16, 22 to 30 as
the note proposed them and 31 after 3b's review; the rest follows from
them.

Step 3b addressed two of the original problems. Opening a space now
requires a capability to its owner. Only the registered replicator can
open one by id alone. An interrupted start can leave a new root object
only until its last handle drops or the store reopens. [Space ABI](../cell/sys.h)

Step 3c addressed three more cases. Rewriting a version 4 root retires
the superseded object and returns its record and pages through the
walk. A temporary heap or store fork retires at its last close or at
recovery, so repeated boots can use the same original. The first rewrite
of an unmarked version 3 allocation retains the allocation. A8f uses
the same delete list for a field's replacement child.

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

### The names above it

The names are the language's, built beside this step: a namespace is a
key-value table in one object with one writer (docs/lang.md 3;
rsms/garden#207), and a cell spawned by a name has a table of its own
(rsms/garden#209). `sv` parses none of it (decision 1). To `sv` a table
is an object that owns others, and an arrow below is "owns":

```mermaid
flowchart TB
  P["a started program, by its label"] -. "sv derives the id" .-> H["its heap#59; no owner"]
  P -. "sv derives the id" .-> S["its default store, the table#59; no owner"]
  S --> R["a root's object (A8b)"]
  S --> T["the table of a cell it spawned by a name (A8g)"]
  T --> R2["that cell's roots' objects"]
  T --> T2["the tables of the cells that one spawned by a name"]
  S --> O["a field's object (obj T), named by its document"]
  R -. "field holds id" .-> O
```

### `cell/sys.h`

3b shipped the create, open and inspector rows below. The second list
in the commit row is the 3c ABI.

| | before step 3 | with step 3 |
|---|---|---|
| `SYS_OP_SPACE_CREATE` | a = blocks, b = flags, c = IPA of the id `sv` fills | d = a handle of the owner, a space, with WRITE. The object is new. `SYS_E_INVALID` for no handle or one that is no space's, `SYS_E_RIGHTS` without WRITE |
| `SYS_OP_SPACE_OPEN` | a, b = the id; READ and WRITE, to any cell | a = a handle of the owner, b, c = the id. The new handle has the owner handle's rights. `SYS_E_INVALID` when no object has the id and when its owner is another, one answer for both, so that an id tells nothing. a = 0 is the replicator's alone, by today's rules (docs/kvr.md 2) |
| `SYS_OP_COMMIT` | a = IPA of the handles, b = their count, 1 to 64 | b = 0 to 64; c = IPA of the handles to delete, d = their count, 0 to `SYS_TX_DELETES_MAX`, 16; b + d at least 1 |
| `struct sys_inspect_space` | `reserved[2]` | `owner[2]`, the owner's id or zero; `flags` gains `SYS_SPACE_NEW` 0x2 and `SYS_SPACE_DELETING` 0x4, which a create refuses; `flags` 32 bits and `index`, the space's number, in the other 32; a listing passes a record given back and pages by the last record's index, as the cells' does |

Step 3c also exposes `SYS_SPACE_DELETABLE` for a space with recorded cell
provenance. Unmarked pre-3c objects keep their allocations on rewrite.
The commit semantics follow.

- Each is a handle with WRITE (`SYS_E_RIGHTS`) of an object that has an
  owner (`SYS_E_INVALID`: what `sv` made, a heap, a default store, a
  table, is `sv`'s to delete), not among the commit's other handles and
  not twice (`SYS_E_INVALID`). Both lists are checked before anything
  is written, as today.
- Under one hold of `sv`'s lock: the blocks are written as today, each
  new object among the handles is born, each object of the second list
  is marked and its handle dropped as `CAP_DROP` drops one. A flush
  begins under that lock, so no flush has one of these without the
  others.
- A new object among the handles is born only when its owner exists by
  then, born already or new among the same handles, owners first; else
  `SYS_E_INVALID` before anything is written, as for an object being
  deleted (decision 31). 3c, whose deletes are commits, says what a
  commit of an object another commit deleted is.
- A commit that only deletes, or only gives birth, is followed by a
  flush and its `SYS_EVENT_COMMITTED`, as one that wrote a block is.
- `SYS_E_FULL` for the transaction is as today, and nothing is deleted
  then. The deletes need room only above the floor (decision 27). On a
  device of 2 GiB or more it is always there: a flush being written
  and the one after it owe at most 6,272 pages between them, twice the
  largest flush, and the reserve is 8,192 pages or more. On a smaller
  device, when the room is not there `sv` waits for one flush's end
  before the commit begins, as a commit with `SYNC` waits after it,
  and answers `SYS_E_FULL` when it is still not there.
- Deleting makes no room for the same commit's blocks. A store full to
  its reserve is emptied by a commit that only deletes.

Two cells write one object only when both hold its owner with WRITE,
which cells of one binary do through the binary's heap. A second binary
is given a handle: a clone, which reads (docs/mailbox.md 5).

### On the drive

The record's fields that were zero, and one more than section 4 lists:

| field | contents |
|---|---|
| flags | bit 2: being deleted; bit 3: new; bit 4: on the dying list |
| owner | the owner's record, 0 for none and for a record being deleted |
| first | the first record it owns, 0 for none |
| next, previous | its neighbours among its owner's; in a free record, `next` is the next free one |
| progress | of a record being deleted: the blocks let go of so far |
| dying, at offset 152 | the next record of the dying list, 0 at its end |

- **The dying list** is the records that are new or being deleted, each
  on it once, through `dying`. The superblock's `deleting` is its
  first. A record born since is on it still; the walk takes it off in
  passing, so a birth changes one record. Bit 4 says a record is on the
  list, which a delete of one born and not yet passed has to know: the
  note had no such bit, and the list's last record has no `dying` to
  tell by.
- A new record is in the index and among its owner's, as a live one is.
- A record being deleted is in neither: its id finds nothing, so the id
  can be made again at once. What it owns stays linked under it until
  shed.
- A free record has flags 0 and every field zero but `next`. Record 0's
  `free` is the first, and a create takes a free record before a fresh
  one. The index gives a slot back and merges no bucket.
- Record 0's `used` is the records in use, those being deleted among
  them: the index's entries and they. So a delete changes no page for
  the head, and the index still splits by `used`, a little early.
- An open checks, beside what it checks today: the dying list is a
  chain that ends and holds every new and every deleting record; every
  owner is a record in use that lists what names it, both ways; no
  chain of owners comes back to itself; the free list holds every
  record below `count` that is not in use; no two slots of the index
  hold one id, which no create makes and of which a find would take
  the first (3a; docs/store.md says it with 3b).

### The core

```
ostore_create(s, id, pages, flags, owner)   owner 0 for none, and flags may say new
ostore_born(s, rec)                         new no longer
ostore_delete(s, rec)                       being deleted: off the index and its owner's list, on the dying list
ostore_step(s)                              one bounded piece of the walk: it did something, could do nothing, or has no room
ostore_host_held(dev, rec)                  the embedder's: a capability names it
```

`ostore_stats` counts the records on the dying list. A step says
whether it did something, not whether more is left, which it cannot
know without the whole list: the embedder steps until as many steps as
look through the list did nothing. A step that came to a record and
found no room above the floor says full, so that the embedder waits for
a flush's end and takes that for nothing else.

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

A delete is 28 as the note counted it, by other pages: of the owner's
and the one before it among the owner's it changes one, and it changes
record 1's, which holds the index's top and so changes at the next
flush whenever a bucket did. A birth is admitted against the floor as a
delete is, on its own count: it comes after its transaction's end,
under the same hold of the lock.

- **The floor.** A cell's other operations leave the reserve and what
  is owed free (decision 18). A delete and a step leave a floor and
  what is owed: 513 pages, an extent and a page, which is what puts a
  flush's second copies in another extent than its first. Between the
  reserve and the floor the smallest device has 511 pages.
- **Relatives.** A record being deleted stays in its family's ring
  until it is free. Asked by a relative's commit whether it still has a
  place at a position (section 6), it has nothing that lies wholly
  below its `progress`, and everything else as before. Until it is
  free it is one of the family's 16, held or not, so a clone at the
  limit is refused until the walk has freed it, two steps at the least
  after its delete (lib/ostore.h, `ostore_clone`). Whether the clone's
  caller then waits for the walk, steps it or answers full is 3c's to
  decide, with `fork=`, whose fork is deleted as it is made (decision
  28).
- **`ostore_verify`** holds the bitmap to what is reached, a record
  being deleted reaching only what lies at or after its `progress`.

### The walk

`ostore_step` looks at up to 16 records of the dying list from where it
last stopped, a place it keeps in memory, and does one thing to the
first that is born since, or that no capability names:

1. A record born since: off the list, held or not.
2. A new record: marked as a delete marks it.
3. A record being deleted that owns something: the first it owns is
   shed, marked and put on the list, whether a capability names that
   one or not.
4. One whose tree is not yet let go of: from `progress` on, in block
   order, each block's pages and node, then each node above once its
   last block is past, each let go of unless a relative has it at that
   position. A child that is zeros, or that a relative has whole, is
   passed in one move whatever it covers, with the children of zeros
   after it. Until 8 nodes were read, the object's and its relatives'
   together, or 64 positions passed. A child of zeros is passed from
   wherever the walk stands in it: no step of the core leaves a
   `progress` inside one, but the open takes any `progress` within the
   tree, which it cannot hold to more without reading the tree, so the
   walk goes on from any it is given and never reads as a node what is
   none (3a).
5. One with nothing left: out of its family's ring, off the list, free.

- A step moves one position at the least and finishes the one in
  hand, so it reads 8 nodes and what one position takes: the object's
  four on its path, and each relative's path once for each level the
  position is asked at, since no relative's node is kept from one
  question to the next. A debt: 3c measures it against a family of 16.
- A node that cannot be read, both its copies, is reported as any read
  reports it. Its own pages are let go of and the walk passes it: what
  it named stays in use, lost with it.
- An object the walk has let go of in part is read and written no
  more: the core refuses its record.

- A step is admitted against the floor as a delete is. One that is not
  waits for a flush's end.
- What a step lets go of is free at the end of the next flush to begin,
  and that flush makes `progress` durable with it. After a crash the
  walk goes on from the `progress` the drive has, and the bitmap the
  drive has holds what lies at or after it.
- `sv` runs a step when the last capability of a record on the list
  goes, and up to 64 after each flush's end, each under a hold of its
  lock of its own. A step that changed a record asks for a flush as a
  commit does, so a long walk goes on flush by flush with no cell
  running.
- 16, 8 and 64 are numbers to start from. A read is 70 to 90 µs
  (docs/measurements/store-v3.md and
  store-plan-reads-and-flush.md), so 8 are about 0.6 ms of one hold by
  those numbers; a step is not measured, and 3c measures it and sets
  them.

```mermaid
sequenceDiagram
  participant C as cell
  participant S as sv, under its lock
  participant W as the flush's thread, no lock
  C->>S: SPACE_CREATE under the table
  S->>S: a record: new, in the index, among the table's, on the dying list
  C->>S: COMMIT of the table and the new object, deleting the old one
  S->>S: room for the delete above the floor, or one flush waited for
  S->>S: the transaction's blocks, as today
  S->>S: the new object born#59; the old one off the index and the table's list, on the dying list, its handle dropped
  S-->>C: the generation
  W->>W: a flush: the records and the bitmap, then the superblock, whose list begins with the old object
  S-->>C: SYS_EVENT_COMMITTED
  S->>S: steps: what it owns shed, its nodes let go of from progress on, its record free
  W->>W: the next flush: the places let go of are free at its end
```

### What `sv` does

- **What `sv` makes has the owner `sv` gives it.** A started program's
  heap and default store, and the boot space: none, as today. A named
  spawn's table: its spawner's store, the default store of a started
  spawner or the table of a named one, which 3b set, landing after
  rsms/garden#209; under `fork=` the store whose id the table's is
  chained from, not the fork. None of these is ever new: a table is born
  as it is made, and the start's check of the store's room counts its
  create as one under an owner (`ostore_room`'s count of those). No cell
  deletes one.
- **Held** is `sv` having an object for the space: a capability in a
  cell's table or in a message in transit (docs/mailbox.md 2).
- **A watcher holds.** The replicator's watch of a store is a
  capability. When only the watch remains, `sv` discards a dead cell's
  uncommitted writes. The committed space survives. The scan skips a space
  whose inspection says new or being deleted. Step 3c must close the
  watch when a committed space is being deleted (decision 31).
- **A person reads it**: `garden spaces` shows each object's owner and
  whether it is new or being deleted, and `sv`'s store line at a run's
  end counts the records on the dying list.

Where building 3b changed the note:

- **The inspection's index.** A record the walk frees leaves a hole in
  the numbers `sv` names spaces by, which a listing that started each
  page at the start plus the count would read wrong. `struct
  sys_inspect_space` carries the space's number, in 32 bits that
  `flags` gave up, and a page starts past the last record's index, as
  the cells' does; a page holds at most 512 records, whose numbers `sv`
  keeps for the walk of the object table.
- **The walk at the open.** Decision 24's "the store's next open ends
  it" is a walk run to its end at the open, before any cell holds a
  capability, so that nothing is held and each step does something
  until the list is empty: a new record left by a run that ended is
  found by no id before any cell runs, and every born record is passed.
  A line says what it did and how long its steps took. Its length is the
  list's; 3b's records have trees of zeros, let go of in one step each,
  and 3c measures it with trees to let go of (below).
- **The drop of a new space's last capability ends it at once.**
  Decision 24's other half, "the drop of its last capability ends it",
  is not a step: a step starts where the walk stands and looks at 16
  records, so behind 16 held ones the dropped space stayed new and was
  found by its id, and could even be born. `sv` marks it as the walk
  would (`ostore_delete`, admitted against the floor; a step when there
  is no room), so its id finds nothing from the drop on; the rest of
  its deletion is the walk's. 3b's review found the gap.
- **Decision 30's development start** makes a new object for a root
  whose object is not on this machine, as the decision says: an object
  made before objects had owners, a fork's original's or another
  Garden's, which no open through the table finds, is dropped as one of
  another form is (lang/croot.c, `g_obj_peek_root`); without a
  development start the start ends. 3b's review found the code ended it
  in both.
- **A birth's generation.** A commit that writes no block and gives
  birth returns the generation of the flush to come, which makes the
  births durable (`store_flush_target`), not the current one, which a
  flush may have taken already: the cell's rule, durable once a
  COMMITTED at or past the result arrives, then holds. 3b's review
  found it.
- **A birth's room.** A birth after a transaction cannot be refused:
  the transaction's end leaves the reserve free, and the reserve is
  more than the floor by more than what the births of 64 spaces can
  add to what is owed, so `sv` ends with a message where it would be. A
  commit that writes no block has no transaction to stand on: on a
  device under 2 GiB filled to the floor its births can be refused,
  and then those that had room are born and the commit is `SYS_E_FULL`,
  which a flush's end cures; one named again is born once.
- **A clone has no WRITE**, so `tests/revision`, whose writer opened its
  default store again by its id each round, makes a store of its own
  under the default store, which it opens again through it.
- **A born space under a new owner.** Rule 3 sheds what a new owner owns
  when the owner is let go of, born or not, as the diagram's `live -->
  deleting` has it, so a cell that made P, then C under P, and committed
  C alone would lose C once P's last capability went, its commits having
  returned a generation. The review of 3b found it, and Rasmus took
  decision 31: a commit refuses a new space whose owner is new and not
  among its handles, or being deleted, with `SYS_E_INVALID` before
  anything is written (sv/space.c, `commit_owners`). It refuses a space
  being deleted too, which a cell holds in 3b only when it was shed so,
  still new, once its owner's deletion reached it. A commit's births go
  owners first, so that a commit refused as full part way has born no
  space under one that is not. So in 3b a born space is never deleted,
  and the replicator, which watches born spaces alone, never sees one
  being deleted: closing its watch of one is 3c's.

### In three changes

**3a, the core.** Built. `lib/ostore.c`, `lib/ostore.h` and
`lib/test/ostore_test.c`. At this step only the model test exercised
owners, births, deletes and the walk. The supervisor still refused to
open a store containing those records. Step 3b removed that restriction.

- **Observable:** every `make` runs the model test, whose model gained
  owners, births, deletes and a set of held records: random operations
  with steps between them, the device cut after any write and writes
  lost. An object the walk may have reached is held to nothing until
  the walk has run out, and then to being gone. Directed: a clone
  deleted while its original commits the same blocks, in four orders;
  an owner of 1,000 deleted, the held among them passed over and then
  let go of; a device filled to its reserve and emptied by deletes,
  its free pages a fresh store's again but for the records' own; a
  delete refused at the floor and not before; the walk a step and a
  flush at a time, so that every state of the list is on the drive
  once, and opened again part way; a node lost under the walk; a
  `progress` inside zeros, which no step leaves, walked out; a step
  held to its bounds, by its reads where a relative commits the block
  that ends at the clone's `progress`, and by its moves; each record an
  operation changes beside its own on a table page of its own; records
  forged, one rule of the open's broken in each. Every flush holds
  every page of the records and the index that no operation marked to
  what the last flush that took it left, and the seeds' records lie one
  a table page, so that a mark an operation leaves out shows.
- **Measured:** `sv`'s static data is 48 bytes more, 132,762,824
  against 132,762,776 at main's 7b363710: the store's 32 and two counts
  of `ostore_stats`, which `sv` keeps for a transaction's line; its
  "cells" line and `tests/hello` are as before: the step adds no table
  sized for a limit (section 12).

**3b, an owner and a birth.** Built. High blast radius. `sv/space.c`,
`sv/store.c`, `sv/main.c`, `sv/inspect.c`, `cell/sys.h`, the runtime's
`cell_space_create` and `cell_space_open`, `lang/croot.c`,
`apps/replicator.c`, `apps/gateway.c`, `garden spaces`, and every test
that makes or opens a space. docs/store.md gained the record's fields
and the lists. The core gained a count in `ostore_room`, of the
creates it asks about that are under an owner, which the model test
checks as it checks those that are not; the table's count in
`ostore_stats`, which the inspector goes by, came with 3a.

- **Builds:** the create's owner and the open's; a new object born at
  its first commit, after the transaction under the same hold of the
  lock; the step's driver: a new space ended when its last capability
  goes and a step for one being deleted (`space_unheld`), up to 64 after each flush's
  end, each under a hold of its own, until as many in a row as look
  through the list did nothing (sv/main.c, `walk`), and the walk run to
  its end at the open, before any cell (above, "Where building 3b
  changed the note"). `sv` takes a space's number for its record's: the
  inspector goes by the table's count and passes a record that is free,
  and `sv`'s store line at a run's end counts the births, the steps and
  the dying list; `sv`'s open no longer refuses what 3a's `sv` did not
  run (`store_runnable`, removed). A named spawn's table is made under its spawner's
  store and born as it is made (rsms/garden#209 landed first). A root's
  object is made under the cell's table and opened through it.
  `tests/race`'s writer is a cell it spawns, which holds the binary's
  heap as the race does and opens the space through it;
  `tests/revision` sends `tests/revreader` a clone. A test that made a
  space, dropped its handle and opened it by its id again commits it
  first (`tests/evict`).
- **Observable:** `tests/owner`, new, in C: an object made under its
  store, opened through it and not through its heap; one made and
  dropped, found by no id at once; one left new at the end of the
  first boot, walked away at the next open; one committed, there at
  the next boot; one under a new space, refused a commit without its
  owner and born with it (decision 31), opened through its owner at the
  next boot; a second binary, a copy of `tests/owner` under another
  name, that knows the id and holds no owner, refused through its
  store, its heap, a space of its own and by the id alone, its READ
  clone reading and refused a commit. `garden spaces` shows the owner,
  new and being deleted, and passes the records given back. Three
  development starts of `tests.chain` leave the store's count of
  objects where it was. Every recipe of AGENTS.md 4 that keeps data ran
  on a fresh store image.
- **Measured** (docs/measurements/store-owner.md): `tests/objbench`,
  whose creates link under the default store, writes the same bytes in
  every commit, 12,288, 45,056 and 102,400 for its three single-page
  commits, in the same times within the spread, and its 16,380 births
  are passed by the walk in as many steps over the run's flushes; the
  open of 16,382 objects and a first read by id are as before;
  `tests/hello` did not move; a start of `tests.chain` that makes its
  object commits the same bytes in the same time; `sv`'s static data is
  2,072 bytes more.
- **Debt.** `ostore_host_held` walks `sv`'s object table, 1,024 objects,
  for each record a step looks at that is not born: a space's object by
  its number is a table of its own, when the object table grows. The
  walk at the open is as long as the list, which 3b's trees of zeros
  keep short; 3c measures it with trees to let go of. The walk's pace is
  a step at each drop of a listed space's last capability and 64 after
  each flush's end: a cell that makes and drops spaces faster leaves
  records on the list, charged to no share, until the walk catches up,
  and another cell's create or start may meet `SYS_E_FULL` for the
  records meanwhile, where before 3b the same loop kept them for good:
  3b's review had one cell's loop of 6,000 a second refuse another's
  create 2.4 s in, the walk giving back about 1,150 records a second.

**3c, the delete.** Implemented. Changes the commit ABI in `cell/sys.h`.

- **Builds:** the commit's second list and `sv`'s wait for room; the
  runtime's commit with deletes; the old object of a rewritten root,
  and of a root a development start dropped, deleted by the commit
  that names the new one; `fork=` (decision 28); the replicator closing
  its watch of a store being deleted, and a pull or a serve of one
  ending, where 3b's opens of it by id expect to find it, and how a
  watcher learns of a deletion, which in 3b is only its next list of the
  spaces.
- **Observable:** `tests/owner` deletes: an object gone at the next
  boot and its pages free two flushes later, by `sv`'s store line; an
  owner deleted with what it owns; one deleted while a second handle
  maps it, read until that handle is dropped. `tests.chain` and then
  `tests.chainwide` leave one object, not two. Twenty boots with
  `fork=` on one store image. The check of step 2's review, `vzrun`
  killed and the image verified on the Mac, with a walk in flight.
- **Measured**, in an entry of its own: a delete to its free pages
  back, of an object of one page, of 1 GiB written whole and of 1 GiB
  written as pages; a step's time under `sv`'s lock; `tests/stall`'s
  round trips beside a walk; an open with 1,000 records on the list.
- **Updates:** the root rewrite behavior in docs/lang.md and docs/store.md
  and the `fork=` recipe in docs/running.md. The sixteenth boot on the
  same store must succeed.

### What waits, each for its caller

- **A move to another owner**: decision 29.
- **Deleting a named spawn's table.** Its spawner holds no handle of
  it and its id is `sv`'s to derive, so it is an op that names the
  word, with the program that first lets go of a name
  (rsms/garden#209, "Left for later").
- **Deleting a started program's heap and store**: a person's act,
  through init, with the tool that first offers it.
- **One capability with WRITE an object.** An open gives WRITE to
  whoever holds the owner with WRITE, each time it is asked, and `sv`
  gives one heap to every cell of a binary. For G programs with
  persistent roots, `SYS_BINARY_ONE_WRITER` already prevents a second
  start while another non-replicator holds WRITE on the default store.
  General exclusive WRITE on each object remains a separate question.
  [Persistent roots](lang.md#persistent-roots)
- **An object made smaller**, and the index's buckets merged.

### Decisions

They go on from section 10's, and are Rasmus's, taken on 2026-11-16.
What else was considered is in parentheses, the least code said where
it is not the choice.

22. **An object a cell makes has an owner, named at its create by a
    handle with WRITE; only `sv` makes one without.** (An owner left
    out: once its handle is dropped, nobody but the replicator could
    open such an object again.)
23. **An object is opened through a handle of its owner and gets that
    handle's rights.** The id still names it; the owner's handle is
    the authority. (By id alone, as today, the least code: any cell
    that learns or derives an id writes the object. Capabilities kept
    by name in a table of `sv`'s: decision 1 taken the other way.)
24. **An object exists from the first commit that names it.** Before
    that it is new, and the drop of its last capability, or the
    store's next open, ends it. (From its create, as today, the least
    code, with no flag and no birth: a start that ends before its
    first commit, and every development start that drops a root, then
    leaves a record that only its table's deletion gives back, one of
    the 16,382 each.)
25. **A delete is a part of a commit.** (An op of its own that acts at
    once, the least ABI: a rewrite then deletes after its commit, and
    a crash between the two leaves the old object owned and unnamed;
    in the other order an entry names an object that is gone.)
26. **A delete goes down through what is owned, by the dying list and
    no recursion, and leaves whole whatever a capability still names
    until the capability goes**, as a file unlinked while it is open.
    (Refusing a delete while anything under it is held: a walk up the
    owners from each of up to 1,024 held objects at every delete, and
    a limit on the depth to bound it. Taking the capabilities away:
    `sv` removing one cell's windows in another cell's op.)
27. **A delete and a step take from the reserve, down to a floor of
    513 pages, and a commit deletes at most 16**: 28 pages each at
    the most, 448 of the 511 the smallest device has there. This is
    what decision 18 left to step 3. (The whole reserve: a flush loses
    the free page outside one extent that its second copies need. A
    delete refused as full: decision 7.)
28. **A fork that `fork=` makes is deleted as it is made**, and lives
    while its cell holds it: it is the run's, gone at the cell's end
    or at the next open, and the sixteenth boot with `fork=` no longer
    ends `sv`. (Deleted by `sv` at the run's end: a run that is killed
    leaves its forks.)
29. **A8f keeps the table as store owner.** Moving `draft.cover` to
    `saved.cover` under the same table changes the field that holds the
    id. One commit publishes both documents. The child's owner record
    stays the same. [Language ownership design](lang-a8f.md)

30. **3b kept version 3.** Objects created before 3b have no recorded
    owner. A program can open an owned object through its table. A
    pre-3b object lacking that relationship reports `its object is not
    on this machine`; a development start can create a new one.

    Step 3c reads version 3 and writes version 4. A 3b allocation already
    has an owner and opens through it. Version 3 did not record who
    created it, so its first rewrite retains the original allocation.
31. **A commit gives birth to a new object only when its owner exists
    by then: born already, or new and born by the same commit.** Else
    the commit is `SYS_E_INVALID` before anything is written, and so is
    one naming a new object whose owner is being deleted, or an object
    being deleted, which 3b's review found the first becomes. Taken on
    2026-11-16, after 3b's review. (Rule 3 as it stood: an object born
    under an owner that is never born goes with that owner, its commits
    having returned a generation and nothing telling the cell.)
