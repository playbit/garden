# 2026-11-06, M1 step 5, two cells and the scheduler

Same machine and image as M1 step 3, plus `CONFIG_POSIX_TIMERS` for the
timeslice timer. One host thread, round robin, 10 ms timer ticks when
two or more cells run (docs/m1.md 2.4). Each tick that lands during
`KVM_RUN` is one more vCPU exit for the running cell.

| Run | Result |
|---|---|
| `apps/hello` alone | 28,948 ns per sync round trip, 33 ns batched, 1,001,033 exits (no timer: one cell), 28,985 ms wall |
| `apps/hello` beside `apps/wait` | hello 29,057 ns and 31 ns, 1,002,392 exits (1,359 ticks); wait 2 exits before and after, then the deadlock report |
| two `apps/hello` | 57,358 and 57,591 ns per sync round trip, 42 and 29 ns batched, 1,002,401 and 1,002,412 exits; both exit 0; 57.8 s wall for the run |
| `apps/wait` alone | 2 exits, deadlock reported, 0.17 s wall for the run |
| `apps/memory` beside `apps/fault` | memory exits 0 after 17 exits; fault's record ends the run |

Two cells each get half the thread: the synchronous number doubles and the
wall time of the run is one hello, not two, because the batched phase and
the exits are the same work serialized. A cell that only waits costs two
exits in total (its greeting and the `WAIT` itself) and is never run again:
docs/m1.md section 3, "WAIT cost", and acceptance 6.
