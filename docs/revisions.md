# K5: page revisions

Status: built on format version 2, every acceptance criterion of
section 7 met; format version 3 (docs/store.md, docs/store_plan.md)
has since replaced version 2 under it, and this file says how page
revisions work there. A block's revision is still named by the hash of
its 512 page hashes, a commit still writes only the pages that changed,
found against the block's shadow, and nothing in `cell/sys.h` changed:
a commit means what it meant. docs/m2.md 2 and 3 are the design it
refines, and decision 14 there, dirt per block by write protection at
stage 2, stands. Section 8 lists the decisions as version 3 holds
them.

## Goal

A transaction's cost is the pages it changed, not the blocks it touched.
In format version 1 every block a transaction dirtied was hashed whole
and written whole at commit, 2 MiB each, about 2 to 3 ms however small
the change, and the store's measurements of K1 to K4 show it as the floor
under everything: a commit of one entry, a REVISION's delay, a sync
round. With K5 a one-page
change costs a page's hash and a page's write, under the memory compare
that finds it, and a block is read back in at most a handful of reads.

## Scope

- **A revision is named by its pages** (decision 1): its hash is the
  hash of its 512 page hashes, the level 1 node's in version 3's tree
  (docs/store.md), so it is content-addressed as before, and a block's
  pages may lie where the commits before it wrote them.
- **A block on the drive** is its level 1 node and the pages it names,
  or one extent written whole (decision 2).
- **The changed pages are found by comparing against a shadow** of the
  block taken at its first write in the transaction (decision 3), or by
  hashing every page when the pool has no room for one.
- **The fold** (decision 4) keeps a block's pages within eight runs of
  consecutive places by writing the pages of its shortest run again
  with the new ones, from memory, so that a block never fragments and
  the whole 2 MiB is rewritten only when most of it changed.
- **Zero pages are not stored** (decision 5): a sparse block costs its
  nonzero pages.
- **Out:** dirt per page at stage 2, which decision 14 of docs/m2.md
  tried and rejected; a change to the key-value store, whose 4 KiB pages
  already are the revision's pages; the heap header; the replicator's own
  savings, a root hash in the meta page and snapshots by the block, which
  are K6's (docs/snapshots.md); compression;
  deduplication of pages across blocks, which the content addressing
  would allow and nothing asks for.

## 1) The model

```mermaid
flowchart LR
  subgraph N["the block's level 1 node, two copies"]
    M["512 page hashes and places<br/>the hash of the 512 hashes = the revision's hash"]
  end
  M -- "pages 0, 7, 300, changed last" --> R1["a run that begins with the node's first copy"]
  M -- "pages 8 and 9, changed earlier" --> R2["an older run"]
  M -- "the other 507 pages" --> W["the run of a commit that wrote most of the block"]
  M -. "pages never written" .-> Z["zeros: no place"]
```

- **A revision** is still the content of one block at a generation, and
  its hash still names that content: it is the SHA-256 of the 512 page
  hashes in page order, 16 KiB, the hash of the block's level 1 node.
  Two blocks with the same bytes have the same hash, wherever their
  pages lie, so forks share revisions, the hypercell's revision vector
  (docs/hypercell.md 2) means what it meant, and a revision verifies
  page by page.
- **Pages live in runs.** A commit writes a block's changed pages in
  page order in one run, the first copy of the block's new node at its
  start, the second copy in another extent; every other page is where
  an earlier commit put it, which the node says. A block of which more
  than 256 pages changed is written whole into a free extent, page i at
  page i, and no node is stored for it.
- **A commit** compares the dirty block against its shadow, the block as
  it was at the transaction's first write, hashes the pages that differ,
  and writes them with a new node. The pages that did not change keep
  their hashes and their places.
- **The fold** keeps a block's pages within eight runs: when a commit's
  run would be the ninth, the pages of the shortest run are written
  again with the new ones, copied from the block in memory, and that run
  is named no more.
- **Reading a block** reads its node with the pages in use after it in
  one read, up to eight pages, then each run it names that the read did not
  cover, and hashes every page against the node; a page that fails
  fails the block, which there is no older revision to replace
  (docs/store_plan.md decision 3).

## 2) The format

docs/store.md is the contract and has every offset: version 3's level
1 node, stored sparse in one page when 85 or fewer of its pages are not
zeros and dense in five otherwise, its two copies, and the block written
whole; and the tree above it. Version 2's block entries, manifests and
delta extents are in this file's history.

## 3) The commit

- **The pool.** A loaded block is in a unit of `sv`'s block pool, of
  one of two kinds. A block is loaded at the first access through a
  window that maps it, not at the map, and stays while a window maps it
  or it holds writes not yet committed, until a commit writes them or
  they go with the space's last capability, or its last but the
  replicator's, half of each kind at most
  for the cells charged to one slot (docs/m6.md decision 5,
  `SYS_DIRTY_SHARE`) and 1,024 for one space, every slot's, what one
  `COMMIT` writes (sv/space.c, `SPACE_DIRTY_MAX`); a load that finds no unit of its
  kind free takes a disposable shadow's (below), else evicts the clean
  block taken longest ago from every window onto it, which loads it
  again at its next access (docs/project.md 10; sv/space.c,
  `unit_take`). A unit with dirt, a shadow or a snapshot window is not
  evicted (docs/snapshots.md 2). Block 0 of every space is in a small unit, on the
  host's small pages, which holds the pages of the block that are not
  zero and no more: a small object, a heap of one block, a small table,
  takes kilobytes of the host where it took 2 MiB, and 4 MiB with a
  shadow. Every later block is in a huge unit, 2 MiB on one huge page,
  as a large object needs: written on small pages it is 10 to 40 times
  slower, a stage-2 fault for each page where a huge page is one for
  2 MiB (docs/measurements/pool-small-block-zero.md). 512 small units,
  and huge ones half of what the machine holds at startup, never fewer
  than 512 (cell/sys.h, `SYS_BLOCK_POOL_LEAST`); a block's unit is found
  by a table from its space and index, and a load's free unit, a
  disposable shadow and the block to evict by lists, so that what they
  cost does not grow with the pool (sv/space.c). A free small unit holds
  none of the host's, its pages given back (`MADV_DONTNEED`), a free
  huge unit keeps its pages for the next block.
- **The shadow.** A writable window's first store in a transaction
  already leaves the cell (docs/m2.md 3). Before `sv` opens the window it
  copies the block's unit to a free unit of its kind, the shadow: a huge
  unit's 2 MiB in about 60 µs on a unit used before and several hundred
  on one the host has not faulted in; a small unit's pages that hold
  something other than zeros, which the host's page map says it has a
  page for, and nothing else. A unit that is dirty already, or with no
  free unit of its kind, gets none. A shadow no window maps is
  disposable: a load that finds no free unit of its kind takes such
  a shadow's before it evicts a block, and that block is hashed at its
  commit, so each kind holds as many loaded blocks as it did without
  shadows, its units less the dirty ones, and a commit's line says how
  many of its blocks were hashed without one. Snapshot windows
  map a shadow too, since it is the committed content, and keep it
  (docs/snapshots.md 2). Otherwise the shadow stays with the
  unit until the commit that writes the block, through a cell's exit
  like the dirt itself while another capability to the space lives, and
  through a commit the store refused; it goes with the dirt when that
  is discarded.
- **The diff.** At commit, a dirty block with a shadow is compared to it
  page by page, every byte of a page folded into one, which `sv`'s
  compiler vectorizes (its `memcmp` is a byte loop), 2 MiB in well under
  100 µs; the pages that differ are hashed and are the revision's own,
  and a page that is its shadow's is what the node says, zeros or the
  page committed. Without a shadow every page is hashed and compared to
  the node, 2 MiB of hashing, 1 ms, the same answer slower. For a small unit only the pages the host has a page
  for, in the unit or its shadow, are looked at: the rest are zero in
  both, and reading them would be a fault each in `sv` for the host's
  zero page. What the diff finds goes to the core as a bit a page that
  may have changed (lib/ostore.h, `ostore_tx_write`), which hashes
  those alone and reads no page of zeros without one.
- **The block's level 1 node** is in memory for every loaded unit, read
  or computed when the unit was loaded, so that the unchanged pages'
  hashes and places are at hand, 20 KiB a unit, of either kind.
- **The write.** The changed pages are hashed, the node is built from the
  old one with the changed pages' new hashes and places, the fold is
  applied, and the pages go in one run after the new node's first copy,
  one write, its second copy in another extent; once the object's
  blocks are written the nodes above them follow, twice each. The one
  rule for whole against pages and a node: more than 256 changed pages
  that are not zeros, counted before the fold, and a wholly free extent
  make the block written whole instead. A block of zeros is set against
  the zero node, every page zeros, so its first commit writes the pages
  it wrote; a block without a shadow is set against its node by
  hashing, the same answer slower.
- **The fold.** When the pages the block keeps and the new run would lie
  in more than eight runs of consecutive places, the shortest run of
  kept pages is written again with the new ones, from the unit in
  memory, since an unchanged page in the unit is the committed page,
  and so on until they do not (docs/store_plan.md decision 14).
- **Releases.** What the write replaced, the old node's two copies and
  the places of the pages it changed or folded, is released, unless a
  relative, a fork, holds it at the same position; a place released is
  free at the end of the first flush that began after the release. The
  shadow's unit is free, or stays as the old revision while snapshot
  windows map it.
- **Atomicity**: the pages and nodes are written before the records
  reach them, the records before the superblock, so a crash leaves the
  older superblock reaching nothing that was overwritten.

```mermaid
sequenceDiagram
  participant C as cell
  participant S as sv
  participant D as store.img
  C->>S: first store to a window
  S->>S: the shadow: the unit copied to a free unit#59; the window opens
  C->>S: COMMIT
  S->>S: the windows close#59; each dirty block against its shadow: the changed pages
  S->>S: hash the changed pages#59; the node from the old one#59; the fold#59; hash the node
  S->>D: one write: the node's first copy and the pages#59; its second copy#59; the nodes above
  S->>S: the record's top moved#59; the replaced places released#59; the shadow freed
```

## 4) Reading

A block's content into a unit: from the space's top down the nodes on
its path, each from its first copy or its second when the first fails
its check or its hash; then its level 1 node with the pages in use
after it in one read, up to eight pages, and each run of its pages that
read did not cover; zero pages zeroed, every page hashed against the node. A page
that fails fails the block, reported once with its place, and a node
whose two copies both fail fails every block under it: a snapshot's map
returns `SYS_E_IO` and a live window's cell ends at the access
(docs/project.md 10). A block written whole is read in one read of
2 MiB, its pages hashed to give its node and the node's hash checked.
The node stays with the unit for the next commit. A huge unit is read
into whole. A small unit is not written where its block is zero: the
block is read into a buffer of `sv`'s, verified, the pages its node says
are not zeros counted, the machine asked for that much (sv/room.h), and
those pages copied into the unit, which is zero already. Before a cell
starts, its heap's block 0 is counted without reading its pages, since
a cell's runtime maps its heap and takes no refusal: by its node, one
read; every page of a block written whole; none for a block of zeros.

## 5) In `sv`

- `lib/ostore.c`, the core: the level 1 node, its write and read, the
  run, the fold, the block written whole, the zero hashes.
- `sv/store.c`, which embeds it: the diff of a block against its shadow
  and the pages a small unit holds, made the core's bits of what may
  have changed.
- `sv/space.c`: the shadow unit taken at `window_open`, handed to
  `store_tx_write` at commit, freed after; and the node kept per unit,
  filled by every load and handed to every write, since the pool is
  where a loaded block lives. A unit's content is what it was. The two
  kinds of unit, each block's chosen by its index.
- `tools/corrupt.sh page <n>` and `node <n> [<m>]`: a page or a node's
  copy broken, for the test.
- `cell/sys.h`: nothing. The commit's result, `COMMITTED`, `REVISION`
  and the snapshot mapping are as they are.

## 6) Programs

- **`tests/pages`**: its default store, used raw, grown to 32 blocks on
  the first boot; one byte written in block 0 and committed: the commit's
  line says one page, and the drive got a page and two copies of a node,
  not 2 MiB; a byte in every block: 32 pages; the same page of block 0
  written and committed 1,000 times, timed: a thousand commits of one
  page and its block's node, the store's level 2 node above it, and no
  fold; then ten pages of block 0, one per commit: once the block's pages
  lie in eight runs, every commit folds the shortest, the commit lines
  saying two pages, and `sv`'s report at the end the folds; a snapshot
  mapping of the store reads back every page. Every later boot checks
  what the boot before left and commits one more value into the page;
  with `fork=0` it does so on forks of heap and store, leaving the
  originals as they were. `tools/corrupt.sh node` on a copy of block 0's
  node between boots: the next boot reports it and reads the other;
  `tools/corrupt.sh page` on page 7's page: the next boot names the page
  and ends at its first access to block 0. The bytes are `sv`'s: the
  pages in every commit line, the totals in its report.
- **`tests/pressure`**: a space of three fifths of the pool's huge
  units, 307 blocks, 306 of them in huge units of 512, a byte stored in
  every block, which fills the rest of the huge units with shadows; then
  a snapshot of block 0 onto its small shadow, a snapshot of the last
  block, which got no shadow, read into a unit that becomes its shadow
  by taking an unmapped shadow's, and the mapping of a fresh space's
  block 1, which takes one too; a commit of both spaces, whose line says
  how many blocks were hashed without a shadow; four blocks read back
  from the drive: block 1, whose shadow was evicted, the last block,
  block 0 and the fresh space's; and a snapshot under a read-only window
  after the writer closed, which maps the shadow, so that a writable map
  after it splits nothing (docs/snapshots.md 6).
- The apps of M2 to K4 unchanged: `tests/counter`, `tests/race`, `tests/bench`, `tests/notes`, `tests/board`,
  `tests/kv`, `tests/kvt`, `tests/kvsync`, `tests/revision` with
  `tests/revreader`, `apps/replicator` with `tests/journal`; their numbers
  taken again.

## 7) Acceptance

K5's, met on format version 2; version 3's numbers are
docs/measurements/store-v3.md.

1. `tests/pages` as section 6 says, every check printed.
2. Every app of M2 to K4 runs as before on a fresh image, and a version 1
   image is refused with its message.
3. docs/measurements/ has, before and after: a commit of one page in a
   block, in bytes written and time; `tests/kvt`'s 1,000 transactions of
   one put; the tree store's commit with `SYNC`; `tests/revision`'s
   REVISION delay; the replicator's commit-to-notice time of K4 step 5;
   `tests/bench`'s numbers; a block read back after 1,000 one-page
   commits, in reads and time; and the shadow's cost per dirty block.
4. Tiger style: the manifests, the shadows and every list fixed, every
   loop bounded by the pages, the extents or the spread, no recursion.

## 8) Decisions

What else was considered is in parentheses.

1. **A revision's hash is the hash of its page hashes.** Content
   addressing survives the pages moving between extents, and a revision
   verifies page by page, so a single bad page names itself. (The hash
   of the 2 MiB content: it would cost the whole block's hashing at every
   commit, which is half of what K5 removes.)
2. **Whole, or a node and its pages.** A block is one extent written
   whole, the natural end of a block that changed everywhere, or its
   level 1 node, at two places, with the pages a commit changed in a
   run after the node's first copy (docs/store.md; docs/store_plan.md
   3). (Deltas chained to their parent: reads unbounded, and the
   parent's place never free. Pages in a separate page store with their
   own allocator: a second format.)
3. **The shadow at the first write, in the pool.** The exit is already
   taken, the copy is 100 µs, the compare 50, and the pool is where 2 MiB
   lives; without room the commit hashes every page instead, which is
   what it did before, minus the write. (Dirt per page from the KVM dirty
   log: decision 14 of docs/m2.md measured it at 512 faults a block.
   Hashing every page always: 1 ms a block, a tenth of the gain. The cell
   runtime tracking pages at stage 1: a cell's word about what it wrote,
   which `sv` would have to verify against the parent anyway.)
4. **The fold, at `OSTORE_FOLD_RUNS` of 8.** A block's pages lie in at
   most eight runs of consecutive places when the free space allows it:
   past that, the commit writes the shortest run of the pages it keeps
   again with the new ones, from memory, so that a read of a block is a
   few reads and a block written whole, which is one run of most of its
   pages, is rewritten only when little of it is left. Eight by the
   measurement of the store's step 0 (docs/store_plan.md decision 14).
   (A rewrite whole at the bound: every eighth commit of a hot page would
   write 2 MiB.)
5. **Zero pages are not stored.** A fresh block with one byte in it is
   one page of data on the drive beside its node, and a block that was
   never written has no node and no pages there. (Storing zero pages:
   2 MiB for the first byte of every block.)
6. **One format version at a time.** Nothing is released and no one has
   kept data in a store they want. Garden is unreleased, and breaking
   format and ABI changes are fine, so docs/store.md describes version 3
   alone, `sv` refuses an image of another version by name, the older
   versions' shapes stay in git history, and a converter comes with the
   first person who needs one (docs/store_plan.md decision 10). (An
   in-place upgrade at open: a whole image read and rewritten, for data
   no one has.)
7. **Whole past `OSTORE_WHOLE_PAGES`, 256 pages.** Past half a block
   changed, a node and its pages buy nothing over a block written whole
   into a free extent, which also resets the fold. (Always by the page: a
   block changed everywhere would still fold its way to a whole one, in
   more steps.)
8. **The level 1 node in memory per unit**, 20 KiB, 20 MiB over the
   least pool's 1,024 units and 1% of the units' memory on any pool,
   the host backing each as its unit is first used, when the room is
   asked for it with the unit (sv/space.c, `unit_room`).
   The commit needs the block's page hashes and places, and the load has
   them in hand. (Reading the node from the drive at commit: 20 KiB a
   dirty block on the commit path.)

