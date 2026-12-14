# 2026-12-13, dirty frames held by stopped VMs, NOP latency

Apple M5 Max, macOS 27.2, 16 KiB host pages, Virtualization.framework,
Garden Linux 7.3.3 with 4 KiB pages, EL0 cells without nesting. Four
vCPUs and 2,048 MiB, headless and incognito on the shared Mac.

Five alternating pairs of [hello](../../tests/hello.c) used the saved
initramfs of `4b059234` and the image that skips held dirty frames when
choosing a spill. Each pair used the same runner, kernel and test binary.
Each boot timed a million synchronous NOPs and a million batched NOPs
in groups of 1,000. All ten boots completed.

| ns per NOP | Before | After |
|---|---|---|
| Synchronous | 1266, 1167, 1065, 1256, 1300 | 1270, 1098, 1097, 1303, 1215 |
| Batched | 6, 5, 5, 6, 6 | 6, 5, 5, 6, 5 |
| Median synchronous / batched | 1256 / 6 | 1215 / 5 |

The ranges overlap. Hello measures the doorbell baseline. It does not
exercise the scan of stopped VMs during pool pressure. The temporary
mark shares the four bytes previously used by the snapshot flag, so the
[pool table size](dirty-pool.md#bookkeeping) stays the same.
