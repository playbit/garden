# 2026-12-12, per-cell runtimes, memory and replacement cost

Apple M5 Max, macOS 27.2 with 16 KiB pages. Garden Linux 7.3.3 with
4 KiB pages under Virtualization.framework, four vCPUs, 2,048 MiB,
EL0 without nesting, incognito disk. Compare the boot-pinned runtime
(`df35ec04`) with per-cell runtimes (`fb3d7304`). All paired runs finished.

## Live replacement

Run [the watch fixture](../running.md#replace-one-cells-runtime) in one
instance with the build port off. Keep a witness on the bootstrap runtime
A. Alternate replacing `edit` with B and restoring A. In the second phase
keep a peer on B throughout. Wait 120 ms between requests. Discard two
warm-up pairs per phase and take 20 pairs each. Times are the Mac CLI's
`garden start` interval from sending START through receiving DONE,
including retirement and admission. Both binaries and B's runtime are
already in the cache. Compilation, upload and the app's first output
are outside the interval.

| Replacement | Median, µs | Min–max, µs |
|---|---:|---:|
| First user of B | 2,073.5 | 1,267–2,616 |
| Restore A, last user leaves B | 1,476.5 | 967–2,173 |
| Another user of B | 1,627.5 | 1,145–2,569 |
| Restore A, peer keeps B | 1,575.5 | 784–2,394 |

Init still reads and verifies the artifact when its executable page is
already resident. The ranges overlap. Two earlier runs at 20 pairs per
phase before the collection and read-only tail fixes gave 1,732.5 / 1,624
and 1,823 / 1,509.5 µs in the first phase, 1,784 / 1,187.5 and
1,714.5 / 1,443.5 µs in the second (overall 730–9,374 µs).

As a control, replace the same live label with the identical A binary on
both images. Alternate four pairs of boots, reversing order on every other
pair. Take ten starts after two warm-ups per boot. The median of boot
medians was 1,399 µs before (all starts 910–2,161 µs) and 1,402 µs after
(589–2,390 µs). The control used `a9a1f278` for the revised image, before
the two fixes. The sizes below include both fixes.

## Storage and sharing

| Bytes | Before | After | Change |
|---|---:|---:|---:|
| Supervisor | 384,696 | 386,488 | +1,792 |
| Init | 139,656 | 140,344 | +688 |
| Source, separate field traversal fix | 888,112 | 888,128 | +16 |
| C hello | 12,708 | 12,708 | 0 |
| G spawn benchmark | 106,032 | 106,032 | 0 |
| Uncompressed initramfs | 126,646,784 | 126,649,856 | +3,072 |

The C and G binaries compared byte for byte. Each timed runtime artifact
is 703 bytes, including 67 bytes of metadata. The supervisor reserves
64 records of 56 bytes and adds one pointer per VM. Each distinct live
alternate version uses a 64 KiB aligned extent with one 4 KiB page
populated. This excludes the cache's stored bytes and the temporary
frozen Memory object used for admission.

In two separate instrumented boots, read Linux `/proc/<pid>/pagemap`
at `0x3ffe0000` after the watchers had called `memcmp`. Init, gateway
and witness had the same physical frame. The two B callers shared a
second frame. Replacing both with A left one frame across all five
tasks. A trace after the final release recorded the old extent discarded
and unmapped. Each watcher's VmPTE was 36 KiB in both samples.

## Hello

Eight pairs of boots per workload. Order before/after, after/before,
before/after, after/before, after/before, before/after, after/before,
before/after. Each C hello runs a million synchronous NOPs followed by
a million batched NOPs, 1,000 per doorbell. Values are medians across
boots with minima and maxima in parentheses.

| Workload | Before | After |
|---|---:|---:|
| Sync NOP, ns | 1,177.5 (1,148–1,209) | 1,162 (1,149–1,181) |
| Batched NOP, ns | 5 (5–6) | 5.5 (5–6) |
| G unnamed spawn, mean of 18 warm calls, µs | 161 (142–196) | 170 (150–200) |
| G named spawn, mean of 19 warm calls, µs | 224.5 (205–263) | 233 (209–251) |
| Named through READY, 20 pairs, µs | 225 (214–287) | 230 (203–264) |
| Bound through READY, same pairs, µs | 236 (227–292) | 240.5 (218–272) |

The synchronous median moved by −15.5 ns (−1.3%). The batched median
is midway between two integer readings. The spawn medians moved by
4.5–9 µs. All ranges overlap.

### Earlier paired series

Same protocol, before the Source, collection and read-only tail fixes.
The initial series had more variation on the shared Mac. Neither workload
starts Source.

| Workload | Before | After |
|---|---:|---:|
| Sync NOP, ns | 1,381.5 (1,199–1,427) | 1,398.5 (1,184–1,419) |
| Batched NOP, ns | 7 (6–8) | 7 (6–8) |
| G unnamed spawn, mean of 18 warm calls, µs | 936 (193–1,936) | 518.5 (198–2,217) |
| G named spawn, mean of 19 warm calls, µs | 1,171.5 (264–1,904) | 323.5 (257–1,919) |
| Named through READY, 20 pairs, µs | 845 (244–2,090) | 311.5 (238–3,369) |
| Bound through READY, same pairs, µs | 895 (256–2,026) | 329 (246–2,779) |

The synchronous median moved by 17 ns (+1.2%). The G spawn times varied
widely with host load. These runs do not establish a spawn speedup.
