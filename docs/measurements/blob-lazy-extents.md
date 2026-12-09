# 2026-12-09, a mapped body's extents opened at their first touch

A body kept as 16 MiB extents was mapped with every extent's Space open
and every block in a window of the cell, so a body stopped mapping at
about 2 GiB, the 128 objects of a slot. The runtime now gives the body a
run of addresses and opens an extent in its fault handler, when the cell
first touches it, keeping at most 64 open. This entry times a program
that reads a mapped blob constant, before and after, and one of 5 GiB.
[Mapping a whole body](../file_system.md#mapping-a-whole-body) · [Test](../../tests/resource-start.py)

The [usual machine](README.md#the-usual-machine): M5 Max host, Garden VM
with EL0 cells, four vCPUs, 2,048 MiB, with
`driver_async_probe=virtio-pci` on the kernel line. The Mac was shared
with other sessions and busy: its one-minute load average was 21 to 25,
which is why `tests/hello` reads half again what it does on a quiet one.

## The workload

Each boot runs the gateway, the source cell, `sys.fs` and init from one
build's initramfs on a fresh clone of the default 16 GiB store image,
puts a file of random bytes with `garden blob put`, and loads a G program
built with the same build's runtime whose one blob constant is that file.
`main` is 9c0df9d0 and the change 45e7b2b8, booted turn and turn about.
The commit after 45e7b2b8 changes what a refused extent prints and when
sv's refusal closes one, neither on a path timed here.
The program times four passes over the constant with `monotime`:

1. a byte of each 2 MiB block, front to back, which loads every block;
2. the same again;
3. 400 reads 272 MiB apart, wrapping at the end, each in a block no
   earlier one of the pass read;
4. a byte of each MiB.

The start is `garden load`'s figure, from the request to the cell's
first instruction.

## 600 MiB, 38 extents

The body fits the 64 extents a cell keeps open and the pool's 512 units,
so no extent is closed and no block is loaded twice. Three boots each,
in the order taken.

| | Start | Each block | Again | 400 apart | Each MiB |
|---|---|---|---|---|---|
| `main` | 3.08, 4.51, 1.91 ms | 584, 420, 392 ms | 49, 41, 48 µs | 6, 6, 4 µs | 402, 309, 345 µs |
| The change | 4.31, 1.84, 2.08 ms | 419, 403, 412 ms | 41, 48, 41 µs | 10, 4, 9 µs | 367, 316, 330 µs |

Nothing here tells the two apart. The first pass is the store's load of
300 blocks, 1.3 to 1.4 ms a block, and an extent's open and map at its
first touch is inside that.

## 1.9 GiB, 119 extents

The body is larger than the pool, 1 GiB on this guest, and than the 64
extents a cell keeps. Four boots each. `main`'s second boot fell in a
busy spell.

| | Start | Each block | Again | 400 apart | Each MiB |
|---|---|---|---|---|---|
| `main` | 1.88, 13.79, 1.93, 1.44 ms | 1,051, 2,897, 985, 968 ms | 838, 1,852, 773, 775 ms | 191, 285, 180, 180 ms | 858, 878, 812, 775 ms |
| The change | 2.59, 2.50, 1.64, 2.12 ms | 1,032, 991, 972, 1,064 ms | 979, 910, 924, 994 ms | 486, 442, 446, 514 ms | 1,024, 941, 970, 1,012 ms |

The first pass is the same. The passes after it are slower with the
change: a fifth on a pass front to back, and 2.5 times on the reads far
apart. sv's counts over one boot of each, the put included, say why:

| | First accesses | Blocks loaded | Clean units evicted | The pool's host memory at the end |
|---|---|---|---|---|
| `main` | 3,573 | 4,526 | 1,981 | 1,048,712 KiB |
| The change | 4,033 | 4,986 | 0 | 917,640 KiB |

On `main` every extent stayed open and the pool chose which clean unit
to give up, the one read longest ago. With the change the cell closes
the extent it opened longest ago, and the 8 units of an extent no other
cell has open are freed with its last window, read lately or not: 460
more blocks were loaded from the store, and the pool evicted nothing
because the cell had already given the units back. A freed unit's memory
goes back to the host and the next load faults it in again, which is the
rest of the difference. A body of 64 extents or fewer, 1 GiB, pays none
of this.

## 5 GiB, 320 extents

`main` does not map it: its `map_extents` answers `SYS_E_FULL` for a body
of more than 2,048 blocks, by its code, not run here. With the change,
two boots:

| Start | Each block | Again | 400 apart | Each MiB |
|---|---|---|---|---|
| 2.51, 2.63 ms | 2.73, 2.63 s | 2.66, 2.55 s | 697, 733 ms | 2.90, 2.87 s |

A pass loads all 2,560 blocks, about a millisecond each, 2 GiB a second,
and the next pass loads them all again. Over one boot sv counted 10,635
first accesses and 13,198 blocks loaded with no unit evicted, the pool
held 917,644 KiB of the host's at the end, and the instance had 43
objects in use after the cell ended.

## `tests/hello`

Six boots each, turn and turn about, each build's own `sv` and its own
`hello.bin`.

| | Synchronous NOP | Batched NOP |
|---|---|---|
| `main` | 1,941 ns median (1,796 to 2,105) | 9 ns (8 to 19) |
| The change | 1,886 ns median (1,720 to 2,230) | 8 ns (7 to 12) |

The change was the slower of a pair in four boots of six and the faster
in two, by 5 to 325 ns. The run does not tell them apart.

## What the runtime carries

Every binary links the fault path: `hello.bin` went from 10,964 to
12,264 bytes and the G program from 55,348 to 56,532. A cell's `.bss`
has 8.7 KiB more, the 128 runs and the 64 open extents, of which a cell
that maps no such body touches none.

## Not measured

A body larger than the store image's 16 GiB, and the model of step 5. A
second cell that maps the same body while the first closes its extents.
A quiet Mac.
