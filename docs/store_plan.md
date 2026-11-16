# The store, version 3: objects as hash trees

Status: plan. Steps 1 and 2 of section 9 and the step after them are
built: the core, `lib/ostore.c`, with its model test; `sv` on it,
`sv/store.c` embedding the core; and the first limits lifted, the table
of objects a tree. Version 2 is gone, and [docs/store.md](store.md) is
version 3's contract. Section 10 lists the decisions and says which are
Rasmus's and which are this plan's own, which a step that finds a
reason changes here, in its pull request; section 11 says what step 2
changed of the mechanism and why; section 12 is a debt the limits' step
took on, and the way out of it.

This file is a plan, in the tree while version 3 is being built: each
step lifts what it ships into the permanent documents, and the last
step removes the file.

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
   hash need it, and a space has none today.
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
  blocks beside the 573 n of its blocks. So a flush finds its pages
  above the reserve, and since the reserve is more than an extent, a
  free page outside any one extent for each second copy. The count is
  what the flush takes but for a page that turns out unchanged and the
  levels a small tree does not have, 8 pages at the most
  (lib/ostore.c, "What the next flush owes"). Step 3 has to say what a
  delete, which may go into the reserve, leaves for the flush that
  writes its record.
- **Room is taken when a transaction begins**, for the blocks it may
  write: each block's pages and its node's first copy in their run,
  checked as a count, and four pairs of seven-page ranges for the two
  copies of a node at each level, taken, the two of a pair in
  different extents. A count of free pages does not promise seven
  consecutive ones, and a transaction cannot stop halfway. What no
  node used is free again at the transaction's end, never written.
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
  thousand node reads.

## 8) What the rest of the system sees

- **`cell/sys.h`** does not change before step 3, which adds an owner
  to the create, a delete and a move of an object to another owner,
  with the program that first needs them.
- **`lib/kv.c`** does not change its pages. Its dead pages are live
  bytes to `sv`, and a compaction does not zero the blocks it frees
  (docs/kv.md 4), so a table holds on the drive every page it ever
  wrote until step 4: the compaction zeroes what it frees, which the
  store does not keep, or an op discards a range if zeroing measures
  too slow.
- **`tools/corrupt.sh`** breaks a page, a node's copy or both and a
  superblock's copy or both, and the tests that expected a block's
  previous value (docs/m2.md 7, acceptance 4; `tests/pages`) expect a
  named failure for a data page and the second copy for a node or a
  superblock: built in step 2.

## 9) Order of work

Nothing is released, so a step may change the format again.

| step | what | state |
|---|---|---|
| 0 | measure a block read as scattered reads, and a flush by its steps | done (docs/measurements/store-plan-reads-and-flush.md) |
| 1 | the core and its model test on the Mac, run by every `make`; `sv` unchanged | done (rsms/garden#139) |
| 2 | `sv` on version 3 at what version 2 does; version 2 and its tests removed; docs/store.md version 3's contract | done (docs/measurements/store-v3.md) |
| | the limits step 2 kept, lifted: objects 0 and 1 trees, 16,382 objects for 1,022, a device of 64 GiB for 16 | done (docs/measurements/store-limits.md) |
| 3 | delete, the owner, a move, in `cell/sys.h`, with the names layer of docs/lang.md 3 | not started |
| 4 | the key-value library gives pages back | not started |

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
Rasmus's, taken on 2026-11-13 for the step that lifted the limits.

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
   id, the image cache's shape (docs/blobs.md). (An index from hash to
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
(section 2). A store cannot hold more than 16,382 objects, and nothing
deletes one until step 3.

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
