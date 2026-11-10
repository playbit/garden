# K6: snapshots in the pool, and the root in the meta page

Status: done 2026-11-09, in four steps (section 8), after K5
(docs/revisions.md, done 2026-11-09). It takes two items from the "later"
lists of docs/kvr.md 9 (a root hash in the store's meta page; a snapshot
that costs no 2 MiB read and no pool unit of its own) and one from
docs/revisions.md 8 (pages shared between a snapshot unit and the live
unit). It changes the key-value store's meta page (docs/store.md, "The
key-value store") and nothing in `cell/sys.h`: a snapshot mapping means
what it meant, a committed revision pinned until the holder lets go
(docs/kvr.md 2). Section 9 lists the decisions.

## Goal

A reader in another cell pays, today, 2 MiB read from the drive and 512
hashes for every block of a snapshot mapping, and a pool unit per block
for as long as the mapping stands. The replicator (docs/kvr.md) is such a
reader three times over: a watch of block 0 per tree store, a snapshot of
the whole store at every `REVISION` to learn the new root, and a snapshot
of the whole store for every session, serving or pulling. docs/measurements.md
"K4 step 5" says what that costs: a snapshot of 32 blocks 79 ms, an idle
pull 13 ms of which the snapshots are all, and a watch per store that is a
pool unit per store, 64 of the pool's 512 for the replicator's table as
it is.

Since K5 the committed revision of a loaded block is already in the pool:
the block's unit while nothing has stored to it since its commit, and its
shadow once something has. K6 makes a snapshot window a window onto that
unit, so that a snapshot of a loaded block costs a memslot and nothing
else, and puts the tree's root hash into the store's meta page, so that
the replicator learns a root from the one page its watch maps. The
numbers to reach: a snapshot of 32 loaded blocks under a millisecond, an
idle round the cost of its two frames, a `REVISION` answered without a
store opened, and a watch that holds no unit of its own.

## Scope

- **One copy of the committed content** (decision 1): a snapshot window
  maps the block's unit, or its shadow when the block has one. A block
  not in the pool is read once, into a unit that then serves live
  mappings too.
- **The split at map time** (decision 2): the live content and the
  committed content part by a copy when a writable window is made under
  snapshot windows, or a snapshot is taken under a writable window;
  never at a store, which has no error to return. The first store copies
  as K5 does only when no snapshot shares the unit.
- **The shadow outlives the commit while windows map it** (decision 4):
  after the commit it is the old revision, pinned, freed with its last
  window.
- **The root hash in the meta page** (decision 5): a root entry of the
  key-value store's meta page gains the tree's root hash and a flag that
  says the root is a tree, written by `kvt_commit`; the store's meta
  page is version 2.
- **The replicator** reads a root from its watch's page and opens no
  store at a `REVISION`; its sessions' snapshots cost what the pool
  holds.
- **Out:** the directory, the lease, pushed deltas, journaled pulls,
  several peers, the Pi's transport (docs/kvr.md 9's list, unchanged);
  snapshots of a page range without a window; a watch without a
  mapping; the 16 KiB page (P1), which reshapes the block under all of
  this and is settled apart.

## 1) The model

```mermaid
flowchart LR
  subgraph pool["the block pool"]
    U["the block's unit<br/>live windows, writable or not"]
    S["its shadow: the committed content<br/>snapshot windows"]
  end
  U -- "a writable window made under snapshots,<br/>or a snapshot taken under a writable window:<br/>a copy, 60 µs" --> S
  U -- "the first store with no snapshot sharing:<br/>a copy, as K5" --> S
  S -- "COMMIT: the diff against it#59; then pinned by its windows<br/>as the old revision, or freed" --> X["an old revision in a unit of its own,<br/>until its last window goes"]
  D["the drive: a block not in the pool"] -- "one read, once" --> U
```

- **A unit is the committed content while it is clean**: no store since
  its commit, which `dirt` says. A snapshot window onto a clean unit with
  no writable window is the unit itself, shared with any read-only live
  window: nothing can change it before a writable window is made, and
  making one is an op.
- **The committed content parts from the live content by a copy**, into
  a free unit, the shadow of docs/revisions.md 3, which the commit diffs
  against. K5 took it at the first store, lazily, since a writable
  window that never stores wants no copy. K6 keeps that where no snapshot
  shares the unit, and takes it at map time where one does: when a
  writable window is made onto a unit that snapshot windows share, the
  snapshot windows move to the copy; when a snapshot is taken of a clean
  unit under a writable window, the snapshot maps the copy. Either way
  the first store finds the shadow in place and copies nothing, so a
  store never needs a unit it cannot get.
- **A snapshot of a dirty block** maps its shadow. A dirty block with no
  shadow, because the pool had no free unit at its first store, reads
  its committed revision into a unit, as today, and that unit becomes
  the shadow: its content is what the manifest describes, so the commit
  diffs against it as against any shadow.
- **At the commit** the live unit becomes the committed content again.
  The shadow is detached: freed when no window maps it, else kept as the
  old revision, pinned, never found for a mapping, freed when its last
  window goes. The holders hear `REVISION` as before; one that remaps
  gets the live unit, clean, or its new shadow.
- **The pool holds as many mappings as it did**: a shadow no window maps
  is disposable and evicted for a mapping, as since K5 step 3; one that
  windows map is a mapping's and stays. A snapshot pins a unit of its own
  only for an old revision someone still reads, or for a block whose
  owner is writing, where the shadow exists anyway.

## 2) The pool's rules

The unit's fields stay: `space`, `index`, `maps`, `dirt`, `snapshot`,
`shadow`, `shadow_of`. Their meaning after K6:

| unit | `shadow_of` | `snapshot` | found by `unit_find` | mapped by |
|---|---|---|---|---|
| the block's unit | NONE | 0 | yes | live windows; snapshot windows while clean with no writable window |
| its shadow, the committed content | the block's unit | 0 | no | snapshot windows |
| an old revision | NONE | 1 | no | snapshot windows, until the last goes |

The operations, each under `sv`'s lock:

- **`SPACE_MAP` with `SYS_SPACE_MAP_SNAPSHOT`** of block *b*: `U` is the
  block's unit, loaded if absent (the only read). If `U` is dirty: its
  shadow `S`, or, when it has none, a unit read from the committed
  revision that becomes its shadow; the window maps `S`. If `U` is clean
  and a writable window maps it in any cell, or it has a shadow already:
  its shadow `S`, taken now as a copy of `U` when it has none; the
  window maps `S`. If `U` is clean with no writable window and no
  shadow: the window maps `U`. So a unit never carries both a shadow and
  snapshot windows, which is what the split below requires. A copy or a
  read that finds no unit fails the map with `SYS_E_FULL`, nothing of
  the call staying, as today.
- **`SPACE_MAP` with WRITE**, live: `U` as above. If `U` is clean, has no
  shadow and snapshot windows map it: a copy `S` is taken, `U`'s shadow,
  and every snapshot window onto `U`, in every cell, is remapped onto
  `S`, read-only as it was; `SYS_E_FULL` when no unit can be had. Then
  the window maps `U`, read-only until its first store, as docs/m2.md 3
  says.
- **The first store** (`window_open`): when `U` has no shadow, a copy is
  taken if a unit is free, as K5 step 3 does; when it has one, nothing.
  Either way the store lands in `U`.
- **The commit** (`commit_write`): the diff against the shadow, or the
  hashing when there is none; then the shadow detached: `U.shadow` NONE,
  `S.shadow_of` NONE, `S` free when `S.maps` is 0, else `S.snapshot` 1.
- **A snapshot window released**: `S.maps` down by one; `S` free when
  that reaches 0 and `S` is an old revision; a shadow stays with its
  block, evictable while nothing maps it.
- **A live window released**, the unit's last, the unit clean: the unit
  is free; when it has a shadow, the shadow, which holds the same
  content, takes over as the block's unit with the unit's manifest, its
  snapshot windows sharing it, and is free too when nothing maps it. A
  dirty unit keeps its dirt and its shadow, as K5 says.
- **Eviction** (`unit_take`): a shadow with `maps` 0, never one with
  windows.
- **`REVISION`**: to every cell with a snapshot window onto the space, as
  docs/kvr.md 2 says, whichever unit the window maps.

```mermaid
stateDiagram-v2
  [*] --> Clean: loaded
  Clean --> Clean: a snapshot window shares the unit (no writable window)
  Clean --> Split: a writable window under snapshots, or a snapshot under a writable window (a copy)
  Clean --> Dirty: the first store (a copy if a unit is free, as K5)
  Split --> Dirty: the first store (no copy)
  Dirty --> Clean: COMMIT (the shadow pinned as an old revision while mapped, else freed)
  Split --> Clean: the writable window and the live windows go: the shadow takes over as the block's unit, its snapshots sharing it
```

Invariants, asserted where they are cheap: a snapshot window is never
writable; a unit a snapshot window maps that is not the block's unit is
its shadow or an old revision; a dirty unit has no snapshot windows of
its own, they are on its shadow; a unit with snapshot windows has no
shadow; the shadow's content is what the unit's manifest describes
(docs/revisions.md 3), which holds because it is copied while the unit is
clean or read from the revision, and never written, and is why a shadow
can take the unit's place with its manifest.

## 3) The root in the meta page

A root entry of the key-value store's meta page (docs/store.md, "The
meta page, page 0") grows from 16 to 48 bytes:

| offset | size | field | contents |
|---|---|---|---|
| 0 | 4 | page | the tree's root page, 0 for an empty tree |
| 4 | 4 | flags | bit 0 TREE: the root is a tree of docs/kvt.md, and `hash` is its root hash; other bits zero |
| 8 | 8 | txn | the transaction that last committed this root; 0 when the entry is unused |
| 16 | 32 | hash | with TREE, the tree's root hash as its last committer wrote it, zero for an empty tree; else zero |

The 16 entries are at 64 to 832, and the page is zero from 832. The meta
page's `version` is 2; a store at version 1 is refused by `kv_open` with
`KV_E_CORRUPT`, there being no data in one anyone keeps (docs/revisions.md
decision 6 and the rule behind it).

`kvt_commit` computes the top hash as `kvt_root_hash` does, a seek and a
step on the writer's transaction, and hands it to `kv` with the flag;
`kv_commit` writes it into the entry with the page and the transaction.
A fork copies the flag and the hash with the page; a root set from
another copies them; a dropped root clears them; a compaction keeps them.
A plain `kv` transaction on a root leaves the flag and the hash as they
were, which is right only for a root that is no tree: `kvt` is the one
writer of a tree root, as docs/kvt.md 1 says, and `kvt_verify` reports a
tree root whose entry's hash is not its top hash.

`kv_root_hash(page0, root, flags, hash)`: from the bytes of a meta page,
without opening the store, the flag and the hash of a root: for a reader
that has the page and nothing else, which the replicator's watch is.

## 4) The replicator

- **The watch** stays a snapshot of block 0 of every store, now a window
  onto the block's unit or shadow: no unit of its own while the store is
  loaded, and one read, once, for a store no cell has loaded.
- **The root** is read from the watch's page: `kv_root_hash` on it, after
  a remap at `REVISION`. No store is opened and no snapshot of the whole
  store is taken to learn a root. The magic and the TREE flag say whether
  the store is a tree, where `kvt_info` over an opened snapshot said it.
- **The sessions** map the whole store as a snapshot as before, now at
  the pool's price: nothing for a store whose owner is quiet, a copy per
  block the owner is writing, a read per block no one has loaded.
- Nothing in the frames, the rounds, the collect mode or the owner path
  changes.

## 5) In `sv`, `lib` and the tools

- `sv/space.c`: the snapshot map's choice of unit, the split at a
  writable map, the shadow kept while mapped, the release and eviction
  rules (section 2). `sv/store.c`: untouched. `cell/sys.h`: untouched.
- `lib/kv.c`, `lib/kv.h`: the root entry, `kv_root_hash`, the hash
  through the writer at commit, the version. `lib/kvt.c`: `kvt_commit`
  writes it; `kvt_verify` checks it. `lib/test/kv_test.c` and
  `lib/test/kvt_test.c` model the entry.
- `apps/replicator`: section 4. `docs/store.md`: the meta page.

## 6) Programs

- **`apps/revision`** and **`apps/revreader`** as docs/kvr.md 7, with the
  writer closing its store's handle after every commit and opening it
  again before the next write, so that the reader's snapshot takes every
  path in turn: the shared unit while the writer holds nothing, the copy
  when the writer maps WRITE under it, the shadow while the writer is
  mid-round, and the old revision pinned across a commit. The reader
  prints a snapshot of 1 block and of 32 timed as before.
- **`apps/pressure`** as docs/revisions.md 6, with its snapshot of block
  0 now mapping the block's shadow and taking no unit, and a snapshot of
  a block that never got a shadow reading the committed revision into a
  unit that becomes its shadow, the commit line saying one fewer block
  hashed without one.
- **`apps/kvt`**: every root hash it prints read back from the meta page
  too; **`lib/test/kv_test.c`**: the entry across forks, root sets, drops
  and compactions; **`lib/test/kvt_test.c`**: the meta page's hash equal
  to `kvt_root_hash` after every transaction.
- The apps of K1 to K5 unchanged, `apps/pages` and `apps/bench` among
  them: their numbers taken again where the pool changed.

## 7) Acceptance

1. `./run.sh _build/apps/revision.bin _build/apps/revreader.bin`: ten
   committed records read through snapshots that took each path, no
   torn read, a fault record at the end; the snapshot of 32 blocks
   under a millisecond when the writer is quiet.
2. `_build/kvtest` and `_build/kvttest` pass with the entry's checks;
   `apps/kv`, `apps/kvt`, `apps/kvsync` and the replicator apps run on a
   fresh image as before; a version 1 meta page is refused.
3. Two Gardens linked with `apps/replicator` and `apps/journal`, then
   `apps/kvrbench`, as docs/kvr.md 8: the same convergence; `sv`'s store
   report and the replicator's lines show no store opened at a
   `REVISION`.
4. docs/measurements.md has, before and after: a snapshot mapping of 1
   and 32 blocks, shared, split and from the drive; the `REVISION` to
   the reader; an idle round; a pull of 10 and 1,000 entries; a commit
   on one Garden to the notice on the other; the pool units the
   replicator holds with 1 and with 10 tree stores watched.
5. Tiger style: no new table; every loop over the units and the windows
   bounded as today; the invariants of section 2 asserted; a snapshot
   window never writable.

## 8) Order of work

1. `sv/space.c`: the snapshot window onto the block's unit or shadow, the
   split at map time, the shadow kept while mapped, the eviction rule;
   `apps/revision` closing its handle between rounds; `apps/pressure`'s
   expectations. Observable: acceptance 1, and every app of K5's list.
   Done 2026-11-09. A unit counts its writable windows and its snapshot
   windows beside its mappings. A snapshot maps the block's unit while
   it is clean with no writable window, else its shadow, taken then by a
   copy for a clean block under a writable window and by a read of the
   committed revision for a dirty block that got none; a writable map of
   a unit snapshot windows share takes the shadow and moves them onto
   it, in their cells' VMs; the first store copies only when the unit
   has no shadow and dies if snapshot windows are on it. The commit
   detaches the shadow: freed when nothing maps it, else an old
   revision, pinned, freed with its last window. When a clean block's
   last window goes and it has a shadow, the shadow takes over as the
   block's unit with its manifest, its snapshot windows sharing it. Only
   a shadow no window maps is evicted for a mapping. On a fresh image
   `apps/revision` with `apps/revreader`: ten rounds read at their
   committed revisions through snapshots that took every path, the
   REVISION 740 µs after the commit's call over nine (3,201 in a run
   with two 10 ms outliers), a snapshot of 1 block 110 µs under the
   writer's handle, 78 µs shared and 1,127 µs from the drive, of 32
   blocks 2,414, 1,309 and 26,714 µs, from 734 and 54,000 before: the
   shared path is the memslots' cost, about 40 µs each, the copy about
   70 µs a block over it. `apps/pages`'s snapshot of block 0 after the
   thousand commits 109 µs, from 739. `apps/pressure`: the snapshot of
   the last block read into a unit that became its shadow, the one of
   block 0 onto its shadow, the fresh space on an evicted shadow's unit,
   105 of 308 blocks hashed without a shadow, every block read back.
   Every app of K5's list ran as before, `apps/bench` apart, which
   fails on main as it is (`2f704d5`) at a Memory object of the whole
   Memory pool, before anything of the block pool: not this step's, and
   reported apart. Acceptance 1's millisecond for a snapshot of 32
   quiet blocks is missed: 1.3 ms, which is 32 memslots at about 40 µs
   each under nested virtualization, and no read; the criterion was
   written for the reads, and stands as missed until a person restates
   it. The independent review found a clean unit carrying both a shadow
   and snapshot windows, through a writable window closed without a
   store while a read-only window stayed and a snapshot had copied
   under it, so that the next writable map died at the split: a
   snapshot of a unit that has a shadow maps the shadow now, and
   `apps/pressure` ends with that sequence. It also found the
   pressure app's block 0 snapshot reading the drive, since the last
   block's snapshot had evicted its shadow first: block 0 is snapshotted
   first now; the pool's rules here and in docs/kvr.md 2 and
   docs/revisions.md said what K5 did; and `space_op_map` grown past
   seventy lines, split in two.
2. `lib/kv.c` and `lib/kvt.c`: the root entry with its flag and hash, the
   version, `kv_root_hash`, the model tests; docs/store.md. Observable:
   acceptance 2. Done 2026-11-09. The root entry is 48 bytes, the meta
   page version 2 and version 1 refused with `KV_E_FORMAT`;
   `kv_set_root_hash` marks the writer's root a tree with its hash, which
   `kv_commit` writes into the entry, a fork and a root set copy, a drop
   clears and a compaction keeps, and a transaction that is not the
   tree's leaves as it was; `kv_root_hash` reads a root's flag and hash
   from a page's bytes, by offset, with no store open. `kvt_commit` and
   the tree's making set the hash at every commit, the top hash as the
   writer sees it, zero for an empty tree; `kvt_verify` refuses a tree
   root whose entry lacks the flag or has another hash. `_build/kvtest`
   has a phase for the entry across a fork, a plain transaction, a root
   set, a drop and a compaction, and refuses a version 1 page;
   `_build/kvttest` checks the entry against `kvt_root_hash` after every
   model commit; `apps/kvt` checks every root hash it prints against the
   page. On a fresh image `apps/kvt` twice, `apps/kv` three times,
   `apps/kvsync` with `fork=1`, `apps/notes` twice, `apps/board`,
   `apps/kvtbench`, two Gardens with `apps/journal` linked three boots
   over, all as before.
3. `apps/replicator`: the root from the watch's page. Observable:
   acceptance 3. Done 2026-11-09. The watch keeps the address its
   snapshot of block 0 maps, and a store's root is the root entry there,
   by `kv_root_hash`: a tree when the flag says so. A `REVISION` maps the
   new revision's block 0 through a new handle, now the block's unit or
   its shadow and no read while the owner holds the store, then closes
   the old watch, which frees the old revision's unit; a commit between
   the map and the close raises a `REVISION` for the new handle too,
   which remaps again, and the old handle's goes with the handle. A
   remap that finds no unit keeps the old watch and says so. After the replicator's own direct
   pull its close frees the block's unit, so that remap reads block 0
   once. Nothing opens the store and nothing maps it whole to learn a
   root. A store whose page says a tree but which does not open as one,
   or whose tree does not begin, is left alone, unwanted, until its page
   changes, and served as NONE; one a cell holds, or the pool has no
   unit for, stays wanted for the next change; and a round starts for a
   change only, never for a kept store alone, which would spin, an
   OWNER and a tree found after HELLO among the changes: nothing a
   program keeps in its own store ends the replicator or the rounds. A
   pull records the remote root it pulled, not the one last hinted,
   since a hint mid-session names a later root. `sv` sends a `REVISION`
   per handle with a snapshot window, where it sent one per space per
   cell naming the first window's, which named a session's handle once
   the watch had moved to a higher window and left the watch deaf to
   commits during a session. The review of that found a cell that holds
   snapshot handles on a space it commits and never drains its queue
   filling `sv`'s table of pending `REVISION`s, keyed by handle and never
   reclaimed, and `sv` dying for it, which the per-handle events reached
   in three commits where K4 took hundreds: a handle's pending event goes
   with the handle when it leaves the cell now, so the table holds at
   most one per live handle, and `apps/revflood` is the test.
   The probe's `kv` and `kvt` are gone. Two Gardens with `apps/journal`
   linked three boots over: each replicator names the tree from its
   page at boot, the journals converge to two, four and six entries.
4. The measurements and the docs: docs/kvr.md's later list and section 1,
   docs/revisions.md 8's later list, AGENTS.md. Observable: acceptance 4.
   Done 2026-11-09. docs/measurements.md "K6" has acceptance 4's rows
   before and after: a snapshot of 1 and 32 blocks on the three paths,
   the REVISION, the pulls direct and through the owner, the idle pull,
   a commit on one Garden to the notice on the other (12 and 34 ms, from
   30 and 53), what a REVISION opens (nothing), and the pool's units
   with 6 and 26 spaces watched, 1 and 10 of them tree stores (6 and 26
   units, one per space, the cells' own shared) and with an owner running
   beside (none more). `sv` prints the
   pool's units by role at the end of a run. The idle pull's 12 ms turned
   out to be the link's frames, not the snapshots, which K4 had guessed.
   docs/kvr.md 1, 2 and 3 and its later list, docs/revisions.md 3, 6 and
   8, docs/project.md and AGENTS.md say what the pool and the replicator
   do now.

Each step builds and runs `apps/hello`. The pool's rules in `sv/space.c`
and the meta page's format are high blast radius and get human review;
`cell/sys.h` is not touched.

Later, not in K6: a snapshot of a page range into the cell's memory, for
a reader that wants one page and no window; the directory, the lease and
pushed deltas (docs/kvr.md 9); the Pi's transport.

## 9) Decisions

Proposed 2026-11-09. What else was considered is in parentheses.

1. **One copy of the committed content in the pool.** A snapshot window
   maps the block's unit while it is clean and unwritten, else its
   shadow, which K5 keeps for the diff anyway; the drive is read only for
   a block no one has loaded. (A unit per snapshot, read from the drive:
   2 MiB and 512 hashes per block per snapshot, and a unit held per
   watch. Pages shared between units: a window is one memslot over one
   unit, and 512 memslots per block is not a pool.)
2. **The split at map time, never at a store.** A map is an op and can
   say `SYS_E_FULL`; a store cannot, so the copy a snapshot needs is
   taken when the writable window or the snapshot is made, and the first
   store finds it. Where no snapshot shares the unit, the first store
   copies lazily as K5 does, so that a writable window that never
   stores costs nothing. (A copy at every writable map: a program that
   maps 256 blocks and touches one would fill the pool with shadows.)
3. **The snapshot windows move to the copy; the live unit keeps its
   identity.** The block's unit stays what `unit_find` finds and what
   every live window maps; the few snapshot windows are remapped in
   their cells' VMs, as `commit_close` remaps windows in other cells
   today. (The writable mapping taking the copy: every live window of
   the block would move, and a read-only live window in another cell
   would read stale content.)
4. **A shadow with windows outlives its commit as the old revision.**
   The revision guarantee of docs/hypercell.md 2 holds for the holder,
   who hears `REVISION` and remaps when it wants the new one. (Freeing
   the shadow at commit and remapping its holders onto the live unit:
   a reader's revision changed under it without its say.)
5. **The root hash in the meta page, written by the tree's committer.**
   The replicator learns a root from one page, and a program that shows
   a store's root reads a field. The flag says tree, since an empty
   tree's hash is zero. (`kvt_info` over a snapshot of the whole store
   at every `REVISION`: a store opened, a reader begun and the top
   sought, for one hash. A hash kept by `sv`: `sv` knows no trees.)
6. **The meta page is version 2 and version 1 is refused.** Garden is
   unreleased (docs/revisions.md decision 6). (Reading both: a second
   shape of the entry kept for data no one has.)
7. **A shadow a window maps is not evicted.** It is a mapping's unit;
   the pool holds as many mappings as it did, since a snapshot no longer
   takes a unit beside the shadow. (Evicting it and moving its windows
   to a fresh read of the revision: a read under pressure, for a reader
   that may be mid-page.)
