# 2026-11-07, M3 step 1, cells on host threads

[M2 step 9 setup](m2-step-9-write-protection.md) plus `CONFIG_FUTEX`, four
vCPUs. Each cell ran on a host thread, with one lock per drain, futex `WAIT`,
release/acquire completion queues, no timeslice tick and window closure before
commit hashing. Bench runs used a fresh store. The previous table held 3,902 of
4,096 entries and refused the 256-block commit with `SYS_E_FULL`.

| Run | Result |
|---|---|
| `apps/hello` alone | 31,980 and 30,783 ns per sync round trip, 33 ns batched, 1,001,035 exits |
| two `apps/hello` at once | 34,530 and 35,313 ns, then 36,504 and 36,684 ns per sync round trip; 31 to 42 ns batched; the runs 35.6 and 36.9 s wall, against 32.3 and 31.0 s for one |
| `apps/ping` with `apps/pong` | 109,052 and 100,696 ns per round trip |
| `apps/channel` with `apps/wait`; `apps/wait` alone | unchanged; the deadlock reported by the exiting cell's thread |
| `apps/space`'s flush after a `COMMIT` without `SYNC` | 9.9 and 11.7 ms at the wait; 25.6 ms at the tick with the cell busy (8.7 once, from a tick an earlier flush had left armed) |
| `apps/bench`, two runs on a fresh store | fill 64 MiB through a space 27.5 and 27.9 ms; the first store to 32 blocks 8.9 and 10.3 ms; `COMMIT` of 32 blocks 50.0 and 50.2 ms without `SYNC`, 69.0 and 71.8 with; of 1 block 1.6 and 1.7 ms, 10.5 with `SYNC`; fill 512 MiB 224 and 237 ms; `COMMIT` of 256 blocks with `SYNC` 424 and 426 ms; `SPACE_MAP` read and hashed 42.6 and 64.2 ms for 32 blocks, 429 and 431 for 256 |
| `apps/counter` twice, with `fork=1`, `apps/board`, the snapshot, the rest | unchanged |

Two cells run in parallel: the pair takes 10 to 19% longer than one
hello, not the 100% of running them one after the other. But each is
slower beside the other, 35 to 37 µs per round trip against 31 to 32,
and so is the batched loop, which never leaves the cell: 42 ns against
33 in one of the two. The lock is held for about a microsecond per
doorbell and the two cells ring 30 µs apart, so contention cannot be
it; the likely cause is the host's placement of two busy vCPU threads
across the Mac's performance and efficiency cores, which the guest does
not control. `apps/hello` alone is within its range. The message round
trip is 10 to 20 µs faster than before: the receiver's thread is woken
by a futex instead of waiting for the scheduler's next turn. `sv` is
46,888 bytes, 3.3 KB more than M2's, for the lock, the threads and the
line buffer.
