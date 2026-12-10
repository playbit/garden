# 2026-12-09, the store read with O_DIRECT, measured and not taken

`sv` reads the store's device with `pread` through the guest's page
cache. A guest of 2 GiB that read a blob larger than the block pool held
750 to 830 MiB of the device in that cache beside the pool, and stayed
at its least free memory, where two allocations that cannot wait
[failed and lost nothing](blob-33g.md#the-guests-kernel-under-the-load).
This entry times the reads with `O_DIRECT`, which keeps the device out
of the page cache, against the reads as they are. The reads stay as they
are: the reasons are the three under "What to take from it".
[The pool](../revisions.md#3-the-commit)

The [usual machine](README.md#the-usual-machine): M5 Max host, Garden VM
with EL0 cells, four vCPUs, 2,048 MiB, with
`driver_async_probe=virtio-pci` on the kernel line. The Mac was shared
with other sessions: its one-minute load average was 17 in the first
sitting and 9 to 15 in the second.

## The builds

- **Buffered**: `main` at b155c533.
- **Direct**: 7c1d0fa1b6607ad8b53e11169df3a8a2a1c74a66 on it, branch
  `claude/store-o-direct`, not merged. `sv` opens the device a second
  time, `O_RDONLY | O_DIRECT`, and every read goes through that
  descriptor, a block's into the pool's unit it is loaded into. Writes
  stay on the first descriptor and the page cache. The core's read
  buffers and `sv`'s are on a page, and `read_at` ends `sv` on a read
  that is not.
- **Direct, copied**: the same with a block's 2 MiB read into a static
  buffer of `sv` and copied to the unit. A measuring patch, in no commit.

Each build also printed, when `sv` ended, the first five lines of
`/proc/meminfo`, and in the second sitting the count and the time of
its reads of 2 MiB. The device's page cache is the line `Buffers`.

## The workload

A store of 64 GiB with three public blobs put by the direct build: 5 GiB,
1.9 GiB and 5 MiB, every block of them written whole. A boot runs the
gateway, the source cell, `sys.fs` and init on that store, waits until
the source cell rests, and then:

- `garden blob read` of the 5 GiB blob to a pipe;
- a G program whose blob constant is the 1.9 GiB blob: a byte of each
  2 MiB block, the same again, and a byte of each page (first sitting);
- a G program whose blob constant is the 5 MiB blob, loaded 20 times
  with `garden load`: a byte of each of its three blocks, timed by the
  program, and the load's own time, a push the cache holds and a start;
- 20 starts each of a pushed binary of 51 KB and of one of 3 MiB (first
  sitting).

The builds ran turn and turn about, two boots each in a sitting.

## The second sitting: a read of 2 MiB

| | Buffered | Direct | Direct, copied |
|---|---|---|---|
| A read of 2 MiB, mean of 2,600 in a boot | 176, 203 µs | 2,129, 2,692 µs | 525, 537 µs |
| the least | 72 µs | 345, 1,805 µs | 343, 360 µs |
| A first access under the lock, mean | 527, 553 µs | 1,122, 1,499 µs | 833, 901 µs |
| `garden blob read`, 5 GiB | 11.9, 12.4 s | 19.1, 20.8 s | 15.2, 15.4 s |
| The 5 MiB program's three blocks, median of 20 loads | 2.52, 2.67 ms | 5.75, 7.20 ms | 4.23, 4.38 ms |
| `garden load` of that program, median of 20 | 3.5, 4.3 ms | 8.6, 8.7 ms | 8.7, 8.7 ms |
| `Buffers` when `sv` ended | 1,851, 1,858 MiB | 112 kB | 112 kB |
| `MemFree` | 11, 12 MiB | 1,781, 1,865 MiB | 1,798, 1,836 MiB |
| `MemAvailable` | 1,846, 1,852 MiB | 1,771, 1,856 MiB | 1,788, 1,827 MiB |

## The first sitting

| | Buffered | Direct |
|---|---|---|
| `garden blob read`, 5 GiB | 17.3, 17.6 s | 25.6, 27.9 s |
| 1.9 GiB, a byte of each block | 1.21, 1.45 s | 1.81, 1.93 s |
| again | 1.01, 1.14 s | 1.50, 1.66 s |
| a byte of each page | 1.05, 1.15 s | 1.53, 1.69 s |
| A first access under the lock, mean of 3,003 | 1,095, 1,242 µs | 1,646, 1,785 µs |
| A start of the 51 KB binary, median of 20 (least) | 0.70, 1.28 ms (0.53, 0.85) | 0.98, 1.11 ms (0.73, 0.74) |
| A start of the 3 MiB binary, median of 20 | 1.12, 1.69 ms | 1.40, 1.43 ms |
| its first start in the boot | 5.7, 8.7 ms | 10.4, 12.5 ms |
| `Buffers` when `sv` ended | 829, 831 MiB | 112, 120 kB |
| `MemFree` | 103, 115 MiB | 928, 932 MiB |
| `MemAvailable` | 915, 929 MiB | 918, 922 MiB |

Every sum the programs printed was the same on every build, and no boot
logged an allocation failure. The boot that put the three blobs, on the
direct build, ended with 1,823 MiB of `Buffers` and 12 MiB free: a put's
writes go through the page cache on every build.

## What to take from it

- **The page cache is a second cache behind the pool, and it is used.**
  A block leaves the pool when its last window closes, so a program
  that starts again loads its blobs again. That load reads 2 MiB from
  the page cache in about 70 µs and from the device in 350 µs at the
  least. The 5 MiB program's three loads took 2.5 to 2.7 ms and take
  4.2 to 4.4 with the fastest direct read. A `garden load`'s own reads, of the
  cached binary and the blob's records, are in the page cache too: the
  load took 3.5 to 4.3 ms and takes 8.6.
- **The kernel reads ahead while `sv` hashes.** A buffered read of
  blocks in order finds most of each block read already: 0.18 to 0.20 ms
  a block at the mean, cold. A direct read waits for all of it, then
  `sv` hashes, about 0.75 ms. The 5 GiB read is a quarter slower with
  the fastest direct read.
- **A direct read into a unit of the pool is slow.** The unit is 512
  pages of 4 KiB wherever the kernel found them, and the read took 2.1
  to 2.7 ms at the mean, against 0.53 into a static buffer with the copy
  after it. [An earlier entry](store-plan-reads-and-flush.md) read
  2 MiB with `O_DIRECT` in 0.40 to 0.56 ms: into a static buffer, before
  any cell ran.
- **What the page cache holds is the kernel's to take back.**
  `MemAvailable`, which `sv` admits memory by (sv/room.c), was the same
  on every build in a sitting. What `O_DIRECT` changes is `MemFree`.
- **Reads alone would not empty the cache.** Writes fill it as well.

One cache in place of two would take more than the flag: a pool that
keeps a block after its last window closes, a read of the next blocks
begun before they are asked for, the 2 MiB read into memory that is
contiguous, and the writes direct too, which makes a commit's write
under `sv`'s lock wait for the drive where it is a copy now.

## Not measured

The 33.5 GB blob on the direct builds. A quiet Mac. The web host, whose
kernel takes the same `O_DIRECT` (its arch/wasm `fcntl.h` has arm64's
value). The Pi. `tests/hello` on the direct build gave 1,305 ns a
synchronous NOP and 7 ns batched in one boot at a load of 17, with no
boot of `main` beside it.
