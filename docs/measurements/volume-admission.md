# 2026-12-15, volume admission, Hello

Apple M5 Max, macOS 27.2, 16 KiB host pages. Garden Linux 7.3.3,
4 KiB pages, EL0 without nesting, four vCPUs and 2 GiB RAM.
Headless incognito boots on the shared Mac. Compare Bedrock from
`cecd175d` with step 7d.1 on the same kernel and Hello binary.
The baseline initramfs uses the saved Bedrock and its matching build grant.

## Initial implementation at `151c8e70`

Eight pairs in two runs, each ordered AB BA BA AB with A the baseline.
All 16 boots completed one million synchronous NOPs and one million
batched NOPs, 1,000 per doorbell. The table gives medians and ranges.

| ns per operation | Before | 7d.1 |
|---|---:|---:|
| Synchronous | 1,454 (1,405–2,072) | 1,532 (1,410–2,701) |
| Batched | 8 (7–8) | 8 (7–10) |

Synchronous time rose in seven pairs. The first four pairs had medians
of 1,450 and 1,485.5 ns. The repeat had wide variation, including a pair
at 2,072 ns before and 1,410 ns after. This control exercises the ring.
It does not measure time to place a pair or grow a volume.

## After deferring last-close unlink on a pending flush

Four more pairs against the same baseline, again AB BA BA AB. All eight
boots completed. Synchronous time rose in two pairs and fell in two.

| ns per operation | Before | 7d.1 |
|---|---:|---:|
| Synchronous | 1,393 (1,375–1,451) | 1,403 (1,356–1,445) |
| Batched | 7.5 (7–9) | 7.5 (7–8) |

## Integration with Space freezing

Four pairs in the same order, AB BA BA AB. Both images used the kernel,
Hello binary and cell runtime built after merging `d1d564e2`. A used
Bedrock from that commit with its matching build grant. B included
7d.1 with COMMIT recovery after releasing the freezes. All eight boots
completed. Synchronous time rose in three pairs and fell by 1,900 ns
in the first. The wide ranges preclude a speed claim.

| ns per operation | 7c.2 | 7c.2 with 7d.1 |
|---|---:|---:|
| Synchronous | 2,065.5 (1,480–3,399) | 2,007.5 (1,487–2,877) |
| Batched | 7.5 (7–8) | 7 (7–8) |
