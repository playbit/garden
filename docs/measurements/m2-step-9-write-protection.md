# 2026-11-07, M2 step 9, dirt per block by write protection

The dirty log is gone: every space window is a read-only memslot until
the cell's first store to it, which leaves the cell as `KVM_EXIT_MMIO`
or `KVM_EXIT_ARM_NISV`, marks the block dirty and makes the memslot
writable with no log, and a commit makes every open window read-only
again (docs/m2.md 3, 8 step 9; sv/space.c). A cell's RAM is unlogged
too. The host then backs every mapping with 2 MiB stage-2 entries,
which the step 8 experiment showed a logged memslot never gets. Same
machine and image as step 8, with `thp_anon=2M:always`; three runs of
`apps/bench`, two of the rest.

| Measurement | step 8 | now |
|---|---|---|
| filling 64 MiB through a space, its windows closed | 414 to 438 ms | 23.9 to 28.5 ms: 32 exits, then memory speed |
| filling 512 MiB through a space | 3.3 to 3.6 s | 216 to 224 ms |
| filling 64 MiB through a Memory object | 38 ms | 39.7 to 40.3 ms |
| the first store to each of 32 blocks after a commit | | 6.1 to 10.4 ms: 190 to 320 µs per block |
| `COMMIT` of 32 blocks without `SYNC` | 44.8 ms; its event 15.7 ms later | 45.6 to 51.2 ms, the 32 windows closed in it; its event 18 to 43 ms later |
| `COMMIT` of 32 blocks with `SYNC` | 61.2 ms | 84.7 to 87.4 ms |
| `COMMIT` of 1 block without `SYNC` | 1.5 ms; its event 9.1 ms later | 1.5 to 1.6 ms; its event 9.8 to 11.4 ms later |
| `COMMIT` of 1 block with `SYNC` | 10.9 ms | 11.4 to 11.6 ms |
| `COMMIT` of 256 blocks with `SYNC` | 395 ms | 445 to 460 ms |
| `SPACE_MAP` of 32 blocks without revisions | 20 to 22 ms | 20.8 to 33.6 ms |
| `SPACE_MAP` of 32 blocks, read and hashed | 32.9 ms | 39.2 to 52.3 ms |
| `SPACE_MAP` of 256 blocks, read and hashed | 423 ms | 331 to 401 ms |
| a flush alone, the table changed | 10.5 to 12.2 ms | 9.3 to 10.4 ms |
| `apps/board`, one boot | 660 to 700 ms | 164 and 192 ms wall |
| the snapshot at exit, `apps/counter` | 72 and 80 ms | 57 and 75 ms; 32 of 32 blocks verify at the next boot |
| `apps/hello` alone | 28.7 to 30.7 µs, 1,001,034 exits | 29,386 and 30,460 ns per sync round trip, 31 and 32 ns batched, 1,001,035 exits |
| `apps/ping` with `apps/pong` | 118 to 121 µs | 116,177 and 127,520 ns per round trip |
| `apps/counter`, `apps/uncommitted`, `apps/space`, `apps/readonly`, `apps/memory`, `apps/channel` with `apps/wait`, `fork=1` | | unchanged |

The fills are what the step was for: 64 MiB through a space in 25 ms
where it took 430, 512 MiB in 220 ms where it took 3.4 s. The space
fill is now faster than the Memory object's because the pool's pages
were touched by `sv` at the map and the object's are first touched by
the fill. What the protection costs is the first store to each block
after a commit, 190 to 320 µs per block under the nested host: the exit
(27 µs), the memslot deleted and made again writable (two ioctls whose
stage-2 and TLB work traps to the outer hypervisor) and the stage-2
fault that maps the block (27 µs). 32 blocks cost 6 to 10 ms against
the 45 ms their commit takes, and the close at the commit, the same two
ioctls per window, is inside the commit's 1 to 6 ms over step 7. The
`SYNC` commits of 32 and 256 blocks are 25 to 60 ms slower than in
step 7; the drive is the likely reason, not the cell: the fill between
two commits took 430 ms and takes 25 now, so the `fsync` finds the
previous transaction's 64 MiB still in the host's cache and waits for
both. That is not verified. `apps/hello` has one exit more: the
runtime writes the header to hello's heap, which no `COMMIT` has ever
kept, at every boot, and that store is now an exit. `apps/readonly`
still faults at stage 1, inside the cell. `sv` is 43,584 bytes.
