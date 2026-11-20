# 2026-11-20, reusing a coroutine stack, the cost of releasing its stale tail

A small coroutine could pin the large mapping its predecessor had left
behind. At `6aa704cb`, reserving the stack keeps the whole range available
for reclamation. On the next coroutine's first use, an immediately written
header can keep one mapped 4 KiB page. A deferred destination or a sparse
stack with no mapped header releases the whole range. An explicit trim
still revokes its tail synchronously.

The usual M5 Max, macOS 27.2, Linux 7.3.3, 4 KiB guest pages, four
vCPUs, 2 GiB, nesting disabled. Six rounds booted all six orders of three
builds on the same runner and kernel, each with a fresh disk. A round
ran `src/tests/cocache.g` once per build. Each worker had one warmup,
and the timed interval includes `go`, work and `await`. The Mac was busy,
with one-minute load 27.21–33.17, die readings 62.6–69.8 °C, and fair
thermal pressure. Times are medians across boots. Speedups are medians
of six within-round ratios using unrounded times.

| Worker | PR 250, revoke at retirement | Previous PR 251, reuse whole mapping | Fixed PR 251 (range) | Speedup over PR 250 |
|---|---:|---:|---:|---:|
| Empty | 33.7 ns | 16.7 ns | 14.8 ns (13.3–32.3) | 2.43× |
| Append 2 KiB | 104 µs | 88.5 ns | 88.2 ns (74.9–101.6) | 1,253× |
| Append 1 MiB | 1,134 µs | 19.8 µs | 356 µs (299–693) | 3.42× |
| Append 2 KiB after 1 MiB | 97.2 µs | 136 ns | 95.7 ns (76.2–127) | 1,074× |
| Append 1 MiB and explicitly trim | 1,985 µs | 473 µs | 344 µs (305–647) | 5.53× |

The 2 KiB worker fits in the retained page. The 1 MiB worker has to
grow the tail again on every invocation. The full program produced
2,361 supervisor events per boot on PR 250, 143 with whole-mapping
reuse, and 275 with the fix. The earlier [whole-mapping
measurements](coroutine-stack-ring.md) apply to `522ccb54`. The paired
[cool-host NOP measurements](batched-nop-quiet.md) compare stock hello
and repeated batch windows on that build and the first-use fix.

In a separate two-cell quota check with a 222 MiB share, a sibling's
190 MiB Memory allocation failed while a 24 MiB worker was live.
The same request succeeded while a later 16 KiB invocation of the same
function waited with its data intact. Whole-mapping reuse had refused
both requests. The checked-in `src/tests/cotail.g` also tests a second
24 MiB worker in the owner's cell while the smaller one is parked.
