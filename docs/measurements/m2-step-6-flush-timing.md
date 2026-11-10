# 2026-11-06, M2 step 6, the flush timing and the committed event

A transaction without `SYNC` is written inside the doorbell and flushed
at the next tick, or at once when no cell can run; the cell then gets
`SYS_EVENT_COMMITTED` (docs/m2.md 3, 8 step 6; sv/main.c, sv/cell.c).
Alone, a cell has no timeslice tick, so such a transaction arms one
tick. Same machine and image as M2 step 5. The times inside a cell are
`CNTVCT_EL0` differences printed by `apps/space`; the store's table is
528 KiB and every flush writes it and a superblock with two `fsync`s
through to the drive.

| Run | Result |
|---|---|
| `COMMIT` with `SYNC`, nothing dirty, the table changed: a flush alone | 10.5, 12.2 and 10.5 ms (8.1 to 13.0 over five boots) |
| `COMMIT` of 2 blocks without `SYNC` | 3.0 ms to write and hash 4 MiB, the doorbell then returns |
| its event, the cell waiting at once | 9.2 to 10.5 ms after the commit: the flush, run as soon as nothing could run |
| its event, the cell busy, alone | 20.7 to 22.7 ms after the commit: the one tick 10 ms away, then the flush |
| its event, the cell busy, beside `apps/wait` | 0 µs: the periodic tick landed inside the commit's writes and the flush came before the cell resumed |
| `apps/counter`, its newest revision's extent corrupted | the next boot reports the extent once, maps the block at the parent and prints the previous value again; the boot after goes on |
| `apps/counter`, the newer superblock corrupted | the next boot reports the copy, runs from the older generation and reproduces the lost transaction to the extent |
| `apps/hello` alone | 28,685 ns per sync round trip, 31 ns batched, 1,001,034 exits: unchanged by the tick flag `cell_run` now reads before each `KVM_RUN` |
| `apps/ping` with `apps/pong` | 118,115 ns per round trip |
| the rest | unchanged |

`sv` grew from 41,024 to 42,168 bytes. The flush is the cost to watch:
10 ms during which no cell runs, most of it the two `fsync`s, so a
transaction without `SYNC` costs a cell nothing at the call and
everyone a stall within the timeslice. A writer thread is the way to
take that off the cells' path (docs/m2.md 3).
