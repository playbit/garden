# K1 to K3: the key-value store

Status: K1 built, every acceptance criterion of section 8 met; K2 and K3
are docs/kvt.md and docs/kvts.md. The normative design is
docs/project.md section 5 (spaces are bytes first, structure comes on top)
and docs/concurrency.md 5.1 (structured objects merge by record, raw ones
whole, last committed wins), whose open question this document settles.
The precedents are LMDB for the store and Playbit's kvdb
(`~/playbit/archipelago/playbit/kvdb`, its README and `src/`) for the tree
and the sync; this design mirrors them and shares no code with them.
Section 10 lists the decisions.

## Goal

An app keeps an **ordered map** of byte keys to byte values in a **store**,
with transactions that are atomic, isolated and durable, inside a space of
M2's. The store is a library in the cell runtime: every read and every
write is memory, and durability is the space's `COMMIT`. Read
transactions, write transactions, savepoints inside them and **forks** of
a whole store cost nothing beyond the pages a transaction changes, because
a committed page is never modified. The store stays bounded whatever the
edit count. The same source compiles on the Mac, where a model test runs
on every build under ASan and UBSan.

K1 is the store. K2 puts kvdb's Merkle tree on it, so that two forks diff
and merge by record. K3 syncs stores between Gardens over a transport, so
that cells on different machines share one logical workspace
(docs/concurrency.md 5.1).

Observable, K1: `tests/kv` keeps its entries from boot to boot and earns
every refusal; `tests/notes` commits a note, its photo space and the heap
in one store transaction; `_build/kvtest` passes under the sanitizers;
`tests/kvbench` says what a small transaction costs in blocks written.

## Scope

- **A library over one space.** `lib/kv.c` is freestanding C11 with no
  I/O: it is handed a mapping of blocks and grows it through one function
  the embedder provides. In a cell the mapping is a space and the embedder
  is `cell/kv.c`; on the Mac the mapping is a buffer and the embedder is
  the test. `sv` never reads a store, and `cell/sys.h` gains no op.
- **A copy-on-write B+tree** of 4 KiB pages inside the store's 2 MiB
  blocks, every new page at the frontier (section 3), so that a small
  transaction dirties two blocks and not a block per page.
- **Roots.** A store holds up to `KV_ROOTS_MAX` roots; a read transaction
  pins one, a write transaction replaces one, a fork is a new one sharing
  every page. Names are the app's business.
- **One cell maps a store, with WRITE** (decision 8). A store is named
  from the heap by its space id, as a photo is (docs/m2.md 6), or is the
  cell's **default store**, which `sv` names by the cell's name, the binary
  path or label it was started under as it names the heap, or a named
  spawn's own, and gives in the boot info (section 5, decision 13).
- **Compaction copies every root** into fresh blocks and frees the rest:
  no free list, no reference counts (decision 3). It runs when the app
  says, with no transaction open.
- **Out of K1:** readers in another cell (they need a mapping at the
  committed revision, docs/hypercell.md 2); stores of more than
  `KV_BLOCKS_MAX` blocks, which the block pool no longer bounds since
  `sv` loads a block at its first access and evicts clean ones
  (docs/project.md 10); per-block compaction and page reuse under open readers; the inspector's reading of a store (M6
  lists spaces, not their structure); typed records, a schema and the
  language's `persist` roots over the store; values over `KV_VALUE_MAX`,
  which are spaces; the tree, the clocks and the sync of K2 and K3; the
  Pi.

## 1) The model

```mermaid
flowchart TB
  R0["root 0, the main tree"] --> B["branch pages: a lower bound of each child but the first"]
  R1["root 1, a fork: shares every page it has not changed"] --> B
  B --> L["leaf pages: keys, inline values, overflow runs"]
  L --> P["pages of 4 KiB, numbered from the space's start#59; page 0 is the meta page"]
  P --> BL["blocks of 2 MiB, 512 pages each#59; the frontier block takes every new page"]
  BL --> SP["one space, mapped whole by the cell at a reserved run of slots"]
  SP --> ST["sv: a revision per dirty block at COMMIT (docs/store.md)"]
```

- **A store** is a space of at most `KV_BLOCKS_MAX` blocks, mapped whole
  by the cell at a run of slots reserved for it (section 5), so that the
  mapping is contiguous and a page number is an offset: page *p* is at
  the base plus *p* × 4,096. Page 0 is the **meta page**; every other page
  is a branch, a leaf, part of an overflow run, or free. Nothing in a
  store is a pointer, and nothing persistent holds the base: the base is
  per cell and per run.
- **Keys** are 1 to `KV_KEY_MAX` bytes, ordered bytewise as unsigned
  values. **Values** are 0 to `KV_VALUE_MAX` bytes: inline in the leaf up
  to `KV_INLINE_MAX`, in an **overflow run** of consecutive pages above
  it. A value larger than that is a space, named by its id in the value.
- **Roots.** The meta page holds `KV_ROOTS_MAX` root entries, each the
  page number of a tree's root, 0 for an empty tree, with the transaction
  that last committed it. Root 0 exists from the format on; another root
  exists from its `kv_fork` to its `kv_root_drop`. Every tree is a
  B+tree: branches hold a lower bound of each child but the first, leaves
  hold the entries, and every leaf is at the same depth.
- **Committed pages are immutable.** A write transaction copies every
  page it changes to a fresh page at the frontier and never writes a page
  it did not allocate itself in this transaction; the roots it does not
  write are untouched. So a reader pinned to any root sees exactly what it
  pinned, for as long as it holds the pin, and a fork is one word that
  points at the same root page. The store's state is the meta page: a
  transaction becomes real when `kv_commit` writes the root's new page
  number and the frontier into it, and nothing else in the store changes
  meaning when it does.
- **The frontier** is the next page to allocate, kept in the meta.
  Allocation is linear: within the frontier's block, then the lowest block
  the free bitmap marks, then a block the space grows by, up to
  `KV_BLOCKS_MAX`. So the pages a transaction may write in place are the
  ones at or past the frontier it began with, in that frontier's block,
  and every page of a block it took since: a comparison and a bitmap of
  blocks, rather than a comparison with the frontier alone, because the
  frontier takes the lowest free block and so moves down after a
  compaction, past live pages. An abort is the frontier set back, and a
  transaction's pages are in one or two blocks. Nothing frees a page;
  compaction frees blocks (section 4).
- **One writer and `KV_READERS_MAX` readers** at a time. Readers pin a
  root's page in a table in RAM, never in the store: a reader does not
  survive a boot, and the format does not know one existed.
- **Durability is the space's.** `kv_commit` writes memory. The app calls
  `cell_commit` on the store's handle when the drive should have it, with
  whatever other spaces belong in the same transaction, the heap among
  them, with `SYNC` or the event as docs/m2.md 3 says. Several
  `kv_commit`s before one `cell_commit` share the frontier's block and
  block 0: one store transaction of two blocks, however many there were.
  The library never calls `COMMIT` (decision 5).

## 2) The pages

This section is the compatibility contract, in docs/store.md as "The
key-value store" (acceptance 1). All integers little-endian, sizes in bytes.

### Constants

In `lib/kv.h`, each with its reason there as here.

| name | value | why |
|---|---|---|
| `KV_PAGE_SIZE` | 4,096 | LMDB's page and the smallest host page; 512 to a block; two entries of the largest key and inline value fit a leaf |
| `KV_BLOCKS_MAX` | 256 | 512 MiB, chosen when a store was mapped eagerly so that a store, a heap and a photo fit the 1 GiB block pool together; `sv` loads a block at its first access now (docs/project.md 10), and the number stays: 131,072 pages, so a page number is a `uint32_t`; the free bitmap is 256 bits |
| `KV_PAGES_MAX` | 131,072 | `KV_BLOCKS_MAX` × 512: the move table's size |
| `KV_KEY_MAX` | 511 | LMDB's and kvdb's limit, so that K2's encoding fits unchanged, and two maximal entries fit a leaf |
| `KV_INLINE_MAX` | 1,024 | with `KV_KEY_MAX`, two entries fit a leaf (section 2, nodes), so a leaf is never underfull by construction |
| `KV_VALUE_MAX` | 1,048,576 | an overflow run of 257 pages at most; anything bigger is a space |
| `KV_ROOTS_MAX` | 16 | the main root and a handful of forks: a 768-byte table in the meta page |
| `KV_READERS_MAX` | 64 | one per coroutine stack (`cell_stack_count`, docs/stacks.md) |
| `KV_SAVEPOINTS_MAX` | 8 | a stack of (root, frontier) pairs per write transaction |
| `KV_DEPTH_MAX` | 12 | a walk's stack: cursors and the walks are arrays of this size, and no function recurses. A tree of puts alone has at most 11 levels over 131,072 pages, since a split leaves more than a quarter page, three branch nodes or more, in each half; deletes may leave a branch with one child (section 2), and then nothing shown here bounds the depth below the limit (ten levels have been built). A put that would add a level past it fails with `KV_E_FULL` before it changes anything |

### The meta page, page 0

| offset | size | field | contents |
|---|---|---|---|
| 0 | 8 | magic | the bytes `GRDNKVST`, which is the integer `0x5453564B4E445247` |
| 8 | 8 | version | 2 |
| 16 | 8 | txn | transactions committed so far, at least 1: a write transaction, a fork, a root set or drop, a compaction each take the next |
| 24 | 4 | frontier | the next page to allocate, 1 to blocks × 512 |
| 28 | 4 | blocks | the store's size in blocks when the meta was last written, 1 to `KV_BLOCKS_MAX` |
| 32 | 32 | free | one bit per block, bit *b* of the 256 for block *b*: set when the block holds no live page (pages 1 to 511, for block 0). Set only by compaction and for a block the store grew by that holds nothing yet, cleared when the frontier enters the block, and never set for the block the frontier is in, since its next pages go there without entering it (section 4) |
| 64 | 768 | roots | `KV_ROOTS_MAX` root entries of 48 bytes |
| 832 | 3,264 | | zero |

A root entry:

| offset | size | field | contents |
|---|---|---|---|
| 0 | 4 | page | the tree's root page, 0 for an empty tree |
| 4 | 4 | flags | bit 0 `KV_ROOT_TREE`: the root is a tree (docs/kvt.md) whose root hash is `hash`, set by `kv_set_root_hash` at the writer's commit; other bits zero |
| 8 | 8 | txn | the transaction that last committed this root; 0 when the entry is unused |
| 16 | 32 | hash | the tree's root hash with the flag, zero for an empty tree; else zero. `kv_root_hash` reads it from a page's bytes without a store open (docs/snapshots.md 3) |

The format of a new store writes `txn` 1, `frontier` 1, `blocks` 1, no
free bit, root 0 as {0, 0, 1, zero} and every other entry zero. `kv_open` refuses a
meta page whose magic, version or ranges are wrong, whose `blocks` is
more than the mapping has, or whose free bitmap marks the block the
frontier is in, with `KV_E_FORMAT`; a meta page of zeros is a
new store, since a block never written reads as zero.

### Tree pages and overflow pages

Every page but the meta begins with a 16-byte header:

| offset | size | field | contents |
|---|---|---|---|
| 0 | 1 | kind | 1 branch, 2 leaf, 3 the first page of an overflow run |
| 1 | 1 | flags | zero |
| 2 | 2 | count | nodes in a branch or leaf; pages in the run, for an overflow page |
| 4 | 2 | lower | the end of the slot array: 16 + 2 × count; zero for an overflow page |
| 6 | 2 | upper | the start of the node area, nodes packed down from 4,096; zero for an overflow page |
| 8 | 8 | | zero |

A branch or leaf is a slotted page: `count` slots of `uint16_t` at offset
16, each the offset of a node, in key order; nodes are packed from the end
of the page downward, each 8-byte aligned and its size rounded up to 8.
The page's free space is `upper` minus `lower`.

A branch node: `key_len` (2), zero (2), `child` (4, a page number), then
the key. The first node of every branch has the empty key, so a lookup,
which takes the last node whose key is at most the key sought, finds the
first child for every key below the second node's; every other node's key
is a key its subtree held when the node was written and a lower bound of
the subtree since. When a branch splits, the right half's first key goes
up as the separator and the node keeps the empty key; when two branches
merge, the right one's first node takes back the separator the parent
held for it. (LMDB does the same; a first node with a real key would fall
out of order as soon as its child, the catch-all for smaller keys, split.)

A leaf node: `key_len` (2), `flags` (2; bit 0: the value is an overflow
run), `val_len` (4), then the key, then the value inline, or the `uint32_t`
page number of the run's first page.

An overflow run is `count` consecutive pages with the header on the first
and the value's bytes from offset 16 of the first page on through the
following pages, which have no header, so that a value is one contiguous
read.

The largest leaf node is 8 + 511 + 1,024 bytes, 1,544 aligned, and two of
them with their slots and the header take 3,108 of 4,096; the largest
branch node is 520 bytes and seven of them fit. A page that cannot take a
node splits, with the node, at the slot where the larger of the two
halves is smallest, so that both fit. After a delete, a page left empty goes
from its parent, which may leave the parent empty in turn, up the path;
a leaf or branch left with less than a quarter of the page in nodes
merges with a neighbor under the same parent when both fit in one page,
and stays otherwise. So a branch whose neighbor is too full to take even
one more node stays with one child, and when the last entry under it
goes, the empty-page rule takes the leaf and that branch out together.
A root branch with one child goes and its child takes its place, until
the root is a leaf or has two children; an empty root is the empty
tree. One step has been all a delete needed in every test and stress
run so far; why it should be, and the step of that argument not yet
shown, is in lib/kv.c at `root_collapse`. The depth is the same from the root to every leaf, and no
page in a tree is empty.

### Verification

`kv_verify` walks every root with an explicit stack of `KV_DEPTH_MAX`
entries: header fields in range, the nodes whole and packed without a gap
or an overlap, keys in order and inside the parent's bounds, every leaf at
one depth, every overflow run inside the store with its header right,
every reachable page in a block the store has and the bitmap does not mark
free, no page reached twice from one root, the meta page's ranges.
Corruption is an error, `KV_E_CORRUPT` with the reason in the store's
`reason` field, never an assertion, as kvdb's `verify` is: the test runs
it after every operation, and an app runs it when it wants to. Assertions
are for the library's own invariants while it runs: a page of the wrong
kind under a running walk is `kv_host_fail`, a fault record in a cell and
an abort on the Mac.

## 3) Transactions

```mermaid
sequenceDiagram
  participant A as app
  participant K as lib/kv, in the cell
  participant S as sv
  A->>K: kv_begin_write(root 0): the base root, the frontier remembered
  A->>K: kv_put: the path copied to fresh pages at the frontier, the rest in place
  A->>K: kv_commit: the root entry and the frontier into the meta page
  A->>K: more transactions, into the same two blocks
  A->>S: COMMIT(store, heap, photo)
  S->>S: the dirty blocks, the frontier's and block 0, a revision each
  S-->>A: the generation#59; SYS_EVENT_COMMITTED at the flush
```

- **Read.** `kv_begin_read(store, root)` takes a reader slot, pins the
  root's page and returns the slot's number; `kv_get`, `kv_seek`,
  `kv_next` and `kv_prev` on it read pages nobody will change;
  `kv_end_read` frees the slot. `KV_E_FULL` with `KV_READERS_MAX` open.
- **Write.** `kv_begin_write(store, root)` takes the one writer: the
  root's page is the base, the frontier is remembered, the in-progress
  root is the base until the first change. `kv_put` and `kv_del` walk
  from the in-progress root with a cursor of `KV_DEPTH_MAX` entries; every
  page on the path the transaction does not own (section 1) is copied to
  a fresh page first and its parent's child pointer follows, up to a new
  root page; a page it owns is written in place. Reads through the
  writer see its own writes. A write invalidates the writer's cursors:
  `kv_seek` again. `KV_E_BUSY` while a writer exists; `KV_E_READONLY` on
  a mapping without WRITE.
- **Room before the first change.** A put or del counts the pages it
  could need before it writes anything: at most two per level, one for a
  new root, and the overflow run, 2 × `KV_DEPTH_MAX` + 1 + 257 = 282 at
  most, less than a block, so what is left of the frontier's block plus
  one more block always suffices. It makes sure that many pages are there,
  from the frontier's block, then the lowest free block, then one
  `kv_host_grow`, and fails whole with `KV_E_FULL` before the first
  change, never after. A put into a tree of `KV_DEPTH_MAX` levels whose
  leaf has no room for the entry and whose every branch on the path has
  none for a separator of the longest key, so that the split could reach
  the root and add a level no walk could follow, fails the same way. So no operation leaves a half-changed tree, and a
  failed one costs nothing.
- **Savepoint.** `kv_savepoint(w)` pushes (in-progress root, frontier,
  free bitmap) and moves the in-place bound to the frontier, forgetting
  the blocks taken, so that a page written before the savepoint is copied,
  not changed, after it.
  `kv_rollback(w, sp)` goes back to it: the root, the frontier and the
  bitmap are the saved ones, the pages past them are garbage the next
  allocation overwrites, the savepoints taken since are gone and this one
  stays, so a second rollback to it is the same. `KV_E_FULL` past
  `KV_SAVEPOINTS_MAX`.
- **Commit.** `kv_commit(w)` writes the root entry (the in-progress root's
  page, the next `txn`, and the tree flag and root hash when
  `kv_set_root_hash` was called in the transaction, else as they were),
  `frontier`, `blocks` and `txn`, and releases the writer: the
  transaction's number. It is atomic on the drive because
  nothing reaches the drive until `cell_commit`, when the cell is stopped
  in its doorbell: the meta page on the drive is from before the whole of
  it or after.
- **Abort.** `kv_abort(w)` sets the frontier back to where the transaction
  began and releases the writer; the meta is untouched, the pages are
  garbage.
- **Roots.** `kv_fork(store, from)` takes an unused entry, gives it the
  source root's page, flag and hash and the next `txn`, and returns its
  number; `KV_E_FULL` when all `KV_ROOTS_MAX` are in use. `kv_root_set(store,
  dst, src)` makes `dst`'s tree `src`'s, flag and hash with it: the
  experiment lands, and `dst`'s old pages are garbage until compaction
  unless another root reaches them. `kv_root_drop(store, root)` clears the
  entry, flag and hash included; root 0 cannot be dropped
  (`KV_E_INVALID`). Each is a transaction on the meta page of its own and
  needs no writer; a fork of a root a writer is on takes the committed
  tree.
- **Allocation.** A fresh page is `frontier`, which then advances. When it
  reaches the end of its block the next block is the lowest set bit of the
  free bitmap, whose bit clears, else one `kv_host_grow` adds to the
  mapping and the space, else there is no room. An overflow run is
  consecutive pages taken at once and never crosses a block: when the
  frontier's block cannot hold it, the rest of that block is left as
  garbage and the run begins the next block, which the room rule above
  always has. A block taken from the bitmap can hold stale pages, for
  example after an aborted write. The allocator overwrites them as the
  frontier passes. The frontier entering
  block 0 starts at page 1: page 0 is the meta page, always.
- **Values are read in place.** `kv_get` returns the value's length and a
  pointer into the mapping, valid until the transaction ends or, for the
  writer, until its next write. A cursor exposes the key and the value
  the same way.
- **What a `kv_commit` dirties:** the blocks the frontier moved through,
  one for a small transaction, and block 0, where the meta page is. The
  meta page is one page of block 0; pages 1 to 511 of it are ordinary
  pages, the first frontier.

## 4) Compaction

```mermaid
flowchart LR
  subgraph before["before: blocks 0 to F"]
    D["live pages among garbage#59; the frontier in block F"]
  end
  subgraph during["kv_compact"]
    C["every root's tree copied leaves first to fresh pages past the frontier#59; a move table so a page two roots share is copied once"]
  end
  subgraph after["after"]
    N["the copied blocks hold every live page#59; whole free blocks are staged for discard and block 0 keeps its meta page#59; the meta names the new roots, frontier and free blocks"]
  end
  before --> during --> after
  after --> S["durable space commit releases unshared backing pages"]
```

- `kv_compact(store)` runs with no reader and no writer open
  (`KV_E_BUSY` otherwise). It copies every root's tree, leaves and
  overflow runs first, then the branches with their child pointers
  rewritten, into fresh pages at the frontier, through a **move table** in
  RAM of old page number to new (`KV_PAGES_MAX` entries of `uint32_t`,
  512 KiB, static in the embedder's `struct kv`) so that a page two roots
  share is copied once and both point at the copy. Then the meta: every
  root's new page, the frontier after the copy, the free bitmap with every
  block set except those the copy wrote and the block the frontier is in,
  `txn` + 1. The frontier's block is never marked free: a transaction
  allocates in it without entering it, which is when a bit clears, so a
  free bit there would let the next block taken be that block again, at
  its first page, over live ones. A compaction with every root empty
  copies nothing and leaves the frontier where it was, in that block; one
  whose copy ends at a block's last page leaves the frontier at the
  block's end, where the next allocation takes the lowest free block and
  clears its bit. The copy takes fresh
  pages as a transaction does: the frontier's block, free blocks, grown
  blocks; when the room runs out it fails whole with `KV_E_FULL`, the
  frontier set back, like an aborted transaction, and the store is as it
  was. So a store that has reached `KV_BLOCKS_MAX` with no free block
  cannot compact: an app compacts before that, when `kv_stat` shows the
  free blocks running out while the store may still grow. Per-block
  compaction, the refinement of decision 3, is what lifts this.
- **Pinned readers** would read pages the compaction frees, which is why it
  refuses to run with one open rather than deferring the freeing with a
  reader epoch (decision 9). In a single-vCPU cell the app knows when
  nothing is open.
- **Reclamation.** After copying the roots, the cell submits the whole free
  blocks above block 0 to `SPACE_DISCARD` as one batch of ranges. The set
  includes stale blocks marked free by older writers. If block 0 is free,
  the cell clears its data pages and keeps the meta page. A failed copy or
  refused discard leaves the old roots usable. Blocks grown for the attempted
  copies stay available to the allocator.
- **Durability and cost.** Live mappings read zeros in the discarded ranges.
  Garden records a bit per backed block. A later write starts from zeros and
  takes the usual dirty-memory charge. The space commit publishes the new
  roots, copied blocks and discards together. Snapshots keep their committed
  bytes. The flush releases pages that no relative still uses. Dropping the
  working changes before commit leaves the previous revision on disk.
  [Compaction and durable commit measurements](measurements/store-range-discard.md)
- **The space keeps its high-water size.** The KV allocator can take any
  block with a set free bit for a later write. Its count of free 2 MiB
  blocks and the device's count of free 4 KiB pages measure different
  allocations.

## 5) The runtime and the embedders

- **`lib/kv.h`, `lib/kv.c`**: the engine. `struct kv` is the embedder's,
  static: the mapping's base and block count, the capacity (at most
  `KV_BLOCKS_MAX`; the test opens small stores to reach the limits), the
  rights, the reader table, the writer's state and savepoints, the move
  table. Every table is fixed, nothing allocates, every loop is bounded by
  a `KV_*` constant, no function recurses or is longer than about 70
  lines. The embedder supplies three functions. `kv_host_grow` makes the
  next block available at the base plus `blocks` × 2 MiB. `kv_host_discard`
  clears the indicated whole blocks as a batch. Both return zero on success.
  `kv_host_fail` ends the program on a broken invariant. The library
  uses `memcmp`, `memcpy` and `memset` and nothing else of a libc; it
  shifts slots with its own loop and rebuilds a fragmented page through a
  scratch page in `struct kv`, so it needs no `memmove`. `memcmp` is in
  `cell/mem.c` with `memset`, `memcpy` and `memmove`. `lib/kv.c` is Tier A: it is
  what stands between an app and its data.
- **Errors** are negative `int64_t` values distinct from `SYS_E_*`:
  `KV_E_INVALID` (a key of 0 or more than `KV_KEY_MAX` bytes, a value over
  `KV_VALUE_MAX`, a root or transaction that does not exist, a stale
  cursor, dropping root 0), `KV_E_NOTFOUND`, `KV_E_FULL` (the store at its
  capacity, or the readers, roots or savepoints all in use), `KV_E_BUSY`,
  `KV_E_READONLY`, `KV_E_FORMAT`, `KV_E_CORRUPT`. A compaction can also
  return a backing-store error if the embedder cannot stage its discard.
- **`cell/space.c`** has `cell_space_reserve(handle, count)`, a run
  of `count` slots marked as the handle's with no block in them yet, its
  address, and `cell_space_map_at(handle, first, count, va, info)`, which
  asks `sv` to grant the blocks at that address. The caller can receive
  the space's size, generation and rights in `info`.
  `cell_space_map` is the two in a row, and `cell_space_unmap`
  releases every slot of a handle whether or not a block sits in it, the
  handle kept, so that an open that fails leaves the handle to its caller;
  `cell_space_close` is that and the drop.
- **`cell/kv.c`**: `cell_kv_open(handle, &store)` reserves `KV_BLOCKS_MAX`
  slots, maps block 0, whose report says how many blocks the space has, as
  the heap's does (cell/heap.c), then the rest, and calls `kv_open` with
  the report's rights and the mapping; `kv_host_grow` is `cell_space_grow`
  of one block and `cell_space_map_at` of it; `kv_host_fail` is the
  runtime's fault path (`cell_assert`'s). `cell_kv_close(&store)` is
  `cell_space_close`. The map loads nothing: `sv` loads each block at
  its first access (docs/project.md 10), so an open costs the blocks the
  open reads, and a scan the blocks it reaches
  (docs/measurements/demand-loading.md); that is `sv`'s, not the
  store's.
- **The default store.** Every cell gets a store beside its heap: `sv`
  derives its id from the cell's name under its own salt, creates the
  space with one block the first time, forks it with the heap under
  `fork=`, and puts its handle, READ and WRITE, in the boot info's `store`
  word, at boot, when the gateway starts a cell (docs/m6.md 5) and at a
  `SPAWN` (docs/mailbox.md 6). A started cell's name is its binary path
  or its label, which names its heap too. A cell spawned with a word is
  named by its spawner's name, `.` and the word, and its store is its
  table (docs/lang.md 3 and 4), on its binary's heap and never forked.
  The table's id is not derived from the name's string, which a binary
  path or a label holding a `.` could equal: it is chained, the
  word and its spawner's key under a salt of its own, the key a named
  spawner's own table's id or, for a started one, its start's name under
  another salt (sv/space.c, `space_table_id`), so that a table is reached
  by its chain of words from a started cell alone, and no start's store
  is a table. One spawned without a word has its binary's heap and store,
  as two started cells of one binary do, the store with READ alone when
  the binary's store has one writer (below). Since the chain begins at the
  start's name, the same program started under the same path on two
  Gardens names its spawned cells' tables alike, and the replicator
  pairs them by id (docs/kvr.md decision 7): it finds a table at a scan,
  which init has it make when a named cell ends as when a started one
  does, and pulls into it while no cell holds it, a named cell having no
  sync Channel. The table's Space object is charged to the spawner's
  share, as a `SPACE_CREATE`'s is, since a cell names as many tables as
  it has words (cell/sys.h, `SYS_OBJECTS_SHARE`). The
  runtime keeps the handle at init and maps the store at the first
  `cell_store()`, so a cell that never stores anything pays nothing but
  `sv`'s table entry; `cell_store_handle()` is the space's handle for
  `cell_commit`. Two cells started of one binary share it as they share
  the heap, under the heap's single-writer convention, unless the
  binary says that its store has one writer (cell/sys.h,
  `SYS_BINARY_ONE_WRITER` or the default WRITE bit in main's namespace
  declaration), as a G program does when it initializes its table
  or commits its own roots (docs/lang.md 3): `sv` then refuses a start of it
  with `SYS_E_BUSY`, and says so on the console, while a live cell
  other than the replicator holds a capability with WRITE to the store
  the start would get. The capability is the authority, as it is for
  every object (docs/mailbox.md 5): the space's object counts those
  with WRITE, in every table and in transit, and `sv` leaves out the
  replicator's own, which the exclusion rule of docs/kvr.md 2 governs.
  The refusal names a live cell whose table holds a counted WRITE. When
  every counted WRITE is in transit, it reports the held capability.
  No cell opens a default store by id, since it has no owner
  (cell/sys.h, `SPACE_OPEN`), and the cells the program spawns without
  a word, which reach no root and write no table, get it with READ
  alone, so the program's own cell holds its store's one capability
  with WRITE unless it sends it away, and its end, which init hears
  once its capabilities are dropped, is the store's release: a start
  after it, or under `fork=`, which gets a fork, is a start as before.
  A capability sent into a queue that nobody takes from still counts,
  and refuses every start until the queue goes. The rule is the
  starting binary's: one without the flag started under the same name
  is not refused, and gets the store with WRITE. Two cells of one spawned name cannot live at once,
  since `sv` refuses a `SPAWN` under a live named cell's name with
  `SYS_E_BUSY`. A program that wants several stores creates them under
  one it holds, the default store or the heap, and opens them by id
  through it (cell/sys.h, `SPACE_CREATE`); one shared with another
  binary is given to it, a clone that reads.
- **The `Makefile`** compiles `lib/kv.c` into the cell runtime's objects beside
  `lib/sha256.c`, leaves it out of `sv`'s, since `sv` never reads a store
  (the `Makefile` names the files it takes from `lib/` per program), and
  compiles it once more with the host clang, ASan and UBSan, with
  `lib/test/kv_test.c`, into `_build/kvtest`, which it runs on every
  build as it runs `lang/test.sh`: a library that fails it builds no app.
  The test is under `lib/test/` as the language's are under `lang/test/`,
  out of the glob.

## 6) Programs

- **`lib/test/kv_test.c`**, the repository's one unit test (decision 10): a
  buffer of blocks, a model that is a sorted array of entries with bounded
  sizes, and random operations from a seed, several seeds in a run, each
  checked against the model and followed by `kv_verify`: put, overwrite
  with a value of another size class, del, get, and scans with `kv_seek`,
  `kv_next` and `kv_prev` from random keys; a reader pinned across writes
  that sees the pinned state to its end; abort and rollback that restore
  the model; a fork whose writes leave the parent's model unchanged and
  cost no page at the fork; `kv_root_set` and `kv_root_drop`; compaction
  that keeps every root's content and frees the blocks the model says it
  should; long runs of deletes in key order from either end of a tree of
  depth 3 and 4 built so that the far branch under the root is full,
  which leaves the near one with one child and then empties it, and
  the tree emptied whole after a compaction and puts; a first child of
  several dropped from a branch that stays, committed and verified;
  compactions of empty and nearly empty stores, on a detour from each
  seed's run (the store drained, compacted and written, then set back as
  it was) and on their own: a put, its delete, a compaction and a put; a
  fresh store compacted and 2,000 puts past block 0; one entry; two in a
  row; an abort and a rollback after one; a copy that ends at a block's
  last page; a crash test, a
  copy of the buffer taken between any two calls
  and reopened, which equals the model as of the last operation that
  wrote the meta page before the copy, a `kv_commit`, a root operation or
  a compaction, and nothing of what came after; and every refusal: keys of 0 and 512 bytes, a value one byte too
  long, a second writer, the 65th reader, the ninth savepoint, the 17th
  root, `KV_E_FULL` at a capacity of 8 blocks and room again after
  compaction, a wrong magic, and a byte the test flips in a page that
  `kv_verify` reports.
- **`tests/kv`**: the store's id in the heap's root record, created on the
  first boot; 1,000 keys with values of three sizes (inline, a run of two
  pages, `KV_VALUE_MAX`), a reader across a write, abort, a savepoint and
  its rollback, a fork that diverges and is dropped, `kv_root_set`,
  `kv_verify`, `kv_compact`, then `cell_commit` of store and heap with
  `SYNC`; the next boot checks every entry. Every refusal; a line with the
  store's blocks, free blocks and frontier. `sv`'s commit line says how
  many blocks each store transaction had.
- **`tests/notes`**, the small real program: each boot a note, `note/<n>`
  with its text and the id of a photo space of 8 blocks filled with a
  pattern, and `by/<author>/<n>`, one `kv_commit`, then `cell_commit` of
  heap, store and photo together without `SYNC` and the event; then a
  reader lists `note/` in order and opens every photo. With
  `tools/corrupt.sh super newer both` between two boots, both copies of
  the newer superblock broken, the next boot runs from the older one and
  the last note and its photo are gone together: the transaction held
  across three spaces; with `super newer` alone the newer's copy at the
  device's end serves and nothing is lost.
- **`tests/kvbench`**: the numbers of acceptance 5.

## 7) K2 and K3

- **K2, the tree** for diff and merge by record, is
  [docs/kvt.md](kvt.md).
- **K3, sync** between Gardens, is [docs/kvts.md](kvts.md).
- **K4, the replicator**, is [docs/kvr.md](kvr.md): the reader in
  another cell that decision 8 asked for.

## 8) Acceptance, K1

1. docs/store.md has "The key-value store" with every table of section 2
   before `tests/kv` first writes a store; the magic and version are in the
   meta page.
2. `_build/kvtest` passes on every build under ASan and UBSan, with every
   check section 6 lists, over at least eight seeds and a few thousand
   operations each.
3. `tests/kv` on two boots: every entry of the first boot is read on the
   second with the same bytes; every refusal is earned; the store
   transaction of the first boot's commit has the blocks the frontier
   moved through plus one.
4. `tests/notes` on three boots: one, two, three notes in key order, every
   photo opening and checking; after `tools/corrupt.sh super newer
   both` the next boot has one note and one photo fewer, both gone.
5. docs/measurements/ has, from `tests/kvbench`, with machine, host page
   size and nesting: a `kv_put` and `kv_commit` of one 16-byte key and
   32-byte value into a store of 10,000 entries; the blocks of the
   `cell_commit` after one such transaction and after 1,000; the
   `cell_commit` with and without `SYNC`; bytes written per logical byte
   for the 1,000; `kv_get` of a present key and a scan of 10,000 entries;
   a fork, in time and pages; a load of 100 MiB of 4 KiB values, the
   deletion of half, the compaction, and the store transaction after it;
   `cell_kv_open` and `kv_verify` of that store.
6. `tests/hello`, `tests/space`, `tests/board` and `tests/counter` unchanged:
   the runtime's slot reservation changes nothing they see.
7. `lib/kv.c` allocates nothing, every table in it is static, every loop
   is bounded by a `KV_*` constant, no function recurses, and it is the
   same source in the cell and on the Mac.

## 9) Order of work

The steps it was built in, which docs/measurements/ names by number.

1. docs/store.md's section; `lib/kv.h` and `lib/kv.c`: the pages, the
   allocator, root 0, readers, the writer with `kv_put`, `kv_get`,
   `kv_del`, the cursor, `kv_commit`, `kv_abort`, `kv_verify`;
   `lib/test/kv_test.c` with the model, the crash test and the refusals;
   the `Makefile` building and running it. The verifier keeps the reason
   it refused in the store's `reason` field, since the Mac test and a cell
   can print it and the library cannot. A run never crosses a block,
   since the next block is the lowest free one and not the next in line.
2. Savepoints, forks, `kv_root_set`, `kv_root_drop`, compaction, in the
   library and the test; acceptance 2. The meta page's root check bounds
   a root by the store's size and the free bitmap, not the frontier.
3. `cell_space_reserve` and `cell_space_map_at`; `memcmp` in `cell/mem.c`;
   `cell/kv.c`; `tests/kv`; acceptance 3 and 6.
4. `tests/notes`, `tests/kvbench`, the measurements: acceptance 4 and 5;
   AGENTS.md section 4 names the three apps and the test, and its
   repository layout names `lib/kv.c`.

## 10) Decisions

What else was considered is in parentheses.

1. **A library in the cell runtime, not an object in `sv`.** Every read
   and write is memory and `sv` stays small, which is LMDB's reason for
   being a library over `mmap`. (An object in `sv` with `KV_GET` and
   `KV_PUT` ops: one exit per operation, or an asynchronous ring protocol,
   and `sv` parsing keys. It buys sync while the app does not run and a
   store shared between cells, which a replicator cell and the
   committed-revision mapping give back later.)
2. **Over one space, in the existing format, with no new op.** The space
   already is the memory map, the dirty tracking, the atomic transaction
   and the fork. (A page-granular revision format in `sv`, docs/m2.md
   decision 7: the fallback if two blocks per small transaction measure
   too high, which came with K5, docs/revisions.md.)
3. **Copy-on-write pages of 4 KiB, allocated at a frontier; no free list,
   no reference counts; compaction copies every root.** The frontier makes
   a transaction's pages one or two blocks, ownership a bound and a bitmap
   of blocks, and abort free; the copying compaction is one function that
   is obviously correct. (LMDB's free list by transaction id: scatters a transaction's
   pages across blocks and models one line of history, not forks.
   Per-page reference counts: a Btrfs-style cost on every copy.
   Per-block compaction with the paths of every root rewritten: the
   refinement when the measurement says a whole copy is too much.)
4. **One meta page.** The superblock flip already makes the dirty set
   atomic. (LMDB's two alternating meta pages, against a torn write of one.
   A meta at the end of the frontier, CouchDB's way, found by scanning at
   open: cleverer, and block 0 is dirty on every commit anyway.)
5. **`kv_commit` is memory; the app calls `COMMIT`.** Transactions batch
   into one store transaction, and a store commits with the heap and other
   spaces atomically, which `tests/notes` shows. (`COMMIT` inside
   `kv_commit`: two blocks per transaction with no batching, and no
   atomicity with anything outside the store.)
6. **Roots are numbered, `KV_ROOTS_MAX` of them; fork, set and drop.**
   Names live in the app's heap. (Named roots in the meta page: a
   namespace in the format for the app's convenience.)
7. **Savepoints by the frontier.** Two words and an in-place bound.
   (Nested write transactions as in LMDB, with a dirty set per level.)
8. **One cell maps a store, with WRITE.** A reader in another cell sees the
   writer's live pages and a meta page that may be mid-write; it needs a
   mapping at the committed revision, the revision guarantee of
   docs/hypercell.md 2, which is a store feature of its own and the
   inspector's way into app stores. (The reader table in the store, LMDB's
   lock file: volatile state in persistent memory.)
9. **Readers block compaction.** `KV_E_BUSY` is explicit and the cell knows
   when nothing is open. (Deferred freeing with a reader epoch: not before
   a measurement shows a compaction waiting.)
10. **The Mac test under ASan and UBSan, run on every build.** It is the
    repository's one unit test, because the library guards stored data,
    its failure modes are not reachable from a few apps, and the format is
    a contract whose cost is ongoing by design. (Apps as the only tests,
    as everywhere else.)
11. **Keyed SHA-256 for K2's tree.** The instructions are in every cell and
    `lib/sha256.c` exists; the boundary needs one byte of any hash; no
    replica outside Garden needs kvdb's bytes. (BLAKE3, kvdb's: third-party
    code, or a port of it.)
12. **kvdb's layering kept: the Merkle tree as entries in the ordered map.**
    Hashing stays off the read path and kvdb's tests port. (The prolly tree
    as the primary index, Dolt's way: a hash lookup per page.)
13. **A default store per cell, from `sv` at spawn, mapped on first use.**
    Without it, a program spends a dozen lines keeping a 16-byte id in
    the heap and has to know that an id `sv` fills crosses through RAM,
    not the heap, which every program would repeat; the heap is given by
    the binary already, so the store is too, and it forks with the heap.
    (The runtime creating the store on first
    use and keeping its id in the heap header: no `sv` change, but a fork
    of the heap would then name the parent's store, not a fork of it. A
    store created eagerly and mapped at init: a `SPACE_MAP` and a first
    write in every cell's boot, for programs that never use it.)

Open: whether the language's `persist` roots become typed records over a
store, and what the heap keeps once an app has one (likely the store's
id and little else); whether the source graph of docs/lang.md 6 is the
first customer of `lib/kv.c` on the Mac, in place of SQLite; a store of
more than `KV_BLOCKS_MAX` blocks, which the pool no longer bounds;
per-block compaction; the inspector's read-only path into a store.
