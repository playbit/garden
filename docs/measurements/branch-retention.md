# 2026-12-26, branch selections, retained bytes and recovery

**Try a direct retained revision on an ordinary named entry.** Reuse the
owner's listing, File ID, rename, conditional token, body alternatives,
receipt and wait machinery. Keep these entries in one catalogue outside
the selected trees. A small file works if the owner understands its
retention edge. It needs the same special checks plus another body read
and potentially another durable write. An arbitrary file containing the
same 32 bytes has no such meaning. Both designs need one serialization
point with the collector.

This is the [M12–13 representation trial](../file_system_plan.md#branches-in-one-history)
for the filesystem owner. The [host model](../../tools/branch-study/model.py)
compares the two edges. The [guest control](../../tools/branch-study/ordinary.g)
exercises today's file operations. Neither changes Garden's writer,
[stored contract](../store.md#resolver-groups-grdnfil7) or authority.

## What retains the tree

```mermaid
flowchart LR
    S[Seal revision 101] -->|cut| O[Main still selects 100]
    S --> D[Direct edge to 101]
    S --> F[Seal selector body containing ID of 101]
    F -->|cut| O
    D --> P{Exact Main heads and complete closure?}
    F --> P
    P -->|no| O
    P -->|yes| C[Commit assignment and receipt together]
    C -->|direct or through verified body| R[101]
    R -->|parent| B[100]
    K[Checkpoint] --> B
```

1. Seal immutable bytes. A tree contains just two fixed 32-byte files
   under Weather, an edit ID and sorted parent IDs. SHA-256 of that group
   identifies the revision. A grandchild edit changes the revision without
   changing any directory identity. The catalogue cannot enter that hash.
   Seeing a remote group never adds it as a parent.
2. In one serialized owner, check the observed assignment and placement
   IDs and the selected closure, including the previous heads for a save.
   Reuse verified ancestors until a sweep, pull or reopen rebuilds the set.
   The file arm seals a 32-byte selector body under a v1 descriptor with
   fixed times. The direct arm records the revision ID itself. In both,
   commit **one fact** identifying the request, stable branch, superseded
   assignments and new selection. This fact is the receipt and the edge
   followed by collection. Only then update the in-memory projection.
3. Before that commit, a crash can strand bytes. A sweep can reclaim
   them. Retrying after a sweep must resupply the closure or fail. After
   commit, reopen projects the same fact and verifies every reachable
   tree before serving. A lost reply returns the old fact even after
   closure. Neither an independent pin written later nor a second
   mutable index participates. An asynchronous implementation would need
   to exclude collection from validation through publication or hold
   a temporary root across that interval.
4. Subtract the union of explicitly superseded assignments from the set
   of assignments. This commutes with delivery order and duplicate facts.
   Rename observes placements separately. A close retires the identity
   permanently from the branch list. A racing save remains a recovery
   root on that ID. A new branch at that name must use a fresh ID. This
   policy needs an explicit close fact even if ordinary observed deletion
   would show a concurrent edit again.
5. Mark all heads, including recovery heads, and local checkpoint,
   installation and review pins, then walk every parent before deleting
   anything. A checkpoint is insert-only until released. Keep selection
   facts, tombstones, receipts and their selector bodies. Only unreachable
   revision groups and orphan bodies are swept. Live ancestry and receipt
   storage still grow. A stale peer must bring its missing ancestry back.
   Silence never retires an alternative.

Compared with [#802](https://github.com/playbit/garden/pull/802) and
[#806](https://github.com/playbit/garden/pull/806), this replaces the
archive prefix witness with immutable parent links. Compared with
[#805](https://github.com/playbit/garden/pull/805), the unit here is a
single synchronous selection. The [queued visibility result](versioned-projects.md)
is why the guest control waits for SYNC.

## Reproduce

From this checkout on an Apple silicon build Mac, run

```sh
python3 -B tools/branch-study/check.py
python3 -B tools/branch-study/measure.py
GARDEN_TEST_JOBS=2 gmake -j2 build _build/storeverify
python3 -B tools/branch-study/ordinary.py
python3 -B tests/fs-wait.py --measure
```

The checks use temporary stores. The guest script builds the G fixture
in a copy of src, runs five headless boots on one disposable 256 MiB
disk and kills only its own runner at three markers. The host check exits
a subprocess immediately before and after each SQLite commit for bytes,
selection, pull, pin, unpin, sweep and, for files, selector body. It
reopens, collects and retries. Process and VM cuts leave the host up.
No physical power loss or simulated sector tears.

Host runs on pbmini1, Apple M4 Pro, 14 cores, Darwin 27.0.0, 16 KiB
host pages. Python 3.14.8, SQLite 3.53.4, 4 KiB database pages, WAL,
synchronous FULL, automatic checkpoints off. Shared machine during
builds, one-minute load 11.06. Direct, file, file, direct in sequence.
Each cell below gives the median / p95 in microseconds for each run.

| Operation per run | Direct 1 | File 1 | File 2 | Direct 2 |
|---|---:|---:|---:|---:|
| Fork × 2,048 | 42.50 / 61.92 | 54.88 / 94.12 | 58.21 / 96.29 | 50.98 / 86.12 |
| First tree read × 2,048 | 1.96 / 2.17 | 2.38 / 2.75 | 2.21 / 2.50 | 2.17 / 2.46 |
| List × 31 | 206 / 225 | 213 / 250 | 212 / 245 | 213 / 345 |
| First save × 128 | 107 / 193 | 143 / 205 | 142 / 225 | 103 / 154 |
| Nine unrelated token checks × 128 | 2.46 / 4.17 | 2.42 / 3.42 | 2.42 / 3.25 | 2.38 / 2.83 |
| Reopen × 11 | 10,979 / 11,299 | 14,449 / 14,930 | 14,526 / 14,703 | 10,652 / 11,474 |

Start with one chain of 2,048 groups. Fork at group 1,025. No new
tree on fork. Read the two files together through each projected
head, with the shared tree already warm. Enumerate and sort 2,049
names and IDs. Save a different 64-byte tree on each of 128 branches.
Time the nine token checks separately from the save. Reopen drops
all model state and the connection and rebuilds 2,177 facts, verifying
2,176 reachable groups. OS caches stay warm.

| Growth in bytes per operation, identical in both runs | Direct | File |
|---|---:|---:|
| Database pages per fork | 58 | 92 |
| WAL per fork | 4,235 | 4,305 |
| Database pages per first save | 320 | 448 |
| WAL per first save | 11,555 | 16,158 |
| WAL / 64 bytes of new file contents | 181× | 252× |

Page growth includes indexes and slack. WAL length deltas include
frames and exclude checkpoints, filesystem metadata and device writes.
The identical fork bodies deduplicate. A first save introduces a distinct
body and a separate commit. These are model costs. Do not project them
onto Garden pages or a future packed archive.

## Ordinary file control

Same mini, Virtualization.framework with four vCPUs, 2 GiB, Linux
7.3.3, 4 KiB guest pages, EL0 without nesting. Unencrypted local mount,
one pass, one-minute load 5.24 at the start. The fixture uses fixed
digest samples. Base and Next are ordinary files kept by the v7 archive
itself. Their bytes are outside the selector bodies.

* Creating 64 three-character names for the same 32-byte value with
  synchronous close took 15,013 µs at the median (p10–p90 9,085–17,022).
  Free pages fell from 65,467 to 64,838 across the second boot. That
  is 629 pages, or 40,256 bytes per additional name including boot and
  store overhead. Enumerating 67 entries, checking names and closing
  handles took 3,990 µs once. The first client attach on that boot
  took 85,580 µs. It can overlap the mount and is only a proxy for replay.
* The separate wait benchmark alternates two blocks of 64 queued closes
  seven times. After the first two pairs, the first block's medians
  in ms were 10.63, 11.15, 11.49 alone and 11.08, 11.47 beside nine
  unrelated waits. In second position they were 13.03, 13.56 alone
  and 13.35, 13.05, 13.67 beside waits. Block position matters more
  here than a few hundred µs. Across 63 wakes the median interval from
  writer reply to waiter reply was 35 µs (p10–p90 0–58). Each wait
  consumes one of ten sessions. No separate branch watcher was needed.

## Integration limits

One trusted audience, disjoint fixture IDs, single writer per store.
The model unions complete sender snapshots in one transaction, checks
dependencies and hashes, and retries an incomplete pull. It does not
implement the [paired transport](../kvts.md#paired-filesystem-inventory),
signed admission, grants, full namespace conflict naming, live readers,
or a compaction frontier. Local pins stay local. The guest control
does not run the model's collector. A production file trial would need
to constrain all writes and moves into the catalogue, including imports,
and trace every maximal body assignment even when ordinary reads show
only one. Possession of a digest confers no access.

No production lines deleted. A direct selection avoids the model's
descriptor construction, separate selector seal, lookup, body inventory
and orphan cleanup. Either arm can avoid the 96-line branch.g owner in
#802, including its prefix walk and separate suffix keys. In Home the
nine-line session-name parser in [programs.g](../../src/sys/home/programs.g#L29-L37)
and its 16-entry branch buffer become candidates for ordinary listing
once projects move. Existing Source readers, merge, install pins and
ordinary filesystem operations still have callers.
