# 2026-12-09, blob constants mapped from the store, a start with a store blob

A program with a blob constant the system image lacks was started with a
copy of its blobs: `sys.fs` hashed and copied each into a Memory, the
source cell copied them into one catalog, and init hashed every byte
before the start. Init now asks `sys.fs` for each blob's Space and the
program's start code maps the store's own blocks. This entry times a start
before and after, and says what the cell is handed.
[Executable blobs](../file_system.md#blob-constants-in-g) · [Test](../../tests/resource-start.py)

The [usual machine](README.md#the-usual-machine): M5 Max host, Garden VM
with EL0 cells, four vCPUs, 2,048 MiB, with
`driver_async_probe=virtio-pci` on the kernel line. The Mac was shared
with other sessions: its one-minute load average was 6 to 7 during the
`tests/hello` pairs.

## The workload

Two G programs, each with one blob constant put with `garden blob put`:
one of 3 bytes, one of 5,242,880 bytes. Each prints the blob's length,
and the larger one first sums one byte of every 4 KiB page, which reads
all three of its 2 MiB blocks.

A boot runs the gateway, the source cell, `sys.fs` and init from the
build's own initramfs, on a fresh clone of one disk. It puts both blobs,
waits until the source cell's count of exits rests, since its import of
the source graph after boot otherwise takes the CPU, and then loads each
program ten times, the small one, the large one, and both again. The time
is the gateway's own for a start, from the request to the cell started
(`garden load`'s "in N us"). It does not include the program's run.

Two builds ran turn and turn about, two boots each, 40 starts of each
program a build, 160 of 160 exiting zero:

- **Before**: `main` at cc3a28e2, its compiler and its initramfs.
- **After**: this change at 6d43aadb. The commits after it on the branch
  add one condition to init's lookup and change a host test.

## A start

| Program | Before | After |
|---|---|---|
| One 3-byte store blob | 1.213 ms (1.014–4.675) | 1.188 ms (1.057–4.595) |
| One 5 MiB store blob | 14.172 ms (13.611–15.625) | 2.256 ms (2.063–3.384) |

Medians of 40 starts, with the least and the most. The first three starts
of a boot are the slow ones on both builds: 1.5 to 4.7 ms for the small
program.

A start's time followed the blob's size, about 2.6 ms a MiB, for the
copies and the hashes of it in three cells. It now takes one round trip to `sys.fs` for
each blob outside the image, which checks the blob's 64-byte descriptor,
and reads none of the body.

## What the cell is handed

`garden caps` of a cell of the large program that stays:

| | Before | After |
|---|---|---|
| Blob Memory | 5,246,976 bytes, a copy charged to the cell's slot | 4,096 bytes, the blob table |
| The blob | in that Memory | a Space with READ, 3 blocks of the store's, loaded when read and charged to no slot |
| Executable, one blob constant | 50,920 bytes | 52,792 bytes |

The executable grows by 1,872 bytes: the start code that reads a blob
table and maps a record. The supervisor's static data grows by 46 KiB, 96
lists of 120 bound objects.

## tests/hello

Five pairs, each build's own initramfs with this change's `hello.bin`,
turn and turn about, exits=1001037 in all ten:

| | Before | After (8891b2fd) |
|---|---|---|
| Synchronous NOP | 1.154 µs (1.139–1.204) | 1.141 µs (1.131–1.168) |
| Batched NOP | 5 ns (5–7) | 5 ns (5–5) |

No row of the [current numbers](README.md#current-numbers) moved.

## Not measured

A start of a program with many store blobs, where the round trips to
`sys.fs` add up: `tests/resource-start.py` starts one with 120 and only
checks that it reads them. A same-binary spawn, which opens and maps each
slot again. The Pi.
