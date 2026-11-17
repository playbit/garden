# 2026-11-16, store step 3b, an owner and a birth: commits, creates and opens under an owner, the walk beside them, and the round trip

Step 3b of docs/store_plan.md 13: a space a cell makes has an owner, a
space it holds with WRITE, is new until a commit names it, and is
opened through its owner; `sv` steps the walk of the store's dying list
after each flush's end, when the last capability of a listed space
goes, and to its end at the store's open. Measured: what that costs a
commit, a create, an open, a start that makes a root's object and the
round trip.

The usual machine (docs/measurements/README.md); the Garden image,
Linux 7.3.3, 4 KiB host pages, 4 CPUs, 2,048 MiB, nested under
Virtualization.framework. Before is rsms/garden#216 as it stood when this
change was built on it, at 888a813, before #216's last review and its
merge; after is this change then. Each was frozen as a
kit, `vzrun.app`, the kernel, the initramfs and the binaries, and booted
by `vzrun` directly, the two turn and turn about in one sitting, three
rounds. Other sessions' VMs on the Mac throughout, the load average 5.6
to 10.5. A range is over the three rounds.

## The round trip

`tests/hello`, with `incognito=1`; its binary is byte for byte the same
in both kits.

| | before | after |
|---|---|---|
| a synchronous round trip | 31.6 to 34.9 µs | 31.3 to 33.6 µs |
| a batched op | 34 to 42 ns | 34 to 41 ns |

Nothing on the cell-to-`sv` path changed. The load moved both by more
than the two differ.

## Commits, creates and opens

`tests/objbench` on a store image of its own for each kit, fresh for
each round: the first boot, whose creates link each object under the
default store and leave it new until the commit of its batch of 64
names it, then a second boot, which opens each object by its id
through the default store.

| | before | after |
|---|---|---|
| a commit of one page into an object of one page, mean of 200 | 147 to 160 µs | 138 to 146 µs |
| into an object of one full block | 250 to 258 µs | 257 to 274 µs |
| into an object of 1 GiB, its block full | 313 to 333 µs | 316 to 332 µs |
| their bytes, by `sv`'s commit lines | 12,288, 45,056, 102,400 | the same |
| every commit of the run, by its lines | 244,162,560 bytes | the same |
| 16,377 objects of one page created, written and committed; of which the commits | 5.76 to 5.87 s; 1.22 to 1.25 s | 5.55 to 6.00 s; 1.18 to 1.27 s |
| the run's flushes | 285 to 286 | 286 to 288 |
| the store opened with 16,382 objects, `sv`'s line | 73.9 to 79.9 ms | 77.1 to 83.4 ms |
| a first read of each object at the next boot, by its id, in a scattered order | 195 to 210 µs | 202 to 206 µs |

- **A transaction writes what it wrote.** The owner is a record's
  fields, which the flush writes; no commit line moved a byte.
- **The births are passed as the run goes.** Each of the 16,380 new
  objects, the test's and the three before them, was born at its
  commit and stayed on the dying list until a step took it off, one a
  step, up to 64 steps after each flush's end. The run's 286 to 288
  flushes took every one off before it ended: `sv`'s line at its end
  says 16,380 steps and none on the list, and the next boot's open had
  nothing to walk. The steps did not move the create, the commit or
  the flush count past the spread.
- **The open is the same.** The open of 16,382 objects reads object 0
  and object 1 as before; what the owners add are fields of records it
  reads anyway. The second boot's spread is the drive's.

## A start that makes its object

`tests.chain` on a fresh store image, three boots a kit: its first
start makes its root's object under the table, writes 100,000 entries
and commits the object with the table, which is the object's birth.

| | before | after |
|---|---|---|
| the commit of the heap's first block and the table's, `sv`'s line | 32,768 bytes in 75 to 95 µs | 32,768 bytes in 69 to 77 µs |
| the commit of the chain, the object born in it | 2,433,024 bytes in 1,790 to 1,869 µs | 2,433,024 bytes in 1,842 to 1,867 µs |
| the cell's exits | 24 | 24 |
| pages free at the run's end | 4,193,172 | 4,193,172 |

## What the change costs in memory

`sv`'s static data, by `llvm-size` of `/init` in the two kits: `.bss`
132,762,816 bytes before, 132,764,888 after, 2,072 more: the
inspector's page of 512 space numbers (sv/inspect.c) and two counts for
the store's line. The "cells" line at `sv`'s start is 1,764 in both.

## Not measured

A step's time under `sv`'s lock with a tree to let go of, the walk at an
open with records whose trees are not zeros, and a delete: there is no
delete in 3b, and every tree the walk lets go of here is a new space's,
all zeros, passed in one step without a read. 3c measures them
(docs/store_plan.md 13).
