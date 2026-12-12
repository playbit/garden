# 2026-12-11, boot-pinned cell runtime, bytes and start cost

M5 Max, macOS 27.2 with 16 KiB pages. Garden Linux 7.3.3 with 4 KiB
pages under Virtualization.framework, four vCPUs, 2,048 MiB, EL0 without
nesting, incognito disk. Compare `2dd380dd` with `5d7ea4cb` on the same Mac.

## Binary sizes

The Mac target links 636 bytes of code for the three functions. Each
binary carries the 32-byte digest. Counts below are bytes from matching
paths in the two uncompressed initramfs archives, including any padding
inside each binary. The desktop comprises init, Source, GPU, gateway,
clipboard and Home.

| Contents | Before | Shared runtime | Change |
|---|---:|---:|---:|
| C hello | 13,264 | 12,708 | −556 |
| G hello | 57,124 | 56,516 | −608 |
| Six desktop binaries | 2,888,952 | 2,885,288 | −3,664 |
| Same six plus supervisor and launcher | 3,275,448 | 3,272,808 | −2,640 |
| All 356 common binaries | 90,491,983 | 90,276,067 | −215,916 |
| Same 356 plus supervisor and launcher | 90,878,479 | 90,663,587 | −214,892 |
| Whole archive including SDK and new 42,358-byte test | 126,821,376 | 126,648,832 | −172,544 |

## Desktop memory

In separate instrumented builds, sample the six cells at halt, three
seconds after the agent socket appears, in order before, after, after,
before. Read Linux `/proc/<pid>/pagemap` at `0x3ffe0000`, `smaps_rollup`
for proportional set size (PSS) and `status` for page tables (VmPTE).
In each revised boot all six entries were present with the same physical
frame number. Summing RSS would count the shared page six times.

| Sum across cells, KiB | Before | Shared runtime |
|---|---:|---:|
| PSS | 75,706 and 75,702 | 75,702 and 75,698 |
| VmPTE | 844 and 844 | 844 and 844 |

The first placement kept the launcher at `0x200000` and took 868 KiB of
page tables, an extra 4 KiB per cell. Placing it in the runtime's 2 MiB
region removed that cost. The PSS difference is within the spread.
These sums exclude the supervisor, which reserves one 64 KiB aligned
range for the backing and writes one page. There is no demonstrated
whole-instance RAM saving.

## Hello

Each pair used the saved baseline image and matching binary (B) and the
revised ones (A). Boot order was BA AB BA AB, then AB BA AB BA. Each
letter ran C hello and G `tests.spawn_bench` in separate boots. All 32
boots completed. Hello does one million synchronous NOPs and one million
batched, 1,000 per doorbell. Times are medians and ranges across eight
boots per build. For spawn, each sample is a boot's mean after warmup.

| Operation | Before | Shared runtime |
|---|---:|---:|
| Synchronous NOP, ns | 1,124 (1,097–1,230) | 1,130 (1,097–1,187) |
| Batched NOP, ns | 5 (5–6) | 5 (5–6) |
| Unnamed spawn, 18 starts, µs | 196.5 (159–285) | 189 (148–211) |
| Named spawn, 19 starts, µs | 265 (222–323) | 246.5 (224–319) |
| Named through READY, 20 starts, µs | 260 (216–333) | 234.5 (214–268) |
| Bound through READY, 20 starts, µs | 270 (227–342) | 255.5 (227–281) |

Each start now includes a mapping. The timing ranges overlap and the
machine was busier early in the run. Three preliminary baseline boots
before implementation took 1,818–2,434 ns synchronous and 7–11 ns batched,
reported separately from the paired comparison. These runs do not
establish a speed change.
