# K5: page revisions

Status: specification, 2026-11-09, first version, after K4 (docs/kvr.md,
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
  more. A whole revision is written only when the delta would carry more
  than `STORE_DELTA_MAX` (256) pages, when the changes are most of the
  block anyway.
- **Reading a block** reads the manifest, then for each extent it names
  the run of slots that holds its pages, at most `STORE_SPREAD_MAX`
  reads, and hashes every page against the manifest; a page that fails
  fails the revision, and the parent is read as today.

## 2) The format, version 2

The device, extent 0, the superblock but for its version, the table's
place and size, and the space entry are version 1's (docs/store.md), and
so are the heap header, the key-value store's pages and the tree, which
the cell side writes. A version 2 superblock's identity is never zero:
`format` draws it, and a superblock without one does not verify. What
changes is the block entry and what an extent holds.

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
| 5 to 5 + count − 1 | the pages this revision changed, in page order |
| the rest | zero |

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
  in about 100 µs; a unit that is dirty already, or a pool with no free
  unit, gets none. The shadow stays with the unit until the commit that
  writes the block, through a cell's exit like the dirt itself.
- **The diff.** At commit, a dirty block with a shadow is compared to it
  page by page, a 2 MiB `memcmp` in well under 100 µs; the pages that
  differ are the revision's own. Without a shadow every page is hashed
  and compared to the parent's manifest, 2 MiB of hashing, 1 ms, the
  same answer slower.
- **The parent's manifest** is in memory for every loaded unit, read or
  computed when the unit was loaded, so that the unchanged pages' hashes
  and locations are at hand, 18 KiB a unit.
- **The delta.** The changed pages are hashed, the manifest is built from
  the parent's with the changed pages' new hashes and their new locations
  in the fresh extent, the fold is applied, the manifest's hash is the
  revision's, and head, hashes and pages go to the extent in one write.
  More than `STORE_DELTA_MAX` changed pages, or no shadow and no parent,
  make a whole revision instead, written as version 1 wrote it.
- **The fold.** When the new revision would name more than
  `STORE_SPREAD_MAX` extents, the extent holding the fewest of its pages
  is folded: those pages are added to the delta from the unit in memory,
  since an unchanged page in the unit is the parent's page, and the
  extent leaves the list. Repeated until the list fits. A whole revision
  holds most of a block's pages and is folded last, which is when the
  block has changed almost everywhere since it.
- **References.** The new revision's extents get a reference each; the
  grandparent's lose one each; the shadow's unit is free.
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

- **`apps/pages`**: a space of 32 blocks; one byte written in block 0 and
  committed: the commit's line says one page, and the drive got a page
  and a manifest, not 2 MiB; a byte in every block: 32 pages; the same
  page of block 0 written and committed 1,000 times: the block's
  revision names at most `STORE_SPREAD_MAX` extents throughout and the
  bytes written over the thousand are printed; a fork of the space, and
  the next commit on the fork leaves the parent's pages where they are;
  a snapshot mapping of the block reads back every page; the next boot
  reads it all back. `tools/corrupt.sh page` on a page of the current
  revision between boots: the next boot reports the page and uses the
  parent.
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
   keeps a manifest per unit, and the RAM snapshot one of its own. The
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
   Observable: acceptance 1.
3. The shadow in `sv/space.c`, and the diff by `memcmp`. Observable:
   acceptance 1 again, the commit's time in the line.
4. The measurements and the docs: docs/store.md rewritten for version 2,
   docs/m2.md 2 and 3, AGENTS.md. Observable: acceptance 3.

Each step builds and runs `apps/hello`. The store's format and the commit
path are high blast radius and get human review; `cell/sys.h` is not
touched.

Later, not in K5: the replicator's root hash in the meta page and
snapshots by the block (docs/kvr.md 9); pages shared between a snapshot
unit and the live unit in the pool, so that a snapshot of a block costs
its changed pages too; a converter from version 1, the day data in one
matters.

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
   kept data in a store they want; the contract keeps its promise, a
   written way to read the old format, by saying what version 1 was and
   that the converter comes with the first person who needs it. (An
   in-place upgrade at open: a whole image read and rewritten, for data
   no one has.)
7. **`STORE_DELTA_MAX` of 256 pages.** Past half a block the delta's
   bookkeeping buys nothing over a whole revision, which also resets the
   fold. (Always a delta: a block changed everywhere would still fold its
   way to a whole one, in more steps.)
8. **The manifest in memory per unit**, 18 KiB, 9 MiB over the pool. The
   commit needs the parent's hashes and locations, and the load has them
   in hand. (Reading the manifest from the drive at commit: 20 KiB a
   dirty block on the commit path.)
