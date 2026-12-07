# 2026-12-05, a binary's code shared between its cells: bytes copied at a start, and a cell's host memory

[Garden VM on the M5 Max](README.md#november-2026-mac-setups), EL0,
2,048 MiB, 4 KiB Linux pages, `incognito=1`. Before is main at
`4314e184`, which copies the whole binary into every cell's RAM. After is
this change: a binary whose Memory object has no writer has its `.text`
and `.rodata`, the whole host pages below its shared word (cell/sys.h,
`SYS_BINARY_SHARED`), mapped read and execute only from the object into
every cell that runs it, and only the rest copied. Each build was frozen
as a kit of its own `sv` and binaries, and the two were booted turn and
turn about in one sitting, each boot when no other Garden VM ran on the
Mac.

## Bytes copied at a start

`sv`'s start lines, which now say how many of a binary's bytes are
shared. Every start of a binary on the run's line (`run.sh`, `garden
boot` with binaries), of the roles init starts from it and of their
spawns is of an object with no writer. A start from init's binary cache
is not: init keeps WRITE on its pool of cache objects to refill them, so
those starts, and the spawns of their cells, still copy the whole
binary. That is `garden load`, and a root's roles: a root boot from the
boot space (`garden stage`, `garden activate`) shares only init.

| | Before | After |
|---|---|---|
| A Home boot's six cells from the run's line: init, source, clipboard, gateway, gpu, Home | 2,339,088 bytes | 12,560 bytes |
| The same six from a root, the roles from init's cache | | 2,222,336 bytes |
| The standalone compositor's four cells from the run's line | 1,133,940 bytes | 11,636 bytes |
| `tests/cells`, a start | 43,824 bytes | 2,864 bytes |
| The 294 C and G binaries of a build: copied at a start, summed | 66,186,003 bytes | 617,235 at 4 KiB pages, 2,485,011 at 16 KiB |

Every binary of the build shares something at 4 KiB pages: 68% of its
bytes at the least, 98% at the median. What is copied is `.data`,
`.assets`, `.program` and the part of the last page of `.rodata` that
`.data` begins in. At 16 KiB pages a binary of less than a page shares
nothing (`tests/hello`, 11,012 bytes).

## A cell's host memory, N cells of one binary

Three trees of `tests/cells` with `cells=250`, five boots of each kit,
alternated. A cell that waits is the kernel's `MemAvailable` at the 25th
spawn less that at the 225th, over 200: 200 cells of one binary, the
leaves and branches of the three trees. Temporary code in `sv`, in both
builds and in no commit, printed `MemAvailable` at every 25th spawn, as
docs/measurements/gc-sections.md did.

| | Before | After |
|---|---|---|
| `tests/cells`'s binary | 43,808 bytes, all copied | 43,824 bytes, 40,960 shared |
| a cell that waits, of the host's memory | 207, 220, 207, 218, 218 KiB; mean 219 | 207, 169, 193, 188, 188 KiB; mean 189 |

A cell that waits holds about 30 KiB less of the host's memory, near the
ten pages, 40 KiB, its start no longer writes; the shared pages are the
object's, held once for all 200. The boots spread 26 KiB before and
38 after. For a larger binary the saving per cell is its shared pages
that the cell would have had copied: about 1 MiB a cell of Home's binary
and 0.9 MiB of the compositor's, were either run as many cells.

## tests/hello

Three boots of each kit, alternated.

| | Before | After |
|---|---|---|
| a synchronous round trip | 23.10, 23.11, 22.90 µs | 23.09, 22.75, 22.76 µs |
| a batched op | 29, 27, 26 ns | 28, 27, 28 ns |
| exits | 1,001,037 | 1,001,037 |

No difference beyond the spread of the boots: the ring's path is
unchanged.

## The instruction cache at a start

The shared pages are the object's, and an object's pages may have held
another object's code, executed and rewritten in place: Linux syncs the
instruction cache for a page only at its first executable mapping. So
`sv` cleans the data cache and invalidates the instruction cache over
the shared bytes at every start that shares (sv/task_mem.c,
`vm_code_sync`). Timed with temporary code at a Home boot from the run's
line: 1.9 µs for the GPU cell's 45,056 bytes to 38 µs for Home's
1,036,288, about 37 ns a KiB, once a start.
