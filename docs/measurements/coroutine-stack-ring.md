# 2026-11-20, inactive coroutine stacks, publishing eviction in the ring header

The stack offer and eviction masks now occupy 16 bytes of the 64-byte
ring header. A stopped cell's input ring carries the eviction across
resume. This series compares that placement with the boot-page placement
in `6134da24` and with `49986fdc` (PR 250), which revoked stacks at
coroutine retirement.

The usual M5 Max, macOS 27.2, Linux 7.3.3 with 4 KiB pages, four
vCPUs, 2 GiB and nesting disabled. Each boot used a fresh disk.
Six rounds of `src/tests/cocache.g` used all six orders of the three
builds. Each worker was warmed once. The interval includes `go`, the
worker and its `await`. The Mac was busy throughout, with one-minute
load 27.32–32.34, die readings 63.1–69.3 °C and nominal thermal
pressure. The table gives medians across six boots. The last column is
the median of the six paired PR 250/ring ratios.

| Work | PR 250 | Boot-page masks | Ring-header masks (range) | Speedup over PR 250 |
|---|---:|---:|---:|---:|
| Empty | 35.6 ns | 17.5 ns | 16.1 ns (15.1–19.4) | 2.14× |
| 2 KiB | 87.3 µs | 84.8 ns | 85.0 ns (74.5–104.5) | 1,032× |
| 1 MiB | 931 µs | 21.6 µs | 19.6 µs (16.7–24.9) | 48.0× |
| 2 KiB after 1 MiB | 87.5 µs | 83.7 ns | 85.9 ns (71.0–176.1) | 840× |
| 1 MiB with explicit trim | 1,863 µs | 364 µs | 335 µs (282–362) | 5.75× |

Every boot took 2,361 supervisor events on PR 250 and 143 with either
mask placement. For each worker the ratio between the two cache
placements fell on both sides of one across the six pairs. The
[earlier series](idle-coroutine-stacks.md) includes
cooler-host measurements, per-worker grant and revoke counts, bytes
cleared on creation, and time spent under the lock during reclamation.

Three alternating pairs ran `tests/hello`. Each timed one million
synchronous NOPs and another million in 1,000-operation batches.

| Pair | Boot page, round trip | Ring, round trip | Boot page, batched op | Ring, batched op |
|---|---:|---:|---:|---:|
| 1 | 26.18 µs | 25.42 µs | 28 ns | 42 ns |
| 2 | 30.71 µs | 35.25 µs | 28 ns | 45 ns |
| 3 | 41.73 µs | 75.95 µs | 93 ns | 129 ns |

The median synchronous round trip went from 30.71 to 35.25 µs. The
batched cost rose in all three pairs, from a median of 28 to 45 ns.
Both layouts handled 1,001,037 supervisor events on every boot. Host
load ranged from 14.34 to 55.31, die sensors from 52.8 to 70.2 °C,
and thermal pressure from nominal to fair. The cause of the batched
difference remains unresolved.
