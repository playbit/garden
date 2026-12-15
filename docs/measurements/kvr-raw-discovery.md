# 2026-12-14, K4 raw discovery, idle holds and sparse hints

[Design](../kvr.md#discover-committed-stores) · [Local peer](../../tests/kvrcatalog.c) · [Collection experiment](kvr-spaces.md)

**Idle discovery retained zero Space handles, windows or pins.** With
46 visible Spaces, inspection counted 48 Space handles in the waiting
G replicator before and two after. Its own heap and default store stay
open. The old binary held one additional block-zero snapshot handle
per visible Space. The new [reader](../../cell/inventory.c) checks
each close before returning. [Releasing the window](../../bedrock/space.c)
drops its revision pin. The window and pin counts follow from those
lifetimes, without separate counters for resident pages.

On all six pairs the baseline failed the first `SYS_COMMIT_UNHELD`
deletion and the new binary admitted it. This reproduces the
[watch experiment](kvr-discovery.md) in production. A live session can
still hold a snapshot. After overflow recovery the new idle count
was again two, even with all 64 discovery slots occupied.

## Method

Shared M5 Max, macOS 27.2, 16 KiB host pages, Linux 7.3.3, 4 KiB
guest pages, 4 vCPUs, 2 GiB, EL0, no nesting. Compare `8c75246a`
with this change. Alternate which image and matching G binary goes
first in each pair. Use fresh disks and the same test binary both ways.
After `gmake` run

```sh
./run.sh incognito=1 first=1 _build/apps/replicator.g.bin _build/tests/kvrcatalog.bin
```

The starter drives a raw follower over a local Channel. It rebuilds
a one-row tree before each sample, starts the clock immediately before
a plain commit and stops after checking the CHANGED ID and hash. This
includes publication, notification delivery, root discovery and the
return message. Wait for the follower to sleep before the next edit.
Repeat after committing 4,096 private Spaces in groups of 64. The
waiting follower's exit count did not advance during private churn.

## Commit to CHANGED

Microseconds, median and range of six boot medians of 21 samples each.

| Catalog | Per-Space watches | Collection |
|---|---:|---:|
| 46 visible | 179.67 (165.63–1,120.25) | 174.44 (163.38–572.54) |
| Same plus 4,096 private | 274.60 (232.83–717.71) | 285.21 (222.33–431.75) |

An earlier six-pair run before extending the overflow check gave
214.85 and 184.75 µs at 46 visible, 188.69 and 207.79 µs with the
private records. The shared machine was variable. An incomplete pair
was discarded when the host script expected two handle counts after
the guest gained a third checkpoint. The baseline's intentional
retirement failure follows both timed series.

The [isolated scan](kvr-spaces.md#delivery-and-reconciliation) took
82.46 µs for one change among 69 rows and 141.17 µs among 4,165.
That timer excluded the commit and peer reply. The G path also pays
for scanning private rows when a visible Space changes. The spread
here leaves the size of the end-to-end effect uncertain. Keep paged
inspection and its existing 512-record maximum. The page buffer grew
from 16 to 32 KiB. The store limit stays at 64.

## Hello

Nanoseconds per operation, four alternating pairs, median and range.
Each boot runs one million synchronous NOPs and a million batched in
groups of 1,000. Hello does not arm discovery.

| Run | Before sync | After sync | Before batched | After batched |
|---|---:|---:|---:|---:|
| Final | 1,326 (1,206–1,422) | 1,364.5 (1,233–1,374) | 7.5 (7–8) | 7 (7–14) |
| Earlier | 1,156 (1,123–1,186) | 1,114 (1,109–1,122) | 5 (5–7) | 5 (5–5) |
