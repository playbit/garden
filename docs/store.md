# The store on disk, format version 7

This is the compatibility contract for `_build/store.img` and for any block
device Bedrock keeps a store on. AGENTS.md's rule that superseded unreleased
shapes are deleted stops at this file: once a person has kept data in a
store, a change to anything below gets a new format version and a written
way to read the old one. `lib/ostore.c` writes everything here but the
heap header, which the cell runtime writes, the key-value store's pages,
which `lib/kv.c` writes, the binary cache's entries, which `apps/init.c`
writes, the boot space's slots, which `apps/init.c` writes and Bedrock
reads and counts the attempts of, the source graph's entries, which
`lang/graph.c` writes, and a program's persistent roots, their entries,
schemas and objects, which the code `lang/croot.c` emits into the
program writes with `lib/schema.c`.

Version 7 replaced versions 3 to 6, whose stores only Garden's author
had kept, on 2026-12-09, with no converter, as version 3 replaced
version 2: a superblock of another version is refused at open with a
message naming the image and its version, and deleting the image, which
wipes the store, has the next boot format a new one. Version 7 puts the
free-space area at the end of a volume whose size is a power of two, so
that the volume grows on a device larger than it (below, "The device").
Its records and nodes are version 6's, every flag bit of a record
included. The older versions are in this file's history.

A Bedrock binary carries a 16-byte trailer: ASCII `GRDNSV01`, then the
lowest and highest store versions it reads as four-byte little-endian
integers, 7 and 7. Saved root hashes include the trailer. A saved root
whose Bedrock binary cannot read version 7, as every one from before it, is
refused before it runs.

All integers are little-endian. Sizes are bytes unless the name says
otherwise. A hash is SHA-256, 32 bytes. A **page** is 4,096 bytes. A
**block** is 512 pages of an object, 2 MiB, from a multiple of 512.

## The device

The device is pages numbered from 0. A **place** is a page number in the
low 60 bits of 64, with a **form** in the top four (below); a place of 0
is no place. An **extent** is 512 pages of the device from a multiple of
512.

The store is a **volume** of the device's first P pages: P is a power of
two from 65,536 pages (256 MiB) to 2^35 (128 TiB), the most the
free-space area's bitmap and three levels of hash pages above it cover
(below, "Free space"), and the device's
largest volume is the largest such P within it. A volume **grows** by
doubling where the device holds the larger one (below, "Writing"). Bedrock
formats a new store with a volume of 8 GiB, or the device's largest
when that is smaller. [Bedrock](../bedrock/store.c) admits each request
against free pages after outstanding promises and the next flush's
debt. Ordinary requests leave P/64 pages free. Publication metadata
and reclamation leave 513 instead. The request must cover new credits,
placements and metadata debt. A pair also needs two contiguous runs
in distinct extents, which can fail on a [mostly free volume](measurements/atomic-commit-studies.md#volume-growth-and-the-editor).

On a page or placement refusal Bedrock retries after a pending flush
and, for cell requests, bounded reclamation when useful. If the request
still fails, it can double once between flushes, outside a transaction,
then retry. Existing reservations survive. RAM, record, bucket and
family limits do not trigger growth.

Bedrock's tables use about half a byte per volume page, or 1 MiB at
8 GiB, 8 MiB at 64 GiB and 130 MiB at 1 TiB.
The Makefile and `garden` create images of 1 TiB, sparse: the Mac's disk
holds what Bedrock has written, and the volume grows to 1 TiB.

| pages | what |
|---|---|
| 0 | superblock A |
| 1 | superblock B |
| 2 to P − 3 − 4 I | pages given out by the bit: data pages, nodes, the pages of objects 0 and 1 |
| P − 2 − 4 I to P − 3 − 2 I | the free-space area, first copy |
| P − 2 − 2 I to P − 3 | the free-space area, second copy |
| P − 2 | superblock A, second copy |
| P − 1 | superblock B, second copy |

I is the count of the free-space area's **items**, which follows from P
(below): 3 for 256 MiB, 65 for 8 GiB, 519 for 64 GiB.

## The superblock

| offset | size | field | contents |
|---|---|---|---|
| 0 | 8 | magic | the bytes `GRDNSTOR`, which is the integer `0x524F54534E445247` |
| 8 | 8 | version | 7 |
| 16 | 8 | generation | the store's generation: greater than the previous flush's whenever anything changed, at least 1 |
| 24 | 16 | identity | 16 random bytes that name this store among stores, drawn when it was formatted and never changed, never zero |
| 40 | 8 | pages | P, the volume's size in pages |
| 48 | 56 | objects | a pointer (below) to object 0's top node |
| 104 | 8 | objects_height | object 0's height, 1 to 4: the lowest that holds objects_size table pages (below) |
| 112 | 8 | objects_size | object 0's table pages, 1 and up |
| 120 | 32 | free_hash | the hash of the free-space area's top item |
| 152 | 8 | free_home | 0 or 1: the home that holds that item's current version |
| 160 | 8 | free_pages | the bits that are 0 in the bitmap this superblock names |
| 168 | 8 | deleting | the first record of the dying list (below), 0 when it is empty |
| 176 | 32 | hash | the hash of this superblock's 4,096 bytes with these 32 zero |
| 208 | 3,888 | | zero |

A superblock **verifies** when its magic and version are these, its hash
matches, `pages` is the volume's and every field is in its range. A and
B are written in turn: a flush writes the one that is not current, at
its page at the front and at its page at the end, so that one of A and
B is always whole and each has a second copy. The flush after the volume
grew writes both (below, "Writing").

## Free space

One bit a page of the volume: 1 for in use. Bit p is bit p mod 64 of
the 64-bit word p / 64 of the **bitmap**, which is cut into pages of
32,768 bits. The pages that hold superblocks and the free-space area's
two copies are always in use.

The area's **items** are the bitmap's pages, B of them, P / 32,768, then
the pages of a tree of hashes above them: a level of
B / 102 rounded up **hash pages**, then levels of a hundred-and-second
as many, until a level is one page. They are numbered in that order,
item 0 the bitmap's first page and item I − 1 the one top page.

A hash page holds an entry for each of the 102 items of the level below
that it covers, in order, and zeros after:

| offset | size | field | contents |
|---|---|---|---|
| 0 | 32 | hash | the hash of that item's 4,096 bytes |
| 32 | 8 | home | 0 or 1: the home that holds that item's current version |

Each item has two **homes**, and each home is written twice: home h of
item i is page P − 2 − 4 I + 2 i + h, and again page P − 2 − 2 I + 2 i +
h. A new
version of an item goes to the home that does not hold its current one,
at both pages. The top item's hash and home are in the superblock.

## Objects

An **object** is an id of 128 bits, never zero, a size in pages from 1
to 2^36, and pages, of which those never written are zeros. Nothing is
stored past its size: every child there is zero. It is what
`cell/sys.h` calls a space.

An object's pages are the leaves of a tree whose every **node** has 512
children. A level-1 node's children are the 512 pages of one block; a
node of level l above 1 has 512 nodes of level l − 1 as children. An
object's **height**, 1 to 4, is the lowest whose one node covers its
size: 512 pages, 2^18, 2^27, 2^36.

### Hashes

A page's hash is the hash of its 4,096 bytes. A node's hash is the hash
of its 512 children's hashes in order, 16,384 bytes. The **zero hash**
of level 0 is the hash of a page of zeros, and of level l the hash of
512 zero hashes of level l − 1. A child whose every page is zero has the
zero hash of its level, and nothing is stored for it.

A level-1 node's hash is its block's **revision hash**. The top node's
hash, with the height, names the object's content.

### A pointer

What a node holds for a child, a record for its object's top node, and
the superblock for object 0's. Where it is held whole it is 56 bytes:

| offset | size | field | contents |
|---|---|---|---|
| 0 | 32 | hash | the child's hash |
| 32 | 8 | place | the child's place, or 0 |
| 40 | 8 | place 2 | its second copy's place, or 0 |
| 48 | 8 | check | for a node, the first 8 bytes of the hash of the node's bytes as stored; else 0 |

The form in a place's top four bits says what lies there:

| form | what | pages |
|---|---|---|
| 0 | a data page | 1 |
| 1 | a level-1 node, sparse, one place a child | 1 |
| 2 | a level-1 node, dense, one place a child | 5 |
| 3 | a node above level 1, dense | 7 |
| 4 | a block written whole | 512, an extent |
| 5 | a level-1 node of object 0 or 1, sparse, two places a child | 1 |
| 6 | a node above level 1, sparse | 1 |

- A pointer with the zero hash of its level has no place and no check.
- A pointer with another hash and no place names a child that is known
  and not on this device. Nothing writes one, and the trees of objects 0
  and 1 never have one: a store whose superblock, record 1 or a node of
  object 0 or 1 points to a child by a hash with no place is refused.
- A node has two places, of one form, in different extents, and a check.
  Its two copies are the same bytes.
- A data page of an object has one place. A page of object 0 or 1 has
  two, in different extents, the same bytes at both. Neither has a
  check.
- A block written whole has one place, the first page of an extent, and
  no check.
- Every place lies among the pages given out by the bit.

### A node as stored

**Dense, level 1** (form 2), 20,480 bytes:

| offset | size | contents |
|---|---|---|
| 0 | 16,384 | the 512 children's hashes, child i's at 32 i |
| 16,384 | 4,096 | the 512 children's places, child i's at 16,384 + 8 i |

**Dense, above level 1** (form 3), 28,672 bytes:

| offset | size | contents |
|---|---|---|
| 0 | 16,384 | the 512 children's hashes |
| 16,384 | 4,096 | their places |
| 20,480 | 4,096 | their second places |
| 24,576 | 4,096 | their checks |

**Sparse** (forms 1, 5 and 6), one page: an entry for each child that is
not zero, in the order of their indices, then zeros to the page's end.
A child without an entry is zero.

| offset | size | field | contents |
|---|---|---|---|
| 0 | 2 | index | the child's, 0 to 511 |
| 2 | 6 | | zero |
| 8 | 8 | place | |
| 16 | 8 | place 2 | forms 5 and 6 only |
| 24 | 8 | check | form 6 only |
| the last 32 | 32 | hash | |

An entry is 48 bytes in form 1, 56 in form 5 and 64 in form 6, so a
sparse node holds at most 85, 73 and 64 children. A node is stored
sparse when its children that are not zero fit, and dense otherwise;
every node of object 0 or 1 is sparse, by where their pages lie (below).

A level-2 node's children are level-1 nodes of form 1 or 2 or blocks
written whole, and in object 0 or 1 level-1 nodes of form 5. A node's
children above that are nodes of form 3 or 6, and in object 0 or 1 of
form 6.

### A block written whole

512 pages in one extent, page i of the block at page i of the extent,
zeros stored as zeros, and no node: its page hashes are computed when it
is read, and their hash is the pointer's.

### The trees of objects 0 and 1

Objects 0 and 1 are the store's own records. Each is a tree as any
object's, its nodes hashed as any node, with two differences. Its pages
have two places each, so its level-1 nodes are of form 5. And it uses
only some of each node's children, so that every node of it is sparse,
one page: of a level-1 node children 0 to 72, and of a node above level
1 children 0 to 63. Every other child is zero.

```mermaid
flowchart TB
  S["the superblock, or record 1:<br/>the top's pointer, the height, the table pages"] --> T
  T["a node above level 1, form 6:<br/>children 0 to 63 used"] --> A
  T --> B["..."]
  A["a level-1 node, form 5:<br/>children 0 to 72 used"] --> P0["table page 0"]
  A --> P1["..."]
  A --> P72["table page 72"]
```

Such an object's pages that hold anything are its **table pages**,
numbered from 0 without the gaps. Table page q is child q mod 73 of
level-1 node q / 73, counted the same way; level-1 node g is child g
mod 64 of level-2 node g / 64; and so on up. As a page of the object,
table page q is page

    (q mod 73) + 512 ((q / 73) mod 64) + 512² ((q / 4,672) mod 64) + 512³ (q / 299,008)

The object's size is its count of table pages, and its height the
lowest whose one top node holds them: 1 up to 73 table pages, 2 up to
4,672, 3 up to 299,008, 4 up to 19,136,512. A child that would hold
only table pages past the size is zero.

A flush that writes such an object therefore never needs two free pages
in a row.

### Object 0: the records

Object 0's table pages hold **records** of 256 bytes, sixteen a page:
record n is at byte 256 (n mod 16) of table page n / 16. Its top node
is what the superblock points to. Bedrock reserves virtual addresses
for the two metadata trees and a flush snapshot. It backs their prefixes as
the record high-water mark grows, in increments of 1,024 records. A create
reuses a free record first. Concurrent creates retain the addresses of every
page captured by a flush. The four-level tree addresses 306,184,192 records.
Record 0 is the head:

| offset | size | field | contents |
|---|---|---|---|
| 0 | 8 | free | the first record of the free list (below), 0 when it is empty |
| 8 | 8 | count | the records in the table, 2 and up; object 0 is count / 16 table pages, rounded up |
| 16 | 8 | used | the records in use: those the index holds and those being deleted |
| 24 | 232 | | zero |

Record n, 2 ≤ n < count, is an object's or free. Records from count on
are zero.

| offset | size | field | contents |
|---|---|---|---|
| 0 | 16 | id | the object's id, never zero |
| 16 | 8 | flags | bit 0: in use; bit 1: synced, which the store keeps as given; bit 2: being deleted; bit 3: new; bit 4: on the dying list; bit 5: created by a cell with explicit retirement authority (version 4); bit 6: private, excluded from general replication (version 5); other bits zero |
| 24 | 8 | size | the object's size in pages, 1 to 2^36 |
| 32 | 8 | generation | the transaction that last changed any of its pages, 0 for none; a clone's is its original's when it was made |
| 40 | 8 | height | 1 to 4: the lowest that covers size |
| 48 | 56 | top | a pointer to its top node: at height 1 a level-1 node or a block written whole, above that a node of form 3 or 6 |
| 104 | 8 | owner | the record of the object that owns it, 0 for none and in a record being deleted |
| 112 | 8 | first | the first record it owns, 0 for none |
| 120 | 8 | next | the next record among its owner's, 0 at their end; in a free record, the next free one |
| 128 | 8 | previous | the one before it among its owner's, 0 for the first |
| 136 | 8 | relative | the next record of its family, or 0 |
| 144 | 8 | progress | of a record being deleted: the blocks of its tree let go of so far, from block 0; 0 otherwise |
| 152 | 8 | dying | the next record of the dying list, 0 at its end and off it |
| 160 | 96 | | zero |

A **free** record has flags 0 and every field zero but `next`; the free
list is record 0's `free` and the `next` of each, and holds every
record below `count` that is not in use. A create takes the first free
record before a record past `count`.

An object may have an **owner**, another object named at creation. A cell
creates a space under an object it holds (`SPACE_CREATE`). A spawned cell's
named table belongs to its spawner's store. When a separate program is
spawned, its heap belongs to its named table or, for an unnamed child, to
its spawner's store. Its default store, when needed, belongs to that heap.
Same-binary workers share the program heap. A development `fork=` applies
to the started cell. Its children's durable spaces follow the original
store identity. A labelled start root, the boot space and RAM snapshots have no owner.
A starter can also pass an ordinary owned Space as the heap or default store.
Existing records retain their ids, contents and owners. Version 3 named
tables created before ownership keep owner zero. They reopen at their
original derived ids when the parent descends from the labelled default
store with its matching table-root key. This exception continues through
named children. Program heaps and program default stores require their
recorded owner. An owner's `first` and its children's
`next` and `previous` form a doubly linked list. Each child appears once,
and the chain of owners is acyclic.

The **dying list** is the superblock's `deleting` and the `dying` of
each record on it, a chain that ends: every record that is new or being
deleted is on it once, with bit 4, and a record born since may be on it
still until the walk passes it.

- A **new** record, bit 3, is an object a cell made that no commit has
  named yet. It is in the index and among its owner's, as one in use
  is. A commit that names it makes it **born**: bit 3 cleared, its owner
  born already or by the same commit, so that no born record is owned by
  a new one. One that nothing holds before, Bedrock's capabilities in a
  cell's table or in a message (docs/mailbox.md 2), or that a store's
  open finds, is deleted.
- A record **being deleted**, bit 2, is in neither the index nor its
  owner's list, its `owner` zero, so its id names nothing and can be made
  again. What it owns stays linked under it until it is shed: marked as
  being deleted and put on the list, one record at a time. Then its tree
  is let go of in block order from `progress`, each page and node
  unless a relative has it at its position, and the record is free. It
  stays in its family's ring until then; asked by a relative's commit,
  it has nothing that lies wholly below its `progress`. It is whole while
  something holds it.

When init first opens a missing heap or store label, its generated root
is NEW and ownerless. The vault's store is also PRIVATE.
Only a successful start given that grant gives
it birth. Closing the last grant or recovering the disk reclaims an unused
root. If the bounded walk leaves an unheld ownerless NEW record at the
derived id, bootstrap and init's label open finish its unlink and acquire
a zeroed root. A live object, including a grant in a queue, still holds
the old record. An ordinary owned NEW space supplied to a start keeps its birth
state. Its holder commits it before spawning a new durable table or
program heap beneath it. A queued grant keeps it live. Once its last
capability closes, its owner can no longer reopen it and descendants
can no longer inherit it, even if its record awaits metadata room for unlink.

A temporary heap or store made by `fork=` is a new, ownerless clone.
Init can also open an empty temporary root with `SYS_SPACE_OPEN_TEMPORARY`.
It has no label and stays NEW even after admission. In both cases the
run can use its handle and commit its contents. Its id cannot be opened.
It stays on the dying list until the last capability closes or recovery
runs. The walk also retires its children.

A cell can submit up to 16 distinct WRITE handles of cell-created objects
for retirement alongside the spaces to publish. Booted init can also
retire existing, unheld label roots it opened with `SYS_SPACE_OPEN_RETIRE`.
Validation precedes changes.
A successful commit unlinks their ids and consumes the submitted handles.
Other open handles keep their mappings until closed. Reclamation can span
later flushes.

```mermaid
flowchart LR
  A[Old table and child] -->|one durable commit| B[New table and child, old id unlinked]
  B -->|last handle closes| C[Walk releases blocks and record]
```

A **family** is an object and the objects cloned from a member of it.
Its members' `relative` fields make one ring, of 2 to 16 records; an
object with no relative has 0. Two objects share a node, a page or a
whole block only when they are of one family and it lies at the same
position in both.

Record 1 is object 1's: its id zero, its flags bit 0 alone, its size
the index's buckets, its height the lowest that holds them as table
pages (above), its generation and every other field zero but `top`, a
pointer to its top node, of form 5 at height 1 and of form 6 above, or
the zero pointer of its height while every bucket is empty.

### Object 1: the index of ids

Object 1's table pages are **buckets**, one a page, 1 and up:

| offset | size | field | contents |
|---|---|---|---|
| 0 | 8 | count | slots in use, 0 to 127, packed from the first |
| 8 | 24 | | zero |
| 32 | 4,064 | slots | 127 of 32 bytes: an id (16), its record's number (8), zero (8); zero past count |

An id's bucket among n: h is the first 8 bytes, as an integer, of the
hash of the store's identity followed by the id; m is the largest power
of two not above n; the bucket is h mod m, or h mod 2 m when h mod m is
below n − m. Every record in use but those being deleted is in the
index once, in that bucket. A record's deletion gives its slot back,
and no bucket is merged, so the buckets go by `used`, which counts the
records being deleted too.

## Reading

1. Read the two front superblock copies and take the volume's size
   from the newest that verifies; when neither does, read the two end
   copies of each size the format takes up to the device's largest, and
   take the size of the newest of them that verifies, the smaller at one
   generation. If every page read is zero, Bedrock formats the device. If
   none verifies, refuse: a copy whose magic is right and whose version
   is not 7 is another version's image, said so by name; anything else
   is corrupt. Then read that volume's four copies, keep those that
   verify, report those that do not but a copy that verifies at a
   smaller size, which the flush that grew the volume had not yet
   replaced, and take the highest generation, the fronts before the
   ends and A before B among equals. The next flush writes the letter
   that was not taken: after a cut between the two fronts of the flush
   that grew the volume, that is the stale front, never the one that
   names this volume.
2. Read the free-space area from the superblock's entry down: each item
   from its current home at the front, or at the end when the front's
   bytes do not hash to the entry's, which is reported. The bitmap must
   have the fixed pages in use and as many zeros as `free_pages`.
3. Read object 0's nodes from its top down and its table pages, then
   object 1's, each from its second place when its first fails,
   reported. A node of theirs may have only the children their trees
   use, and none past the size. Every record, the head, the rings of
   families, the owners' lists, the dying list, the free list and the
   index must be as above.
4. When any item, node or page of steps 2 and 3 fails at both its
   places, or a rule of this file is broken, refuse the store as
   corrupt. An older superblock is not tried in its place: once a flush
   has ended, the pages that only the state before it named may have
   been written again.
5. A node is read from its first place. Its bytes must give the
   pointer's check, decode as its form says, and give the pointer's
   hash from the children's hashes. A copy that fails is reported and
   the second is read; when both fail the node is lost, and every block
   under it cannot be read.
6. A block is read through its level-1 node, every page checked against
   its hash there, or as a whole extent, its 512 pages hashed and their
   hash checked against the pointer's. A page that fails is reported
   and its block cannot be read: there is no older revision to read in
   its place.

Bedrock never repairs a store in place, and formats a device only when
every superblock page it read there is zero.

## Writing

`SPACE_DISCARD` takes a writable Space handle and sorted, disjoint ranges
of whole 2 MiB blocks. Bedrock checks the entire request before
revoking live grants. It records each backed block in the space's working
set and releases any superseded edit and its reservation. Discarded
blocks count toward the Space's transaction limit. A subsequent store
reserves space for the new data. Snapshot
windows continue to read their pinned revision. A commit of another space
leaves the discard pending. The last live holder can abandon it just like
other uncommitted writes. The replicator cannot stage a discard. The disk
uses the existing zero subtree pointer.

Formatting writes the bitmap with the fixed pages in use, object 0 with
its head and record 1, and all four superblock pages at generation 1,
with a fresh identity.

A **transaction** writes, for each block it changed, the pages that
differ from the block as loaded, each to a page that is free, and the
block's level-1 node at two places; or the block whole, to a free
extent. It then writes each node above that changed, at two places, up
to the object's top, and the object's record carries the new top. What
it replaced, a page, a node or a whole block, is **released** unless a
relative of the object still has it at that position. Where a
transaction puts its pages is not part of the format: a reader assumes
nothing of a block's pages but what its node says.

A **flush** makes the transactions and record changes since the last
one durable, in this order: the changed pages of objects 1 and 0 at two
new places each, with every node above one up to the top; the changed
pages of the bitmap and
the hash pages above them, each to the home that does not hold its
current version, at both copies; `fsync`; the superblock that is not
current, at the front and at the end, naming the new generation;
`fsync`. Every transaction that was given a block takes the next
generation, whether or not the block's bytes changed, as a `COMMIT` of
what was dirty does (`cell/sys.h`); a flush of record changes with no
transaction takes the next one itself.

A volume **grows** between flushes and outside a transaction, from P
pages to 2 P: the pages from P up to the new end's area are free at
once, the new end's area and superblock pages are in use, and the old
end's are released. The flush after it writes every item of the
free-space area to the new end, both copies, then, after the first
`fsync`, both superblocks' end copies, `fsync`, the one that is not
current at the front, `fsync`, and the other at the front, `fsync`.
Until a front copy is written the store is the volume before; once
both are, no superblock names the old end, whose pages that flush's
end frees.

A page in use by the superblock on disk is never overwritten. A page
that is released is written again only after the flush that made its
release durable has ended and its last volatile reader has closed.
The durable bitmap excludes the page at that flush even if a reader
remains. After a crash no reader survives and the page is free.
A flush writes the state as it was at one moment, its begin, and Bedrock
goes on while it is written (docs/m3.md 3): a transaction that ends
after the begin is in the flush after it.

## The heap header

The first 64 bytes of block 0 of a space used as a cell's heap are written
by the cell runtime, not by Bedrock:

| offset | size | field | contents |
|---|---|---|---|
| 0 | 8 | magic | the bytes `GRDNHEAP`, which is the integer `0x504145484E445247` |
| 8 | 8 | version | 2 |
| 16 | 8 | used | the next free offset from the heap's base: at least 64, a multiple of 16, at most the space's size |
| 24 | 8 | root | the root record's offset from the base, at least 64 and below used; 0 for none |
| 32 | 32 | | zero |

A block never written reads as zero, so a new heap's header is all zeros
and the first cells on the heap write it. Cells that share a heap write
these words at the same time, so each is written only by compare-and-swap
from the value read: magic, version and root once, from zero, and `used`
only upward. They are first written in the order magic, version, `used`,
root, so a header that cells are still starting on holds the first of
them and zeros after: the next cell to start on the heap writes
whichever of magic, version and `used` are zero. A header that is
anything else, or whose words are not as the table says, is not a heap
of this version, and no cell writes a word of it.

Version 2 fixes the heap base at `0x0000_8000_0000_0000`. Native records
can contain absolute pointers. Use a fresh heap with this layout.

## The key-value store

A space that holds a key-value store (docs/kv.md) is divided into pages of
4,096 bytes, numbered from 0 at the space's start, 512 to a block. Page 0
is the meta page; every other page is a branch, a leaf, part of an
overflow run, or free. A page number is a `uint32_t` offset from the
space's start; nothing in a store is an address. The constants are in
`lib/kv.h`: `KV_BLOCKS_MAX` 256, `KV_KEY_MAX` 511, `KV_INLINE_MAX` 1,024,
`KV_VALUE_MAX` 1,048,576, `KV_ROOTS_MAX` 16.

Free data pages may contain arbitrary bytes. KV compaction submits whole
free blocks for range discard, including blocks freed by older writers.
Block 0 retains its meta page. A discard changes the working bytes to
zeros. A commit naming the space publishes the zeros and the new meta
page in one generation. The flush makes unshared backing pages available
for reuse. The logical block count stays at its high-water mark.
[Writing](#writing)

### The meta page, page 0

| offset | size | field | contents |
|---|---|---|---|
| 0 | 8 | magic | the bytes `GRDNKVST`, which is the integer `0x5453564B4E445247` |
| 8 | 8 | version | 2 |
| 16 | 8 | txn | transactions committed so far, at least 1: a write transaction, a fork, a root set or drop, a compaction each take the next |
| 24 | 4 | frontier | the next page to allocate, 1 to blocks × 512 |
| 28 | 4 | blocks | the store's size in blocks when the meta page was last written, 1 to 256 |
| 32 | 32 | free | one bit per block, bit *b* of the 256 for block *b*: set when the block holds no live page (pages 1 to 511, for block 0). Set only by compaction and for a block the store grew by that holds nothing yet, cleared when the frontier enters the block; never set for the block the frontier is in (`frontier` not a multiple of 512), and a meta page that sets it there is refused |
| 64 | 768 | roots | 16 root entries of 48 bytes |
| 832 | 3,264 | | zero |

A root entry:

| offset | size | field | contents |
|---|---|---|---|
| 0 | 4 | page | the tree's root page, 0 for an empty tree |
| 4 | 4 | flags | bit 0 TREE: the root is a tree of docs/kvt.md and `hash` is its root hash; other bits zero |
| 8 | 8 | txn | the transaction that last committed this root; 0 when the entry is unused |
| 16 | 32 | hash | with TREE, the tree's root hash as its last committer wrote it, zero for an empty tree; else zero |

A new store has `txn` 1, `frontier` 1, `blocks` the space's, a free bit for
every block but 0, root 0 as {0, 0, 1, zero} and every other entry zero. A
meta page of zeros is a new store, since a block never written reads as
zero. The tree's committer writes `flags` and `hash` at every commit; a
fork and a root set copy them with the page, a drop clears them, a
compaction keeps them; a transaction that is not the tree's leaves them as
they were. A meta page at version 1 is refused (docs/snapshots.md 3).

### Tree pages and overflow pages

Every page but the meta page begins with a 16-byte header:

| offset | size | field | contents |
|---|---|---|---|
| 0 | 1 | kind | 1 branch, 2 leaf, 3 the first page of an overflow run |
| 1 | 1 | flags | zero |
| 2 | 2 | count | nodes in a branch or leaf; pages in the run, for an overflow page |
| 4 | 2 | lower | the end of the slot array: 16 + 2 × count; zero for an overflow page |
| 6 | 2 | upper | the start of the node area, nodes packed down from 4,096; zero for an overflow page |
| 8 | 8 | | zero |

A branch or leaf is a slotted page: `count` slots of `uint16_t` at offset
16, each the offset of a node, in key order; the nodes are packed from
the end of the page downward with no gap, each 8-byte aligned and its size
rounded up to 8, so that the bytes of nodes are 4,096 minus `upper` and
the free space is `upper` minus `lower`. A page holds at most 408 nodes,
and a branch or leaf in a tree holds at least one: no page a root reaches
is empty, and an empty tree is root page 0.

A branch node: `key_len` (2), zero (2), `child` (4, a page number), then
the key. The first node of a branch has the empty key, `key_len` 0; every
other node's key is a key its child's subtree held when the node was
written and a lower bound of the subtree since. A lookup takes the last
node whose key is at most the key sought.

A leaf node: `key_len` (2), `flags` (2; bit 0: the value is an overflow
run; other bits zero), `val_len` (4), then the key, then the value inline
(`val_len` at most 1,024) or the `uint32_t` page number of the run's first
page (`val_len` over 1,024, at most 1,048,576).

An overflow run is `count` consecutive pages, never crossing a block,
with the header on the first page, `lower`, `upper` and `flags` zero, and
the value's bytes from offset 16 of the first page on through the following
pages, which have no header; `count` is `val_len` + 16 rounded up to whole
pages.

A key is 1 to 511 bytes, ordered bytewise as unsigned values; only a
branch's first node has the empty key. Every leaf of a tree is at the same
depth. A page is reached by one path from a root;
roots share pages.

## The tree

A root of a key-value store may be a tree (docs/kvt.md), which is a set
of entries of the map above: every integer little-endian but the clock,
which is big-endian so that byte order is clock order. A hash is SHA-256
with the tree's 32-byte key in front of the bytes hashed.

### The leaf

The value of a map entry whose key is `0x00` followed by the user key, 1
to 510 bytes:

| offset | size | field | contents |
|---|---|---|---|
| 0 | 32 | hash | SHA-256 of `hash_key ‖ 0x00 ‖ key_len (2, LE) ‖ key ‖ flags ‖ clock (8, BE) ‖ value` |
| 32 | 1 | flags | bit 0 TOMBSTONE: a deletion, the value empty; other bits zero |
| 33 | 8 | clock | the hybrid logical clock of the transaction that wrote it |
| 41 | | value | 0 to 1,048,535 bytes; none for a tombstone |

### The branch node

A map entry whose key is a level byte, 1 to 32, followed by its chunk
head's user key, or the level byte alone for the level's anchor, the
first chunk's parent; its value 32 bytes: SHA-256 of `hash_key ‖ level ‖
h1 ‖ h2 ‖ …`, the hashes of the chunk's members in key order, a leaf's
from its header, a branch's its value. A node is a chunk head when it is
its level's first or its hash byte 0 is below 256 over the branch factor.

### The meta entry

The value of the map entry with the one-byte key `0x80`, 64 bytes:

| offset | size | field | contents |
|---|---|---|---|
| 0 | 8 | magic | the bytes `GRDNTREE`, which is the integer `0x454552544E445247` |
| 8 | 1 | version | 1 |
| 9 | 1 | flags | zero |
| 10 | 1 | branch_factor | 2 to 128 |
| 11 | 5 | | zero |
| 16 | 8 | replica_id | this tree's, for diagnostics; not hashed |
| 24 | 8 | clock | the tree's clock: of the last committed transaction, big-endian |
| 32 | 32 | hash_key | the key of every hash in the tree, shared by every fork and replica |

The key byte `0x81` is reserved for entries outside the tree. No other
first byte occurs in a tree root.

### The clock

64 bits: the high 48 the physical part, milliseconds since
2026-01-01T00:00:00 UTC, which is 1,767,225,600,000 milliseconds since
1970; the low 16 a counter. A clock whose counter is 65,535 has no
successor. The rules that advance it are docs/kvt.md 2.

## Private records and local blobs

A G program using private records holds its selected archive with one writer.
Programs use their default store unless they consume a Space grant with READ,
WRITE and DUPLICATE through `recordmount` before first use.
In plain KV root 0, a NUL followed by a 32-byte record key is reserved
for an owned private child. The first 24 bytes of its value hold the child's 16-byte
space ID and a signed little-endian 64-bit length. All other KV keys remain
available to the owner. The length selects the local placement.

The KV writes changed pages at its frontier, so the pages that one lookup
visits end up in several 2 MiB blocks. A lookup reads the mapping that the
archive's one writer keeps, whose blocks stay resident until Bedrock evicts
them. Opening a default store would format an empty one, so a program on its
default store looks in a snapshot until it finds or saves its first record.
[What a lookup costs](measurements/default-store-lookup.md)

| Length | Child |
| --- | --- |
| Positive, up to 512 MiB | Flat record. The original on-disk representation stores exactly these logical bytes. For a blob they are the v1 descriptor followed by its payload. |
| Negative | Extent manifest. The magnitude is the logical record length, including the 64-byte prefix. |

A one-block manifest starts with the eight ASCII bytes `GRDNEXT1`. A larger
manifest starts with `GRDNEXT2`. Offset 8 holds the positive logical length
as a little-endian i64, or zero while editing. Offset 16 holds the first
64 logical bytes, the v1 descriptor for a blob. Ordered 16-byte child IDs
start at offset 80 and continue across consecutive 2 MiB blocks of the
same PRIVATE space. Entry *i* covers payload offsets [*i* × 16 MiB,
(*i* + 1) × 16 MiB). A zero ID denotes a hole. Each extent is an eight-block
PRIVATE space owned by the manifest. The manifest has the minimum number
of logical blocks for the record length. Readers check that geometry and
map one ID block at a time. The largest possible manifest indexes nearly
4 PiB of payload, beyond the largest supported volume. A dense 100 GiB blob
uses 6,400 extents and one manifest. Both layouts expose the same descriptor
and Blob ID.

One archive row can also locate a PRIVATE edit directory. Its record key is
ASCII `GRDNDRF1` padded with zeros to 32 bytes. The ordinary 24-byte
form at this key is a regular record. In its 40-byte form the trailing
16 bytes name the directory. The leading 24 bytes preserve any record at
this key and are zero when the key holds only a directory. In either order
an immutable record and a directory can coexist at this key.

The directory occupies one 2 MiB block. Offset 0 holds the eight ASCII
bytes `GRDNJNL1`. At offset 8 are 18 consecutive 16-byte manifest IDs,
for sixteen filesystem writers, the sequential stage and the receiving stream.
Offset 296 holds either eight zero bytes or ASCII `GRDNSEL1`. The latter
introduces sixteen more 16-byte slots starting at offset 304. Each file
handle owns its matching ciphertext slot during a private save. Creating
the first such draft commits the extension tag with its slot. Earlier
directories have a zero-filled tail. An earlier reader can use its original
slots and leaves the extension for a later sweep. A zero slot is empty. Creation commits a new
manifest together with its slot. A checkpoint commits a written extent and
its manifest entry together. Rewrites go through the same owner. Publication
sets the manifest length, installs the immutable index entry and clears the
directory slot in one commit. Directory creation, extent checkpoints and
ordinary retirement queue in commit order. `recordpublish` returns after
local publication. `recordfinish` waits for that generation and its predecessors.

Discard, duplicate seal and boot recovery clear the slot and retire the
manifest. The store's ownership walk reclaims its descendants even when the
unfinished manifest contains unreadable data. On a full disk a deletion-only
commit may leave a stale ID whose owner has retired. Its next writer reuses
the slot. A later record read, stage creation or new edit retries an incomplete
recovery sweep and skips active writers. Reusing a slot consumes
no archive KV pages. The file journal retains its published bodies and historical pins. Public cache records have a separate lifetime.
General tree discovery skips PRIVATE spaces. In a development fork, an
inherited binding whose child belongs to the original archive reports
unavailable. Resealing binds a child owned by the fork. Its children retire
with it.

A pin checks the descriptor. A whole-payload check, at seal, import and
fetch, before a durable retention receipt, reads the manifest and one
payload block at a time through verified snapshots. A public blob read by
its ID is not checked whole again: its receipt says it was. The SHA-256 covers the complete logical
payload, including holes. Range reads split at block and extent
boundaries. The store checks block integrity as it maps each snapshot
and as it loads a block that a cell reads through a [whole-body
mapping](file_system.md#mapping-a-whole-body).

The unencrypted **descriptor v1** is exactly 64 bytes.

| Offset | Size | Value |
| --- | --- | --- |
| 0 | 8 | ASCII `GRDNBLB1`, including the version digit |
| 8 | 8 | Logical payload length, unsigned little-endian |
| 16 | 8 | Creation time, signed little-endian Unix nanoseconds |
| 24 | 8 | Modification time, signed little-endian Unix nanoseconds |
| 32 | 32 | SHA-256 of precisely the raw payload, in digest byte order |

The Blob ID is SHA-256 of these 64 bytes. The local representation can
change independently of this canonical descriptor in a later version.
The empty, three-byte, timestamp-only change and multi-block
[fixtures](../tests/blob-v1.json) give the complete descriptors and IDs.

For a public blob, both descriptor times are zero, so its Blob ID follows
from the payload alone. Original local puts and exports wrote the eight bytes `GRDNSHR1` under
SHA-256 of that tag followed by the descriptor ID. Readers still accept
this local verification mark and its canonical body. New public transfers
seal a private child under SHA-256 of `GRDNCAC1` followed by the Blob ID.
Opening that child and checking its descriptor establishes local presence.
A retirement unlinks its physical Space ID. A stale index address opens
as a miss and the next successful seal replaces it. The manifest owns
its extents. File bodies, private ciphertext and replay data keep their
original records and owners.

A separate immutable origin directory starts at ordinal zero. The record
key is SHA-256 of `GRDNGET1` and the unsigned little-endian 64-bit ordinal.
The value contains that eight-byte tag, the 32-byte Blob ID and 1–1,024
bytes of HTTPS read base. A contiguous prefix records evidence from the
verification of the descriptor and payload at
the same retained read origin. A later verification at another base appends
a `GRDNURL1` value with the same ID and base layout. Replay updates that
ID to the latest verified base. Its original ordinal survives retirement,
origin changes and reboot. Replay links only resident cache bodies into the
eviction list. Opens before Source supplies its first inventory still update
that order.
[Blob constants in G](file_system.md#blob-constants-in-g)

The filesystem requests `SYS_REPORT_DISK_FULL` around one synchronous record
operation. CREATE, GROW, write PREPARE and COMMIT report a disk reservation refusal as
`SYS_E_DISK_FULL` after ordinary growth and admission. Other capacity
failures retain their original codes. A retryable edit retains its dirty
extent, and a refused seal restores its journal slot and KV index.
Retirement commits the unlink synchronously. If admission still fails,
Bedrock advances up to 64 store walk steps and flushes their releases.
It rechecks the original operation after each batch. A scan past held
records can continue in the next batch even when nothing was flushed.
Bedrock stops on success, a full idle scan without a pending flush,
a blocked walk without a pending flush, or 16 batches. Background cleanup
continues independently.

### Public range descriptor v2

The range ID is SHA-256 of a 64-byte descriptor. Bytes 0–7 are ASCII
`GRDNBLB2`, bytes 8–15 are the unsigned little-endian payload length,
bytes 16–31 are zero and bytes 32–63 are SHA-256 of the manifest.
The manifest concatenates the 32-byte SHA-256 digests of successive
2 MiB chunks, in payload order. The final chunk has exactly the remaining
bytes. An empty payload has an empty manifest. The current filesystem
accepts up to 65,536 chunks (128 GiB), bounding its manifest at 2 MiB.

The reader stores each verified object as its exact bytes in a flat
private record keyed by SHA-256 of ASCII `GRDNRNG2` followed by its
32-byte object digest. It needs no empty record. One synchronous record
commit follows the exact-length and digest checks. These records share
immutable chunks across range IDs. They confer no whole-blob presence,
public mark, install pin or provider retention receipt. Once offline verification
has read every chunk, the filesystem records the range ID (32 bytes) under
SHA-256 of ASCII `GRDNALL1` followed by the range ID. A retry can use this
completion record because the verified range objects are immutable and
excluded from cache reclamation. Older stores without this record verify
the range on their first offline install.

### Encrypted retained files (GRDNEBL1)

The private file ID is SHA-256 of a 152-byte encrypted descriptor.
Bytes 0–7 are ASCII `GRDNEBL1`, bytes 8–39 hold a fresh 32-byte salt,
bytes 40–135 are ciphertext and bytes 136–151 are its AES-256-GCM tag.
The decrypted 96 bytes contain the ordinary 64-byte `GRDNBLB1` descriptor
and SHA-256 of the stored payload ciphertext, including its tags. The
provider carries the encrypted descriptor and payload as two ordinary v1
blobs with zero content times. A retry reuses those blobs. A fresh seal
draws a fresh salt. A person reopening an older public blob uses its
existing descriptor and Blob ID.

The descriptor and payload use separate working keys from the epoch.
For each, HMAC-SHA256 of `GRDNEBL1 || filesystem[16] || epoch[32] ||
salt[32] || purpose[1]`, under its working key, produces an AES-256 key.
Purpose 1 selects the descriptor. The context is its authenticated data
and its nonce is twelve zero bytes. Purpose 2 selects the payload. Each
16,384-byte plaintext chunk has its own 16-byte tag. An empty file has
one tagged empty chunk. The nonce is four zero bytes followed by the
big-endian 64-bit chunk index. Append the plaintext descriptor's SHA-256
and three little-endian 64-bit values to the context for authenticated
data. They are the plaintext offset, total size and chunk length.
The reader verifies all chunks and the original file digest before it
publishes the decoded revision. [Encoder and reader](../src/sys/fs/private_blob.g)

## Local file publications

In init's plain KV root 0 the ten ASCII bytes `fs.mount.1` name a 16-byte
value, the ID of an init-owned PRIVATE archive space. Init commits the space
and its ID synchronously on creation. The archive ID remains the filesystem
ID for this default plain mount. Reading it requires no conversion.

An explicitly selected plain project has its own version 1 key in the same
root, the twelve ASCII bytes `fs.project.1` followed by the 16 selector bytes
in input order. Its value and creation transaction are the same as above.
The first 16 bytes of SHA-256 of the complete 28-byte key identify the
logical filesystem. Each replica creates its own physical archive. The
selector never serves as a space ID. Neither lookup falls back to the other.
Earlier boots continue to use `fs.mount.1` and ignore project keys.
At the 32-block cap Init compacts the index and refuses a new project
if still full. Selecting an existing one requires no index write.

Each boot receives 16 fresh random bytes from Bedrock. Init derives
each mount's epoch from the first 16 bytes of SHA-256 over the boot nonce and
the little-endian uint64 mount count starting at 1. Tokens pair this epoch
with a serial. New publications and handles on writable clones and restored
disks remain distinguishable even when their local counters coincide.
Before its first edit, the permanent root’s revision token uses the
filesystem ID as its 16 epoch bytes and uint64 maximum as its serial.
This token is stable across remounts. All-zero bytes select the wildcard,
and a single-file publication uses its author’s generation as the serial.

For a publication that creates several files at once, each member’s opaque
conditional revision keeps the stored mount epoch. Its serial has the
generation in the low 32 bits and one plus the member ordinal in the high
32 bits. Path births count backward from the leaf (ordinal zero). Copy
births use the row ordinal stored in their group. Both fit the local node
and generation limits. Listing, lookup and grant-scoped receipt recovery
reconstruct the same token from the same archive. This applies to existing
records as well. A client holding an older, unqualified revision for a
grouped birth receives `Conflict` and can read the selected file again.

The archive uses the private record index above for blobs and publications.
Generation numbers start at 1. The 32-byte key for generation *g* is SHA-256
of the eight ASCII bytes `GRDNFIL1` followed by *g* as a little-endian int64.
The mount reads generations containing any mix of v1 through v7.
New publications use v7, or [v9 in a project](#projects-with-branches-grdnfil9).
The following legacy layouts remain readable. V2 recorded births and
content replacements through the permanent root grant.

| Offset | Bytes | Contents |
| --- | --- | --- |
| 0 | 8 | ASCII `GRDNFIL2` |
| 8 | 16 | Request ID, two nonzero little-endian uint64 values (client, sequence) |
| 24 | 16 | Filesystem ID |
| 40 | 8 | Positive filesystem-local File ID, little-endian int64 |
| 48 | 16 | Publishing mount epoch |
| 64 | 8 | Publication generation, little-endian uint64. It and the epoch identify the publication. |
| 72 | 32 | Blob ID |
| 104 | 64 | Canonical blob descriptor v1 |
| 168 | 8 | File ID of the existing parent, little-endian int64 |
| 176 | 8 | First new File ID, little-endian int64, or zero for replacement |
| 184 | 1–4096 | UTF-8 path suffix, length implied by the child length |

Births and content replacements through a proper subtree grant use `GRDNFIL3`. Bytes 8–183
match v2. Offset 184 holds the granted subtree root's positive File ID as an
eight-byte little-endian integer. The path starts at offset 192. On replay
the grant must already cover the existing parent. V1 and v2 records carry
no grant field and belong to the permanent root's receipt namespace.

For a birth, every suffix component is new. Assign consecutive IDs from
the first new ID through the leaf ID at offset 40. The intermediate files
start without blobs. For a replacement, the suffix is the existing leaf's
single name and its ID must match. Each child's binding and initial revision
become visible with the whole publication. Admission checks component validity,
parentage, ID counts, collisions and capacity before installing the group.

The service also reads `GRDNFIL1` children. Bytes 8–167 have the same
layout. The remainder is a single 1–255-byte name under root ID 1. Its first
publication creates the recorded ID and later publications keep it. The service
can replay mixed versions in publication order. An older service refuses a record version
it cannot read.

Local moves and recursive deletes use `GRDNFIL4` under the same generation
key. Integers are little-endian.

| Offset | Bytes | Contents |
| --- | --- | --- |
| 0 | 8 | ASCII `GRDNFIL4` |
| 8 | 16 | Nonzero client and sequence, as in v2 |
| 24 | 16 | Filesystem ID |
| 40 | 8 | Source File ID |
| 48 | 16 | Publishing mount epoch |
| 64 | 8 | Publication generation |
| 72 | 8 | Granted subtree's File ID, including 1 for the permanent root |
| 80 | 8 | Destination parent File ID for move, zero for delete |
| 88 | 8 | Move mode, 0 or 4 (`EXCLUSIVE`), zero for delete |
| 96 | 0–255 | One complete new name for move, empty for delete |

Generation *g* observes the immutable prefix 1 through *g − 1* of **this
archive**. Replay that prefix, select the source by ID, and take its physical
subtree in that generation. This gives every covered ID and its observed
edits, including the births of bodyless path components. A file moved out
before *g* lies outside the set. Reconstructing the observation requires
retaining that prefix with the record. A receiver with a different history
would have to expand the observation against the originating archive.

A delete retires the source binding. For a move, resolve the recorded leaf
in its recorded parent at *g − 1*. A real move retires the source binding
and any displaced leaf, and installs the new binding under the same source ID.
A same-binding move in default mode has only a receipt. The receipt of a real
move contains the source's selected FileInfo with the publication's revision.
A delete or same-binding move returns the FileInfo selected before publication.
These rules reconstruct the complete reply, including for a source with no
blob. One synchronous record commit makes the edit and its receipt durable.

Local metadata edits use `GRDNFIL5`. Bytes 8–167 have the v2 layout and
carry the new generation token and the physical entry’s selected body.
Both blob fields are zero on a bodyless entry. A present local descriptor
must have the v1 magic, match its Blob ID and have a payload length in
0–68,719,476,736 bytes. Integer fields are
little-endian. The remaining fields are as follows.

| Offset | Bytes | Contents |
| --- | --- | --- |
| 168 | 8 | Existing physical parent ID for a birth, zero for an update by File ID |
| 176 | 8 | First fresh ID of a birth suffix, zero for an update |
| 184 | 8 | Grant root’s File ID |
| 192 | 8 | Edited fields. Bit 0 selects body, bit 1 selects type, bit 2 selects alias. An alias edit stands alone. Zero records an unchanged metadata close. |
| 200 | 16 | Immediate target filesystem ID |
| 216 | 8 | Immediate target File ID. Both target fields are zero for an ordinary file. |
| 224 | 8 | UTF-8 type length, 0–255. Zero clears the type. |
| 232 | variable | Type bytes, followed by the fresh path suffix on birth |

The record holds the complete physical body, type and immediate target.
Replay checks inherited fields against the preceding generation and
validates edit and target authority under the recorded grant. A birth sets
a body or an explicit alias. Updating an existing ID has no path suffix.
A metadata edit that changes no field produces a receipt selecting the
previous revision. A content close that addresses a grant root by ID also
uses v5. Versions 1–3 retain their original content layout and inherit
the entry’s file type on replacement.

Direct body and inverse alias indexes live in the filesystem cell. A
successful publication updates them alongside the visible tree before the
cell serves the next request. Mount replay maintains the same indexes from
the immutable publication records. Before admitting sessions, the cell
walks every visible physical file and compares all rebuilt memberships,
including full Blob IDs and immediate target FileRefs, to the replayed maps.
This gives the index the durability of the source generation.

Subtree copy uses a single `GRDNFIL6` record. The header carries the
destination and its retry receipt. All integers are little-endian.

| Offset | Bytes | Contents |
| --- | --- | --- |
| 0 | 8 | ASCII `GRDNFIL6` |
| 8 | 16 | Nonzero client and sequence |
| 24 | 16 | Destination filesystem ID |
| 40 | 24 | Publishing mount epoch and generation |
| 64 | 8 | Granted subtree's File ID |
| 72 | 8 | Existing physical destination parent ID |
| 80 | 8 | Number of copied entries, including the top entry |
| 88 | 8 | First fresh File ID |
| 96 | 8 | Copy mode, with bit 2 for exclusive creation and bit 4 for a shallow copy |
| 104 | variable | Birth rows in parent-before-child order |

A row stores its signed parent ordinal at offset 0 (−1 for the first row)
and its fresh File ID at 8. The immediate alias target occupies 16–39 as a
filesystem ID and a File ID. Both are zero when absent. The Blob ID occupies
40–71 and the descriptor occupies 72–135. Both are zero for a bodyless
file. The two uint16 lengths at 136 and 138 give the name and type lengths
in bytes. At 140 come the exact name bytes followed by the UTF-8 type.
The first row carries the destination leaf name. Each later row's ID equals
the first ID plus its ordinal. Admission checks row bounds, parent order,
name validity and uniqueness, ID range and collisions, descriptor digests,
the destination grant, and leaf replacement eligibility.

All births share the recorded publication stamp and receive distinct
conditional revisions. The first birth is the grant’s saved reply. Replay uses these destination rows even if the source has
changed, has been deleted, or belongs to an offline mount. The namespace
and both derived indexes expose the complete group together. Export verifies
each distinct stored descriptor and its payload, including sealed empty blobs.
Before retaining imported blobs, the destination checks the available File IDs,
node slots, binding slots and publication generation. A failure or interruption
after that check can leave previously sealed immutable blobs.

### Resolver groups (GRDNFIL7)

One record under the next generation key contains the author's operation,
causal context, physical delete members and grant-scoped receipt identity.
The record owns all variable bytes. All integers are little-endian.

| Offset | Bytes | Contents |
| --- | --- | --- |
| 0 | 8 | ASCII `GRDNFIL7` |
| 8 | 16 | Request ID, nonzero client and sequence |
| 24 | 16 | Full destination filesystem ID |
| 40 | 24 | Publication identity, both uint64 words of the author’s mount epoch followed by its positive uint64 sequence |
| 64 | 8 | Grant root File ID |
| 72 | 8 | Operation, 0 for close, 12 for move, 13 for delete, 18 for copy |
| 80 | 8 | Receipt File ID (path leaf, copied top, or existing subject) |
| 88 | 8 | Destination parent ID on birth, copy or move, otherwise zero |
| 96 | 8 | V5 field mask on close, move or copy mode, zero on delete |
| 104 | 24 | Previous conditional token for a delete or unchanged close/move, otherwise zero |
| 128 | 16 | Four uint32 counts, in order: context events, rows, removed IDs, move name bytes |

Beginning at 144 are the exact context as 24-byte publication identities,
the removed File IDs as int64s, the move name bytes, then the rows. Context
excludes receipt-only operations. It includes all transitive dependencies
and is sorted by logical clock, first epoch word, second epoch word and
sequence, all unsigned. Clock is one plus the maximum observed clock, or
one at the empty base. The current local author ID is its first epoch word
and the captured label is empty. Conflict names therefore use the specified
hexadecimal author fallback. Archive slots count locally installed records.
Witnesses, including those reconstructed from legacy records, refer to the
original epoch and sequence across writable forks.

Each row uses the v6 row layout above. A change has one row with parent
ordinal −1 and an empty name. A path birth has one row per fresh component
in order. Copies carry the complete remapped destination births. Move and
delete have zero rows. Removal IDs are ascending, including only observed
physical descendants for delete, or the displaced leaf for move/copy.
Admission checks this set against the **author's** resolved context.
Admission also enforces the 4,096-byte path suffix limit for close births.
It reconstructs inherited field versions and move fallback witnesses in
that context. Each body assignment carries its complete descriptor and
SHA-256 ID. The local domain table maps every full alias filesystem ID
losslessly into the in-memory resolver. No table index is stored.

A synchronous record finish precedes installation. An ordinary close can
queue the record after its blob. Until the complete record is admitted the
old generation serves readers. Its successor holds the resolver's physical
rows, content heads and both backlink maps. Immutable binding and revision
chains keep prior reads and listings pinned. Each file version records its
retained group prefix. Readers inspecting alternatives use the current heads
or reconstruct the pinned set from that prefix. Mount compares the installed
rows, head sets, conditional tokens and indexes to a fresh projection before
opening the service. An absent dependency, invalid witness or malformed
record refuses the mount.

A direct edit’s own selected result keeps its publication token (qualified
by birth ordinal as above). A merged selection with no matching authored
result derives a conditional token from the following SHA-256 fingerprint.
Hash `GRDNREV1`, filesystem ID, int64 File ID and parent, then five 24-byte
event identities for placement origin, greatest surviving direct edit, body,
type and alias, followed by the effective name. An absent identity is all
zero. For each maximal body head in resolver order, hash the previous digest
followed by that head’s 24-byte event identity. For a derived token, the
first 16 digest bytes are the epoch and the next eight are the little-endian
serial with bit 63 set. Signatures and witnesses are rebuilt from retained
facts. An author's receipt always selects its original result, including
when the mounted row later selects a different head.

The service recovers consecutive generations to the first missing key. The
parent and exact component bytes select each binding. Its latest publication
supplies its body. Every publication retains the exact reply keyed by the
admitted grant's File ID and the caller's (client, sequence) pair. Distinct
subtrees can publish the same pair and each recover their own revision
after remount. Sessions attached to the same subtree share that namespace.
A close checks the opening revision, seals the private edit under its verified
Blob ID, then commits this publication.
Ordinary close queues both commits in order. SYNC close waits for durability. A recovered publication includes all preceding commits. A crash between them can retain an unreferenced blob.
Only a committed publication changes the name. Readers and mappings continue
to refer to the selected immutable revision.

```mermaid
flowchart LR
    W[Writer's private flat or checkpointed edit] --> C{Base still current?}
    C -->|yes| B[Seal and verify immutable blob]
    B --> P[Commit path births, leaf revision and request ID in one record]
    P --> G[Select the leaf revision by generation and birth ordinal]
    G --> R[Reply with saved FileInfo]
    C -->|no| F[Conflict]
    M[Move or delete by ID] --> A{Grant covers affected parent bindings?}
    A -->|yes| E[Commit v7 at the next generation]
    E --> V[Resolve facts and install the grant receipt]
    A -->|no| D[Denied]
```

File ID 1 is reserved for the root. For disconnected births the operator
provisions each replica with a disjoint inclusive interval. A host-side
ledger outside the restorable disk consumes a fresh subrange per writable
boot. A restored disk or writable clone needs a fresh subrange from a live
ledger. Copying or rolling back an allocator would reuse its authority.
Within one boot a restarted service skips IDs already published in its
granted range. Replacements retain the original ID even after range
exhaustion. See [allocating and testing File IDs](running.md#local-file-service).

### Inline plain project close (GRDNFIL8)

Only a [project](#projects-with-branches-grdnfil9) reads this record, and
nothing writes it any more. It shares the generation keys, author and receipt
identities and admission rules of v7. A project replays it among v7 and v9
records and refuses the layouts before v7. Other mounts refuse it.

| Offset | Bytes | Contents |
| --- | ---: | --- |
| 0 | 8 | ASCII `GRDNFIL8` |
| 8 | 64 | Request ID, filesystem ID, authored publication identity and grant as in v7 |
| 72 | 8 | File ID |
| 80 | 8 | Parent ID on a birth, zero on replacement |
| 88 | 16 | Creation and modification times from the blob descriptor |
| 104 | 2 | Number of maximal dependencies |
| 106 | 1 | Name byte count |
| 107 | 1 | Body byte count, at most 96 |

At byte 108 come the maximal 24-byte publication identities in v7 context
order, one component name on birth and the body. A replacement has no name.
Reject missing, redundant, repeated or unordered parents. Expand the union
of their complete observed sets and the parents themselves before applying
the same checks as a v7 close. Additional local edits remain concurrent.
This encodes exactly one plain body assignment. The service reconstructs
the v1 descriptor using the length, times and SHA-256 of the body.
Other operations, including path births with multiple components, use v7.

```mermaid
flowchart LR
  W[Plain project close] --> C[Check grant and revision]
  C -->|one small body| I[One inline group]
  C -->|other| V[Existing v7 path]
  I --> A[Resolve and install]
  V --> A
  I -->|whole MAP| M[Separate body Space]
```

The inline group publishes the body and receipt together. An ordinary
close queues it. SYNC and plain peer receipt wait for record finish.
Replay and peer receipt hash the body to make its descriptor. The service
then answers reads from memory. Whole MAP materializes a standalone blob
on demand to keep names, grants and dependencies outside the granted
Space. The inline record is retained.

### Projects with branches (GRDNFIL9)

A project holds any number of named branches in its one journal. The
**catalogue** is an ordinary filesystem with one file per branch, outside
every tree the branches select. The body of a branch's file is a
**revision**, a causally closed set of saves named by its maximal members:

| Offset | Bytes | Contents |
| --- | ---: | --- |
| 0 | 8 | ASCII `GRDNREV2` |
| 8 | 24*n* | *n* ≤ 3 publication identities, epoch then serial, strictly ascending as unsigned integers |

Zero identities name the empty project. No member may follow another. The
branch's stable ID is its file's File ID, so a rename keeps it. An exact
revision is addressed by the SHA-256 of these bytes, which is also the
last half of the entry's descriptor.

Every record of such a project is a `GRDNFIL9`: a v7 or v8 payload with
that tag, then a trailer. Its dependencies are the maximal parents only,
in v8's order, for either payload.

| From the trailer's start | Bytes | Contents |
| --- | ---: | --- |
| 0 | 24*n* | Maximal parents of the entry assignment this save replaces, in v8's order |
| 24*n* | 8 | File ID of the branch the save advances, zero for an edit of the catalogue |
| 24*n* + 8 | 8 | Modification time of the entry's new body, zero for the catalogue |
| 24*n* + 16 | 4 | *n*, zero exactly for the catalogue |
| 24*n* + 20 | 4 | Payload layout, 7 or 8 |

A save on a branch installs two events or neither: the change to the
tree, and an assignment of the revision holding just that save to the
branch's entry. The second is derived and not stored. Its creation time
is the entry's. Wherever a record names a catalogue event, as a dependency
of a catalogue edit or as an entry's parent, bit 62 of the serial is set.
The record's own identity never has it, and no revision has a member
with it. The receipt of a save is keyed by its branch as well as its grant.

Admission of a save projects the catalogue through the entry's parents.
What the entry selects there must equal the save's own context exactly.
A new body for a branch that would drop a save the entry has returns
`Conflict`, one that would put another body over a revision or make a
branch of a file with a kind or an alias `Invalid`, and one that needs
more than three members `Full`. Any edit that gives an entry a
kind or an alias is `Invalid` too. A concurrent edit can still leave one on a
branch. It must go in an edit of its own before the entry takes a new
body. Concurrent records can also leave an ordinary body beside a
revision. The entry is no branch
until an edit that follows both replaces them. Only a body written
in the catalogue is read as a revision. A file on a branch can hold the
same bytes. The event that assigned the body, or one that it had seen,
must have carried those bytes. So the order in which records arrive does
not decide what is a branch.

A delete in the catalogue is final for its File ID. Records whose authors
had not seen it are still admitted, in any order, and leave the entry
closed. An edit that follows a delete can give the same File ID no body,
kind or alias. The saves of an assignment that no close had seen are **late**.
Each stays late until an event that has seen the assignment assigns a body
with that save, as a fork of it does. Nothing more is stored for this. A replay finds
the same late saves. A deleted folder that still has children stays as a
folder.

**Every project has the branch Main**, whose File ID is 2^63 − 1. No record
founds it. All replicas know its birth: a catalogue event whose epoch is the
filesystem ID and whose serial is just bit 62, an entry named `Main` with
the empty revision, both of its times zero. Main can be renamed. A record that
deletes it is damaged.

A `GRDNFIL7` or `GRDNFIL8` record of a project is a save on Main. Its entry's
parents are the assignments of the saves it follows, or Main's birth when it
follows none, and the entry's new body has modification time zero. Such a
record is admitted whenever it arrives and is stored and sent on
unchanged. Replay gives it the same events as its arrival did. So a disk from before projects had branches needs no conversion,
and another replica's older saves still join. New saves are always
`GRDNFIL9`, which an earlier reader refuses. The journal key, the generation
limit and the File ID interval are shared by all branches. A record after
which a branch would show more than 16,384 files and folders, its root
included, is `Full` and is not stored, whether or not that branch is open.
So is one after which the catalogue would have had more than 1,024 entries
besides Main, closed ones included.

A record is never removed. The external body of a file is, once the store
refuses room for a write and nothing holds the body. These hold it:

- A revision that a live branch entry selects, with every save it follows.
- A late save, with every save it follows, until it is no longer late.
- What an open view has shown since it opened, with every save it follows.
- A body that a session has pinned, that a copy is reading, that is going
  out to another device or that a running cell was started from.
- What the record being written selects. The sweep runs inside the refused
  write, without a suspension, so nothing can select a body between its
  check and its removal.

A project whose first record is from before projects had Main gives back no
body. A [local branch](#local-project-branches-grdnbrn1) of that time can
share any of them, and the project's mount can't see it. No other project
has one, except for a branch that was taken from an empty project. That is
not protected. It loses a file whose body the project also had and gave
back. A copy between filesystems keeps the body, so both can have one.

A save whose body is gone keeps its receipt and its place in the ancestry of
others. A new entry or an exact view that would need such a body is refused
with `Missing`. So is a save on a branch that came without one, as its close
is on the way and the save would be late. A late save can follow saves whose
bodies this device gave back before it arrived. It is then recovered on a
device that still has them, and its author's is one. Another device can also
fork or publish a revision that this one has given up. The
[link](kvts.md#paired-filesystem-link) brings the bodies back before that
entry is admitted. So a body that is absent
and that no live entry contains was given up. One that a live entry other than
Main contains can have been given up by the device it came from, whose close of
that branch has yet to arrive. Any other is damage.

The record at SHA-256 of `GRDNROOM` and eight zero bytes is 2 MiB of room
that closing a branch on a full disk gives back. A save rewrites up to
three of the store's 2 MiB blocks and is refused before that many are
free, so without it a full project could refuse the close that would empty
it. The next record makes it again, and any but a close is refused with
`Full` while it can't. Its bytes mean nothing.

In a filesystem without accounts, a refused save or copy removes the bodies it
brought. A crash between a body's record and the save's can leave
that body without a save, which no sweep finds.

```mermaid
flowchart LR
  subgraph J["One journal"]
    F["1 · forecast 'seed'"] --> R["10 · forecast 'rain'"]
    F --> S["10 · forecast 'sun'"]
  end
  subgraph C["Catalogue"]
    M["Main · File ID 2^63 − 1"]
    A["Anna · File ID 5"]
  end
  A -->|GRDNREV2| R
  M -->|GRDNREV2| S
```

### Marks of other devices (GRDNFAR1)

A record from a peer is stored as its author wrote it, request ID included.
Two devices can use one request ID. Both saves then stand in both journals.
A receipt answers only for the saves of its own device, on this mount or an
earlier one. So the service marks each mount of another device. The mark is
one record:

| Offset | Bytes | Contents |
| --- | ---: | --- |
| 0 | 8 | ASCII `GRDNFAR1` |
| 8 | 16 | Mount epoch |

Its key is the SHA-256 of these 24 bytes. It is queued before the first record
of that epoch, so a power cut can take the record and leave the mark, and never
the other way around. An epoch that already has records here gets no mark, since
a device's own saves can come back to it from a peer. Epochs without a mark
count as this device's. On a disk from before the marks those include the
other mounts it had heard from. On a copy of a disk whose mount was still
running they include what that mount saves later. A disk put back to an older
copy of itself has no records of its later mounts, so when those come back from
a peer they count as another device's and have no receipts.

The marks are read once, as the journal is replayed. One that can't be read
fails the mount, as a record does.

Marks don't make a copied disk a second device. If two copies both retry the
request that makes a file, they can also choose one File ID, and each then
refuses the other's birth. A copy needs a File ID range of its own.

Admission of a peer's record and replay don't look at request IDs. An earlier
service doesn't read the marks and refuses to mount a journal in which two
records share a request ID, grant and branch.

```mermaid
flowchart LR
  P[Record from a peer] --> K{Epoch has records here?}
  K -->|no| M[Queue its mark] --> R[Queue the record]
  K -->|yes| R
  Q[Request ID] --> F[Records with that ID, grant and branch]
  F -->|epoch marked| N[Another device's, skip]
  F -->|no mark| A[Answer with its receipt]
```

### Local project branches (GRDNBRN1)

Garden makes no more of these. New work uses a
[project with branches](#projects-with-branches-grdnfil9). A plain
project mount can still select one existing local branch for every
session, read it and save on it. The all-zero 16-byte ID selects the
trunk. Opening an absent ID fails.

The mount selects the branch so an existing FileRef still resolves in the
project, including through an alias. A durable reference to a particular
branch must retain its selector alongside the FileRef. A fresh filesystem
ID per fork would require rebinding inherited references or translating
their domains. Use separate projects for different audiences. Signed
mounts and paired sync cannot select a local branch.

The branch key for slot *i* is SHA-256 of `GRDNBRN1`, the 16 ID bytes
and the little-endian int64 slot. Slot zero holds one immutable 80-byte
descriptor. Slots starting at one hold ordinary file publications.

| Offset | Bytes | Contents |
| --- | --- | --- |
| 0 | 8 | ASCII `GRDNBRN1` |
| 8 | 16 | Logical project filesystem ID |
| 24 | 16 | Branch ID |
| 40 | 8 | Trunk generation count *n*, nonnegative little-endian int64 |
| 48 | 32 | Digest of exactly those *n* trunk records |

Start with 32 zero bytes. In increasing generation order, replace the
digest by SHA-256 of the digest followed by SHA-256 of the complete
publication record. This includes every receipt and concurrent tip.
The descriptor shares existing records and blobs. Reopen verifies
the entire prefix before replaying any branch publications. A missing or
mismatched dependency fails the mount.

```mermaid
flowchart LR
    P["Trunk generations 1–5"] --> T["Trunk generation 6 · snow"]
    P --> D["Branch descriptor · count 5 and prefix digest"]
    D --> B["Branch slot 1 · generation 6 · cloud"]
```

Both histories resolve generation *g* through the original key up to
*n*. Above *n* the branch uses slot *g − n*. Each view reconstructs its
own indexes and receipts. The prefix counts toward the same journal
limit. Keep the prefix and all later records. This format provides no
merge, pruning, branch deletion or branch-of-branch operation.
A read-only base mount stops after the verified prefix at *n*. It
exposes the receipts and alternatives at that point, even when a
suffix exists on both sides. [Five-boot fixture](../tests/fixtures/fs-store/fs_local_branch.g)

### Private membership records

An invitation is `GRDNINV1 || filesystem[16] || account[16] ||
owner_public_key[1952] || floor[32] || signature[64]`.
The account signs SHA-256 of `garden.fs.account.v1\0 || purpose[1] ||
account[16] || digest[32]` with Ed25519. For an invitation the purpose is
1 and the digest is SHA-256 of the preceding 2,024 bytes. A device
certificate uses purpose 2 and the device credential digest. A possession
proof uses purpose 3 and the one-use enrollment challenge digest. The floor
names the earliest acceptable current policy at admission.

For a cross-account invitation, append a 168-byte offer to this bootstrap.
Its prefix is `GRDNOFR1 || owner_account[16] || recipient_account[16] ||
SHA256(bootstrap)[32] || random_nonce[32]`. Append the owner's 64-byte
account signature with purpose 4 over the prefix digest. The authenticated
recipient accepts by signing the digest of the complete offer with purpose
5. The issuer checks both registered keys. Its receipt is `GRDNCNS1 ||
SHA256(offer)[32] || owner_verifier[32] || recipient_verifier[32]` followed
by its 64-byte Ed25519 signature over those 104 bytes. The issuer pin is
part of the image. The two endpoints check their locally selected accounts
and exact offer before using the attested verifiers. The recipient stores
the verified bootstrap using the existing mount pin format.

The founder commits each locally created membership successor in an immutable
admission record. The successor epoch number determines the lookup key.
For epoch 2, hash `garden.fs.founding.reader.v1 || filesystem[16]` with
SHA-256. For epoch 3 and later, append the preceding 32-byte policy head to
that input before hashing. This applies to both admission and removal. The
80-byte header is `GRDNRDR1 || policy_size_le32 || cache_size_le32 ||
founder_device[32] || successor_head[32]`. The payload is the signed
successor policy, its close, and the founder’s addressed `GRDNRST1` cache.
The cache lists each distinct (account ID, verifier) pair used to sign
device certificates in the successor roster. A continuing device can keep
its certificate when its account signs a replacement device with a new key. If the successor’s policy index is missing at
boot, recovery reads the admission record for that predecessor, verifies
the signature, epoch number and preceding head, materializes the exact
cache, and indexes the signed policy. The candidate epoch secret occupies
one vault slot per predecessor head, including after interrupted attempts.

A removal notice starts with `GRDNROT1 || transition_size_le32`, followed
by a transition box under the previous epoch key and a roster box under the
successor key. The transition plaintext starts with the signed policy and
close size (4 bytes), SHA-256 of the roster box (32), removed account (16),
founder device (32) and the founder’s first and last file IDs (8 each,
little-endian). The signed policy and close follow, then pairs of
`device[32] || hybrid_epoch_wrap[1169]` for every continuing device except
the founder, in device ID order. The founder retains its own wrap locally.
Each receiver reconstructs the expected roster from its previous verified
grants and checks it against the owner-signed roster hash. It also checks
the complete list of addressed devices before advancing. A continuing
device imports its own wrap against the owner-signed epoch commitment.

```mermaid
sequenceDiagram
    participant O as Founder
    participant C as Continuing device
    participant R as Removed device
    O->>O: Commit signed close and successor roster
    O->>C: Removal notice with addressed wraps
    O->>R: Same removal notice
    C->>C: Verify close, import own wrap and open new files
    R->>R: Verify close and retire old write authority
```

A lost-device notice uses `GRDNREP1` with the same two boxes. Between the
founder allocation and the signed policy it carries the retired device ID
(32 bytes), replacement enrollment (3,280), its account and verifier (48),
and a Playbit-attested invitation packet and receipt (2,424). The old device
can verify the close using its previous key. Other continuing devices can
import their addressed wraps. The replacement gets its keys separately
using the invitation it accepted.

A delivery starts with `GRDNKPK3 || nonce_wrap[1169] || frames_size_le32`.
The hybrid nonce wrap is addressed to the new device. Its context epoch is
SHA-256 of `garden.fs.reader.delivery.v3 || invitation_policy_head[32]`.
The first length-prefixed transition box holds an inventory followed by
the filesystem owner's 3,309-byte ML-DSA-65 signature. The inventory
starts with a little-endian uint32 count and lists the sealed size
(little-endian uint32) and signed statement ID (32 bytes) of each group in
delivery order. The count is at most 64. The signature uses the owner
context and signs SHA-256 of `garden.fs.reader.inventory.v1`, the canonical
HPKE context binding, SHA-256 of the nonce wrap, SHA-256 of all subsequent
length-prefixed epoch boxes and SHA-256 of the inventory, concatenated in
that order. This binds the snapshot to the recipient, accepted predecessor
and exact signed policy chain. The group inventory and signature stay
encrypted to the recipient.

Following the inventory are two to seventeen pairs of length-prefixed transition boxes under
that random key, in epoch order, bound to the filesystem and invitation
head. Each length prefix is a little-endian uint32. The first box for genesis holds the original founder verifier (32 bytes),
the first successor’s 64-byte account signature on the founding device ID,
and the accepted first invitation and issuer receipt (2,424 bytes). The
accepted offer binds the genesis head and filesystem owner key. The
recipient verifies the original enrollment, then uses the Playbit-attested
founder key to verify the same filesystem, founder account, writer key and
hybrid wrapping key. This evidence applies only to the sole root writer of
genesis. The first box for each subsequent epoch lists the account ID (16 bytes) and verifier (32) for every distinct
signer in that epoch’s roster. Every signer entry includes its 2,256-byte
invitation packet and 168-byte issuer receipt. Regenerating delivery after
account-key rotation uses the evidence retained for the original signer.
The recipient checks the pinned Playbit issuer, filesystem and owner key.
The second box contains `policy_size_le32 || roster_box_size_le32 ||
signed_policy_and_close || epoch_wrap[1169] || encrypted_roster`.
The epoch wrap binds the device and the signed head. The last policy must
immediately follow the head in the accepted invitation. The receiver
checks every owner signature and link before installing the chain, then
checks each unwrapped secret against the signed epoch commitment. After
admission, rotating the recipient's account signing key preserves delivery
to that same account and device. Installing still requires its addressed
hybrid key and a valid membership grant.

After device possession succeeds, the founder stores the verified packet
and receipt for each attested account verifier. The lookup key is SHA-256
of `garden.fs.accepted.verifier.v1 || filesystem[16] || account[16] ||
verifier[32]`. A subsequent accepted offer for the same verifier can reuse
the stored evidence. These records let a new device verify historical
roster signers using Playbit’s attestation.

One `size_le32 || GRDNBOX1 ciphertext` follows for each member of each
signed close, in epoch order and then dependency order. The remaining
frames contain the current epoch's admitted groups in dependency order.
Each group is at most 71,073 bytes. The archive admits at most 64 groups
in total. For a closed epoch the receiver verifies exact inclusion against
the signed close and fills that close before advancing. For current groups
it verifies the writer’s signature, device grant, epoch and dependencies.
Before installing a policy, the receiver checks that the complete group
stream length matches the signed inventory. It checks each frame's size and
statement ID in order before admitting it. A transfer that drops a whole
frame is refused. An older complete signed export can be replayed.
Repeating delivery can add current groups under the same policy head.
A retried installation accepts previously verified groups.

An owner policy starts with `GRDNPOL1 || filesystem[16] || number_le64 ||
predecessor[32] || close_hash[32] || roster_hash[32] || epoch_commitment[32]`.
The policy head is SHA-256 of these 160 bytes. The next 3,309 bytes are an
ML-DSA-65 signature on that head under context `garden.fs.owner.v1`.
The first policy uses number 1 and a zero predecessor. The close lists
56-byte journal keys in publication order. The signed hash covers the
entire list. The roster has at most 16 devices. Each entry binds account,
writer and recipient public keys, its account certificate, role, subtree
and file ID range. A replacement device needs its own enrollment and wrap
for each epoch it may recover.

A writer statement starts with `GRDNSTM1 || filesystem[16] || head[32] ||
account[16] || device[32] || original_mount[16] || scope_le64 ||
sequence_le64 || group_hash[32]`. The writer signs SHA-256 of this
168-byte prefix using ML-DSA-65 with context `garden.fs.writer.v1`.
The 3,309-byte signature precedes the group body. A copy uses the magic
`GRDNCOP1` and begins its body with the source root File ID as a positive
little-endian 64-bit integer. Every body then carries a little-endian
64-bit count followed by that many 32-byte encrypted descriptor IDs, then
the edit, dependencies and facts. The group hash covers the complete body.
Each fact assigning a file body at this edit's stamp has one nonzero ID
in fact order. Inherited fields and metadata-only edits add no ID.
A reader opens that ID under the statement's epoch and checks the inner
descriptor against the signed fact before using the file.
The recipient reads the source rows from the signed dependency snapshot
under the device's grant. It checks the copied bodies and types, preserves
each source alias, and remaps targets within the selected subtree to the
corresponding new IDs. A deep copy must include each physical child.
Only the observed entry at the destination binding can be replaced.
An ordinary birth or retarget must name a target in the operation root.
An import from another mounted filesystem uses `GRDNIMP1` with the same
layout as `GRDNSTM1`. Its signed facts start with the copied root, followed
by consecutive births whose parents appear earlier in that tree. An optional
final delete names the leaf previously at the destination binding. A new
alias can name a birth in this group. The verifier checks the complete
destination tree against the writer's enrolled ID interval and physical
grant. Each distinct canonical source descriptor receives a fresh
destination-epoch seal. Multiple births with that descriptor list the same
encrypted descriptor ID in fact order.
Traversal checks the reader's current grant.
The verifier checks the group's digest and the enrolled writer's scope
before presenting an event to the journal.

A sealed membership object starts with `GRDNBOX1 || salt[32] ||
plaintext_length_le32`. Each 32 KiB plaintext frame has its own 16-byte
AES-256-GCM tag. The context concatenates ASCII `garden.fs.object.v1`,
the filesystem's 16 bytes, the 32-byte epoch, a one-byte purpose
(transition 1, roster 2, writer group 3) and the 44-byte header. Use
HMAC-SHA256 of that context under the epoch's policy working key for
transitions and rosters, or its group working key for writer groups.
The result is the AES key. The same context supplies the authenticated
data and the 96-bit big-endian frame index supplies the nonce. The
reader authenticates every frame before returning the object.
[Membership verifier](../src/sys/fs/membership.g) ·
[Encrypted records](../src/sys/fs/membership/box.g) ·
[Vault roles and wrapping](vault.md#filesystem-membership-keys)

#### Local private mount

The local creation service reserves the empty archive in physical generation
slot 1, under SHA-256 of `GRDNFIL1` followed by little-endian uint64 1.
Its 88-byte record is `GRDNFND1`, the 16-byte physical archive ID, the
confirmed 16-byte account ID and its 32-byte verifier, then the founding
writer's inclusive bounds as two little-endian signed 64-bit integers.
The first 16 bytes of SHA-256 of this record form the logical filesystem ID.
The reservation commits before any vault key allocation. Older services see
an unknown archive format at slot 1 and refuse the mount. The current
service opens an unpinned reservation only to resume its original request.
The membership pin activates the signed journal. On these archives physical
slot 2 holds logical generation 1, and logical generation *g* uses physical
slot *g* + 1. Logical receipt numbers and history capacity are unchanged.

A private archive has one immutable anchor under SHA-256 of the ASCII
string `garden.fs.mount.pin.v1`. Its 2,144 bytes are `GRDNMNT1`, the
locally verified owner's 16-byte account ID and 32-byte Ed25519 public
key, and the 2,088-byte signed invitation. Only an empty namespace can
take a new anchor. On restart the service verifies the invitation and uses
its logical filesystem ID to replay the namespace in the same physical
archive. A different invitation cannot replace the anchor.

Each signed policy and its close occupy one immutable record. Its key is
SHA-256 of `GRDNPLY1 || filesystem[16] || number_le64 || fork[1]`. The
last byte is zero for the first accepted policy at that number and one
for a competing owner-signed policy. The value is the 3,469-byte signed
policy followed by its close. Garden writes this evidence before its
derived journal event. Restart rechecks the chain, finishes a missing
derived event and fences a mount with a verified fork.

A device retains the owner-issued wrap and encrypted roster under SHA-256
of `garden.fs.member.cache.v1\0 || filesystem[16] || head[32] || device[32]`.
The record contains `GRDNRST1`, a little-endian 32-bit account count, a
little-endian 32-bit ciphertext length, that many 48-byte verified
account ID and public key pairs, the 1,169-byte wrap and the encrypted
roster. The local directory keys were verified independently at admission.
After reboot, the filesystem uses its live vault grant to recheck the
account, device, epoch commitment and signed roster before opening a
private session. Each subsequent request rechecks the current grant.

For a body write, the mounted writer encrypts its private edit into a
temporary record. The vault signs the edit and the encrypted descriptor ID.
After membership, causal history and receipt admission succeed, the writer
retains the local body and both ciphertext carriers before the receipt.
The originating device stores the encrypted writer group under SHA-256 of
ASCII `garden.fs.local.group.v1`, the 16-byte filesystem ID and the
32-byte signed statement prefix digest. This write precedes the journal
record containing the local receipt. A later close of the membership epoch
can withdraw the file while the original group remains available.
If a signed close arrived before its groups, the mounted filesystem checks
its retained envelopes when a client requests access. For each missing publication it opens the addressed historical
roster and envelope, matches the signed epoch, publication ID and digest
to the close, and admits the writer statement in causal order. A missing
dependency leaves the close pending. Once the last required group is
durable, the ordinary journal replay restores the completed close offline.
[Recovery implementation](../src/sys/fs/membership/journal/recovery.g)

### Verified membership journal (GRDNEPC1)

The first logical journal slot selects its format. A verified mount starts with a founding
record, then appends one verified close or namespace statement per slot under
the same consecutive generation keys as GRDNFIL7. A paired mount continues to
read and write its existing formats. Mixing the two histories fails mount.
This version stores local plaintext verifier output. The record store supplies
block integrity and atomic, synchronous publication. Blob descriptors refer
to separately retained immutable bytes.

All integers are little-endian. Each record has a 96-byte header, the payload
for its kind, and a 32-byte local receipt suffix.

| Offset | Size | Header |
| ---: | ---: | --- |
| 0 | 8 | ASCII `GRDNEPC1` |
| 8 | 16 | Full filesystem ID |
| 24 | 8 | Kind as uint64, founding 0, close 1, statement 2, local unchanged close 3 |
| 32 | 32 | Founding head, predecessor of the close, or statement's membership head |
| 64 | 32 | Zero for founding, verified successor head for a close, verified statement digest for a save |

A founding payload is empty. A close payload is its entire set of 56-byte
keys in ascending bytewise order. A key is the 24-byte GRDNFIL7 publication
identity followed by its 32-byte statement digest. Each publication can appear
once across all close sets and must have a positive sequence. A close extends
the latest known head, including a head waiting for evidence. The successor
must be fresh in this chain. Check every close commitment against existing
statements and earlier commitments on arrival. A matching statement key must
belong to the epoch being closed, whichever arrives first. Even while waiting,
the selector checks known members for competing births and verifies that
their dependencies select exact keys in this or an earlier close, include
the earlier close sets, agree on logical clocks, and include known ancestors.
When a field names a known assigning statement, the same File ID and field
in that statement must carry the claimed stamp and value. This applies to
body descriptors, kinds and alias targets while other dependencies are missing.
For a selected statement with missing dependencies, it follows parent links
specified by that statement. A path may end where the missing base would
supply its parent. A cycle or a deleted parent within the statement rejects
the close. A birth starts with empty inherited fields. An edit that sets an
existing file's alias target cannot place a child under it in the same
statement. A fallback needs a move in its group. A move starts at rank
two. A fallback starts at three because its base already has two distinct
placements. Each successive rank needs a later clock, so the upper bound
is one plus the number of distinct logical clocks in the context. The selector
also checks each statement whose complete base is present against that base.
Each member’s clock must exceed all clocks in preceding closes. This also
applies to an absent member whose clock is supplied by a dependent. When
checking whether the order is possible, an unconstrained clock can be one
greater than the maximum in preceding closes, starting at one.

A statement starts with a 56-byte edit header. Its 32-byte stamp is a uint64
logical clock followed by the publication identity. Next come the uint64
author ID and four uint32 values giving label bytes, dependency count,
fact count and reserved zero. The label is UTF-8. Each dependency occupies
64 bytes, its uint64 clock and exact statement key. Dependencies follow the
resolver's strict stamp order. They supply the complete causal context.
Each following fact has a 192-byte prefix.

| Offset | Size | Fact |
| ---: | ---: | --- |
| 0 | 16 | Four uint32 values for operation (birth 0, change 1, move 2, fallback 3, delete 4), name bytes, kind bytes and descriptor bytes |
| 16 | 24 | int64 File ID, int64 parent and uint64 placement rank |
| 40 | 128 | Four stamps for placement origin, body assignment, kind assignment and alias assignment |
| 168 | 24 | Full alias target filesystem and int64 File ID, all zero for no target |

The prefix is followed immediately by name, kind and descriptor bytes.
A present descriptor is the 64-byte GRDNBLB1 representation. Its SHA-256
is the Blob ID. Empty body values have zero descriptor bytes. File and
parent IDs are local to the record's filesystem. Only the in-memory resolver
uses numeric domain slots. The suffix holds int64 grant root and subject
File IDs and the two uint64 words of the request ID. Received evidence has
32 zero bytes. A local publishing close can
record its own receipt in that commit. On an enrolled writer's device, the
service hashes the private draft, preserves the file's creation time and
uses the close time for its modification time. A new file uses that time
for both. The writer signs the complete edit, dependencies and encrypted
descriptor IDs. The
service checks the enrolled writer, file grant, client token, current
epoch, journal capacity and local receipt before retaining the body under
its immutable key. A mount applying an already verified edit requires an
exact match with the timestamps and bytes that the writer approved. A
verified mount without an enrolled writer refuses a copy reservation. An
enrolled writer can import a tree with internal aliases using the signed
copy receipt described below. Replaying the slot recovers the reply at its
original generation.

An unchanged local metadata close or move has kind 3. It carries the selected
membership head, a zero digest, the 24-byte previous revision token and a
local receipt. Replay checks the grant, file
and previous revision at this position. It restores the receipt without
changing the shared namespace. A peer cannot supply this local record.
The 1,024-slot archive reserves 81 slots for membership evidence, leaving
at most 943 receipts for unchanged closes and moves combined. A default
close orders its records without waiting for a durability barrier. A
synchronous close waits for
the local body, ciphertext carriers, signed group envelope and receipt to
survive a restart.

**Bounds.** A journal holds one founding record, up to 16 closes, 64 distinct
statements including pending and excluded variants, and 256 total facts.
A close or dependency set has at most 64 entries. A statement has 1–64
facts. Each absent close member reserves one statement slot and at least one
fact slot. Unrelated evidence can use only fact space beyond 64 slots per
absent member. While waiting, a successor that names additional missing
members must have room to reserve 64 facts for each missing member across
both closes. When less space remains, the named statements can use it and
their actual edits must fit the aggregate limit. Replaying the close sets
reconstructs these reservations. A refused input consumes no slot.
Label, name and kind each have a 255-byte limit. Header and payload
together fit in 65,536 bytes. The maximum record including the suffix is
65,576 bytes. Existing tree, binding and disk limits also apply. A full
archive refuses the addition. This version retains its evidence for its
lifetime and has no checkpoint or eviction format.

**Publication and recovery.** SHA-256 over header and payload identifies an
exact delivery for local retry. Exact duplicate delivery consumes zero slots
and generations. Conflicting bytes under the same statement key are damaged
evidence. Distinct statement digests for the same publication can coexist
and are passed to the epoch selector. The verifier supplies one authenticated
membership chain. An unknown record layout, wrong filesystem, broken chain,
bad extent, malformed edit, close already invalid at its slot or mixed
archive stops recovery.
An absent next key ends the journal. The mount checks the reconstructed
forward rows, body heads, revisions and both indexes before accepting clients.

The journal slot counts durable inputs. The namespace generation counts
distinct completed selections. A missing close member produces a durable
waiting slot. On remount the selector reconstructs the fence from that slot.
Current path and ID opens, listings and reverse lookups wait for the missing
evidence. Old writers conflict, including at publishing close. Readers and
iterators that already hold a snapshot can finish it. Evidence for an unknown
epoch stays in the journal. When the close completes, the completing input is
the sole durable publication point for the new head and view. The service
installs all derived state before processing another request. A power cut
before the synchronous finish reopens the preceding slot. A cut after the
finish recovers the whole publication, including a local receipt when present.

If several closes are queued, an exact member of an earlier close can make
progress through its own close independently of the later ones. Its slot
installs the longest completed prefix in one generation. Only closed members
enter that prefix. Current access stays fenced while the later close waits.
When an exact member in its named epoch proves its own committed close or a
successor inconsistent, the service journals and acknowledges the evidence.
It retains the last installed generation unless an earlier close can now
complete. Current reads report `Damaged` and writes conflict. Reboot
reconstructs the same fence and a duplicate consumes no slot. A proposed
close already contradicted by the evidence is refused before it gets a
journal slot. The archive has no operation for replacing a committed close.

**Conditional revision.** Define `mix(d, v) = SHA256(d || SHA256(v))`.
Start with `mix(SHA256("GRDNREV2"), head)`, then mix each validated open
statement digest in ascending bytewise order. For each row, mix its GRDNREV1
fingerprint, the statement digests assigning its placement origin, direct
edit and body, its selected Blob ID, its kind assignment digest and kind
bytes, its alias assignment digest and any full alias reference. Mix the
requested name, uint64 maximum rank and the fallback, children and active
flags as one byte each. Finally, in resolver head order, mix each assigning
statement digest and Blob ID. An absent assignment or Blob ID contributes
32 zero bytes. Use the first 16 digest bytes and the next eight with bit 63
set for the conditional token. A close can restore a previous descriptor
while issuing a fresh token. Old file versions retain their selected body
alternatives as well as their bytes.

```mermaid
flowchart TD
  E[Verified local input] --> P[Project exact evidence with sys.fs.epochs]
  P -->|missing close member| W[Commit input and fence current access]
  W -->|missing statement arrives| P
  P -->|earlier member validates through its own close| F[Commit member and install completed closed prefix]
  F -->|later close incomplete| W
  F -->|later close invalid| D[Retain higher policy and fence current access as damaged]
  P -->|complete selection| C[Commit input at next journal key]
  C --> I[Install head, rows, heads, indexes and tokens]
  I --> A[Acknowledge]
  R[Remount] -->|replay committed slots| P
```

#### Local signed delete receipt (GRDNDEL1)

A local delete slot starts with the eight ASCII bytes `GRDNDEL1`, followed
by a complete `GRDNEPC1` statement (kind 2) and its 32-byte local receipt.
The receipt names a positive physical grant and deleted File ID. The signed statement lists the observed File IDs.
The writer retains the encrypted group before committing this record. Replay
checks those IDs against the preceding local view and restores the original
entry metadata for retries. A recipient stores the ordinary verified statement
with a zero receipt. Existing journals can append the new local record after
any supported membership history. The maximum wrapped record is 65,576
bytes. A reader supporting only `GRDNEPC1` stops at the first `GRDNDEL1`.

#### Local signed move receipt (GRDNMOV1)

Prefix the same event and 32-byte local receipt with the eight ASCII
bytes `GRDNMOV1`. The File ID is the moved entry. This distinguishes a
retry from a close or delete with the same grant and request ID, even
for an unchanged binding. A kind-2 statement uses the existing signed
group format. Replay reconstructs the move from the prior view, including
any fallback placements and the deletion of the observed destination
leaf. A move onto itself without exclusive creation uses kind 3 with the
unchanged revision, as for an unchanged close. It creates no statement.

The limit remains 65,576 bytes. This is a local journal extension only.
Recipients still store the ordinary statement with a zero receipt. New
readers accept all earlier slots unchanged and can append to an existing
journal. Earlier readers stop at the first move receipt. There is no
rewrite or downgrade.

#### Local signed copy receipt (GRDNCPR1)

A successful import commits `GRDNCPR1`, the kind-2 `GRDNEPC1` event and
the same 32-byte suffix. The positive grant and request ID identify the
retry. The File ID names the first birth.
The receiver retains the verified bodies, their encrypted descriptors and
payloads, then the encrypted signed group, before committing the slot.
Replay validates the subtree births and any leaf replacement against the
preceding view, then restores the original root File ID and revision.
The size limit is 65,576 bytes. Earlier readers stop at this version.

## The binary cache

Init's default store (docs/kv.md 5) holds the binary cache of
docs/source.md 9 in root 0, a plain map of the pages above and not a
tree, so that the replicator leaves it alone (docs/kvr.md 3). A binary's
bytes are not in the map: each binary has a private Space of its own,
owned by this store, which its entry names. The cache and boot entries are told
apart by the key:

| key | value |
|---|---|
| `0x69` (`i`) and the binary's byte hash B, 33 bytes | a binary's entry, version 3, below |
| `0x69` (`i`), program code hash P and toolchain T, 65 bytes | a compiled row, version 2, below |
| `0x6a` (`j`) and B, 33 bytes | the same entry, for a binary that a [saved program](#saved-programs) keeps |
| `0x6b` (`k`) and a saved program's binding S, 33 bytes | its record, a version 4 slot header, 1,280 bytes |
| `0x70` (`p`) and a name of 1 to 240 bytes, no NUL | a pinned hash, 32 bytes: B, P or S |
| `0x72` (`r`) and the confirmed successor's 32-byte build binding | the previous confirmed [version 3 or 4 slot header](#the-boot-space), 1,280 bytes |

Only the boot owner writes the optional `r` entry. No PIN or PUSH
can supply it. A store without it has no retained choice. Older
collectors ignore the key and can reclaim the executables it names.
A return always checks the retained bytes before writing current.
Confirmation by the C owner of a source system clears any stale key
when good held an incompatible predecessor. This includes a packaged
system whose own init predates retention. At the index block cap,
an offline confirmation compacts the KV pages without a sweep and
refuses to add an entry if the index remains at the cap.

The `i` is the letter of a binary's earlier name, image; the byte is
stored, so it stays. The hash is SHA-256 of the binary's bytes, unkeyed. PIN sets
a named pin. A successful named START sets `app/<label>` to what it
[saved](#saved-programs). A start by the hash of a binary that this label did
not save pins those bytes alone. A disposable preview skips this step.
UNPIN removes either kind of pin.
A cell exiting leaves its label pin in place. A store holds 64 pins at most: init refuses a 65th, and a store
with more is not one init wrote, which init's collection and listing
refuse. A pin may name a hash the cache does not hold. A binary's entry,
32 bytes:

| offset | size | field | contents |
|---|---|---|---|
| 0 | 4 | version | 3 |
| 4 | 4 | flags | zero |
| 8 | 8 | size | positive byte length, subject to init’s loading limit (`INIT_BINARY_MAX`) |
| 16 | 16 | space | the id of the Space that holds the bytes, not zero |

The Space is `PRIVATE`, owned by the store's own space, and as many
blocks as the size takes. It holds the binary from its byte 0 and nothing
else: the store keeps a Space by the 4 KiB page, so the pages after the
binary's last cost nothing. Init makes it where a binary is stored, a
push or a build, writes the bytes into it as they come, and commits the
entry and the Space in one `COMMIT`, which is the Space's birth. Until
then the Space goes with init's handle to it, so a push that is refused,
or that stops short, leaves nothing in the store.

```mermaid
flowchart LR
  subgraph store["init's store, root 0"]
    e["i ‖ B → version, size, Space id"]
    r["i ‖ P ‖ T → tag, metadata with B, edges"]
    p["p ‖ name → hash"]
  end
  s["a private Space of the store:<br/>the binary's bytes, by the page"]
  e -- names --> s
  r -- "B" --> e
  p -- "B" --> e
  p -- "P" --> r
  s -- "Runtime digest in the binary header" --> rt["i ‖ R → runtime artifact's Space"]
```

The bytes are checked where it matters: init hashes what it reads from
an entry's Space, to fill a cell's binary object or a slot of the boot
space, and refuses the start or the stage, deleting the entry and
retiring its Space, when they are not the key's binary or the Space is
gone, shorter than the entry says or unreadable. A push of the binary
replaces an entry under its hash unless the entry's Space holds those
bytes, or init holds a binary object it filled from that Space, whose
bytes it hashed then. A value that is not as the table says is not an entry of this
version: init skips it when listing, refuses to start it, and a
collection deletes it. Collection follows the roots and edges below for
valid entries. After a named app exits, its last successful start is
still reachable through its label pin until the pin changes or is
removed. The running cell protects a preview's binary until it exits.

Init admits at most 511 initial RAM blocks less the 512 KiB minimum
page pool, 1,071,120,384 bytes. [The loader](../bedrock/cell.c) also
checks the binary's declared RAM. The existing 64-bit length, entry
version and v7 encoding stay unchanged. The binary takes at most 511
blocks in the transaction, leaving room for the cache index. A push
can still run out of device space, and loading requires a Memory object
charged to init's share.

An older init with the 160-block loading limit treats cached binaries
larger than 320 MiB as invalid. After a rollback, starting such a binary
or collecting the cache can delete its entry and Space even if the hash
is pinned. Keep the source or binary outside the cache for a later
rebuild or push.

The 65-byte compiled key selects this layout. Offsets are bytes.

| Offset | Bytes | Value |
|---:|---:|---|
| 0 | 32 | HMAC-SHA-256 |
| 32 | 4 | Version 2 |
| 36 | 4 | Flat binary size S, positive |
| 40 | 4 | Edge count N, at most 64 |
| 44 | 32 | SHA-256 of the executable bytes |
| 76 | 32 | SHA-256 required by the G root's `bedrock` declaration, zero for an ordinary program |
| 108 | 33 × N | One kind byte and 32 hash bytes per direct edge. Kind 1 selects a code hash at this row's T. Kind 2 selects a binary's entry by its byte hash. |

The row ends with its last edge. The executable is the binary whose
entry is under the hash at offset 44, the same entry a push of those
bytes makes, and a row keeps that entry through a collection. A listing
has such a binary once, as its program, unless a pin names its byte
hash, and a collection counts the binaries it deleted, not the rows. The tag
covers ASCII `garden-g2-cache-v2` without a terminator, the full lookup
key, and bytes 32 through the last edge, in order. Init authenticates
that binding before using either the executable identity or the edges.
It reads the executable as any binary, hashed on a fill, and checks its
size against the row and the code identity in its program trailer. A row
whose binary is damaged, another size or another program's is deleted,
with the entry when the bytes are not the hash's. The pin survives. A
tag mismatch, and a row whose binary the cache holds no longer, take the
build-on-miss path. The compiler's binary is at most 4 MiB
(`SYS_PROGRAM_SIZE_MAX`), and init refuses a result over 16,777,184 bytes
(`BUILD_BINARY_MAX`). Neither is the cache's bound. Init copies the binary
from the Memory that the compiler wrote it in and stores it in one commit.
[Build identity and key delivery](source-build.md)

Collection starts from pins, [saved programs](#saved-programs), boot slots, the previous header indexed by
good's exact binding, running and waiting cells, and the request being served. Published program targets stay live for their
catalog's lifetime. Code edges carry their parent's T through the traversal.

Each reachable flat binary names a runtime R at `SYS_BINARY_RUNTIME`.
A runtime built in [Source](source-build.md#selecting-a-runtime) or uploaded
by the host is another byte-hash entry, shared by all binaries
that name it. Init reads the first 64 bytes of each reachable binary from
frozen Memory or its private Space, including on a cold boot. It marks
the matching runtime entry by size and tag before deleting anything.
The same applies to an incoming binary if its push needs collection.
Runtime artifacts have no outgoing edges. The embedded version needs no
cache entry. These header checks determine retention only. Starting a cell
still verifies the complete bytes against both hashes and checks the ABI.

An app pin therefore keeps its runtime after exit, including across
desktop recovery and reboot. A start by bytes also stores the embedded
runtime, for a later Garden with another one. Moving or removing the last pin lets
collection reclaim both once no other root reaches them. The existing
entry layout and hash keys are unchanged. Init refuses a traversal over
4,096 distinct reachable keys before sweeping. A boot
without the trusted grant also refuses the sweep when compiled rows exist,
since it cannot authenticate their edges to other compiled or pushed binaries.

A collection deletes sixteen entries at a time, each sixteen in one
`COMMIT` that publishes the map without them and retires their Spaces.
So whatever stops the run, no Space is left that no entry names and no
entry whose Space is gone. The drop of a corrupt entry is the same
`COMMIT` for one. A value of this version's shape that is no valid entry,
its size past the limit for one, has its Space retired with it.

The first cache request may need to format an empty map. Init checks
that it can write block zero in this case. Opening an existing map for
reads takes no write reservation, even on a full device. Init prepares
the map's metadata and data blocks before modifying the cache.
When preparing the deletion or committing it with the map
would exceed the available capacity, init first retires the Spaces
alone, one `COMMIT` each. Each retirement needs 44 pages above the
floor. Init then deletes their entries in memory for the map's next
`COMMIT`. A batch of compiled rows or stale entries can have no Space
to retire. When the map still cannot be written, the sweep advances
past the batch and looks for later Spaces to retire. It revisits
deferred entries once with the same marks. A later collection can
continue once the store has reclaimed pages. A collection that deleted
binaries answers their count, though the map may not be written yet; one
that deleted none answers `SYS_E_FULL` while the device has no room to
retire a Space or to write the map, which the Spaces retired may be too
small to make. Only on that path can an entry be left whose Space is
gone: when the run ends before the map is written, by a crash or by a
halt on a device still full. Such an entry is listed and counted until a
start, a stage as Bedrock or init, or a push of its hash finds the Space
gone and drops it, or a collection deletes it, which a pin on its hash
prevents.

The cache has two caps. Its binaries together are at most 1 GiB, the sum
of the sizes in their entries. And the store itself, which holds the
entries, the rows and the pins, is at most 32 blocks in use, about
64 MiB. The caps refuse the writes that add, a binary stored and a pin,
and not a push of a binary the cache holds:
at a cap init collects, which compacts the store, when something may
have become garbage since the last collection (a binary that was
stored, a pin moved or deleted, a cell started from the cache that
ended, a pin or a push refused after its collection kept an entry
nothing else names), and refuses the write when the cache is still at
the cap, or when the collection itself was refused, for a slot of the
boot space it cannot read (below); the hash the request is about is kept
by that collection. Those caps exempt deletes, including unpins and drops
of corrupt entries. On a full device init can still unpin and collect.
The live pins occupy the front of the 64-entry table. Names awaiting
deletion follow them. Collection marks only the live pins along with
its other roots, so retiring an unreferenced binary can fund the index
write. An absent name opens no writer.

A binary stored is committed there and then, its entry and its Space in
one `COMMIT` without `SYNC`. A pin or an unpin takes effect in memory.
Init normally commits these changes with the next binary stored, at the
end of a collection, or at halt or exit. It applies pending deletions
before starting another KV writer or making a normal cache commit.

If an index edit fails after write admission, init aborts the KV writer
and commits the restored index alone to return the write grants. This
can publish earlier successful edits. If the failed edit was a batch of
unpins, the names remain absent from the live pins and pending in memory.
Init retries them before the next writer or normal commit.

The cache is derived from binaries that exist elsewhere, so a
crash or a killed VM loses what was pinned since, and what the Mac's
cache had not written, and costs a pin or a push again. A stage, an
activation and a `GOOD` commit the store with the boot space in one
transaction, with `SYNC`: a root's binaries are the first thing in this
store that must not be lost.

### Saved programs

A named start of a G program saves everything the program can start. Its
pin holds S, and the record under S is the [version 4 header](#the-boot-space)
of that choice: each program's P and B, its direct children as a mask and
the packed catalog of their blobs. The root, Bedrock, init and approval
fields are zero, since a saved program selects no system and has no
privileges. S is the header's own binding, so the key checks the record.

```mermaid
flowchart LR
  p["p ‖ app/album"] -- S --> k["k ‖ S<br/>P, B and children"]
  k --> a["j ‖ B of Album"]
  k --> e["j ‖ B of its encoder"]
  k --> c["j ‖ packed blobs"]
  a -- "Runtime digest in the header" --> r["j ‖ R"]
  e --> r
```

A start by the label's saved bytes opens that record. It reads no
compiled row and needs neither Source, the compiler nor the installation
key, so every child is the one that was chosen, however late it first
starts. A start by P still resolves the current build. When nothing can
build it, the label's record is used if its root has that P. `BINARIES`
shows the pin by its root's B, which is what a client starts.

**Publishing.** Init first writes a copy of every part under `j`: the
binaries, the packed blobs and the runtimes, Bedrock's own included,
which a later Garden may not have. A copy that is there already is read,
and written again when it is damaged, also when the same program is
saved again. The `i` entries stay as they are. One `COMMIT` with `SYNC`
then adds the record and sets the pin, before the start is answered. A
stop at any point leaves the previous pin whole. What was written before
that commit is garbage for the next collection.

**A missing part.** A start whose `j` entry of a part is gone or damaged
writes it again from the `i` entry when that one still hashes right.
Otherwise it answers `INIT_E_INCOMPLETE` (-45) and the console names
each binary it lacks, or the runtime when it has them all. The pin
stays, and a push of the same bytes or saving the program anew completes
it. A push checks both entries and writes each that is damaged or
lacking. When only the `i` entry has no room, the console says so and
the push succeeds, since the saved program is whole. An `i` entry that
nothing needs goes at the next collection. Nothing is ever started in
place of a missing part. A damaged record cannot say what it kept, so it
refuses the collection until its label is unpinned or started anew, and a
push cannot repair it.

**Older inits.** Every init since entry version 3 collects the keys that
start with `i` and passes over the others. It keeps a saved program and
cannot start it. What it reaches itself it finds under `i` alone, so the
two entries of a binary each have a Space, and neither is ever turned
into the other. A pin by hash and a stage write the `i` entry when only
`j` has the bytes, for the binary and its runtime. A pin by hash says
nothing of children, so an older init builds those again as it always
did.

**Collection** marks a saved program's `j` entries from its record, with
no compiler and no compiled row. An `i` entry stays while a pin by hash,
a slot in either bank or a compiled row that is kept leads to it. The
program's own row is kept while it runs, so the second copy goes with
the first collection after that. The count a collection answers has each
copy in it, as has the cache's limit of 1 GiB. A listing shows a binary
once. When the header of a copy cannot be read, the other copy's is read
and both stay, so that a start or a push can mend the damage. When
neither can be read, the collection is refused. It reads only the first
2 MiB of each, so it does not notice damage further in and can delete
the spare that would have mended it. During a request both entries of
what it names stay. Pins that name a P or a B are not converted, since a
hash does not say which build was meant. They keep the rows of every
toolchain that has one, and what those rows reach. A row of the current
toolchain whose binary is saved stays too, so that the next start from
source is still a cache hit. Its edges keep nothing.

**Holds.** Home keeps an installed program that has no cell the same way.
A `build_choice` with `BUILD_HOLD` on its
[preparation Channel](source-build.md#where-a8g-and-g2-meet) saves what
that program can start under the pin `offline/<H>/<D>`, both in hex, and
answers once it is on disk. A later open of H and D uses the hold before
it asks Source or a compiler. `BUILD_HOLD_STATUS` answers 1 for a complete
hold, 0 for none and -45 for one that lacks a part, builds nothing and is
answered while init is busy. It looks at entries, so a byte damaged on
disk shows at the next open. A new hold replaces an incomplete one or
leaves it alone. `INIT_RELEASE` deletes every hold of H. Like UNPIN it is
in memory until the next commit. Holds, labels and other pins share the
64 places of the pin table.

A program is pinned by hash as before, and the answer to its start says
that it is not saved whole, when it reaches over 16 programs and blob
catalogs or has a blob that cannot be packed. A hold of such a program is
refused. Large installed ranges are kept as their descriptors and come
from the running Garden, as at a boot.

## A persistent root's entry

A cell of a program in the app language keeps each persistent root
(docs/lang.md 3, "Persistent roots") as an entry of the tree (above)
that is root 0 of the cell's default store (docs/kv.md 5), the
instance's table, with the hash key and replica id the runtime derives
for that store (`cell_store_tree_key`), so that the replicator carries
an entry to another Garden and merges it by its clock (docs/kvr.md). A
commit makes root 0 a tree when it is still an empty root. The key is
the root's name relative to the namespace of the program's root
function, or its full name when the root lies outside it: words joined
by `.`, 1 to 510 bytes, `count` or `brush.size`. The last is the root's
name and the ones before it are namespaces (docs/lang.md 2, "Lexical"). A key that is no such name is no root's. A root with fixed layout stores its fixed bytes and live slice elements
in the entry. A root that grows or is sized at construction stores the id
of its object. Each entry has the following fields.

| offset | size | field | contents |
|---|---|---|---|
| 0 | 1 | version | 2 for an ordinary root, 3 for a schema with owned fields |
| 1 | 1 | kind | 0: the root's bytes follow; 1: its object's id follows |
| 2 | 2 | schema length | `s`, the length of the schema, 1 to 4,096 |
| 4 | 4 | size | the bytes after the schema and its padding, `n`: the root's for kind 0, at most 1,048,495 less the schema and its padding; 16 for kind 1 |
| 8 | 32 | schema hash | SHA-256 of the schema |
| 40 | s | schema | the root's schema (below) |
| 40 + s | | padding | zero bytes to a multiple of 8 |
| 40 + s', `s'` that multiple | n | value | kind 0: the root's bytes, laid out as the schema's type is (below); a `link` in it is 4 bytes, the offset from the link's own field to its target, 0 for `None`, and lands on a value of its type in these bytes, which the read checks (docs/lang.md 3, "Messages are flat"). Kind 1: the object's space id, 16 bytes |

For storage-kind selection, a `slice T` occupies 16 bytes aligned to 8.
A kind-0 value containing slices starts with its fixed layout. Visit live
fields in declaration order, array elements in index order and present
option payloads. Inline slices have their element count in byte 15 and
up to 15 bytes of elements followed by zero padding. A longer slice has
an unsigned eight-byte offset **from its own header**, a seven-byte
little-endian element count, and byte 15 equal to `0x40`. Its elements
begin at the next eight-byte boundary of the value. Alignment gaps are
zero and the value ends at the last live byte. This is the slice-message
layout with the entry's size limit. Readers check canonical offsets,
counts, element values and the exact end before exposing the value.

A start reads every root's entry before the program runs. A root 0 that
holds entries and is no tree, a store some other program wrote, ends the
cell then. No entry, or a tombstone, is the root's zero value, its
all-zero bytes, for a root of a fixed-size type; for any other, the
start makes its object (below) and puts its entry. An entry whose
version is unrecognized, whose schema runs past it, or whose kind is not the
type's ends the cell with a line that names the root, but for a
development start (`SYS_CELL_DISCARD`; docs/lang.md 3, "A development
start"): under it an entry of version 1 or of the other kind, or of a
schema the start cannot read the program's type from, gives the root its
zero value, and the entry stays as it was until the root's next commit.
An incompatible version 3 document stops the cell even in development mode,
preserving its owning fields.
Version 1, which held no schema and the code hash of the root's type
where the hash is, is not read: nothing was released (docs/lang_plan.md
A8c). An entry whose schema hash is the program's is read as one of the
program's own type: its size checked against the layout and, of kind 0, its value one of
the type, every `bool` 0 or 1, every enum's tag one of its variants,
every counted `buffer`'s length within its capacity, every link on a value of its
type. Of kind 0 and another schema hash, the schema is checked to be
what the hash says, parsed, compared with the program's and the value
checked by it and converted into the program's type by the rules of
docs/lang.md 3, "A type that changed", or the cell ends with a line that
names the root and what differs; bytes written as one type are never
read as another. `commit` puts the roots it names in one write
transaction, each entry at the transaction's clock with the root's own
schema, or, for a root whose entry had fields its program does not know,
with the union of the two schemas and those fields as the entry had
them, an object's id again with it, and commits the store's space with
every named object's space in one transaction with `SYNC`.

## A persistent root's schema

The shape of a root's type (docs/lang.md 3, "A type that changed"): a
node per type, in pre-order, its first byte its kind; integers are
little-endian, and a name is its length, 1 to 255, and its bytes,
letters, digits and `_`. The kinds are named in the program's words,
docs/lang.md 2, "Types":

| kind | node | after the kind byte |
|---|---|---|
| 1 to 11 | `int`, `byte`, `float`, `bool`, `i8`, `i16`, `i32`, `u16`, `u32`, `u64`, `f32` | nothing |
| 12 | `prog T` or `prog0`, 32 bytes | nothing beyond the code hash. The caller supplies the expected interface on use |
| 16 | `rec` | a count of fields, 2 bytes, then each field's name and its type's node |
| 17 | `enum` | a count of variants, 2 bytes, at least 1, then each variant's name, its count of fields, 2 bytes, and the fields as a rec's |
| 18 | `arr n T` | `n`, 4 bytes, at least 1, then `T`'s node |
| 19 | `buffer n T` | `n`, 4 bytes, at least 1, then `T`'s node |
| 20 | `arr T` | `T`'s node |
| 21 | `buffer T` | `T`'s node |
| 22 | `opt T` | `T`'s node |
| 23 | `link T` | `T`'s node |
| 24 | `packed T` | `T`'s node, an enum |
| 25 | `slice T` | the fixed-size element type's node. Elements exclude slices, links and owned fields. The header is 16 bytes aligned to 8 |
| 26 | a back reference | `k`, 2 bytes: the `k`-th rec or enum around this node, 0 the nearest; only under a `link`, which is how a type that reaches itself is written |
| 27 | `enum#u32` | a nonzero variant count, 2 bytes, then the variants described below |
| 28 | `obj T` | the payload type’s node. The value is a 16-byte space id, aligned to 8 bytes. Two zero words denote an empty field. |

For kind 27 a fieldless variant stores its name and its unique four-byte
tag. A variant with fields starts with a zero byte (an empty name length),
then stores its name, tag, nonzero two-byte field count and fields as in a
record. Existing fieldless schemas keep their encoding. A reader that
understands only the fieldless form rejects the zero name length.

Appending a variant or appending fields follows the ordinary enum
compatibility rules. Existing variants retain their names and tags.
A stored `int` can upgrade to a fieldless `enum#u32`. The reader checks
each live signed 64-bit value against the declared tags before writing its
four-byte tag in the new layout. On a normal start, a value outside that
set ends startup with its path and value and preserves the stored roots.
A long diagnostic gives the root key and abbreviates the path from the left.
The upgrade is one-way. An older program expecting `int` refuses the new schema.

```mermaid
flowchart LR
  old[Stored int] --> check{Value names a declared u32 tag?}
  check -->|Yes| stage[Stage the four-byte tag]
  stage --> commit[Publish at the root's commit]
  check -->|No| refuse[Report the path and value and leave the store intact]
```

A fixed-size root keeps its value in the table entry. A variable-size root
keeps it in an object. For example, a fieldless `packed E` is fixed-size.
Giving it its first payload changes it to a variable-size type, and
opening the old entry then fails the root-kind check. The original
program can still open the entry. An unpacked `E` can gain fixed-size
fields while keeping its value in the entry.
If a new field starts at zero and selects a live `enum#u32`, it needs a
declared zero tag whose fields also admit zero. An enclosing `opt` starts
at `None`.

A type's own name is in no node, so renaming or moving a type changes no
byte, and neither does `deprecated`. A rec or enum met again where the
walk is not inside it is written again in full, so that two programs
with one structure write one schema. A schema is at most 4,096 bytes and
64 nodes deep. The value of a schema is laid out as C lays out the type
on aarch64 with natural alignment (docs/lang.md 3, "What the compiler
settles"): a scalar its C type, a `bool` a byte, a `prog` 32 bytes of
alignment 1, a rec a struct of its fields, a rec of no fields one byte;
an enum a four-byte tag for `enum#u32` or a one-byte ordinal tag, followed
at the widest variant alignment by a union of the variants with fields,
each a struct of them. A fieldless enum occupies only its tag; an `opt` of a `link` the link, 0 its
`None`, an `opt` of any other a byte tag, 1 for a value, then the value
at its alignment; a `link` 4 bytes; `arr n T` `n` of `T`; `buffer n T` its
length, 8 bytes, then `n` of `T`; `arr T` and `buffer T` their length, 8
bytes, then the elements; `packed T` the enum cut at the end of its live
variant (docs/lang.md 3, "What the emitter settled"). `lib/schema.c`
lays it out, and the compiler holds that layout to C's by a static
assertion per type and field of every root.

## The vault's root

The vault's local item root, `kept`, contains a
version, four slots that hold the wrapped instance key, 64 ordinary or AP
rows, and 37 filesystem rows. The current record occupies 114,256 bytes.
The offsets of its fields, the labels
of its key derivations and both AES-256-GCM sealings are
[the vault's](vault.md#the-stored-root), and are part of this contract.
Reset first commits an empty root with version `0x80000001` and a new
instance key wrapped under the device secret that authorized it. After
unlock with that secret, the vault finishes retiring the old child and
clearing its credential journal before committing version 1 and serving
requests. A root whose version this vault does not know stays locked until the
person resets it. The Garden AP client keeps no root: its identity is a
row here. Ordinary programs’ rows use the same layout. Their compartment
derivation uses the separate domain documented in the vault key table.

Version 1 used 72,520 bytes. Version 2 appends 37 rows reserved for the
filesystem and adds sealed row kind 4 for membership keys. The original
64 rows, their offsets and their seals stay valid. The first write to the
filesystem compartment or of a membership key commits the row and version
2 together. Until then a version 1 vault can still open the root. After
that commit, a version 1 vault refuses to unlock it. When loading version
1, the vault starts with an empty filesystem compartment, including after
an older vault explicitly reset the instance.
[Membership items](vault.md#filesystem-membership-keys)

The first dual account credential commits version 3 and row kind 5 together.
The sealed row holds the account ID, the 16-byte classical account secret and
an independent 32-byte ML-DSA seed. An interrupted deposit leaves the previous
root or the complete new credential. Version 3 opens version 1 and 2 roots.
Further filesystem writes preserve version 3, so older vaults refuse to unlock
a root that has held a dual credential.

The authenticated local kind 3 identifies a deposited derive key in the
existing row layout. Account-marked rows use a separate root-zero KVT
in a PRIVATE child. The parent’s `locator` records phase (0 absent,
1 creating, 2 ready, 3 retiring), logical ID, physical ID and the issuing
compartment label used to reopen the sealed identity on device unlock. A
creating locator with a zero physical ID awaits allocation. The vault saves
the allocated ID before flushing the child and marking it ready. Its
`retirement` root records a pending credential transition, the slot to
keep, AP label and an optional sealed identity row. A zero slot with a
sealed row installs the first identity and preserves other provisional
slots. A zero slot without a row signs out and clears both slots.
[Account row format and derivations](vault.md#account-items)

The vault's default store is an ownerless PRIVATE labelled root. Its ID is
the first 16 bytes of SHA-256 over `garden private store`, a NUL, and the
vault's original role label. Init selects this root on vault starts.
The PRIVATE bit excludes it from id-only replication, and an ownerless
root cannot be opened through an owner handle. Ordinary default stores
use the separate `garden store` domain.

Init's C heap root points to two 232-byte NUL-terminated fields on its
first vault boot. The first keeps the vault's original role label across
binary paths and staged roots. The second holds the ordinary label whose
retirement is pending, or an empty string. Init clears it in the commit
that retires both ordinary roots. The AP account uses the stable role
name `gardenap`. Start with a fresh development disk for this layout.
See [vault compartments](vault.md#retiring-a-programs-stored-data).

## A persistent root's object

A root whose type is not fixed-size is a space of its own
(docs/lang_plan.md A8b), whose id its entry holds. The space is this
Garden's: the replicator carries the entry and not the space, so another
Garden's entry names a space that is not there. Its first 64 bytes are a
header, the root's schema follows (above), and the root's value follows
that at the header's offset:

| offset | size | field | contents |
|---|---|---|---|
| 0 | 1 | version | 2 |
| 1 | 1 | object kind | 0 for an ordinary root, 2 for a buffer owning slices |
| 2 | 2 | schema length | `s`, 1 to 4,096 |
| 4 | 4 | offset | where the value begins: 64 + `s` rounded up to a multiple of 64, plus 16 for kind 2 |
| 8 | 32 | schema hash | SHA-256 of the schema, as its entry's |
| 40 | 16 | table | the space id of the default store whose table names the object: the store the object belongs to |
| 56 | 8 | dead bytes | zero for kind 0. For kind 2, out-of-line element bytes allocated minus live element bytes |
| 64 | s | schema | the root's schema, as its entry's |
| 64 + s | | padding | zero up to the next 64-byte boundary |
| offset | | value | the root's value, laid out as the schema's type is (above), a variable-size value as docs/lang.md 3, "What the emitter settled", says: an `arr` or `buffer` without a count its length, 8 bytes, then its elements; a rec its fixed fields, then its one variable-size field; a `packed` value the enum's layout cut at the end of the live variant. A `link` is 4 bytes, the offset from its own field to its target, 0 for `None` |

Kind 2 has a 16-byte descriptor immediately before the value. All three
fields are unsigned little-endian integers. The first four bytes give the
offset from the value to its slice storage, the next four give the bytes
used there, including eight-byte rounding after each allocation, and the
last eight count allocated element bytes, excluding padding. The buffer
length and contiguous element headers grow below that split. At creation
the slice storage starts halfway through the usable run, measured from the
start of the object. Its persisted offset determines the boundary on reopen. An empty tail can
move into a smaller run before its first allocation.

Long slices use the same header-relative offsets and element counts as
entries. Replacing a long slice appends its new elements. The old extent
stays allocated, including when a buffer is trimmed. Startup and commit
check active headers and elements against the two regions and reject
overlapping live allocations. Commit records
the dead-byte count at offset 56. Startup checks it against allocated and
live bytes. Rewriting a compatible schema copies the live elements into
the new layout.

Version 1, with no schema and the value at 64, is not read: nothing was
released (docs/lang_plan.md A8c); a development start gives the root a
new object in its place, as below. The space has as many blocks as the
value has grown into, and may have more: a block the value grew into and
no commit wrote reads as zero, and the space keeps its count, since Bedrock
has no op that shrinks a space. All-zero bytes after the schema are the
type's empty value. A start that finds no entry makes the space under
the table, the default store, which owns it, writes the header and the
schema and puts the entry, and commits the space and the store in one
transaction without `SYNC`, so that the two reach the drive in one
flush and the space is born with it: the drive holds no entry naming no
object, and no object no entry names but a new one, which a start that
ends before its commit leaves and which goes with its handle or at the
store's next open ("Object 0", above; docs/lang.md 3, "Where it is
kept"). A start that finds an entry of the program's schema hash opens
the space by its id through the table and ends the cell with a line
that names the root when the space is not on this machine, which a
space made before objects had owners is too, since it has none to be
opened through, or its header's version,
offset, schema or table is not as above, or the value's lengths and tags
reach past the space's blocks, or past the root's run, the space slots
its blocks may be mapped at: a space larger than the run, which two cells
that hold the object growing the root at once can make, opens while the
value fits the run, since the blocks past it are never mapped. For kind 0 nothing else in
the value is checked at the start (docs/lang.md 3, "What an object is
trusted with").

A start that finds an entry of another schema hash rewrites the object
before any root is mapped (docs/lang.md 3, "A root that is an object"):
it maps the object whole, checks its header and that its schema is what
its hash and the entry's say, and compares the schema with the
program's. An object of a later form, or of one the rules refuse, ends
the cell and is left; a development start gives the root a new, empty
object instead, which the root's next commit names, and until then the
old entry and the old object stay as they were. One of an earlier form
is converted into a new space in the program's form, its header and
schema written, every length of the old value checked against the old
space's blocks, an `opt link` that lands on no value written as `None`
and a bare one the end of the cell; the entry is put again naming the
new space, and the two are committed in one transaction without `SYNC`
after all startup conversions and mappings succeed, with up to 16
retirements per transaction.
A refused schema leaves every entry in its previous form. A crash during
publication leaves completed batches in the new form and the remaining
roots in the old form for conversion. Each transaction retires its old
spaces when their records have bit 5.
The first rewrite of an older, unmarked space retains its allocation.
A program reading a bound namespace takes a snapshot and leaves the
source object under its original table.

## A persistent field's object

A document stores an `obj T` as two little-endian 64-bit id words. The
space is created under the document's table with cell provenance. Its
header uses the version 2 layout above with byte 1 equal to 1. Root objects use kind 0 or 2 as described above. The schema and its hash describe
the payload alone. The table id, reserved bytes, schema hash and payload
extent are checked when opening the child. The document's table entry
uses version 3 so that pre-A8f binaries reject it before inspecting the
storage kind, even on a development start. Documents without owned
fields retain entry version 2.

Converting a document preserves the ids of matching fields. Opening an
earlier compatible payload stages a new space in the current shape and
keeps the old id durable until the document commits. A later or incompatible
payload cannot be opened through the earlier type. Development reset of
an incompatible document with a recognized owning schema stops before
clearing its fields. An earlier compatible reader can edit a scalar and keep
later fields. When overlaying that edit on a retained schema, shortening a
counted buffer or dropping an active variant or option that may own a child
is refused. A later program can still reopen the original fields.

A replacement commit publishes the table entry, any containing object
root and the new child, and unlinks the former child in one generation.
A move within the table keeps the id and the object's owner. A restart
sees the selected durable generation in full. The store's dying list
handles the remaining reclamation. [Field operations](lang.md#owned-object-fields)

## The source graph

A key-value store that holds the source graph (docs/source.md 4) has
root 0 a tree (above) of objects and refs, and root 1 a plain map of
sessions, their conflicts and shared source. On the Mac the store is a file that `lang graph` reads whole
(docs/lang.md 2, "The source graph"): the store's pages from its first
byte, a whole number of blocks, at most `KV_BLOCKS_MAX`. In a Garden it
is the source cell's default store (`apps/source.c`; docs/source.md 4),
under the label `source` in every run, so that its id is one from boot
to boot and in every Garden.

A new store is made in this order: root 1 forked from root 0 while
root 0 is empty, which a fork of an empty root allows and which makes
root 1 a plain map; then root 0 made a tree (`kvt_init`) of branch
factor 32 with a hash key and a replica id that the embedder gives: on
the Mac random at the store's making, since that store syncs with
nothing; in the source cell the runtime's (`cell_store_tree_key`), the
key from the store's space id, so the same in every Garden, and the
replica id from the id and the store's identity. The source cell makes
the store before it first waits, in which the runtime may apply a batch
of the replicator's.

Root 0, the tree, holds two kinds of entry, told apart by the user key's
first byte:

| key | value |
|---|---|
| `0x6F` (`o`) and an object's hash, 33 bytes | the object: a kind byte and its bytes. The hash is SHA-256 of the value, unkeyed, so that two Gardens name one object alike whatever their trees' hash keys are |
| `0x72` (`r`), the writing Garden's replica id as 8 bytes, big-endian, and a ref's name | a commit's hash, 32 bytes |

Root 1, a plain map:

| key | value |
|---|---|
| `0x73` (`s`) and a session's name | the session entry below |
| `0x63` (`c`), a merge session's name, a zero byte, and SHA-256 of the conflict's subject byte and its full name, 32 bytes | the conflict entry below |
| `0x61` (`a`) prefix | reserved for retired local app data. Leave existing bytes untouched and ignore them. |
| `o` and a 32-byte source object hash | verified encoded source object, including its kind |
| `p` and a 32-byte function, constant or namespace root | one flags byte, bit 0 installed, bit 1 published |
| `q` and a 32-byte program root | on-demand run pin, version byte 1, at most 1,024 objects, 4 MiB and 1,024 members per source group |
| `r` and a 32-byte program root | on-demand run pin over any of those limits, version byte 2 |
| `R` | optional run checks for one KV transaction, below |
| `E` and a 32-byte v2 range ID | complete local v1 blob ID (32 bytes) for the author's explicit range export |
| `f` | the single pending inventory, version 1 or 2 below |

Pending inventory version 1 is the original value of 1–1,024 consecutive
32-byte hashes, requested root first. Keep writing it through 1,024 objects.
Version 2 has 1,025–16,384 such hashes, root first and the rest sorted
bytewise, followed by one version byte `02`. Both use the same key and
store format 7. Read version 1 in its stored order, including unsorted
inventories. Collection marks all its hashes. A retry writes a new
inventory before WANT, so END always compares this attempt's two sorted
tails. Older readers can still identify, drop or replace the pending root.
Their collector refuses a version 2 value or a pin beyond their walk
limits before sweeping.

Sharing looks in root 0 and then root 1. A receiver saves its inventory
before requesting payloads and keeps each complete, hash-checked object.
A new inventory replaces the pending one and collects cache entries from
the previous attempt that it no longer needs. Once the local binding and
root checks succeed, the pin transaction can clear that root's pending
entry. Both revisions read installed and published pins in the original `p`
format. Source reads both run pin versions. Systems that restore `q`
at startup cannot walk larger closures, so the separate `r` key keeps
those runs out of their startup scan. Earlier systems ignore both run
pin versions and `E`. Such systems can collect objects retained only by an
unknown run pin. On reopening, Source removes run-only pins whose
closure was collected or whose slot an older system filled. Installed
and published pins have priority, then version 1 runs, then version 2.
Run can fetch those revisions again. An on-demand pin requires verified v2
descriptors and complete v1 blobs. An installed pin also requires every
v2 chunk. At most 16 distinct roots are pinned. Removing
a root drops all its flags and its pending inventory.

Source can save the blob IDs it just verified in the same transaction
as an on-demand pin. The local `R` value starts with that transaction
number (8 bytes, little-endian), followed by up to 16 records. Each
record contains the program source hash (32 bytes), a one-byte count
from 0 through 60 and that many 32-byte Blob IDs. A trailing SHA-256
covers the transaction and records to detect corruption. A new run can carry
forward records valid immediately before its pin transaction. A full
map can omit the check. Opening a store never writes one.

Only a check matching the newest commit of the two live KV roots
applies. Compaction moves pages without changing those transactions.
Any intervening write to either root, including a sweep by an older
system, invalidates the set. Source checks pin records and slot priority
on every open. For a matching run-only pin it can skip the dependency
walk and use the recorded IDs to renew filesystem holds. An absent,
stale or malformed set requires the full walk. Launch, argument checks
and collection still resolve the program independently.

A [namespace pin](source-pack.md#namespace-roots) uses the same `p`
record with the hash of an existing kind-2 object. Its members carry
bound source hashes. Readers that only walk function pins can still
list and drop that hash, but report it as unavailable and refuse
collection before sweeping while it is pinned.

Collection traces the union of the pinned source graphs in one reader
snapshot. It marks object locations in scratch memory, including a cached
copy when the authored object wins lookup. A pending inventory can be
incomplete, so collection protects its cached objects after tracing the
pins. It deletes unreachable cache entries in one local transaction,
opening a writer only for the first deletion. A failed traversal or sweep
leaves the cache intact. [Source pack v2](source-pack.md)

A session's name is 1 to 64 bytes of `a` to `z`, `0` to `9` and `-`,
and a ref's 1 to 58 of them, so that `merge-` and a ref's name are a
session's name (docs/source.md 5). A Garden writes only its own refs. A
store whose root 0 is not a tree or whose root 1 is one is not a source
graph's, and is refused.
A write puts its objects and refs in one transaction of root 0 and the
session's entry in one of root 1. A write that advances a ref, a
commit, a fast-forward or an automatic merge commit, puts the ref's app
index in a transaction of root 1 right after the one of root 0 that
moved the ref, and before the session's entry, and a failed write of
the index fails the operation. They are made durable together by
whatever writes the store's space, on the Mac the file written whole
once a command has succeeded and in the source cell the space committed
with `SYNC` after the operation, so that a ref never advances without
its index.

An object is read by its hash and hashed when it is read: one that is
not its key's is refused, with the operation that read it. So is one
whose bytes are not exactly one of the kinds below, with a count out of
range, a name of no bytes or bytes after its end. A layout that changes
takes a new kind byte. All integers are little-endian, but the replica
id in a ref's key.

**Source references.** New namespace definition entries contain a source
hash. Kind 4 is a group of one or more definitions. Its body starts with a
32-bit member count. Members are sorted by full name. Each contains a
NUL-terminated full name, a 32-byte kind-1 text hash, a 32-bit dependency
count and that many pairs of NUL-terminated full name and 32-byte source
hash. Dependencies are distinct and sorted by full name. A zero target
identifies a member of the same group by name. Grouping definitions which
reach each other gives finite bytes to hash for recursive types.

A single member is named by the group's hash. In a group of two or more,
each member is named by a kind-5 object containing the group hash and its
32-bit zero-based member index. An earlier namespace entry naming kind 1
remains readable at its original hash. A source edit binds every
definition. An automatic clean merge preserves kind 1 when the base
and both heads contain only text definitions or are empty. Other clean
merges write bound definitions. Readers that understand kinds 4 and 5
can follow either history. Older readers can follow text-only commits
through their automatic merges and need an upgrade to read a bound tree. A tree mixing the two formats or containing a binding that
disagrees with its namespace is invalid. Earlier objects and commits
retain their original bytes.

**Definition text**, kind 1: its full form, as `lang full` prints it, the
comment lines with it and the line feed at its end. The identifier `use`
keeps its original spelling in stored text. Editable G quotes that identifier
with backticks after the word became a projection directive. So the object's
hash is the definition's text hash (docs/lang.md 2, "The two hashes").
In a text-only tree this object is read back as one definition of the name its
namespace gives it, and refused otherwise. One that is that definition
and not in its canonical full form, and lines of a comment that are not
as the canonical file writes them, are read as what they say: `lang`
writes neither, and the next write of their tree stores them in that
form, under other hashes.

**A namespace**, kind 2:

| offset | size | field | contents |
|---|---|---|---|
| 0 | 4 | comment | the bytes of the namespace's comment, 0 for none |
| 4 | 4 | entries | its definitions and free comments, 0 to 4,096 |
| 8 | 4 | children | its child namespaces and binaries, 0 to 2,048 |
| 12 | 4 | | zero |
| 16 | comment | | the comment's lines as its file has them in its canonical form, each `--`, its text and a line feed; not every line a bare `--`, which is no comment |

then the entries in their order, each one of

| tag | then |
|---|---|
| `0x64` (`d`), a definition | the length of its name, 1 byte; the name, 1 to 64 bytes, a lower word or an upper one (docs/lang.md 2, "Lexical"); its source hash, 32 bytes (its text hash in older entries) |
| `0x63` (`c`), a free comment | the length of its lines, 4 bytes, at least 3; the lines, as the comment's above |

then the children in the order of their names' bytes, each a tag, `0x6E`
(`n`) for a namespace or `0x69` (`i`) for a binary (the letter of its
earlier name, image), the length of its
name in 1 byte, the name, 1 to 64 bytes as a namespace's, and 32 bytes:
the child namespace's hash, or for a binary the content hash it holds
(docs/source.md 8). The mirror stores the binary digest as 64 lowercase hexadecimal
digits and a line feed in `<name>.binary.g`. The build generates `src/c/` from
the current target's C programs. No two
definitions of a namespace share a name, and no definition and child
do. The mark a file has at its top when the namespace has no comment
and begins with a heading is not stored: it is what an empty comment
before a `c` entry is written as. A namespace that holds no comment and
no entry is an empty file's when it has no child, and a directory's
alone when it has one. The empty namespace is 17 bytes, the kind byte
and sixteen zeros: an empty tree's root, which a session on a ref with
no commit begins with. A directory that holds no namespace's file is
not stored.

**A commit**, kind 3:

| offset | size | field | contents |
|---|---|---|---|
| 0 | 32 | root | the root namespace's hash |
| 32 | 8 | clock | the tree's clock of the transaction that wrote it (docs/kvt.md); zero for an automatic merge |
| 40 | 1 | parents | 0, 1 or 2 |
| 41 | 1 | author | its bytes, 0 to 255 |
| 42 | 2 | | zero |
| 44 | 4 | message | its bytes, 0 to 65,536 |
| 48 | 8 | generation | 1 with no parent, else 1 + the largest of the parents': a function of the parents, which a merge's walk to the base goes by (docs/source.md 5) |
| 56 | 32 × parents | | the parents' hashes, the lower first |
| | author | | whatever the caller says it is: nothing checks it |
| | message | | |

A commit with no parent whose generation is not 1, or with parents whose
generation is less than 2, is refused where it is read; a merge's walk
refuses one whose generation is not 1 + its parents' largest.

**A session entry**, 105 bytes and its ref's name:

| offset | size | field | contents |
|---|---|---|---|
| 0 | 4 | version | 2 |
| 4 | 4 | flags | zero |
| 8 | 32 | base | the commit it was opened on or last committed, or for a merge session the ref's head it merges into; zero when the ref had none |
| 40 | 32 | root | its working root namespace |
| 72 | 32 | other | the commit a merge session merges in; zero for a session that is not one |
| 104 | 1 | ref | the length of the ref's name, then the name |

**A conflict entry**, one for each conflict a merge session holds
(docs/source.md 5), 100 bytes and the full name. The full name is hashed
in the key because it can be 584 bytes, eight namespaces and a name, and
a key holds 511; the zero byte ends the session's name, which never
holds one, so that the conflicts of one session are the keys from its
prefix on and no other's.

| offset | size | field | contents |
|---|---|---|---|
| 0 | 1 | kind | 1: both heads changed it, differently; 2: one changed it and the other deleted it; 3: rebound, the merged tree reads it otherwise than the text the merge took |
| 1 | 1 | subject | 1: a definition; 2: a namespace's comment; 3: a binary leaf. Comments and leaves use kind 1 or 2 |
| 2 | 2 | name | the full name's bytes, 1 to 584; 0 for the root namespace's comment |
| 4 | 32 | base | the hash of the base's representation, zero for none |
| 36 | 32 | ours | the hash of the representation in our input head, zero for none |
| 68 | 32 | theirs | the hash of the representation in the other input head, zero for none |
| 100 | name | | the full name: `scene.put`, or a namespace's, `tests.clicker` |

Each side supplies its own hash. A definition supplies its text hash, a
binary leaf supplies its executable content hash, and a namespace replacing
a binary supplies its namespace object hash. When a C rebuild conflicts
with a G port, the subject follows the representation kept in the session,
1 for the G definition or 3 for the C binary. A deleted side contributes
zero. Importing the selected mirror or deleting the conflicted name resolves
the conflict.

A comment's text hash is SHA-256 of its lines as the namespace object
holds them, and zero means no comment. A rebound definition's three
hashes are its name's texts as for any definition; what it reads as now
is the session's own text.

Root 0 retains every authored object, including objects from an aborted
session (docs/source.md 4). An abort deletes the session entry and its conflicts. The pages a write copies are the
key-value store's, which a compaction reclaims (docs/kv.md 4).

## Independent foundations

The [headless recovery loader](running.md#independent-foundation-recovery)
reserves a private ownerless Space with the first 16 bytes of SHA-256
of `garden foundation` including its NUL as id. No cell can open it.
It has 321 sparse blocks. Block zero starts with `GRDNAB01`, then a
little-endian 64-bit attempt count, a 64-bit confirmed bank index
(0 or 1) and two 52-byte descriptors. A descriptor holds a 32-byte
digest and five little-endian 32-bit byte lengths. Zero means absent.
The rest of the block is zero. Bank 0 begins at block 1 and bank 1
at 161. Each reserves 32 blocks per file for Bedrock, launcher, first
cell, compiler and catalog in that order. Hash the bytes of
`/proc/version` and each file separately with SHA-256, concatenate
the six raw hashes in order and hash again for the pair digest.
The installer must separately verify the shared kernel and loader.

An approval is SHA-256 of the 16-byte store identity, 128-byte
selection and candidate digest. Commit the incremented count before
starting a trial. Reserve space for a complete replacement, leaving
room for the root and selector to write. Replace the descriptor and
all five files in one transaction, discarding unused tail blocks.
Restore and verify the bytes and the Bedrock reader range before
flushing that transaction. Hand off by executing the restored Bedrock
inside that set. It verifies the digest again. Flush the first cell's committed work
before committing the new default. The G4 slots below are independent
of these banks. A reset discards the pending decision in RAM.

## Shared Pi desktops

The [paired trial](running.md#sharing-edits-between-two-pi-foundations)
uses a separate device container. Version `GRDNDS01` prefixes a 1 GiB
version 7 volume with 8192 bytes. A legacy reader sees neither front
superblock. Bedrock only accepts this container with an explicit
`desktop=` digest and verified manifest, on the fixed shared
SD path or the preparation VM disk. It never formats it.

| Byte | Length | Value |
|---:|---:|---|
| 0 | 8 | ASCII `GRDNDS01` |
| 8 | 32 | SHA-256 of the 260-byte build grants |
| 40 | 64 | Two distinct image digests in A, B order |
| 104 | 32 | SHA-256 of bytes 0 through 103 |
| 136 | 8056 | Reserved, written zero |

The trusted host hashes `GRDNPI01`, the binary SHA-256 digests of
the kernel and archive, and the trimmed command before appending
` desktop=<digest>`. It verifies these files again before selection.
Firmware supplies that digest. This relies on trusted firmware files.
Bedrock checks its own executable against the grants and rejects a
foreign Bedrock, packaged root or different first cell before dispatch.

The first 16 bytes of the header digest identify a protected six-block
boot Space. Only explicit provisioning creates it. WORDS selects A
(bit 5, blocks 0–2) or B (bit 6, blocks 3–5). Both use the slot layout
below. Each bank rotates its own previous header under the uppercase
byte `A` or `B` plus the successor binding. The original three-block
Space and `r` entry stay inactive. Attempts and confirmation affect
only the selected bank. Before sweeping, init must read both banks,
including both previous headers, retaining the union of their build
dependencies. All other data stays on the same volume. Use only with
mutually compatible writers. Keep an isolated copy for recovery from
an incompatible change or corruption of shared data.

## The boot space

A raw space of three blocks (docs/source.md 9), no key-value page in it.
Its id is the first 16 bytes of SHA-256 of the 12 bytes `garden boot`
and its NUL: a heap's derivation with an empty path. Bedrock creates it with
three blocks when the store has none, at a boot from it and at a test
run with an init, gives init a capability to it with READ and WRITE
(the capability of `SYS_BOOT_WORDS`, cell/sys.h), and refuses `SPACE_OPEN` of its id to
every cell but the replicator, which inspects the boot space and gets READ
alone, since whoever writes it chooses the Bedrock binary that runs as PID 1.
Block *k* is slot *k*: 0 **current**, the root a boot with no binary
boots; 1 **good**, the one it falls back to; 2 **trial**, the one a
stage writes. A slot, `struct sys_boot_slot` and the two regions after
it:

| offset | size | field | contents |
|---|---|---|---|
| 0 | 8 | magic | the bytes `GRDNSLOT`, the integer `0x544F4C534E445247` |
| 8 | 4 | version | 2 |
| 12 | 4 | state | 0 empty, 1 a root |
| 16 | 4 | attempts | the boots of this slot as current that Bedrock counted since it was written: 0 to 2, see below |
| 20 | 4 | line_len | the line's bytes, 0 to 1,023 |
| 24 | 8 | bedrock_size | the Bedrock binary's bytes, 1 to 1,044,480 |
| 32 | 8 | init_size | init's binary's bytes, 1 to 1,048,576 |
| 40 | 32 | root | the root's hash, below |
| 72 | 32 | bedrock_hash | SHA-256 of the Bedrock binary |
| 104 | 32 | init_hash | SHA-256 of init's binary |
| 136 | 120 | | zero |
| 256 | 1,024 | line | the line, its bytes then NUL to the end of the field |
| 1,280 | 2,816 | | zero |
| 4,096 | 1,044,480 | | the Bedrock binary, zero after its size |
| 1,048,576 | 1,048,576 | | init's binary, zero after its size |

The table above is the **packaged slot, version 2**. A **local G source
slot, version 3**, uses the same block, binary regions, state and
attempt counter. Its identity at byte 40 is the full root source hash.
The role-line length is zero. The fields below replace the reserved
bytes and line of version 2.

| Offset | Bytes | Source slot contents |
|---|---|---|
| 136 | 4 | Program count, 1–16 |
| 140 | 32 | Build binding checksum |
| 172 | 84 | Zero |
| 256 | 1,024 | Counted pairs of 32-byte code hash and 32-byte artifact SHA-256, root first, then its dependencies. Unused pairs are zero. |

The checksum is SHA-256 of the nine bytes `GRDNBOOT3`, source hash,
Bedrock digest, inline first-cell digest, little-endian program count and the
counted pairs in order. Source and the local SDK establish provenance
at staging. The boot space protects the resulting record. Bedrock
checks the checksum and both inline binaries before executing the slot.
For a G program init checks the cached executable's code trailer.
Only a non-root content leaf uses the artifact SHA-256 for both hashes.
A service leaf must be the verified Source binary. The slot's own init
checks its bytes before the service starts.

For a version 3 C first cell with reachable blob constants the final pair names
the [public catalog](source-build.md#executables-with-blob-constants)
by its digest in both fields. This consumes one of the 16 entries.
Init recognizes the catalog by its magic after checking the digest.
It cannot serve as Source. Earlier slots keep their original inline
first cells and image requirements. The collector already marks each
pair's second digest, including those in the previous confirmed header.
Current inherits confirmation only when good holds the same build binding.
A rebuild under the same source hash can therefore use the ordinary attempt
budget and fall back to the earlier build.
Version 2 slots keep
their existing hash, checks and bootstrap binaries. An older Bedrock
refuses a version 3 slot. Boot a disk containing a source current with a
version 3-capable image.

**Version 4** retains the prepared selection in the same 1,280-byte
header. Only versions 4 and 5 assign these bytes.

| Offset | Bytes | Selection fields |
|---|---|---|
| 172 | 32 | Sixteen little-endian 16-bit masks. Bit j in mask i names direct dependency j of entry i. |
| 204 | 1 | One if the final counted pair is a packed catalog, otherwise zero |
| 205 | 51 | Zero |

The count still includes the optional catalog. The graph excludes it.
New selections for either first cell retain one such pair whenever
the verified manifests name blobs. Earlier G slots keep their inline
bootstrap and its original requirement for image assets.
Entry zero is G code. A pair with equal digests is exact content and
has no outgoing edges. The catalog also has equal digests and cannot
be an edge target. Code identities are unique. Every program after the
root must have been reached from an earlier row. Back edges and self
edges are allowed. Unused pairs and masks are zero.

The checksum uses the version 3 field order with domain `GRDNBOOT4`,
followed by the one-byte catalog flag and the counted masks, including
the zero catalog mask when present. This binds kinds, order and all
direct sets even when changing an edge leaves the reachable set intact.

**Version 5** is version 4 with an approval in 32 of its zero bytes. Its
checksum is version 4's, so a build has one binding in both.

| Offset | Bytes | Field |
|---|---|---|
| 205 | 32 | Approval |
| 237 | 19 | Zero |

The approval is HMAC-SHA-256 under the installation key over the 18
bytes `garden-selection-1`, one kind byte, the 16-byte installation
identity and the 32-byte build binding. The kind is `p`, prepared, or `c`,
chosen. Init writes the first at `STAGE` and the second at `CHOOSE` or
`ACTIVATE`, in the slot's own commit. While good is approved under this
key, both refuse with `INIT_E_UNTAGGED` (−43) a selection of init's own
that has neither. Otherwise they copy it as it is, and it gets no
services. A copy of the header keeps its approval.
[What the approval permits](system.md#approving-a-system-on-one-instance)

The approval is outside the checksum, and Bedrock does not check it. Init
stages version 5 only. It reads a version 4 slot as a selection without
an approval, whose stored init runs it as before. An older Bedrock
refuses a version 5 slot by its version, and an older init's collection
deletes nothing while it meets one. Use a version 5-capable image to boot
a selection staged by one.

Attempts stay outside the checksum. Previous headers require the same
version and both inline digests. The stored Bedrock and first cell run
older slots with their original encodings. No reader reconstructs
dependencies for a version 3 list. Use a version 4-capable image to
select a version 4 slot.

A slot never written reads as zero, and is empty. **The packaged root's hash** is
SHA-256 over the 8 bytes `GRDNROOT`, a 4-byte version 1, the Bedrock
binary's hash, init's, the line's length as 4 bytes and the line's bytes
without the padding. **The line** is words one space apart, each a role
and the SHA-256 of the binary init starts for it, 64 lowercase hexadecimal
digits: `compositor=`, `gateway=`, `replicator=`, `source=`, `gpu=`,
`home=`, each at most once, the gateway required; the six with their
hashes are 435 bytes. An AP desktop additionally names `quic=` and
`gardenap=` together, with `source=` present. The QUIC provider occupies the
replicator slot and Garden AP takes slot 6. The optional `clipboard=`
role names the session clipboard service in slot 7. Its offers live in RAM. A root that names `gardenap=` also names `vault=`, the [vault](vault.md), in slot 8. Other roots may name the vault for ordinary programs. `vault=` came with no new version, and unlike `gpu=` it is required: this init refuses an AP line from before it, one with `gardenap=` and no `vault=`. Such a root still boots with its own init. While it sits in a slot, this init cannot read that slot whole, so the cache's collection deletes nothing and a push into a full cache is refused, until an activation replaces it. Optional `fs=` and `fsclient=` roles take free slots after the fixed roles. A root with `fsclient=` also names `fs=`. A root can omit both. An optional `llm=` names the [llm cell](llm_plan.md), which needs `fs=` and `gpu=`, and takes the free slot after every other role.
An AP root may also name `replicator=` to run an ordinary KVR cell on AP. It takes the lowest free slot after the filesystem roles. The optional `storeowner=` fixture takes the next free slot and requires both AP and KVR. The raw-link replicator keeps its peer port and slot 2. [Selected-store boot](kvr.md#booting-the-packaged-pair)

An AP root built when Mac console port 6 carried the account profile needs
the runner from that build,
including when selected as `good` or by `system=`. The stored root runs its
own Bedrock and init. To update a named development disk, boot that
same disk with the new binaries on the command line, stage the new AP root,
and activate it. Keep the matching earlier runner to boot an earlier AP
root. The standalone app pairs its starter disk with its bundle version.
[Disk versions](vzrun.md#9-gardenapp-by-itself)

Earlier roots keep their slot
numbers and hashes. The binaries the line names live in the binary cache, above, whose
collection keeps every hash a slot names, and deletes nothing when it
cannot read a slot whole. `gpu=` came after the other
four, with no new version: a line without it is read as before, an init
from before it refuses a line that has it and a Bedrock binary from before it
makes no ring for one, so a root that pairs either with a GPU cell ends
at its init's start. `home=` came after it the same way: it names the
binary that is on screen when nothing else is (sys.home), which init
starts under the label `home`. A root with `home=` and `gpu=` can
give Home the display directly. A root that also names `compositor=`
starts Home as its scene client. Both paths use the same stored label,
root line format and boot slots. Init watches Home in either role.
A fault in the display owner starts desktop recovery. Init waits for
its loans, then restarts the owner and its scene clients. If the
replacement fails during startup, the run ends. A fault in a separate
Home client also ends the run. Init reserves the Home label and refuses
`garden stop` for a running Home. A clean Home exit lasts until reboot.

A word added with no new version is a line an earlier init cannot read.
An init from before `home=`, and one from before `gpu=`, kept such a
slot's Bedrock and init at a collection and took what its line names for
garbage: run on a store whose other slots hold a later root, by
`system=`, an activation or an earlier checkout, its collection deletes
that root's binaries, and the root does not boot until they are pushed
again. This init's collection refuses there, `SYS_E_INVALID`, and so
does one that meets a slot of another version; the earlier ones cannot
be mended from here. Whether the next word comes with a new slot
version is not decided.

**What Bedrock checks** before it trusts a packaged slot, each a refusal that says
which: the magic, the version, the state; both sizes at least 1 and
within their regions; the line's length below 1,024 and its bytes,
before it no NUL and after it all NUL; SHA-256 of each binary equal to
its hash; the root's hash equal to the hash of the three, and to
[`packaged=`](system.md#approving-a-system-on-one-instance) when the
kernel's line has that word. A slot that
fails any is not a root, and nothing of it runs. Bedrock reads no other
field of a slot, and of the line only whether a word begins `gpu=`: for
such a root it opens the GPU port and makes the GPU ring, which it
gives init (docs/m7.md 4), and for no other, since only a GPU cell
uses the ring. Init parses the line, reading it from the slot that
Bedrock's `WORDS` names.

Version 2 replaced version 1, whose line was at most 231 bytes, before
anyone kept a root that could not be staged again from the binary cache.
A slot of version 1 fails the version's check: it is no root, so a boot
with no binary that finds one in current powers off, and a collection
no longer keeps what only it names. `garden stage` and `activate` write
the root again as version 2, with the hash it had, since the root's
hash does not cover the slot's version. Version 1's shape is in this
file's history, not here.

**Who writes what.** C init normally writes a slot whole: `STAGE` the trial from
binaries in the cache, after hashing them; `ACTIVATE` a copy of trial,
good or current into current with attempts 0; `GOOD` current into good,
both with attempts 0 (cell/init.h). Init prepares every destination
before changing any slot. On refusal after admission it restores the
old bytes and commits the boot space alone to release the reservations.
C init commits the boot space together with its store with `SYNC`.
On confirmation between distinct source builds with identical Bedrock
and C init binaries, this commit replaces the previous entry with the
old good header under the new binding. Until that commit the earlier
good and its own previous choice stand. A [return](source.md#staging-and-boot)
writes only current's header after comparing both full blocks.
A live `CHOOSE` also writes only current's header. Current must still
match good and the trial must use the same checked Bedrock and init
as the running build. Good and trial stay intact through selection. Only readiness rotates good
and the previous choice again.

The [offline G first cell](system.md#two-handoffs-and-one-confirmation)
only confirms. It commits current and good together with `SYNC` on the
boot Space alone. It never edits the cache. On refusal it ends with
the only live grant, abandoning any pending writes.
Bedrock writes one field, current's attempts, and
only while current is **on trial**. It compares packaged root hashes or
source-slot build bindings to identify the build good holds.
At a boot from a current on trial it adds one and commits with the flush
before anything of the slot runs; with attempts already 2 it boots good
instead and counts nothing, and so it does when the store has no room
to count, since an uncounted boot of a root that fails would be
restarted for ever. The count chooses between current and good and
nothing else: when good holds no root, never declared or a slot that
fails its check, current is all there is and Bedrock boots it, saying so,
with its attempts spent or uncounted; a root that ran is not refused for
want of another. A current whose root good holds was declared good: its
boots are not counted. When the init of a current ends, Bedrock restarts
only if good held another root to reach when the slot was chosen, and
powers off otherwise. For a source boot it checks good again at exit.
If good holds the running build, the system can finish immediately after
reporting readiness without a restart.

On the installed Pi panel, a counted source trial with a fallback
also restarts if still unconfirmed after 20 seconds. Each restart
closes the SD store and stops the local services before executing
Bedrock again. After both attempts, init running good can restore
its own checked header to current on readiness. This requires the
same foundation, exhausted current and a live display. The trial
slot, previous build and source refs stay intact. An explicit
`system=` boot never performs this repair.

A life that made the GPU ring (`gpu=` or a source root with a GPU
port) first has `vzrun` give the ring back,
since the next life's pool is on the memory `vzrun` maps (docs/m7.md
4), and powers off where it would restart when `vzrun` does not within
two seconds, saying so: the next boot boots the boot space as a restart
would have, and an activation from such a life is completed by that
boot and a `GOOD`.
`system=<root>` counts no attempt. A source hash, or a build binding,
must name one build among the slots, as for `ACTIVATE`, which answers
`INIT_E_BUILDS` (−44) otherwise. Equal copies start from trial, then
good, then current. For a packaged hash it prefers current, then good, then trial.
