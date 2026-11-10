# 2026-11-06, M2 step 8, the snapshot

`snapshot=<cell>` commits that cell's 32 RAM blocks as one transaction
when it exits and verifies the previous run's at boot (docs/m2.md 5, 8
step 8; sv/space.c). Same machine and image as M2 step 7; the snapshot
is timed by `sv` with `CLOCK_MONOTONIC`, outside any cell.

| Run | Result |
|---|---|
| `apps/hello` with `snapshot=0`, first boot | none to verify; at exit 32 blocks written and flushed: `commit N: 32 blocks` |
| the next boot with the flag | 32 of 32 blocks verify (64 MiB read and hashed before the cell runs), then 32 more at exit |
| the snapshot at exit | 72 and 80 ms on `apps/counter`: 64 MiB hashed and written, the table and a superblock flushed |
| `apps/hello`'s own numbers with the flag | 28,978 and 28,881 ns per sync round trip, 31 ns batched, 1,001,034 exits: unchanged |
| `snapshot=1` beside `apps/channel` | cell 1's RAM taken at its exit, cell 0's not |
| `apps/counter`, `apps/space`, `apps/channel` with `apps/wait`, `apps/board` | unchanged |

Every snapshot writes all 32 blocks, 64 MiB, most of them zero: the
log is per page and already cleared by the exit line, and the first
snapshot has to write everything. Writing only the dirtied blocks, from
the same log a `COMMIT` reads, is the refinement when a snapshot is
taken more than once per run. `sv` is 43,992 bytes.
