# 2026-11-12, the store's plan, one block read from the drive as 1 to 512 reads, and a flush by its steps

Two measurements for version 3 of the store (docs/store_plan.md), of the
store as it is: what it costs to read a block's 512 pages when they lie
in 1, 8, 64 and 512 places, which bounds how scattered version 3 may
leave a block, and what the steps of a flush take, which says what a
smaller table can save.

The usual machine (Mac17,7, Apple M5 Max, macOS 27.2); the Garden image,
Linux 7.3.3, 4 KiB host pages, 4 CPUs, 2,048 MiB, nested under
Virtualization.framework, the disk in the `.full` synchronization mode;
main at 8fe3260 with a patch that is not in the tree and timed what is
below (the PR has it); every boot with `incognito=1`, on a clone of a
store that was never written, three boots of each. Three other sessions
worked on the Mac throughout. A range is over the three boots.

## One block's 512 pages

At open, before any cell, `sv` wrote 2 MiB of bytes that are not zero
for each pattern to extents no revision names: one run of 512 pages; 8
runs of 64 pages; 64 runs of 8; 512 runs of one; every run in an extent
of its own, five sets of them at different places. It then called
`fsync`, dropped the page cache for the device
(`POSIX_FADV_DONTNEED`), and read each pattern with `pread`, the
patterns in an order that turns from set to set, checking a byte of
each read. Four passes over the five sets:

- **one read after another**, through the page cache, twice, the cache
  dropped before each pass;
- **every run asked for first**: `POSIX_FADV_WILLNEED` for each run of
  the pattern, then the reads, the cache dropped before the pass;
- **`O_DIRECT`**, through a second descriptor;
- **from the page cache**, the pass after the last.

| the block read as | one read after another | every run asked for first | `O_DIRECT` | from the page cache |
|---|---|---|---|---|
| 1 read of 2 MiB | 0.51 to 0.75 ms | 1.4 to 2.3 ms | 0.40 to 0.56 ms | 0.08 to 0.17 ms |
| 8 reads of 256 KiB | 1.4 to 2.0 ms | 0.56 to 2.4 ms | 1.26 to 1.44 ms | 0.07 to 0.10 ms |
| 64 reads of 32 KiB | 7.8 to 8.9 ms | 0.95 to 2.4 ms | 7.5 to 8.4 ms | 0.07 to 0.11 ms |
| 512 reads of 4 KiB | 46 to 48 ms | 4.9 to 5.1 ms | 45.6 to 57 ms | 0.14 to 0.25 ms |

The first column leaves out the first set after each drop of the cache,
which was slower in every boot: 2.1 to 3.0 ms for the one read, up to
3.6 ms for the eight, 9.5 ms for the sixty-four and 54 ms for the 512.
The other columns are all five sets. Hashing the block's 512 pages, as
a load does, took 0.70 to 0.77 ms.

What to take from it:

- A read costs about 90 µs whatever its size, and about 0.25 µs a KiB
  on top: 90 to 94 µs for 4 KiB, 122 to 139 for 32 KiB, 175 to 250 for
  256 KiB. A block in 512 places takes about 80 times a block in one.
- A block in eight runs loads in 2.1 to 2.8 ms with its hashing,
  against 1.2 to 1.5 ms in one run, and in sixty-four in about 9 ms.
- Asking for every run before reading any brings 512 reads from about
  47 ms to 5, and 64 from about 8 to about 2.3.
- Not explained: with the runs asked for first, four sets of five took
  about 2.1 ms whatever the count of runs, the 512 apart, and the fifth
  0.6 to 1.4 ms. A wait of about 2 ms is in there that was not found.

## A flush, by its steps

`store_flush_write` timed around each of its steps, the sums printed at
the end of the run. `apps/stall`, whose spawned cells commit one page
in a loop, with `SYNC` for two seconds and then without, waiting for
each event: 292, 297 and 307 flushes in the three boots. The mean of each step in a boot,
lowest to highest, and the lowest single time seen:

| step | mean | lowest |
|---|---|---|
| hashing the table, 540,672 bytes, and the superblock | 177 to 182 µs | 168 µs |
| writing the table | 17 to 20 µs | 12 µs |
| the first `fsync` | 5.4 to 5.9 ms | 4.2 ms |
| writing the superblock | 4 to 6 µs | 2 µs |
| the second `fsync` | 4.0 to 4.1 ms | 3.1 ms |

The longest `fsync` in a boot was 9.1 to 13.7 ms. `apps/pages`, three
boots: 1,013 commits in 3 flushes each.

What to take from it:

- The two `fsync`s are 98% of a flush on this drive. A format whose
  flush writes less and still syncs twice makes a `COMMIT` with `SYNC`
  no faster here.
- The table is hashed at 3 GB/s: the 0.2 ms is for 4,096 block entries,
  and a table written whole for a million would take about 45 ms a
  flush.
- Commits without `SYNC` share a flush already.

## Not measured

A drive that is not a file on the Mac, the Pi's above all, where a read
is not an exit to a host and an `fsync` is a cache flush; reads while
another cell commits; a store image that is full or fragmented on the
host.
