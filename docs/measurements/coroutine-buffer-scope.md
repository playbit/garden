# 2026-11-20, offering a coroutine buffer at scope exit, quota and warm appends

Merged PR 262 (`71a831bd`) offered a live buffer’s unused suffix and
offered the whole stack when its coroutine retired. This experiment
also offers the whole mapping when an eligible local buffer goes out of
scope while its coroutine continues. It uses the same 32-bit ring word.

### Quota while the owner is parked

In `src/tests/coshare.g`, two cells had a 226 MiB share. The owner filled
and checked a 24 MiB buffer in an inner scope, left that scope, then
parked waiting for a scalar. No new value used its stack. Its sibling
requested 194 MiB. On the merged baseline the request failed. With the
scope offer it succeeded. The owner resumed and verified 32 live words
in a different array while the sibling held the allocation.

A diagnostic supervisor limited eviction to owners parked in `WAIT`.
The scope transition changed the offer word from 0 (closed) to 1 (keep
zero pages). Counters around that transition recorded zero doorbells
and zero fault-slot calls. The supervisor later removed 6,145 aliases
starting at byte zero, including the header page. At 16 KiB of alias
quota per page, that credited 96.015625 MiB. The cell kept its private
backing. The baseline left the offer word at 0.

The same workload carried a view into a 24 MiB buffer out of its block,
then suspended while evaluating the next function argument. The sibling
was refused on 32 attempts. The consumer read all 3,145,728 integers
after resuming. A 16 KiB live prefix in a later worker allowed a
partial cut at byte 20,480, and the owner checked its prefix and regrowth.
The scope-exit worker later kept a 6 MiB buffer in a nested tuple inside
an option across a wait. The sibling was refused on 32 attempts, and the
owner checked all 786,432 integers after resuming.

### Timing on the Mac

[M5 Max host](README.md#november-2026-mac-setups), 18 logical CPUs. Linux 7.3.3
used
4 KiB pages, four vCPUs and 2 GiB, with nesting disabled. Each boot used
a fresh store. Both builds used the same kernel, runner, supervisor
and launcher. The generated coroutine benchmark differed between builds.
Stock `tests/hello` was byte-identical.

Eight pairs alternated which build ran first. Each boot warmed the
coroutine slot, then timed creation, work and await. The 1 MiB case
ran 32 workers, each appending 2,048 records of 512 bytes.
Values are boot medians and ranges. Paired differences subtract the
baseline from the prototype within each pair, before rounding.

| Work per coroutine | Merged #262 | Scope exit | Paired difference (range) |
|---|---:|---:|---:|
| Empty | 14.04 ns | 14.31 ns | +0.40 ns (−0.66 to +0.90) |
| Append 2 KiB | 71.78 ns | 72.59 ns | +1.63 ns (−0.32 to +2.28) |
| Append 1 MiB | 15.99 µs (15.94–16.73) | 16.03 µs (15.88–16.14) | −0.009 µs (−0.643 to +0.143) |
| Append 2 KiB after 1 MiB | 70.63 ns | 74.54 ns | +2.93 ns (−3.59 to +6.51) |
| Append 1 MiB and trim | 229.18 µs | 226.74 µs | −2.24 µs (−18.25 to +17.80) |

The Mac had nominal thermal pressure. Admission required at least 15 s
with at least 80% CPU idle, hottest die at most 50 °C and one-minute
load at most 6. Each accepted boot stayed within 52 °C and load 6
at the sampled points, with at least 75% mean CPU idle. All eight append
pairs passed on their first attempt. Hottest die readings were 40.7–48.0 °C,
load ranged from 3.16 to 5.32, and each boot averaged 79.5–92.8% idle.
All sixteen coroutine boots recorded 143 supervisor events.

In a separate instrumented guest, the 32 warm 1 MiB workers made 32
whole-stack offer calls on main, one per retirement, and 64 with the
change, one each at scope exit and retirement. Neither build issued
any stack map, unmap or supervisor trip in the timed window. With
explicit trim both issued 95 maps and 32 unmaps, accounting for all
127 trips. No trip happened inside an offer.

### Stock NOPs

Four order-balanced pairs of stock `tests/hello` started each boot
after a separate 15-second cool and idle interval. Each boot timed one
million synchronous NOPs and one million batched in groups of 1,000.

| Per NOP | Merged #262 | Scope exit | Paired difference (range) |
|---|---:|---:|---:|
| Synchronous | 23.34 µs (22.98–24.44) | 23.44 µs (23.09–24.45) | +0.31 µs (−1.36 to +1.06) |
| Batched | 27 ns (26–27) | 28.5 ns (26–29) | +1.5 ns (0 to +2) |

All eight timed boots had 1,001,037 supervisor events. The hottest
sensor read 42.2–45.0 °C, load was 1.65–3.47 and whole-boot CPU
idle was 85.5–89.4%. One preliminary boot was paused before it
produced a result. No pair failed a temperature, load or idle gate.
The stock executable and supervisor were identical on both sides of
the comparison, so the spread measures run-to-run variation.

Run `./run.sh incognito=1 _build/tests/co_share.g.bin` for the sibling
protocol and `./run.sh incognito=1 _build/tests/co_cache.g.bin` for
the warm workers.
