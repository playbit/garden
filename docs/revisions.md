# K5: page revisions

Status: done 2026-11-09, in four steps (section 8), after K4 (docs/kvr.md,
done 2026-11-09). It is the format version docs/m2.md decision 7
reserved: "page-granular revisions inside a block are a later format
version". It changes docs/store.md, the on-disk contract, to version 2,
and nothing in `cell/sys.h`: a commit means what it meant. docs/m2.md 2
and 3 are the design it refines, and decision 14 there, dirt per block by
write protection at stage 2, stands. Section 9 lists the decisions.

## Goal

A transaction's cost is the pages it changed, not the blocks it touched.
Today every block a transaction dirtied is hashed whole and written whole
at commit, 2 MiB each, about 2 to 3 ms however small the change, and the
store's measurements since K1 show it as the floor under everything: a
commit of one entry, a REVISION's delay, a sync round. After K5 a one-page
change costs a page's hash and a page's write, under the memory compare
that finds it, and a block is read back in at most a handful of reads.

## Scope

- **A revision is named by its pages** (decision 1): its hash is the hash
  of a manifest of 512 page hashes, so it is content-addressed as before,
  and a block's pages may live in several extents, the ones the revisions
  before it wrote them in.
- **Two kinds of revision on disk** (decision 2): whole, as version 1
  wrote, and delta, a manifest and the pages it changed in one extent.
- **The changed pages are found by comparing against a shadow** of the
  block taken at its first write in the transaction (decision 3), or by
  hashing every page when the pool has no room for one.
- **The fold** (decision 4) keeps a revision within `STORE_SPREAD_MAX`
  extents by moving the pages of the extent that holds the fewest into
  the new delta, from memory, so that a block never fragments and the
  whole 2 MiB is rewritten only when most of it changed.
- **Zero pages are not stored** (decision 5): a sparse block costs its
  nonzero pages.
- **Format version 2** (decision 6): a version 1 image is refused with a
  message; no one has kept data in one.
- **Out:** dirt per page at stage 2, which decision 14 of docs/m2.md
  tried and rejected; a change to the key-value store, whose 4 KiB pages
  already are the revision's pages; the heap header; the replicator's own
  savings of docs/kvr.md 9, a root hash in the meta page and snapshots by
  the block, which are K4's follow-ups and not this; compression;
  deduplication of pages across blocks, which the content addressing
  would allow and nothing asks for.

## 1) The model

```mermaid
flowchart LR
  subgraph E["the block's current revision: 512 pages"]
    M["manifest, in extent 71<br/>512 page hashes, and 512 locations<br/>the hash of the 512 hashes = the revision's hash"]
  end
  M -- "pages 0, 7, 300 changed" --> D["extent 71: delta<br/>slots 0 to 4 the manifest, slots 5 to 7 the pages"]
  M -- "pages 8 and 9, changed earlier" --> D2["extent 44: an older delta"]
  M -- "the other 507 pages" --> W["extent 12: a whole revision<br/>512 slots, page i at slot i"]
  M -. "pages never written" .-> Z["the zero page: no slot"]
```

- **A revision** is still the content of one block at a generation, and
  its hash still names that content: it is the SHA-256 of its manifest,
  the 512 page hashes in page order, 16 KiB. Two blocks with the same
  bytes have the same hash, wherever their pages lie, so forks share
  revisions, the hypercell's revision vector (docs/hypercell.md 2) means
  what it meant, and a revision verifies page by page.
- **Pages live in extents.** A delta revision's extent holds its manifest
  and the pages it changed, packed; every other page is where an earlier
  revision put it, which the manifest says. A whole revision's extent
  holds all 512 pages, page i at slot i, and needs no manifest on disk.
- **A commit** compares the dirty block against its shadow, the block as
  it was at the transaction's first write, hashes the pages that differ,
  and writes them with a manifest into one fresh extent. The parent's
  pages that did not change keep their hashes and their places.
- **The fold** keeps a revision from naming more than `STORE_SPREAD_MAX`
  (6) extents: when a new delta would be the seventh, the pages of the
  revision's extent that holds the fewest of them move into the new
  delta, copied from the block in memory, and that extent is named no
  more. A whole revision is written only when more than `STORE_DELTA_MAX`
  (256) pages changed, counted before the fold, when the changes are most
  of the block anyway.
- **Reading a block** reads the manifest, then for each extent it names
  the run of slots that holds its pages, at most `STORE_SPREAD_MAX`
  reads, and hashes every page against the manifest; a page that fails
  fails the revision, and the parent is read as today.

## 2) The format, version 2

docs/store.md is the contract and has every offset. The device, extent
0, the superblock but for its version, the table's place and size, and
the space entry are as version 1 had them, and so are the heap header,
the key-value store's pages and the tree, which the cell side writes. A
version 2 superblock's identity is never zero: `format` draws it, and a
superblock without one does not verify. What changed is the block entry
and what an extent holds.

### The block entry, 128 bytes

| offset | size | field | contents |
|---|---|---|---|
| 0 | 4 | space | as version 1 |
| 4 | 4 | index | as version 1 |
| 8 | 8 | generation | the transaction that wrote the current revision |
| 16 | 8 | parent_generation | the parent revision's, 0 for none |
| 24 | 4 | extent | the current revision's extent: its manifest's for a delta, its pages' for a whole one |
| 28 | 4 | parent_extent | the parent revision's, 0 for none |
| 32 | 32 | hash | the current revision's hash: SHA-256 of its manifest's 512 page hashes |
| 64 | 32 | parent_hash | the parent's, zero for none |
| 96 | 2 | flags | bit 0: the current revision is a delta; bit 1: the parent is |
| 98 | 2 | | zero |
| 100 | 12 | extents | the extents the current revision names, `extent` first, up to `STORE_SPREAD_MAX` as `uint16_t`, 0 after the last |
| 112 | 12 | parent_extents | the parent's, likewise |
| 124 | 4 | | zero |

### A delta extent

| slot | contents |
|---|---|
| 0 | the manifest head: magic `GRDNPAGE` (8), version 2 (8), space (4), index (4), generation (8), the count of pages in this extent (4), zero (4), then 512 locations of 4 bytes, page i's at 40 + 4 i: `extent << 16 | slot`, 0 for the zero page; the rest of the slot zero. The space is the one that wrote the delta, for a person: a fork shares the extent under another space, so the reader checks the index and the generation against the entry, not the space |
| 1 to 4 | the 512 page hashes, page i's at 32 i |
| 5 to 5 + count − 1 | the revision's pages in this extent, in page order: the pages that changed, and any a fold moved in |
| the rest | not read: an extent freed and used again keeps old bytes there |

A whole extent is version 1's: 512 pages, page i at slot i, no head; its
manifest is implied, every location this extent and slot i, every hash
the page's.

The locations of a delta obey its head and the entry: every one names a
slot below 512 of an extent in the entry's list; those naming the delta's
own extent are its changed pages, at slots 5 to 5 + count − 1 in page
order, count of them as the head says. An entry's list names no extent
twice; a whole revision's list is its one extent; a parent that is none
has an empty list and no delta flag. A reader refuses a manifest, an
entry or a list that says otherwise, as it refuses a page that fails its
hash.

### The zero page

A page never written has the zero page's hash, the SHA-256 of 4,096 zero
bytes, and location 0, 0; no extent holds it. A block of a space with no
entry reads as zero as before.

### Extents in use

An extent is in use when any block entry names it in `extents` or
`parent_extents`. `sv` counts, per extent, the revisions that name it; a
fork adds one for every extent of every revision it copies, a commit that
retires a grandparent removes one for each of its extents, and an extent
whose count reaches zero is pending until the flush that makes that
transaction durable, then free, as in version 1.

### Version

The superblock's `version` is 2. A superblock of version 1 does not
verify under this `sv`, which says so and names the image: no one has
kept data in a version 1 store, so there is no converter; the day
someone has, there is.

## 3) The commit

- **The shadow.** A writable window's first store in a transaction
  already leaves the cell (docs/m2.md 3). Before `sv` opens the window it
  copies the block's unit to a free unit of the pool, the shadow, 2 MiB
  in about 60 µs on a unit used before and several hundred on one the
  host has not faulted in; a unit that is dirty already, or a pool with
  no free unit, gets none. A shadow no window maps is disposable: a
  mapping that finds no free unit takes such a shadow's, and that block
  is hashed at its commit, so the pool holds as many mappings as it did
  without shadows, 512 units less the dirty ones, and a commit's line
  says how many of its blocks were hashed without one. Snapshot windows
  map a shadow too, since it is the committed content, and keep it
  (docs/snapshots.md 2). Otherwise the shadow stays with the
  unit until the commit that writes the block, through a cell's exit
  like the dirt itself, and through a commit the store refused.
- **The diff.** At commit, a dirty block with a shadow is compared to it
  page by page, every byte of a page folded into one, which `sv`'s
  compiler vectorizes (its `memcmp` is a byte loop), 2 MiB in well under
  100 µs; the pages that differ are hashed and are the revision's own,
  and a page that is its shadow's is what the manifest says, the zero
  page or the parent's. Without a shadow every page is hashed and
  compared to the parent's manifest, 2 MiB of hashing, 1 ms, the same
  answer slower.
- **The parent's manifest** is in memory for every loaded unit, read or
  computed when the unit was loaded, so that the unchanged pages' hashes
  and locations are at hand, 18 KiB a unit.
- **The delta.** The changed pages are hashed, the manifest is built from
  the parent's with the changed pages' new hashes and their new locations
  in the fresh extent, the fold is applied, the manifest's hash is the
  revision's, and head, hashes and pages go to the extent in one write.
  The one rule for whole against delta: more than `STORE_DELTA_MAX`
  changed pages, counted before the fold, or a block its caller never
  loaded (the RAM snapshot's), make a whole revision instead, written as
  version 1 wrote it. A block with no revision yet is set against the
  zero manifest, every page the zero page, so its first revision is a
  delta of the pages it wrote; a block without a shadow is set against
  its manifest by hashing, the same answer slower.
- **The fold.** When the new revision would name more than
  `STORE_SPREAD_MAX` extents, the extent holding the fewest of its pages
  is folded: those pages are added to the delta from the unit in memory,
  since an unchanged page in the unit is the parent's page, and the
  extent leaves the list. Once is enough: the parent names at most
  `STORE_SPREAD_MAX` extents, so the new list is at most one too long,
  and the fewest of six holds at most a sixth of the unchanged pages, so
  a delta of `STORE_DELTA_MAX` pages grows to fewer than 300, within the
  507 slots its extent has. A whole revision holds most of a block's
  pages and is folded last, which is when the block has changed almost
  everywhere since it.
- **References.** The new revision's extents get a reference each; the
  grandparent's lose one each; the shadow's unit is free, or stays as
  the old revision while snapshot windows map it.
- **Atomicity** is version 1's: the extent is written before the table
  names it, the table before the superblock, so a crash leaves the older
  superblock naming extents nothing overwrote.

```mermaid
sequenceDiagram
  participant C as cell
  participant S as sv
  participant D as store.img
  C->>S: first store to a window
  S->>S: the shadow: the unit copied to a free unit#59; the window opens
  C->>S: COMMIT
  S->>S: the windows close#59; each dirty block against its shadow: the changed pages
  S->>S: hash the changed pages#59; the manifest from the parent's#59; the fold#59; hash the manifest
  S->>D: one write: the head, the hashes, the pages
  S->>S: the entry: parent = current, current = the delta#59; references#59; the shadow freed
```

## 4) Reading

A block's content into a unit: the entry's current revision. A whole
one is read as version 1 read it, 2 MiB, every page hashed and the
manifest's hash compared to the entry's. A delta's manifest is read from
its extent's first five slots and checked against the entry's hash; then
for each extent it names, the run of slots from the lowest to the highest
the manifest places there, one read each, at most `STORE_SPREAD_MAX`; the
pages go to their places, zero pages are zeroed, and every page is hashed
against the manifest. Any mismatch fails the revision, reported once as
today, and the parent is read; when both fail the map returns
`SYS_E_IO`. The manifest read stays with the unit for the next commit.

## 5) In `sv`

- `sv/store.c`: the block entry, the manifest's shape and its use, the
  delta's write and read, the fold, the references by list, the zero
  page's hash, version 2; `store_tx_write` takes the shadow, or NULL.
- `sv/space.c`: the shadow unit taken at `window_open`, handed to
  `store_tx_write` at commit, freed after; and the manifest kept per
  unit, filled by every load and handed to every write, since the pool
  is where a loaded block lives. A unit's content is what it was.
- `tools/corrupt.sh page <extent> <slot>`: one page broken, for the test.
- `cell/sys.h`: nothing. The commit's result, `COMMITTED`, `REVISION`
  and the snapshot mapping are as they are.

## 6) Programs

- **`apps/pages`**: its default store, used raw, grown to 32 blocks on
  the first boot; one byte written in block 0 and committed: the commit's
  line says one page, and the drive got a page and a manifest, not 2 MiB;
  a byte in every block: 32 pages; the same page of block 0 written and
  committed 1,000 times, timed: a thousand deltas of one page, the
  block's revision naming three extents throughout and no fold; then ten
  pages of block 0, one per commit: the fourth would name a seventh
  extent and folds, and so does every one after, the commit lines saying
  two pages, three at the tenth, and `sv`'s report at the end the folds;
  a snapshot mapping of
  the store reads back every page. Every later boot checks what the boot
  before left and commits one more value into the page; with `fork=0` it
  does so on forks of heap and store, leaving the originals as they were.
  `tools/corrupt.sh page` on the current revision's page between boots:
  the next boot reports the page and uses the parent. The bytes are `sv`'s:
  the pages in every commit line, the totals in its report.
- **`apps/pressure`**: a space of three fifths of the pool's units, 307
  of 512, a byte stored in every block, which with the heap maps 308
  units and fills the rest with shadows; then a snapshot of block 0 onto
  its shadow, a snapshot of the last block, which got no shadow, read
  into a unit that becomes its shadow by taking an unmapped shadow's,
  and a fresh space's mapping, which takes one too; a commit of both
  spaces, whose line says how many blocks were hashed without a shadow;
  four blocks read back from the drive: block 1, whose shadow was
  evicted, the last block, block 0 and the fresh space's; and a
  snapshot under a read-only window after the writer closed, which maps
  the shadow, so that a writable map after it splits nothing
  (docs/snapshots.md 6).
- The apps of M2 to K4 unchanged: `apps/counter`, `apps/race` with
  `apps/writer`, `apps/bench`, `apps/notes`, `apps/board`,
  `apps/kv`, `apps/kvt`, `apps/kvsync`, `apps/revision` with
  `apps/revreader`, `apps/replicator` with `apps/journal`; their numbers
  taken again.

## 7) Acceptance

1. `apps/pages` as section 6 says, every check printed.
2. Every app of M2 to K4 runs as before on a fresh image, and a version 1
   image is refused with its message.
3. docs/measurements.md has, before and after: a commit of one page in a
   block, in bytes written and time; `apps/kvt`'s 1,000 transactions of
   one put; the tree store's commit with `SYNC`; `apps/revision`'s
   REVISION delay; the replicator's commit-to-notice time of K4 step 5;
   `apps/bench`'s numbers; a block read back after 1,000 one-page
   commits, in reads and time; and the shadow's cost per dirty block.
4. Tiger style: the manifests, the shadows and every list fixed, every
   loop bounded by the pages, the extents or the spread, no recursion.

## 8) Order of work

1. The format: the block entry, manifests, whole and delta revisions
   read and verified, references by list, the zero page, version 2 and
   the refusal of version 1; the commit still writing whole revisions.
   Observable: every app of acceptance 2 on a fresh image. Done
   2026-11-09. A revision's hash is its manifest's from here on, so a
   whole revision is hashed by the page at commit and at read, 512 hashes
   of 4 KiB in place of one of 2 MiB, at the same cost; its manifest is
   implied, every page in its extent at its own slot. A delta's manifest
   is read from its extent's first five slots and checked against the
   entry, every location against the entry's extent list, and its pages
   gathered in one read per extent named, then verified by the page; no
   commit writes one yet, so the path is exercised in step 2. The pool
   keeps a manifest per unit; the RAM snapshot's blocks are written whole
   and read back through one of its own. The
   entry's extent lists carry the references: a fork copies the current
   revision's list and references each, a retiring grandparent releases
   each. A version 1 image is refused at open with the message. On a
   fresh image: `apps/hello`, `apps/counter` twice and again after
   `tools/corrupt.sh extent` on its revision, which used the parent,
   `apps/memory`, `apps/space`, `apps/kv` over three boots, `apps/kvt`,
   `apps/uncommitted`, `apps/notes`, `apps/race` with `apps/writer` and
   alone, `apps/revision` with `apps/revreader`, `apps/kvsync` with
   `fork=1`, two Gardens with `apps/replicator` and `apps/journal`, and
   `apps/bench`, whose numbers are in docs/measurements.md "K5 step 1",
   within the noise of M2's and M3's. The independent review
   (tools/agent-code-review.md) found the delta reader checking the
   head's space against the entry's, which a fork's entry does not share,
   so a forked space's deltas would have failed to read from step 2 on;
   the reader now checks the index and the generation, and the head's
   space is for a person. It also had the reader enforce what the format
   says of lists and locations, name a delta's failure for what it is,
   and found the K4 REVISION delay measured across two cells' counters,
   which are not one clock: `apps/revision` and `apps/revreader` time it
   by the host's clock now, and docs/measurements.md has the corrected
   number.
2. Deltas: the diff by hashing every page against the parent's manifest,
   the delta written, the fold; `apps/pages`; `tools/corrupt.sh page`.
   Observable: acceptance 1. Done 2026-11-09. A commit hashes every page
   of a dirty block and sets it against the manifest as loaded: the same
   page keeps the parent's hash and place, a page of zeros becomes the
   zero page, the rest are the revision's own and go into the new extent
   after the head and the hashes, in page order, in one write; the
   manifest in memory becomes the new revision's for the next commit. A
   block its caller never loaded, the RAM snapshot's, is written whole;
   so is one with more than `STORE_DELTA_MAX` changed pages before the
   fold. The fold counts the unchanged pages per extent they lie in and,
   when the new extent and theirs are seven, moves the fewest into the
   delta; once is enough, since the parent names six at most. The commit line says
   the pages written, and `sv` reports the run's commits, whole
   revisions, deltas, pages and folds at the end. On a fresh image
   `apps/pages`: one byte in block 0 is one page at commit, a byte in
   every block 32 pages, and a thousand commits of one page are a
   thousand deltas of one page, 2,197 µs each with the flushes among
   them, and no fold: a hot page moves to each new delta and the extent
   before drops out of the list, so a revision that changes the same
   pages never spreads; then ten pages of block 0 one per commit, the
   fourth and every one after folding the extent with the fewest pages
   into the new delta, two pages a commit and three at the tenth, seven
   folds in `sv`'s report; the snapshot read every page back; the next boot
   found the last value, found the one before it after
   `tools/corrupt.sh page` broke the delta's page, which `sv` reported
   for what it was, and a boot on forks committed deltas of its own and
   left the originals as they were. Every app of step 1's list ran as
   before on the same image. The independent review found the zero pages
   a whole revision stored staying located, and the fold then copying
   them as own: a page of zeros is the zero page before it is the same
   page now. It had the commit check the caller's manifest against the
   entry's extent list, the pair of the reader's check; found the second
   bound on a delta's pages dead, since one fold adds at most a sixth of
   the pages; and asked for the fold to be exercised, which the ten pages
   do.
3. The shadow in `sv/space.c`, and the diff by the page. Observable:
   acceptance 1 again, the commit's time in the line. Done 2026-11-09.
   A unit's first store in a transaction copies it to a free unit before
   the store lands, which the unit names as its shadow and the shadow
   names back; `unit_find` never finds a shadow, and the commit hands it
   to `store_tx_write`, which compares page by page and hashes only the
   pages that differ, then frees it. The commit line ends with the time
   from the transaction's first write to its close, and `sv`'s report
   says how many blocks a shadow told apart. `apps/pages` on a fresh
   image: the thousand one-page commits 1,603 µs each with the flushes
   among them, from 2,197 before the shadow, the store's own part about
   200 µs by the line; the seven folds and every check as in step 2;
   every one of its 1,044 revisions diffed by a shadow. `apps/bench`,
   two runs: a commit of one block without `SYNC` 422 and 388 µs, from
   1,164; the shadow's copy about 60 µs a block when the pool's units
   have been used (the first store to each of 32 blocks after a commit
   11.2 and 10.6 ms, from 9.0) and several hundred µs on units the host
   has not faulted in yet, which is the host's page faults, not the copy
   (the fill of a fresh 64 MiB space 44 and 68 ms, from 28); a whole
   revision of 32 blocks costs what it did, and the 256 blocks with
   `SYNC` 514 and 504 ms, from 451, a mixed path: 289 units mapped and
   223 shadows, the heap's among them, fill the pool, so 34 of the 256
   blocks are hashed without one, and the rest pay the copy and the
   compare before the hashing a block changed everywhere needs anyway.
   `apps/revision`
   with `apps/revreader`: the REVISION 818 µs after the commit's call
   over nine, from 3,517 with the hashing of step 2. Every app of step
   1's list ran as before, `apps/counter` after `tools/corrupt.sh extent`
   among them. The independent review found a shadow holding a unit a
   later mapping needs, so that a snapshot or a fresh space's map failed
   with `SYS_E_FULL` where it had not: a mapping that finds no free unit
   now takes a shadow's, which `unit_take` evicts, and its block is
   hashed at commit, which `apps/pressure` exercises; the commit line
   says how many blocks were hashed without a shadow, since the
   fallback was silent; and a shadow unit asserts, when freed, that it
   was never mapped and never dirty.
4. The measurements and the docs: docs/store.md rewritten for version 2,
   docs/m2.md 2 and 3, AGENTS.md. Observable: acceptance 3. Done
   2026-11-09. docs/measurements.md "K5 steps 2 to 4" has acceptance 3's
   table, before and after, the before taken on the merge base built in
   a worktree of its own the same day; `apps/pages` times a snapshot of
   block 0 after the thousand commits for it. docs/store.md describes
   version 2 alone, docs/m2.md 2 and 3 the entry, the revisions, the
   shadow and the delta, AGENTS.md `apps/pressure` and `tools/corrupt.sh
   page`; decision 6 says where version 1 went.

Each step builds and runs `apps/hello`. The store's format and the commit
path are high blast radius and get human review; `cell/sys.h` is not
touched.

Later, not in K5: a converter from version 1, the day data in one
matters. The replicator's root hash in the meta page and a snapshot that
shares the block's unit or its shadow in the pool were K6
(docs/snapshots.md).

## 9) Decisions

Proposed 2026-11-09. What else was considered is in parentheses.

1. **A revision's hash is the hash of its page hashes.** Content
   addressing survives the pages moving between extents, and a revision
   verifies page by page, so a single bad page names itself. (The hash
   of the 2 MiB content: it would cost the whole block's hashing at every
   commit, which is half of what K5 removes.)
2. **Whole and delta, in one extent each.** A delta is its manifest and
   its pages in one write; a whole revision is version 1's and the
   natural end of a block that changed everywhere. (Deltas chained to
   their parent: reads unbounded, and the parent's extent never free.
   Pages in a separate page store with their own allocator: a second
   format.)
3. **The shadow at the first write, in the pool.** The exit is already
   taken, the copy is 100 µs, the compare 50, and the pool is where 2 MiB
   lives; without room the commit hashes every page instead, which is
   what it did before, minus the write. (Dirt per page from the KVM dirty
   log: decision 14 of docs/m2.md measured it at 512 faults a block.
   Hashing every page always: 1 ms a block, a tenth of the gain. The cell
   runtime tracking pages at stage 1: a cell's word about what it wrote,
   which `sv` would have to verify against the parent anyway.)
4. **The fold, bounded by `STORE_SPREAD_MAX` of 6.** Six fits the entry's
   128 bytes with the parent's list beside it, bounds a read to seven
   reads, and the extent with the fewest pages is folded first, so that
   a whole revision, which holds most pages, is rewritten only when it
   holds few. (A rewrite whole at the bound: every sixth commit of a hot
   page would write 2 MiB. A longer list in a bigger entry: the table's
   slots move and grow for a bound nothing yet needs.)
5. **Zero pages are not stored.** A fresh block with one byte in it is
   one page on the drive, and a block that was never written stays an
   entry with no revision. (Storing zero pages: 2 MiB for the first byte
   of every block.)
6. **Version 2 refuses version 1.** Nothing is released and no one has
   kept data in a store they want. Settled with Rasmus 2026-11-09: Garden
   is unreleased, and breaking format and ABI changes are fine, so
   docs/store.md describes version 2 alone, version 1's shapes stay in
   its history, and a converter comes with the first person who needs
   one. (An in-place upgrade at open: a whole image read and rewritten,
   for data no one has.)
7. **`STORE_DELTA_MAX` of 256 pages.** Past half a block the delta's
   bookkeeping buys nothing over a whole revision, which also resets the
   fold. (Always a delta: a block changed everywhere would still fold its
   way to a whole one, in more steps.)
8. **The manifest in memory per unit**, 18 KiB, 9 MiB over the pool. The
   commit needs the parent's hashes and locations, and the load has them
   in hand. (Reading the manifest from the drive at commit: 20 KiB a
   dirty block on the commit path.)
