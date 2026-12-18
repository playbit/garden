# K5: page revisions

A 2 MiB block's revision is the hash of its 512 page hashes. Eviction
and commit stage dirty blocks with the same page comparisons and writes.
The store can hash every page when a shadow is unavailable. Zero pages need
no data allocation. Folding limits the number of reads needed to reload
a fragmented block. [Disk format and compatibility](store.md) ·
[Commit and pool](#3-the-commit) · [Measured costs](measurements/store-v3.md)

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
- **Staging** uses a shadow when available to find changed pages.
  The new leaf can reuse hashes and places from the committed base.
  Commit stages resident writes and verifies earlier spills before
  taking the publisher to adopt their private leaves.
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

- **The pool.** Live windows load a block on first access. Every alias
  sees the same frame. Pending data and rewrite reservations belong to
  the Space across spill, unmap, handle transfer and writer exit.
  One Space can have up to 1,024
  pending blocks including discards. A load tries a free unit, a disposable
  shadow, the oldest reloadable block and finally a dirty victim.
  Bedrock revokes every live grant before encoding a dirty frame. A
  busy task settles its stale grant before resuming. A snapshot
  reloads through its saved leaf. A load reads the device through the
  kernel's page cache. A block that left the pool
  is read again in about 70 µs, where the device takes 350 at the least
  ([measured](measurements/store-direct-reads.md)). Block zero uses a sparse
  2 MiB shmem unit. Only nonzero pages are copied in. A later access,
  including a read of zeros, can make additional pages resident. Admission
  reserves enough memory for every page in the unit. Every later block
  uses a unit filled in full. The pool has 512 small units,
  and huge ones half of what the machine holds at startup, never fewer
  than 512 (cell/sys.h, `SYS_BLOCK_POOL_LEAST`); a block's unit is found
  by a table from its space and index. A bitmap tracks free units.
  Each kind has separate lists for shadows, reloadable frames and dirty
  frames. In an entirely dirty pool a miss can go straight to the oldest
  spill candidate. Deferred revokes and the frame kept
  for a crossing instruction can still require a scan of the kind.
  Before spending a spill on a full pool, Bedrock marks the grants
  of stopped VMs, walks past those frames and clears the marks under
  the same lock. Revoking one of those grants would leave its backing
  held until the VM settles.
  A free small unit holds
  no data. Bedrock punches holes in its backing after revocation. A huge
  unit normally keeps its pages for the next block. If the lowest
  free huge unit needs more backing than Linux can supply, Bedrock
  tries a free unit that kept its pages. Even a huge shadow or
  discarded block takes the node pages admitted with its data, so
  the next load can reuse the unit without allocating a node under
  pressure. A failed direct read releases its backing even if
  verification fails after the copy.

  When memory runs short outside the store and the pool, Bedrock can
  return this backing to Linux. It tries free huge units first, then
  disposable shadows, then clean blocks mapped by one window. It skips
  deferred revokes, busy cells and each cell's last fill. On a later
  access Bedrock reloads the block from its Space or snapshot pin.
  [Memory admission](m6.md#5-cells-at-run-time) checks what Linux reports
  after each batch of up to 32 units.
- **Pending blocks.** One 256-byte bitmap per Space object names both
  dirty blocks and staged discards. A set bit with a working descriptor
  selects either resident bytes or a verified private leaf. Commit
  adopts the latter without a frame. A bit alone means zeros, even
  if an old reader still holds a frame. Overwriting a discard replaces it in place.
  Unmap leaves the set intact. Commit prepares the named Spaces in
  handle order, enumerating blocks in increasing order within each
  Space. After publication a second pass cleans the pending blocks.
  Last live close outside the replicator uses the same set to abandon
  its work. A replicator still mapping a pending write keeps it live.
  [Storage-bounded design](persistent-memory.md)
- **The shadow.** A writable window's first store in a transaction
  already leaves the cell (docs/m2.md 3). Before Bedrock opens the window it
  copies the block's unit to a free unit of its kind, the shadow: a huge
  unit's 2 MiB in about 60 µs on a unit used before and several hundred
  on one the host has not faulted in; a small unit's pages that hold
  nonzero data, found among its resident shmem pages with `mincore`. A unit that is dirty already, or with no
  free unit of its kind, gets none. Every shadow is
  disposable: a load that finds no free unit of its kind takes such
  a shadow's before it evicts a block, and that block is hashed when
  staged, so each kind holds as many loaded blocks as it did without
  shadows. Bedrock counts the blocks it compared with a shadow and
  reports the total at shutdown. A shadow stays with the
  unit until eviction, spill, commit or discard. A private leaf always compares
  against the committed base on its next rewrite.
- **The diff.** At spill or commit Bedrock compares a dirty block with
  its shadow page by page when it has one. A vectorized byte comparison
  identifies the pages that may have changed. Without a shadow, all
  pages are candidates. For block zero the candidates are limited to
  pages backed in the unit or shadow and nonzero pages in the cached
  base. Including the base handles a write after a pending discard.
  [`ostore_stage`](../lib/ostore.h) reuses hashes outside the mask and
  the known zero hash for pages of zeros. Missing zero pages outside
  the mask stay untouched. [Measurements](measurements/block-staging.md)
- **The block's level 1 node** holds its page hashes and places
  (20 KiB) and the two node locations and check (24 bytes). A live unit
  loaded as working zeros for a pending discard needs no node. Its first
  write loads the previous node for the diff, or committing the discard sets its node to the zero node.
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
- **Releases.** Installing the leaf at commit releases both old node copies and the pages
  it changed or folded unless another family member still holds them at
  that position. Reuse waits for the releasing flush and the
  [last reader](snapshots.md). A spill or successful publication frees any remaining shadow.
  [Cancellation](persistent-memory.md#bedrock-publication-and-cell-completion)
  restores surviving write grants and keeps any resident shadow for retry.
- **Atomicity**: the pages and nodes are written before the records
  reach them, the records before the superblock, so a crash leaves the
  older superblock reaching nothing that was overwritten.

```mermaid
sequenceDiagram
  participant C as cell
  participant S as Bedrock
  participant D as store.img
  C->>S: first store to a window
  S->>S: the shadow: the unit copied to a free unit#59; the window opens
  C->>S: COMMIT
  S->>S: freeze the set and diff resident writes
  S->>S: hash the changed pages#59; the node from the old one#59; the fold#59; hash the node
  S->>D: write private leaves
  S->>D: verify earlier spills
  S->>S: take publisher and adopt private leaves
  S->>D: write the nodes above
  alt preparation fails
    S->>S: erase marks and restore reservations and grants
  else decide to publish
    S->>S: take WRITE holds and consume retirement handles
    S->>S: switch roots and metadata, clean edits and notify readers
    S->>S: release holds
  end
```

## 4) Reading

A block's content into a unit: from the space's top down the nodes on
its path, each from its first copy or its second when the first fails
its check or its hash; then its level 1 node with the pages in use
after it in one read, up to eight pages, and each run of its pages that
read did not cover; zero pages zeroed, every page hashed against the node. A page
that fails fails the block, reported once with its place, and a node
whose two copies both fail fails every block under it: a snapshot's map
returns `SYS_E_IO`. Failure on a later ordinary fault ends the accessing
cell in either view (docs/project.md 10). A block written whole is read in one read of
2 MiB, its pages hashed to give its node and the node's hash checked.
The node stays with the unit for the next commit. A huge unit is read
into whole. Before either kind is loaded, Bedrock admits all its
missing backing. A small block is verified in a staging buffer and only
its nonzero pages are copied. Missing pages remain covered by the unit's
promise through eviction, release or a residency recount. A cell's start
includes 2 MiB for heap block zero if no existing unit holds it.


## 5) In Bedrock

- `lib/ostore.c`, the core: the level 1 node, its write and read, the
  run, the fold, the block written whole, the zero hashes.
- `bedrock/store.c`, which embeds it: the diff of a block against its shadow
  and the pages a small unit holds, made the core's bits of what may
  have changed. The store counts each block it accepts in a transaction,
  including unchanged writes, discards and adopted private leaves. Bedrock
  reports the largest such count at shutdown alongside the totals for
  commits, pages, nodes, folds and flushes. A successful commit needs no
  console output. Read errors still report the affected places.
- `bedrock/space.c` saves a shadow at the first write when possible.
  It passes the cached node, bytes and any shadow to `store_stage` for
  both eviction and commit. The frame stays dirty until
  eviction or successful publication.
- `tools/corrupt.sh page <n>` and `node <n> [<m>]`: a page or a node's
  copy broken, for the test.
- `cell/sys.h`: nothing. The commit's result, `COMMITTED`, `REVISION`
  and the snapshot mapping are as they are.

## 6) Programs

- [`tests/pages`](../tests/pages.c) grows its default store to 32 blocks.
  It commits one byte in block 0, then one byte in each block. It times
  1,000 commits to page 7 of block 0. Ten more single-page writes trigger
  folds once the block occupies eight runs. The shutdown report gives
  the total folds. A snapshot checks every mark. Each later boot checks
  the previous value and commits the next value and its heap record
  together. With `fork=0` the originals stay unchanged.

  To test recovery, boot `tests/pages` twice on a disposable disk. Stop
  the guest and find the current locations before damaging any copy.

  ```sh
  gmake _build/storeverify
  _build/storeverify disk.img --places
  ```

  Find the record with logical page 515 (block 1, page 3). For that
  record, take the physical numbers after `at` for page 7 and both node
  copies of block 0. Use `P` for page 7, `N` for `node copy 0` and `M`
  for `node copy 1`. The verifier lists each reachable data page and
  each page of a level 1 node under the first record that reaches it.
  Use a separate copy of the disk for each case. Locations can change
  after a commit.

  - `tools/corrupt.sh -f copy.img node N` breaks the first copy.
    The next boot reports the damage and reads the second copy.
    Use `node N M` to break both copies.
  - `tools/corrupt.sh -f copy.img page P` breaks the data page. The next
    boot reports the failed hash and faults on first access to block 0.
- [`tests/pressure`](../tests/pressure.c) maps 514 blocks, writes and
  publishes three revisions and reloads two older snapshots after
  eviction. It checks the latest bytes again after reopening.
- The apps of M2 to K4 unchanged: `tests/counter`, `tests/race`, `tests/bench`, `tests/notes`, `tests/board`,
  `tests/kv`, `tests/kvt`, `tests/kvsync`, `tests/revision` with
  `tests/revreader`, `sys.replicator` with `tests/journal`; their numbers
  taken again.

## 7) Acceptance

[Page-revision measurements](measurements/k5-steps-2-4-page-revisions.md) · [Version 3 measurements](measurements/store-v3.md)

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
   which Bedrock would have to verify against the parent anyway.)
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
6. **Store compatibility follows the [on-disk contract](store.md).**
   Bedrock opens version 7. The earlier supervisor read versions 3–6,
   upgraded the format when an operation needed a newer feature and
   refused version 2 at open.
7. **Whole past `OSTORE_WHOLE_PAGES`, 256 pages.** Past half a block
   changed, a node and its pages buy nothing over a block written whole
   into a free extent, which also resets the fold. (Always by the page: a
   block changed everywhere would still fold its way to a whole one, in
   more steps.)
8. **The level 1 node in memory per unit**, 20 KiB + 24 bytes,
   20 MiB + 24 KiB over the least pool's 1,024 units and about 1%
   of the units' memory on any pool. The host backs each on first
   use when Bedrock checks room for the unit (bedrock/space.c, `unit_room`).
   The commit needs the block's page hashes and places, and the load has
   them in hand. (Reading the node from the drive at commit: 20 KiB a
   dirty block on the commit path.)

