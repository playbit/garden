# 2026-11-07, M3 step 3, the commit under a concurrent writer

`apps/race` commits a space of 32 blocks with `SYNC` twenty times, 25 ms
apart, while `apps/writer` on another core fills it round after round;
the next boot of `apps/race` alone maps every block, which verifies
every revision's hash (docs/m3.md 4, 6; acceptance 5). Every entry of
`sv/space.c`, every change in `sv/cap.c` and every transaction in
`sv/store.c` now asserts the lock. Same machine and image as M3 step 1;
two races, each with its verifying boot.

| Run | Result |
|---|---|
| a commit of 29 to 32 blocks with `SYNC`, the writer running | 47 to 77 ms in one race, 67 to 127 in the other; `apps/bench`'s same commit alone is 69 to 72 ms |
| the writer, 100 rounds of 64 MiB beside the 20 commits | 1.82 and 2.62 s, 54 and 38 rounds per second; 583 and 617 exits, about 30 window opens per commit |
| the writer once its windows are open, from the first form of the test | 64 MiB in under 4 ms: 274 rounds per second with the commits mostly blocking it |
| the verifying boot | 32 blocks verify; 32 and 31 hold one round throughout, 0 were never written |
| `apps/hello`, the M2 apps | unchanged, with the assertions in |

The first form of the test had the commits back to back, and every
commit found one dirty block: a commit holds the lock through its hash,
its writes and its `fsync`, 11 ms for a block, and the writer's first
store to the window the previous commit closed waits for the lock, so
between two commits the writer got the time to open one window. That is
the convoy docs/m3.md decision 4's refinement is for: hashing and
writing outside the lock, which the closed windows make safe. With the
gap the commits find the writer's blocks, and the writer runs at a
third to a fifth of its speed alone, since a commit of 30 blocks still
blocks it for 50 to 120 ms. The two rounds a block can hold are the
writer's, not a torn revision: the hash is of what was there at the
close. `sv` is 47,704 bytes, 816 more for the assertions.
