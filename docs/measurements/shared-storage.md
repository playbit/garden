# 2026-12-29, one large public input read by two guests, disk, traffic and time

Two instances on one Mac read every byte of the same public input. This
entry counts what each arrangement of the
[hosted plan](../machines_plan.md#sharing-large-public-inputs) costs:
two private stores, a host cache in front of them, and one immutable
backing. The backing is a store that has only ever held the input, sealed
once with `garden blob put` by a guest with no network, vault or account.
Each reader boots an APFS clone of it. Nothing in Garden changed.

```mermaid
flowchart LR
  subgraph private
    O1[Origin] -->|every chunk| A1[Store A]
    O1 -->|every chunk| B1[Store B]
  end
  subgraph cache
    O2[Origin] -->|every chunk once| C[Host cache]
    C -->|every chunk| A2[Store A]
    C -->|every chunk| B2[Store B]
  end
  subgraph backing
    P[Input] -->|one put| T[Sealed store]
    T -.->|clone, same disk extents| A3[Store A]
    T -.->|clone, same disk extents| B3[Store B]
  end
```

M5 Max Mac17,7, 128 GiB, macOS 27.2, 16 KiB host pages, Garden VMs with
Linux 7.3.3, 4 KiB guest pages, four vCPUs, 2,048 MiB and EL0 cells,
built at `402b540be`. Other sessions kept the Mac busy, with a one-minute
load of 135 as the 256 MiB run started and 128 at the 33.5 GB one. Times
are of a busy Mac and each figure is one run. The byte counts do not
depend on the load. `tests/hello` gave 7,309 ns a
synchronous NOP and 7 ns batched at that load. No code it times changed.
[Recipe](../running.md#one-large-input-in-two-gardens)

## What is counted

The reader is a G program whose blob constant is the input. It hashes
each 2 MiB chunk, hashes the digests and compares with the Mac's result,
twice in one cell. In `private` and `cache` it names the v2 range ID and
the chunks come over HTTP/3. In `backing` it names the v1 Blob ID. The two
are different names for the same bytes.

- **Disk** is the union of the physical extents of every store, cache file
  and the backing (`F_LOG2PHYS_EXT`), so an extent two clones name counts
  once. APFS's own metadata is not in it.
- **Guest wrote** and **memory** are the VM process's disk writes since it
  started and its footprint at the end of the scan (`proc_pid_rusage`).
- The first guest reads and halts, then the second. Both then restart with
  no network and are told to read one after the other, both running. The
  33.5 GB reads overlapped. The short ones may not have. Then one store and the shared layer are
  deleted and the other guest reads again.

## 256 MiB, 268,435,425 bytes, no holes

| | Private | Cache | Backing |
|---|---:|---:|---:|
| Shared layer | 0 | 268.4 MB | 270.8 MB |
| Disk added by the first guest's own store | 271.5 MB | 272.2 MB | 0.262 MB |
| Disk added by the second guest | 272.1 MB | 272.3 MB | 0.262 MB |
| Disk in all | 543.6 MB | 812.9 MB | 271.3 MB |
| Disk after both restart and read | 543.7 MB | 813.0 MB | 271.4 MB |
| Guest wrote, each | 296 MB | 297 MB | 0.25 MB |
| From the origin, first / second guest | 268.4 / 268.4 MB | 268.4 / 0 MB | 0 / 0 |
| First read, first / second guest | 26.2 / 25.2 s | 21.6 / 20.9 s | 0.387 / 0.375 s |
| Guest CPU in the scans, each | 26 s | 28 s | 0.6 s |
| Host server CPU, each guest | 8 s | 8 s | none |
| Both restarted, no network | 0.39–0.40 s | 0.38–0.39 s | 0.35–0.36 s |
| Guest memory | 704–747 MB | 711–749 MB | 832–871 MB |

The backing took 2.3 s to seal, once. The server held 16 to 17 MB of
memory. A 64 MiB input gave the same shape, built at `55068e0a0`: 139.4,
206.6 and 69.9 MB of disk, and at most 0.274 MB for each clone.

The cache halves what is taken from the origin. It saves no disk: each
guest still commits every chunk, so there is one more copy than with
private stores. The origin is a file on the same Mac in both arrangements,
so this does not time what a cache saves over a distant origin. It does
show the guest's own transfer and commit: 21 s with every object already
on the Mac.

## 33.5 GB, the model

The model file of the [December 9 entry](blob-33g.md), 33,518,134,912
bytes with the same v1 Blob ID, in `backing` only. The other two would
take 67 and 101 GB of a disk with 172 GB free, and about an hour a guest
at the rate above.

| | |
|---|---:|
| The backing, sealed in 327 s | 33,542.99 MB |
| Disk added by the first / second guest | 0.410 / 0.426 MB |
| Disk in all, and after both restart | 33,543.83 / 33,543.88 MB |
| Guest wrote, each | 0.43–0.45 MB |
| First pass, first / second guest | 35.6 / 36.2 s |
| Second pass in the same cell | 38.2 / 37.9 s |
| Both restarted, reading at once | 37.3 and 36.9 s |
| Survivor, alone | 36.2 s |
| Guest CPU in two passes | 80–90 s |
| Guest memory | 2,163 MB |

A reader costs under half a megabyte of disk whether the input is 64 MiB
or 33.5 GB. Two private stores would hold another 33.5 GB.

**Memory is not shared.** Each guest has its own block pool. The Mac's
page cache keeps a clone's pages apart from the backing's and the other
clone's. A new clone had none of the input cached, and its first read
went to the disk. On the last two runs the Mac held 33.5 GB of one clone.

**Each guest is charged in full.** A clone's own volume has as little free
space as a private store that fetched the input, 8.32 GB at 256 MiB in
all three arrangements.

## Failures

`--faults` with 32 MiB, built at `55068e0a0`. All passed.

| Case | Outcome |
|---|---|
| Object missing at the origin | The reader ends `Unavailable`. Nothing is cached. With the object back, the scan finishes |
| Cache serves wrong bytes | The guest ends the reader `Damaged`. It keeps no such chunk, and the retry finishes |
| A cache file damaged on disk | The cache drops it and fetches it again |
| Two guests miss the same object together | The origin is read once for both |
| Cache emptied during a read | The read finishes, 13 objects fetched again |
| Damaged block in one clone | The store refuses the block and that reader ends. The other clones read on |
| A reader that names the range ID, on a backing that holds the v1 blob | Refused at its start |
| A private put in one clone | The other clone has no such blob |
| The backing deleted, then two clones read | Both read the whole input. 112 of its 114 extents are still whole in a clone |
| Restart with no network | Every arrangement reads the whole input |
| One guest's store and the shared layer deleted | The other guest reads the whole input. Its clone keeps the bytes |

A failing disk sector under the backing would reach every clone. Each
guest would refuse it, and none could repair it from another copy.

## Not measured

A quiet Mac. A clone on Linux, where the file system has to share extents
(XFS and Btrfs do). A clone that has been written for weeks. The model in
the private and cache arrangements. An input added to a store that
already exists, which a clone cannot do.
