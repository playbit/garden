# K6: snapshots in the pool, and the root in the meta page

Status: built, every acceptance criterion of section 7 met. Acceptance
1's millisecond for a snapshot of 32 quiet blocks was missed at 1.3 ms
when this was built, 32 memslots at about 40 µs each under nested
virtualization and no read; a memslot is set in a third of that since
docs/measurements/memslot-wait.md, and the 32 take 0.45 to 0.57 ms. It
changes the key-value store's
meta page (docs/store.md, "The key-value store") and nothing in
`cell/sys.h`: a snapshot mapping means what it meant, a committed
revision pinned until the holder lets go (docs/kvr.md 2). Section 9
lists the decisions.

## Goal

Under K4 a reader in another cell paid 2 MiB read from the drive and 512
hashes for every block of a snapshot mapping, and a pool unit per block
for as long as the mapping stood. The replicator (docs/kvr.md) was such
a reader three times over: a watch of block 0 per tree store, a snapshot
of the whole store at every `REVISION` to learn the new root, and a
snapshot of the whole store for every session, serving or pulling.
docs/measurements/k4-step-5-numbers.md says what that cost: a snapshot
of 32 blocks 79 ms, and a watch per store that was a pool unit per
store, 64 of the pool's 512 for the replicator's table.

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
  U -- "SPACE_DISCARD with snapshot readers" --> X
  U -- "a writable window made under snapshots,<br/>or a snapshot taken under a writable window:<br/>a copy, 60 µs" --> S
  U -- "the first store with no snapshot sharing:<br/>a copy, as K5" --> S
  S -- "COMMIT: the diff against it#59; then pinned by its windows<br/>as the old revision, or freed" --> X["an old revision in a unit of its own,<br/>until its last window goes"]
  D["the drive: a block not in the pool"] -- "one read, once" --> U
```

- **A clean live unit** holds the committed content unless a whole-block
  discard is pending. In that case it holds working zeros, costs no dirty
  unit and a snapshot reads the previous committed block separately. A snapshot window onto a clean unit with
  no writable window is the unit itself, shared with any read-only live
  window: nothing can change it before a writable window touches it,
  which splits first.
- **The committed content parts from the live content by a copy**, into
  a free unit, the shadow of docs/revisions.md 3, which the commit diffs
  against. K5 took it at the first store, lazily, since a writable
  window that never stores wants no copy. K6 keeps that where no snapshot
  shares the unit, and takes it before the first store where one does:
  when a writable window's first access finds a unit that snapshot
  windows share, the snapshot windows move to the copy; when a snapshot
  is taken of a clean unit under a writable window, the snapshot maps
  the copy. Either way the first store finds the shadow in place and
  copies nothing.
- **A snapshot of a dirty block** maps its shadow. A dirty block with no
  shadow, because the pool had no free unit at its first store, reads
  its committed revision into a unit, as today, and that unit becomes
  the shadow: its content is what the unit's level 1 node describes, so the commit
  diffs against it as against any shadow.
- **At the commit** the live unit becomes the committed content again.
  The shadow is detached: freed when no window maps it, else kept as the
  old revision, pinned, never found for a mapping, freed when its last
  window goes. The holders hear `REVISION` as before; one that remaps
  gets the live unit, clean, or its new shadow. A discard also detaches
  the block's own unit when snapshots map it. Those windows pin their
  original bytes through commit and last close.
- **The pool holds as many mappings as it did**: a shadow no window maps
  is disposable and evicted for a load, as since K5 step 3; one that
  windows map is a mapping's and stays. A snapshot pins a unit of its own
  only for an old revision someone still reads, or for a block whose
  owner is writing, where the shadow exists anyway.

## 2) The pool's rules

The unit's fields stay: `space`, `index`, `maps`, `dirt`, `snapshot`,
`shadow`, `shadow_of`. The pool has two kinds of unit
(docs/revisions.md 3): block 0 of a space is in a small unit, on the
host's small pages, and every later block in a huge one. A block's
shadow and old revisions are of its kind, so the rules below hold for
each kind on its own, and a unit is taken and evicted among its kind.
The meaning of the fields after K6:

| unit | `shadow_of` | `snapshot` | found by `unit_find` | mapped by |
|---|---|---|---|---|
| the block's unit | NONE | 0 | yes | live windows; snapshot windows while clean with no writable window, when the unit holds the committed bytes |
| its shadow, the committed content | the block's unit | 0 | no | snapshot windows |
| an old revision | NONE | 1 | no | snapshot windows, until the last goes |

The operations, each under `sv`'s lock:

- **`SPACE_MAP` with `SYS_SPACE_MAP_SNAPSHOT`** of block *b*: `U` is the
  block's unit, loaded if absent. With a pending discard, snapshot-only windows can share the original
  unit until a live access or commit detaches it. If a live window maps
  working zeros, the snapshot takes a shadow read from disk. For an
  ordinary dirty block: its
  shadow `S`, or, when it has none, a unit read from the committed
  revision that becomes its shadow; the window maps `S`. If `U` is clean
  and a writable window maps it in any cell (one that has touched it: a
  live window gets its unit at its first access, docs/project.md 10),
  or it has a shadow already:
  its shadow `S`, taken now as a copy of `U` when it has none; the
  window maps `S`. If `U` is clean with no writable window and no
  shadow: the window maps `U`. So a unit never carries both a shadow and
  snapshot windows, which is what the split below requires. A copy or a
  read that finds no unit fails the map with `SYS_E_FULL`, nothing of
  the call staying, as today.
- **`SPACE_MAP` with WRITE**, live: no unit; the window's first
  access, a load or a store, finds or loads `U` (`window_fill`). If `U`
  is clean, has no shadow and snapshot windows map it: a copy `S` is
  taken, `U`'s shadow, and every snapshot window onto `U`, in every
  cell, is remapped onto `S`, read-only as it was. Then the window maps
  `U`, read-only until its first store, as docs/m2.md 3 says, or
  writable with `U` dirty when the access was the store. When no unit
  can be had for `U` or for `S`, the cell ends at that access.
- **The first store** (`window_open`): when `U` has no shadow, a copy is
  taken if a unit is free, as K5 step 3 does; when it has one, nothing.
  Either way the store lands in `U`.
- **The commit** (`commit_write`): the diff against the shadow, or the
  hashing when there is none; then the shadow detached: `U.shadow` NONE,
  `S.shadow_of` NONE, `S` free when `S.maps` is 0, else `S.snapshot` 1.
- **The discard under the replicator's watch** (`space_cap_gone`): a
  space's dirty units are freed when the capabilities left to it are all
  the replicator's and no window maps one of the units (docs/m6.md
  decision 5), and the shadow of each is detached as at a commit, with
  no `REVISION`, since nothing was committed: free when `S.maps` is 0,
  else `S.snapshot` 1, the old revision the watch's window maps until
  the store's next commit.
- **A snapshot window released**: `S.maps` down by one; `S` free when
  that reaches 0 and `S` is an old revision; a shadow stays with its
  block, evictable while nothing maps it.
- **A live window released**, the unit's last, the unit clean: the unit
  is free; when it has a shadow, the shadow, which holds the same
  content, takes over as the block's unit with the unit's node, its
  snapshot windows sharing it, and is free too when nothing maps it. A
  dirty unit keeps its dirt and its shadow, as K5 says.
- **Eviction** (`unit_take`), of the kind the load needs: a shadow with
  `maps` 0 first; else the block's unit taken longest ago that is
  clean, has no shadow and no snapshot window maps, its live windows
  losing their memslots (docs/project.md 10). Never a shadow with
  windows, an old revision, or a unit a snapshot window maps.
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
  Dirty --> [*]: the last capability but the replicator's goes (the unit freed, the shadow pinned as an old revision while mapped, else freed)
  Split --> Clean: the writable window and the live windows go: the shadow takes over as the block's unit, its snapshots sharing it
```

Invariants, asserted where they are cheap: a snapshot window is never
writable; a unit a snapshot window maps that is not the block's unit is
its shadow or an old revision; a dirty unit has no snapshot windows of
its own, they are on its shadow; a unit with snapshot windows has no
shadow; the shadow holds the committed bytes and their level 1 node
(docs/revisions.md 3), which holds because it is copied while the unit is
clean or read from the revision, and never written, and is why a shadow
can take the unit's place with its node.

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
`KV_E_FORMAT`, there being no data in one anyone keeps (docs/revisions.md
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

- **`tests/revision`** and **`tests/revreader`** as docs/kvr.md 7, with the
  writer closing its store's handle after every commit and opening it
  again before the next write, so that the reader's snapshot takes every
  path in turn: the shared unit while the writer holds nothing, the copy
  when the writer maps WRITE under it, the shadow while the writer is
  mid-round, and the old revision pinned across a commit. The reader
  prints a snapshot of 1 block and of 32 timed as before.
- **`tests/pressure`** as docs/revisions.md 6, with its snapshot of block
  0 now mapping the block's shadow and taking no unit, and a snapshot of
  a block that never got a shadow reading the committed revision into a
  unit that becomes its shadow, the commit line saying one fewer block
  hashed without one.
- **`tests/kvt`**: every root hash it prints read back from the meta page
  too; **`lib/test/kv_test.c`**: the entry across forks, root sets, drops
  and compactions; **`lib/test/kvt_test.c`**: the meta page's hash equal
  to `kvt_root_hash` after every transaction.
- The apps of K1 to K5 unchanged, `tests/pages` and `tests/bench` among
  them: their numbers taken again where the pool changed.

## 7) Acceptance

1. `./run.sh _build/tests/revision.bin _build/tests/revreader.bin`: ten
   committed records read through snapshots that took each path, no
   torn read, a fault record at the end; the snapshot of 32 blocks
   under a millisecond when the writer is quiet.
2. `_build/kvtest` and `_build/kvttest` pass with the entry's checks;
   `tests/kv`, `tests/kvt`, `tests/kvsync` and the replicator apps run on a
   fresh image as before; a version 1 meta page is refused.
3. Two Gardens linked with `apps/replicator` and `tests/journal`, then
   `tests/kvrbench`, as docs/kvr.md 8: the same convergence; `sv`'s store
   report and the replicator's lines show no store opened at a
   `REVISION`.
4. docs/measurements/ has, before and after: a snapshot mapping of 1
   and 32 blocks, shared, split and from the drive; the `REVISION` to
   the reader; an idle round; a pull of 10 and 1,000 entries; a commit
   on one Garden to the notice on the other; the pool units the
   replicator holds with 1 and with 10 tree stores watched.
5. Tiger style: no new table; every loop over the units and the windows
   bounded as today; the invariants of section 2 asserted; a snapshot
   window never writable.

## 8) Order of work

The steps it was built in, which docs/measurements/ and the code name
by number.

1. `sv/space.c`: the snapshot window onto the block's unit or shadow, the
   split at map time, the shadow kept while mapped, the eviction rule;
   `tests/revision` closing its handle between rounds; `tests/pressure`'s
   expectations. Observable: acceptance 1, and every app of K5's list.
   A unit counts its writable windows and its snapshot windows beside
   its mappings.
2. `lib/kv.c` and `lib/kvt.c`: the root entry with its flag and hash, the
   version, `kv_root_hash`, the model tests; docs/store.md. Observable:
   acceptance 2. `kv_set_root_hash` marks the writer's root a tree with
   its hash, which `kv_commit` writes into the entry; `kvt_commit` and
   the tree's making call it at every commit.
3. `apps/replicator`: the root from the watch's page. Observable:
   acceptance 3. The watch keeps the address its snapshot of block 0
   maps. A `REVISION` maps the new revision's block 0 through a new
   handle, then closes the old watch, which frees the old revision's
   unit; a commit between the map and the close raises a `REVISION` for
   the new handle too, which remaps again, and the old handle's goes
   with the handle. A remap that finds no unit keeps the old watch and
   says so. After the replicator's own direct pull its close frees the
   block's unit, so that remap reads block 0 once. A pull records the
   remote root it pulled, not the one last hinted, since a hint
   mid-session names a later root. `tests/revflood` is the test of
   docs/kvr.md 2's bound on pending `REVISION`s.
4. The measurements and the docs: docs/kvr.md's later list and section 1,
   docs/revisions.md, AGENTS.md. Observable: acceptance 4.
   docs/measurements/k6-snapshots.md has acceptance 4's rows before and
   after. `sv` prints the pool's units by role at the end of a run.

Later, not in K6: a snapshot of a page range into the cell's memory, for
a reader that wants one page and no window; the directory, the lease and
pushed deltas (docs/kvr.md 9); the Pi's transport.

## 9) Decisions

What else was considered is in parentheses.

1. **One copy of the committed content in the pool.** A snapshot window
   maps the block's unit while it is clean and unwritten, else its
   shadow, which K5 keeps for the diff anyway; the drive is read only for
   a block no one has loaded. (A unit per snapshot, read from the drive:
   2 MiB and 512 hashes per block per snapshot, and a unit held per
   watch. Pages shared between units: a window is one memslot over one
   unit, and 512 memslots per block is not a pool.)
2. **The split before the first store, never at it.** A map is an op
   and can say `SYS_E_FULL`; a store cannot, so the copy a snapshot
   needs is taken when the snapshot is made, or at the writable live
   window's first access, which loads its block (docs/project.md 10)
   and ends the cell when no unit can be had, as a load does; the first
   store finds the copy. Where no snapshot shares the unit, the first store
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
   that may be mid-page.) Since clean blocks are evicted
   (docs/project.md 10) the rule covers every unit a snapshot window
   maps, the block's own among them, and an old revision: a snapshot's
   window loads at the map and keeps its unit, since a load at a later
   access would read whatever is committed then, and the drive keeps
   no revision but the current one (docs/store.md, "Reading").
