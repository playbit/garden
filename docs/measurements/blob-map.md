# 2026-12-08, a whole-body map with no copy, mapping one 36 MB blob

Mapping a blob's whole body copied all of it into a Memory object that
`sys.fs` made, after a pin that hashed all of it. A whole-body map now
hands the client the store's own blocks, loaded as they are read, and a
pin checks the descriptor alone. This entry times one cell and then a
second mapping the same 36 MB body, before and after, and says what each
is charged.
[Mapping a whole body](../file_system.md#mapping-a-whole-body) · [Benchmark](../../src/tests/fs_map.g) · [Recipe](../running.md#local-file-service)

The [usual machine](README.md#the-usual-machine): M5 Max host, Garden VM
with EL0 cells, four vCPUs, 2,048 MiB, with
`driver_async_probe=virtio-pci` on the kernel line and a 1 GiB disk. The
Mac was shared with other sessions' builds and VMs throughout: its
one-minute load average was 20 to 25 during the boots below.

## The workload

`tests.fsmap` keeps one sealed file of 36,174,296 bytes, the size of a
Noto Sans CJK variable face. The store holds it as three extents, 18
blocks of 2 MiB. A boot does this:

1. The first cell pins the blob and maps its whole body.
2. It reads 256 KiB in two places, 64 KiB at the start and 192 KiB 20 MiB
   in, and checks every byte. That is two of the 18 blocks.
3. It reads 4 KiB at each of 64 places from the first byte to the last
   page, which is every block, and then the same 64 places again.
4. It pins the blob again and spawns a second cell whose only filesystem
   authority is that pin. The second cell maps and reads as the first
   did, while the first holds its mapping.

Three builds ran turn and turn about, five boots each, 15 of 15 complete:

- **Before**: `main` at a1b15aad with this change's test, in the form
  that takes a Memory object.
- **Map alone**: the change's first step, which maps with no copy and
  still hashes at a pin.
- **After**: the whole change.

Every boot started from a fresh clone of one disk, written once by the
before build. `sv` was the same binary for all three, `main`'s with a
patch that prints each slot's charge and the block pool's units after
every line the test prints. `sv`'s source is the same in all three
builds. The patch is in the pull request, not in the tree. Each build's
`sys.fs`, test and init were shared into the guest at one path, so that
all three opened the same archive.

## Time

Microseconds, the median of five boots with the least and the most.

| Step | Before | Map alone | After |
|---|---|---|---|
| First cell: pin | 51,009 (49,306–51,600) | 50,632 (45,338–51,391) | 375 (236–554) |
| First cell: map | 34,549 (31,993–38,232) | 180 (146–248) | 123 (96–131) |
| First cell: read 256 KiB in two places | 338 (278–370) | 3,406 (3,067–4,016) | 5,489 (4,774–6,240) |
| First cell: read 4 KiB in 64 places | 436 (326–459) | 25,814 (21,383–26,248) | 35,588 (34,787–37,295) |
| First cell: the 64 places again | 348 (342–349) | 356 (255–455) | 405 (340–424) |
| Second cell: pin | 37,728 (35,504–41,082) | 17,090 (14,241–22,227) | 392 (239–473) |
| Second cell: map | 35,446 (34,823–39,611) | 263 (252–278) | 221 (173–463) |
| Second cell: read 256 KiB in two places | 275 (243–544) | 287 (263–381) | 387 (374–430) |
| Second cell: read 4 KiB in 64 places | 374 (348–596) | 509 (408–536) | 520 (491–581) |
| Second cell: the 64 places again | 348 (264–403) | 338 (239–353) | 341 (324–351) |

The sums below are taken boot by boot, then the median of the five.

| From nothing to | Before | Map alone | After |
|---|---|---|---|
| First cell has read 256 KiB in two places | 84,944 (83,931–89,519) | 54,663 (48,551–55,161) | 6,029 (5,106–6,656) |
| First cell has read from every block | 85,403 (84,367–89,845) | 78,257 (74,799–81,049) | 42,040 (40,518–43,736) |
| Second cell has read 256 KiB in two places | 74,227 (70,808–79,804) | 17,605 (14,888–22,775) | 983 (827–1,233) |
| Second cell has read from every block | 74,597 (71,403–80,152) | 18,013 (15,424–23,307) | 1,501 (1,347–1,810) |

A map takes 0.1 to 0.3 ms. It reads the manifest's block, opens and maps
each 16 MiB extent, and reads no byte of the body. The cost moved to the
first read of each block, where `sv` reads 2 MiB from the disk and checks
the hash of each of its 512 pages: 41.5 ms for the 18 blocks after the
change, 2.3 ms a block. In the map alone column the same loads took 1.7
ms a block. There the pin had read every block from the disk a moment
before, which is the likely reason. It was not checked.

A reader that touches every block still finishes in half the time, 42 ms
against 85 ms, because the body is read from the disk once where it was
read twice, hashed by the pin and then copied by the map. The second
cell loads nothing: its reads cost what they do on a body already in
memory, and it has read 256 KiB one millisecond after it asked for the
pin.

The hash by itself is the map alone column's second pin, 17 ms: every
block was in the pool by then and none was loaded. Before the change the
second cell's pin took 38 ms against the first's 51 ms for the same work,
18 blocks loaded and hashed. Why the second was faster was not looked
into.

In a sitting earlier the same day with `main` alone, five boots at a load
of 12 to 30, the first pin took 34,505 µs (33,821–34,889) and the first
map 23,553 µs (22,862–26,933). The figures above move with the Mac's load
as far as that. The comparison holds within one sitting.

## Memory

`sv` printed its accounting after each step. Every figure was the same in
all five boots of a build.

| After the step | Before | Map alone | After |
|---|---|---|---|
| First pin: blocks loaded from the disk | 19 | 19 | 1 |
| First map: Memory objects charged to `sys.fs` | 36,864 KiB | 0 | 0 |
| First map: blocks loaded from the disk | 18 more | 0 | 0 |
| First read in two places: pool units holding a block | no more | 2 more, 4 MiB | 2 more, 4 MiB |
| First read in 64 places: pool units holding a block | no more | 17 in all, 34 MiB | 18 in all, 36 MiB |
| Second pin and map: Memory objects charged to `sys.fs` | 73,728 KiB | 0 | 0 |
| Second pin and map: blocks loaded from the disk | 36 more | 0 | 0 |
| Second cell's reads: pool units, blocks loaded | no more | no more | no more |
| Whole boot: blocks loaded from the disk | 81 | 44 | 27 |
| Memory objects charged to the mapping cells' slot | 0 | 0 | 0 |
| Objects in `sys.fs`'s slot before the first pin / after it | 1 / 3 | 1 / 3 | 1 / 2 |
| Objects a map adds to `sys.fs`'s slot, first / second | 1 / 1 | 0 / 0 | 0 / 0 |
| Objects the first map adds to the mapping cells' slot | 0 | 2 | 3 |

Before the change each mapping was a Memory object of 36,864 KiB charged
to `sys.fs`'s slot for as long as the client held it, 73,728 KiB for two
cells. A slot's share was 214 MiB in these boots, and `sys.fs` held 27 MiB
of it before any mapping. Each pin and each map also read all 18 blocks
from the disk, through one unit of the pool at a time.

After it `sys.fs` is charged no memory for a mapping and neither is the
client. The pool holds one 2 MiB unit for each block that has been read,
4 MiB after the first cell's 256 KiB and 36 MiB once every block has been
touched, and both cells read the same units. A unit is charged to no
slot, and a clean one can be evicted when the pool is full. The map alone
column counts 17 units for the 18 blocks because one block that the
pin's hash loaded was still in the pool.

The pool's huge units keep their host pages once written, in use or not.
At the end of a boot the pool held 2,092 KiB of the host's memory before
the change and 30,764 KiB after it: the 15 huge units these blocks went
through. That memory is the pool's to load other blocks into.

## Objects

A slot may hold 128 objects (`SYS_OBJECTS_SHARE`). The three object rows
above are from two further boots of each build on an `sv` that also
prints each slot's count. The pin leaves the record's own Space object in
`sys.fs`'s slot, and in the two builds whose pin hashes the body one
more, the last extent the hash read. Before the change each map then
added one Memory object of `sys.fs`'s. After it a map adds none there:
the record's Space object is the one the pin left, and it stays
`sys.fs`'s while a cell maps the body.
The three extents are three Space objects of the mapping cells' slot,
made at the first map and shared by the second. In the map alone column
one of the three was `sys.fs`'s already, left open by the pin's hash: an
extent's object is charged to the slot that opens it first.

These boots map one body, so they do not show the record's own object as
a cost that grows. A scratch test did. It is not in the tree, and its
source is in the pull request. One spawned cell mapped 128 different
64-byte bodies whole and held them, one run, on a freshly formatted disk.
`sys.fs`'s slot held no object when it began. The one it holds before the
first pin in the rows above is, as far as reading `open_journal` in
`cell/record_extent.c` tells, the journal of extent drafts, which that
disk has and a fresh one does not. The count rose by one for each body,
to 128, and the seal of the next file answered `Full`. An open of a
mapped file still answered `Ok`. Once the mapping cell had ended the
count was 0 and the refused file sealed. The first seal asked as the cell
ended was still refused. So a body mapped anywhere keeps one object of
`sys.fs`'s 128 until every cell that maps it has ended, where before the
change each mapping, not each body, kept one for as long as the client
held it. An extent that `sys.fs` opened first is one more of its own.

## What this does not show

The workload reads fixed places, not a font. From the layout of
NotoSansCJKjp-VF.ttf itself (an estimate from the file's tables on the
Mac, not a run in Garden), opening the face touches 2 of its 18 blocks,
one line of Japanese 8 and a paragraph 14: 4, 16 and 28 MiB of the pool
where 16 KiB pages would hold 0.94, 1.39 and 2.89 MiB. The 2 MiB unit is
the debt [the design names](../file_system.md#mapping-a-whole-body).

Nothing here evicts a unit: the pool had room for every block. A body
read under a full pool loads its blocks again and was not measured. The
Raspberry Pi 5 was not measured.

## `tests/hello`

The cell runtime gained code, so `hello.bin` differs between the builds.
Five pairs, each build's `hello.bin` turn and turn about on one kernel and
`sv`, at a load of 28 to 37.

| Build | Synchronous NOP | Batched NOP |
|---|---|---|
| Before (a1b15aad) | 1.476 µs median (1.308–1.586) | 8 ns median (6–8) |
| This change | 1.472 µs median (1.288–1.667) | 7 ns median (6–8) |

No change. The row in the README stays.
