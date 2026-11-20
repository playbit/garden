# 2026-11-20, inactive coroutine stacks, repeated creation and quota reclamation

`src/tests/cocache.g` times a `go` and its matching `await`. The
empty worker returns its argument. The record worker appends four or
2,048 records of 512 bytes, checks its result, and returns. It primes
each case once, then times 4,096 empty workers, 128 small workers or
32 large workers. The small-after-large case takes the slot immediately
after the 1 MiB case. The last case explicitly trims the buffer before
each worker returns.

All three builds run EL0 cells. The first is `49986fdc` with the same
benchmark source. The second, `77dc738c`, keeps inactive coroutine
stacks mapped. The third, `543e5cc2`, also clears only the selected
coroutine frame and scheduler fields on creation. Timed binaries have
no counters. Each build boots six times, twice in each position across
the six permutations of the three builds. Times are per completed
coroutine and include its work.

The Mac is an Apple M5 Max with 18 logical CPUs and macOS 27.2. Each
guest used the same Linux 7.3.3 kernel, 4 KiB pages, four CPUs, 2 GiB
of RAM and a fresh disk under Virtualization.framework with nesting
disabled.

The table below is the repeat after the Mac cooled. One-minute load was
6.48–8.08, the die sensors read 45.0–52.9 °C and thermal pressure was
nominal in all 36 samples taken before and after the boots. Times are
medians with the boot ranges in parentheses. The speedup is the median
of the six paired before/after ratios.

| Work | Before | Stack cache | Stack cache and selected frame | Paired speedup |
|---|---:|---:|---:|---:|
| Empty | 32.1 ns (31.2–35.6) | 31.9 ns (31.9–42.8) | 15.0 ns (14.0–15.8) | 2.21× |
| 2 KiB | 73.2 µs (60.3–120.7) | 80.9 ns (80.1–83.3) | 72.9 ns (71.9–84.0) | 1,006× |
| 1 MiB | 779 µs (705–1,215) | 16.6 µs (16.4–21.2) | 17.3 µs (16.4–21.8) | 46.1× |
| 2 KiB after 1 MiB | 66.5 µs (59.1–91.4) | 80.4 ns (79.8–92.8) | 71.9 ns (71.6–159.5) | 909× |
| 1 MiB with explicit trim | 1,355 µs (1,222–1,906) | 253 µs (231–553) | 261 µs (253–461) | 5.14× |

On the first series the one-minute load was 16.36–21.54, the die
sensors read 64.0–73.3 °C and thermal pressure was nominal. The same
six orders gave the following medians.

| Work | Before | Stack cache | Stack cache and selected frame |
|---|---:|---:|---:|
| Empty | 36.7 ns | 32.3 ns | 14.9 ns |
| 2 KiB | 105.50 µs | 86.8 ns | 74.5 ns |
| 1 MiB | 1,112 µs | 17.12 µs | 18.47 µs |
| 2 KiB after 1 MiB | 90.55 µs | 87.9 ns | 81.7 ns |
| 1 MiB with explicit trim | 1,721 µs | 282 µs | 290 µs |

Across both series the supervisor handled 2,361 events for the entire
baseline program and 143 with the cache, on every boot. This count
includes the explicit-trim case and its warm-up.

`tests/hello`, three alternating pairs with a million operations per
loop, measured a synchronous round trip at 25.49 µs (25.39–34.10)
before and 27.78 µs (24.92–28.79) after. Batched operations measured
30 ns (29–33) before and 34 ns (29–36) after. One-minute load during
these boots was 8.14–18.48, die readings 51.2–68.4 °C, and thermal
pressure ranged from nominal to fair. The ranges overlap.

A second three pairs measured 34.10 µs (27.99–48.40) before and
28.67 µs (26.93–33.18) after. Batched operations took 42 ns (28–46)
before and 29 ns (28–30) after. One-minute load rose as high as 19.34
from 8.09, die readings were 55.4–70.5 °C and thermal pressure was
nominal. The direction of the median difference reversed. Across all
six pairs the round-trip medians were 31.05 and 28.22 µs. These runs
do not resolve the cost of recording entry to and exit from `vm_run`.

## Mapping calls and zeroing

The timed program's largest frame is 2,776 bytes. The empty worker's
creation went from clearing 2,872 bytes to 112, the record worker's
from 2,872 to 1,784. A separate diagnostic binary adds a reachable
coroutine with an 8 KiB local live across a receive. This brings the
largest lowered frame to 16,472 bytes and the coroutine slot to
16,568 bytes. The old runtime cleared all 16,568 bytes on each
creation. With the selected frame it
cleared 112 bytes on an empty worker and 1,784 bytes on a record worker,
including 96 bytes of scheduler state in each. A newly constructed
record still got its zero defaults.

The diagnostic counted the following calls across the timed workers
after the warm-up. Its binary layout differs from the timing binary.

| Work | Workers | Grants / revokes before | Grants / revokes after |
|---|---:|---:|---:|
| Empty | 4,096 | 0 / 0 | 0 / 0 |
| 2 KiB | 128 | 128 / 128 | 0 / 0 |
| 1 MiB | 32 | 592 / 32 | 0 / 0 |
| 2 KiB after 1 MiB | 128 | 128 / 128 | 0 / 0 |
| 1 MiB with explicit trim | 32 | 1,104 / 64 | 95 / 32 |

The language's `trim` empties the buffer and revokes pages beyond its
header. The new lifetime rule lets the next worker reuse the header
page and its directory. Previously, coroutine retirement made a
second revoke for the remaining page. The number of grants also depends
on the order in which the page pool recycles backing.

On a warm hit there were no data-stack or directory bytes cleared by
calls to `memset`. A direct check before the first append found the
previous worker's marker word in the first record on all 160 sampled
reuses, including in the retained header page after explicit trim. The
counters exclude inline initialization stores and Linux's zeroing of fresh pages. A
different test dirtied and verified 1 MiB of BSS and 5 MiB of data stack,
exited, and read all 786,432 words from a new cell in the same slot.
Every word was zero.

## A sibling claiming quota

`src/tests/coshare.g` starts two sibling cells. The owner grows a
512 KiB buffer in a coroutine and suspends it. A Memory allocation by
the sibling is refused while that coroutine is live. After the owner
checks the buffer, consumes the result and parks, the sibling retries
the same allocation before sending the owner's wakeup.

In a traced boot with a 224 MiB share, the owner was in `WAIT` when
the kernel removed 182 aliases. Their 16 KiB charge apiece released
2,912 KiB of quota, enough for the sibling's 222 MiB allocation.
The owner then woke, regrew its buffer and verified every value. With
only supervisor reclamation disabled, the idle-phase request timed out.
The backing RAM remains with the owner. Reclamation scans stopped cells
in the requesting share under quota pressure.

Other cells seeking supervisor service can wait while the scan holds
the global lock. A second diagnostic timed the scan from the first
cell visited through the successful unmap, quota credit and publication
of the eviction. It printed the timers after the run. Five alternating
boots per size evicted one stack each, with the following medians and
ranges. Both owners verified the regrown buffer.

| Data written | Mapped pages revoked | Time holding the lock inside the scan |
|---|---:|---:|
| 512 KiB | 182 | 23.8 µs (23.0–27.2) |
| 32 MiB | 8,193 | 182.4 µs (179.5–193.8) |

The Mac was 86–89% idle before these boots, one-minute load 7.33–7.62,
die sensors 47.4–51.1 °C, thermal pressure nominal. The timer excludes
the surrounding Memory allocation. Multiple retired stacks can be
revoked in the same scan. Neither the longest such scan nor the delay
observed by a third cell was measured.

Run `./run.sh incognito=1 _build/tests/cocache.g.bin` and
`./run.sh incognito=1 _build/tests/coshare.g.bin` after `make` to
repeat the two application workloads.
